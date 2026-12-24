import SwiftUI
import AuthenticationServices

struct SignupView: View {
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var challenge = MobileChallengePresenter()
    @State private var submission: Task<Void, Never>?
    @State private var submissionID: UUID?
    @State private var challengeError: String?

    @State private var email = ""
    @StateObject private var username = UsernameAvailabilityModel()
    @State private var password = ""
    @State private var acceptedTerms = false
    @State private var appeared = false
    @State private var pendingAppleConsent: PendingAppleConsent?
    @FocusState private var focus: Field?

    private enum Field { case username, email, password }

    private struct PendingAppleConsent: Identifiable {
        let id = UUID()
        let identityToken: String
        let fullName: String?
    }

    private static let passwordRuleID = "passwordRule"

    var body: some View {
        ScrollViewReader { scroll in
            form
                // Le clavier s'arrête sous le champ actif : la règle, juste après, resterait cachée.
                // En très grand texte, la remonter pousserait le champ hors de l'écran.
                .task(id: focus) {
                    guard focus == .password, !dynamicTypeSize.isAccessibilitySize else { return }
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(SQMotion.resolve(.easeOut(duration: 0.2), reduceMotion)) {
                        scroll.scrollTo(Self.passwordRuleID, anchor: .bottom)
                    }
                }
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                HStack {
                    Spacer(minLength: 0)
                    SQIconButton("xmark", label: "Fermer", identifier: "auth.signup.close") { dismiss() }
                }
                AuthHeader(title: String(localized: "Créer un compte"),
                           message: String(localized: "Gratuit. Tes mesures et tes points te suivent, sur iPhone comme sur Android."),
                           showsLogo: false)
                    .sqAuthAppear(appeared)

                Group {
                    // Toujours actif : un nouveau compte Apple passe par « Une dernière
                    // étape », qui demande le consentement (UXP-12).
                    SignInWithAppleButton(.signUp) { request in
                        request.requestedScopes = [.fullName, .email]
                    } onCompletion: { result in
                        handleAppleSignIn(result)
                    }
                    .signInWithAppleButtonStyle(SQOledPalette.appleButtonStyle(colorScheme))
                    .frame(height: 50)
                    .clipShape(Capsule(style: .continuous))
                    .disabled(session.isBusy || submissionID != nil || challenge.isBusy)
                    .accessibilityLabel("S’inscrire avec Apple")

                    AuthOrDivider()

                    AuthFieldGroup {
                        // Identité membre v1 : le nom d'utilisateur est obligatoire, sans « @ » ;
                        // le nom affiché, facultatif, se propose plus tard.
                        AuthFieldRow("Nom d’utilisateur", isFocused: focus == .username,
                                     isError: username.isNegative || session.handleErrorMessage != nil) {
                            UsernameTextField(text: $username.input, identifier: "auth.signup.username", contentType: nil)
                                .submitLabel(.next)
                                .focused($focus, equals: .username)
                                .onSubmit { focus = .email }
                        } onTap: { focus = .username }
                        VStack(alignment: .leading, spacing: SQSpace.xxs) {
                            if let refusal = session.handleErrorMessage {
                                Label(refusal, systemImage: "xmark")
                                    .font(SQType.caption(.semibold))
                                    .foregroundStyle(SQColor.dangerInk)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityIdentifier("auth.signup.usernameRefusal")
                                    .sqAnnounce(refusal)
                            } else {
                                UsernameStatusLine(model: username)
                            }
                            Text("Unique et public : c’est par lui qu’on te trouve et qu’on te mentionne. Ton profil : \(UserHandle.profileLink(previewHandle))")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, SQSpace.md2)
                        .padding(.bottom, SQSpace.sm2)
                        AuthFieldDivider()
                        AuthFieldRow("E-mail", isFocused: focus == .email) {
                            TextField("E-mail", text: $email, prompt: SQFormPrompt.text("nom@exemple.fr"))
                                .textInputAutocapitalization(.never)
                                .keyboardType(.emailAddress)
                                .textContentType(.username)
                                .autocorrectionDisabled()
                                .submitLabel(.next)
                                .focused($focus, equals: .email)
                                .onSubmit { focus = .password }
                                .accessibilityLabel("E-mail")
                                .accessibilityIdentifier("auth.signup.email")
                        } onTap: { focus = .email }
                        // L'erreur du serveur porte presque toujours sur l'adresse :
                        // elle s'affiche juste sous ce champ.
                        if let error = challengeError ?? session.errorMessage {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.dangerInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, SQSpace.md2)
                                .padding(.bottom, SQSpace.sm2)
                                .accessibilityIdentifier("auth.signup.error")
                                .sqAnnounce(error)
                        }
                        AuthFieldDivider()
                        AuthFieldRow("Mot de passe", isFocused: focus == .password) {
                            AuthPasswordInput(label: "Mot de passe", text: $password, contentType: .newPassword,
                                              identifier: "auth.signup.password")
                                .submitLabel(.done)
                                .focused($focus, equals: .password)
                        } onTap: { focus = .password }
                    }

                    AuthPasswordRuleLine(password: password, isEditing: focus == .password)
                        .accessibilityIdentifier("auth.signup.passwordRule")
                        .id(Self.passwordRuleID)

                    AuthConsentCheckbox(isOn: $acceptedTerms, identifier: "auth.signup.terms")

                    Text("Tu pourras ajouter un nom affiché dans tes réglages.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GradientButton("Créer mon compte", isBusy: session.isBusy || submissionID != nil) {
                        // `canSubmit` exige déjà `acceptedTerms` : on transmet
                        // la valeur réelle plutôt qu'un `true` littéral, pour
                        // qu'un futur contournement de la validation n'aboutisse
                        // pas à enregistrer un consentement qui n'a pas eu lieu.
                        submit()
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("auth.signup.submit")

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SQSpace.xs) { loginQuestion; loginButton }
                        VStack(spacing: 0) { loginQuestion; loginButton }
                    }
                    .frame(maxWidth: .infinity)
                }
                .sqAuthAppear(appeared, delay: 0.08)
            }
            .padding(.horizontal, SQSpace.xl)
            .padding(.vertical, SQSpace.lg)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .signalQuestHeroBackground()
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            appeared = true
            // L'erreur est globale à la session : sans cela, celle d'une connexion
            // ratée s'afficherait déjà sous le champ Email à l'ouverture.
            session.errorMessage = nil
            session.handleErrorMessage = nil
            // Sans compte : la route publique, qui ne dit rien d'un éventuel titulaire.
            username.check = { [users = services.users] in try await users.checkPublicHandleAvailability($0) }
        }
        .onChangeCompat(of: username.input) { _, _ in session.handleErrorMessage = nil }
        .mobileChallenge(using: challenge)
        .onDisappear { cancelSubmission() }
        .onChangeCompat(of: session.state) { _, state in
            guard case .loggedOut = state else { cancelSubmission(); return }
        }
        .sqPresent(item: $pendingAppleConsent) { credential in
            AppleTermsConsentSheet(identityToken: credential.identityToken, fullName: credential.fullName) {
                pendingAppleConsent = nil
            }
        }
    }

    private var loginQuestion: some View {
        Text("Déjà un compte ?")
            .font(SQType.callout)
            .foregroundStyle(SQColor.ink2)
    }

    private var loginButton: some View {
        Button { dismiss() } label: {
            Text("Se connecter")
                .font(SQType.callout(.bold))
                .foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("auth.signup.login")
    }

    private func submit() {
        guard canSubmit else { return }
        let id = UUID(), email = trimmedEmail, handle = username.normalized, password = password, terms = acceptedTerms
        submissionID = id
        challengeError = nil
        submission = Task {
            defer { if submissionID == id { submissionID = nil; submission = nil } }
            do {
                let context = try session.beginPublicForm()
                let proof = try await challenge.request(origin: AppConfig.current.appBaseURL, action: .signup,
                    language: locale.language.languageCode?.identifier ?? "en", theme: colorScheme == .dark ? "dark" : "light")
                guard !Task.isCancelled, submissionID == id else { return }
                await session.signup(email: email, password: password, handle: handle, acceptedTerms: terms,
                                     proof: proof, context: context)
            } catch {
                guard !Task.isCancelled, submissionID == id else { return }
                challengeError = error.userFacingMessage
            }
        }
    }

    private func cancelSubmission() {
        submissionID = nil
        submission?.cancel()
        submission = nil
        challenge.cancel()
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Aperçu du lien de profil sous le champ, avant toute saisie valide.
    private var previewHandle: String {
        let value = username.normalized
        return value.isEmpty ? String(localized: "ton-nom") : value
    }

    /// « S'inscrire avec Apple » : Apple crée le compte à la 1re autorisation
    /// (ou connecte si l'identité existe déjà). Même flux que sur l'écran de login.
    private func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                session.errorMessage = String(localized: "Jeton Apple manquant. Réessaie.")
                return
            }
            let fullName = [credential.fullName?.givenName, credential.fullName?.familyName]
                .compactMap { $0 }
                .joined(separator: " ")
            // Un nouveau compte naît avec son nom d'utilisateur : sans nom valide saisi ici, le
            // consentement n'est pas transmis et l'étape « Une dernière étape » le demande.
            let handle = username.canSubmit ? username.normalized : nil
            Task {
                let outcome = await session.signInWithApple(
                    identityToken: identityToken,
                    fullName: fullName.isEmpty ? nil : fullName,
                    handle: handle,
                    acceptedTerms: acceptedTerms && handle != nil
                )
                // Nom refusé : le message s'affiche sous le champ de cette page.
                if case .requiresTerms = outcome {
                    pendingAppleConsent = PendingAppleConsent(identityToken: identityToken,
                                                              fullName: fullName.isEmpty ? nil : fullName)
                }
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            session.errorMessage = String(localized: "Connexion Apple impossible. Réessaie.")
        }
    }

    private var canSubmit: Bool {
        !trimmedEmail.isEmpty &&
        username.canSubmit && session.handleErrorMessage == nil &&
        PasswordPolicy.isValid(password) &&
        acceptedTerms &&
        !session.isBusy && submissionID == nil && !challenge.isBusy
    }
}
