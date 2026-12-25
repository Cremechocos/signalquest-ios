import SwiftUI

/// Jauge Halo du Speedtest : demi-cercle posé sur le fond, comme « Débits
/// mesurés » du web. Échelle log 1 → 1 G, étendue à 10 G dès qu'une mesure
/// dépasse le gigabit ; échelle inversée 120 → 0 ms pendant la latence.
struct SignatureSpeedDial: View {
    let value: Double
    let unit: String
    let phaseTitle: String
    let phase: SpeedtestPhase
    /// Badge affiché sous la valeur une fois le test terminé
    /// (« publié sur la carte ✓ »…). nil tant qu'aucun résultat n'est acquis.
    let completionLabel: String?
    /// Échelle étendue à 10 G : posée par l'écran dès qu'une mesure du test a
    /// dépassé 1 Gbit/s, pour que l'arc ne change pas d'échelle à chaque creux.
    var extendsToTenGigabits: Bool = false

    /// Largeur de la jauge : 340 dans l'onglet, plus petite dans une carte
    /// (fiche d'un test). Hauteur et rayon suivent la même proportion.
    var width: CGFloat = 340

    let lineWidth: CGFloat = 16
    var height: CGFloat { (width * 176 / 340).rounded() }
    /// Rayon de la ligne médiane de l'arc.
    var arcRadius: CGFloat { (width * 124 / 340).rounded() }
    var labelRadius: CGFloat { arcRadius + lineWidth / 2 + 16 }
    /// Centre du demi-cercle : les extrémités de l'arc sont à sa hauteur.
    var center: CGPoint { CGPoint(x: width / 2, y: height - 14) }

    @State private var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var isLatency: Bool { unit == "ms" }

    /// Décades de l'échelle de débit : 3 (1 → 1 G) ou 4 (1 → 10 G). Une valeur
    /// au-delà du gigabit étend l'échelle même sans l'indication de l'écran.
    var decades: Int {
        guard !isLatency else { return 3 }
        return extendsToTenGigabits || value > 1_000 ? 4 : 3
    }

    /// Fraction de remplissage de l'arc : échelle log pour les débits,
    /// inverse pour la latence (0 ms = plein).
    var normalized: Double {
        guard value > 0 else { return 0 }
        if isLatency {
            return max(0, min(1, (Self.latencyScaleMax - value) / Self.latencyScaleMax))
        }
        return max(0, min(1, log10(value) / Double(decades)))
    }

    /// Latence : 0 ms = plein, 120 ms = vide.
    static let latencyScaleMax: Double = 120

    /// Libellés de l'échelle : décades 1/10/100/1 G (10 G une fois étendue) en
    /// débit, 120/60/0 ms en latence. Sans eux, l'arc n'est pas lisible.
    struct DialTick {
        let fraction: Double
        let label: String
    }

    var ticks: [DialTick] {
        if isLatency {
            return stride(from: 0.0, through: 120.0, by: 60.0).map { ms in
                DialTick(fraction: (Self.latencyScaleMax - ms) / Self.latencyScaleMax, label: "\(Int(ms))")
            }
        }
        return (0...decades).map { decade in
            DialTick(fraction: Double(decade) / Double(decades), label: Self.speedLabel(pow(10.0, Double(decade))))
        }
    }

    static func speedLabel(_ value: Double) -> String {
        if value >= 10_000 { return "10 G" }
        return value >= 1_000 ? "1 G" : "\(Int(value))"
    }

    /// Point de l'arc pour une fraction (0 = gauche, 1 = droite, par le haut).
    func point(fraction: Double, radius: CGFloat) -> CGPoint {
        let radians = (180 + 180 * fraction) * .pi / 180
        return CGPoint(x: center.x + cos(radians) * radius, y: center.y + sin(radians) * radius)
    }

    /// Couleur de l'échelle de qualité commune : paliers de débit de la carte,
    /// des tuiles et du widget ; latence sur l'échelle inversée de la carte de
    /// partage (vert sous 20 ms, rouge au-delà de 150 ms).
    var qualityColor: Color {
        if isLatency {
            let theme = SQShareCardTheme.resolve(isDark: colorScheme == .dark, isPureBlack: false)
            return Color(uiColor: theme.latencyColor(ms: value))
        }
        return SQNetworkColors.speedColor(value)
    }

    /// Halo de l'arc : coupé en « Noir intense », où il éclaire le noir autour.
    var arcGlowOpacity: Double {
        guard colorScheme == .dark else { return 0.25 }
        return SQOledPalette.isEnabled ? 0 : 0.4
    }

    /// Mesure en cours (latence/téléchargement/envoi/synchro) : badge pulsé.
    var isRunning: Bool {
        switch phase {
        case .ping, .download, .upload, .saving: return true
        default: return false
        }
    }

    /// Avant toute mesure, le centre dit « Prêt à mesurer » au lieu d'un tiret.
    var isIdle: Bool { phase == .idle && value <= 0 }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SQSpace.md) {
                    dialArtwork
                        .frame(width: width, height: height)
                    readout
                        .frame(maxWidth: .infinity)
                }
            } else {
                ZStack(alignment: .bottom) {
                    dialArtwork
                    readout
                        .frame(maxWidth: (arcRadius - lineWidth / 2 - 10) * 2)
                        .padding(.bottom, height - center.y - 4)
                }
                .frame(width: width, height: height)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        // La jauge change en continu pendant la mesure : VoiceOver doit relire la
        // valeur au lieu de la lire une seule fois (A11Y-11).
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var dialArtwork: some View {
        ZStack(alignment: .topLeading) {
            // Piste : assez contrastée pour qu'on lise la part restante.
            HalfArc(center: center, radius: arcRadius)
                .stroke(SQColor.labelTertiary.opacity(0.28), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

            // Arc actif teinté par l'échelle de qualité commune. À zéro, on ne
            // dessine RIEN : un epsilon avec lineCap rond créait un point isolé.
            if normalized > 0 {
                HalfArc(center: center, radius: arcRadius)
                    .trim(from: 0, to: normalized)
                    .stroke(qualityColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .shadow(color: qualityColor.opacity(arcGlowOpacity), radius: 10, x: 0, y: 0)
                    .sqAnimation(.snappy(duration: 0.32), value: normalized)
            }

            arcTip
            scaleLabels
        }
        .frame(width: width, height: height)
    }

    private var readout: some View {
        VStack(spacing: SQSpace.xxs) {
            if isIdle {
                Text(phaseTitle)
                    .font(SQFont.display(24, .bold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(phaseTitle)
                    .font(SQFont.body(12, .bold))
                    .tracking(12 * 0.16)
                    .textCase(.uppercase)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                    // Sans valeur encore, le tiret reste discret : à 54 pt il se
                    // lisait comme une barre.
                    Text(formattedValue)
                        .font(SQFont.display(hasValue ? valueFontSize : 32, .bold))
                        .monospacedDigit()
                        .foregroundStyle(hasValue ? SQColor.label : SQColor.labelTertiary)
                        .contentTransition(.numericText())
                    Text(displayUnit)
                        .font(SQFont.body(14, .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            if isRunning {
                runningBadge
            } else if let completionLabel {
                Text(completionLabel)
                    .font(SQFont.body(12, .semibold))
                    .foregroundStyle(SQColor.successInk)
            }
        }
        .multilineTextAlignment(.center)
    }

    /// Libellés de décade autour de l'arc : rendent l'échelle log lisible.
    var scaleLabels: some View {
        ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
            Text(verbatim: tick.label)
                .font(SQFont.body(11, .semibold))
                // Libellés courts : l'encre principale garde la marge de contraste
                // que l'anticrénelage retire aux petites tailles.
                .foregroundStyle(SQColor.label)
                .monospacedDigit()
                .fixedSize()
                .position(point(fraction: tick.fraction, radius: labelRadius))
        }
        .accessibilityHidden(true)
    }

    /// Pointe de l'arc : petit repère crème posé sur le bout. Masqué sous 2 % —
    /// un point isolé au départ de chaque phase se lisait comme une anomalie.
    @ViewBuilder
    var arcTip: some View {
        if normalized > 0.02 {
            Circle()
                .fill(SQColor.onAccent)
                .frame(width: 6, height: 6)
                .position(point(fraction: normalized, radius: arcRadius))
                .sqAnimation(.snappy(duration: 0.32), value: normalized)
                .accessibilityHidden(true)
        }
    }

    /// Mesure en cours : point pulsé teinté qualité. Le libellé reste sobre —
    /// le teinter virait au rouge au démarrage de chaque phase (débit encore
    /// bas) et annonçait « mauvais » à tort.
    var runningBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(qualityColor)
                .frame(width: 6, height: 6)
                .opacity(pulsing && !reduceMotion ? 0.25 : 1)
                .animation(
                    SQMotion.repeating(
                        .easeInOut(duration: 0.7),
                        active: pulsing,
                        reduceMotion: reduceMotion
                    ),
                    value: pulsing
                )
            Text("en cours")
                .font(SQFont.body(12, .semibold))
                .foregroundStyle(SQColor.labelSecondary)
        }
        .onAppear { pulsing = true }
        .onDisappear { pulsing = false }
    }

    var accessibilityText: String {
        if isIdle { return phaseTitle }
        var parts = ["\(phaseTitle) \(formattedValue) \(displayUnit)"]
        if isRunning {
            parts.append(String(localized: "mesure en cours"))
        } else if let completionLabel {
            parts.append(completionLabel)
        }
        return parts.joined(separator: ", ")
    }

    var hasValue: Bool { value > 0 && value.isFinite }

    /// 54 pt à pleine taille, 44 pt dans une jauge réduite, 38 pt en très grand texte.
    var valueFontSize: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 38 }
        return width < 340 ? 44 : 54
    }

    /// Un débit suit la règle commune (`SQUnits`) : au-delà du gigabit la valeur passe en
    /// Gbit/s, avec la même précision que le résultat et l'historique.
    var formattedValue: String {
        guard value > 0, value.isFinite else { return "—" }
        if !isLatency { return SQUnits.throughputValue(mbps: value) }
        return "\(Int(value.rounded()))"
    }

    var displayUnit: String {
        guard !isLatency, value >= 1_000 else { return unit }
        return SQUnits.throughputUnit(mbps: value)
    }
}

/// Demi-cercle supérieur, de gauche à droite : la piste et l'arc de la jauge.
private struct HalfArc: Shape {
    let center: CGPoint
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        return path
    }
}

// MARK: - Speedtest épuré (piste A, commune avec Android et signalquest.fr/speedtest)

/// La première lecture de chaque tentative apparaît immédiatement. Entre
/// deux mesures, le chiffre et l'arc utilisent le même lissage indépendant
/// de la cadence de rendu. Aucun de ces pas ne modifie les mesures enregistrées.
final class SpeedtestGlide {
    static let timeConstant: TimeInterval = 0.12
    private(set) var value: Double = 0
    private var key: String?
    private var lastStep: Date?

    func step(toward target: Double, key: String, at now: Date, animated: Bool = true) -> Double {
        guard target.isFinite, target >= 0 else { return value }
        let dt = lastStep.map { now.timeIntervalSince($0) } ?? 0
        if key != self.key || !animated || dt > 0.5 {
            // Après suspension ou changement de sens, l'ancienne valeur n'est plus actuelle.
            self.key = key
            value = target
        } else if dt > 0 {
            value += (target - value) * (1 - exp(-dt / Self.timeConstant))
            // Éviter de rester juste sous une frontière d'arrondi.
            if abs(target - value) < 0.01 { value = target }
        }
        lastStep = now
        return value
    }
}

/// Bouton GO du repos : disque à l'encre de 162 pt, trois ondes décalées de
/// 0,9 s sur 2,7 s et un libellé qui respire. « Réduire les animations » les retire.
struct SpeedtestGoButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [SQColor.brandGreen.opacity(0.10), SQColor.brandGreen.opacity(0)],
                                     center: .center, startRadius: 70, endRadius: 150))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if !reduceMotion {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .strokeBorder(SQColor.brandGreen, lineWidth: 1)
                        .frame(width: 162, height: 162)
                        .scaleEffect(animating ? 1.85 : 1)
                        .opacity(animating ? 0 : 0.22)
                        .animation(
                            SQMotion.repeating(.linear(duration: 2.7), autoreverses: false,
                                               delay: Double(index) * 0.9, active: animating, reduceMotion: reduceMotion),
                            value: animating
                        )
                }
                .accessibilityHidden(true)
            }
            Button {
                Haptics.light()
                action()
            } label: {
                Text(verbatim: "GO")
                    .font(SQFont.displayFixed(35, .heavy))
                    .tracking(-1.7)
                    .foregroundStyle(SQColor.onInk)
                    .scaleEffect(animating && !reduceMotion ? 1.025 : 1)
                    .animation(SQMotion.repeating(.easeInOut(duration: 1.8), active: animating, reduceMotion: reduceMotion),
                               value: animating)
                    .frame(width: 162, height: 162)
                    .sqGlassFill(SQColor.label, tint: SQColor.label, in: Circle(), interactive: false)
                    .contentShape(Circle())
                    .shadow(color: SQColor.shadowCard.opacity(0.9), radius: 17, y: 14)
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(Text("Lancer le test"))
            .accessibilityIdentifier("speedtest.start")
        }
        .frame(width: 300, height: 300)
        .onAppear { animating = true }
        .onDisappear { animating = false }
    }
}

/// Le débit reste en Mb/s pendant toute la mesure. L'arrondi est commun
/// au chiffre, au tracé et à la décision de changer d'échelle.
struct SpeedtestRingReading {
    let mbps: Double

    init?(_ sample: Double?) {
        guard let sample, sample.isFinite, sample >= 0 else { return nil }
        mbps = sample < 100 ? (sample * 10).rounded() / 10 : sample.rounded()
    }

    var number: String {
        mbps.formatted(.number.precision(.fractionLength(mbps < 100 ? 1 : 0)))
    }
}

/// La graduation 1 G reste à 272° du départ. Au-delà, prolonger la piste
/// dans l'espace libre en bas du cadran, sans jamais déplacer une graduation
/// ni faire reculer l'arc quand le débit augmente.
///
/// L'envoi a sa propre échelle : 100 Mbit/s à 272°, sur les paliers communs du débit montant
/// (2, 5, 15, 40, 100), prolongée jusqu'à 10 G comme la réception. Arrêtée à 1 G, elle restait
/// au bout de sa course sur une fibre rapide (retour du 25/12). Sur celle de la réception, un envoi 4G
/// tenait dans le premier tiers de l'arc, en orange (retour du 20/12).
struct SpeedtestRingScale {
    enum Direction: Sendable {
        case download, upload

        /// Débit placé à 272° du départ.
        var full: Double { self == .download ? 1_000 : 100 }
        /// Débit qui règle la courbure de l'échelle logarithmique.
        var reference: Double { self == .download ? 10 : 2 }
        var limits: [Double] { self == .download ? [1_000, 2_500, 5_000, 10_000] : Self.uploadExtension.map(\.rate) }

        /// Deux décennies à loger sous le cadran, contre une en réception : graduations à intervalles
        /// presque égaux, sinon « 500 » touche « 1 G ».
        static let uploadExtension: [(rate: Double, sweep: Double)] = [
            (100, 0), (500, 12), (1_000, 23), (2_500, 34), (5_000, 45), (10_000, 56),
        ]

        init(_ phase: SpeedtestPhase) { self = phase == .upload ? .upload : .download }

        /// Seuil d'entrée d'un palier de couleur, dans ce sens.
        func lowerBound(_ tier: SQQualityScale.Throughput) -> Double {
            self == .download ? tier.lowerBoundMbps : tier.uploadLowerBoundMbps
        }
    }

    static let limits = Direction.download.limits
    static let baseSweep = 272.0

    static func coordinate(_ rate: Double, _ direction: Direction = .download) -> Double {
        if rate <= direction.full {
            return baseSweep * log1p(max(0, rate) / direction.reference) / log1p(direction.full / direction.reference)
        }
        let rate = min(direction.limits.last ?? direction.full, rate)
        guard direction == .upload else { return baseSweep + 40 * log10(rate / direction.full) }
        let steps = Direction.uploadExtension
        let next = steps.firstIndex { rate <= $0.rate } ?? steps.count - 1
        let from = steps[next - 1], to = steps[next]
        return baseSweep + from.sweep + (to.sweep - from.sweep) * log(rate / from.rate) / log(to.rate / from.rate)
    }

    static func limit(for rate: Double, _ direction: Direction = .download) -> Double {
        let limits = direction.limits
        return limits.first { rate <= $0 } ?? limits.last ?? direction.full
    }

    let limit: Double
    var direction: Direction = .download
    var sweep: Double { Self.coordinate(limit, direction) }

    func fraction(_ rate: Double) -> Double {
        min(1, Self.coordinate(rate, direction) / sweep)
    }
}

/// Déployer les graduations à la hausse, ne les retirer qu'après une baisse
/// durable de 10 %. Le fond de l'échelle ne participe pas au calcul du débit.
final class SpeedtestScaleTracker {
    private var key: String?
    private var direction = SpeedtestRingScale.Direction.download
    private var limit = 1_000.0
    private var belowSince: [Double: Date] = [:]

    func step(_ reading: SpeedtestRingReading, key: String,
              direction: SpeedtestRingScale.Direction = .download, at now: Date) -> SpeedtestRingScale {
        if self.key != key || self.direction != direction {
            self.key = key
            self.direction = direction
            limit = direction.full
            belowSince.removeAll()
        }
        limit = max(limit, SpeedtestRingScale.limit(for: reading.mbps, direction))
        for threshold in direction.limits where threshold < limit {
            if reading.mbps > 0.9 * threshold {
                belowSince[threshold] = nil
            } else if let since = belowSince[threshold] {
                if now.timeIntervalSince(since) >= 1.05 {
                    limit = threshold
                    belowSince = belowSince.filter { $0.key < limit }
                    break
                }
            } else {
                belowSince[threshold] = now
            }
        }
        return SpeedtestRingScale(limit: limit, direction: direction)
    }
}

private struct SpeedtestThroughputArc: View {
    let reading: SpeedtestRingReading?
    let scale: SpeedtestRingScale

    private static let tiers = Array(SQQualityScale.Throughput.allCases.reversed())
    private static let center = CGPoint(x: 214, y: 204)

    /// Graduations : les paliers de couleur de ce sens, puis les prolongements de la piste.
    private var marks: [Double] {
        Self.tiers.map(scale.direction.lowerBound) + scale.direction.limits.dropFirst()
    }
    private static let start = 132.0

    /// Teintes de la carte, reliées par un dégradé continu. La couleur d'un
    /// palier reste attachée à son débit quand la piste s'allonge.
    private var gradient: Gradient {
        var stops: [Gradient.Stop] = []
        for (index, tier) in Self.tiers.enumerated() {
            let position = scale.fraction(scale.direction.lowerBound(tier))
            let color = Color(hex: tier.hex)
            func append(_ fraction: Double) {
                stops.append(.init(color: color, location: (10 + fraction * scale.sweep) / 360))
            }
            append(position)
            if index + 1 < Self.tiers.count {
                let next = scale.fraction(scale.direction.lowerBound(Self.tiers[index + 1]))
                append(position + (next - position) * 0.34)
            }
        }
        return Gradient(stops: stops)
    }

    private func arc(_ fraction: Double) -> Path {
        Path { path in
            path.addArc(center: Self.center, radius: 159, startAngle: .degrees(Self.start),
                        endAngle: .degrees(Self.start + scale.sweep * fraction), clockwise: false)
        }
    }

    var body: some View {
        let style = StrokeStyle(lineWidth: 27, lineCap: .round)
        ZStack {
            Canvas { context, _ in
                context.stroke(arc(1), with: .color(SQColor.label.opacity(0.11)), style: style)
                if let reading, reading.mbps > 0 {
                    let colors = GraphicsContext.Shading.conicGradient(
                        gradient, center: Self.center, angle: .degrees(Self.start - 10)
                    )
                    context.stroke(arc(scale.fraction(reading.mbps)), with: colors, style: style)
                }
            }
            ForEach(marks, id: \.self) { mark in
                graduation(mark)
            }
        }
        .frame(width: 428, height: 404)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Échelle de débit"))
        .accessibilityValue(Text(verbatim: SQUnits.throughput(mbps: scale.limit)))
        .accessibilityIdentifier("speedtest.scale.\(Int(scale.limit))")
    }

    @ViewBuilder
    private func graduation(_ mark: Double) -> some View {
        if mark <= scale.limit {
            let angle = (Self.start + SpeedtestRingScale.coordinate(mark, scale.direction)) * Double.pi / 180
            let radius = 191 + 6 * pow(cos(angle), 2)
            let x = Self.center.x + radius * cos(angle)
            let y = Self.center.y + radius * sin(angle)
            let number = mark >= 1_000 ? (mark / 1_000).formatted() + "\u{202F}G" : mark.formatted()
            let emphasis: CGFloat = mark == scale.limit ? 1 : 0
            Text(verbatim: number)
                .font(SQFont.body((mark == 2_500 ? 12.5 : 13.5) + 1.5 * emphasis, .semibold))
                .dynamicTypeSize(.large)
                .foregroundStyle(emphasis > 0.5 ? SQColor.label : SQColor.labelSecondary)
                .fixedSize()
                .position(x: min(407, max(20, x)), y: y)
        }
    }
}

/// Un seul pas d’interpolation par image alimente l’arc de débit, le texte
/// et VoiceOver, même pendant la chauffe.
struct SpeedtestRunRing: View {
    let label: String
    let target: Double?
    let phase: SpeedtestPhase
    var stage: String? = nil
    let glideKey: String
    let progress: Double
    let elapsedSeconds: Double?
    var totalSeconds: Double? = nil

    let reduceMotion: Bool
    @State private var glide = SpeedtestGlide()
    @State private var tracker = SpeedtestScaleTracker()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                throughput
                if let elapsedSeconds {
                    timer(elapsedSeconds)
                        .offset(y: 111)
                }
            }
            // Le ressort de phase ne doit pas interpoler une seconde fois le tracé.
            .transaction { $0.animation = nil }
            .frame(width: 428, height: 404)
            .scaleEffect(proxy.size.width / 428, anchor: .topLeading)
        }
        .aspectRatio(428.0 / 404, contentMode: .fit)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func timer(_ seconds: Double) -> some View {
        let time = seconds.formatted(.number.precision(.fractionLength(1)))
        let accessibleTime = totalSeconds.map { total in
            let duration = total.formatted(.number.precision(.fractionLength(0...1)))
            return String(localized: "\(time) s / \(duration) s")
        } ?? String(localized: "\(time) s")
        return VStack(spacing: 5) {
            Text("\(time) s")
                .monospacedDigit()
                .font(SQFont.body(15, .semibold))
                .foregroundStyle(SQColor.label)
            ProgressView(value: max(0, min(1, progress)))
                .progressViewStyle(.linear)
                .tint(SQColor.label)
        }
        .frame(width: 114)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Durée utile"))
        .accessibilityValue(Text(verbatim: accessibleTime))
        .accessibilityIdentifier("speedtest.elapsed")
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private var throughput: some View {
        if let target, target.isFinite, target >= 0, phase == .download || phase == .upload {
            // Le premier échantillon utile ne doit pas hériter du débit de chauffe.
            let key = stage == "warmup" ? glideKey + "-warmup" : glideKey
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : 1.0 / 60)) { context in
                let sample = glide.step(toward: target, key: key, at: context.date, animated: !reduceMotion)
                if let reading = SpeedtestRingReading(sample) {
                    let scale = tracker.step(reading, key: glideKey, direction: .init(phase), at: context.date)
                    face(reading, scale: scale)
                }
            }
        } else {
            let reading = SpeedtestRingReading(target)
            let direction = SpeedtestRingScale.Direction(phase)
            face(reading, scale: .init(limit: SpeedtestRingScale.limit(for: reading?.mbps ?? 0, direction),
                                       direction: direction))
        }
    }

    private func face(_ reading: SpeedtestRingReading?, scale: SpeedtestRingScale) -> some View {
        ZStack {
            SpeedtestThroughputArc(reading: reading, scale: scale)
            readout(number: reading?.number, unit: String(localized: "Mbit/s"))
        }
    }

    private func readout(number: String?, unit: String) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 10) {
                if number != nil && (phase == .download || phase == .upload) {
                    Image(systemName: phase == .upload ? "arrow.up" : "arrow.down")
                        .foregroundStyle(SQColor.ink2)
                }
                Text(label)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .font(SQFont.body(16, .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: 236)
            Text(verbatim: number ?? "—")
                .font(SQFont.displayFixed(84, .bold))
                .monospacedDigit()
                .foregroundStyle(SQColor.label)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .frame(width: 202, height: 94)
            Text(verbatim: number == nil ? " " : unit)
                .font(SQFont.body(19, .semibold))
                .foregroundStyle(SQColor.labelSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: number.map { "\(label), \($0) \(unit)" } ?? label))
        .accessibilityIdentifier("speedtest.phase")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Les trois colonnes conservent leur place à l'arrivée des mesures.
/// En très grand texte, l'ordre de lecture devient vertical.
struct SpeedtestRunSteps: View {
    struct Step: Identifiable {
        enum State { case pending, active, done }
        let id: Int
        let title: String
        let value: String?
        let state: State
    }

    let steps: [Step]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(steps) { step in
                VStack(spacing: 6) {
                    Text(verbatim: step.title)
                        .font(SQFont.body(12.5, .semibold, relativeTo: .caption))
                        .foregroundStyle(step.state == .active ? SQColor.label : SQColor.labelSecondary)
                    Text(verbatim: step.value ?? "—")
                        .font(SQFont.body(17, .bold, relativeTo: .callout))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                    Capsule()
                        .fill(SQColor.label)
                        .frame(width: 20, height: 3)
                        .opacity(step.state == .active ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .lineLimit(stacked ? nil : 1)
                .allowsTightening(true)
                .minimumScaleFactor(stacked ? 0.8 : 0.55)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .frame(minWidth: 0, maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    if !stacked && step.id != steps.first?.id {
                        Rectangle().fill(SQColor.separator)
                            .frame(width: 1)
                            .padding(.bottom, 9)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(step.state == .active ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// La courbe occupe la fraction réellement mesurée de la phase. Une reprise
/// sans échantillon garde son espace, sans dessiner de valeur fictive.
struct SpeedtestSparkline: View {
    struct Point: Equatable {
        let progress: Double
        let value: Double
    }

    let points: [Point]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let end = points.last?.progress ?? 0
        let peak = max(1, points.map(\.value).max() ?? 0)
        Trace(points: points, cursor: end, peak: peak)
            .animation(reduceMotion ? nil : .linear(duration: 0.14), value: end)
            .id(points.first?.progress)
            .frame(height: 52)
            .accessibilityHidden(true)
    }

    private struct Trace: View, Animatable {
        let points: [Point]
        nonisolated var cursor: Double
        nonisolated var peak: Double

        nonisolated var animatableData: AnimatablePair<Double, Double> {
            get { .init(cursor, peak) }
            set { (cursor, peak) = (newValue.first, newValue.second) }
        }

        var body: some View {
            Canvas { context, size in
                guard points.count > 1 else { return }
                let base = size.height - 2
                let samples = points.map { point in
                    CGPoint(x: size.width * min(1, max(0, point.progress)),
                            y: base - (size.height - 8) * min(1, max(0, point.value / peak)))
                }
                let line = StabilityPlot.trace(samples, through: size.width * cursor)
                guard let tip = line.currentPoint, let first = samples.first, tip.x > first.x else { return }
                var area = line
                area.addLine(to: CGPoint(x: tip.x, y: base))
                area.addLine(to: CGPoint(x: first.x, y: base))
                area.closeSubpath()
                let color = SQColor.brandGreen
                context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.21), color.opacity(0)]),
                             startPoint: .zero, endPoint: CGPoint(x: 0, y: base)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
