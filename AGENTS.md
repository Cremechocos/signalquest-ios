# SignalQuest iOS — consignes du projet

> Point d’entrée Codex (GPT-6 Astra) et référence commune aux agents.
> Répondre en français, exécuter le travail demandé jusqu’à validation et préserver les changements concurrents.
> Le modèle reste celui sélectionné dans la tâche. Les instructions utilisateur priment sur les recommandations de skills.
> Détail : `README.md` (meilleure source), `docs/ios-quality-gates.md`,
> `docs/backend-ios-additive-routes.md`, `DESIGN.md`.

## Projet
- App **SwiftUI-first + interop UIKit**. Entrée : `@main struct SignalQuestApp`
  (`SignalQuestApp/SignalQuestApp.swift`) → `AppDelegate` UIKit via
  `@UIApplicationDelegateAdaptor` (`SignalQuestApp/Core/Push/AppDelegate.swift`,
  `FirebaseApp.configure()`). Pas de SceneDelegate. Cible **iOS 16.0**,
  **Swift 6.0**, iPhone + iPad. Langue de dev : **français**.
- Bundle id `fr.signalquest.ios` (Staging → `.beta`).
- Dépendances **SPM uniquement** (pas de CocoaPods/Carthage) : LiveKit
  (appels), Firebase (**Messaging + Crashlytics** seulement — Analytics
  retiré volontairement). Versions exactes dans `project.yml` et les résolutions SPM ; ne pas figer les comptages de fichiers dans les consignes.

## ⚠️ XcodeGen fait autorité
- Le `.xcodeproj` est **généré** par XcodeGen depuis **`project.yml`** (la source
  de vérité, git-suivie). Le `.pbxproj` est aussi committé mais **régénéré** :
  **n'édite jamais le `.pbxproj` à la main** — modifie `project.yml` puis lance
  `xcodegen generate`.
- Les lignes `FirebaseMessaging` / `FirebaseCrashlytics` de `project.yml` doivent
  rester déclarées explicitement, sinon la régénération casse le lien (noté en
  commentaire dans le fichier).

## Build / test (commandes du dépôt)
- **Chemin préféré** : le runner du repo
  `ci_scripts/run_ios_quality_gates.sh [debug|staging|release|all]`
  (tests iPhone + iPad + couverture via `check_coverage.sh`).
- Build direct :
  ```
  xcodebuild build -project SignalQuest.xcodeproj -scheme SignalQuest \
    -configuration Debug -destination 'platform=iOS Simulator,name=SQ-Test' \
    CODE_SIGNING_ALLOWED=NO
  ```
- Test direct : `xcodebuild test -project SignalQuest.xcodeproj -scheme SignalQuest -destination 'platform=iOS Simulator,name=SQ-Test'`.
- ⚠️ Deux schemes : **`SignalQuest`** et **`SignalQuest Beta`** (avec un espace).
- **Aucun** SwiftLint / SwiftFormat — style par convention. Pas de Fastlane/Makefile.
- Les destinations ci-dessus sont des exemples : le runner accepte `SQ_IPHONE_DESTINATION` et `SQ_IPAD_DESTINATION`. Le mode `debug` utilise par défaut une sélection UI rapide ; `SQ_UI_SCOPE=full` et le mode `all` couvrent la suite complète, avec des tests pouvant être ignorés faute de prérequis. Rapporter les skips.
- Avant de supposer une destination, vérifie les runtimes installés
  (`xcrun simctl list runtimes`) — l'environnement a connu des dérives Xcode 26/27.

## Publication TestFlight
- Une build TestFlight part **toujours d’un commit de `main`** (décision d’Alexandre du 20/12). Ordre : fusionner la PR de la branche (avec son accord), puis monter `CURRENT_PROJECT_VERSION` dans `project.yml` (toutes les occurrences, puis `xcodegen generate`) par un commit poussé sur `main`, puis archiver ce commit.
- Jamais d’archive depuis une branche de fonctionnalité : `main` ne porterait pas la build distribuée. Les 208 à 213 étaient parties de la branche de la PR #42, rattrapée par sa fusion le 20/12.
- Archiver depuis un worktree propre dont `HEAD` est le commit poussé, envoyer les dSYM à Crashlytics, puis noter le numéro de build, le commit et l’heure dans la PR ou le compte rendu.
- Xcode Cloud (depuis le 21/12) : le flux « Default » ne part plus d’un push sur `main`, mais d’une étiquette `build-N` poussée sur le commit de version. Xcode Cloud remplace le numéro du projet par son propre compteur : avant l’étiquette, « Numéro du prochain build » doit valoir N dans App Store Connect (Xcode Cloud ▸ Réglages), sinon `ci_pre_xcodebuild.sh` arrête l’archive. Pas de `[skip ci]` dans le commit étiqueté. Une archive locale reste possible, mais jamais avec un numéro que Xcode Cloud a déjà pris : remonter ensuite son compteur.
- Ne jamais soumettre à la revue App Store : la validation dans App Store Connect reste à Alexandre.

## Architecture
- Sous `SignalQuestApp/` : `Core/` (Networking, Security/Keychain, Realtime/LiveKit, Push, Cache),
  `Features/` (SwiftUI), `Models/` (Codable), `Services/` (agrégés
  par `AppServices.swift`, injectés en `@EnvironmentObject`), `Design/` (design
  system préfixé `SQ*`, « SignalQuest Crème »).
- Réseau : `APIClient` maison sur **URLSession** (pas d'Alamofire). Auth **par
  cookie** (`auth_token`, stocké Keychain, rejoué en `Cookie:`) ; coalescence des
  refresh sur 401. URLs via `AppConfig.swift` (clés Info.plist `SQ_API_BASE_URL` /
  `SQ_APP_BASE_URL` ; prod `api.signalquest.fr` / `signalquest.fr`).
- Persistance : **SwiftData sur iOS 17+**, repli JSON durable sur iOS 16 pour les sauvegardes speedtest (`SpeedtestService.swift`), **Keychain** pour auth/clés E2EE et caches fichiers. Préserver les deux chemins et leur migration. Les sessions de couverture n’ont plus d’envoi : seule leur archive locale reste lisible (`SessionsService.swift`).

## Landmines
- **Garde-fou d'environnement** : `ci_scripts/validate_build_environment.sh`
  (phase pré-build) **échoue** si un build Staging/Beta pointe vers la prod, ou si
  Staging garde les hôtes placeholder `.invalid`. Ces placeholders sont
  **volontaires** — un Beta doit les surcharger ; l'échec dans cet état est normal.
- **Feature flags = constantes compile-time** (`enum SQFeatures` dans
  `AppConfig.swift`), pas de remote config. Pour changer, on modifie la constante
  et on recompile.
- **Secrets non commités** : `GoogleService-Info.plist` (git-ignoré, fourni hors
  repo), clés `.p8`, `.env*`, `TestArtifacts/`. Ne jamais hardcoder de secret.
- **iOS ne lit pas les métriques radio** (RSRP/PCI/Cell ID… impossibles) — c'est
  **volontaire** : tech grossière seulement, le détail radio vient du serveur.
  Ne tente pas d'ajouter du scan modem.
- Dans les `.xcconfig`, l'idiome `https:/$()/host` échappe le `//` — **ne pas le
  « corriger »**.


## Produit, design et preuves
- Lire `PRODUCT.md`, `DESIGN.md` et `.impeccable/design.json` avant les modifications visuelles. Identité iOS : SignalQuest Crème ; ne pas importer automatiquement la charte Halo web ou les skins Android.
- Réutiliser `SignalQuestApp/Design/` et les assets. Respecter `SQColor.onAccent`, `onInk`, `accentInk` et `dangerInk`, les modes clair/sombre/OLED/terrain, Dynamic Type, VoiceOver, Reduce Motion et les cibles de 44 pt.
- Les catalogues `.xcstrings` contiennent du français et de l’anglais. Vérifier les clés touchées et les parcours iPhone/iPad dans les deux langues ; la présence d’une traduction ne prouve pas la qualité du rendu.
- Pour une demande d’audit exhaustif, finir l’audit et consigner les preuves avant le plan de correction. Lire les rapports/plan existants, vérifier leur état dans le code ; ne pas recopier leurs compteurs comme des résultats actuels.
- Mesures réseau : octets et temps réellement mesurés, unités et méthodes explicites ; distinguer affichage live, résultat final, persistance et réponse serveur. Ne pas déduire un réseau observé de la SIM seule.
- Pour les parcours E2EE, permissions, push ou arrière-plan, distinguer les preuves unitaires, simulateur et appareil physique. Un build local ne prouve pas une distribution TestFlight.
- Vérifier l’autorisation de session avant commit, push, publication TestFlight/App Store ou modification de production ; préparer les éléments vérifiés avant un éventuel accord final.
