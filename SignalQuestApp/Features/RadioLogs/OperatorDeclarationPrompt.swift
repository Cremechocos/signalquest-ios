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
