import SwiftUI
#if canImport(LiveKit)
import LiveKit
#endif
#if os(iOS)
import UIKit
#endif

/// In-call screen, driven by `CallManager`. Presented app-wide while a call is
/// active (outgoing or an answered incoming call). The system CallKit UI handles
/// the incoming ring; this screen is the in-app connected experience.
struct CallScreen: View {
    @ObservedObject var callManager: CallManager
    @ObservedObject var liveKit: LiveKitClient
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.openURL) private var openURL
    @State private var lastCall: CallManager.ActiveCall?

    init(callManager: CallManager) {
        _callManager = ObservedObject(wrappedValue: callManager)
        _liveKit = ObservedObject(wrappedValue: callManager.liveKit)
    }

    /// L'appel affiché. Raccroché, il garde son nom le temps que l'écran se ferme : on lisait « ? » et
    /// « Appel non chiffré de bout en bout » pendant le glissement (26/12).
    private var shownCall: CallManager.ActiveCall? { callManager.activeCall ?? lastCall }

    /// Très grand texte ou écran en paysage : le haut de l'écran défile, les
    /// commandes (raccrocher compris) restent épinglées en bas.
    private var scrollsStage: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            callBackground
            if callManager.activeCall == nil, let notice = callManager.endNotice {
                endStage(notice)
            } else {
                callStage
            }
        }
        .preferredColorScheme(.dark)
        .onReceive(callManager.$activeCall) { if let call = $0 { lastCall = call } }
    }

    private var callStage: some View {
        VStack(spacing: SQSpace.lg) {
            topBar
            if scrollsStage {
                ScrollView {
                    stageContent
                        .padding(.vertical, SQSpace.xs)
                }
            } else {
                stageContent
            }
            controls
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.xl)
    }

    @ViewBuilder
    private var stageContent: some View {
        VStack(spacing: SQSpace.lg) {
            if shownCall?.hasVideo == true {
                callHeader
                // Dans le défilement, la vidéo n'a plus de hauteur imposée : un minimum la garde visible.
                videoStage
                    .frame(minHeight: scrollsStage ? 240 : nil)
            } else {
                Spacer(minLength: SQSpace.lg)
                // Le visage d'abord, puis le nom et la durée, comme sur le web.
                VStack(spacing: SQSpace.md) {
                    centralAvatar
                    callHeader
                }
                Spacer(minLength: SQSpace.lg)
            }
            if let error = liveKit.mediaErrorMessage {
                Text(error)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.danger)
                    .multilineTextAlignment(.center)
                if liveKit.mediaErrorOpensSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Ouvrir les Réglages") { openURL(url) }
                        .font(SQType.caption.weight(.semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(minHeight: 44)
                }
            }
            // Deux cartes au plus : les contrôles d'appel restent toujours à l'écran.
            ForEach(Array(callManager.peerNetworks.keys.sorted().prefix(2)), id: \.self) { identity in
                if let network = callManager.peerNetworks[identity], !network.packet.isEmpty {
                    PeerNetworkCard(name: callManager.peerNetworkName(for: identity), packet: network.packet)
                }
            }
        }
    }

    /// Ronds translucents de l'écran d'appel, toujours sombre.
    private var glassFill: Color { SQColor.label.opacity(0.12) }

    /// Réduire : l'appel continue et un bandeau en haut de l'app permet d'y
    /// revenir. Sans ce bouton, impossible de lire un message pendant un appel.
    private var topBar: some View {
        HStack {
            if callManager.activeCall != nil {
                Button {
                    Haptics.light()
                    callManager.minimizeCallScreen()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 44, height: 44)
                        .background(glassFill, in: Circle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Réduire l’appel")
                .accessibilityHint("L’appel continue. Touche le bandeau en haut de l’écran pour revenir.")
                .accessibilityIdentifier("call.minimize")
            }
            Spacer(minLength: SQSpace.sm)
            // L'appel fini, l'écran glisse encore : plus rien à dire du chiffrement.
            if callManager.activeCall != nil { encryptionNote }
        }
        .sqClearsWindowCorner()
    }

    /// Ce que protège l'appel, dit simplement. Aucun appel n'est encore
    /// chiffré de bout en bout, même dans une conversation chiffrée (E2E-02) ;
    /// le pied de page parlait du transport « LiveKit » (SOC-13).
    private var encryptionNote: some View {
        let state = CallEncryptionState(requiresE2EE: callManager.activeCall?.requiresE2EE, isVerified: liveKit.showsVerifiedLock)
        // En pastille en haut à droite : l'état se lit sans masquer les commandes.
        return HStack(spacing: SQSpace.xs) {
            Label(state.title, systemImage: state.symbol)
                .font(SQType.caption.weight(.semibold))
                .foregroundStyle(SQColor.label)
                .lineLimit(2)
            SQInfoButton(term: .endToEndEncryption)
        }
        .padding(.leading, SQSpace.sm2)
        .padding(.trailing, SQSpace.sm)
        .padding(.vertical, SQSpace.xs)
        .frame(minHeight: 32)
        .background(glassFill, in: Capsule())
        .accessibilityIdentifier("call.encryption")
    }

    /// Fin d'appel expliquée : pas de réponse, ou échec dit en clair, avec
    /// « Rappeler » (SOC-13). L'écran se fermait sans rien dire.
    private func endStage(_ notice: CallManager.EndNotice) -> some View {
        VStack(spacing: SQSpace.lg) {
            Spacer(minLength: SQSpace.lg)
            SQAvatar(url: nil, name: notice.handle.isEmpty ? "?" : notice.handle, size: 88)
                .accessibilityHidden(true)
            VStack(spacing: SQSpace.sm) {
                Text(notice.title)
                    .font(SQFont.display(24, .bold, relativeTo: .title))
                    .foregroundStyle(SQColor.label)
                // « Léa Martin · 4 min 18 s » : la durée seulement si l'appel a eu lieu.
                let caption = [
                    notice.handle.isEmpty ? nil : notice.handle,
                    notice.duration.map { Duration.seconds($0.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)) }
                ].compactMap { $0 }.joined(separator: " · ")
                if !caption.isEmpty {
                    Text(verbatim: caption)
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                if let message = notice.message {
                    Text(message)
                        .font(SQType.body)
                        .foregroundStyle(SQColor.labelSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("call.end.notice")
            HStack(alignment: .top, spacing: SQSpace.xl) {
                labeledControl("Fermer", identifier: "call.end.close", systemImage: "xmark", tint: SQColor.label) {
                    callManager.dismissEndNotice()
                }
                if notice.conversationId != nil {
                    // Crème sur nuit : l'encre inversée du mode sombre.
                    labeledControl(
                        "Rappeler",
                        identifier: "call.end.redial",
                        systemImage: notice.hasVideo ? "video.fill" : "phone.fill",
                        tint: SQColor.bg,
                        fill: SQColor.label
                    ) {
                        callManager.redial()
                    }
                }
            }
            .padding(.top, SQSpace.lg)
            Spacer(minLength: SQSpace.lg)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.xl)
        .onAppear {
#if os(iOS)
            let announcement = [notice.title, notice.message].compactMap { $0 }.joined(separator: ". ")
            UIAccessibility.post(notification: .announcement, argument: announcement)
#endif
        }
    }

    private func labeledControl(
        _ title: LocalizedStringKey,
        identifier: String,
        systemImage: String,
        tint: Color,
        fill: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: SQSpace.xs) {
            controlButton(systemImage: systemImage, tint: tint, fill: fill, action: action)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
            Text(title)
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
                .accessibilityIdentifier("call.end.caption")
        }
    }

    /// Commande d'appel légendée : le nom sous le rond, masqué pour VoiceOver
    /// qui lit déjà l'action du bouton (« Couper le micro »…).
    private func captioned<Control: View>(_ caption: LocalizedStringKey, @ViewBuilder _ control: () -> Control) -> some View {
        VStack(spacing: SQSpace.xs) {
            control()
            Text(caption)
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                // Légende redondante avec le libellé du bouton : elle ne grandit pas
                // au point de pousser les commandes hors de l'écran.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .accessibilityHidden(true)
        }
        .frame(width: 76)
    }

    private var callHeader: some View {
        VStack(spacing: SQSpace.sm) {
            if let handle = shownCall?.handle, !handle.isEmpty {
                Text(handle)
                    .font(SQFont.display(26, .bold, relativeTo: .title))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            HStack(spacing: SQSpace.sm) {
                statusGlyph
                statusText
            }
            .font(SQFont.body(14, .semibold))
            .foregroundStyle(SQColor.labelSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Fond nuit chaude de la DA Crème : l'écran est forcé en sombre, `SQColor.bg`
    /// y résout le brun nuit — plus de dégradé décoratif.
    private var callBackground: some View {
        SQColor.bg.ignoresSafeArea()
    }

    private var centralAvatar: some View {
        let handle = shownCall?.handle
        return SQAvatar(url: nil, name: (handle?.isEmpty == false ? handle! : "?"), size: 104)
    }

    @ViewBuilder
    private var videoStage: some View {
#if canImport(LiveKit)
        ZStack(alignment: .topTrailing) {
            if liveKit.remoteVideos.count > 1 {
                remoteVideoGrid
            } else if let remote = liveKit.remoteVideos.first {
                videoTile(remote)
            } else {
                VStack(spacing: SQSpace.lg) {
                    centralAvatar
                    Text(liveKit.state == .connected ? "En attente de la caméra distante" : "Connexion vidéo…")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let local = liveKit.localVideoTrack, liveKit.isCameraOn {
                SwiftUIVideoView(local, layoutMode: .fill, mirrorMode: .mirror)
                    .frame(width: 104, height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                    .sqShadowCard()
                    .padding(SQSpace.sm)
                    .accessibilityLabel("Aperçu de ta caméra")
            }

#if os(iOS)
            PictureInPictureSourceView { view in
                liveKit.configurePictureInPicture(sourceView: view)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
#endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .accessibilityElement(children: .contain)
#else
        centralAvatar
#endif
    }

#if canImport(LiveKit)
    private var remoteVideoGrid: some View {
        GeometryReader { geometry in
            let columnCount = liveKit.remoteVideos.count > 4 ? 3 : 2
            let rowCount = max(1, (liveKit.remoteVideos.count + columnCount - 1) / columnCount)
            let spacing: CGFloat = 6
            let availableHeight = geometry.size.height - (CGFloat(rowCount - 1) * spacing) - 12
            let tileHeight = max(60, availableHeight / CGFloat(rowCount))
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: spacing),
                count: columnCount
            )

            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(liveKit.remoteVideos) { remote in
                    videoTile(remote)
                        .frame(height: tileHeight)
                }
            }
            .padding(6)
        }
    }

    private func videoTile(_ remote: LiveKitClient.RemoteVideo) -> some View {
        ZStack(alignment: .bottomLeading) {
            SwiftUIVideoView(remote.track, layoutMode: remote.isScreenShare ? .fit : .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
            Text(remote.displayName)
                .font(SQType.caption(.semibold))
                .foregroundStyle(.white)
                .sqSingleLine()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.black.opacity(0.66), in: Capsule())
                .padding(8)
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SQElision.apply(String(localized: "Vidéo de \(remote.displayName)"), name: remote.displayName))
    }
#endif

    /// « En appel » n'apparaît qu'une fois quelqu'un connecté, avec la durée ;
    /// avant, c'est la sonnerie. Le message brut du transport n'est plus
    /// affiché (SOC-13).
    @ViewBuilder
    private var statusText: some View {
        switch liveKit.state {
        case .idle: Text("Préparation…")
        case .connecting: Text("Connexion…")
        case .connected:
            if liveKit.isReconnecting {
                Text("Reconnexion…")
            } else if let name = waitedName {
                Text(verbatim: SQElision.apply(String(localized: "Reconnexion de \(name)…"), name: name))
            } else if let since = liveKit.talkingSince {
                Text("En appel") + Text(verbatim: " · ") + Text(since, style: .timer).monospacedDigit()
            } else if shownCall?.isOutgoing == true, liveKit.remoteJoinedAt == nil {
                Text("Sonnerie…")
            } else {
                Text("Connexion…")
            }
        case .failed: Text("Appel interrompu")
        case .ended: Text("Appel terminé")
        }
    }

    /// Personne attendue : partie de la salle sans avoir raccroché, ou dont la liaison est perdue.
    private var waitedName: String? {
        callManager.awaitedName ?? liveKit.lostUserIds.min().map { liveKit.participantName?($0) ?? String(localized: "Participant") }
    }

    private var isWaiting: Bool {
        switch liveKit.state {
        case .idle, .connecting: return true
        case .connected: return liveKit.isReconnecting || waitedName != nil || liveKit.talkingSince == nil
        case .failed, .ended: return false
        }
    }

    /// CALL-SESSION-23 : pendant l'établissement (idle/connexion), on montre un
    /// indicateur de progression au lieu d'une icône statique — l'attente réseau
    /// (initiate + handshake LiveKit) n'est pas instantanée. iOS-16-safe.
    @ViewBuilder
    private var statusGlyph: some View {
        if isWaiting {
            SQSpinner()
                .controlSize(.small)
                .tint(SQColor.label)
                .accessibilityHidden(true)
        } else {
            Image(systemName: (shownCall?.hasVideo ?? false) ? "video.fill" : "phone.fill")
                .foregroundStyle(SQColor.ink2)
                .accessibilityHidden(true)
        }
    }

    private var controls: some View {
        VStack(spacing: SQSpace.lg) {
            HStack(alignment: .top, spacing: 0) {
                captioned("Micro") {
                    controlButton(systemImage: liveKit.isMicMuted ? "mic.slash.fill" : "mic.fill", tint: liveKit.isMicMuted ? SQColor.danger : SQColor.label) {
                        callManager.setMuted(!liveKit.isMicMuted)
                    }
                    .accessibilityLabel(liveKit.isMicMuted ? "Réactiver le micro" : "Couper le micro")
                }

                captioned("Haut-parleur") {
                    controlButton(systemImage: liveKit.isSpeakerOn ? "speaker.wave.3.fill" : "speaker.fill", tint: liveKit.isSpeakerOn ? SQColor.success : SQColor.label) {
                        liveKit.toggleSpeaker()
                    }
                    .accessibilityLabel(liveKit.isSpeakerOn ? "Désactiver le haut-parleur" : "Activer le haut-parleur")
                }

                if shownCall?.hasVideo == true {
                    captioned("Caméra") {
                        controlButton(systemImage: liveKit.isCameraOn ? "video.fill" : "video.slash.fill", tint: liveKit.isCameraOn ? SQColor.success : SQColor.label) {
                            liveKit.toggleCamera()
                        }
                        .accessibilityLabel(liveKit.isCameraOn ? "Couper la caméra" : "Activer la caméra")
                    }
                }

                // D.11 : volontaire, coupé par défaut ; seulement une fois l'appel
                // connecté (et vérifié, s'il est chiffré).
                let canShare = liveKit.state == .connected && (callManager.activeCall?.requiresE2EE != true || liveKit.isE2EEVerified)
                let waitingForCellular = callManager.isSharingNetwork && callManager.isNetworkSharingWaitingForCellular
                captioned("Mon réseau") {
                    controlButton(
                        systemImage: "antenna.radiowaves.left.and.right",
                        tint: waitingForCellular ? SQColor.warning : (callManager.isSharingNetwork ? SQColor.success : SQColor.label)
                    ) {
                        callManager.toggleNetworkSharing()
                    }
                    .disabled(!canShare && !callManager.isSharingNetwork)
                    .opacity(canShare || callManager.isSharingNetwork ? 1 : 0.4)
                    .accessibilityLabel(callManager.isSharingNetwork ? "Arrêter de partager mon réseau" : "Partager mon réseau")
                    .accessibilityValue(waitingForCellular ? "En attente du réseau mobile" : (callManager.isSharingNetwork ? "Partagé" : "Non partagé"))
                    .accessibilityIdentifier("call.shareNetwork")
                }
            }

            // Vidéo seulement : changer de caméra et l'image dans l'image.
            if shownCall?.hasVideo == true {
                HStack(alignment: .top, spacing: 0) {
                    captioned("Changer de caméra") {
                        controlButton(systemImage: "arrow.triangle.2.circlepath.camera", tint: SQColor.label) {
                            liveKit.switchCamera()
                        }
                        .disabled(!liveKit.isCameraOn || !liveKit.canSwitchCamera)
                        .opacity(liveKit.isCameraOn && liveKit.canSwitchCamera ? 1 : 0.4)
                        .accessibilityLabel("Changer de caméra")
                    }

                    captioned("Image dans l’image") {
                        controlButton(
                            systemImage: liveKit.isPictureInPictureActive ? "pip.exit" : "pip.enter",
                            tint: liveKit.isPictureInPictureActive ? SQColor.success : SQColor.label
                        ) {
                            liveKit.togglePictureInPicture()
                        }
                        .disabled(!liveKit.canStartPictureInPicture && !liveKit.isPictureInPictureActive)
                        .opacity(liveKit.canStartPictureInPicture || liveKit.isPictureInPictureActive ? 1 : 0.4)
                        .accessibilityLabel(liveKit.isPictureInPictureActive ? "Quitter l’image dans l’image" : "Activer l’image dans l’image")
                    }
                }
            }

            // En Wi-Fi, l'adresse désignerait la box : rien ne part tant que la
            // connexion n'est pas cellulaire, et on le dit.
            if callManager.isSharingNetwork && callManager.isNetworkSharingWaitingForCellular {
                Text("Partage en attente : tu n’es pas sur le réseau mobile. Il reprendra dès que tu y passes.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SQSpace.lg)
            }

            // Raccrocher : danger plein, plus grand, icône crème (DA Crème).
            captioned("Raccrocher") {
                controlButton(systemImage: "phone.down.fill", tint: SQColor.onAccent, fill: SQColor.danger, large: true) {
                    callManager.endActiveCall()
                }
                .accessibilityLabel("Raccrocher")
            }
        }
    }

    private func controlButton(systemImage: String, tint: Color, fill: Color? = nil, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.medium()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: large ? 28 : 21, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: large ? 68 : 56, height: large ? 68 : 56)
                .background(fill ?? glassFill, in: Circle())
        }
        .buttonStyle(SQPressButtonStyle())
    }
}

/// Réseau qu'un autre participant partage (D.11) : seulement les champs reçus.
struct PeerNetworkCard: View {
    let name: String?
    let packet: CallRadioPacket

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            HStack(spacing: SQSpace.sm) {
                Text(name.map { SQElision.apply(String(localized: "Réseau de \($0), en direct"), name: $0) } ?? String(localized: "Réseau d’un participant, en direct"))
                    .sqKicker()
                Spacer(minLength: SQSpace.sm)
                // Le point vert : la carte se met à jour tant que l'autre partage.
                Circle()
                    .fill(SQColor.success)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            ForEach(lines, id: \.label) { line in
                HStack(spacing: SQSpace.sm) {
                    Text(line.label)
                        .foregroundStyle(SQColor.labelSecondary)
                    Spacer(minLength: SQSpace.sm)
                    Text(verbatim: line.value)
                        .font(SQType.subhead(.bold))
                        .foregroundStyle(SQColor.label)
                        .monospacedDigit()
                }
                .font(SQType.subhead)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm2)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Translucide sur la nuit de l'écran d'appel.
        .background(SQColor.label.opacity(0.07), in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous).stroke(SQColor.label.opacity(0.1), lineWidth: 1))
        .accessibilityIdentifier("call.peerNetwork")
    }

    private struct Line { let label: String; let value: String }

    private var lines: [Line] {
        var lines: [Line] = []
        if let operatorName = packet.operatorName { lines.append(Line(label: String(localized: "Opérateur"), value: operatorName)) }
        let bands = packet.nrBands.map { "n\($0)" } + packet.lteBands.map { "B\($0)" }
        let technology = ([packet.technology].compactMap { $0 } + bands).joined(separator: " · ")
        if !technology.isEmpty { lines.append(Line(label: String(localized: "Techno"), value: technology)) }
        if let rsrp = packet.rsrp { lines.append(Line(label: "RSRP", value: "\(rsrp.replacingOccurrences(of: "-", with: "−")) dBm")) }
        if let quality = packet.qualityLevel.flatMap(Self.qualityLabel) { lines.append(Line(label: String(localized: "Qualité"), value: quality)) }
        let node = [packet.gnb.map { "gNB \($0)" } ?? packet.enb.map { "eNB \($0)" }, packet.pci.map { "PCI \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
        if !node.isEmpty { lines.append(Line(label: String(localized: "Cellule"), value: node)) }
        return lines
    }

    private static func qualityLabel(_ level: String) -> String? {
        switch level {
        case "EXCELLENT": return String(localized: "Excellent")
        case "GOOD": return String(localized: "Bon")
        case "FAIR": return String(localized: "Moyen")
        case "POOR": return String(localized: "Faible")
        case "NO_SIGNAL": return String(localized: "Aucun signal")
        default: return nil
        }
    }
}

/// Bandeau « Appel en cours » quand l'écran d'appel est réduit (SOC-13).
struct ActiveCallBanner: View {
    @ObservedObject var callManager: CallManager
    @ObservedObject var liveKit: LiveKitClient

    init(callManager: CallManager) {
        _callManager = ObservedObject(wrappedValue: callManager)
        _liveKit = ObservedObject(wrappedValue: callManager.liveKit)
    }

    var body: some View {
        if let call = callManager.activeCall, !callManager.showCallScreen, call.isOutgoing || call.isAnswered {
            Button {
                Haptics.light()
                callManager.restoreCallScreen()
            } label: {
                HStack(spacing: SQSpace.sm) {
                    Image(systemName: call.hasVideo ? "video.fill" : "phone.fill")
                    Text(verbatim: call.handle)
                        .sqSingleLine()
                    if let since = liveKit.talkingSince {
                        Text(since, style: .timer)
                            .monospacedDigit()
                    } else if call.isOutgoing, liveKit.remoteJoinedAt == nil {
                        Text("Sonnerie…")
                    } else {
                        // Appel entrant déjà décroché : ça ne sonne plus, ça se connecte.
                        Text("Connexion…")
                    }
                }
                .font(SQType.subhead.weight(.semibold))
                .foregroundStyle(SQColor.onAccent)
                .padding(.horizontal, SQSpace.lg)
                .frame(minHeight: 44)
                .background(SQColor.brandRed, in: Capsule(style: .continuous))
                .sqShadowSoft()
            }
            .buttonStyle(SQPressButtonStyle())
            .padding(.horizontal, SQSpace.lg)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Appel en cours avec \(call.handle)"))
            .accessibilityHint("Revenir à l’appel")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("call.banner")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

#if os(iOS)
private struct PictureInPictureSourceView: UIViewRepresentable {
    let onResolve: @MainActor (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        onResolve(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        onResolve(uiView)
    }
}
#endif

/// Ce que l'écran d'appel dit du chiffrement. Un appel qui doit être chiffré ne passe jamais pour
/// « non chiffré » pendant qu'il se prépare (vu à l'essai croisé du 26/12) : sans vérification, il
/// est coupé, il ne continue pas en clair.
enum CallEncryptionState: Equatable {
    case verified, checking, none

    init(requiresE2EE: Bool?, isVerified: Bool) {
        self = isVerified ? .verified : requiresE2EE == true ? .checking : .none
    }

    var title: LocalizedStringKey {
        switch self {
        case .verified: return "Appel chiffré de bout en bout"
        case .checking: return "Vérification du chiffrement…"
        case .none: return "Appel non chiffré de bout en bout"
        }
    }

    var symbol: String {
        switch self {
        case .verified: return "lock.fill"
        case .checking: return "lock"
        case .none: return "lock.open"
        }
    }
}
