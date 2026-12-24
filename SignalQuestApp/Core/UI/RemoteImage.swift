import SwiftUI
import CryptoKit
import ImageIO
import os
import UIKit

enum ImagePipelineError: Error {
    case decodeFailed
    case privateSessionChanged
    case httpStatus(Int)
}

/// Frontière de confidentialité du cache d'images.
///
/// Les contenus publics peuvent partager leur cache entre toutes les sessions de
/// l'appareil. Une image privée porte au contraire la session exacte qui l'a
/// demandée : son cache mémoire est isolé par compte ET par session, et une réponse
/// arrivée après déconnexion/changement de compte est rejetée.
enum ImageCacheScope: Equatable, Sendable {
    case publicContent
    case privateAccount(LocalAccountSession)

    fileprivate var cacheIdentity: String {
        switch self {
        case .publicContent:
            return "public"
        case .privateAccount(let session):
            return "private|\(session.ownerNamespace)|\(session.sessionId)"
        }
    }

    fileprivate func requireCurrentPrivateSession() throws {
        guard case .privateAccount(let session) = self else { return }
        guard session.isCurrent else { throw ImagePipelineError.privateSessionChanged }
    }
}

/// Cache disque des images privées (photos de conversation), un dossier par compte.
/// Les octets ne sont jamais partagés entre comptes : le dossier porte l'empreinte du
/// propriétaire, il est protégé tant que l'appareil est verrouillé, hors sauvegarde, plafonné,
/// et supprimé à la déconnexion ou au changement de compte.
enum PrivateImageDiskCache {
    /// Au-delà, les fichiers les plus anciennement écrits partent (ils se retéléchargent).
    static let maxBytesPerAccount = 150 * 1024 * 1024

    private static func root() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("sq-private-images", isDirectory: true)
    }

    private static func directory(ownerNamespace: String) -> URL? {
        root()?.appendingPathComponent(ownerNamespace, isDirectory: true)
    }

    /// Nom stable : l'adresse sans ses paramètres (une adresse signée en change d'une réponse à l'autre).
    static func fileName(for url: URL) -> String {
        let source = (url.host ?? "") + url.path
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func data(for url: URL, ownerNamespace: String) -> Data? {
        guard let file = directory(ownerNamespace: ownerNamespace)?.appendingPathComponent(fileName(for: url)),
              let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return data
    }

    static func store(_ data: Data, for url: URL, ownerNamespace: String, limit: Int = maxBytesPerAccount) {
        guard !data.isEmpty, data.count <= limit, let directory = directory(ownerNamespace: ownerNamespace) else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let file = directory.appendingPathComponent(fileName(for: url))
        let replaced = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])) != nil else { return }
        // Le total du dossier se tient en mémoire : il n'est compté qu'une fois par lancement,
        // puis le dossier n'est balayé que lorsque ce total dépasse le plafond.
        let key = directory.path
        let delta = data.count - replaced
        let known = totals.withLock { totals -> Int? in
            guard let total = totals[key] else { return nil }
            totals[key] = total + delta
            return total + delta
        }
        let total = known ?? directoryBytes(directory)
        if total > limit {
            // Un peu sous le plafond : sinon un cache plein serait balayé à chaque photo.
            let remaining = trim(directory: directory, keeping: file, limit: limit, downTo: limit - limit / 10)
            totals.withLock { $0[key] = remaining }
        } else if known == nil {
            totals.withLock { $0[key] = total }
        }
    }

    /// Total des octets gardés par dossier, depuis le début du lancement.
    private static let totals = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
    private static let scans = OSAllocatedUnfairLock<Int>(initialState: 0)

    /// Nombre de balayages de dossier faits depuis le lancement (tests).
    static var directoryScanCount: Int { scans.withLock { $0 } }

    private static func directoryBytes(_ directory: URL) -> Int {
        scans.withLock { $0 += 1 }
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// Éviction par ancienneté, une fois le plafond dépassé, jusqu'à `downTo` (le plafond par
    /// défaut) ; rend le total restant.
    @discardableResult
    static func trim(directory: URL, keeping: URL?, limit: Int, downTo target: Int? = nil) -> Int {
        scans.withLock { $0 += 1 }
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var entries: [(url: URL, size: Int, date: Date)] = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > limit else { return total }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > (target ?? limit) && entry.url != keeping {
            if (try? fileManager.removeItem(at: entry.url)) != nil { total -= entry.size }
        }
        return total
    }

    /// Déconnexion ou changement de compte : tout le dossier du compte disparaît.
    static func purge(ownerScopeId: String) {
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        if let directory = directory(ownerNamespace: namespace) {
            totals.withLock { $0[directory.path] = nil }
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// Chargeur d'images partagé : cache d'octets sur disque (URLCache dédié),
/// cache mémoire d'images DÉCODÉES (NSCache) et surtout downsampling via
/// ImageIO — on ne décode jamais à la résolution source. Remplace l'usage direct
/// d'`AsyncImage` qui décode en pleine résolution et ne garde aucune image
/// décodée entre recréations de vues (cf. audit PERF-02).
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    typealias DataLoader = @Sendable (URL, ImageCacheScope, Bool) async throws -> Data

    private let dataLoader: DataLoader
    private let memory = NSCache<NSString, UIImage>()

    init() {
        let publicSession = URLSession(configuration: Self.makePublicSessionConfiguration())
        let privateSession = URLSession(configuration: Self.makePrivateSessionConfiguration())
        dataLoader = { url, scope, reload in
            switch scope {
            case .publicContent:
                let request = URLRequest(
                    url: url,
                    cachePolicy: reload ? .reloadIgnoringLocalCacheData : .returnCacheDataElseLoad
                )
                let (data, response) = try await publicSession.data(for: request)
                try Self.requireSuccessfulHTTP(response)
                return data
            case .privateAccount(let account):
                // Cette session n'a aucun URLCache ni cookie jar partagé. La
                // requête explicite également le bypass afin qu'une évolution de
                // configuration ne puisse pas réactiver un cache HTTP privé global.
                // Le cache disque est celui du compte, jamais partagé (P01).
                if !reload, account.isCurrent,
                   let stored = PrivateImageDiskCache.data(for: url, ownerNamespace: account.ownerNamespace) {
                    return stored
                }
                let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                let (data, response) = try await privateSession.data(for: request)
                try Self.requireSuccessfulHTTP(response)
                if account.isCurrent {
                    PrivateImageDiskCache.store(data, for: url, ownerNamespace: account.ownerNamespace)
                }
                return data
            }
        }
        configureMemoryCache()
    }

    private static func requireSuccessfulHTTP(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImagePipelineError.httpStatus(http.statusCode)
        }
    }

    /// Injection réservée aux tests : aucune requête réseau réelle n'est requise
    /// pour vérifier l'isolation A → logout → B et les réponses tardives.
    init(dataLoader: @escaping @Sendable (URL, ImageCacheScope) async throws -> Data) {
        self.dataLoader = { url, scope, _ in try await dataLoader(url, scope) }
        configureMemoryCache()
    }

    init(dataLoader: @escaping DataLoader) {
        self.dataLoader = dataLoader
        configureMemoryCache()
    }

    static func makePublicSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 128 * 1024 * 1024,
            diskPath: "sq-image-cache"
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        return config
    }

    static func makePrivateSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return config
    }

    private func configureMemoryCache() {
        memory.countLimit = 250
        memory.totalCostLimit = 64 * 1024 * 1024
    }

    /// Image déjà décodée en cache mémoire, le cas échéant (accès synchrone). Permet
    /// aux vues recyclées fréquemment (marqueurs carte) d'afficher immédiatement sans
    /// repasser par une tâche asynchrone annulable.
    func cachedImage(for url: URL, maxPixel: CGFloat, scope: ImageCacheScope = .publicContent, animated: Bool = false) -> UIImage? {
        guard (try? scope.requireCurrentPrivateSession()) != nil else { return nil }
        return memory.object(forKey: memoryKey(for: url, maxPixel: maxPixel, scope: scope, animated: animated))
    }

    /// Image décodée et redimensionnée à `maxPixel` (plus grand côté, en pixels). Avec
    /// `animated`, une image animée garde toutes ses images ; sinon seule la première.
    func image(
        for url: URL,
        maxPixel: CGFloat,
        scope: ImageCacheScope = .publicContent,
        reload: Bool = false,
        animated: Bool = false
    ) async throws -> UIImage {
        try scope.requireCurrentPrivateSession()
        let key = memoryKey(for: url, maxPixel: maxPixel, scope: scope, animated: animated)
        if !reload, let cached = memory.object(forKey: key) { return cached }
        let data = try await dataLoader(url, scope, reload)
        // La session peut avoir changé pendant le transport ou le décodage. Ne
        // publie jamais les octets de A dans une vue qui appartient désormais à B.
        try scope.requireCurrentPrivateSession()
        let animation = animated ? Self.animatedImage(data: data, maxPixel: maxPixel) : nil
        guard let image = animation ?? Self.downsample(data: data, maxPixel: maxPixel) else {
            throw ImagePipelineError.decodeFailed
        }
        try scope.requireCurrentPrivateSession()
        memory.setObject(image, forKey: key, cost: Self.cost(of: image))
        return image
    }

    private func memoryKey(for url: URL, maxPixel: CGFloat, scope: ImageCacheScope, animated: Bool) -> NSString {
        "\(scope.cacheIdentity)|\(url.absoluteString)|\(Int(maxPixel))\(animated ? "|animated" : "")" as NSString
    }

    static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Pixels décodés au plus pour toutes les images d'une animation (≈ 40 Mo) : une longue
    /// animation est décodée plus petite plutôt que de saturer la mémoire.
    static let animationPixelBudget: CGFloat = 10_000_000
    static let maxAnimationFrames = 500

    /// GIF, WebP ou PNG animé décodé en `UIImage` animée, au délai de chaque image
    /// (moins de 20 ms = 100 ms, comme les navigateurs) ; `nil` pour une image fixe.
    static func animatedImage(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1, count <= maxAnimationFrames else { return nil }
        let framePixel = min(maxPixel, (animationPixelBudget / CGFloat(count)).squareRoot())
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, framePixel),
        ] as CFDictionary
        var frames: [(image: UIImage, centiseconds: Int)] = []
        for index in 0..<count {
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { continue }
            frames.append((UIImage(cgImage: cgImage), frameDelayCentiseconds(source: source, index: index)))
        }
        guard frames.count > 1 else { return nil }
        // `animatedImage(with:duration:)` donne la même durée à chaque image : une image plus
        // longue est répétée, au pas du plus grand diviseur commun des délais.
        let step = frames.map(\.centiseconds).reduce(0, gcd)
        let repeated = frames.flatMap { Array(repeating: $0.image, count: $0.centiseconds / max(1, step)) }
        let total = Double(frames.map(\.centiseconds).reduce(0, +)) / 100
        if repeated.count <= maxAnimationFrames * 4 {
            return UIImage.animatedImage(with: repeated, duration: total)
        }
        return UIImage.animatedImage(with: frames.map(\.image), duration: total)
    }

    static func frameDelayCentiseconds(source: CGImageSource, index: Int) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let containers: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
        ]
        for (dictionary, unclamped, clamped) in containers {
            guard let values = properties[dictionary] as? [CFString: Any] else { continue }
            let seconds = (values[unclamped] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? values[clamped] as? Double ?? 0
            let centiseconds = Int((seconds * 100).rounded())
            return centiseconds < 2 ? 10 : centiseconds
        }
        return 10
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

    private static func cost(of image: UIImage) -> Int {
        // Une animation coûte toutes ses images distinctes, pas la première seule.
        if let images = image.images, !images.isEmpty {
            var seen = Set<ObjectIdentifier>()
            return images.reduce(0) { total, frame in
                guard seen.insert(ObjectIdentifier(frame)).inserted, let cg = frame.cgImage else { return total }
                return total + cg.bytesPerRow * cg.height
            }
        }
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }
}

/// Vue d'image distante réutilisable, calquée sur l'API d'`AsyncImage` mais avec
/// downsampling + cache d'images décodées. `maxDimension` est exprimé en POINTS
/// (la plus grande dimension d'affichage) ; le pixel cible tient compte de l'échelle.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var maxDimension: CGFloat
    var contentMode: ContentMode = .fill
    var cacheScope: ImageCacheScope = .publicContent
    var pipeline: ImagePipeline = .shared
    var showsFailureUI = false
    /// Joue les GIF et WebP animés (messages) ; ailleurs, la première image suffit.
    var animates = false
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var failed = false
    @State private var retryCount = 0
    @State private var retryIdentity: String?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let image {
                // SwiftUI `Image` n'affiche que la première image d'une animation. Réduire
                // les animations laisse l'image fixe.
                if image.images != nil, !reduceMotion {
                    AnimatedImageView(image: image, contentMode: contentMode)
                        .aspectRatio(image.size, contentMode: contentMode)
                        .accessibilityIdentifier("remoteImage.loaded")
                } else {
                    Image(uiImage: image.images?.first ?? image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .accessibilityIdentifier("remoteImage.loaded")
                }
            } else if failed && showsFailureUI {
                failureView
            } else {
                placeholder()
            }
        }
        .task(id: taskKey) {
            failed = false
            guard let url else { image = nil; failed = true; return }
            let maxPixel = max(1, maxDimension * displayScale)
            // Lecture SYNCHRONE du cache mémoire avant toute remise à nil.
            // Auparavant `image = nil` s'exécutait en premier et `image(for:)`
            // est `async` même sur un hit `NSCache` : chaque recyclage de cellule
            // (scroll d'une grille de photos, pan de carte) réaffichait donc au
            // moins une frame de placeholder alors que l'image décodée était
            // déjà en mémoire. L'accesseur existait et n'était appelé nulle part.
            if let cached = pipeline.cachedImage(
                for: url,
                maxPixel: maxPixel,
                scope: cacheScope,
                animated: animates
            ) {
                image = cached
                return
            }
            image = nil
            do {
                let forceReload = retryIdentity == requestIdentity
                let loaded = try await pipeline.image(
                    for: url,
                    maxPixel: maxPixel,
                    scope: cacheScope,
                    reload: forceReload,
                    animated: animates
                )
                guard !Task.isCancelled else { return }
                image = loaded
                if forceReload { retryIdentity = nil }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }

    @ViewBuilder private var failureView: some View {
        ZStack {
            SQColor.fill
            VStack(spacing: 8) {
                if url == nil {
                    Image(systemName: "photo")
                        .font(.title3)
                        .accessibilityIdentifier("remoteImage.failure")
                }
                if maxDimension >= 180 {
                    Text("Photo indisponible")
                        .font(SQType.caption)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .accessibilityIdentifier("remoteImage.failure")
                }
                if url != nil {
                    Button {
                        retryIdentity = requestIdentity
                        retryCount += 1
                    } label: {
                        // Le « Réessayer » des autres écrans : icône et mot sur une pastille carte ; l'icône
                        // seule sur une vignette.
                        HStack(spacing: SQSpace.sm) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .bold))
                            if maxDimension >= 180 { Text("Réessayer").font(SQType.subhead(.bold)) }
                        }
                        .padding(.horizontal, maxDimension >= 180 ? SQSpace.md : 0)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(SQColor.surface, in: Capsule(style: .continuous))
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Réessayer")
                    .accessibilityIdentifier("remoteImage.retry")
                }
            }
            .foregroundStyle(SQColor.label)
        }
    }

    /// Recharge quand l'URL OU l'échelle change.
    private var requestIdentity: String {
        "\(cacheScope.cacheIdentity)|\(url?.absoluteString ?? "nil")|\(Int(maxDimension * displayScale))|\(animates)"
    }

    private var taskKey: String {
        "\(requestIdentity)|\(retryCount)"
    }
}

/// Image animée jouée par `UIImageView` : la taille vient du cadre SwiftUI, jamais de
/// l'image, et le débord est rogné comme avec `Image.resizable()`.
private struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage
    let contentMode: ContentMode

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.contentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
        if view.image !== image {
            view.image = image
            view.startAnimating()
        }
    }
}
