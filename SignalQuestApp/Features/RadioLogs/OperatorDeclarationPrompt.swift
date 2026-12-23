import SwiftUI

/// « Le déclarer ? » (OP-DECL-1 lot 2, textes de la planche web validée par Alexandre le
/// 25/11, les mêmes qu'Android) : posé sur les trois écrans qui identifient un relevé
/// (feuille, carte, file). Seul ce geste en direct y mène : la file hors ligne ne déclare
/// jamais.
struct OperatorDeclarationPromptModifier: ViewModifier {
    @ObservedObject var picker: RadioLogIdentifyPicker
    /// Faux quand la carte de choix est ouverte par-dessus : c'est elle qui propose (le
    /// sélecteur est partagé, une seule alerte doit partir).
    var isActive = true
    /// La même suite qu'une identification réussie.
    let onIdentified: (String) -> Void

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(
                get: { isActive && picker.declarationPrompt != nil },
                set: { if !$0 { picker.declarationPrompt = nil } }
            ),
            presenting: picker.declarationPrompt
        ) { prompt in
            Button(String(localized: "Déclarer \(prompt.operatorName) sur ce support")) {
                Task {
                    if let siteId = await picker.declare(prompt) { onIdentified(siteId) }
                }
            }
            Button("Choisir une autre antenne", role: .cancel) { picker.dismissDeclaration() }
        } message: { prompt in
            Text("Ton relevé montre que le nœud de ce support diffuse aussi \(prompt.operatorName). Tu peux le déclarer : il s’affiche tout de suite avec « Déclaré par la communauté », et la modération le relira.")
        }
    }

    private var title: Text {
        guard let prompt = picker.declarationPrompt else { return Text(verbatim: "") }
        return Text("\(prompt.operatorName) n’est pas encore connu sur ce support.")
    }
}

/// Porte la proposition « Le déclarer ? » d'un « C'est lui » refusé dans la liste : même alerte,
/// même sélecteur que la feuille d'identification, sans ouvrir celle-ci.
struct RadioLogDeclarationHost: View {
    @StateObject private var picker: RadioLogIdentifyPicker
    let pending: RadioLogsViewModel.PendingDeclaration
    let onIdentified: (String, String?) -> Void
    let onFailed: (String) -> Void
    @State private var didPresent = false

    init(
        pending: RadioLogsViewModel.PendingDeclaration,
        service: RadioLogsServicing,
        identify: IdentifyServicing,
        antennas: AntennasServicing,
        onIdentified: @escaping (String, String?) -> Void,
        onFailed: @escaping (String) -> Void
    ) {
        self.pending = pending
        self.onIdentified = onIdentified
        self.onFailed = onFailed
        _picker = StateObject(wrappedValue: RadioLogIdentifyPicker(service: service, identify: identify, antennas: antennas))
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .operatorDeclarationPrompt(picker: picker) { siteId in
                onIdentified(siteId, picker.declarationNotice)
            }
            .task {
                guard !didPresent else { return }
                didPresent = true
                picker.presentDeclaration(pending.offer, request: pending.request, site: pending.site)
            }
            .onChange(of: picker.submitError) { message in
                if let message { onFailed(message) }
            }
    }
}

extension View {
    /// Propose de déclarer l'opérateur manquant quand identify/direct le permet.
    func operatorDeclarationPrompt(
        picker: RadioLogIdentifyPicker,
        isActive: Bool = true,
        onIdentified: @escaping (String) -> Void
    ) -> some View {
        modifier(OperatorDeclarationPromptModifier(picker: picker, isActive: isActive, onIdentified: onIdentified))
    }
}
