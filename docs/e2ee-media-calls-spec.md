# Chiffrement de bout en bout complet — spécification commune (v2)

> Statut : **proposition v0.4.43**, à valider par les sessions iOS, Android et
> serveur (qui porte aussi le web) avant tout développement. Le chantier
> démarre au plan 3. Son **jalon A**, des appels chiffrés de bout en bout sur
> iOS, Android et le web, est la condition de la bêta TestFlight iOS des
> appels chiffrés (décision produit du 30/09, §16) ; une bêta intermédiaire,
> le nouveau chiffrement fermé, la précède (décision du 01/10).
>
> - v0.1 (30/09/2026) : première rédaction (plan 2, Lot 6).
> - v0.2 (30/09/2026) : révisée après une relecture de sécurité indépendante.
>   Ajouts : chaîne de confiance des appareils et des membres, récupération
>   limitée à son propre compte, section « Propriétés de sécurité », franking
>   refait, appels authentifiés et réglages LiveKit figés, surfaces fermées par
>   défaut, annexe « octets sur le fil » conforme au code et aux vecteurs.
> - v0.3 (30/09/2026) : retours des sessions serveur et Android, décisions
>   produit du 30/09.
>   - Décisions produit : clés créées par les appareils, appels, navigateurs
>     sur demande, pas de revue externe, messages programmés (§18).
>   - Serveur :
>     - enveloppes d'époque gardées en ligne témoin au lieu d'être
>       supprimées ;
>     - signalement en deux parties, l'une en clair, l'autre scellée ;
>     - le serveur ne refuse que les capacités qu'il voit ;
>     - `callId` choisi par l'appelant ;
>     - nouvelles clés JSON pour les appels ;
>     - numéro d'époque « +1 strict » ;
>     - manifeste d'époque défini (§3.5) ;
>     - historique d'appartenance ;
>     - purge signée des blobs ;
>     - `serverTag` canonique.
>   - Android :
>     - UIK logicielle ;
>     - rôle de StrongBox ;
>     - Android 11 et moins ;
>     - forme low-S imposée ;
>     - document de capacités signé par l'appareil (§12) ;
>     - réglages LiveKit tous explicites et marqueur « non chiffré » à
>       prouver ;
>     - liste d'emoji figée ;
>     - surfaces Android.
>   - Nouveautés :
>     - jalons A et B (§16) ;
>     - tickets du jalon A (annexe C) ;
>     - estimation mise à jour (annexe B).
> - v0.3.1 (30/09/2026) : questions 6 à 10 du §18 tranchées. Elles portent
>   sur les anciennes conversations, l'app sans v2, l'outil de modération,
>   l'origine statique du web (après la bêta) et la taille des médias.
> - v0.4 (30/09/2026) : tous les formats du jalon A écrits à l'octet
>   (annexe D), préalable aux vecteurs de référence. Ajustements imposés par
>   les SDK LiveKit :
>   - un appel garde son époque ;
>   - aucune piste publiée ni rendue avant la vérification ;
>   - canal de données chiffré obligatoire ;
>   - SIF neutralisé.
>
>   Aussi :
>   - trois vecteurs réémis en forme low-S ;
>   - compatibilité des apps installées (§16) ;
>   - critère d'ouverture des verrous (§17) ;
>   - `e2eeV2.signatureB64` au lieu de `signature`.
> - v0.4.1 (30/09/2026) : routes du jalon A proposées (annexe E), à valider
>   par la session serveur ; empreintes de référence des vecteurs.
> - v0.4.2 (30/09/2026) : preuve de jonction précisée pour l'interopérabilité
>   (renvoi aux nouveaux arrivants, vérifications, preuve invalide, lien entre
>   identité et appareil) ; fin d'un appel au plus tard à l'enregistrement
>   d'une époque plus récente (§10.3, §10.4).
> - v0.4.3 (30/09/2026) : après la relecture du code serveur et du SDK
>   Android.
>   - L'identité LiveKit d'un appel chiffré est celle de l'appareil,
>     `<userId>.<deviceId>`, et non plus celle du compte (§10.4, D.11).
>   - `409 CALL_NONCE_TAKEN` pour un `callNonce` déjà vu (§10.1).
>   - Relais de `e2eeV2` précisé : chaîne JSON dans FCM, flux SSE des appels,
>     notification de transfert (E.4).
>   - Vecteur `call-join-proof-v1` réémis avec une identité d'appareil.
>   - Adressage des preuves : une optimisation seulement, les paquets chiffrés
>     étant diffusés (§10.4).
>   - Limite écrite : l'émetteur d'un paquet chiffré est déclaré par lui-même
>     (§10.4).
>   - Preuve rediffusée à 0, 1, 2, 4 et 7 secondes, et paquet chiffré d'un
>     émetteur pas encore annoncé ignoré, après le banc local (§10.4).
> - v0.4.4 (01/10/2026) : réponses aux seize questions du serveur sur son
>   chiffrage du jalon A (annexe E, §12, §14). Corps des requêtes d'appel,
>   contrôles du descripteur par le serveur, capacités par document signé
>   seulement, jetons push liés à l'appareil, retrait de l'appareil approuvé,
>   liste des messages v2, rapports pour l'outil hors ligne, genèse d'une
>   conversation migrée, apps publiées face à la v2. Proposés, en attente de
>   la décision d'Alexandre : transfert d'un appel chiffré indisponible au
>   jalon A.
> - v0.4.5 (01/10/2026) : la plateforme du nouvel appareil entre dans ce que
>   l'utilisateur compare à l'approbation (QR v3, code SAS), ensemble fermé des
>   plateformes, refus par l'approbateur et par le serveur (§2.3, D.2, D.13,
>   E.0). Accord des sessions serveur, Android et web.
> - v0.4.6 (01/10/2026) : après une relecture de sécurité indépendante du code
>   iOS de la chaîne de confiance. Les navigateurs ne détiennent jamais l'UIK
>   (§2.7, D.1). Code SAS en mise en gage puis révélation (D.13). Code de
>   proximité dérivé de l'empreinte. Chaîne des listes servie depuis la
>   version épinglée (D.3, E.1). Vérification de l'UIK de son propre compte
>   sur un nouvel appareil (§2.3). Bundle de récupération signé par l'UIK
>   (§2.8). Lecture stricte des lignes de liste et du base64 des clés.
>   Appels, après une seconde relecture : jonction tardive bornée à 12 heures,
>   appel terminé jamais rejoint, fin d'un appel chiffré à une reconnexion
>   complète, chiffrement que le serveur ne peut pas retirer, média coupé avant
>   tout aller-retour réseau, pistes publiées muettes jusqu'au chiffreur prêt,
>   pistes distantes reçues seulement d'un participant prouvé, nom affiché
>   d'après l'utilisateur prouvé, marqueur SIF remplacé par 32 octets
>   aléatoires après chaque jonction, états des chiffreurs gardés à une
>   reconnexion rapide (§10.1, §10.3, §10.4). Accord des sessions Android et
>   web ; avis du serveur attendu.
> - v0.4.7 (01/10/2026) : le manifeste d'époque passe au format 2 et engage
>   l'état d'appartenance sur lequel repose sa liste de destinataires (§3.5,
>   D.4, D.6). Il fixe ainsi la fin de la genèse, dont les règles
>   d'autorisation ont besoin. Un seul manifeste d'époque 1 par conversation,
>   synchronisation de la chaîne avant tout refus, numéro qui ne recule pas,
>   destinataires membres de l'état, `409 E2EE_MEMBERSHIP_STALE` pour une
>   époque fondée sur un état dépassé, genèse de migration dans la confiance
>   v1 (§14). Précisions d'Android et du web ; avis du serveur attendu.
>   Vecteurs `epoch-manifest-v2` et `epoch-binding-v1`. Puis, après une
>   relecture indépendante du code iOS : numéros bornés, âge d'une époque
>   compté depuis son acceptation locale, liaison à la longueur de la genèse,
>   genèse revérifiée à chaque relecture, clé vérifiée pour l'envoi et les
>   appels, migration idempotente, réponses en JSON strict, limite du premier
>   contact écrite (§3.1, §3.3, §3.5, §12, §14, E.2). Puis, pour le texte v2 :
>   enveloppe transportée à clés exactes et entiers en chaînes, chiffré sur un
>   palier de bourrage, charge bornée pour que l'enveloppe tienne en 512 Kio,
>   accusé d'envoi, liste et lecture des messages, renvoi à l'identique et
>   rechiffrement sur refus d'époque (D.7, E.0, E.3). Vecteur
>   `message-envelope-v2` complété par l'enveloppe transportée. Après les
>   avis du web et d'Android : corps d'envoi en JCS à l'octet, grammaire des
>   entiers en ASCII, base64 défini par le réencodage, `fk` gardé au
>   rechiffrement, doublon et équivoque définis par le `frankTag`, conflit
>   tenu pour une remise, ordre des contrôles, compteur jamais sous ce que la
>   liste montre, trous évalués une fois la liste rattrapée (D.7, E.3, §18).
>   Puis, après une relecture indépendante du code iOS du lot 5 : instants et
>   séquences bornés à 2⁵³ − 1, rechiffrement local d'un envoi dont l'époque
>   a été remplacée, expiration des éphémères à l'heure signée de l'émetteur,
>   membres partis acceptés seulement en vol, rotation dès un retrait ou un
>   départ connu, identités gardées à vie, époques sautées relues, signature
>   vérifiée avant toute question d'époque, taille du signalement (§3.3, §3.4,
>   D.7, D.8, D.10, E.2, E.3). Puis : miroir de l'extension de notification
>   sans clé privée d'appareil, lecture d'une enveloppe au cookie seul, avec sa
>   conversation (§2.6, E.3). Puis, après deux relectures indépendantes :
>   entrée du miroir liée au compte et à la session, retirée avant toute
>   opération de la messagerie v2 et réécrite après succès dans l'ordre des
>   opérations, inutilisable après 24 heures ; départs vérifiés par
>   l'extension ; un message montré une fois au plus par activation du
>   miroir, retenu d'un seul geste, et, avec l'aperçu complet, jamais signé
>   il y a plus de 48 heures ; aucun texte
>   d'éphémère, d'édition ou de suppression ; aucune clé d'époque en mode
>   « expéditeur seulement », dont les limites sont écrites ; lecture
>   d'enveloppe réservée aux membres, sans effet de bord, jamais mise en
>   cache (§2.6, E.3).
> - v0.4.8 (01/10/2026) : accord du serveur sur la v0.4.6, la v0.4.7 et E.3,
>   avec ses précisions : relais du SAS v3 à usage unique, navigateurs qui ne
>   reçoivent ni n'émettent rien de la chaîne de confiance, bundle de
>   récupération vérifié par le serveur, acceptation d'une époque et
>   changement d'appartenance sérialisés, genèse idempotente à l'octet,
>   portée du compteur et séquences de la liste (§2.7, §2.8, D.13, E.0 à
>   E.3). Aucun vecteur ne change.
> - v0.4.9 (01/10/2026) : changement de numéro de sécurité vu par un contact.
>   Le nouveau numéro est montré sans que la nouvelle UIK soit crue. Tant que
>   l'utilisateur ne l'a pas acceptée, rien n'est envoyé à ce compte et il
>   n'est jamais exclu en silence d'une nouvelle époque ; il en va de même
>   pour tout membre dont le paquet est refusé. Elle n'est épinglée qu'à la
>   demande de l'utilisateur, si c'est encore celle dont le numéro a été
>   montré, après une relecture du paquet sans `sinceVersion`. Force du numéro
>   précisée : environ 100 bits par personne. Le serveur ignore un
>   `sinceVersion` qui dépasse la version courante de la liste (§2.4, E.1).
>   Aucun vecteur ne change.
> - v0.4.10 (01/10/2026), après les retours du web et du serveur :
>   épinglage en comparaison-échange atomique, relu par chaque contexte d'un
>   appareil (onglet, extension, processus) avant d'envoyer, de faire tourner
>   ou de créer une époque ; dans un navigateur, une UIK changée ne s'accepte
>   jamais sans vérification, et un premier contact y reste en confiance au
>   premier usage (limite écrite au §0) ; épingles perdues avec les clés d'un
>   navigateur effacé ; champ facultatif `memberListVersions` à la création et
>   à la rotation d'une époque (§0, §2.4, §2.7, E.0, E.2). Question ouverte :
>   épingles transmises au navigateur à son approbation (§18). Aucun vecteur
>   ne change.
> - v0.4.11 (01/10/2026), après deux relectures indépendantes du
>   signalement iOS : la version affichée de chaque message signalé part
>   toujours, puis son original et ses éditions intermédiaires tant que le
>   rapport tient, pour que la modération lise ce que le signaleur a vu sans
>   qu'un message trop modifié devienne insignalable ; un message supprimé
>   par son auteur ou un éphémère expiré n'est plus signalable et part de
>   l'appareil avec ses éditions, et une édition expirée cesse de compter ;
>   la route d'administration rend les données d'envoi dont l'outil a besoin
>   pour recalculer `frankTag`, et marque `unverifiable` une enveloppe qu'il ne
>   retrouve pas ; quota de signalements sur 24 heures glissantes en 429
>   `E2EE_REPORT_QUOTA`, rapport trop grand en 400 `E2EE_REPORT_TOO_LARGE`
>   (§11, §16, D.8, E.0, E.3), après accord du serveur. Aucun vecteur ne
>   change.
> - v0.4.12 (01/10/2026) : vecteur `capability-intersection-v1`, produit par
>   iOS (§12, §15) : appareils pris en compte, versions, `kind` et fonctions
>   communs, ou capacité indisponible ; dix cas, dont l'exclusion des
>   navigateurs, la mise à l'écart, un membre sans appareil certifié et un
>   membre refusé. Précision : un document de 90 jours pile ne compte plus
>   (« moins de 90 jours »). Aucun autre vecteur ne change.
> - v0.4.13 (01/10/2026), proposition : un appel chiffré se décroche et se
>   rejoint écran verrouillé (décision produit du 01/10). La clé de signature
>   de l'appareil est utilisable dès le premier déverrouillage après le
>   démarrage ; la clé d'accord et l'UIK restent soumises au déverrouillage ;
>   la clé de l'époque courante suit la règle des aperçus (§2.6). Aucun
>   vecteur ne change.
> - v0.4.43 (27/12/2026) : reprise d'un appel chiffré après une coupure (§10.3,
>   §10.4, §10.6, D.11). L'app quitte la salle et rejoint le même appel, avec une
>   preuve neuve, au lieu d'y mettre fin. Décision d'Alexandre du 26/12, texte
>   accordé par les quatre sessions. Clé d'accord logicielle sous Android 12 et
>   12L avant KeyMint (§2.6), constaté par la session Android le 28/12. Délai de
>   preuve porté de 10 à 30 secondes (§10.6, « Personne sans preuve ») :
>   décision d'Alexandre du 28/12.
> - v0.4.42 (23/12/2026) : attente du remplissage (§10.4). Les 5 et 10 secondes
>   ne comptent que le temps où des paquets de la piste arrivent : une coupure
>   de réseau ne met plus fin à un appel chiffré. Décision d'Alexandre du
>   23/12, pour iOS et Android.
> - v0.4.41 (23/12/2026) : sélecteur d'apps (§13). L'instantané n'est masqué que si
>   le membre a verrouillé l'app ou protégé la conversation. Android ne masque déjà
>   que les conversations protégées.
> - v0.4.40 (23/12/2026) : remplissage du serveur média (§10.4). Un micro coupé
>   ou une personne qui part ne met plus fin à un appel chiffré. Constaté puis
>   accordé par les sessions iOS et Android.
> - v0.4.39 (20/10/2026), proposition : réactions chiffrées, avancées du
>   jalon B à la demande d'Alexandre (D.16). Enveloppe v3, avec deux champs
>   signés, `delivery` (`message` ou `annotation`) et `notifyUserId`. Une
>   annotation n'est ni un dernier message, ni un non-lu ; une réaction ne
>   notifie que l'auteur du message visé (décision produit du 20/10). Kind
>   `REACTION` en charge v2, emoji contrôlé par la liste d'Unicode 15.1, dont
>   l'empreinte est publiée. Nouveaux vecteurs `message-envelope-v3`,
>   `content-payload-v2-reaction` et `emoji-rgi-15.1`.
> - v0.4.38 (12/10/2026), proposition : confirmation des clés d'époque
>   restaurées par le manifeste signé de leur époque (`GET …/epochs/{n}/manifest`),
>   époque alors acceptée comme à la découverte, fenêtre de 24 heures partant
>   de cette confirmation, conversation relue depuis le début (§2.8, §3.4).
>   Aucun vecteur ne change.
> - v0.4.37 (06/10/2026), proposition : « le membre le plus ancien » du
>   successeur désigné avant une suppression de compte est défini par la
>   chaîne signée (dernière arrivée, D.4). Aucun vecteur ne change.
> - v0.4.36 (06/10/2026), proposition : sur iOS, les appels d'une
>   conversation chiffrée vont dans les Récents de l'app Téléphone, comme les
>   autres (décision produit, §10.5). Aucun vecteur ne change.
> - v0.4.35 (05/10/2026), proposition, arrêtée avec le serveur : signatures
>   passées d'un appareil révoqué depuis, vérifiées par ses certificats
>   (nouvelle route `…/devices/{deviceId}/certificates`, §2.8). Aucun vecteur
>   ne change.
> - v0.4.34 (05/10/2026), proposition : lien universel dans le QR
>   d'approbation, charge dans le fragment (D.13) ; clés d'époque restaurées
>   provisoires jusqu'à l'engagement du manifeste signé (§2.8). Aucun vecteur
>   ne change.
> - v0.4.33 (05/10/2026), proposition : réseau partagé pendant un appel,
>   volontaire et coupé par défaut (décision produit), paquet `radio_data`
>   attribué par l'émetteur de la SFU ou par l'identité qu'il nomme si elle
>   est prouvée (D.11). Aucun vecteur ne change.
> - v0.4.32 (05/10/2026), proposition, apprise de la recette croisée iOS
>   et web : à la découverte d'une conversation, les époques antérieures
>   dont l'appareil est destinataire s'ouvrent aussi (§3.4). Aucun vecteur
>   ne change.
> - v0.4.31 (05/10/2026), proposition, arrêtée avec le serveur : période
>   mixte, création v1 chiffrée permise seulement si un participant n'a pas
>   de v2, jamais en repli pour un pair déjà épinglé (§14.4) ; genèse,
>   création v2 et `ADD` refusés pour un membre sans v2 ; le dernier
>   administrateur ne peut pas non plus se rétrograder sans successeur ; un
>   seul tête-à-tête par paire de comptes (`E2EE_DIRECT_CONVERSATION_EXISTS`) ;
>   `version-policy` lisible par le web. Aucun vecteur ne change.
> - v0.4.30 (05/10/2026), proposition, arrêtée avec le serveur : un compte
>   supprimé dans une conversation v2 (410 `E2EE_ACCOUNT_DELETED`) devient un
>   membre sans appareil, qu'un administrateur peut retirer ; ré-ajout sans
>   l'historique antérieur (D.4). Le dernier administrateur nomme un
>   successeur avant de partir (décision produit, après l'ouverture ;
>   `409 E2EE_LAST_ADMIN_MUST_PROMOTE`). Aucun vecteur ne change.
> - v0.4.29 (05/10/2026), proposition : signal d'ouverture des verrous à
>   l'exécution, par les capacités publiées dans `/api/app/version-policy`
>   (§17), arrêté avec le serveur. Aucun vecteur ne change.
> - v0.4.28 (05/10/2026), proposition : le vecteur `livekit-shared-key-v1`
>   fige la phrase de passe et les réglages LiveKit ; la dérivation interne
>   des SDK est établie par les appels croisés (§10.3).
> - v0.4.27 (05/10/2026), proposition, apprise du premier appel croisé
>   web → iOS : piège de livekit-client sur le type de chiffrement d'un
>   paquet de données (D.11). Aucun vecteur ne change.
> - v0.4.26 (05/10/2026), proposition, soulevée par la relecture du web :
>   le créateur d'une époque l'accuse comme tout destinataire, une fois la
>   clé gardée (E.2).
> - v0.4.25 (05/10/2026), proposition, convenue avec Android : une preuve
>   de jonction rejouée après le départ de son auteur ne prouve pas un
>   retour, et l'heure de jonction reste plausible (D.11).
> - v0.4.24 (05/10/2026), proposition, apprise du premier appel croisé
>   iOS ↔ Android : attribution d'une preuve de jonction dont le SDK n'a pas
>   résolu l'émetteur, et deux règles de LiveKit Android (D.11). Aucun
>   vecteur ne change.
> - v0.4.23 (05/10/2026), proposition, revue avec le serveur pour ses lots
>   A6 et A7 : l'exemple du JSON transporté d'un signalement est écrit en
>   JSON canonique (D.10) ; le vecteur `report-v1` ajoute `Ks`,
>   `senderUserId`, `serverTimeMs` et `keyId` pour recalculer `serverTag`
>   (D.9). Aucune valeur existante ne change.
> - v0.4.22 (05/10/2026), proposition : plancher de version de liste pour
>   la récupération (§2.8). Le texte que l'UIK signe pour le bundle passe en
>   version 2 et porte la version de la liste courante ; l'appareil qui
>   récupère vérifie cette signature avec l'UIK déballée et refuse toute
>   liste servie plus ancienne. Les appareils détenteurs de l'UIK re-signent
>   le bundle après chaque changement de liste. Vecteur
>   `recovery-bundle-v3` mis à jour (texte v2, deux cas négatifs de plus).
> - v0.4.21 (05/10/2026), proposition : lot serveur A2 (réinitialisation
>   d'identité, récupération). Bundle de récupération v3, qui enveloppe
>   l'UIK sous la clé de récupération : un appareil récupéré signe lui-même
>   son certificat et la liste suivante (§2.8). Routes, formes et codes de
>   la réinitialisation et de la récupération (E.0, E.1) ; entiers en
>   chaînes (D.0) dans leurs réponses. Nouveau vecteur
>   `recovery-bundle-v3`.
> - v0.4.20 (04/10/2026), proposition : règles du lot serveur A3c. Raisons
>   de `E2EE_MEMBERSHIP_INVALID` ; le créateur d'une époque en est
>   destinataire ; tout changement d'appartenance rejoué à l'octet rend son
>   reçu ; membres v1 d'une genèse (`directPeerUserId` pour un tête-à-tête) ;
>   réponses d'unicité ; session révoquée avec son appareil. Aucun vecteur
>   ne change.
> - v0.4.19 (04/10/2026), proposition : décisions du serveur après la
>   relecture iOS des routes d'appel. Une requête signée valide d'un
>   appareil approuvé lie sa session à cet appareil (E.1) ; `push-tokens`
>   remplace tout l'ensemble et iOS n'y lie que ses jetons APNs ; `answer`
>   sans preuve répond 401 ; noms vides pour un appel chiffré dans
>   `pending` et le flux ; nouveaux codes `CALL_PARTICIPANT_ALREADY_ANSWERED`
>   et `E2EE_DEVICE_SESSION_MISMATCH`. Un 404 sur le paquet d'identité d'un
>   compte déjà épinglé vaut refus, jamais retour au v1 (E.1). Aucun vecteur
>   ne change.
> - v0.4.18 (04/10/2026), proposition : alignement sur les routes d'appel
>   écrites par le serveur (CALL-1 à CALL-7). E.0 reçoit les codes d'erreur
>   des appels chiffrés ; `push-tokens` porte l'environnement APNs ; la
>   réponse d'`answer` porte `e2eeV2` et `livekitIdentity` ; seuls les
>   appareils qui ont sonné voient l'appel et y répondent, la première
>   réponse gagne. Aucun vecteur ne change.
> - v0.4.17 (04/10/2026), proposition : règle commune iOS et Android. Une
>   conversation ne passe en v2, par création ou par migration, que si
>   l'intersection des capacités de ses membres contient l'enveloppe et la
>   charge « 2 » et le type `TEXT` (§12, §14) ; sinon la migration attend et
>   une nouvelle conversation chiffrée naît en v1, tant que le serveur
>   l'accepte. Un message que l'intersection ne permet pas n'est jamais
>   envoyé et reste gardé. E.1 nomme les lecteurs autorisés du paquet
>   d'identité. Aucun vecteur ne change.
> - v0.4.16 (04/10/2026), proposition : alignement sur ce que le serveur
>   sert aux lots A3 (époques), A4 (capacités) et A5 (messages), relevé dans
>   son code par iOS et Android et accepté par la session serveur.
>   - E.0 : les codes d'erreur de ces lots, la règle « corps trop grand »,
>     `E2EE_V2_CLIENT_CAPABILITY_REQUIRED` (426) et les lectures d'époque
>     signées.
>   - Capacités (§12, D.5, E.1) : bornes du document, `issuedAtMs` au plus
>     10 min dans le futur, renvoi identique idempotent, forme de
>     `details.missing`.
>   - Époques (E.2) : `envelope` peut valoir `null`, et l'appareil juge sa
>     présence d'après le manifeste signé ; `status` vaut `active` ou
>     `retired` ; forme de l'accusé ; création rejouée à l'octet après un
>     reçu perdu ; un tête-à-tête n'accepte après la genèse que `LEAVE` et
>     `EXCLUDE_WEB_*` ; départ rejoué après un reçu perdu.
>   - Messages (E.3) : 201, ou 200 pour un rejeu ; lecture d'une enveloppe
>     en GET, v2 seulement.
>   - Aucun vecteur ne change.
> - v0.4.15 (02/10/2026), proposition : sept codes d'erreur que le serveur
>   sert au jalon A (lot A1, PR serveur #259) entrent dans E.0 :
>   `E2EE_DEVICE_LIST_INVALID`, `E2EE_UIK_WRAP_INVALID`,
>   `E2EE_IDENTITY_STATE_REPAIR_REQUIRED`, `E2EE_APPROVAL_METHOD_UNSUPPORTED`,
>   `E2EE_IDENTITY_NOT_FOUND`, `E2EE_IDENTITY_REQUEST_INVALID`,
>   `E2EE_CERTIFICATE_REQUEST_INVALID`. La cible signée (A.2) encode en
>   pourcentage tout ce qui n'est pas « non réservé » (RFC 3986). Aucun
>   vecteur ne change.
> - v0.4.14 (02/10/2026), proposition : sur iOS, la clé de signature de
>   l'appareil vit dans la Secure Enclave, non extractable comme sur Android
>   et le web (décision produit du 01/10) ; le compromis du §2.6 se réduit à
>   l'usage de la clé par qui tient l'appareil. Précision : la clé d'époque
>   n'est lisible écran verrouillé qu'avec l'aperçu complet. Format des
>   signatures inchangé (DER canonique, low-S, D.0). Aucun vecteur ne change.
>
> Portée : chiffrer de bout en bout, en plus du texte, les photos et fichiers,
> les notes vocales, les sondages, les réactions, les positions et les appels
> audio et vidéo. Une seule génération de protocole, la **v2**, commune aux
> clients iOS, Android et web, et au serveur.
>
> L'inventaire de l'existant et les relectures détaillées, qui décrivent des
> écarts de sécurité, ne sont **pas** publiés dans ce dépôt public.

Les mots **DOIT**, **NE DOIT PAS**, **DEVRAIT** et **PEUT** ont le sens des RFC
2119 et 8174.

---

## 0. Modèle de menace et propriétés de sécurité

**Adversaire principal : le serveur**, qu'il soit malveillant, compromis ou
contraint. Il voit tout le trafic, stocke tout, peut retenir, retarder ou
réordonner des messages, et fournit le code du client web.

**Ce que la v2 garantit** (sous réserve de la chaîne de confiance du §2) :

- **Confidentialité** du contenu (texte, médias, sondages, réactions,
  positions, appels) vis-à-vis du serveur et de quiconque n'est pas un appareil
  certifié d'un membre actuel.
- **Authenticité** : chaque message est signé par un appareil certifié, et
  l'expéditeur affiché est vérifié par le client, non déclaré par le serveur.
- **Intégrité** : altération, troncature et réordonnancement des médias sont
  détectés.

**Ce que la v2 ne garantit pas**, et que le produit DOIT dire :

- **Pas de confidentialité persistante à l'intérieur d'une époque**, ni contre
  la compromission de la clé d'accord d'un appareil : qui obtient cette clé lit
  les époques qui lui ont été envoyées. La guérison ne vient qu'avec la rotation
  qui suit une révocation (§3), et avec la rotation périodique de la clé
  d'appareil (§2.6).
- **Pas de déniabilité** : signatures d'appareil et franking (§11) produisent
  des preuves transférables. C'est un choix assumé, au service de la
  modération.
- **Métadonnées visibles** par le serveur : voir le tableau du §4.4.
- **Disponibilité** : le serveur peut retenir ou retarder. Les compteurs
  signés (§4.3) rendent les trous détectables, pas impossibles.
- **Client web** : le serveur fournit le code qui manipule les clés. D'où
  l'accès des navigateurs sur demande seulement (§2.7). Un navigateur ne
  connaît pas les contacts que les téléphones du compte ont vérifiés : un
  premier contact fait depuis lui repose sur la confiance au premier usage.
  Comparer le numéro de sécurité le détecte (§2.4, v0.4.10).

Un protocole de groupe standard (MLS, RFC 9420) offrirait la confidentialité
persistante par message et la guérison continue. Il est à évaluer pour une v3.

---

## 1. Principes

1. **Les clés naissent sur les appareils.** Aucune clé de contenu (époque,
   média, appel) n'est générée, déchiffrée ou vue en clair par le serveur.
2. **Le serveur ne décide pas des destinataires.** Un client n'envoie une clé
   qu'à un appareil dont il a lui-même vérifié le certificat (§2).
3. **Fermé par défaut.** Dans une conversation chiffrée, un contenu qu'un
   client ne sait pas chiffrer n'est jamais envoyé en clair. L'action est
   désactivée, avec une explication. Le serveur refuse aussi tout contenu en
   clair (§13).
4. **Des états qui ne régressent pas.** « Chiffrée » et « v2 » sont des états
   collants, mémorisés par chaque appareil, qu'aucune réponse du serveur ne peut
   faire régresser (§12).
5. **Une seule vérité par format**, verrouillée à l'octet près par des vecteurs
   de test partagés (annexe A, §15). Toute évolution passe par un nouveau
   numéro de version et de nouveaux vecteurs. On n'ajoute jamais un champ à une
   version existante.
6. **Ce que l'interface affiche est vrai.** Cadenas et mention « chiffré »
   n'apparaissent qu'après vérification de ce contenu précis, appel compris.

---

## 2. Identités et chaîne de confiance

### 2.1 Clé d'identité de compte (UIK)

- Chaque compte a une **clé d'identité de compte** (UIK), une paire P-256
  ECDSA créée sur le premier appareil et gardée seulement par les appareils
  certifiés du compte. Elle circule entre eux, chiffrée de bout en bout, lors
  de l'approbation.
- Puisqu'elle circule, l'UIK est une **clé logicielle** : elle ne peut pas être
  une clé matérielle non exportable. Au repos, elle est chiffrée par une clé
  matérielle de l'appareil (§2.6). Seules les deux clés d'appareil (§2.2) sont
  matérielles, quand la plateforme le permet.
- La **clé publique** de l'UIK est ce que les contacts vérifient et épinglent
  (confiance à la première utilisation, puis vérification explicite).

### 2.2 Appareils et certificats

- Chaque appareil a deux paires P-256 : accord de clé
  (`P256_X963_ECDH_HKDF_SHA256`) et signature (`P256_X963_ECDSA_SHA256_DER`).
  Les clés privées ne quittent jamais l'appareil (§2.6).
- **Certificat d'appareil**, signé par l'UIK :
  `SQ-E2EE-V2-DEVICE-CERT\n1\n<userId>\n<deviceId>\n<keyVersion>\n<identityKeyB64>\n<signingKeyB64>\n<platform>\n<createdAtMs>`.
  - `platform` vaut `ios`, `android` ou `web`.
  - `keyVersion` est un entier décimal qui commence à 1 et croît
    strictement à chaque rotation de la clé d'accord (§2.6). Un appareil
    certifié détient l'UIK : il signe lui-même le certificat de sa nouvelle
    clé.
  - Les capacités ne figurent pas dans le certificat : elles ont leur propre
    document, signé par l'appareil (§12).
- **Liste d'appareils signée** par l'UIK, versionnée et monotone. Le serveur
  n'accepte une nouvelle liste que si sa version vaut la précédente + 1
  (comparaison-échange). Un client refuse une liste plus ancienne que la
  dernière vue.
- **Règle normative** : un client NE DOIT envelopper une clé d'époque, ou
  accepter une signature de message, que pour un appareil dont le certificat se
  vérifie jusqu'à l'UIK épinglée de son propriétaire.

### 2.3 Ajout d'un appareil

- Le premier appareil est amorcé par un code e-mail et une ré-authentification,
  puis crée l'UIK.
- Un appareil suivant est `PENDING` jusqu'à ce qu'un appareil certifié du même
  compte l'approuve et signe son certificat avec l'UIK.
- **Côté serveur**, une approbation n'est enregistrée qu'avec le certificat
  signé et la nouvelle liste d'appareils signée, dans la **même transaction**.
- Le **QR** et le **code de proximité** contiennent l'empreinte complète
  `SHA-256(identityKey ‖ signingKey)` du nouvel appareil, et l'approbateur la
  compare automatiquement.
- La **plateforme** du nouvel appareil fait partie de ce que l'utilisateur
  compare (QR et code SAS, D.13). L'approbateur signe le certificat avec la
  plateforme que l'utilisateur a vue, jamais avec celle que déclare le serveur.
- L'approbation **par notification** exige un code de comparaison (SAS) de six
  chiffres, affiché sur les deux écrans et confirmé par l'utilisateur. Le
  nouvel appareil met d'abord son aléa en gage, l'approbateur répond par le
  sien, puis le premier révèle le sien (D.13) : le serveur ne peut plus
  chercher un code qui coïncide. Une seule tentative par code.
- Le nouvel appareil reçoit l'UIK du compte sans pouvoir la comparer seul. Il
  la marque « clé du compte non vérifiée » jusqu'à ce que l'utilisateur
  compare les 30 chiffres du compte (D.12) avec un autre de ses appareils. Un
  QR montré par l'approbateur et scanné par le nouvel appareil PEUT remplacer
  cette comparaison.
- Tout ajout d'appareil est annoncé aux contacts dans les conversations
  (message système vérifié) ; le numéro de sécurité ne change pas (§2.4).

### 2.4 Numéro de sécurité

- **Par utilisateur**, calculé sur la clé publique de l'UIK : 30 chiffres, soit
  environ 100 bits par personne, comme Signal (v0.4.9). Le numéro d'une paire,
  60 chiffres, s'affiche par groupes de cinq et en QR. La dérivation itérée
  (5 200 itérations de SHA-512) renchérit chaque essai d'une clé qui donnerait
  les mêmes chiffres.
- Il ne change pas à l'ajout d'un appareil certifié. Il change seulement à la
  réinitialisation de l'identité.
- **Réinitialisation d'identité** : les appareils existants du compte en sont
  notifiés et peuvent s'y opposer pendant 72 heures. Les contacts voient
  « X a un nouveau numéro de sécurité ». L'envoi vers X attend que
  l'utilisateur accepte ce nouveau numéro et, si l'ancien était vérifié, qu'il
  le vérifie (ci-dessous).
- **Changement vu par un contact** (v0.4.9) :
  - le client montre le nouveau numéro, calculé sur l'UIK servie, sans la
    croire : aucun appareil de ce compte n'est certifié tant qu'elle n'est pas
    épinglée ;
  - d'ici là, le client NE DOIT rien envoyer à ce compte, ni l'exclure en
    silence d'une nouvelle époque. Dans les conversations dont il est membre,
    l'envoi, la rotation et la création attendent, et un avis y donne accès à
    son numéro. Il en va de même pour tout membre dont le paquet est refusé
    (liste en recul, lacune, signature invalide) ;
  - le client n'épingle la nouvelle UIK qu'à la demande de l'utilisateur,
    « vérifiée » s'il vient de comparer, et seulement si l'UIK servie est
    encore celle dont le numéro a été montré. Il relit alors le paquet **sans**
    `sinceVersion`, puisque la liste de la nouvelle identité repart de 1
    (D.14), et le vérifie comme au premier contact ;
  - une UIK vérifiée ne se remplace qu'avec une nouvelle vérification ; une
    UIK non vérifiée s'accepte d'un geste, sauf dans un navigateur, où toute
    UIK changée demande une vérification (§2.7, v0.4.10) ;
  - l'épinglage est une comparaison-échange atomique (v0.4.10) : le client
    n'écrit une épingle que si elle vaut encore celle qu'il a lue avant la
    lecture réseau ou avant d'afficher le numéro, sans autre opération entre
    la vérification et l'écriture (sur le web, une seule transaction
    IndexedDB en écriture). Chaque contexte d'un même appareil (onglet,
    extension, processus) relit l'épingle avant d'envoyer, de faire tourner
    une époque ou d'en créer une.

### 2.5 Membres des groupes

- Chaque ajout ou retrait de membre est signé par l'appareil d'un
  administrateur, et affiché comme message système vérifié. Un client rejette
  un changement de membre non signé.
- Le serveur conserve l'**historique des appartenances**, en ajout seul :
  ajout, retrait, départ, avec la date et l'auteur. Un retrait n'efface pas
  la ligne d'origine. Cet historique sert à vérifier qu'un signaleur était
  membre au moment des messages signalés (§11).
- Chaque époque porte un **manifeste signé de ses destinataires** (§3.5).
  Chaque destinataire le compare à sa propre vue des membres et des appareils
  certifiés, et signale tout écart.

### 2.6 Stockage et rotation des clés d'appareil

- **iOS** : clés d'appareil en Secure Enclave quand l'algorithme le permet,
  sinon Keychain `ThisDeviceOnly`.
- **Android** : clés d'appareil dans le Keystore, en environnement d'exécution
  sécurisé (TEE). StrongBox est lent et n'offre presque jamais l'accord de
  clé : on ne l'utilise, s'il existe, que pour la clé qui chiffre l'UIK. Avant
  Android 13 (API 32 et moins), la clé d'accord est logicielle, scellée par une
  clé Keystore. L'accord de clé du Keystore (`PURPOSE_AGREE_KEY`, API 31)
  n'existe pas avant Android 12. Sous Android 12 et 12L, un coffre antérieur à
  KeyMint perd une place à chaque accord de clé, jusqu'au redémarrage du
  téléphone, et se bloque au seizième. Avec KeyMint, la clé peut rester dans le
  Keystore dès Android 12.
- **Web** : §2.7.
- La **clé d'accord** de chaque appareil tourne tous les 30 jours. La nouvelle
  clé reçoit un nouveau certificat (`keyVersion` + 1).
- **Enveloppes d'époque déjà reçues** : quand l'appareil destinataire accuse
  réception, le serveur efface le contenu chiffré de l'enveloppe (clé
  enveloppée, clé éphémère, nonce, signature). Il ne garde qu'une **ligne
  témoin** (époque, destinataire, date de l'accusé), sur laquelle
  s'appuient la livraison, l'unicité et la révocation.
- **Écran verrouillé** :
  - avec les aperçus, l'extension de notification (iOS) ou le service de
    messagerie (Android) peut utiliser les clés d'époque courantes écran
    verrouillé, jamais les clés d'identité ;
  - **appels** (décision produit du 01/10, v0.4.13) : un appel chiffré se
    décroche et se rejoint écran verrouillé. La **clé de signature** de
    l'appareil est utilisable dès le premier déverrouillage après le
    démarrage (iOS : `AfterFirstUnlockThisDeviceOnly` ; Android : Keystore
    sans `setUnlockedDeviceRequired`), pour la preuve de jonction (§10.4) et
    les requêtes signées (A.2). La **clé d'accord** de l'appareil et l'**UIK**
    restent soumises au déverrouillage. La clé de l'époque courante suit la
    règle des aperçus : avec l'aperçu complet, l'appel se rejoint
    verrouillé ; sinon (« expéditeur seulement » ou « aucun aperçu »), elle
    exige le déverrouillage. Quand rejoindre demande le déverrouillage
    (aperçu qui n'est pas complet, ou époque que l'appareil n'a pas encore
    ouverte), l'écran d'appel le dit et la jonction reprend au
    déverrouillage. Une clé illisible parce que l'appareil est verrouillé
    n'est jamais prise pour une clé perdue : on réessaie après le
    déverrouillage, sans nouvel enrôlement. La clé de signature n'est
    jamais extractable : Secure Enclave sur iOS (v0.4.14), Keystore sur
    Android, clé WebCrypto non exportable sur le web ; ses signatures
    suivent D.0 (DER canonique, low-S, normalisées avant envoi). Une
    identité iOS créée avant la v0.4.14 (clé logicielle, version d'aperçu)
    n'a pas de copie lisible verrouillé : rejoindre exige le déverrouillage,
    et la remplacer donne une clé de la Secure Enclave. Compromis
    assumé : un appareil saisi après un premier déverrouillage depuis son
    démarrage permet d'utiliser sa clé de signature tant qu'on le détient,
    jusqu'à sa révocation ;
  - avec « aucun aperçu », ces clés exigent le déverrouillage (iOS : classe
    `WhenUnlocked` ; Android : `setUnlockedDeviceRequired`) ;
  - sur iOS, le miroir de l'extension ne contient que la session,
    l'identifiant de l'appareil, les noms des expéditeurs et, par
    conversation :
    - une entrée écrite par l'app pour ce compte et cette session : les
      époques vérifiées dont l'appareil détient la clé (la courante et
      celles remplacées depuis moins de 24 heures) et leurs membres, les
      clés publiques certifiées de leurs appareils, les membres actuels, les
      départs appris depuis moins de 24 heures et, par appareil émetteur, le
      plus haut compteur reçu par l'app. Les clés d'époque n'y figurent
      qu'avec l'aperçu complet ;
    - ce que l'extension a déjà montré : le plus haut compteur par appareil
      émetteur, lié lui aussi au compte et à la session, sans aucune clé.

    Jamais de clé privée d'appareil, et rien du tout avec « aucun aperçu » ;
  - la messagerie v2 de l'app retire l'entrée avant toute relève, tout envoi
    et tout changement d'appartenance, et ne la réécrit qu'après leur
    succès, jamais par-dessus une opération commencée plus tard. Un échec
    d'écriture, ou un registre de l'app illisible ou repris de zéro depuis
    moins de 48 heures, la retire ; si elle ne part pas, tout le miroir est
    révoqué. Une conversation quittée perd son
    entrée et ce que l'extension en a montré. Une révocation efface tout le
    miroir, ce que l'extension a montré compris : après une réactivation,
    seul le compteur reçu par l'app écarte un message déjà vu. Une
    activation pour un autre compte, une autre session ou un autre mode
    d'aperçu efface d'abord tout, sinon rien ne s'active. Une
    entrée écrite il y a plus de 24 heures ne sert plus et part dès qu'on la
    croise ;
  - l'extension applique les règles de l'app à cet état figé : une
    révocation ou un retrait postérieurs à la dernière écriture ne valent
    qu'à la suivante, donc au plus 24 heures après. Elle vérifie : appareil
    certifié, signature avant tout, époque connue, membre de l'époque,
    membre parti accepté 24 heures (§3.4), aucun blob. Sans le registre de
    l'app (§4.2), elle ne montre un message que si son compteur dépasse à
    la fois celui reçu par l'app et le plus haut qu'elle a déjà montré pour
    cet appareil, ce qu'elle retient d'un seul geste : un message arrivé
    après un plus récent du même appareil reste donc générique. Avec
    l'aperçu complet, elle déchiffre et refuse aussi un message signé il y a
    plus de 48 heures (10 minutes d'avance tolérées). En mode « expéditeur
    seulement », elle ne déchiffre rien : elle n'authentifie que l'appareil
    signataire et son appartenance, ni l'âge ni le contenu du message. Le
    nom affiché vient du serveur, comme dans l'app. Sinon, comme pour tout
    échec, la notification reste générique. Un message éphémère, une
    édition ou une suppression ne montrent jamais leur texte.
- Après une restauration d'appareil, les clés locales ont disparu. Le client le
  détecte au démarrage et demande un nouvel enrôlement, plutôt que de laisser un
  appareil fantôme.

### 2.7 Appareils web (navigateurs)

Une clé WebCrypto non extractible ne protège pas contre un JavaScript
malveillant, qui peut l'**utiliser**. Or le code web est fourni par le même
opérateur que l'API. Décision produit du 30/09 : les navigateurs accèdent aux
conversations chiffrées **sur demande seulement**.

- Un navigateur n'est jamais ajouté d'office. Il devient un appareil à la
  demande de l'utilisateur, approuvé depuis un appareil **mobile** certifié du
  même compte (QR, §2.3).
- Il est marqué « navigateur » dans l'écran des appareils, les listes et les
  manifestes d'époque. Il se révoque depuis le téléphone.
- Chaque conversation offre l'option « exclure les navigateurs ». Dans une
  conversation de groupe, un administrateur la règle ; en tête-à-tête, l'un
  des deux membres. Le réglage est annoncé par un message système vérifié,
  prend effet à l'époque suivante et figure dans son manifeste (§3.5).
- Depuis le web, il est impossible d'approuver un appareil ou d'utiliser la
  récupération.
- Un navigateur ne détient **jamais** l'UIK : aucun `uikWrap` pour
  `platform = web` (D.1). Avec l'UIK, un JavaScript malveillant pourrait
  certifier un faux téléphone et annuler l'exclusion des navigateurs. En
  conséquence :
  - le navigateur crée ses deux clés d'appareil, montre le QR v3 et attend
    qu'un téléphone signe son certificat ;
  - sa page « Appareils » est en lecture seule et renvoie vers le téléphone
    pour révoquer ;
  - après une rotation de l'UIK, un téléphone re-signe son certificat, et le
    web demande « réapprouvez ce navigateur depuis votre téléphone » ;
  - un compte sans téléphone ne peut pas activer la v2 sur le web, puisque le
    premier appareil doit porter l'UIK ;
  - le web ne crée aucun bundle de récupération.
- Le navigateur garde ses épingles de contacts avec ses clés d'appareil : un
  stockage effacé perd les deux. Il redevient alors un nouvel appareil, à
  réapprouver, et ne continue jamais avec des épingles oubliées (v0.4.10).
- Il ne sait pas quels contacts les téléphones du compte ont vérifiés : une
  UIK changée ne s'y accepte jamais sans vérification, même si elle avait été
  épinglée au premier usage (§2.4, v0.4.10).
- Le client web DEVRAIT être servi depuis une origine statique distincte, avec
  une CSP stricte, l'intégrité des sous-ressources (SRI) et des bundles
  reproductibles publiés. C'est un chantier d'infrastructure à part.
  Décision du 30/09 : il suit la bêta du jalon A et n'en est pas un prérequis,
  puisque l'accès des navigateurs reste sur demande.

### 2.8 Récupération

- Bundle chiffré (HKDF-SHA256 puis AES-256-GCM) avec une clé de récupération
  aléatoire de 32 octets, présentée une seule fois à l'utilisateur. Le serveur
  ne détient jamais cette clé.
- **Règle normative** : un appareil N'ENVELOPPE une clé d'époque que vers la
  clé de récupération de **son propre compte**. Il n'utilise jamais une clé de
  récupération d'un autre membre fournie par le serveur.
- Le serveur ne choisit pas non plus la clé de son propre compte : le bundle
  porte une signature de l'UIK sur
  `SQ-E2EE-V2-RECOVERY-BUNDLE\n2\n<userId>\n<bundleHash>\n<recoveryPublicIdentityKeyB64>\n<deviceListVersion>`
  (texte v2, v0.4.22), `deviceListVersion` étant la version de la liste
  signée courante du compte, en décimal sans zéro de tête. Le `PUT` porte
  `deviceListVersion` en chaîne ; le serveur exige la version courante
  (`409 E2EE_RECOVERY_BUNDLE_LIST_STALE`, `details.currentDeviceListVersion`)
  et refuse un texte v1. Le bundle servi (`GET`, défi) porte `signatureB64`
  et `deviceListVersion`. Un `PUT` du même bundle avec une nouvelle
  signature remplace signature et version (200) ; `unchanged` ne vaut que
  pour un renvoi identique à l'octet.
  Un appareil qui n'a pas créé le bundle vérifie cette signature avant
  d'envelopper. En attendant ce format, seul l'appareil qui a créé le bundle
  sauvegarde l'historique. Le serveur garde le bundle tel quel et vérifie
  aussi cette signature contre l'UIK publique enregistrée, en défense en
  profondeur (`400 E2EE_RECOVERY_SIGNATURE_INVALID`) ; les clients ne s'y
  fient jamais.
- La clé de récupération ouvre tout l'historique **et** permet d'approuver un
  appareil. Son usage déclenche la même alerte qu'un nouvel appareil, puis une
  nouvelle clé de récupération est proposée.
- **Bundle v3** (v0.4.21) : `"version": 3`, les huit clés du bundle v2 plus
  `accountPrivateKey`, la clé privée de l'UIK enveloppée sous la clé de
  récupération : `{saltB64, nonceB64, wrappedPrivateJwkB64, aadB64,
  publicKeyB64}`, exactement ces cinq clés, `publicKeyB64` étant l'UIK en
  X9.63 (base64 standard). Les trois nonces du bundle sont distincts deux à
  deux. Forme hachée : celle du v2 avec `"version":3`, `accountInfo` en
  cinquième clé de `kdfParameters` (après `signingInfo`) et
  `accountPrivateKey` en dernier, dans l'ordre ci-dessus ; `version` et
  `outputBytes` y restent des nombres (entrée de hachage figée par le
  vecteur). Rôle `ACCOUNT` : HKDF-SHA256 avec son propre sel,
  info `signalquest-e2ee-v2-recovery-account-v3`, AES-256-GCM, AAD
  `SQ-E2EE-V2-RECOVERY\n2\nuser:<userId>\nACCOUNT`. Sa clé publique est l'UIK
  courante du compte. Le texte signé par l'UIK ne change pas : le
  `bundleHash` couvre déjà tout le bundle.
  - Le serveur accepte les versions 2 et 3 ; pour une v3, il vérifie que
    `publicKeyB64` est l'UIK enregistrée (`422
    E2EE_RECOVERY_ACCOUNT_KEY_MISMATCH`). Un bundle v2 ne sert plus qu'à
    restaurer l'historique : un défi ou une complétion avec lui répond `409
    E2EE_RECOVERY_BUNDLE_VERSION_UNSUPPORTED`.
- **Clés d'époque restaurées** (v0.4.34, relecture d'Android) : la signature
  d'une enveloppe de récupération ne rattache pas son émetteur à un appareil
  certifié, puisque n'importe qui peut chiffrer vers la clé publique de
  récupération. Une clé restaurée est donc PROVISOIRE :
  - elle ne sert qu'une fois que le manifeste signé de son époque, vérifié
    par la chaîne d'appartenance comme à la synchro, porte son engagement
    (`keyCommitmentB64`) ;
  - si l'engagement diffère, elle est effacée ;
  - elle ne bloque jamais la clé vérifiée au même numéro, qui la remplace.
  Un serveur qui injecte de fausses clés n'ajoute ainsi que des clés
  provisoires, vite écartées.
  Confirmation (v0.4.38) : pour chaque époque passée dont la clé est
  provisoire, le client lit `GET …/conversations/{id}/epochs/{n}/manifest`
  et le vérifie comme à la synchro : signature du créateur certifié,
  conversation et numéro, genèse pour l'époque 1, liaison à la chaîne
  d'appartenance gardée (E2EEV2EpochBinding), état encadré par les époques
  voisines déjà acceptées. Engagement identique : la clé devient vérifiée et
  l'époque est acceptée à cet instant (§3.4) ; engagement différent : la clé
  est effacée ; manifeste absent ou invérifiable (créateur révoqué depuis,
  faute de son certificat de l'époque) : rien ne change, et la demande ne se
  refait qu'après un délai, une nouvelle restauration ou une nouvelle époque.
  Le compte doit figurer parmi les destinataires du manifeste. Ordre des
  écritures : époque acceptée, relecture due (curseur des messages remis au
  début), puis clé confirmée ; un arrêt entre deux refait le tout. Les
  messages déjà gardés y sont des doublons. Ne se confirment ainsi que les
  époques passées : la clé de l'époque courante ne vient que de son
  enveloppe, et un appareil qui attend sa première époque (§3.2) ne relit
  rien avant de la recevoir. Par défaut, aucun lecteur ne lit une clé
  provisoire.
- **Signatures passées d'un appareil révoqué depuis** (v0.4.35) : un manifeste
  d'ancienne époque, un changement d'appartenance ou un message signé par un
  appareil qui n'est plus dans la liste courante se vérifie avec son
  certificat de l'époque :
  - `GET /api/e2ee/v2/users/{userId}/devices/{deviceId}/certificates` →
    `{"certificates": [{"identityGeneration": "<g>", "keyVersion": "<k>",
    "cert": "<chaîne D.2>", "signatureB64": "…"}], "revokedIn":
    {"identityGeneration": "<g>", "version": "<n>"} | null}`, entiers en
    chaînes, certificats triés par (génération, version de clé). Lecture par
    session, réservée au compte lui-même ou à un membre actuel d'une
    conversation v2 dont la chaîne contient un `ADD` visant ce compte, genèse
    comprise. Tout autre refus répond `404 E2EE_DEVICE_NOT_FOUND`, et une
    requête mal formée `400 E2EE_DEVICE_CERTIFICATES_REQUEST_INVALID`. Un
    compte supprimé répond 410 à qui y aurait eu accès, même s'il a quitté le
    groupe avant, ce qui reste cohérent avec la règle « a contenu ». Porte
    d'activation et 426 comme `identity` ; `Cache-Control: private,
    no-store` ;
  - le client prend le certificat dont la clé de signature correspond, et ne
    l'accepte que signé par l'UIK épinglée du compte. La révocation
    ultérieure n'annule pas le passé, mais un objet dont la date signée
    (`createdAtMs`) suit la révocation est refusé. La révocation se lit dans
    la liste signée `revokedIn`, vérifiée par E.1 ;
  - UIK changée depuis (autre génération d'identité) ou compte supprimé
    (`410 E2EE_ACCOUNT_DELETED`) : échec fermé. La clé restaurée reste
    provisoire, sans erreur visible.
  - Le client déballe l'UIK et vérifie, dans l'ordre, que le scalaire redonne
    `x`/`y` du JWK, qu'ils sont ceux de `publicKeyB64`, puis que c'est l'UIK
    servie par `…/identity` ; sinon il refuse sans rien signer. Le « 2 » de
    l'AAD versionne le schéma d'enveloppement, inchangé ; le rôle et le
    compte lient la clé.
  - **Récupération** : l'appareil en attente déballe l'UIK, vérifie qu'elle
    est celle que sert `…/users/{userId}/identity`, puis signe lui-même son
    certificat et la liste suivante, envoyés avec la preuve de récupération.
    Les autres appareils voient le nouvel appareil dans la liste et
    l'annoncent comme une approbation.
  - Vecteur : `recovery-bundle-v3.json`. Cas négatifs : AAD d'un autre rôle
    (`ACCOUNT` contre `IDENTITY` ou `SIGNING`) ou d'un autre compte ; UIK
    déballée différente de celle servie ; version 2 avec une neuvième clé ;
    version 3 sans `accountPrivateKey` ; scalaire hors de [1, n−1] ;
    `bundleHash` calculé sans `accountPrivateKey` ; deux nonces égaux.
  - Un appareil qui reçoit un bundle v2 garde le comportement d'avant :
    restauration de l'historique s'il est déjà approuvé, jamais de
    signature d'appareil.
  - **Plancher de liste** (v0.4.22) : l'appareil qui récupère vérifie, avec
    l'UIK qu'il vient de déballer, la signature du bundle sur le texte v2 et
    le `deviceListVersion` servi, puis refuse toute liste servie de version
    inférieure. Les appareils qui détiennent l'UIK DEVRAIENT re-signer le
    bundle (même bundle, nouvelle signature) après chaque approbation ou
    révocation. Limite résiduelle : entre le plancher signé et une
    révocation postérieure non encore re-signée, un serveur malveillant peut
    encore servir une liste intermédiaire ; les appareils déjà épinglés
    refusent ce recul.
  - Une réinitialisation d'identité révoque le bundle et efface ses
    enveloppes : l'historique n'est plus récupérable après elle, ce que la
    demande fait acquitter.

---

## 3. Époques de conversation

Format de l'enveloppe : annexe A.3. Vecteur : `epoch-envelope-v1.json`.

### 3.1 Création

- La clé d'époque (32 octets) est générée par un **appareil certifié d'un
  membre actuel**, jamais par le serveur.
- Le numéro vaut **exactement le précédent + 1**, et la première époque vaut 1.
  Un saut est refusé, sans quoi un numéro démesuré figerait la conversation.
  Numéros d'époque et de changement d'appartenance bornés de 1 à 2³¹ − 2,
  comme les versions de liste (D.3) : `n + 1` ne déborde jamais (v0.4.7).
- Elle est enveloppée pour chaque appareil certifié de chaque membre, y compris
  les autres appareils du créateur. L'engagement de clé (annexe A.3) accompagne
  chaque enveloppe, et chaque enveloppe est signée par l'appareil créateur.
- **Destinataires** : le serveur accepte toute liste qui forme un
  sous-ensemble des appareils non révoqués des membres actuels. Il n'impose
  pas sa propre liste, puisque le client décide (§1.2). Une époque vise au
  plus 500 appareils, ce qui tient avec son manifeste dans la limite de
  512 Kio par requête.
- L'appareil créateur figure toujours parmi les destinataires de l'époque
  qu'il crée (création, genèse, rotation) ; sinon `422
  E2EE_EPOCH_RECIPIENT_INVALID`, `CREATOR_NOT_RECIPIENT` (v0.4.20).
- L'époque est **acceptée** par comparaison-échange sur le numéro courant.
  Le client envoie `previousEpochNumber`. Si une autre époque a été acceptée
  entre-temps, le serveur répond `409 E2EE_EPOCH_STALE` avec l'époque
  acceptée.
  - Un client n'utilise une époque qu'**après** son acceptation.
  - En cas de conflit, il adopte l'époque acceptée et recommence si une
    rotation reste nécessaire.
  - Les exigences de rotation du serveur (§3.3) sont marquées résolues dans
    la transaction qui accepte l'époque.

### 3.2 Nouvelle conversation, nouveaux membres, nouveaux appareils

- Une conversation chiffrée v2 est **créée avec son époque 1** dans la même
  requête : le serveur ne génère aucune clé. La conversation est alors v2 pour
  toujours (§12).
- Dès qu'une conversation est v2, le serveur refuse toute écriture v1 :
  partage de clé v1, demande de resynchronisation v1, message v1.
- Un membre sans appareil certifié est « en attente » : il reçoit l'époque
  courante dès qu'un appareil membre la lui enveloppe. Il ne reçoit jamais une
  clé du serveur.
- Un appareil nouvellement certifié ne reçoit que les époques **créées après
  son approbation**. L'historique antérieur passe par un transfert explicite
  depuis un appareil du même compte, ou par la récupération.

### 3.3 Rotation

- **La décision appartient au client** : si les destinataires de l'époque
  courante diffèrent de l'ensemble actuel des appareils certifiés des membres
  actuels, le client crée une époque avant tout envoi.
- Déclencheurs :
  - appareil certifié ajouté, révoqué ou mis à l'écart (§12) ;
  - membre ajouté ou retiré. Celui qui retire un membre crée l'époque
    suivante aussitôt, sans attendre un envoi ; après un départ, le premier
    membre restant qui l'apprend le fait ;
  - réglage « exclure les navigateurs » modifié ;
  - réinitialisation d'identité, usage de la récupération ;
  - au plus tard, 30 jours ou 10 000 messages par époque. Les 30 jours se
    comptent depuis l'acceptation locale de l'époque, jamais depuis la date
    que son créateur a signée.
- Le serveur publie aussi des exigences de rotation (confort). Leur absence ne
  dispense jamais un client de la règle ci-dessus.
- Un membre sans appareil certifié ne bloque pas une rotation : il est exclu de
  l'époque, et le reçoit dès qu'il a un appareil certifié.

### 3.4 Réception

Un client rejette un message :

- signé par un appareil révoqué, ou dont le certificat ne se vérifie pas ;
- chiffré sous une époque marquée compromise, s'il est postérieur à la date de
  compromission ;
- chiffré sous une époque qui n'est plus la courante depuis plus de 24 heures
  (fenêtre de tolérance pour les messages en vol) ;
- envoyé par un membre parti (retrait ou départ) plus de 24 heures après que
  l'appareil a appris ce départ, même sous l'époque courante.

Les 24 heures se comptent à l'horloge de l'appareil, depuis l'acceptation
locale de l'époque suivante ou du changement d'appartenance.

**Découverte d'une conversation** (v0.4.32, vu à la recette croisée iOS et
web du 05/10) : un appareil qui découvre une conversation (aucune époque
connue) ouvre aussi les époques antérieures dont il est destinataire (`GET
…/epochs/{n}`, au plus 32 avant la courante), puis la courante. Sinon, un
groupe renouvelé avant sa première relève garderait ses premiers messages
illisibles pour lui. Une époque dont il n'est pas destinataire répond 404 et
se saute. La fenêtre de 24 heures part de cette acceptation locale.

**Époque confirmée après coup** (v0.4.38) : une époque passée dont la clé
restaurée vient d'être confirmée (§2.8) est acceptée à la confirmation. Sa
fenêtre de 24 heures part de cette acceptation locale, même si l'époque
suivante a été acceptée bien avant : sinon l'historique restauré resterait
illisible.

### 3.5 Manifeste d'époque

Le manifeste permet à chaque destinataire de vérifier qui reçoit l'époque, et
sur quel état d'appartenance repose cette liste. Il permet aussi à un appareil
qui n'a pas reçu l'époque, par exemple un nouvel appareil, de constater qu'une
conversation est v2 (§12).

- Ligne de destinataire : `<userId>\n<deviceId>\n<platform>\n<empreinte>`, où
  `empreinte = b64url(SHA-256(identityKey ‖ signingKey))` (§2.3). Lignes triées
  par `userId` puis `deviceId`, dans l'ordre des octets UTF-8. Lecture
  stricte : quatre champs, plateforme de l'ensemble fermé (D.2), empreinte au
  format d'un condensat, un appareil par ligne, de 1 à 500 lignes.
- `recipientsDigest = b64url(SHA-256("SQ-E2EE-V2-EPOCH-RECIPIENTS\n1" ‖ ("\n" ‖ ligne)*))`.
- Chaîne signée par l'appareil créateur, format 2 (v0.4.7) :
  `SQ-E2EE-V2-EPOCH-MANIFEST\n2\n<conversationId>\n<epochNumber>\n<creatorUserId>\n<creatorDeviceId>\n<keyCommitmentB64>\n<recipientCount>\n<recipientsDigest>\n<excludesWeb>\n<membershipChangeNumber>\n<membershipDigest>\n<createdAtMs>`,
  où `excludesWeb` vaut `0` ou `1`. Le format 1, sans état d'appartenance,
  n'a jamais servi à l'exécution : il est retiré. Toute autre version est
  refusée.
- **État d'appartenance** (D.4) : `membershipChangeNumber` (au moins 1) est
  le dernier changement pris en compte. `membershipDigest` est le
  `previousChangeDigest` qu'aurait le changement suivant :
  `b64url(SHA-256(octets UTF-8 de sa chaîne))`, sans saut de ligne final ni
  remplissage (D.0). Les changements étant chaînés, ce condensat engage tout
  le préfixe.
- **Époque 1** : la genèse est exactement les changements 1 à
  `membershipChangeNumber`, de la forme stricte de D.4. Ils sont tous signés
  par `creatorDeviceId`, et `creatorUserId` fait partie des membres.
  - Un appareil mémorise le premier manifeste d'époque 1 vérifié pour une
    conversation, et refuse tout autre (§12).
  - Sans manifeste d'époque 1, aucun changement n'est traité comme genèse :
    le client échoue fermé. Le serveur sert ce manifeste à tout membre,
    quelle que soit l'époque de son arrivée.
- **Vérification par chaque destinataire** :
  - il relit la chaîne d'appartenance jusqu'à `membershipChangeNumber`, après
    avoir synchronisé une chaîne locale plus courte, puis compare le
    condensat : un écart est refusé ;
  - le numéro ne recule jamais d'une époque acceptée à la suivante ; il peut
    rester égal (rotation d'appareil, 30 jours) ;
  - l'époque 1 repose sur toute la genèse (`membershipChangeNumber` égal à
    sa longueur), et aucune autre sur une genèse partielle ;
  - le créateur et chaque destinataire sont membres à cet état ;
  - la ligne de l'appareil qui lit est exactement son appareil certifié
    (utilisateur, plateforme, empreinte) ;
  - `excludesWeb` égale l'état de la chaîne à ce numéro, et le manifeste n'a
    aucune ligne `web` quand il vaut `1` ;
  - un appareil certifié d'un membre absent de la liste est signalé, pas
    refusé : sa certification a pu suivre la création de l'époque.
- **Genèse gardée** : l'appareil garde la chaîne avant la genèse, et ne garde
  rien tant que toute la chaîne n'est pas relue. À chaque passage, il exige
  que la chaîne gardée reproduise la genèse enregistrée (longueur, condensat
  de son dernier changement, auteur). La partie gardée ne se revérifie pas
  contre l'annuaire du jour : un auteur révoqué depuis ne casse pas la
  relecture.
- **Premier contact** (limite, v0.4.7) : un appareil qui découvre une
  conversation se fie à la première genèse vérifiée que le serveur lui sert.
  Un serveur malveillant peut ainsi présenter une conversation divergente à un
  nouvel arrivant. Parades prévues côté app : genèse (auteur, administrateurs)
  et « qui m'a ajouté » en messages système vérifiés, annuaire limité aux
  membres affichés, numéros de sécurité (§2.4).
- Le serveur stocke le manifeste, sa signature et la liste des lignes. Il les
  sert avec l'époque, y compris à un appareil qui n'en est pas destinataire.
  Dans la transaction qui accepte une époque, il refuse un
  `membershipChangeNumber` qui n'est pas le dernier changement accepté :
  `409 E2EE_MEMBERSHIP_STALE`, avec l'état courant. Sinon, un membre tout
  juste retiré recevrait encore la clé.
- Alphabets : `keyCommitmentB64` en base64 standard avec remplissage,
  `recipientsDigest` et `membershipDigest` en base64url sans remplissage
  (D.0).
- Vecteurs : `epoch-manifest-v2` (format, DER non canonique compris) et
  `epoch-binding-v1` (liaison à la chaîne, cas négatifs compris).

---

## 4. Messages

Format existant, v1 de l'enveloppe : annexe A.4. Vecteur :
`message-envelope-v1.json` (à corriger : sa charge doit être une charge
`signalquest.e2ee-content` valide).

### 4.1 Chiffrement et signature

- Clé de message = HKDF-SHA256 de la clé d'époque, avec un **sel
  déterministe** lié à `(conversation, époque, appareil, clientRequestId)`
  (annexe A.4). Nonce aléatoire de 96 bits.
- L'AAD est une chaîne canonique (annexe A.4). Elle lie l'engagement d'époque,
  le TTL et le condensat des blobs, mais **pas le type de contenu** : le `kind`
  voyage uniquement dans la charge chiffrée.
- **Chiffrer puis signer** : la signature ECDSA de l'appareil couvre l'AAD, le
  nonce et le chiffré, dans leur **forme textuelle base64 exacte**. Le serveur
  stocke et renvoie ces chaînes à l'octet près.
- Signatures en **forme low-S** : le signataire normalise (`s → n − s`), et le
  vérificateur rejette toute signature high-S (§15).
- Le destinataire vérifie la signature et le certificat **avant** de
  déchiffrer.

### 4.2 Identité d'un message

- Identité canonique : `(conversationId, senderDeviceId, clientRequestId)`.
- Référence : `messageRef = b64url(SHA-256("SQ-E2EE-V2-MESSAGE-REF\n1\n<conversationId>\n<senderDeviceId>\n<clientRequestId>"))`.
  C'est elle, et non un identifiant du serveur, que visent réponses, éditions,
  suppressions, réactions et votes (charge v2, §5.2).
- **Déduplication** sur l'identité canonique, conservée à vie : le serveur
  refuse un doublon, et le client garde le premier vu. Deux charges signées
  différentes pour la même identité sont une **équivoque** : elles sont
  signalées à l'utilisateur, et aucune n'est affichée.

### 4.3 Ordre et trous (enveloppe v2)

- La charge v2 porte `sentAtMs` (horloge de l'appareil) et un **compteur
  monotone par appareil et par conversation**. Le compteur figure aussi dans
  l'AAD de l'enveloppe v2.
- Un client qui voit un trou dans le compteur d'un appareil l'affiche (« des
  messages de X n'ont pas été reçus »).

### 4.4 Métadonnées visibles du serveur

| Donnée | Visible | Remarque |
|---|---|---|
| Conversation, membres, appareils | oui | nécessaires au routage |
| Expéditeur (appareil), horodatage serveur | oui | |
| Numéro d'époque, engagement de clé | oui | |
| Taille du chiffré | par paliers | bourrage de l'enveloppe v2 (§4.5) |
| Nombre de blobs, taille des blobs | par paliers | Padmé (§6.4) |
| TTL (messages éphémères) | oui | lié dans l'AAD |
| Type de contenu, réponse citée, mentions | **non** | dans la charge chiffrée |
| Participants d'un appel, durée | oui | le média reste chiffré |

### 4.5 Bourrage (enveloppe v2)

Clair = `charge ‖ 0x80 ‖ 0x00…` jusqu'au palier suivant (256 octets jusqu'à
4 Kio, puis puissances de deux). Le destinataire retire le bourrage et rejette
toute forme invalide. Vecteurs dédiés.

---

## 5. Charge utile (`signalquest.e2ee-content`)

### 5.1 Version 1 (existante)

Schéma exact : annexe A.6. Vecteur : `content-payload-v1.json`. Types :
`TEXT`, `EDIT`, `REACTION`, `DELETE`, `MEDIA`, `AUDIO`, `LOCATION`,
`LIVE_LOCATION`, `CARD` (`SPEEDTEST`, `RADIO`, `DRIVE_TEST`), `POLL`,
`POLL_VOTE`, `TASK`. Clés exactes, tailles bornées, `targetMessageId` au format
d'identifiant opaque.

### 5.2 Version 2 (proposée)

Changements, chacun avec ses vecteurs, dont des vecteurs négatifs :

- cibles et réponses par `messageRef` (§4.2) au lieu d'un identifiant serveur ;
- `sentAtMs` et compteur par appareil (§4.3) ;
- clé de franking en tête du clair (§11) ;
- `AUDIO` : forme d'onde (64 octets en base64) ;
- `MEDIA` et `AUDIO` : miniature en **manifeste imbriqué** `thumbnail`, comptée
  dans la limite de 20 manifestes ;
- `POLL_CLOSE` (cible = `messageRef` du sondage) ;
- réactions : emoji normalisé (§8) ;
- `CARD` : type `SITE` (fiche d'antenne) et `POST` (publication partagée) ;
- longueurs comptées en octets UTF-8 (§15).

Un client qui reçoit une version ou un `kind` inconnu affiche « Contenu non pris
en charge : mets à jour l'app » et n'interprète rien.

### 5.3 Autorisations

Elles sont vérifiées par chaque client, par **utilisateur** certifié (tous ses
appareils), jamais par appareil :

- `EDIT`, `DELETE` et `POLL_CLOSE` : seul l'auteur du message visé ;
- `TASK` : création par tout membre ; changement de statut par l'auteur ou un
  assigné ;
- une action non autorisée est ignorée et journalisée localement, sans contenu.

---

## 6. Photos, vidéos et fichiers (blobs)

Format exact : annexe A.5. Vecteur : `blob-chunks-v1.json`.

### 6.1 Chiffrement

- Une clé de média aléatoire de 32 octets par fichier. La clé de morceau en est
  dérivée par HKDF, liée au `blobId` (annexe A.5).
- `blobId` : 128 bits aléatoires encodés au format opaque. Le serveur refuse un
  doublon.
- Morceaux de 256 Kio. Le nonce est un préfixe aléatoire de 8 octets suivi d'un
  compteur 32 bits big-endian. L'AAD de chaque morceau lie `blobId`,
  l'algorithme, l'index, la longueur claire du morceau et `FINAL` ou `MORE`.
- **Découpage** calculé depuis `plaintextSize` : un fichier vide donne un seul
  morceau `FINAL` de 0 octet ; un multiple exact de 256 Kio ne donne pas de
  morceau vide ; tout octet après le morceau `FINAL` est rejeté.
- Chiffrement en flux, fichier vers fichier.

### 6.2 Manifeste

Clés exactes : annexe A.5 (tailles en chaînes décimales, condensats SHA-256
du clair et du chiffré). Les deux condensats sont **vérifiés avant tout
affichage**, et dans l'outil de modération.

### 6.3 Transport

- Routes :
  1. `POST /api/e2ee/v2/blobs` ;
  2. `PUT /blobs/{id}/parts/{n}`, par parts de 5 à 8 Mio, la dernière pouvant
     être plus petite ;
  3. `POST /blobs/{id}/complete` ;
  4. `GET /blobs/{id}/download`, qui donne une URL signée de courte durée
     pour l'hôte public.
- Les blobs chiffrés sont rangés sous un **préfixe privé**, jamais servi par
  une URL publique non signée.
- Le serveur stocke des octets opaques. Il NE DOIT PAS inspecter, redimensionner
  ni transcoder. Un blob non référencé sous 24 heures est supprimé, sauf s'il
  est gelé par un signalement (§11).
- Un message n'est accepté que si ses blobs sont complets et ont été créés par
  le **même appareil émetteur**.
- **Purge** : la suppression chiffrée (`DELETE`) est invisible du serveur.
  L'émetteur envoie donc aussi une **demande de purge signée** (requête
  signée, annexe A.2) qui cite les `blobId` du message supprimé. Cette
  demande et l'expiration du TTL purgent chiffrés et blobs, sauf gel par un
  signalement.

### 6.4 Côté client

- Tailles publiées par paliers Padmé : bourrage chiffré, retiré à la lecture.
- File d'envoi durable : chiffré sur disque, clé de média dans le trousseau
  jusqu'à l'envoi.
- Déchiffrement vers un fichier temporaire protégé, exclu des sauvegardes
  (iOS : `NSFileProtectionComplete` ; Android : stockage privé de l'app,
  sauvegarde désactivée). Il n'est affiché qu'après vérification des
  condensats. La lecture progressive d'une vidéo est permise morceau par
  morceau, puisque chaque morceau est authentifié. Tout est purgé à la
  déconnexion et à la révocation.
- Transférer un fichier vers une autre conversation le **rechiffre** avec une
  nouvelle clé de média.
- Limites :
  - 100 Mio par fichier et 200 Mio par message, plus un quota par compte fixé
    avec la capacité disque (décision du 30/09). Le format admet jusqu'à
    512 Mio (annexe A.5) ;
  - au-delà de 50 Mio en données mobiles, une confirmation est demandée ;
  - en itinérance, quand la plateforme sait la détecter (Android), le
    téléchargement automatique se fait en Wi-Fi seulement, par défaut ;
    iOS ne sait pas la détecter, il s'en tient à la confirmation et au Mode
    données réduites.

---

## 7. Notes vocales

- `AUDIO` : manifeste du blob audio (AAC-LC en M4A, recommandé partout),
  `durationMs`, forme d'onde (charge v2) et transcription facultative.
- La transcription se fait **uniquement sur l'appareil**. Le serveur NE DOIT PAS
  transcrire une note d'une conversation chiffrée, v1 comprise.

---

## 8. Réactions

- `REACTION` : cible, emoji, `ADD` ou `REMOVE`.
- Format à l'octet, envoi, agrégation et notification : D.16 (v0.4.39), qui
  prime sur cette section.
- Emoji : **un seul** emoji RGI, pleinement qualifié (avec `FE0F`), en NFC, de
  64 octets UTF-8 au plus (32 en v1 ; 95 séquences RGI de 15.1 dépassent 32). La référence est la liste `emoji-test.txt`
  d'**Unicode 15.1** (statut `fully-qualified`), embarquée par chaque client,
  puisque Android n'offre pas d'API avant l'API 33. Tout autre emoji est
  rejeté.
- Agrégation par `(utilisateur, cible, emoji)`. `ADD` et `REMOVE` sont
  idempotents, et le dernier événement de cet utilisateur l'emporte.
- Notification : l'auteur du message visé seulement, par une alerte
  générique que l'extension précise après déchiffrement (D.16, décision
  produit du 20/10).

---

## 9. Sondages

- `POLL` : question, 2 à 20 options avec des identifiants aléatoires,
  `multipleChoice`, `closesAt` facultatif.
- `POLL_VOTE` : cible, `optionIds`. Le dernier vote de l'utilisateur l'emporte,
  selon son compteur (§4.3). Un vote vide retire le vote. Un vote qui cite une
  option inconnue, ou plusieurs options quand `multipleChoice` est faux, est
  **ignoré en entier**.
- `POLL_CLOSE` (v2) : seul l'auteur peut clore. `closesAt` se juge sur
  l'horloge du serveur (horodatage de réception des votes).
- Décompte par les clients. Les votes ne sont pas anonymes entre membres.

---

## 10. Appels audio et vidéo

### 10.0 Règles d'usage (décision produit du 30/09)

- **Conversation v2** : un appel est toujours chiffré de bout en bout.
  - Si un appareil certifié d'un membre n'a pas la capacité « appels
    vérifiés » (§12), l'appel est indisponible, avec « Un membre doit mettre à
    jour SignalQuest ». Jamais de repli en transport seul.
  - Un membre sans appareil certifié (app trop ancienne) ne compte pas dans
    l'intersection. Il ne sonne pas et ne peut pas rejoindre.
- **Conversation v1** (ancien chiffrement, clé connue du serveur) : l'appel
  reste possible, protégé pendant le transport seulement.
  - L'appelant voit d'abord la confirmation « Appel non chiffré de bout en
    bout » ; un appel reçu porte la même mention.
  - Le serveur ne marque jamais un appel de conversation v1 comme chiffré.
- **Exigence** : le jalon A (§16) livre les appels chiffrés sur iOS, Android et
  le web avant la prochaine bêta TestFlight iOS.

### 10.1 Descripteur d'appel

- `callId` est **choisi par l'appelant** : 128 bits aléatoires au format
  opaque (annexe A.1). Le serveur refuse un `callId` déjà utilisé
  (`409 CALL_ID_TAKEN`). Le descripteur peut ainsi le contenir dès l'appel
  d'initiation.
- L'appelant crée un **descripteur signé par son appareil** :
  `SQ-E2EE-V2-CALL-DESCRIPTOR\n1\n<conversationId>\n<callId>\n<callerDeviceId>\n<epochId>\n<epochNumber>\n<keyCommitmentB64>\n<callNonceB64>\n<createdAtMs>`,
  où `callNonce` est un aléa de 32 octets.
- Le serveur relaie le descripteur tel quel, dans une **nouvelle clé JSON**
  `e2eeV2` (`descriptor`, `signatureB64`, `callerDeviceId`, annexe D.11) :
  - dans la réponse d'initiation ;
  - dans la notification VoIP ou FCM ;
  - dans `/api/calls/pending`.

  Il ne remplit jamais les anciennes clés `e2ee` et `e2eeRequired`, pour
  rester compatible avec les apps déjà publiées. Il enregistre le
  descripteur, sa signature, l'appareil appelant et le `callNonce` (unique).
- Pour un appel chiffré, le serveur ne fait sonner, et ne délivre de jeton
  LiveKit, qu'aux appareils certifiés dotés de la capacité « appels vérifiés ».
- L'appelé vérifie la signature et le certificat de l'appelant, puis refuse :
  - une époque qui n'est pas la **plus récente active** qu'il connaît ;
  - pour une sonnerie, un descripteur de plus de 60 secondes. Pour une
    jonction tardive ou un transfert, le descripteur est accepté tant que le
    serveur donne l'appel pour actif, sous la même règle d'époque, et au plus
    12 heures après sa création : un ancien appel ne peut pas être rejoué ;
  - un `callId` que l'appareil a déjà vu se terminer : il le garde sur le
    disque avec ses nonces, et ne le rejoint plus jamais ;
  - un `callNonce` déjà vu pour un autre `callId`. Le serveur refuse lui
    aussi un `callNonce` déjà enregistré (`409 CALL_NONCE_TAKEN`).

### 10.2 Clé de trame

- Clé = HKDF-SHA256 de la clé d'époque, avec le sel
  `SHA-256("SQ-E2EE-V2-CALL-FRAME-SALT\n2\n<conversationId>\n<epochNumber>\n<callId>\n<callNonceB64>")`
  et l'info `signalquest-e2ee-v2-call-frame-key-v2` : 32 octets. La version 1
  existante (sans `callNonce`, annexe A.7) est remplacée, avec un nouveau vecteur
  `call-frame-key-v2`.
- Aucune clé ne transite.

### 10.3 Réglages LiveKit figés, sur les trois SDK

SDK de référence : `client-sdk-swift` 2.21.0, `livekit-android` 2.27.0,
`livekit-client` (JS) 2.18.x. Chaque changement de version refait le vecteur et
l'appel croisé. En Swift, la 2.15.0 est la première à exposer
`discardFrameWhenCryptorNotReady` et `keyDerivationAlgorithm`, et la 2.20.0 la
première à ne plus perdre, à la connexion, la réponse de l'app à l'offre du
serveur.

- **Tous les réglages sont posés explicitement**, jamais laissés aux défauts,
  qui diffèrent d'un SDK à l'autre.
- Mode clé partagée. Passphrase = la **chaîne** UTF-8 base64 standard de 44
  caractères de la clé de trame. Android : `setSharedKey(String)`. Web : une
  chaîne et non un `ArrayBuffer`, sans quoi la dérivation change.
- `keyDerivationAlgorithm = PBKDF2` et `ratchetSalt = "LKFrameEncryptionKey"`,
  explicites. Le vecteur `livekit-shared-key-v1` fige la phrase de passe
  installée à l'index 0 et tous ces réglages ; chaque SDK les relit. La
  dérivation PBKDF2 interne (itérations, taille effective de la clé AES)
  n'est pas exportable par tous les SDK : elle est établie par les appels
  croisés chiffrés entre les trois plateformes (05/10/2026), refaits à chaque
  changement de version d'un SDK.
- `ratchetWindowSize = 0`, `keyRingSize = 16`, `encryptionType = gcm`,
  `discardFrameWhenCryptorNotReady = true`, et `failureTolerance` à une même
  valeur explicite partout : 10, proposée par iOS dans le ticket COM-1
  (annexe C) et confirmée par Android (même code natif, même sens), à
  confirmer par le web. Les défauts d'Android diffèrent sur trois points
  (`ratchetWindowSize` 16, `failureTolerance` -1,
  `discardFrameWhenCryptorNotReady` faux) : d'où la règle de tout poser.
- **Marqueur « non chiffré »** (`uncryptedMagicBytes`) et **SIF** :
  - selon l'implémentation, un marqueur vide peut désactiver le passage en
    clair, ou au contraire faire passer toute trame pour non chiffrée ;
  - la valeur n'est figée qu'après un test, sur chaque SDK, prouvant qu'une
    trame non chiffrée injectée n'est **jamais rendue** ;
  - d'ici là, la valeur explicite est `LK-ROCKS`.
- **Un appel garde l'époque de son descripteur.** L'index de clé des médias
  n'est pas pilotable dans tous les SDK : on ne change donc pas de clé
  pendant un appel.
  - Un changement qui imposerait une nouvelle époque met fin à l'appel :
    membre ou appareil retiré, révoqué ou mis à l'écart. L'app affiche
    « L'appel a pris fin : la conversation a changé de clé ». Au plus tard, le
    client y met fin dès qu'il enregistre une époque plus récente pour la
    conversation de l'appel. Le serveur y met fin aussi, sans attendre une
    app, quand un appareil qui a reçu un jeton pour cet appel est retiré, ou
    que son compte sort de la conversation ou est supprimé : `ENDED` et
    événement `ended` (`CANCELLED` et `cancelled` si l'appel sonnait encore),
    puis salle supprimée. Sans cela, l'appareil garderait un jeton valable une
    heure.
  - L'appel peut être relancé sous la nouvelle époque.
  - `ratchetKey` est interdit.
- **SIF** : les trois SDK appliquent d'office celui du serveur, à chaque
  réponse de jonction. Il est neutralisé par **32 octets aléatoires**, inconnus
  du serveur, posés après chaque jonction, ou par un correctif du SDK ; jamais
  par une valeur vide, que les SDK JS (livekit-client 2.18) et Android (2.27)
  ignorent en gardant l'ancien marqueur. Le test négatif de COM-1 le prouve.
  - Le SDK Swift le repose à chaque réponse de jonction, donc à chaque
    **reconnexion complète**, qui réintègre aussi les participants sans
    événement. **Le SDK ne fait donc jamais de reconnexion complète dans un
    appel chiffré.** Une reconnexion rapide laisse l'appel continuer, 10
    secondes au plus. Ensuite, ou dès le début d'une reconnexion complète,
    l'app quitte la salle et rejoint le même appel comme une première fois
    (§10.6).
  - Une reconnexion rapide garde les chiffreurs. Ceux-ci ne réannoncent
    « OK » qu'après une erreur (constaté avec Swift 2.17.0) : leurs états
    restent valables et ne sont jamais remis à zéro, sans quoi l'appel ne
    redeviendrait jamais vérifié.
- **Canal de données chiffré** sur les trois SDK. Un paquet non chiffré est
  refusé. La preuve de jonction y passe.
- Un SDK qui ne permet pas ces réglages n'offre pas d'appel chiffré : il est
  monté de version ou corrigé. En Swift, les deux derniers réglages existent
  depuis 2.15.0 ; la 2.17.0 corrige aussi le chiffrement du
  canal de données (COM-1). Le marqueur SIF reçu à chaque jonction y est
  remplacé par 32 octets aléatoires dès la jonction terminée.

### 10.4 Vérification et fermeture par défaut

- Un appel dans une conversation v2 **est** chiffré. Le client le vérifie
  localement (§12) : il ne rejoint jamais en clair une conversation qu'il sait
  chiffrée, quoi que dise le serveur. Le serveur peut rendre le chiffrement
  obligatoire, jamais le retirer : une notification qui annonce un appel
  chiffré ne redescend pas en clair sur la foi de `pending`.
- **Fin d'appel** : à la moindre perte de confiance, le média s'arrête avant
  tout aller-retour réseau ; le serveur n'est prévenu qu'ensuite.
- **Ordre de démarrage** :
  - aucune piste locale (micro, caméra) n'est publiée avant que la clé de
    trame soit posée ;
  - elle n'est publiée que chiffrée, avec `encryptionType` = `gcm` vérifié
    sur la publication ;
  - une piste locale que le serveur annonce non chiffrée est retirée
    aussitôt, et l'appel se termine ;
  - le SDK Swift n'attache le chiffreur qu'après la réponse du serveur à la
    publication, alors que la négociation peut partir avant : une piste est
    donc publiée muette, puis réactivée seulement une fois sa publication en
    `gcm` et son chiffreur dans l'état « OK » ;
  - une piste distante n'est jouée qu'une fois son participant prouvé (§10.4,
    preuve de jonction) et son chiffreur dans l'état « OK ». Un participant
    sans preuve valide a 30 secondes à partir de son arrivée, au lieu de 10.
    S'il revient sous un nouveau `sid`, avec ou sans départ annoncé, il a un
    nouveau délai de 30 secondes, sous le plafond de 45 secondes du §10.6,
    « Personne sans preuve ».
- Toute piste distante non chiffrée est refusée : désabonnement et fin de
  l'appel.
- Une piste n'est rendue que lorsque son cryptor est dans l'état « OK ».
  - Sous Android, l'état `E2EEState` vaut `NEW`, `OK`, `KEY_RATCHETED`,
    `MISSING_KEY`, `ENCRYPTION_FAILED`, `DECRYPTION_FAILED` ou
    `INTERNAL_ERROR`. Swift et JS ont les mêmes états sous d'autres noms.
  - `NEW` attend l'état « OK ».
  - `KEY_RATCHETED` ne doit pas survenir, puisque le ratchet est interdit. Il
    est traité comme une erreur.
- **Identité LiveKit** : dans un appel chiffré, le serveur émet le jeton pour
  un appareil certifié, authentifié par requête signée, jamais pour le compte
  seul. L'identité vaut `<userId>.<deviceId>` ; le « . » est hors de
  l'alphabet opaque (A.1), la découpe est donc sans ambiguïté. Deux appareils
  d'un même compte peuvent ainsi rejoindre le même appel sans s'éjecter. Les
  appels en clair gardent l'identité du compte, pour les apps installées.
- **Preuve de jonction** : à la jonction, chaque participant envoie une
  preuve signée par son appareil, qui lie son identité LiveKit à son appareil
  certifié.
  - Chaîne signée :
    `SQ-E2EE-V2-CALL-JOIN\n1\n<conversationId>\n<callId>\n<callNonceB64>\n<livekitIdentity>\n<userId>\n<deviceId>\n<joinedAtMs>`.
  - Elle est envoyée dès la jonction, sur le canal de données chiffré
    (§10.3), sujet `sq.e2ee.join`, en paquet fiable (annexe D.11). Android :
    `DataPacketCryptorManager`.
  - Un nouvel arrivant n'a pas reçu les preuves déjà envoyées. Chaque
    participant lui adresse donc la sienne : à son arrivée, puis en réponse à
    sa première preuve valide, qui montre que son canal fonctionne. Après une
    reprise (§10.6), le participant signe une nouvelle preuve, avec un
    `joinedAtMs` strictement plus grand que le précédent. Ceux qui sont restés
    renvoient la leur, inchangée. Dans une même salle et sous un même `sid`,
    une preuve reçue deux fois est sans effet.
  - Le serveur peut perdre un paquet envoyé avant d'avoir annoncé un
    participant, ce qui prend jusqu'à environ 3 secondes (constaté avec
    livekit-server 1.13.7). Chacun diffuse donc sa preuve à sa jonction, à
    chaque arrivée annoncée, à chaque nouveau `sid` d'une identité déjà
    connue, et au retour d'une liaison, la sienne ou celle d'une autre
    personne, tant que quelqu'un de présent n'est pas prouvé, puis la
    rediffuse 1, 2, 4 et 7 secondes plus tard. Les doublons sont sans effet.
  - Un paquet chiffré dont le serveur n'a pas encore annoncé l'émetteur est
    ignoré : ni accepté, ni motif de coupure. Un paquet en clair coupe
    l'appel, même d'un émetteur inconnu.
  - L'adressage n'est qu'une optimisation. Chiffré, un paquet porte ses
    destinataires dans sa charge : le SFU ne les voit pas et le diffuse à
    toute la salle (constaté dans Swift 2.17.0 et Android 2.27.0). Chacun
    traite donc toute preuve valide reçue, adressée ou non. On ne répond qu'à
    la première preuve valide de chaque couple identité et `sid`, ce qui borne
    les échanges.
  - La preuve passe, comme toute donnée d'un appel chiffré, par le canal de
    données chiffré, jamais en clair. Chaque plateforme active ce chiffrement
    (Android 2.27.0 : `dataChannelEncryptionEnabled = true`) et pose la clé
    avant la jonction : aucun arrivant n'attend la clé.
  - Le destinataire vérifie :
    - l'appel : `conversationId`, `callId` et `callNonceB64` ;
    - `livekitIdentity`, égale à l'identité de l'émetteur du paquet et à
      `<userId>.<deviceId>` de la preuve (une preuve où elle diffère est mal
      formée) ;
    - un appareil certifié d'un membre, doté de la capacité « appels
      vérifiés » (§12), jamais l'appareil local ;
    - la signature, en forme low-S.
  - Une preuve invalide met fin à l'appel aussitôt. L'identité portant
    l'appareil, elle n'en change jamais en cours d'appel. Seule exception :
    une preuve bien signée, du bon appel et de la bonne identité, mais trop
    ancienne. Elle peut être un simple retard : elle est ignorée, et sans
    preuve neuve dans le délai du §10.6 l'appel prend fin.
    - Pour celui qui est resté, quand la personne est revenue sous un nouveau
      `sid` : `joinedAtMs` inférieur ou égal au dernier prouvé.
    - Pour celui qui revient : strictement inférieur seulement. Ceux qui sont
      restés renvoient leur preuve d'origine, donc la même valeur. L'égalité
      n'est acceptée que pour la première preuve acceptée de chaque identité
      dans la nouvelle salle.
  - Un participant présent, sans preuve valide au bout de son délai (30
    secondes, §10.6), met fin à l'appel, avec « Appel chiffré impossible ».
  - Tant qu'un participant n'a pas prouvé son appareil, rien de lui n'est
    rendu ni remis à l'app, et le cadenas reste absent.
  - Le nom affiché d'un participant est celui de l'utilisateur prouvé, lu
    sur l'appareil parmi les membres de la conversation, jamais le nom du
    jeton LiveKit, que choisit le serveur. À défaut : « Participant ».
  - Vecteur : `call-join-proof-v1`.
- Les états d'erreur (clé manquante, échec de chiffrement ou de déchiffrement,
  erreur interne) retirent le cadenas et l'annoncent : l'appel prend fin
  aussitôt. Deux exceptions : le remplissage du serveur, et l'ancienne salle
  qu'une app quitte pour une reprise (§10.6), dont les échecs de déchiffrement
  et les départs annoncés par le SDK ne comptent plus.
- **Remplissage du serveur** (accord iOS et Android du 23/12/2026) :
  livekit-server fabrique quelques images quand une personne s'en va, et
  quelques silences quand elle coupe son micro. Le marqueur SIF étant
  neutralisé (§10.3), ils donnent un échec de déchiffrement, parfois avant
  l'annonce du départ ou de la coupure. Le SDK les jette : rien n'en est rendu.
  - Sur une piste distante coupée, cet échec ne compte pas.
  - Au retour du micro ou de la caméra, une trame déchiffrée est attendue
    10 secondes ; sinon l'appel prend fin.
  - Sur une piste ouverte, l'appel prend fin après 5 secondes si la personne
    est toujours là et la piste toujours en échec. D'ici là, elle n'est pas
    rendue.
  - Ces deux délais ne comptent que les secondes pendant lesquelles au moins un
    paquet de la piste est arrivé. Sans paquet, il n'y a rien à déchiffrer, donc
    rien à juger ni à rendre : l'attente reprend quand les paquets reviennent,
    sans repartir de zéro.
  - Si le compteur de paquets n'est pas lisible, le temps compte toujours : un
    échec réel n'est jamais oublié. Un compteur dont le relevé n'avance plus
    pendant 3 secondes est tenu pour illisible (iOS).
  - Tant que l'attente dure, rien de la piste n'est rendu. Un déchiffrement
    réussi l'annule ; le départ de la personne ou la coupure de la piste aussi.
  - Le cadenas reste jusqu'au verdict pour une piste coupée ou déjà déchiffrée
    une fois ; jamais pour une piste qui ne l'a jamais été.
  - iOS ne juge pas pendant une reconnexion rapide, que son SDK annonce.
- Pas d'enregistrement composite, de transcription ni de résumé par le serveur
  pour un appel chiffré.
- Limite à écrire : avec une clé partagée, tout détenteur de l'époque peut
  écouter, y compris depuis un participant caché (jeton `hidden`). La clé ne
  sort pas du cercle des membres, mais n'authentifie pas l'émetteur d'une
  trame.
- Même limite pour les données : après déchiffrement, les SDK (Swift 2.17.0,
  Android 2.27.0) donnent comme émetteur l'identité écrite par l'émetteur
  lui-même dans le paquet chiffré. Un membre qui détient la clé peut donc
  attribuer un paquet à un autre participant.
  - Il ne peut pas usurper un appareil : la preuve est signée, et l'identité
    porte l'appareil.
  - Il peut faire échouer l'appel, par une preuve invalide attribuée à un
    autre comme par une trame mal chiffrée. La fermeture par défaut est
    gardée : un membre peut de toute façon interrompre un appel.

### 10.5 Discrétion

- Notification VoIP ou FCM d'une conversation v2 **sans nom d'appelant ni
  titre**. L'app retrouve le nom localement, parmi les membres de la
  conversation ; à défaut, elle affiche « Appel SignalQuest ».
- iOS : `includesCallsInRecents = true` pour tous les appels, chiffrés
  compris (décision produit du 06/10, v0.4.36). L'historique d'appels d'iOS,
  synchronisé par iCloud, porte alors le nom local de la conversation,
  l'identifiant opaque de la conversation (pour rappeler depuis Récents),
  l'heure et la durée de l'appel ; jamais son contenu.
- Android : `ConnectionService` autogéré, exclu du journal d'appels
  (`EXTRA_LOG_SELF_MANAGED_CALLS = false`, API 34 et plus).
- Opus à débit constant.

### 10.6 Reprise après une coupure

Cette section ne vaut que pour un appel chiffré.

- **Premier signe de coupure**, le premier des trois :
  - la perte du réseau annoncée par le système, aussitôt ;
  - une reconnexion annoncée par le SDK ;
  - l'absence de tout paquet sur la liaison des médias pendant 6 à 10
    secondes, réponses de liaison comprises, même si la signalisation répond
    encore.

  Le chronomètre part au premier signe ; pour un silence, entre le dernier
  paquet reçu et le moment où l'app le constate. L'app affiche
  « Reconnexion… » environ une seconde plus tard, et ne montre plus le cadenas
  fermé.
- **Coupure finie sans quitter la salle** : si la liaison revient dans la même
  salle avant que l'app l'ait quittée, la coupure est finie et le chronomètre
  s'arrête, sauf avant la fin d'une reprise, où l'ancien chronomètre continue.
  Aucune nouvelle preuve n'est demandée pour un `sid` qui n'a pas changé. Le
  cadenas revient dès que toutes les personnes présentes sont prouvées sous
  leur `sid` actuel ; c'est immédiat si aucun `sid` n'a changé et si personne
  n'est entré.
- **Chronomètre** : 30 secondes depuis le premier signe de coupure,
  reconnexion rapide comprise, mesurées à l'horloge, veille comprise. Au-delà,
  l'appel prend fin, avec la cause, et l'app prévient le serveur (`leave`) dès
  que le réseau le permet. Une app qui se réveille après ce délai met fin à
  l'appel sans essayer.
- **Fin de la reprise** : à la première preuve acceptée dans la nouvelle
  salle, ou après 10 secondes si personne n'y est entré. Elle arrête le
  chronomètre, pas l'appel. Une coupure suivante a son propre chronomètre, et
  ne compte dans les dix que si elle mène à une nouvelle salle. Avant la fin
  de la reprise :
  - sans nouvelle coupure, c'est le délai de preuve (« Personne sans preuve »)
    qui met fin à l'appel, pas le chronomètre de la reprise. Ce délai part de
    l'arrivée de chaque personne, comme au §10.4 : dans une salle encore vide,
    c'est l'attente de 35 secondes qui vaut ;
  - en cas de nouvelle coupure, l'ancien chronomètre continue. Une reconnexion
    rapide commencée dans la nouvelle salle garde pourtant ses 10 secondes,
    même si les 30 secondes passent.
- **Quitter la salle** : micro et caméra coupés, plus rien n'est joué ni
  montré, cadenas retiré. Ni `end` ni `leave`. L'ancienne salle est vraiment
  arrêtée avant `rejoin` : aucune jonction déjà lancée par le SDK ne peut
  aboutir après coup sous la même identité. Une plateforme qui ne peut pas le
  garantir met fin à l'appel. Si la personne raccroche pendant la coupure,
  l'app appelle `leave` aussitôt et n'essaie plus.
- **Gardé en mémoire seulement, jusqu'à la fin de l'appel** : la clé de trame,
  le descripteur vérifié, les clés publiques des appareils certifiés et le
  dernier `joinedAtMs` prouvé de chacun. Rien d'autre de vérifié avant la
  coupure n'est gardé.
- **`POST /api/calls/rejoin`**, requête signée, corps exactement `{callId}`.
  Le serveur revérifie l'appareil, le compte, la conversation et l'époque
  (courante et non compromise), retire l'ancienne connexion de la salle, puis
  rend un jeton de 2 minutes sous la même identité. Le descripteur rendu est
  identique, octet pour octet, à celui de l'appel ; sinon l'appel prend fin.
  Réponses et conduite à tenir : `docs/contracts/call-rejoin-v1.md`, dépôt du
  serveur.
- **Avant chaque essai**, une époque plus récente met fin à l'appel (§10.3).
- **Un seul essai à la fois, 8 secondes au plus, route comprise** : deux
  essais en parallèle s'éjecteraient sous la même identité. Pendant une
  reprise, une salle neuve fermée pour `DUPLICATE_IDENTITY` ou
  `PARTICIPANT_REMOVED` est un essai raté, pas une fin : un retrait en retard
  peut viser la nouvelle connexion. Dans un appel établi,
  `PARTICIPANT_REMOVED` reste une fin.
- **La preuve s'attache à l'identité et au `sid`.** Tout changement de `sid`
  remet la personne à « non prouvée », avec ou sans événement du SDK : rien
  d'elle n'est joué ni montré avant sa nouvelle preuve. L'app compare
  elle-même le `sid`, à chaque événement et à chaque piste.
- **Un départ de la salle ne termine plus l'appel** : une personne prouvée est
  attendue 35 secondes. L'événement du serveur (`ended`, ou `sync` avec
  `payload.leftBy` dans un groupe), sinon `GET /api/calls/{callId}` après 2
  puis 10 secondes, dit si elle a raccroché (`left`) ou perdu le réseau
  (`joined`). À la fin des 35 secondes, l'app appelle `leave` en tête-à-tête,
  et rien dans un groupe. Si plus personne d'autre n'est dans la salle, n'est
  attendu, ni ne sonne encore (`ringing`), l'app raccroche comme lors d'un
  départ ordinaire, avec `leave` pour elle.
- **Personne sans preuve** : jamais prouvée, ou revenue sous un nouveau `sid`
  et pas encore prouvée.
  - elle a 30 secondes pour prouver, à partir de son arrivée. L'état de sa
    liaison donné par LiveKit ne change pas ce délai ;
  - retirée par le serveur avant la fin de ce délai, elle est attendue comme
    une personne prouvée : état lu après 2 puis 10 secondes, 35 secondes au
    plus ;
  - si elle revient, avec ou sans départ annoncé, elle a un nouveau délai,
    sous le même plafond ;
  - plafond : 45 secondes depuis sa première arrivée ou, si elle avait déjà
    été prouvée, depuis son premier retour resté sans preuve ;
  - à la fin du délai ou au plafond : présente et sans preuve, l'appel prend
    fin pour tous, groupe compris, avec le message habituel de preuve
    manquante. Absente, l'app dit « Connexion perdue » et met fin à l'appel en
    tête-à-tête ; dans un groupe, elle n'est plus attendue et l'appel
    continue ;
  - pendant tout ce temps, rien d'elle n'est joué ni montré, et le cadenas
    reste ouvert. Une preuve invalide met toujours fin à l'appel aussitôt ;
  - tant que personne n'est prouvé, l'écran ne dit pas « En appel » et ne
    compte pas la durée. Chaque app garde son propre texte d'attente. L'état
    `LOST` donné par LiveKit peut servir à écrire « Reconnexion de… » et à
    ouvrir le cadenas, sans effet sur les délais ; micro coupé, il n'arrive
    pas, et l'autre n'est prévenu qu'au retrait, vers 21 secondes.
- **Dix reprises au plus par appel et par identité**, comptées des deux côtés.
  Celui qui revient compte les salles vraiment rejointes, pas les essais
  ratés ; ceux qui restent comptent les changements de `sid` de cette
  identité. Au onzième retour, l'appel prend fin.
- **Vecteur d'initialisation** : la clé de trame ne change pas, donc un même
  vecteur ne doit jamais servir deux fois. Cela repose sur ce que chaque SDK
  tire de neuf. Son et image : SSRC et horodatage de départ, au hasard à
  chaque salle sur le web ; SSRC, horodatage RTP et compteur sur Android et
  iPhone, sans aléa ajouté par le chiffreur. Canal de données : 32 bits
  aléatoires par paquet, plus, sur Android et iPhone, l'heure en millisecondes
  et environ 16 bits tirés à chaque salle. Son et image du web mesurés dans
  Chrome 159 ; canal de données du web lu dans livekit-client 2.18.8 ; le
  reste lu dans webrtc-sdk m125 à m150 (Android) et m150 (iPhone). Aucun sel
  de reprise n'est nécessaire tant que la limite de dix est tenue des deux
  côtés.
- Pendant la coupure, l'appel n'est pas inscrit parmi les terminés (§10.1), et
  l'app se dit occupée.

---

## 11. Modération (franking)

But : pouvoir signaler un contenu chiffré sans remettre la clé de la
conversation, et sans permettre un faux signalement ni un message insignalable.

- **Envoi** : le clair de l'enveloppe commence par une clé de franking
  aléatoire `fk` (32 octets), suivie de la charge. L'AAD signée contient
  `frankTag = HMAC-SHA256(fk, "SQ-E2EE-V2-FRANK\n1\n<conversationId>\n<senderDeviceId>\n<clientRequestId>\n" ‖ charge)`.
- **Réception** : le destinataire DOIT recalculer `frankTag` après
  déchiffrement, et rejeter le message en cas d'écart. Il conserve `fk`.
- **Serveur** : pour **chaque message v2, dès le premier**, il calcule
  `serverTag = HMAC-SHA256(Ks, "SQ-E2EE-V2-SERVER-TAG\n1\n<frankTagB64>\n<conversationId>\n<envelopeId>\n<senderUserId>\n<senderDeviceId>\n<serverTimeMs>\n<keyId>")`.
  `serverTimeMs` est un entier décimal en millisecondes et `keyId` un
  identifiant opaque. Il remet `serverTag` avec le message, et le
  destinataire le conserve. Un message sans `serverTag` ne serait jamais
  signalable. `Ks` ne quitte jamais l'API.
- **Signalement** : 50 messages au plus. Le rapport a deux parties liées :
  - **Partie en clair** (JSON canonique, §15) : `reportId`,
    `conversationId`, `reason` et, pour chaque message, `envelopeId`,
    `frankTagB64`, `serverTagB64` et `blobIds`. Elle ne révèle rien que le
    serveur ne connaisse déjà.
  - **Partie scellée** en HPKE (RFC 9180, mode de base : DHKEM(P-256,
    HKDF-SHA256), HKDF-SHA256, AES-256-GCM) pour la clé de modération
    **épinglée dans les apps**.
    - `info = "SQ-E2EE-V2-REPORT\n1\n" ‖ b64url(SHA-256(partie en clair))`.
    - Elle contient, pour chaque message, la charge exacte, `fk` et les
      clés de média des blobs concernés.
    - Aucune clé d'époque n'est transmise.
- **API** : elle vérifie chaque `serverTag` avec `Ks`, et que le signaleur
  était membre au moment des messages (historique, §2.5). Elle gèle les blobs
  cités. La clé privée de modération n'est **jamais** dans son environnement.
- **Outil de modération**, isolé et seul détenteur de la clé privée. Décision
  du 30/09 : c'est un outil en ligne de commande, hors ligne, sur le poste de
  l'administrateur. La clé privée y reste, avec une sauvegarde hors ligne.
  Signalements et blobs gelés sont gardés 90 jours après la décision de
  modération. L'outil :
  - ouvre la partie scellée et vérifie que son `info` correspond à la partie
    en clair ;
  - recalcule chaque `frankTag` à partir de `fk`, de la charge, et de
    `senderDeviceId` et `clientRequestId` rendus par la route
    d'administration (E.3, v0.4.11) ;
  - vérifie les condensats des blobs, puis affiche.
- Les implémentations HPKE, y compris un sous-ensemble maison (Android, qui
  n'a pas d'HPKE public avant son API minimale 29), DOIVENT passer les
  vecteurs de la RFC 9180 pour cette suite.
- Contexte : le signaleur peut joindre des messages voisins, mais seulement
  des messages qu'il a lui-même reçus, chacun franké.
- Un message modifié se signale dans sa version affichée, sa dernière
  édition autorisée (même cible, même auteur), qui part toujours. Suivent,
  tant que le rapport tient (50 éléments, 512 Kio), son original puis ses
  éditions intermédiaires, de la plus récente à la plus ancienne, chacune
  frankée : la modération lit ce que le signaleur a vu, et un message n'est
  jamais insignalable parce qu'il a été trop modifié (v0.4.11).
- Un message supprimé par son auteur, ou un message éphémère expiré, n'est
  plus signalable : sa charge et celles de ses éditions sont effacées des
  appareils. C'est une limite assumée (v0.4.11).
- L'utilisateur est prévenu, avant d'envoyer, que les messages signalés seront
  lisibles par l'équipe de modération.
- Vecteurs : `franking-v1` (`frankTag` et `serverTag`) et `report-v1`.

---

## 12. Capacités et états collants

- **Document de capacités**, signé par la clé de signature de l'appareil (et
  non par l'UIK, qu'il faudrait autrement réutiliser à chaque mise à jour de
  l'app).
  - JSON canonique (§15) :
    - `schema` (`signalquest.e2ee-capabilities`), `version` (`"1"`),
      `userId`, `deviceId` ;
    - `sequence`, strictement croissante, et `issuedAtMs` ;
    - `envelopeVersions`, `payloadVersions`, `kinds` ;
    - `features` (`blobs`, `voice`, `calls`, `liveLocation`…).
  - Chaîne signée :
    `SQ-E2EE-V2-DEVICE-CAPABILITIES\n1\n<b64url(SHA-256(document))>`.
  - Republié à chaque mise à jour de l'app et au moins tous les 30 jours. Un
    client refuse un document de séquence inférieure au dernier vu.
  - Vecteur : `device-capabilities-v1`.
- **Capacité d'une conversation** = intersection des capacités des appareils
  certifiés des membres dont le dernier document a moins de 90 jours.
  - Seul le document signé compte, pour les clients comme pour le serveur.
    L'en-tête `X-SQ-Capabilities` ne compte plus pour la v2.
  - Appareils pris en compte : certifiés, non révoqués et non mis à l'écart,
    des membres actuels. Un navigateur compte seulement s'il est approuvé et
    si `excludesWeb` n'est pas actif. Un membre sans appareil certifié ne
    compte pas (§10.0).
  - L'âge d'un document se compte depuis son `issuedAtMs` : à 90 jours pile,
    il ne compte plus.
  - Un membre dont le paquet de confiance est refusé (§2.4) rend la capacité
    indisponible : ses appareils sont inconnus. Sans aucun appareil pris en
    compte, elle est indisponible aussi.
  - Vecteur : `capability-intersection-v1`.
- Un appareil sans document récent est **mis à l'écart** : il sort de
  l'intersection et des nouvelles époques (§3.3), jusqu'à ce qu'il publie un
  document à jour. Cette mise à l'écart, décidée par les clients, remplace
  une révocation automatique par le serveur, qui ne peut rien signer au nom de
  l'UIK. La révocation proprement dite reste signée par l'UIK.
- Une fonction absente de l'intersection est désactivée, avec « Un membre doit
  mettre à jour SignalQuest pour recevoir les photos chiffrées ». Jamais de
  repli en clair. L'émetteur vérifie l'intersection avant d'envoyer ; un
  message qu'elle ne permet pas, ou que le serveur refuse avec
  `409 E2EE_CAPABILITY_MISSING`, n'est pas envoyé et reste gardé : il partira
  quand les membres auront mis à jour (v0.4.17).
- **Le serveur ne refuse que ce qu'il voit**, avec
  `409 E2EE_CAPABILITY_MISSING` : version d'enveloppe, blobs, appels, partage
  de position. Il n'applique pas l'intersection aux époques, qui ne portent
  aucun contenu : ce sont les clients qui écartent les appareils mis à
  l'écart des nouvelles époques (v0.4.16). Les `kind` chiffrés (sondages, réactions…) sont contrôlés par
  les clients seulement. L'émetteur ne les envoie pas si l'intersection ne les
  contient pas. Un récepteur qui ne les connaît pas affiche « Contenu non pris
  en charge ».
- **États collants** :
  - « chiffrée » et « v2 » dérivent d'éléments signés (le manifeste de
    l'époque 1, signé par le créateur, §3.5), sont mémorisés par l'appareil,
    et aucune réponse serveur ne peut les faire régresser. Un état illisible
    vaut v2 : aucune clé, aucune migration ;
  - pour une conversation v2, l'envoi et les appels prennent la clé de
    l'époque courante vérifiée, lue par son numéro. Les chemins pilotés par le
    serveur (livraison sans manifeste, rotation vers la liste du serveur) ne
    touchent jamais une conversation v2 ;
  - un appareil qui découvre une conversation (nouvel appareil) se fie à ce
    manifeste signé, pas à un booléen du serveur ;
  - tout message v1 postérieur à l'époque 1 v2 est rejeté ;
  - un interrupteur de déploiement peut seulement **désactiver** une fonction,
    jamais repasser en clair ni en v1.

---

## 13. Surfaces fermées par défaut

Chaque surface a un test prouvant que rien ne sort en clair.

| Surface | Règle |
|---|---|
| Composeur (photo, micro, sondage, réaction, position) | désactivé si la conversation ne prend pas la fonction en charge |
| Messages programmés | désactivés dans les conversations v2 (décision du 30/09) ; gardés dans les conversations non chiffrées. Le rechiffrement à l'échéance par l'appareil émetteur pourra venir plus tard |
| Réponses en fil, citations, transferts | chiffrés ; transfert vers une conversation en clair refusé |
| Notifications push | titre et corps génériques, sans titre de conversation, nom ni emoji ; aperçu seulement après déchiffrement par l'extension ; rien si « aucun aperçu » |
| Réponse rapide (notification, réponse directe Android, montre, CarPlay, Android Auto, Siri) | chiffrée comme un message, sinon indisponible |
| Widgets, Live Activities, Spotlight, cibles de partage, Direct Share, tuiles de réglages rapides | aucun contenu déchiffré indexé ni affiché |
| Recherche | uniquement sur l'appareil |
| Rappels, notes privées | chiffrés avec une clé propre à l'utilisateur, ou gardés sur l'appareil |
| Aperçus de liens | générés sur l'appareil, au choix de l'utilisateur ; jamais par le serveur |
| Partage de position (anciennes routes) | refusé dans une conversation chiffrée |
| Export | chiffré, ou averti et confirmé ; jamais d'archive en clair silencieuse |
| Presse-papiers | local seulement, avec expiration (Android 13 et plus : contenu marqué sensible) |
| Sélecteur d'apps | instantané masqué si le membre a verrouillé l'app ou protégé la conversation ; une conversation chiffrée ordinaire reste visible (choix du 23/12/2026 ; Android : `setRecentsScreenshotEnabled` ou `FLAG_SECURE` sur une conversation protégée) |
| Sauvegardes système | clés et caches déchiffrés exclus, de façon normative |
| Journaux, Crashlytics, analytics | aucun contenu ni identifiant de message ; pas de clé dans `userInfo` |
| Transcription, résumé, enregistrement serveur | indisponibles |

**Côté serveur**, dans une conversation v2, toute route qui accepte du contenu
refuse l'écriture en clair. Sont concernées :

- les réactions, les votes et la clôture de sondage ;
- la transcription, l'enregistrement et le résumé ;
- les mises à jour du partage de position ;
- les pièces jointes, les réponses en fil et leurs métadonnées ;
- la recherche.

La garde porte sur la version de protocole de la conversation (≥ 2), sans
nouveau type de message. La transcription est refusée aussi dans les
conversations v1. Les autres refus y arrivent avec la hausse de version
minimale qui accompagne la bêta du jalon A (décision du 30/09).

---

## 14. Migration depuis la v1

1. Les conversations v1 restent lisibles, avec la mention « ancien chiffrement,
   clé connue du serveur » et sans cadenas.
2. À la première ouverture par un client v2, si tous les membres ont un appareil
   certifié et que l'intersection des capacités de la conversation (§12)
   contient `envelopeVersions` « 2 », `payloadVersions` « 2 » et le type
   `TEXT`, ce client crée l'époque 1 v2 : la conversation est alors v2 pour
   toujours (§12). Sinon la migration attend, et la conversation reste v1 :
   un appareil qui ne lit pas encore le v2, document vide compris, ne doit
   pas perdre l'écriture dans ses conversations (v0.4.17). La même règle vaut
   pour une nouvelle conversation chiffrée, qui naît en v1 tant que le
   serveur l'accepte.
   - **Découvrir avant toute genèse** (v0.4.21, règle commune iOS et
     Android) : une conversation chiffrée qui n'est pas v2 sur cet appareil
     peut l'être déjà, créée ou migrée par un autre membre. Le client la
     synchronise d'abord (chaîne et époque vérifiées puis gardées) et ne
     tente la genèse que sur `409 E2EE_CONVERSATION_NOT_V2` ; toute autre
     issue n'en tente aucune.
   - **Genèse de l'historique d'appartenance** (D.4) : ce client signe un
     `ADD` par membre actuel, lui compris, dans l'ordre des `userId` (octets
     UTF-8). Dans un groupe, il signe ensuite un `ROLE_ADMIN` pour chaque
     propriétaire ou administrateur v1 : « propriétaire » disparaît en v2.
   - Le serveur refuse une genèse qui ne reproduit pas exactement les membres
     et les administrateurs v1. **Membres v1** (v0.4.20) : dans un
     tête-à-tête, les deux participants, archivés ou non ; les routes v1 de
     lecture cachent un participant archivé, et le client prend l'autre
     participant dans `directPeerUserId` (`GET
     /api/messages/conversations/{id}`, `null` pour un groupe). Dans un
     groupe, les participants non archivés : la v1 ne distingue pas un
     départ d'un archivage personnel.
   - Un client ne peut pas vérifier les administrateurs v1 : la genèse de
     migration hérite de la confiance v1. L'app l'affiche en message système
     vérifié : « X a migré la conversation ; administrateurs : … ».
   - Une seule genèse est jamais signée par appareil et par conversation : le
     corps signé est gardé avant l'envoi et renvoyé tel quel, octet pour
     octet, à chaque nouvel essai.
3. La recopie de l'historique en v2 est facultative. Elle est faite par un
   appareil (vecteur `history-migration-v1.json`), jamais par le serveur. Les
   messages recopiés portent « importé par <appareil> » et n'héritent d'aucune
   authenticité.
4. Quand la v2 est activée, le serveur cesse toute génération de clé v1.
   Décision du 30/09 : au jalon A, donc avant la prochaine bêta TestFlight.
   - **Période mixte** (v0.4.31) : tant que des comptes n'ont pas de v2 (une
     plateforme qui ouvre plus tard), une conversation chiffrée v1 peut
     encore naître, et recevoir un nouveau membre. Condition : au moins un
     participant, créateur compris, répond `404 E2EE_IDENTITY_NOT_FOUND`. Si
     tous ont la v2, le serveur répond `409 E2EE_UPDATE_REQUIRED` et ne
     génère aucune clé v1.
   - Pas de déclassement nouveau : un serveur qui ment sur ce 404 pouvait
     déjà faire naître du v1 (§14.2), affiché « ancien chiffrement, clé
     connue du serveur ».
   - Le garde-fou est chez le client. Un pair déjà épinglé en v2 qui répond
     404 est un refus (identité retirée, §2.4) : jamais de repli en v1, la
     création attend.
   - Un groupe v2 ne reçoit jamais de compte sans v2 (D.4).
5. Une app sans v2 face à une conversation v2 ne reçoit pas les messages v2.
   Décision du 30/09 : elle affiche « Cette conversation utilise un
   chiffrement plus récent : mets à jour SignalQuest ».
   - Les apps publiées ne savent pas le faire seules. Le serveur leur sert ce
     texte en message système en clair, en dernier message et dans la liste.
     Il les reconnaît à leur User-Agent et à l'absence d'appareil v2.
   - Créer une conversation chiffrée depuis une telle app, une fois la
     clé v1 arrêtée : `409 E2EE_UPDATE_REQUIRED`, avec `error` =
     « Mets à jour SignalQuest pour créer une conversation chiffrée. ». Les
     builds 159 et 160 affichent ce texte tel quel.
   - Un tête-à-tête v2 déjà existant est renvoyé tel quel, avec ce message
     système.
6. Appels d'une conversation v1 : §10.0.

---

## 15. Encodages, vecteurs et interopérabilité

- Formats **existants** (annexe A) : chaînes canoniques séparées par `\n`,
  identifiants au format opaque (qui empêche d'y injecter `\n`), base64
  standard avec bourrage sauf mention « base64url sans bourrage ».
- Formats **nouveaux** :
  - JSON canonique RFC 8785 et I-JSON (RFC 7493) ;
  - **analyseur strict**, qui rejette clés dupliquées, substituts isolés et
    formes non canoniques (un analyseur permissif, comme `org.json`, ne
    convient pas) ;
  - **entiers en chaînes décimales** canoniques, comme les tailles de
    l'annexe A.5, pour éviter les écarts de sérialisation des nombres ;
  - limites en **octets UTF-8** ;
  - dates RFC 3339 en UTC à la milliseconde (`Z`) ;
  - un tableau « champ → encodage » par format.
- Cryptographie :
  - points P-256 en X9.63 non compressé (65 octets), validés explicitement
    (sur la courbe, pas l'infini) ;
  - Android convertit ses clés SubjectPublicKeyInfo en X9.63 ;
  - signatures ECDSA en DER, **forme low-S obligatoire** : le signataire
    normalise (le Keystore Android produit du high-S une fois sur deux
    environ) et le vérificateur rejette le high-S ;
  - trois vecteurs existants portaient une signature high-S. Ils sont
    réémis en forme low-S, avec le même contenu et `s` remplacé par `n − s` :
    `epoch-envelope-v1`, `recovery-epoch-envelope-v1`, `signed-request-v1` ;
  - conversion depuis `r‖s` pour WebCrypto.
- **Source unique des vecteurs** : `contracts/e2ee-v2/*.json`.
  - Les 13 vecteurs existants, une fois réémis, sont identiques à l'octet
    près dans les dépôts iOS, Android et serveur. Le serveur importe ceux qui
    lui manquent.
  - La CI vérifie les condensats contre `contracts/e2ee-v2/SHA256SUMS`, la
    référence des trois dépôts. Le web consomme les vecteurs du serveur.
- **Vecteurs existants** :
  - `blob-chunks-v1`, `call-frame-key-v1`, `content-payload-v1` (cas
    négatifs à ajouter) ;
  - `device-approval-v1`, `device-bootstrap-v1`, `epoch-envelope-v1` ;
  - `history-migration-v1`, `live-location-payload-v1` ;
  - `message-envelope-v1` (à corriger) ;
  - `recovery-bundle-v1`, `recovery-epoch-envelope-v1`, `recovery-proof-v2`,
    `signed-request-v1`.
- **À créer** :
  - identités : `device-cert-v1` (avec `keyVersion`), `device-list-v1`,
    `device-capabilities-v1`, `uik-wrap-v1`, `device-approval-v2`,
    `safety-number-v1`, `identity-reset-v1` ;
  - groupes et époques : `membership-change-v1`, `epoch-manifest-v2`,
    `epoch-binding-v1`,
    `capability-intersection-v1` ;
  - messages : `message-ref-v1`, `message-envelope-v2` (compteur, bourrage,
    franking), `content-payload-v2` ;
  - modération : `franking-v1` (`frankTag` et `serverTag`), `report-v1` ;
  - appels : `call-descriptor-v1`, `call-frame-key-v2`, `call-join-proof-v1`,
    `livekit-shared-key-v1`.
- Chaque plateforme exécute tous les vecteurs dans les deux sens, plus au moins
  un **vecteur négatif par règle** :
  - signature fausse, signature high-S ;
  - AAD altérée, engagement faux, tag de franking faux ;
  - morceau manquant, octets après `FINAL` ;
  - clé JSON dupliquée ;
  - époque obsolète, numéro d'époque qui saute ;
  - manifeste qui ne correspond pas aux enveloppes ;
  - descripteur d'appel rejoué.

---

## 16. Déploiement, quotas et exploitation

**Jalon A — appels chiffrés partout.** Condition de la prochaine bêta
TestFlight iOS, par décision produit du 30/09. Sur le serveur et les trois
clients :

- chaîne de confiance, récupération et réinitialisation d'identité ;
- identités d'appareil ;
- époques créées par les appareils : création v2, fin de la génération
  serveur des clés, manifestes, lignes témoins ;
- documents de capacités ;
- messages texte v2, avec franking dès le premier message ;
- signalement et outil de modération ;
- surfaces fermées pour le texte et les appels ;
- appels vérifiés ;
- navigateurs sur demande.

Critère de sortie :

- appel chiffré croisé iOS ↔ Android ↔ web, sur deux comptes, à deux puis à
  trois ;
- tests d'attaque du §17 réussis ;
- vecteurs au vert partout.

**Jalon B — médias et le reste.** Blobs (photos, vidéos, fichiers), notes
vocales, réactions et sondages v2, partage de position v2, recopie
d'historique. Tant qu'il n'est pas livré, ces fonctions restent désactivées
dans les conversations v2 par l'intersection des capacités. C'est déjà le cas
aujourd'hui (« texte uniquement »).

Ordre côté serveur, pour le jalon A :

0. Figer formats et vecteurs, et vérifier l'état de la base de production
   avant tout SQL, écrit idempotent.
1. Refuser tout de suite la transcription en conversation chiffrée.
2. Confiance, puis récupération et réinitialisation d'identité.
3. Époques, capacités, création v2, garde des routes v1.
4. Messages v2, avec `serverTag` dès le premier.
5. Refus du §13.
6. Signalement et outil de modération.
7. Appels.
8. Activation, conversation par conversation.

Les blobs et leur purge passent au jalon B.

Activation conversation par conversation, via l'intersection des capacités. Un
interrupteur ne peut que désactiver.

**Compatibilité des apps installées.** Leurs analyseurs des contrats v2 exigent
des clés exactes. À partir de la première version publiée qui ouvre les
verrous, le serveur n'ajoute donc jamais de champ à un contrat v2 publié. Une nouveauté passe par l'un de ces moyens :

- une nouvelle version de contrat ;
- une nouvelle route ;
- une nouvelle clé dans une réponse que les apps lisent de façon tolérante,
  comme `e2eeV2` dans les réponses d'appel.

Quotas (valeurs de départ, à ajuster) : 10 époques par conversation et par
heure ; 5 approbations d'appareil par compte et par jour ; 20 signalements par
compte signaleur, sur une fenêtre glissante de 24 heures, au-delà desquels la
réponse est 429 `E2EE_REPORT_QUOTA` ; `Retry-After` donne les secondes avant
que le plus ancien sorte de la fenêtre (v0.4.11).

Outbox : un message préparé sous une époque qui change avant l'envoi est
rechiffré, sa charge étant gardée dans le trousseau jusqu'à l'envoi. Un message
dont l'émetteur est révoqué est abandonné.

Télémétrie sans contenu : échecs de déchiffrement par type, versions de
protocole, états des cryptors d'appel.

---

## 17. Sécurité et gouvernance

- **Pas de revue externe**, ni générale ni ciblée (décisions produit du 29/09
  et du 30/09). En contrepartie :
  - **relecture indépendante** de cette spécification (faite pour la v0.1),
    puis de chaque implémentation, par un relecteur qui n'a pas écrit le
    code ;
  - vecteurs partagés, dont les vecteurs négatifs (§15) ;
  - fermeture par défaut tant qu'une preuve manque.
- **Ouverture des verrous** du chiffrement v2 dans les apps : seulement quand
  les critères de sortie du jalon A (§16) sont remplis. Ce sont les vecteurs,
  les tests croisés, les tests d'attaque et les relectures indépendantes. Il
  n'y a pas de revue externe.
  - **Signal d'ouverture à l'exécution (v0.4.29).** Une app publiée avant
    l'ouverture du serveur reste dormante, puis s'ouvre seule. Le signal est
    `serverCapabilities` de `GET /api/app/version-policy` (public). Le serveur
    n'y publie les capacités du jalon A qu'une fois sa porte levée, avec la
    même décision que ses routes : `e2ee_device_identity_v2`,
    `e2ee_message_envelope_v2`, `e2ee_history_migration_v2` (la récupération
    en dépend) et `e2ee_verified_calls_v2`. `e2ee_encrypted_media_v2` relève
    du jalon B.
  - `platform` accepte `ios`, `android` et `web` (v0.4.31), avec la même
    liste de capacités ; pas de version minimale pour le web.
  - Messages : ouverts avec l'identité et l'enveloppe. Appels : avec, en plus,
    `e2ee_verified_calls_v2`, et des médias en `wss` seulement.
  - La lecture reste ouverte si la liste recule : une conversation v2 ne
    repasse jamais en v1. L'état est rangé par hôte d'API.
  - Porte fermée, l'app n'envoie aucune requête v2 et ne crée aucune identité.
    Une requête signée n'en crée jamais : seul l'enregistrement demandé par
    l'utilisateur en crée une.
  - Un appareil sans identité, ou sans clé de compte (pas encore approuvé),
    n'entre pas en v2 : il crée ses conversations en v1, ne migre ni ne
    renouvelle rien, et l'app lui propose l'activation.
- **Tests croisés** sur deux comptes et trois plateformes : chaque type de
  contenu, dans les deux sens, en ligne et hors ligne, avec ajout, révocation et
  réinitialisation d'appareil.
- **Tests d'attaque**, où le serveur :
  - ajoute un appareil, ou fournit une ancienne liste ;
  - désigne une ancienne époque pour un appel, ou rejoue un descripteur
    d'appel ;
  - injecte une trame non chiffrée ;
  - renvoie « non chiffrée » à un nouvel appareil ;
  - retire le marqueur « navigateur » d'un appareil ;
  - fait sonner un appareil sans capacité d'appel ;
  - rejoue un message.

  Chacun doit échouer, et le client doit l'annoncer.

---

## 18. Questions ouvertes

- **Époque compromise** (v0.4.7) : le §3.4 rejette un message chiffré sous
  une époque marquée compromise après la date de compromission, mais aucun
  format ne porte encore ce marquage. À définir avec la réinitialisation
  d'identité et la récupération.
- **`moderationKeyId`** (v0.4.7) : il n'est lié ni à la partie en clair ni à
  l'`info` HPKE. Un serveur qui le change ne fait qu'empêcher l'ouverture du
  rapport ; le lier demanderait une version 2 de `report-v1`.

- **Épingles d'un navigateur** (v0.4.10, pour la v0.5) : à l'approbation
  par QR, le téléphone transmettrait au navigateur ses épingles de contacts,
  vérifiées ou non, pour couvrir aussi le premier contact des contacts qu'il
  connaît. Deux exigences du serveur : la signature d'approbation couvre
  l'empreinte du paquet et un drapeau « épingles présentes », pour qu'il ne
  puisse être ni retiré ni rejoué ; le scellement est lié au compte, à
  l'identifiant du navigateur et au nonce du QR. Côté serveur, un champ
  opaque de plus, à taille plafonnée.

- **Pierres tombales des messages expirés** (v0.4.7) : un message éphémère
  purgé par le serveur laisse un trou dans les compteurs (E.3). Une pierre
  tombale (séquence, appareil, compteur, identité) éviterait la fausse
  alerte, mais elle ne se vérifie pas sans la signature : elle laisserait le
  serveur faire passer une rétention pour une expiration. À trancher avec le
  serveur.

Tranchées le 30/09 (décisions produit) :

1. Fin de la génération serveur des clés v1 : avec la v2, au jalon A, donc
   avant la prochaine bêta TestFlight (§14).
2. Appels :
   - dans les conversations v1, autorisés après la confirmation « Appel non
     chiffré de bout en bout » ;
   - dans les conversations v2, toujours chiffrés ;
   - chiffrés sur iOS, Android et le web avant la prochaine bêta (§10.0).
3. Revue externe ciblée : non (§17).
4. Navigateurs : sur demande, approuvés depuis un téléphone (§2.7).
5. Messages programmés : désactivés au départ dans les conversations v2 (§13).
6. Refus du §13 dans les conversations v1 : la transcription tout de suite,
   les autres avec la hausse de version minimale de la bêta du jalon A (§13).
7. App sans v2 face à une conversation v2 : invitation à mettre à jour
   (§14.5).
8. Outil de modération : en ligne de commande, hors ligne, sur le poste de
   l'administrateur, seul détenteur de la clé privée ; 90 jours de
   conservation après la décision (§11).
9. Origine statique du client web : après la bêta du jalon A (§2.7).
10. Médias chiffrés (jalon B) : 100 Mio par fichier, 200 Mio par message,
    quota par compte (§6.4).

Ouverte :

11. Évaluer MLS (RFC 9420, OpenMLS) pour une v3.

---

## Annexe A — Octets sur le fil (formats v1 existants)

Transcrits du code iOS (`SignalQuestApp/Core/Shared/E2EEV2NotificationContracts.swift`,
`SignalQuestApp/Services/E2EEService.swift`), qui reproduit les vecteurs. En cas
d'écart, **les vecteurs font foi**. Notations : `‖` concaténation, `\n` saut de
ligne (0x0A), `b64` base64 standard avec bourrage, `b64url` base64url sans
bourrage.

### A.1 Identifiants

- Identifiant opaque (conversation, appareil, blob, message cible, option,
  appel) : `^[A-Za-z0-9][A-Za-z0-9_-]{15,127}$`.
- `clientRequestId` : `^[A-Za-z0-9][A-Za-z0-9._:-]{7,127}$`.
- Nonce de requête : `^[A-Za-z0-9_-]{16,128}$` (24 octets aléatoires en
  b64url).

### A.2 Requête signée

Chaîne signée (ECDSA P-256, DER) :
`SQ-E2EE-V2\n<MÉTHODE>\n<cible>\n<timestampMs>\n<nonce>\n<b64url(SHA-256(corps))>`.

`<cible>` est le chemin plus la requête, telle qu'elle part sur le fil et
que le serveur la reçoit, sans autre ré-encodage. Tout octet hors des
caractères « non réservés » de la RFC 3986 (`A-Z a-z 0-9 - . _ ~`, et les
séparateurs `/` du chemin, `?`, `&` et `=` de la requête) y est encodé en
pourcentage, en majuscules (`%2B`), par le client avant de signer : le serveur
réencode l'espace, le non-ASCII et `'` (v0.4.15). Elle :

- commence par `/` ;
- fait au plus 512 octets ;
- a au plus un `?` ;
- ne contient ni `#` ni `\n`.

En-têtes : `x-sq-e2ee-device-id`, `x-sq-e2ee-timestamp-ms`,
`x-sq-e2ee-nonce`, `x-sq-e2ee-signature`. Vecteur : `signed-request-v1`.

### A.3 Enveloppe d'époque (`P256_X963_ECDH_HKDF_SHA256_AES_256_GCM`)

- Engagement : `b64(SHA-256("SQ-E2EE-V2-EPOCH-COMMITMENT" ‖ 0x00 ‖ cléÉpoque))`.
- Sel : `SHA-256("SQ-E2EE-V2-EPOCH-SALT\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<recipientDeviceId>")`.
- Clé d'enveloppe : HKDF-SHA256(ECDH(éphémère, clé d'accord du destinataire),
  sel, info `signalquest-e2ee-v2-epoch-wrap-v1`, 32 octets).
- AAD : `SQ-E2EE-V2-EPOCH-ENVELOPE\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<recipientDeviceId>\n<engagementB64>\n<clePubliqueEphemereB64>`
  (clé publique éphémère X9.63 de 65 octets en b64).
- AES-256-GCM, nonce de 12 octets.
- Signature de l'appareil créateur sur :
  `SQ-E2EE-V2-EPOCH-ENVELOPE-SIGNATURE\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<recipientDeviceId>\n<wrapAlgorithm>\n<engagementB64>\n<ephemereB64>\n<nonceB64>\n<aadB64>\n<wrappedEpochKeyB64>`.

### A.4 Enveloppe de message v1 (`AES_256_GCM_HKDF_SHA256`)

- Type : `application/vnd.signalquest.e2ee-envelope+json`, version 1.
- Condensat des blobs : `b64url(SHA-256("SQ-E2EE-V2-MESSAGE-BLOBS\n1" ‖ ("\n" ‖ blobId)*))`,
  20 blobs au plus, sans doublon.
- Sel : `SHA-256("SQ-E2EE-V2-MESSAGE-SALT\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>")`.
- Clé de message : HKDF-SHA256(cléÉpoque, sel, info
  `signalquest-e2ee-v2-message-key-v1`, 32 octets).
- AAD : `SQ-E2EE-V2-MESSAGE-ENVELOPE\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>\nAES_256_GCM_HKDF_SHA256\napplication/vnd.signalquest.e2ee-envelope+json\n<engagementB64>\n<ttlSeconds>\n<condensatBlobs>`.
- Signature de l'appareil sur :
  `SQ-E2EE-V2-MESSAGE-SIGNATURE\n1\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>\nAES_256_GCM_HKDF_SHA256\napplication/vnd.signalquest.e2ee-envelope+json\n<engagementB64>\n<ttlSeconds>\n<condensatBlobs>\n<nonceB64>\n<aadB64>\n<ciphertextB64>`.

### A.5 Blobs (`AES_256_GCM_CHUNKED_HKDF_SHA256`)

- Sel : `SHA-256("SQ-E2EE-V2-BLOB-SALT\n1\n<blobId>")`.
- Clé : HKDF-SHA256(cléMédia de 32 octets, sel, info
  `signalquest-e2ee-v2-blob-key-v1`, 32 octets).
- Nonce du morceau `i` : `préfixe (8 octets) ‖ uint32_be(i)`.
- AAD du morceau : `SQ-E2EE-V2-BLOB-CHUNK\n1\n<blobId>\nAES_256_GCM_CHUNKED_HKDF_SHA256\n<i>\n<longueurClaireDuMorceau>\n<FINAL|MORE>`.
- Morceaux de 262 144 octets, tag de 16 octets, 512 Mio au plus.
- Manifeste, clés exactes :
  - `blobId`, `algorithm`, `mediaKeyB64`, `noncePrefixB64` ;
  - `cryptoChunkSize` (262 144) ;
  - `plaintextSize` et `ciphertextSize`, en chaînes décimales
    `^(0|[1-9][0-9]{0,11})$` ;
  - `plaintextSha256` et `ciphertextSha256`, en hexadécimal minuscule de 64
    caractères ;
  - `fileName` (≤ 512) et `mimeType` (≤ 255) ;
  - `width` et `height` (1 à 100 000, ou null) ;
  - `durationMs` (0 à 86 400 000, ou null).

### A.6 Charge `signalquest.e2ee-content` v1

Racine, clés exactes : `schema` (`signalquest.e2ee-content`), `version` (1),
`kind`, `replyToId` (opaque ou null), `mentions` (≤ 100 identifiants opaques),
`body`. Taille totale de 2 octets à 256 Kio. Encodage JSON à clés triées.

| kind | `body`, clés exactes |
|---|---|
| `TEXT` | `text` |
| `EDIT` | `targetMessageId`, `text` |
| `REACTION` | `targetMessageId`, `emoji` (1 à 32), `action` (`ADD`, `REMOVE`) |
| `DELETE` | `targetMessageId` |
| `MEDIA` | `caption` (≤ 16 Kio ou null), `attachments` (1 à 20 manifestes A.5, `blobId` uniques) |
| `AUDIO` | `caption`, `attachment` (manifeste), `durationMs`, `transcription` (null ou `{status, language, text, confidence}`, `status` ∈ `NONE`, `PENDING`, `COMPLETE`, `FAILED`) |
| `LOCATION` | `latitude`, `longitude`, `accuracyMeters`, `altitudeMeters`, `label` |
| `LIVE_LOCATION` | `sessionId`, `sequence`, `latitude`, `longitude`, `accuracyMeters`, `observedAt`, `expiresAt` (+ `altitudeMeters`, `speedMetersPerSecond`, `headingDegrees`, `radio` dans la forme étendue) |
| `CARD` | `cardType` (`SPEEDTEST`, `RADIO`, `DRIVE_TEST`), `cardVersion`, `payload` |
| `POLL` | `question` (1 à 2 000), `options` (2 à 20 `{id, label}`, `id` uniques), `multipleChoice`, `closesAt` |
| `POLL_VOTE` | `targetMessageId`, `optionIds` (≤ 20) |
| `TASK` | `taskId`, `title`, `status`, `dueAt`, `assigneeIds` (≤ 100) |

Limite connue de la v1 : ses longueurs se comptent en graphèmes, que Kotlin et
JavaScript ne comptent pas de la même façon. La charge v2 passe aux octets
UTF-8 (§15).

### A.7 Clé de trame d'appel v1

- Sel : `SHA-256("SQ-E2EE-V2-CALL-FRAME-SALT\n1\n<conv>\n<epochNumber>\n<callId>")`.
- Clé : HKDF-SHA256(cléÉpoque, sel, info `signalquest-e2ee-v2-call-frame-key-v1`,
  32 octets). Passphrase LiveKit : `b64(clé)`.
- Remplacée par la v2 du §10.2, qui ajoute `callNonce`.

---

## Annexe B — Estimation par plateforme

Ordres de grandeur en jours de développement, relecture et tests compris.
Base : l'existant de chaque plateforme.

- Serveur et Android : réestimés par leurs sessions après la v0.2.
- iOS et web : réestimés pour les ajouts de la v0.3 (document de capacités,
  manifeste, preuve de jonction, rapport en deux parties).

| Plateforme | Total | Jalon A | Détail |
|---|---|---|---|
| Serveur | ~53 | ~47 | voir liste ci-dessous |
| iOS | ~42 | ~35 | voir liste ci-dessous |
| Android | ~65 | ~55 | voir liste ci-dessous |
| Web | ~51 | ~43 | voir liste ci-dessous |

Détail par plateforme :

- **Serveur** :
  - confiance 7 ; récupération et réinitialisation 3 ;
  - époques, capacités et états 7 ; messages v2 6 ; blobs 6 ;
  - appels 4 ; franking et outil de modération 7 ; surfaces fermées 3 ;
  - migration 2 ; vecteurs, CI et tests d'attaque 5 ;
  - préalable production (base, tâches planifiées, secrets) 3.
  - Hors total : recopie d'historique +2, partage de position v2 +3. L'origine
    statique du web est un chantier d'infrastructure à part.
- **iOS** :
  - confiance 6 ; identités 2 ; époques et capacités 6 ; enveloppe et
    charge v2 6 ;
  - blobs 5 ; appels 5 ; franking 3 ; surfaces 3 ;
  - migration 3 ; vecteurs et tests 3.
- **Android** :
  - confiance 7 ; identités et stockage 9 ; époques 7 ; enveloppe et
    charge v2 10 ;
  - blobs 7 ; appels 7 ; franking 3 ; surfaces 6 ;
  - migration 4 ; vecteurs et tests 5.
- **Web** :
  - confiance 6 ; identités 6 ; époques et capacités 7 ; enveloppe et
    charge v2 7 ;
  - blobs 6 ; appels 7 ; franking 3 ; surfaces 3 ;
  - migration 3 ; vecteurs 3.

iOS part du plus d'existant : primitives v2, vecteurs, blobs, clé d'appel,
approbations. Android et le web partent de la v1. Le jalon A retire les blobs
et une partie de la charge v2 (réactions, sondages).

---

## Annexe C — Tickets du jalon A (appels chiffrés partout)

Chaque ticket cite ses sections. L'ordre est celui des dépendances. La session
serveur porte aussi le web.

**Commun**

- **COM-0** Vecteurs du jalon A :
  - formats à publier dans `contracts/e2ee-v2/` : `device-cert-v1`,
    `device-list-v1`, `device-capabilities-v1`, `epoch-manifest-v2`,
    `epoch-binding-v1`,
    `membership-change-v1`, `message-ref-v1`, `message-envelope-v2`,
    `content-payload-v2` (texte), `franking-v1`, `report-v1`,
    `call-descriptor-v1`, `call-frame-key-v2`, `call-join-proof-v1`,
    `uik-wrap-v1`, `device-approval-v2`, `safety-number-v1`,
    `identity-reset-v1`, ainsi que les trois vecteurs réémis en low-S
    (annexe D) ;
  - import des vecteurs existants partout ;
  - CI par condensat (§15).
- **COM-1** Réglages LiveKit, sur Swift 2.14.0, Android 2.27.0 et JS 2.18.x
  (§10.3) :
  - établir la dérivation (PBKDF2, itérations), la taille de clé,
    `failureTolerance`, et l'effet d'un marqueur « non chiffré » vide et du
    SIF ;
  - produire `livekit-shared-key-v1` (Swift, Android) ;
  - test négatif : une trame non chiffrée injectée n'est jamais rendue.

**Serveur**

- **SRV-A1** Confiance (§2) :
  - UIK publique, certificats avec `keyVersion` ;
  - listes signées en comparaison-échange ;
  - approbation acceptée seulement avec certificat et liste, dans la même
    transaction ;
  - historique d'appartenance en ajout seul.
- **SRV-A2** Récupération et réinitialisation d'identité, avec 72 heures
  d'opposition (§2.4, §2.8).
- **SRV-A3** Époques (§3, §14) :
  - création v2 atomique (conversation et époque 1), « +1 strict » en
    comparaison-échange ;
  - destinataires en sous-ensemble ;
  - manifeste stocké et servi ;
  - lignes témoins à l'accusé ;
  - exigences de rotation résolues dans la transaction ;
  - fin de la génération de clé v1 ;
  - refus de toute écriture v1 en conversation v2.
- **SRV-A4** Capacités (§12) : documents signés (dernière séquence), et
  `409 E2EE_CAPABILITY_MISSING` pour ce que le serveur voit.
- **SRV-A5** Messages texte v2 (§4) : enveloppe v2, déduplication à vie,
  `serverTag` dès le premier message.
- **SRV-A6** Signalement (§11) :
  - rapport en deux parties, avec vérification de `serverTag` et de
    l'appartenance ;
  - gel des blobs cités ;
  - nouvelle paire de modération P-256 ;
  - outil de modération en ligne de commande, hors ligne (§11).
- **SRV-A7** Surfaces (§13) :
  - refus en conversation v2 ;
  - transcription refusée aussi en v1 ;
  - notifications sans titre, nom ni emoji.
- **SRV-CALL-1** `callId` choisi par l'appelant, format opaque,
  `409 CALL_ID_TAKEN` (§10.1).
- **SRV-CALL-2** Descripteur relayé tel quel dans la clé `e2eeV2` de
  l'initiation, de la notification VoIP et FCM, et de `/api/calls/pending` ;
  jamais les anciennes clés `e2ee` et `e2eeRequired` (§10.1).
- **SRV-CALL-3** Enregistrement de l'appel chiffré : descripteur, signature,
  appareil appelant, `callNonce` unique (`409 CALL_NONCE_TAKEN`). Statut
  « actif » servi pour la jonction tardive et le transfert (§10.1).
- **SRV-CALL-4** Sonnerie et jeton LiveKit réservés aux appareils certifiés
  qui ont la capacité « appels vérifiés » (§10.1). Identité LiveKit
  `<userId>.<deviceId>` (§10.4).
- **SRV-CALL-5** Notification d'appel d'une conversation v2 sans nom ni titre
  (§10.5).
- **SRV-CALL-6** Ni enregistrement composite, ni transcription, ni résumé pour
  un appel chiffré (§10.4).
- **SRV-CALL-7** Appels de conversation v1 jamais marqués chiffrés (§10.0).
- **SRV-A8** Préalable production : état de la base vérifié avant tout SQL,
  SQL idempotent, tâches planifiées, secrets (dont `Ks`).

**iOS**

- **IOS-A1** Pile v2 existante alignée sur la v0.3 : certificats avec
  `keyVersion`, documents de capacités, manifestes, low-S (§2, §3.5, §12).
- **IOS-A2** Conversations chiffrées créées en v2 par l'appareil, et
  migration à l'ouverture (§3.2, §14).
- **IOS-A3** Messages texte v2, franking, signalement en deux parties (§4,
  §11).
- **IOS-A4** Écran des appareils : navigateurs marqués, approbation par QR,
  révocation, exclusion par conversation (§2.7).
- **IOS-CALL-1** Descripteur signé (`callId`, `callNonce`) ; lecture de
  `e2eeV2` dans l'initiation, la VoIP et `pending` (§10.1).
- **IOS-CALL-2** Clé de trame v2 et réglages LiveKit figés ; piste rendue
  seulement à l'état « OK » (§10.2 à §10.4).
- **IOS-CALL-3** Preuve de jonction : envoi, vérification, fin à 30 secondes
  (§10.4).
- **IOS-CALL-4** Règles d'usage (§10.0) : en v2, chiffré ou indisponible. En
  v1, la confirmation est faite (`05fda8fb`).
- **IOS-CALL-5** Notification VoIP sans nom, nom retrouvé localement ;
  appels dans les Récents de Téléphone (§10.5, v0.4.36).

**Android**

- **AND-A1** Pile v2 (§2, §15) :
  - identités en TEE, avec repli logiciel sur les API 29 et 30 ;
  - UIK logicielle, chiffrée par le Keystore ;
  - low-S, JSON strict, RFC 8785 ;
  - vecteurs.
- **AND-A2** Époques créées par l'appareil, manifestes, capacités, création
  v2 et migration (§3, §12, §14).
- **AND-A3** Messages texte v2, franking, signalement ; HPKE validé par les
  vecteurs RFC 9180 (§4, §11).
- **AND-A4** Écran des appareils : navigateurs marqués, approbation,
  révocation, exclusion par conversation (§2.7).
- **AND-CALL-1** Descripteur signé ; lecture de `e2eeV2` (§10.1).
- **AND-CALL-2** Clé de trame v2 ; `BaseKeyProvider` avec tous les réglages
  explicites ; piste rendue seulement à `E2EEState.OK` (§10.2 à §10.4).
- **AND-CALL-3** Preuve de jonction, par `DataPacketCryptorManager` ou canal
  non chiffré (§10.4).
- **AND-CALL-4** Règles d'usage (§10.0), dont la confirmation « Appel non
  chiffré de bout en bout » en v1.
- **AND-CALL-5** Notification FCM sans nom ;
  `EXTRA_LOG_SELF_MANAGED_CALLS = false` (§10.5).

**Web**

- **WEB-A1** Pile v2 en WebCrypto : P-256, conversion DER ↔ `r‖s` stricte
  (DER canonique), refus explicite du high-S (`s ≤ n/2`), vecteurs (§15).
- **WEB-A2** Navigateur sur demande : enrôlement par QR approuvé depuis un
  téléphone. Ni approbation ni récupération depuis le web (§2.7).
- **WEB-A3** Messages texte v2, franking, signalement (§4, §11).
- **WEB-CALL-1** Descripteur signé et clé de trame v2 ; `livekit-client`
  2.18.x avec une passphrase en chaîne et tous les réglages explicites ;
  piste rendue seulement à l'état « OK » (§10).
- **WEB-CALL-2** Preuve de jonction (§10.4).
- **WEB-CALL-3** Règles d'usage (§10.0), dont la confirmation en v1.
- **WEB-A4** (après le jalon A) Origine statique (§2.7).

**Croisé**

- **X-1** Appel chiffré croisé sur deux comptes :
  - combinaisons iOS ↔ Android, iOS ↔ web et Android ↔ web, à deux puis à
    trois ;
  - tests d'attaque du §17 : descripteur rejoué, ancienne époque, trame non
    chiffrée injectée, navigateur non approuvé, appareil sans capacité.
- **X-2** Relecture indépendante de chaque implémentation (§17).

---

## Annexe D — Formats du jalon A, à l'octet (v0.4)

Ces formats sont nouveaux : aucune app publiée ne les produit encore. Les
vecteurs de référence (§15, COM-0) les figent. En cas d'écart entre ce texte
et un vecteur publié, on corrige le texte ou le vecteur, jamais une
implémentation seule.

### D.0 Conventions communes

- **Chaîne canonique** :
  - UTF-8, champs séparés par `\n`, sans `\n` final ni espace ajouté ;
  - entiers en décimal, sans signe ni zéro initial (sauf `0`) ;
  - identifiants au format opaque (A.1) ;
  - `…Ms` en millisecondes depuis l'époque Unix.
- **Clés** : clés publiques P-256 en X9.63 non compressé (65 octets), en b64
  standard. Une clé privée transportée est son scalaire de 32 octets,
  big-endian.
- **Empreinte d'appareil** : `b64url(SHA-256(identityKey ‖ signingKey))`, sur
  les deux clés X9.63 brutes.
- **Signature** : ECDSA P-256 avec SHA-256, sur les octets UTF-8 de la chaîne
  canonique, en DER canonique, forme low-S, en b64 standard.
  - DER canonique : entiers minimaux, sans zéro de tête superflu, sans octet
    après la séquence. Le vérificateur refuse tout autre encodage : la
    signature doit se réencoder à l'identique (v0.4.7).
  - Le refus du high-S (`s > n/2`) et d'un DER non canonique est un contrôle
    explicite : WebCrypto (`crypto.subtle.verify`) accepte le high-S.
- **Alphabets** : clés, signatures, nonces et `keyCommitmentB64` en base64
  standard avec remplissage ; empreintes d'appareil et condensats (`…Digest`)
  en base64url sans remplissage. Une même chaîne signée peut mêler les deux.
- **Une chaîne signée voyage telle quelle**, dans un champ JSON texte, avec sa
  signature. Le destinataire la découpe strictement, avec un nombre de champs
  exact et chaque champ validé. Il ne la reconstruit jamais à partir de champs
  séparés.
- **JSON nouveau** : RFC 8785, analyseur strict, entiers en chaînes
  décimales. Un document JSON signé voyage aussi tel quel. Le destinataire le
  recanonicalise et rejette tout écart d'octet.
- **Condensat de liste** : `b64url(SHA-256("<ÉTIQUETTE>\n1" ‖ ("\n" ‖ ligne)*))`.
  Les lignes sont triées dans l'ordre des octets UTF-8, comme en A.4 et au
  §3.5.

### D.1 Transport de l'UIK à l'approbation (`uik-wrap-v1`)

L'appareil approbateur envoie l'UIK au nouvel appareil, pour sa clé d'accord.
Jamais à un navigateur : pour `platform = web`, l'approbation porte le
certificat et la liste, sans `uikWrap` (§2.7).

- Clé éphémère P-256 `e` ; secret = ECDH(`e`, clé d'accord du nouvel appareil).
- Sel : `SHA-256("SQ-E2EE-V2-UIK-WRAP-SALT\n1\n<userId>\n<approverDeviceId>\n<newDeviceId>")`.
- Clé : HKDF-SHA256(secret, sel, info `signalquest-e2ee-v2-uik-wrap-v1`,
  32 octets).
- AAD : `SQ-E2EE-V2-UIK-WRAP\n1\n<userId>\n<approverDeviceId>\n<newDeviceId>\n<uikPublicKeyB64>\n<ephemeralPublicKeyB64>`.
- Chiffrement :
  - clair = scalaire privé de l'UIK (32 octets) ;
  - AES-256-GCM, nonce aléatoire de 12 octets ;
  - `wrappedUikB64` = chiffré ‖ tag.
- Signature de l'approbateur, par sa clé de signature d'appareil, sur :
  `SQ-E2EE-V2-UIK-WRAP-SIGNATURE\n1\n<userId>\n<approverDeviceId>\n<newDeviceId>\n<uikPublicKeyB64>\n<ephemeralPublicKeyB64>\n<nonceB64>\n<aadB64>\n<wrappedUikB64>`.
- Le nouvel appareil vérifie :
  - que la clé publique recalculée depuis le scalaire égale `uikPublicKeyB64` ;
  - que cette clé est l'UIK attendue, épinglée ou comparée par QR (§2.3).

### D.2 Certificat d'appareil (`device-cert-v1`)

- Chaîne du §2.2, en 9 lignes. `keyVersion` vaut au moins 1.
- `platform` appartient à un ensemble fermé, en ASCII minuscule : `ios`,
  `android` ou `web`. Aucune normalisation (casse, espaces) : toute autre
  valeur est refusée, au bootstrap comme à la lecture.
- Les clés publiques sont en base64 **canonique** (ré-encoder les octets
  redonne la chaîne). Une variante aux bits de bourrage non nuls est refusée :
  comparée comme chaîne, elle passerait pour une autre clé.
- Signée par l'UIK.
- JSON : `{"certificate": "<chaîne>", "signatureB64": "…"}`.

### D.3 Liste d'appareils (`device-list-v1`)

- Ligne d'appareil : `<deviceId>\n<keyVersion>\n<platform>\n<empreinte>`.
  Les lignes contiennent des retours à la ligne : chaque ligne est donc lue
  strictement (exactement 4 champs, `deviceId` opaque, `keyVersion` décimal
  de 1 à 2³¹−2, `platform` de D.2, empreinte de 43 caractères en base64url
  canonique), et un même `deviceId` n'apparaît qu'une fois. Sans ce contrôle,
  deux découpages différents donneraient le même condensat.
- `version` est un décimal de 1 à 2³¹−2 ; les comparaisons ne débordent pas.
- `devicesDigest` : condensat de liste d'étiquette
  `SQ-E2EE-V2-DEVICE-LIST-ENTRIES`.
- Chaîne signée par l'UIK :
  `SQ-E2EE-V2-DEVICE-LIST\n1\n<userId>\n<version>\n<previousListDigest>\n<deviceCount>\n<devicesDigest>\n<issuedAtMs>`,
  où `previousListDigest = b64url(SHA-256(chaîne de la liste précédente))`,
  ou `-` pour la version 1.
- JSON : `{"list": "<chaîne>", "signatureB64": "…", "devices": ["<ligne>", …]}`.
- Un appareil révoqué est absent de la liste suivante.
- Le serveur accepte une liste si `version` vaut la courante + 1 et si
  `previousListDigest` est le condensat de la courante.
- Un client ne saute jamais un maillon : depuis sa version épinglée N, il lit
  les listes N+1 à M (E.1) et vérifie chaque signature et chaque condensat
  précédent. Il refuse à la moindre lacune.
- Un `deviceId` certifié par deux comptes n'est cru pour aucun des deux.
- Limite : un appareil révoqué garde l'UIK et pourrait re-signer une liste
  qui le remet. Révoquer un appareil pour la raison `COMPROMISED` propose donc
  une réinitialisation d'identité (D.14).

### D.4 Changement de membre (`membership-change-v1`)

- Chaîne signée par l'appareil de l'auteur :
  `SQ-E2EE-V2-MEMBERSHIP\n1\n<conversationId>\n<changeNumber>\n<action>\n<targetUserId>\n<actorUserId>\n<actorDeviceId>\n<previousChangeDigest>\n<createdAtMs>`.
- **`action`** ∈ `ADD`, `REMOVE`, `LEAVE`, `ROLE_ADMIN`, `ROLE_MEMBER`,
  `EXCLUDE_WEB_ON`, `EXCLUDE_WEB_OFF`. Pour les deux dernières, `targetUserId`
  vaut `-`.
- **Chaînage** :
  - `changeNumber` commence à 1 et croît de 1 ;
  - `previousChangeDigest` = `b64url(SHA-256(chaîne précédente))`, ou `-`
    pour le premier changement.
- **Création** : le créateur signe un `ADD` par membre, lui compris. Dans un
  groupe, il signe ensuite un `ROLE_ADMIN` pour lui.
- **Genèse** (v0.4.7) : les changements 1 à `membershipChangeNumber` du
  manifeste de l'époque 1 (§3.5), signés par un même appareil, dans cet
  ordre :
  - un `ADD` par membre, auteur compris, dans l'ordre des `userId` (octets
    UTF-8) ;
  - dans un groupe, au moins un `ROLE_ADMIN`, dans le même ordre, chacun
    visant un membre ajouté ; aucun en tête-à-tête, qui a exactement deux
    membres ;
  - éventuellement, un `EXCLUDE_WEB_ON` final, qui exclut les navigateurs dès
    l'époque 1.

  La genèse échappe aux règles des administrateurs ; tout changement suivant
  les respecte. Un vérificateur ne distingue pas création et migration : il
  n'impose que cette forme. À la création, le client créateur et le serveur
  imposent en plus que l'auteur figure parmi les `ROLE_ADMIN`.
- **Autorisations**, vérifiées par les clients, et par le serveur avec les
  mêmes règles : sinon il accepterait une chaîne que les clients rejettent
  ensuite, et la conversation se bloquerait (v0.4.16) :
  - dans un groupe, `ADD`, `REMOVE`, `ROLE_*` et `EXCLUDE_WEB_*` sont
    réservés à un administrateur ;
  - en tête-à-tête, `EXCLUDE_WEB_*` est ouvert aux deux membres, et après la
    genèse seuls `LEAVE` et `EXCLUDE_WEB_*` sont admis, par les clients comme
    par le serveur (v0.4.16) ;
  - `LEAVE` est fait par la personne elle-même ;
  - l'auteur est membre à l'état précédent, et l'on part par `LEAVE`, jamais
    en se visant par `REMOVE`.
- **Compte supprimé** (v0.4.30) :
  - `GET /api/e2ee/v2/users/{id}/identity` répond `410 E2EE_ACCOUNT_DELETED`
    pour un compte qui n'existe plus. Le serveur ne donne cette réponse qu'à
    un membre actuel d'une conversation v2 dont la liste signée courante
    contient ce compte. Dans tous les autres cas, c'est le 404 habituel.
  - Le client tient ce membre pour un membre sans appareil. Il ne figure ni
    dans les époques ni dans `memberListVersions`. Il ne bloque ni l'envoi ni
    la rotation, et ce n'est pas un refus au sens du §2.4. L'app l'affiche
    comme « compte supprimé ».
  - Ce n'est pas un risque : déclarer un compte supprimé ne fait que retirer
    un destinataire, sans donner accès à quoi que ce soit.
  - Un administrateur peut le retirer par un `REMOVE` ordinaire. Aucun
    client ne le fait de lui-même : un 410 n'est ni signé ni gardé, ce n'est
    pas une preuve.
  - **Successeur avant de partir** (décision produit du 05/10/2026, après
    l'ouverture ; elle remplace une succession par le membre le plus ancien,
    abandonnée faute de preuve vérifiable) :
    - le dernier administrateur d'un groupe qui garde d'autres membres nomme
      un successeur par un `ROLE_ADMIN` qu'il signe, avant son `LEAVE` ou sa
      propre rétrogradation (`ROLE_MEMBER` sur lui-même). Le serveur refuse
      l'un et l'autre sans successeur :
      `409 E2EE_LAST_ADMIN_MUST_PROMOTE`. Le client ne garde pas ce
      changement refusé et invite à nommer un admin ;
    - à la suppression de son compte, son appareil promeut d'abord le membre
      le plus ancien, puis appelle la suppression ; le serveur ne bloque
      jamais une suppression de compte. « Le plus ancien » se lit dans la
      chaîne signée (v0.4.37) : parmi les membres restants, celui dont le
      dernier `ADD` est le plus tôt ; dans la genèse, l'ordre de ses `ADD`.
      Un membre parti puis ajouté de nouveau compte depuis son retour. Le
      `joinedAt` du serveur n'entre jamais en compte ;
    - si rien n'a pu se faire, le groupe est figé : plus de changement de
      membres ni de rôle, mais messages, départs et appels continuent ;
    - tout reste signé et vérifiable : aucune règle ne dépend de l'état des
      comptes.
  - Un membre retiré puis ré-ajouté ne reçoit ni les messages ni les
    enveloppes de récupération des époques antérieures à son retour. Il ne
    pourrait pas les lire de toute façon : il n'a que l'époque de son retour.
- JSON : `{"change": "<chaîne>", "signatureB64": "…"}`.
- Le serveur garde les changements en ajout seul, en comparaison-échange sur
  `changeNumber`.

### D.5 Document de capacités (`device-capabilities-v1`)

- Clés exactes, en chaînes ou tableaux de chaînes :
  - `schema` = `signalquest.e2ee-capabilities`, `version` = `1` ;
  - `userId`, `deviceId`, `sequence` (≥ 1), `issuedAtMs` ;
  - `envelopeVersions` et `payloadVersions` : décimaux, triés, sans doublon ;
  - `kinds` : noms de `kind`, triés, sans doublon ;
  - `features` : parmi `blobs`, `calls`, `liveLocation`, `polls`,
    `reactions` et `voice`, triés, sans doublon.
- Bornes (v0.4.16) : `sequence` de 1 à 2⁵³−1 ; `issuedAtMs` de 0 à 2⁵³−1,
  et au plus 10 min en avance sur l'horloge de qui le lit ; document de
  4 096 octets au plus ; listes de 64 éléments au plus ; `kinds` au format
  `^[A-Z][A-Z_]{0,31}$`. Un document daté de plus de 10 min dans le futur
  est refusé par le serveur (422) et ignoré par les clients : sinon il ne
  vieillirait jamais.
- Un appareil n'annonce que ce qu'il sait lire et faire : une fonction
  annoncée avant d'être prête ferait envoyer un contenu qu'il ne saurait pas
  lire.
- Chaîne signée par la clé de signature de l'appareil :
  `SQ-E2EE-V2-DEVICE-CAPABILITIES\n1\n<b64url(SHA-256(document))>`.
- JSON : `{"document": "<JSON canonique>", "signatureB64": "…"}`.

### D.6 Manifeste d'époque (`epoch-manifest-v2`)

Format 2 au §3.5. JSON :
`{"manifest": "<chaîne>", "signatureB64": "…", "recipients": ["<ligne>", …]}`.
Vecteurs : `epoch-manifest-v2` pour le format, `epoch-binding-v1` pour la
liaison à la chaîne d'appartenance (genèse, condensat, numéro qui recule,
destinataire non membre, `excludesWeb` incohérent).

### D.7 Enveloppe de message v2 (`message-envelope-v2`)

Mêmes routes et même type de contenu que la v1 (A.4), avec
`envelopeVersion` = 2.

- **Clair** : `fk (32 octets) ‖ charge ‖ 0x80 ‖ 0x00…`. La charge est le JSON
  canonique de D.8, de 262 111 octets au plus (256 Kio − 33) : le clair
  bourré tient en 256 Kio, et l'enveloppe transportée sous 512 Kio, limite
  d'un corps JSON. La borne porte sur la charge canonique, échappements
  compris (un caractère de contrôle en vaut six) : l'émetteur refuse avant de
  chiffrer, le destinataire après avoir déchiffré.
- **Bourrage** : soit `L = 32 + longueur(charge) + 1`. Si `L` ≤ 4 096, la
  longueur bourrée est le multiple de 256 supérieur ou égal à `L`. Sinon,
  c'est la puissance de deux supérieure ou égale à `L`.
- **`frankTag`** : §11, calculé sur la charge seule, sans `fk` ni bourrage.
- **Sel** : `SHA-256("SQ-E2EE-V2-MESSAGE-SALT\n2\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>")`.
- **Clé** : HKDF-SHA256(cléÉpoque, sel, info
  `signalquest-e2ee-v2-message-key-v2`, 32 octets).
- **AAD** : `SQ-E2EE-V2-MESSAGE-ENVELOPE\n2\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>\n<counter>\nAES_256_GCM_HKDF_SHA256\napplication/vnd.signalquest.e2ee-envelope+json\n<engagementB64>\n<ttlSeconds>\n<condensatBlobs>\n<frankTagB64>`.
- **Signature de l'appareil** sur :
  `SQ-E2EE-V2-MESSAGE-SIGNATURE\n2\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>\n<counter>\nAES_256_GCM_HKDF_SHA256\napplication/vnd.signalquest.e2ee-envelope+json\n<engagementB64>\n<ttlSeconds>\n<condensatBlobs>\n<frankTagB64>\n<nonceB64>\n<aadB64>\n<ciphertextB64>`.
- **Enveloppe transportée** (corps de l'envoi, `envelope` des lectures) :
  objet JSON à clés exactes, lu par un analyseur strict (D.0). Mêmes noms de
  champs que la v1, plus `counter` et `frankTagB64`. Les entiers voyagent en
  chaînes décimales canoniques, à la différence de la v1 : une enveloppe v2
  se reconnaît à `envelopeVersion` = `"2"`, une chaîne.

  | Champ | Encodage |
  |---|---|
  | `envelopeVersion` | `"2"` |
  | `epochNumber` | décimal, de 1 à 2³¹ − 2 |
  | `clientRequestId` | A.1 |
  | `counter` | décimal, de 1 à 2³¹ − 2 ; égal à celui de la charge |
  | `algorithm`, `contentType` | ceux de l'AAD |
  | `keyCommitmentB64` | b64 de 32 octets |
  | `ttlSeconds` | décimal, de 0 à 2 592 000 |
  | `encryptedBlobIds` | identifiants opaques, 20 au plus, sans doublon ; vide au jalon A |
  | `frankTagB64` | b64 de 32 octets |
  | `nonceB64` | b64 de 12 octets |
  | `aadB64` | b64 de l'AAD ci-dessus |
  | `ciphertextB64` | b64 ; sa longueur moins 16 est un palier de bourrage |
  | `senderSignatureB64` | b64 de la signature, DER canonique et low-S (D.0) |

  - Corps de l'envoi : l'enveloppe en JCS (RFC 8785), à l'octet. Le serveur
    refuse un JSON valide mais non canonique (`\/`, clés non triées,
    espaces) ; c'est ce qui donne un sens à « la même enveloppe, à
    l'octet » (E.3). Imbriquée dans une réponse, elle est relue par
    l'analyseur strict, sans exigence de forme : la signature porte sur la
    chaîne en lignes, pas sur le JSON.
  - En ASCII seul ; un BOM est refusé. Sa taille en octets est donc la
    longueur de son texte.
  - Entiers : `^(0|[1-9][0-9]*)$` en ASCII, contrôlé avant toute conversion
    (une conversion de bibliothèque accepte souvent `+1`, `1e3`, des espaces
    ou des chiffres non ASCII), puis les bornes du tableau.
  - Base64 standard avec remplissage, jamais base64url, défini par le
    réencodage : décodée puis réencodée, la chaîne reste identique (bits de
    fin nuls, ni saut de ligne ni espace). Un décodeur indulgent ne suffit
    pas.
  - Une clé en double est refusée, même si un analyseur courant garde la
    dernière sans erreur.
  - L'appareil émetteur n'est jamais lu dans l'enveloppe. À l'envoi, il vient
    de la requête signée ; à la lecture, du message remis (E.3).
  - Le compteur est tenu par appareil et par conversation (§4.3). Une
    nouvelle identité d'appareil repart de 1.
- **Réception**, dans cet ordre :
  0. structure : analyse stricte, tailles, palier de bourrage, avant tout
     accès à une clé ;
  1. certificat de l'appareil annoncé et signature, avant toute question
     d'époque : un message non signé n'oblige à rien, pas même à une
     synchronisation ; l'AAD décodée est égale, à l'octet, à l'AAD
     reconstruite à partir de la conversation demandée, du `senderDeviceId`
     du message remis et des champs de l'enveloppe ;
  1 bis. époque connue et dans sa fenêtre, émetteur membre de l'époque, et
     parti depuis moins de 24 heures s'il n'est plus membre (§3.4). Une
     époque plus récente que la courante demande une synchronisation ;
  2. déchiffrement ;
  3. bourrage : le dernier `0x80` n'est suivi que de `0x00`, sinon rejet ;
  4. `fk` ;
  5. `frankTag` recalculé ;
  6. charge analysée strictement. Une version ou un `kind` inconnus, dans
     une charge authentique, comptent au registre (identité, compteur) et
     s'affichent « Contenu non pris en charge » (§5.2) ;
  7. `counter` de la charge égal à celui de l'AAD.

### D.8 Charge v2, texte (`content-payload-v2`)

- Racine, clés exactes :
  - `schema` = `signalquest.e2ee-content`, `version` = `2`, `kind` ;
  - `sentAtMs` (de 0 à 2⁵³ − 1), `counter` ;
  - `replyToRef` (`messageRef` ou `null`) ;
  - `mentions` (100 `userId` au plus) ;
  - `body`.
- `kind` du jalon A, et leur `body` :
  - `TEXT` : `text` (1 à 65 536 octets UTF-8) ;
  - `EDIT` : `targetRef`, `text` ;
  - `DELETE` : `targetRef`.
- `REACTION` : D.16 (v0.4.39).
- Les autres `kind` (médias, vocal, sondages, positions, cartes) arrivent au
  jalon B, chacun avec son vecteur.
- `messageRef` : §4.2.
- **Message éphémère** (`ttlSeconds` > 0 dans l'enveloppe) : il expire à
  `sentAtMs + ttlSeconds × 1 000`, l'heure signée de son émetteur. L'heure du
  serveur n'y entre pas : il ne peut ni prolonger un éphémère, ni l'effacer
  en silence. Un éphémère expiré compte au registre sans s'afficher, et quitte
  l'appareil qui le gardait, avec ses éditions. Une édition expirée cesse de
  compter : le texte affiché redevient celui de la version qui la précède
  (v0.4.11).

### D.9 `serverTag`

Format au §11. Le vecteur `franking-v1` donne `fk`, la charge, `frankTag`,
`Ks`, les champs et `serverTag`. Le vecteur `report-v1` donne aussi `Ks`,
`senderUserId`, `serverTimeMs` et `keyId`, pour recalculer le `serverTag` de
chaque élément de la partie en clair (v0.4.23).

### D.10 Signalement (`report-v1`)

- **Partie en clair**, JSON canonique, clés exactes :
  - `schema` = `signalquest.e2ee-report`, `version` = `1` ;
  - `reportId`, `conversationId` ;
  - `reason` ∈ `SPAM`, `HARASSMENT`, `HATE`, `VIOLENCE`, `SEXUAL`, `ILLEGAL`,
    `OTHER` ;
  - `items` : 1 à 50, dans l'ordre des messages, chacun avec `envelopeId`,
    `frankTagB64`, `serverTagB64` et `blobIds`.
- **Partie scellée**, clair en JSON canonique :
  - `schema` = `signalquest.e2ee-report-sealed`, `version` = `1` ;
  - `items` dans le même ordre, chacun avec `envelopeId`, `payloadB64`,
    `fkB64` et `mediaKeys` (liste de `{blobId, mediaKeyB64}`).
- **HPKE** (RFC 9180), mode de base :
  - suite `0x0010` (DHKEM P-256, HKDF-SHA256), `0x0001` (HKDF-SHA256),
    `0x0002` (AES-256-GCM) ;
  - `info` = `"SQ-E2EE-V2-REPORT\n1\n" ‖ b64url(SHA-256(partie en clair))` ;
  - AAD vide, un seul `Seal`.
- **JSON transporté**, lui-même en JSON canonique (§15) :
  `{"clear":"<JSON canonique>","encB64":"…","moderationKeyId":"…","sealedB64":"…"}`.
  Il tient en 512 Kio, comme tout corps JSON : la charge, déjà en base64
  dans la partie scellée, y est encodée une seconde fois. Au-delà, le client
  réduit la sélection plutôt que d'échouer à l'envoi.
- La clé publique de modération et son `moderationKeyId` sont embarqués dans
  les apps. Changer de clé demande une mise à jour de l'app.

### D.11 Appel

- **`e2eeV2`** :
  `{"descriptor": "<chaîne du §10.1>", "signatureB64": "…", "callerDeviceId": "…"}`.
  `callNonceB64` : 32 octets en b64 standard.
- **Preuve de jonction** : message du canal de données chiffré, de sujet
  `sq.e2ee.join`. Son contenu est le JSON canonique
  `{"proof": "<chaîne du §10.4>", "signatureB64": "…"}`. Dans la chaîne,
  `<livekitIdentity>` vaut exactement `<userId>.<deviceId>`.
- **Émetteur d'un paquet de données chiffré** (v0.4.24) : selon le SDK, il
  est lu dans le paquet intérieur, que les SDK des autres plateformes ne
  remplissent pas toujours (constaté entre LiveKit Swift 2.17 et Android
  2.27). Une preuve de jonction dont l'émetteur n'est pas résolu est
  attribuée à la `<livekitIdentity>` qu'elle nomme, seulement si ce
  participant est annoncé dans la salle ; elle est ensuite vérifiée en
  entier. Sa signature atteste que l'appareil nommé l'a écrite pour cet
  appel, pas que ce paquet vient de sa connexion : un rejeu ne prouve que son
  véritable auteur. Un participant déjà présent à l'arrivée est annoncé dès
  la connexion pour cette attribution, son délai de preuve partant plus
  tard. Tout
  autre paquet de données sans émetteur résolu est écarté. Aucune fonction
  ne dépend donc du canal de données entre plateformes, hors des preuves et
  du réseau partagé ci-dessous, qui n'est que de l'affichage.
  Deux garde-fous :
  - l'appartenance d'une piste à une identité vient toujours de LiveKit
    (identité du jeton, posée par le serveur), jamais d'un paquet de
    données : la preuve valide une identité, elle n'attribue pas de piste ;
  - aucun autre paquet à portée de sécurité (annonce de clé, fin d'appel…)
    ne dépend de l'émetteur donné par le SDK : s'il en faut un, il porte
    son identité signée, comme la preuve.
- **Réseau partagé pendant un appel** (v0.4.33, décision produit du
  05/10/2026, 20:13) :
  - **Partage volontaire, coupé par défaut.** Chacun active « Partager mon
    réseau » dans la fenêtre d'appel. Tant que c'est actif, et seulement
    alors, l'appareil envoie toutes les 2 s un paquet chiffré de sujet
    `radio_data`. Il s'arrête dès que le partage est coupé ou que l'appel
    finit.
  - **Contenu** : JSON canonique `{"v": "1", "livekitIdentity":
    "<userId>.<deviceId>", "technology": "…"}`, plus des champs facultatifs.
    `operator` est commun aux plateformes. Les champs radio (`rsrp`, `pci`,
    `enb`/`gnb`, `lteBands`/`nrBands`, `qualityLevel`) n'existent que là où
    la plateforme les donne : un iPhone n'envoie que `technology` et
    `operator`. Un champ absent est masqué à l'affichage. Paquet de 2 Kio au
    plus, sinon il est écarté.
  - **Valeurs** (v0.4.33) :
    - les nombres sont des chaînes décimales signées (D.0), par exemple
      `"rsrp": "-95"` ; les bandes sont des tableaux de chaînes
      (`"lteBands": ["3", "20"]`). Un récepteur peut accepter aussi un nombre,
      puisque ce n'est que de l'affichage, mais un émetteur envoie toujours des
      chaînes ;
    - `technology` : `5G SA`, `5G NSA`, `4G LTE`, `3G` ou `2G`. Absente si
      elle est inconnue. Le récepteur affiche le texte tel quel. C'est la
      génération réelle du réseau, lue dans le système, jamais déduite du
      débit : un navigateur, qui n'expose qu'une classe de débit, ne l'envoie
      pas ;
    - `operator` : le nom commercial du réseau qui porte la connexion, tel que
      l'appareil le connaît. Sur Android, c'est le réseau observé ; sur
      iPhone, l'opérateur résolu par l'app, puisque iOS ne donne plus celui
      de la SIM. 64 caractères au plus, sans MCC ni MNC ;
    - `qualityLevel` : `EXCELLENT`, `GOOD`, `FAIR`, `POOR` ou `NO_SIGNAL`,
      seulement là où la plateforme mesure le signal (pas sur iPhone).
  - **Attribution.** L'émetteur donné par le SDK (identité de la SFU) est
    préféré quand il est résolu. Alors `livekitIdentity` doit le désigner,
    sinon le paquet est écarté. Faute d'émetteur résolu, le paquet est
    attribué à `livekitIdentity`, seulement si ce participant est prouvé
    dans l'appel (preuve de jonction vérifiée). Sinon, il est écarté.
  - **Portée.** C'est de l'affichage, jamais de la sécurité. Un autre membre
    prouvé de l'appel peut se faire passer pour un autre sur cette carte,
    sans rien obtenir d'autre. Aucune décision (clé, fin d'appel, piste) ne
    dépend de ce paquet. La carte n'apparaît chez l'autre que pendant le
    partage, et disparaît 6 s après le dernier paquet.
- **Rejeu d'une preuve** (v0.4.25) : une preuve est un jeton signé qu'un
  serveur pourrait rejouer après le départ de son auteur. Chaque appareil
  garde, pour chaque identité, la dernière heure de jonction prouvée, même
  après son départ et même après sa propre reprise (§10.6). Pour celui qui est
  resté, un retour, c'est-à-dire un nouveau `sid` pour la même identité, avec
  ou sans départ annoncé, n'est prouvé que par une heure de jonction
  strictement plus récente, selon l'horloge de cet appareil. Une preuve
  d'avant la coupure, identique à l'octet ou non, est ignorée ; sans preuve
  neuve dans le délai du §10.6, l'appel prend fin. Pour celui qui revient, une heure
  égale à la dernière prouvée est acceptée, puisque ceux qui sont restés
  renvoient leur preuve d'origine ; seule une heure strictement plus ancienne
  est ignorée. L'égalité n'est acceptée que pour la première preuve acceptée
  de chaque identité dans la nouvelle salle. Tant que la personne est prouvée
  sous son `sid` actuel, toute autre preuve valide d'elle est ignorée et ne
  change pas la dernière heure prouvée. L'heure de jonction reste plausible :
  au plus 10 minutes avant `createdAtMs` du descripteur, au plus 10 minutes
  dans le futur de l'horloge locale. On ne compare jamais l'heure de jonction
  d'un pair à l'heure de départ vue localement : deux horloges différentes
  refuseraient un vrai retour.
- **livekit-client (web)** (v0.4.27) : jusqu'à la 2.22.3 au moins, un
  paquet de données chiffré part avec `EncryptedPacket.encryptionType` à
  `NONE`. Les autres SDK, et le client web lui-même, le lisent comme un
  paquet en clair et l'appel prend fin. Le client web pose `GCM` sur chaque
  paquet chiffré qu'il envoie, et met fin à l'appel s'il ne peut pas le faire.
- **LiveKit Android** : le gestionnaire de chiffrement est désactivé par
  défaut (`enableE2EE(true)` obligatoire), et les états du chiffreur émis
  avant l'état connecté de la salle sont perdus : publier les pistes
  locales une fois la salle connectée.

### D.12 Numéro de sécurité (`safety-number-v1`)

- **Par utilisateur** :
  - `h = SHA-512("SQ-E2EE-V2-SAFETY\n1\n" ‖ uik ‖ userId)`, puis 5 200 fois
    `h = SHA-512(h ‖ uik)`. `uik` est la clé publique X9.63 brute, `userId`
    est en UTF-8 ;
  - on prend les 30 premiers octets, en 6 blocs de 5 octets ;
  - chaque bloc, lu comme un entier big-endian modulo 100 000, donne 5
    chiffres, avec des zéros à gauche ;
  - soit 30 chiffres.
- **Numéro affiché** pour deux personnes : leurs deux suites de 30 chiffres,
  dans l'ordre des `userId` (octets UTF-8). Soit 60 chiffres en 12 groupes
  de 5.
- **QR** : `SQSN1|` suivi des 60 chiffres.

### D.13 Approbation v2 (`device-approval-v2`)

- **QR**, version 3 :
  `SQE2EE2|3|<approvalId>|<pendingDeviceId>|<platform>|<empreinte>|<challengeB64Url>|<expiresAtMs>`.
  - Exactement 8 champs. Une autre version (2, 4…) est refusée, jamais
    devinée.
  - `<platform>` suit D.2. Elle ne peut contenir ni `|` ni retour à la ligne.
  - L'approbateur compare `<empreinte>` à celle du descripteur en attente, et
    `<platform>` à la plateforme qu'il déclare.
  - **Lien universel** (v0.4.34) : le QR peut porter
    `https://signalquest.fr/e2ee/approve#<charge>`, où `<charge>` est la
    chaîne v3 ci-dessus en base64url sans bourrage. La charge est dans le
    FRAGMENT, que le navigateur n'envoie jamais au serveur : elle n'apparaît
    dans aucun journal. L'appareil photo du système ouvre alors l'app sur
    l'écran d'approbation, avec la même comparaison d'empreinte et de
    plateforme qu'un scan dans l'app, et jamais d'approbation sans geste. Le
    chemin figure dans l'`apple-app-site-association` et les `assetlinks`.
    Sans l'app, une page de repli dit « Ouvre ce QR avec l'app SignalQuest »
    et ne lit jamais le fragment. La chaîne v3 nue reste acceptée.
- **Code SAS v3** (approbation par notification), en mise en gage puis
  révélation, pour que le serveur ne puisse pas chercher un code qui coïncide :
  1. l'appareil en attente tire `nP` (32 octets aléatoires) et publie, avec sa
     demande, `commitB64Url = b64url(SHA-256("SQ-E2EE-V2-SAS-COMMIT\n1\n<userId>\n<approvalId>\n<pendingDeviceId>\n<platform>\n<empreinte>\n<nPB64Url>"))` ;
  2. l'approbateur lit la demande et sa mise en gage, puis tire et envoie `nA`
     (32 octets aléatoires) ;
  3. l'appareil en attente révèle `nP`. L'approbateur recalcule la mise en
     gage et abandonne si elle diffère.

  Le code : les 4 premiers octets, en entier big-endian modulo 1 000 000, de
  `SHA-256("SQ-E2EE-V2-APPROVAL-SAS\n3\n<userId>\n<pendingDeviceId>\n<platform>\n<empreinte>\n<approvalId>\n<nPB64Url>\n<nAB64Url>")`.
  Les champs sont séparés par `\n` comme dans toute l'annexe D : leurs formats
  (identifiants opaques, base64url, plateforme) excluent ce caractère, ce qui
  vaut un encodage par longueur. Une seule tentative : écart, révélation
  absente ou demande expirée ⇒ abandon, puis nouvelle demande. L'approbateur
  n'affiche le code qu'après avoir vérifié la mise en gage.

  Relais du serveur (v0.4.8) : la mise en gage est fixée à la création de la
  demande, puis immuable ; `nA` n'est accepté qu'une fois, par une requête
  signée d'un appareil approuvé du même compte, jamais d'un navigateur ;
  `nP` n'est accepté qu'une fois, et seulement après `nA` ; chaque partie
  relit le tout par `GET device-approvals/{id}`. Une demande qui a révélé
  `nP` sans être approuvée est terminale : une nouvelle tentative crée une
  nouvelle demande.
- **Code de proximité v2** : 16 caractères en base32 Crockford (80 bits), tirés
  des 10 premiers octets de
  `SHA-256("SQ-E2EE-V2-PROXIMITY\n1\n<userId>\n<approvalId>\n<pendingDeviceId>\n<platform>\n<empreinte>\n<challengeB64Url>")`.
  L'appareil en attente l'affiche ; l'approbateur le recalcule depuis la demande
  que sert le serveur et le compare à la saisie, normalisée (majuscules,
  espaces et tirets retirés), à temps constant. Substituer d'autres clés
  demanderait une collision sur 80 bits.
- **Plateforme affichée** : un libellé traduit de la plateforme lue dans le
  QR ou couverte par le SAS, jamais de celle du serveur. La comparaison porte
  sur la valeur canonique. Pour un navigateur, l'avertissement sur les
  conversations qui excluent les navigateurs (§2.7) vient avant la
  confirmation.
- **Refus** : si le serveur déclare une autre plateforme, l'approbateur
  refuse sans rien envoyer, avec le message « Plateforme différente de celle
  affichée, approbation refusée. » (code de journal `platformMismatch`). Le
  serveur refuse aussi un certificat dont la plateforme n'est pas celle du
  descripteur en attente (E.0).

### D.14 Réinitialisation d'identité (`identity-reset-v1`)

- Chaîne signée par la **nouvelle** UIK :
  `SQ-E2EE-V2-IDENTITY-RESET\n1\n<userId>\n<newUikB64>\n<previousUikFingerprint>\n<requestedAtMs>\n<effectiveAtMs>`.
  - `effectiveAtMs` = `requestedAtMs` + 72 heures ;
  - `previousUikFingerprint` = `b64url(SHA-256(ancienne UIK))`, ou `-` s'il
    n'y en avait pas.
- **Opposition** : avant `effectiveAtMs`, un appareil certifié de l'ancienne
  identité peut s'y opposer. Il signe, avec sa clé d'appareil :
  `SQ-E2EE-V2-IDENTITY-RESET-OBJECTION\n1\n<userId>\n<newUikB64>\n<objectingDeviceId>\n<objectedAtMs>`.

### D.15 Contenu des vecteurs

Chaque vecteur donne ses entrées, avec les clés et les aléas fixés pour être
reproductible, ses valeurs intermédiaires et ses sorties. Il comporte aussi
une section `negative` : au moins un cas par règle de rejet, avec le motif
attendu. `message-envelope-v2` donne en plus l'enveloppe transportée
(`wireJsonUtf8`) et ce qu'un analyseur strict refuse (`wireNegative`).

Le générateur de référence est côté iOS (COM-0) ; chaque plateforme rejoue les
vecteurs dans les deux sens. L'ECDSA étant aléatoire, une signature produite
par une autre plateforme n'est pas identique à l'octet. On vérifie sa
validité et sa forme low-S, jamais son égalité.

### D.16 Réactions chiffrées (v0.4.39)

Avancées du jalon B : demande d'Alexandre du 20/10, une réaction ou un double
tap ❤️ doit marcher dans une conversation chiffrée. Jamais de réaction en clair
dans une conversation v2 : la route v1 y reste refusée (§13).

**Enveloppe v3 (`message-envelope-v3`).** L'enveloppe v2 (D.7) avec deux
champs de plus, tous deux sous l'AAD et la signature, pour qu'un relais ne
puisse ni les retirer ni les changer.

- `envelopeVersion` = `"3"`. Sel, clé, bourrage, `fk`, `frankTag`, compteur et
  ordre de réception : ceux de D.7, inchangés (le `2` du sel et de l'info
  HKDF reste `2`).
- `delivery` : `message` ou `annotation`.
  - `message` : un message affiché, traité comme en v2.
  - `annotation` : un événement qui modifie un message existant sans en être
    un. Le serveur le stocke et le séquence comme un message (les clients le
    lisent au curseur). Il met à jour l'activité de la conversation, mais
    jamais son dernier message, son heure de dernier message ni le non-lu ; il
    ne la sort pas de l'étagère ; il émet `e2ee_v2:message` avec la clé
    additive `delivery`, sans `conversation:message`. Le reçu d'envoi ne
    change pas. Il garde `delivery` en base (colonne additive, `message` par
    défaut).
  - Demande de message (DM-REQ-1) : une annotation n'ouvre jamais une demande
    et n'en devient pas le premier message. Tant que la demande n'est pas
    acceptée, elle est retenue comme les autres envois, sans temps réel ni
    push.
- `notifyUserId` : identifiant opaque (A.1) ou chaîne vide.
  - Non vide seulement avec `annotation`. Le serveur envoie alors une alerte
    générique à ce seul membre, et à personne d'autre. Il refuse (422
    `E2EE_NOTIFY_TARGET_INVALID`) un identifiant qui n'est pas un membre
    actuel, ou qui est l'émetteur.
  - Vide : aucune notification push, pour personne.
  - Il dit en clair au serveur qui est visé : c'est le prix, accepté par
    Alexandre le 20/10, d'une notification à l'auteur seul.
- **AAD** : `SQ-E2EE-V2-MESSAGE-ENVELOPE\n3\n<conv>\n<epochNumber>\n<senderDeviceId>\n<clientRequestId>\n<counter>\nAES_256_GCM_HKDF_SHA256\napplication/vnd.signalquest.e2ee-envelope+json\n<engagementB64>\n<ttlSeconds>\n<condensatBlobs>\n<frankTagB64>\n<delivery>\n<notifyUserId>`.
- **Signature** : `SQ-E2EE-V2-MESSAGE-SIGNATURE\n3\n` suivi des mêmes champs
  que l'AAD, de `<conv>` à `<notifyUserId>`, puis
  `\n<nonceB64>\n<aadB64>\n<ciphertextB64>`.
- Enveloppe transportée : celle de D.7, plus `delivery` et `notifyUserId`,
  avec les mêmes règles (JCS à l'envoi, analyseur strict, clés exactes).
- Réception : D.7, puis deux contrôles après l'étape 6. `delivery` doit
  convenir au `kind` : `TEXT` exige `message` (un texte caché en annotation
  est rejeté) ; `REACTION` exige `annotation` ; `EDIT` et `DELETE` acceptent
  les deux. Un `notifyUserId` non vide hors `REACTION` `ADD` est rejeté.
- Envoi : une enveloppe v3 ne part que si l'intersection (§12) contient
  `envelopeVersions` `"3"`. Le serveur le vérifie : il analyse la v3, puis
  exige `"3"` dans l'intersection des appareils des membres actuels, sinon
  `409 E2EE_CAPABILITY_MISSING` avec `details.missing` =
  `["envelopeVersions:3"]`. Sinon l'émetteur
  reste en v2 pour `TEXT`, `EDIT` et `DELETE`, et n'envoie pas de réaction.
  Avec `"3"` disponible, `EDIT` et `DELETE` partent de préférence en
  `annotation`.

**Charge (`content-payload-v2-reaction`).** Charge v2 (D.8), `kind` =
`REACTION`, toujours dans une enveloppe v3 en `annotation`.

- `body`, clés exactes : `targetRef` (`messageRef`, §4.2), `emoji`, `action`
  (`ADD` ou `REMOVE`).
- `replyToRef` = `null` et `mentions` = `[]`, sinon rejet.
- `emoji` : une seule séquence de la liste de référence ci-dessous, en NFC,
  de 1 à 64 octets UTF-8. Toute autre chaîne est rejetée (`MALFORMED`).

**Liste de référence des emojis (`emoji-rgi-15.1`).**

- Source : `https://unicode.org/Public/emoji/15.1/emoji-test.txt`,
  639 405 octets, SHA-256
  `d876ee249aa28eaa76cfa6dfaa702847a8d13b062aa488d465d0395ee8137ed9`.
- Extraction : chaque ligne hors commentaire dont le statut, entre `;` et
  `#`, vaut `fully-qualified`. On garde ses points de code en hexadécimal
  majuscule, séparés par une espace, dans l'ordre du fichier, une séquence par
  ligne, avec un saut de ligne final.
- Résultat : 3 773 séquences, 63 896 octets, SHA-256
  `4418f1a71f5faa41c350fc6dd4039078a63a1881a4bda11788266a39fb535151`. Chaque
  séquence est stable en NFC ; la plus longue fait 35 octets UTF-8.
- Chaque client embarque cette liste, ou une forme dérivée, avec un test qui
  la recalcule et compare l'empreinte. Le fichier brut n'a pas à être
  embarqué.

**Agrégation.**

- Clé : (utilisateur émetteur, `targetRef`, `emoji`). L'utilisateur vient du
  certificat de l'appareil émetteur : les appareils d'un même membre partagent
  ses réactions.
- Ordre : la séquence serveur du message remis, qui est un ordre total. Pour
  une clé donnée, le dernier événement l'emporte. `ADD` et `REMOVE` sont
  idempotents. `sentAtMs` ne départage jamais, puisque deux appareils n'ont
  pas la même horloge.
- Plafond : 20 emojis actifs au plus par (utilisateur, cible). Un `ADD` qui
  en ferait un 21e est ignoré par les récepteurs ; l'émetteur ne le propose
  pas.
- Cibles : un message `TEXT` affiché. Les autres `kind` affichés s'y
  ajouteront avec leur propre D.x.
  - Cible modifiée (`EDIT`) : les réactions restent.
  - Cible supprimée (`DELETE`) ou expirée : ses réactions disparaissent avec
    elle.
  - Cible inconnue : la réaction est gardée en attente, sans rien afficher,
    puis appliquée si la cible arrive ; jamais de notice « version plus
    récente ».
- Une réaction ne s'affiche jamais en bulle, ne devient pas l'aperçu de la
  conversation et ne compte pas dans le non-lu, y compris hors ligne et
  dans l'extension de notification.
- Éphémère : la réaction ne porte pas d'expiration propre. Elle suit sa
  cible.
- Migration (§14) : les réactions en clair d'une conversation v1 ne sont ni
  recopiées ni converties. Elles restent sur les messages v1, en lecture seule ;
  une copie importée (§14.3) n'en porte aucune.

**Notification (décision produit du 20/10 : l'auteur seul).**

- `ADD` sur le message d'un autre membre : `notifyUserId` = auteur de la
  cible, connu localement par la cible déchiffrée.
- `REMOVE`, ou réaction à son propre message : `notifyUserId` vide, aucune
  notification.
- Les récepteurs n'utilisent jamais `notifyUserId` pour accepter ou rejeter
  une réaction : certains n'ont pas encore la cible, et l'agrégation
  divergerait d'un appareil à l'autre. Seule l'extension en tient compte : elle
  ne précise le texte (« X a réagi à ton message ») que si la cible déchiffrée
  est un message du destinataire. Sinon l'alerte reste générique.
- Le serveur envoie au seul `notifyUserId` une alerte générique, sans emoji
  ni texte : le même push `e2ee_v2_envelope` qu'un message (`envelopeId`,
  `epochNumber`), que l'extension sait déjà traiter. Il respecte les réglages
  de la cible, comme pour une réaction v1 : conversation en sourdine ou
  notifications de messages coupées, rien ne part.
- Anti-rafale : au plus une alerte d'annotation par (émetteur,
  `notifyUserId`, conversation) toutes les 60 s. Les suivantes sont stockées
  et diffusées en temps réel, sans push. L'extension la déchiffre et la précise (« Camille a réagi ❤️ à ton
  message »). Si elle n'y arrive pas, l'alerte reste générique : jamais
  d'emoji ni d'extrait côté serveur.

**Capacités.** Un appareil annonce, ensemble et seulement quand il sait
tout lire, afficher et envoyer ci-dessus : `envelopeVersions` `"3"`, `kinds`
`REACTION`, `features` `reactions`. L'émetteur exige les trois dans
l'intersection. Sinon le bouton de réaction et le double tap sont masqués
dans la conversation, sans repli en clair.

**Vecteurs** (générateur iOS, D.15) :

- `message-envelope-v3` : une annotation avec `notifyUserId` et une sans,
  plus les refus (champ absent ou inconnu, `delivery` hors liste,
  `notifyUserId` avec `message`, AAD ou signature au format v2) ;
- `content-payload-v2-reaction` : `ADD` et `REMOVE`, plus les refus (emoji
  hors liste, non NFC, deux emojis, plus de 64 octets, `replyToRef` ou
  `mentions` non vides, clé en trop) ;
- `emoji-rgi-15.1` : l'empreinte du fichier, l'algorithme d'extraction,
  l'empreinte de la liste et quelques séquences témoins (la plus longue, un
  drapeau, une séquence avec teinte de peau).

---

## Annexe E — Routes du jalon A (proposition iOS, à valider par le serveur)

Ces routes prolongent celles que le client iOS appelle déjà sous
`/api/e2ee/v2/` : appareils, approbations, amorçage, époques, messages,
enveloppes, récupération. Elles sont fermées en production, et les apps
publiées gardent leurs verrous fermés. Leurs contrats peuvent donc encore
changer ; la règle de compatibilité du §16 s'applique à partir de la première
version publiée qui ouvre les verrous.

### E.0 Conventions

- **Authentification** : cookie de session, plus une requête signée par
  l'appareil (A.2) sur toute écriture, et sur les lectures qui servent ce qui
  est adressé à un appareil : `epochs/current`, `epochs/{epochNumber}` (son
  enveloppe) et `device-approvals/{id}` lu par l'appareil en attente
  (v0.4.16). Les autres lectures se font avec la session seule.
- **Capacités du client** : une route v2 ouverte (revue approuvée, ou mode
  QA local) à laquelle il manque une capacité déclarée dans
  `X-SQ-Capabilities` répond `426 E2EE_V2_CLIENT_CAPABILITY_REQUIRED`, avec
  `details.missing` (tableau de capacités). Une route que le serveur n'a pas
  ouverte répond `503 E2EE_V2_SECURITY_REVIEW_REQUIRED`, quelles que soient
  les capacités déclarées (v0.4.16).
- **Corps et réponses** : JSON à clés exactes. Les objets signés reprennent
  les formes de l'annexe D (`{"certificate", "signatureB64"}`,
  `{"list", "signatureB64", "devices"}`, etc.).
- **Erreurs** : `{"error": "<message>", "code": "<CODE>"}`, avec le statut
  HTTP qui convient. Les codes propres au jalon A :
  - `E2EE_DEVICE_LIST_STALE` (409) : la version ou le condensat précédent ne
    correspond pas ; ou bien une époque est proposée sur une liste d'appareils
    qui n'est plus la courante (`memberListVersions`, E.2, v0.4.10), ou vers
    un destinataire qui n'est plus certifié ou plus actif (v0.4.16), et
    `details.userId` (le premier) et `details.userIds` (tous) nomment les
    membres dont il faut relire l'identité. Le client les relit et recompose
    une seule fois ; un second refus est un échec affiché ;
  - `E2EE_EPOCH_STALE` (409) : une autre époque a été acceptée, et la réponse
    la donne ;
  - `E2EE_MEMBERSHIP_STALE` (409) : `changeNumber` n'est pas le suivant, ou
    une époque repose sur un état d'appartenance qui n'est plus le dernier
    (§3.5) ; la réponse donne l'état courant, `details`
    `{changeNumber, changeDigest}` (v0.4.20). Une course sur l'unicité d'une
    époque ou d'une enveloppe rend `E2EE_EPOCH_STALE` avec
    `details.currentEpoch` à `null` ; sur un message,
    `E2EE_MESSAGE_CONFLICT` ; une preuve rejouée sur `POST …/messages`,
    `E2EE_REQUEST_REPLAYED` (v0.4.20) ;
  - `E2EE_CAPABILITY_MISSING` (409) : la conversation ne peut pas recevoir ce
    contenu (§12). `details.missing` est un tableau trié pris parmi
    `envelopeVersion`, `payloadVersion`, les fonctions de D.5 et
    `intersection` (intersection indisponible, §12) (v0.4.16) ;
  - `E2EE_CAPABILITIES_STALE` (409) : document de capacités de séquence
    inférieure à la dernière enregistrée, ou autre document à la même
    séquence ; `details.currentSequence`, chaîne décimale (v0.4.16) ;
  - `E2EE_CAPABILITIES_INVALID` (422) : document de capacités non canonique,
    hors D.5, d'un autre compte ou d'un autre appareil, daté de plus de
    10 min dans le futur, ou dont la signature ne se vérifie pas (v0.4.16) ;
  - `E2EE_CAPABILITIES_REQUEST_INVALID` (400) : corps qui n'est pas
    exactement `{document, signatureB64}` (v0.4.16) ;
  - `E2EE_CERTIFICATE_INVALID` (422) : certificat qui ne se vérifie pas
    jusqu'à l'UIK ;
  - `E2EE_CERT_PLATFORM_MISMATCH` (409) : la plateforme du certificat n'est
    pas exactement celle du descripteur en attente (D.13) ;
  - `E2EE_UIK_WRAP_FORBIDDEN_FOR_WEB` (409) : approbation d'un navigateur qui
    porte un `uikWrap` (§2.7) ;
  - `E2EE_WEB_DEVICE_NOT_ALLOWED` (403) : approbation, révocation ou
    recertification émise par un navigateur (§2.7), ou amorçage d'un compte
    depuis un navigateur ;
  - `E2EE_DEVICE_LIST_INVALID` (422) : liste d'appareils signée qui ne se
    vérifie pas contre l'UIK, ou mal formée (D.2) (v0.4.15) ;
  - `E2EE_UIK_WRAP_INVALID` (422) : `uikWrap` mal formé ou dont la signature
    ne se vérifie pas (§2.3) (v0.4.15) ;
  - `E2EE_IDENTITY_STATE_REPAIR_REQUIRED` (409) : compte amorcé avant la
    chaîne de confiance, sans UIK ; il passe par la réinitialisation (§2.4)
    (v0.4.15) ;
  - `E2EE_APPROVAL_METHOD_UNSUPPORTED` (409) : méthode d'approbation qui
    n'est pas servie au jalon A (notification, code à 6 chiffres) ; QR v3
    seulement (décision du 01/10) (v0.4.15) ;
  - `E2EE_IDENTITY_NOT_FOUND` (404) : paquet de confiance d'un compte
    illisible pour l'appelant ou inexistant, sans distinguer les deux
    (v0.4.15) ;
  - `E2EE_IDENTITY_REQUEST_INVALID` (400) : lecture du paquet de confiance
    mal formée (`sinceVersion` non canonique, paramètre doublé ou inconnu)
    (v0.4.15) ;
  - `E2EE_CERTIFICATE_REQUEST_INVALID` (400) : demande de recertification
    mal formée (v0.4.15) ;
  - `E2EE_RECOVERY_SIGNATURE_INVALID` (400) : bundle de récupération dont la
    signature ne se vérifie pas contre l'UIK enregistrée (§2.8) ;
  - `CONVERSATION_ID_TAKEN` et `CALL_ID_TAKEN` (409) : identifiant choisi par
    le client déjà utilisé ;
  - `CALL_NONCE_TAKEN` (409) : `callNonce` déjà enregistré (§10.1) ;
  - `E2EE_DEVICE_SESSION_MISMATCH` (409) : requête signée par un appareil
    autre que celui auquel la session est liée (E.1, v0.4.19) ;
  - `E2EE_ACCOUNT_DELETED` (410) : compte supprimé, lu par un membre d'une
    conversation v2 qui le contient (D.4, v0.4.30) ;
  - `E2EE_LAST_ADMIN_MUST_PROMOTE` (409) : `LEAVE` ou `ROLE_MEMBER` sur
    soi-même du dernier administrateur d'un groupe qui garde d'autres
    membres, sans successeur (D.4, v0.4.30) ;
  - `E2EE_DIRECT_CONVERSATION_EXISTS` (409), `details: {conversationId,
    protocolVersion}` : création v2 d'un second tête-à-tête entre les mêmes
    deux comptes (participants exacts, comme la route v1). `protocolVersion`
    est une chaîne (`"1"` ou `"2"`, D.0) ; la v2 l'emporte si les deux
    existent. Le 409 désarchive la conversation pour l'appelant. Le client
    ouvre l'existant ; encore v1, il le migre à l'ouverture (§14.2). Le
    serveur vérifie et crée sous un même verrou, pris avant la lecture du
    reçu idempotent (v0.4.31) ;
  - `E2EE_UPDATE_REQUIRED` (409) avec `details.reason` à `MEMBER_WITHOUT_V2` :
    `ADD` d'un compte sans identité v2 dans une conversation v2, ou création
    v2 avec un tel membre (D.4, v0.4.31). Le client ne garde pas le
    changement refusé ;
  - `E2EE_DEVICE_ID_INVALID` (400) : identifiant d'appareil mal formé dans
    le chemin (v0.4.19) ;
  - réinitialisation et récupération (E.1, v0.4.21) :
    - 400, ou 413 pour un corps trop grand : `E2EE_IDENTITY_RESET_REQUEST_INVALID`,
      `E2EE_IDENTITY_RESET_OBJECTION_REQUEST_INVALID`,
      `E2EE_IDENTITY_RESET_EMAIL_REQUEST_INVALID`,
      `E2EE_RECOVERY_BUNDLE_REQUEST_INVALID`,
      `E2EE_RECOVERY_CHALLENGE_REQUEST_INVALID`,
      `E2EE_RECOVERY_ENVELOPE_REQUEST_INVALID` ; 400
      `E2EE_RECOVERY_EPOCH_QUERY_INVALID` ;
    - 403 : `E2EE_DEVICE_NOT_CERTIFIED`, `E2EE_IDENTITY_RESET_PASSWORD_INVALID`,
      `E2EE_IDENTITY_RESET_APPLE_INVALID`, `E2EE_IDENTITY_RESET_EMAIL_INVALID`,
      `E2EE_RECOVERY_RECIPIENT_FORBIDDEN` ;
    - 404 : `E2EE_IDENTITY_RESET_NOT_FOUND`, `E2EE_RECOVERY_BUNDLE_NOT_FOUND` ;
    - 409 : `E2EE_IDENTITY_RESET_PENDING`, `E2EE_IDENTITY_GENERATION_STALE`
      (`details.currentGeneration`), `E2EE_IDENTITY_RESET_NOT_PENDING`
      (`details.status` : `completed`, `objected`, `aborted` ou `due`),
      `E2EE_RECOVERY_BUNDLE_STALE`, `E2EE_RECOVERY_CHALLENGE_INVALID`,
      `E2EE_RECOVERY_ENVELOPE_CONFLICT` ;
    - 422 : `E2EE_IDENTITY_RESET_INVALID`,
      `E2EE_IDENTITY_RESET_OBJECTION_INVALID`, `E2EE_RECOVERY_PROOF_INVALID`,
      `E2EE_RECOVERY_ENVELOPE_INVALID` ;
    - 503 : `E2EE_IDENTITY_RESET_EMAIL_UNAVAILABLE` ;
  - déjà servis ailleurs (v0.4.21) : `E2EE_MANAGED_SESSION_REQUIRED` (428),
    `E2EE_DEVICE_NOT_PENDING`, `E2EE_DEVICE_KEY_MISMATCH`,
    `E2EE_DEVICE_ID_CONFLICT`,
    `E2EE_DEVICE_APPROVAL_ROTATION_BACKLOG_TOO_LARGE` ;
  - appels chiffrés (E.4, v0.4.18) :
    - `CALL_E2EE_REQUIRED` (409) : appel sans descripteur dans une
      conversation v2 ;
    - `E2EE_CALL_REQUEST_INVALID` (400, ou 413 pour un corps trop grand) :
      demande d'appel mal formée ;
    - `E2EE_CALL_DESCRIPTOR_INVALID` (422) : descripteur dont la forme, la
      signature ou l'appareil appelant ne se vérifient pas ;
    - `E2EE_CALL_DEVICE_NOT_ELIGIBLE` (403) : réponse d'un appareil qui n'a
      pas sonné ;
    - `CALL_PARTICIPANT_ALREADY_ANSWERED` (409) : un autre appareil du
      compte a déjà répondu, la première réponse gagne (v0.4.19) ;
    - `E2EE_PUSH_TOKENS_REQUEST_INVALID` (400, ou 413) : jetons push mal
      formés ;
    - `CALL_RECORDING_E2EE_UNSUPPORTED`, `CALL_SUMMARY_E2EE_UNSUPPORTED` et
      `CALL_TRANSFER_E2EE_UNSUPPORTED` (409) : enregistrement, résumé ou
      transfert d'un appel chiffré, refusés au jalon A ;
  - `E2EE_MESSAGE_CONFLICT` (409) : une autre enveloppe a déjà été acceptée
    pour la même identité de message (§4.2) ;
  - `E2EE_REPORT_QUOTA` (429) : quota de signalements atteint (§16), avec
    `Retry-After` (v0.4.11). Un autre 429 reste un ralentissement passager ;
  - `E2EE_REPORT_TOO_LARGE` (400) : plus de 50 éléments, ou un corps de plus
    de 512 Kio (D.10, v0.4.11). Un client conforme ne le reçoit jamais : il
    réduit la sélection avant d'envoyer (§11) ;
  - `E2EE_UPDATE_REQUIRED` (409) : écriture d'une app sans v2 dans ce qui
    exige la v2 (§14) : toute écriture v1 dans une conversation v2 (message,
    partage de clé, synchronisation, rôles, ajout, retrait ou départ,
    message programmé qui part), et toute nouvelle conversation v1 chiffrée
    une fois la revue approuvée. `error` porte le texte à afficher, que les
    apps publiées montrent tel quel ;
  - conversations et époques (v0.4.16) :
    - `E2EE_CONVERSATION_NOT_FOUND` (404) : conversation inconnue, ou dont
      l'appelant n'est pas membre, sans distinguer les deux ;
    - `E2EE_CONVERSATION_REQUEST_INVALID`, `E2EE_GENESIS_REQUEST_INVALID`,
      `E2EE_EPOCH_REQUEST_INVALID`, `E2EE_EPOCH_ACK_INVALID` et
      `E2EE_MEMBERSHIP_REQUEST_INVALID` (400) : requête mal formée ;
    - `E2EE_GENESIS_MISMATCH` (422) : genèse qui ne reproduit pas exactement
      les membres attendus ;
    - `E2EE_MEMBERSHIP_INVALID` (422) : changement contraire à D.4, genèse
      comprise, avec `details.reason` parmi `TARGET_NOT_ADMIN` (`ROLE_MEMBER`
      visant un non-administrateur), `AUTHOR_NOT_ADMIN`, `LEAVE_NOT_SELF`,
      `REMOVE_SELF`, `MALFORMED`, `CONVERSATION_MISMATCH`,
      `AUTHOR_NOT_SIGNER` et `SIGNATURE_INVALID` (v0.4.20) ;
    - `E2EE_EPOCH_MANIFEST_INVALID`, `E2EE_EPOCH_ENVELOPE_INVALID` et
      `E2EE_EPOCH_RECIPIENT_INVALID` (422) : manifeste, enveloppe ou
      destinataire qui ne se vérifient pas. Pour un destinataire,
      `details.reason` vaut `CREATOR_NOT_RECIPIENT` (l'appareil créateur
      n'est pas destinataire) ou `NOT_MEMBER` (appareil d'un non-membre)
      (v0.4.20) ;
    - `E2EE_CONVERSATION_ALREADY_V2` (409) : genèse d'une conversation déjà
      v2 ;
    - `E2EE_GENESIS_NOT_ELIGIBLE` (409) : genèse refusée, avec
      `details.reason` à `NOT_ENCRYPTED` (conversation v1 non chiffrée),
      `HAS_EPOCH` (conversation v1 qui a déjà une époque, §14.2) ou
      `MEMBER_WITHOUT_V2`, avec `details.userIds` (un membre sans identité v2
      la perdrait, v0.4.31). Le client ne garde pas la genèse refusée ;
    - `E2EE_CONVERSATION_NOT_V2` (409) : route d'époque ou d'appartenance
      appelée sur une conversation v1 ;
    - `E2EE_EPOCH_NOT_FOUND` et `E2EE_EPOCH_ENVELOPE_NOT_FOUND` (404) ;
  - messages (v0.4.16) : `E2EE_MESSAGE_REQUEST_INVALID` et
    `E2EE_MESSAGE_QUERY_INVALID` (400), `E2EE_ENVELOPE_ID_INVALID` (400),
    `E2EE_MESSAGE_SIGNATURE_INVALID` et `E2EE_MESSAGE_INVALID` (422),
    `E2EE_MESSAGE_NOT_FOUND` (404), `E2EE_SERVER_TAG_UNAVAILABLE` (503).
- **Corps trop grand** : 413, avec le code `…_REQUEST_INVALID` de la route
  (v0.4.16).
- Une erreur peut porter des `details` (objet) ; les clients ignorent les
  clés qu'ils ne connaissent pas.
- **Vérification serveur** : le serveur vérifie ce qu'il peut, c'est-à-dire
  signatures, chaînages, condensats et comparaisons-échanges. Les clients
  revérifient toujours : le serveur n'est jamais une source de confiance
  (§1).

### E.1 Identité et appareils

- **`GET /api/e2ee/v2/users/{userId}/identity?sinceVersion=<N>`**, le paquet de
  confiance d'un compte. `sinceVersion` est la version épinglée du client
  (absente au premier contact). Réponse :
  - `accountIdentityKeyB64` ;
  - `deviceList` : `{list, signatureB64, devices}` ;
  - `deviceListChain` : les listes N+1 à M−1, en `{list, signatureB64}` et dans
    l'ordre, M étant la courante ; pages plafonnées à 50, avec
    `nextSinceVersion` (chaîne décimale, toujours plus grande que la version
    demandée) quand il en reste. Le client redemande à partir de là, vérifie
    chaque maillon (signature de l'UIK, numéro suivant, condensat du
    précédent) et refuse le paquet à la moindre lacune ;
  - `certificates` : liste de `{certificate, signatureB64}`, les appareils de
    la liste courante ;
  - `capabilities` : liste de `{document, signatureB64}`, le dernier document
    de chaque appareil ;
  - `pendingIdentityReset` : `{resetId, reset, signatureB64}` ou `null`
    (`resetId` sert à l'opposition, v0.4.21).

  Lecteurs autorisés : soi-même, les membres d'une conversation commune, ou
  tout compte autorisé à lui écrire selon sa politique de demandes de
  messages (ami, ou politique « tout le monde », jamais à travers un
  blocage). Un autre lecteur, ou un compte sans identité v2, reçoit
  `404 E2EE_IDENTITY_NOT_FOUND` sans distinguer les deux ; le client le
  traite comme un membre qui ne lit pas le v2 (v0.4.17), sauf pour un compte
  dont l'appareil a déjà épinglé l'identité : son v2 a été vu, et ce 404 est
  traité comme un paquet refusé, jamais comme un retour au v1, qu'un serveur
  pourrait sinon imposer (v0.4.19).
  Un `sinceVersion` plus grand que la version courante de la liste (identité
  réinitialisée depuis, v0.4.9) est ignoré : la réponse porte l'UIK et la
  liste courantes, sans chaîne ni erreur. Le client compare l'UIK avant de
  vérifier la chaîne.
- **`POST /api/e2ee/v2/bootstrap`**, étendu pour le premier appareil. Corps
  existant, plus :
  - `accountIdentityKeyB64` ;
  - `certificate` ;
  - `deviceList` (version 1).
- **`POST /api/e2ee/v2/device-approvals/{id}/approve`**, étendu. Corps :
  - `certificate` du nouvel appareil ;
  - `deviceList` suivante ;
  - `uikWrap` : l'objet de D.1, avec toutes ses clés ; jamais pour un
    navigateur (`platform` `web`), refusé sinon
    (`409 E2EE_UIK_WRAP_FORBIDDEN_FOR_WEB`).

  Le serveur enregistre les trois dans une seule transaction, ou rien. Un
  navigateur n'approuve, ne révoque ni ne recertifie aucun appareil
  (`403 E2EE_WEB_DEVICE_NOT_ALLOWED`).
- **`PUT /api/e2ee/v2/devices/{deviceId}/certificate`**, rotation de la clé
  d'accord (`keyVersion` + 1). Corps : `{certificate, deviceList}`.
- **`POST /api/e2ee/v2/devices/{deviceId}/revoke`**, étendu. Corps :
  `{deviceList}`, la nouvelle liste sans l'appareil, signée par l'UIK.
- **`PUT /api/e2ee/v2/devices/{deviceId}/capabilities`**, signée par
  l'appareil, navigateur compris. Corps : `{document, signatureB64}`.
  Réponse : `{deviceId, sequence}`, la séquence en chaîne. Le même document,
  identique à l'octet, rend le même reçu (200) : le serveur vérifie la
  signature et garde celle déjà enregistrée. Une séquence inférieure, ou un
  autre document à la même séquence : `409 E2EE_CAPABILITIES_STALE` avec
  `details.currentSequence` ; le client repart une fois au-dessus. Le client
  garde son document avant l'envoi et le renvoie tel quel tant qu'il n'a pas
  de reçu (v0.4.16).
- **`GET /api/e2ee/v2/device-approvals/{id}`**, signé par l'appareil en
  attente : une fois l'approbation faite, il y retire `uikWrap`, son
  certificat et la `deviceList`. Idempotent jusqu'à consommation ou
  expiration.
- **`PUT /api/e2ee/v2/devices/{deviceId}/push-tokens`**, signé par
  l'appareil : `{apnsVoipToken?, apnsToken?, fcmToken?, environment}`, où
  `environment` vaut `production` ou `sandbox` (environnement APNs du build,
  v0.4.18). Il lie les jetons push à l'appareil v2. **Le corps remplace tout
  l'ensemble : un jeton absent est supprimé** (v0.4.19). Réponse
  `{deviceId, environment, registered}` ; soumise à la porte d'activation
  des appels et à un limiteur propre à `push-tokens`, par appareil. iOS n'y lie que `apnsVoipToken` et
  `apnsToken`, jamais `fcmToken`, pour ne pas sonner deux fois. La sonnerie d'un appel chiffré ne cible
  que ces jetons ; l'enregistrement actuel par installation reste pour le
  reste.
- **Session révoquée avec son appareil** (v0.4.20) : `401 UNAUTHORIZED`
  avec `details.reason` à `E2EE_DEVICE_REVOKED`, y compris sur
  `POST /api/auth/refresh`. Le client se déconnecte ; il n'efface jamais
  son coffre sur ce seul refus, qu'un serveur pourrait forger. Il ne l'efface
  qu'après avoir lu une liste signée par l'UIK, plus récente que son pin, qui
  ne contient plus son appareil (v0.4.21). Chaque requête signée valide met à
  jour `lastSeenAt`.
- **Liaison de la session à l'appareil** (v0.4.19) : toute requête signée
  valide d'un appareil approuvé lie sa session de connexion à cet appareil,
  si elle n'est liée à aucun ; une session liée à un autre appareil reçoit
  `409 E2EE_DEVICE_SESSION_MISMATCH`. C'est cette liaison qui limite
  `pending` et le flux d'appels aux appareils qui sonnent. Après une
  connexion, le client fait donc une requête signée (`PUT …/capabilities`
  ou `push-tokens`) avant d'attendre un appel.
- **`POST /api/e2ee/v2/identity/reset`**, étendu. Corps :
  - `reset` : `{reset, signatureB64}` (D.14) ;
  - `certificate` et `deviceList` (version 1) du nouvel ensemble.
- **`POST /api/e2ee/v2/identity/reset/{resetId}/objection`**. Corps :
  `{objection, signatureB64}`.
- **Réinitialisation, formes du lot A2** (v0.4.21) :
  - `POST …/identity/reset`, `GET …/identity/reset/{resetId}` (session seule,
    ses propres réinitialisations) et `POST …/objection` rendent le même
    objet : `{resetId, status, replacementDeviceId, reset: {reset,
    signatureB64}, effectiveAtMs, objection, objectingDeviceId, resolvedAt,
    abortReason}`, `status` parmi `pending`, `completed`, `objected` et
    `aborted`, `effectiveAtMs` en chaîne. 201 à la création, 200 pour un
    renvoi identique (sans nouvelle réauthentification).
  - La demande est signée par l'appareil de remplacement, neuf ou en
    attente, jamais un navigateur ; il est créé en attente s'il manque, et
    la session ne lui est pas liée pendant les 72 h. Une seule
    réinitialisation en attente par compte ; heures signées à 10 min de
    l'horloge du serveur.
  - `POST …/identity/reset/email-challenge` : `{version: 1,
    expectedGeneration, replacementDevice}`, signé par l'appareil de
    remplacement ; 201 `{challengeId, expiresAt, maskedEmail,
    expectedGeneration, replacementDeviceId}`.
  - Opposition : un appareil de la liste courante, navigateur certifié
    compris, avant l'échéance. Elle annule la réinitialisation et révoque
    l'appareil de remplacement encore en attente.
  - Bascule à l'échéance, côté serveur (`/api/cron/e2ee-identity-resets`,
    jamais appelée par un client) : nouvelle UIK et génération + 1,
    appareil de remplacement approuvé, autres appareils et leurs sessions
    révoqués (`IDENTITY_RESET`), époques qui leur étaient adressées
    compromises, rotation `IDENTITY_RESET` exigée partout, bundle de
    récupération révoqué.
- **Récupération, routes du lot A2** (v0.4.21), entiers en chaînes (D.0) :
  - `PUT /api/e2ee/v2/recovery-bundle`, signé par un appareil certifié
    (jamais un navigateur) : le bundle plus `signatureB64` ; 201 `{stored,
    unchanged, createdAt, rotatedAt}`, 200 pour un bundle identique.
  - `GET /api/e2ee/v2/recovery-bundle` : `{state: "AVAILABLE", bundle}` ou
    404.
  - `POST /api/e2ee/v2/recovery-challenges`, signé par l'appareil en
    attente, corps `{}` : 201 `{challenge: {challengeId, pendingDeviceId,
    bundleHash, challengeB64Url, expiresAt, expiresAtMs}, bundle}`.
  - `POST …/recovery-challenges/{id}/complete` : `{challengeB64Url,
    recoverySignatureB64, certificate, deviceList}` ; réponse
    `{recovered: true, device: {deviceId, status, approvedAt},
    epochRotationRequired, affectedConversationIds}`. Exige un bundle v3.
  - `GET /api/e2ee/v2/recovery-epochs?cursor=` (restauration, pages de 50)
    et `GET …/recovery-epochs/backfill?cursor=` (rattrapage, pages de 5,
    `recoveryRecipients` limité au compte appelant, `missingParticipantUserIds`
    toujours `[]`).
  - Reçu d'enveloppe : `POST …/conversations/{id}/epochs/{epochNumber}/recovery-envelopes`,
    corps `{recoveryEnvelopes: [une enveloppe]}`, AAD liée au compte
    (`…\nuser:<userId>\n<ROLE>`).

### E.2 Conversations, membres et époques

- **`POST /api/e2ee/v2/conversations`**, création d'une conversation v2
  (§3.2). Corps :
  - `conversationId`, choisi par le client : `conv_` suivi de 128 bits
    aléatoires en base64url, soit `^conv_[A-Za-z0-9_-]{21}[AQgw]$` ;
  - `isGroup` (booléen) ; `title`, rogné, de 1 à 100 caractères, ou `null`,
    toujours `null` en tête-à-tête ; `participantIds`, les membres invités,
    sans l'auteur, triés par octets UTF-8, de 1 à 499, un seul en
    tête-à-tête ;
  - `membership` : la genèse, liste de `{change, signatureB64}` (D.4) ;
  - `epoch` : `{epochNumber: "1", previousEpochNumber: "0", manifest, envelopes}`,
    où `manifest` est `{manifest, signatureB64, recipients}` (format 2,
    §3.5) et `envelopes` suit la forme A.3 ;
  - `memberListVersions`, facultatif (v0.4.10) : voir la rotation.

  La création est atomique. Réponse proposée par iOS :
  `{conversationId, epoch: {id, epochNumber, status, createdAt}, recipientCount}`.
  Comme pour toutes les réponses proposées ici, JSON strict (clés exactes,
  sans doublon) et entiers en chaînes décimales (D.0).
  Le client ne garde la clé de l'époque 1 et l'état « v2 » qu'à réception
  de ce reçu, exact (§3.1). La genèse est idempotente à l'octet (v0.4.8) :
  le même corps rend le même reçu, à la création comme à la migration, et
  un reçu perdu se relit en renvoyant la même requête. Le client garde donc
  le corps exact avant l'envoi et le renvoie tel quel pour une reprise de la
  même demande, sans tirer d'autre identifiant : jamais de conversation
  orpheline (v0.4.16). Sur `409 CONVERSATION_ID_TAKEN`, pour un autre corps,
  rien n'est gardé ; une nouvelle demande tire un autre identifiant. Le reçu
  porte `status` `active` ou `retired` (une époque remplacée depuis, relue
  après coup) et `createdAt` en RFC 3339 UTC avec millisecondes ; le client
  ne fonde aucune décision sur `status` (v0.4.16).
- **`POST /api/e2ee/v2/conversations/{id}/genesis`**, migration d'une
  conversation chiffrée v1 (§14.2), proposée par iOS. Corps :
  `{membership, epoch}`, de même forme qu'à la création. Le serveur refuse
  une genèse qui ne reproduit pas exactement les membres et les
  administrateurs v1 (propriétaire compris) ; les membres v1 sont les
  participants qui n'ont pas quitté la conversation, un archivage personnel
  ne comptant pas (v0.4.16). Une conversation déjà v2 répond
  `409 E2EE_CONVERSATION_ALREADY_V2` : le client relit la conversation et
  efface sa genèse en attente. Une conversation qui ne peut pas migrer
  répond `409 E2EE_GENESIS_NOT_ELIGIBLE` (E.0). Même reçu qu'à la création.
- **`POST /api/e2ee/v2/conversations/{id}/epochs`**, étendu. Corps :
  - `previousEpochNumber`, `epochNumber` ;
  - `manifest`, au format 2 (§3.5) ;
  - `envelopes` ;
  - `memberListVersions`, facultatif (v0.4.10) : `{userId: "<version>"}`,
    la version de la liste d'appareils de chaque membre que le client a
    utilisée (entiers en chaînes, D.0 ; au plus une entrée par membre). Le
    client DEVRAIT l'envoyer. Absent, rien ne change ; un membre absent de
    l'objet n'est pas contrôlé. Une version qui n'est plus la courante donne
    409 `E2EE_DEVICE_LIST_STALE`, avec `details.userId` (le premier membre en
    retard) et `details.userIds` (tous) : le client relit leurs paquets
    d'identité. Une clé qui n'est plus membre donne 409
    `E2EE_MEMBERSHIP_STALE`, prioritaire si les deux cas se présentent : le
    client resynchronise l'appartenance, qui peut changer les membres à
    relire. Puis il recommence. Ce contrôle évite une course entre appareils ; il ne protège
    pas contre un serveur malveillant, dont la défense reste le manifeste
    vérifié par chaque destinataire (§3.5).

  Reçu proposé par iOS : `{epoch: {id, epochNumber, status, createdAt}, recipientCount}`.
  En cas de conflit : 409 `E2EE_EPOCH_STALE`, avec
  `details.currentEpoch` au format de `epochs/current`, ou `null`.
  `E2EE_MEMBERSHIP_STALE` porte `details: {changeNumber, changeDigest}`
  (v0.4.16). Le client peut aussi
  relire `epochs/current`, puisqu'un manifeste de 500 lignes dépasse la
  taille d'un corps d'erreur ; il vérifie l'époque acceptée comme un
  destinataire avant de l'adopter. Si le manifeste repose sur un état
  d'appartenance qui n'est plus le dernier : 409 `E2EE_MEMBERSHIP_STALE`,
  avec l'état courant. Le serveur sérialise par conversation l'acceptation
  d'une époque et l'ajout d'un changement d'appartenance (v0.4.8) : aucun
  changement ne passe entre son contrôle et son écriture.
- **`GET /api/e2ee/v2/conversations/{id}/epochs/current`**, étendu.
  Réponse proposée par iOS :
  `{conversationId, epoch: {id, epochNumber, status, createdAt}, manifest: {manifest, signatureB64, recipients}, envelope}`,
  où `envelope` est celle de l'appareil qui lit (A.3), ou `null` quand il
  n'en a pas : pas destinataire, ou accusé déjà reçu (v0.4.16). L'appareil
  juge sa présence d'après le manifeste signé, jamais d'après cette absence.
  Absent du manifeste, il attend la prochaine époque. Présent mais sans
  enveloppe, il ne peut plus en tirer la clé : il attend sans rien croire,
  et son époque courante ne change pas. La clé du créateur se lit dans
  l'annuaire des appareils certifiés (§2.2), jamais dans la réponse.
- **`POST /api/e2ee/v2/conversations/{id}/epochs/{epochNumber}/ack`**, accusé
  de réception, signé, corps vide. Le serveur passe l'enveloppe de
  l'appareil en ligne témoin (§2.6). Réponse : `{epochNumber, acknowledgedAt}`,
  `acknowledgedAt` en RFC 3339. Idempotent ; l'enveloppe revient ensuite
  `null` (v0.4.16). L'appareil n'accuse réception qu'une fois la clé gardée.
  Le créateur d'une époque, qui en est destinataire (v0.4.20), l'accuse
  aussi, après le reçu de création ou de rotation et une fois la clé gardée
  (v0.4.26). Le serveur ne l'accuse jamais à sa place : il ne sait pas quand
  la clé est gardée. Un accusé perdu se rejoue : tant que `epochs/current` sert
  l'enveloppe de l'appareil pour une époque dont la clé est déjà gardée,
  l'appareil renvoie l'accusé, à chaque relève.
- **`POST /api/e2ee/v2/conversations/{id}/membership`**. Corps :
  `{change, signatureB64}`, en comparaison-échange sur `changeNumber`.
  Réponse proposée par iOS : `{changeNumber}`, en chaîne ; le même changement
  renvoyé à l'octet rend la même réponse. Le client compose sur la tête de sa
  chaîne gardée, vérifie localement les règles de D.4, garde le changement
  signé avant l'envoi et le renvoie tel quel jusqu'à sa réponse : jamais deux
  signatures pour un même numéro. Sur `409 E2EE_MEMBERSHIP_STALE`, il relit
  la suite de la chaîne, puis recompose. Tout changement rejoué à l'octet
  (chaîne et signature) par l'appareil qui l'a signé rend `200
  {changeNumber}` (v0.4.20). Un `LEAVE` rejoué après un reçu
  perdu rend le même reçu, ou `404 E2EE_CONVERSATION_NOT_FOUND` (serveur
  antérieur), l'appelant n'étant plus membre : dans les deux cas le départ
  est tenu pour fait, le client ajoute son changement signé à sa chaîne et
  n'écrit plus dans la conversation (v0.4.16). Un premier envoi qui reçoit
  ce 404 reste un échec.
- **`GET /api/e2ee/v2/conversations/{id}/membership?after=<changeNumber>`** :
  la suite de la chaîne. Réponse proposée par iOS :
  `{changes: [{change, signatureB64}], hasMore}`, 100 changements au plus
  par page ; une page vide n'annonce jamais de suite.
- **`GET /api/e2ee/v2/conversations/{id}/epochs/{epochNumber}`**, proposée
  par iOS : une époque désignée, de même forme que `epochs/current`, avec
  l'enveloppe de l'appareil qui lit. Un appareil resté hors ligne pendant
  plusieurs rotations relit ainsi, dans l'ordre, chaque époque sautée dont il
  est destinataire, avant la courante : leurs messages en vol se lisent
  encore (§3.4). `404 E2EE_EPOCH_ENVELOPE_NOT_FOUND` s'il n'en a jamais été
  destinataire ou si l'appareil est révoqué ; `envelope: null` après un
  accusé (v0.4.16).
- **`GET /api/e2ee/v2/conversations/{id}/epochs/{epochNumber}/manifest`**,
  proposée par iOS : `{epochNumber, manifest: {manifest, signatureB64, recipients}}`.
  Elle sert le manifeste à tout membre, destinataire ou non : c'est par celui
  de l'époque 1 qu'un nouvel appareil vérifie la genèse et sait la
  conversation v2 (§3.5, §12).
- **Réception par un membre** : il relit la suite de la chaîne, vérifie la
  genèse une fois sur le manifeste de l'époque 1, relit toute la chaîne avant
  de la garder, puis vérifie et garde l'époque courante. Un appareil qui
  n'est pas encore destinataire (absent du manifeste, `envelope: null`)
  attend la prochaine époque ; la conversation est déjà v2 pour lui.

### E.3 Messages et signalements

- **`POST /api/e2ee/v2/conversations/{id}/messages`**, étendu à
  l'enveloppe v2 :
  - corps : l'enveloppe transportée de D.7 ;
  - le serveur vérifie la requête signée, l'appartenance de l'appareil, la
    forme stricte et la signature de l'enveloppe. L'époque doit être la
    courante, sinon `409 E2EE_EPOCH_STALE`, avec l'époque courante ;
  - identité `(conversationId, appareil, clientRequestId)`, cherchée avant
    tout contrôle d'époque : la même enveloppe, à l'octet, rend le même
    accusé, même si l'époque a tourné depuis ; une autre enveloppe pour une
    identité déjà acceptée est refusée (`409 E2EE_MESSAGE_CONFLICT`). Un
    couple (appareil, compteur) déjà pris par une autre identité est refusé
    de même. Une enveloppe refusée ne compte pas. Le compteur est tenu par
    (conversation, appareil), toutes époques confondues : aucune des deux
    contraintes d'unicité ne porte l'époque (v0.4.8) ;
  - réponse : `{envelopeId, clientRequestId, serverTagB64, serverTimeMs, keyId}`,
    entiers en chaînes (§11), en 201, ou en 200 pour un rejeu (v0.4.16) ;
  - **côté client** : l'enveloppe préparée est gardée avant le premier envoi
    et renvoyée telle quelle tant que son époque est la courante vérifiée,
    car son accusé a pu se perdre. Si l'appareil sait cette époque remplacée,
    elle est rechiffrée sous l'époque courante vérifiée avant de partir, avec
    la même identité, le même compteur, la même charge et le même `fk`, donc
    le même `frankTag` : jamais envoyée sous une époque remplacée, qu'un
    membre retiré ou un appareil révoqué pourrait lire ; il part alors vers
    les membres de l'époque courante, y compris ceux arrivés depuis sa
    rédaction. Sur
    `409 E2EE_EPOCH_STALE`, le client se synchronise d'abord. L'accusé reçu
    est gardé : un nouvel essai du même message le rend, sans rien renvoyer.
    Deux essais simultanés ne signent jamais deux enveloppes. Un envoi
    abandonné (refus définitif, départ, plus de 7 jours) efface sa charge en
    clair ;
  - sur `409 E2EE_MESSAGE_CONFLICT` : seul cet appareil signe ses
    identités, donc l'enveloppe acceptée est une version antérieure du même
    message, à charge identique. Le client le tient pour remis, abandonne
    l'enveloppe en attente sans jamais en signer d'autre, et retrouve le
    message dans la liste ;
  - le compteur est réservé et gardé avant l'envoi, sous un verrou commun à
    tout ce qui partage l'appareil (plusieurs onglets d'un navigateur, par
    exemple). Il ne descend jamais sous le plus haut compteur de cet appareil
    vu dans la liste : une sauvegarde restaurée sur le même appareil ne le
    fait pas reculer.
- **`GET /api/e2ee/v2/conversations/{id}/messages?after=<séquence>&limit=<1 à 100>`**,
  la liste des messages v2 : `{messages, hasMore}`. `limit` vaut 50 par
  défaut ; réponse en `Cache-Control: no-store` (v0.4.16).
  - Chaque message :
    `{envelopeId, sequence, senderUserId, senderDeviceId, envelope, serverTagB64, serverTimeMs, keyId}`,
    entiers en chaînes, `envelope` étant l'enveloppe transportée.
  - `after` est la séquence serveur du dernier message lu, `0` pour partir
    du début. Séquences du serveur croissantes, toutes après `after`. Un
    trou est permis (message refusé ou retiré) ; jamais une séquence qui
    deviendrait visible après une plus haute déjà servie, que le curseur
    sauterait : le serveur l'attribue sous un verrou par conversation tenu
    jusqu'à l'écriture (v0.4.8).
  - Une page tient en 512 Kio : le serveur s'arrête avant, avec `hasMore` à
    vrai. `hasMore` peut donc valoir vrai avec moins de `limit` messages ; le
    client continue tant qu'il vaut vrai. Une page vide n'annonce jamais de
    suite.
  - **Registre du destinataire**, rempli seulement après la signature, le
    déchiffrement et l'analyse de la charge :
    - doublon : même identité et même `frankTag`, affiché une fois. Les
      identités vues sont gardées à vie (une empreinte courte suffit) : une
      identité ancienne ne se réaffiche jamais, même sous un compteur neuf ;
    - équivoque : même identité et `frankTag` différent, ou même couple
      (appareil, compteur) sous deux identités. Aucun des deux n'est affiché,
      l'utilisateur est prévenu (§4.2) ;
    - trous : comptés entre les compteurs vus d'un appareil, et évalués
      seulement une fois la liste rattrapée (`hasMore` faux). Un message
      éphémère expiré en laisse un : le message reste neutre (« certains
      messages n'ont pas pu être reçus »).
    - un échec passager (annuaire des appareils en retard, coffre
      verrouillé, stockage) ne fait pas avancer le curseur : le message se
      relira.
- **`GET /api/e2ee/v2/envelopes/{id}/fetch`** d'un message v2 :
  `{"conversationId", "message"}`, `message` étant le même objet que dans la
  liste. Lecture authentifiée par le seul cookie de session, sans signature
  d'appareil (E.0) : l'extension de notification n'a aucune clé privée
  (§2.6). La conversation annoncée n'est qu'un aiguillage, que l'AAD et la
  signature lient. Le serveur ne la sert qu'à la session d'un membre de la
  conversation ; elle n'a aucun effet de bord (ni accusé de réception, ni
  remise) et sa réponse porte `Cache-Control: no-store, private`. Route v2
  seulement, en GET, avec les en-têtes de protocole v2 : un message v1 se lit
  toujours par ses routes v1 (v0.4.16).
- **`POST /api/e2ee/v2/reports`**. Corps :
  `{clear, encB64, sealedB64, moderationKeyId}` (D.10).
  - Le serveur vérifie les `serverTag` et l'appartenance du signaleur, puis
    gèle les blobs cités. Au-delà du quota du jour : 429
    `E2EE_REPORT_QUOTA` (v0.4.11). Au jalon A, les messages v2 ne sont que du texte :
    le gel des blobs arrive avec le jalon B.
  - Réponse : `{reportId}`.
- **`GET /api/admin/e2ee/reports?after=<curseur>`**, réservée à
  l'administration : la partie claire et la partie scellée de chaque
  rapport. L'outil de modération, sur le Mac d'Alexandre, les déchiffre
  localement avec la clé de modération (§11). Pour chaque message cité, la
  réponse donne aussi, tirés des enregistrements du serveur, `senderUserId`,
  `senderDeviceId`, `clientRequestId`, `serverTimeMs` et `keyId` : l'outil en
  a besoin pour recalculer `frankTag` (v0.4.11). Ces valeurs viennent de ses
  enregistrements, jamais du rapport. Une enveloppe introuvable, ou qui
  n'appartient pas à la conversation du rapport, est marquée `unverifiable`
  et l'outil ne recalcule rien pour elle ; un rapport ne fait jamais échouer
  toute la liste.

### E.4 Appels

- **`POST /api/calls/initiate`**, en requête signée par l'appareil (A.2).
  Dans une conversation v2, le corps est
  `{conversationId, type, callId, e2eeV2}` (D.11).
- **`POST /api/calls/answer`**, en requête signée : `{callId}`, rien de plus.
  Sans preuve, ou avec une preuve invalide : `401
  E2EE_DEVICE_SIGNATURE_INVALID`, comme toute route signée (v0.4.19).
  La réponse porte, comme celle de l'initiation, `e2eeV2` (le descripteur
  tel que relayé) et `livekitIdentity` (v0.4.18). L'appelé vérifie ce
  descripteur comme celui de la sonnerie, et ne se fie pas à l'identité.
- **Appareils qui sonnent** : l'intersection des capacités au moment de
  l'appel fixe les appareils qui sonnent. Eux seuls voient l'appel (`pending`,
  SSE) et peuvent y répondre ; un autre reçoit
  `403 E2EE_CALL_DEVICE_NOT_ELIGIBLE`. La première réponse gagne (v0.4.18) ;
  les suivantes reçoivent `409 CALL_PARTICIPANT_ALREADY_ANSWERED` (v0.4.19).
- **Erreurs d'`initiate`** (v0.4.19) : `409 E2EE_CONVERSATION_NOT_V2`, et
  `409 E2EE_EPOCH_STALE` avec `details.currentEpoch` quand le descripteur ne
  désigne pas l'époque active courante ; l'appelant se synchronise et signe
  un nouveau descripteur (nouveau `callNonce`).
- **Noms** (v0.4.19) : pour un appel chiffré, `callerName`, `callerAvatar`
  et `conversationTitle` valent `null` dans `pending` et le flux ; le client
  retrouve le nom localement (§10.5).
- **Contrôles du serveur sur le descripteur** : conversation v2 ; appareil
  appelant certifié, avec la capacité « appels vérifiés » ; signature en
  forme low-S ; époque = l'époque active courante (`epochId`, `epochNumber`,
  `keyCommitmentB64`) ; `callId` et `callNonce` uniques. Pas de fenêtre de
  temps : les 60 secondes d'une sonnerie sont vérifiées par l'appelé contre
  son horloge, et l'unicité empêche le rejeu.
- La réponse peut porter `livekitIdentity`, à titre informatif : aucun
  client ne s'y fie pour vérifier. Le `callNonce` n'existe que dans le
  descripteur signé, jamais en champ séparé.
- **Au jalon A** (proposé, en attente de décision) : une réponse par compte
  suffit, et le transfert d'un appel chiffré est refusé
  (`409 CALL_TRANSFER_E2EE_UNSUPPORTED`), bouton masqué côté clients.
- **Réponses et notifications** : la réponse d'initiation,
  `/api/calls/pending`, l'événement `incoming` du flux SSE
  `/api/calls/stream`, et les notifications VoIP et FCM (appel et transfert)
  relaient `e2eeV2` tel quel.
  - VoIP (APNs) : objet JSON.
  - FCM : les valeurs de `data` sont des chaînes, donc `e2eeV2` y voyage en
    chaîne JSON sérialisée, relue strictement.
  - Les anciennes clés `e2ee` et `e2eeRequired` restent vides (§10.1).
- **Jeton LiveKit d'un appel chiffré** : émis pour l'appareil qui le demande
  par requête signée, sous l'identité `<userId>.<deviceId>` (§10.4).
