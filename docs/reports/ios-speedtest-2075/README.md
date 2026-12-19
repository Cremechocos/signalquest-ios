# Speedtest iOS · Préparation, mesure et choix des flux

[Audit interplateforme 2075](https://github.com/Cremechocos/signalquest/issues/2075) · [Signalement et limites du diagnostic](https://github.com/Cremechocos/signalquest/issues/2075#issuecomment-7870774245)

Base comparée `2331b99a24d1f0b17b88115c8c6815df325063f2`. Code iOS vérifié `e878a4a1a6a4c1f75364cda0ff1ae17307325fd3`. Les chiffres ci-dessous décrivent des expériences locales contrôlées. Les derniers essais anonymes présentent des refus TCP et des démons occupés. Ils ne permettent pas de rattacher la séquence exacte signalée à l’un de ces essais.

## Pourquoi la latence recommençait

La version de référence proposait des ports d’après le catalogue et la mémoire des réussites, puis affichait la latence avant le premier contrôle iPerf3. Un serveur pouvait répondre à l’ICMP et refuser le transfert. Un hôte de repli produisait alors une seconde série après « Reconnexion ».

Sur ESnet 3.21, un client TCP a pu se connecter pendant qu’un test tournait, puis recevoir `ACCESS_DENIED` (−1). La prise du contrôle mobilise déjà le démon. Une connexion jetable arrêtée dès `PARAM_EXCHANGE` perturbait l’essai suivant et pouvait consommer un serveur à usage unique. Voir [acceptation côté serveur](https://github.com/esnet/iperf/blob/3.21/src/iperf_server_api.c#L155-L213) et [échange des paramètres](https://github.com/esnet/iperf/blob/3.21/src/iperf_api.c#L2251-L2285).

1. **Préparation.** La cible manuelle est prioritaire. En Auto, le classement utilise au plus quatre candidats et de courts échos hors mesure, sans ouvrir leurs ports iPerf. Un instantané du catalogue sert à toute la mesure. Le contrôle réel écrit le cookie de 37 octets et attend les états 9 puis 10 après les paramètres du test. Refus, occupation, fermeture, réponse inattendue et délai dépassé permettent de distinguer les échecs avant toute latence de cette cible.
2. **Limites.** Jusqu’à trois ports par hôte en réception, deux par palier en envoi, trois hôtes en réception et six contrôles par sens au total. Le classement et les contrôles partagent six secondes en réception. Chaque contrôle dispose d’au plus 1,5 s. L’envoi a son propre budget de six secondes. La borne concerne la sélection. Les fenêtres de latence, création des flux (5 s), chauffe, mesure et clôture ont leurs propres délais.
3. **Latence.** Le contrôle reste ouvert pendant la série ICMP bornée à 1,5 s. Le premier paquet porte le numéro zéro et seul ce numéro est exclu, même si l’écho se perd. Le taux de pertes reste absent si la série est écourtée. En l’absence d’ICMP exploitable, les connexions des vrais flux descendants fournissent les RTT TCP. Un seul RTT permet un ping, sans gigue. L’ICMP n’a pas de port.
4. **Transfert.** Les flux utilisent le même cookie, la même adresse et le même port que le contrôle accepté. Un changement de port sur la même adresse réutilise la série ICMP. Un changement d’hôte réinitialise les mesures et affiche le repli. Le serveur peut tomber après son accord. L’envoi privilégie un port voisin du même serveur, car le démon de réception peut encore être occupé. Les sondes TCP sous charge excluent le port actif. Sur un monoport sans ICMP, ces mesures restent absentes. Les deux fenêtres de charge démarrent avec des octets utiles et s’arrêtent séparément.
5. **Cache.** Le dernier port réussi est un indice valable dix minutes, soumis au même contrôle que les autres ports. Une occupation passagère n’exclut pas un hôte pendant quinze minutes. La clé inclut hôte, plage, port préféré et famille d’adresses. Le silence ICMP est mémorisé quinze minutes par adresse. Une modification du type de réseau, de l’opérateur, du MCC/MNC ou de l’état VPN invalide la mémoire au démarrage du test. Le catalogue respecte les TTL courts (60 s à 6 h) au prochain rafraîchissement, avec reprise à 15 min après échec. Une lecture disque tardive ne remplace plus le catalogue reçu en ligne.

## Flux et exactitude

L’écran des réglages mémorise séparément **Réception** et **Envoi**. Les valeurs manuelles proposées sont 1, 2, 4, 8 et 16. Pour iPerf3, chaque flux correspond à une connexion de données. Pour HTTPS, il s’agit de tâches parallèles que le protocole peut multiplexer. Le nombre de threads d’exécution reste du ressort du système.

| Moteur | Réception Auto | Envoi Auto | Manuel |
| --- | ---: | ---: | --- |
| iPerf3 | 16 | 16, puis 8 et 4 en cas d’échec dans le budget | Nombre fixé pour chaque sens |
| Cloudflare | 6 | 4 | Plafonné séparément à 6 et 4 |
| LibreSpeed | 6 | 6 | Plafonné à 6 par sens |

Auto est une politique par moteur et par échec. Il ne prétend pas calculer un optimum à partir du débit instantané. Le plafond HTTPS est recalculé au changement de moteur, sans limiter l’envoi au nombre de flux descendants. Drive Test reprend les deux préférences. CarPlay conserve le profil automatique. La fiche locale indique le palier montant réussi quand il est connu. L’API conserve le champ `streams` pour la réception. Une fiche distante sans compte montant n’en invente aucun.

- Les flux montants iPerf3 s’établissent par lots de quatre. La pause de 300 ms et les 2 à 3 s de chauffe sont distinctes de l’établissement et de la mesure utile. La taille de lecture annoncée au récepteur est de 16 Kio en envoi. Les octets reçus et la durée du serveur sont utilisés ensemble quand la confirmation est complète. Un résultat serveur seul peut justifier la moyenne sans créer de courbe, de pic client ou de latence chargée.
- La jauge lisse les fenêtres utiles sans modifier les octets du test. Sur HTTPS, le pilote par flux est exclu. Les demandes rejetées sont retirées des données finales. À l’échéance, un flux n’est retenu en mode écriture client que si ce flux a déjà reçu une acceptation HTTP. Un compteur client ne garantit pas la réception de tous les octets. Une valeur provisoire peut évoluer avant la clôture.
- Les vues standard, Drive Test, CarPlay et l’activité en direct distinguent préparation, bascule et mesure. La synthèse dans l’app dissocie absence et zéro valide. Le format historique de l’activité en direct continue à utiliser zéro comme code d’absence pour la latence exacte. Les phases préliminaires ne réaffichent pas une ancienne valeur. Les données radio sont appliquées avant l’historique local.

## Mesures comparatives

Banc Swift natif sur Mac avec les chemins de mesure extraits du moteur, catalogue local, sauvegarde neutralisée et iPerf3 ESnet 3.21 derrière un relais TCP à 40/20 Mbit/s. Deux ports IPv4 renvoient −1, puis un monoport IPv6 accepte. Profil de 16 flux, 2 s de chauffe et 5 s utiles par sens. Chronométrage monotone sur un passage comparable par version.

| Observation | Base | Correction |
| --- | ---: | ---: |
| Séries de latence visibles | 2, A puis B | 1 sur B |
| Première annonce du repli | 2,340 s | 0,141 s |
| Premier débit descendant positif, chauffe comprise | 5,098 s | 1,194 s |
| Premier débit descendant utile | 7,152 s | 3,193 s |
| Premier débit montant positif depuis le début de la phase | 4,019 s | 3,274 s |
| Durée totale | 19,491 s | 15,549 s |
| Réception / envoi en Mbit/s | 40,030 / 19,862 | 40,041 / 19,725 |

Le relais a vu les premiers octets montants 6,58 ms après acceptation du contrôle dans le parcours corrigé. La chauffe et l’arrivée des rappels client expliquent une partie du délai avant la première valeur. Ce passage montre un démarrage plus rapide et un débit final proche de la consigne, sans gain établi sur le débit montant.

- Avec 40 ms injectées par connexion, le temps jusqu’au démarrage des données UL passe de 772 à 254 ms pour 16 flux, de 395 à 174 ms pour 8 et de 224 à 103 ms pour 4.
- Matrice de 48 cas Swift et CLI iPerf3, 4/8/16 flux et 4/20/400/1 000 Mbit/s. À 4 Mbit/s et 8 flux, passer de 128 à 16 Kio côté récepteur change 5,037 en 3,988 Mbit/s (CLI 5,041 puis 3,988). À 1 Gbit/s, Swift donne de 999,932 à 1 000,642. À faible débit et 16 flux, deux résultats à 4,197 et 2,098 Mbit/s ont été validés par le serveur malgré l’absence de rappels client après chauffe.
- Relecture du lissage sur 18 traces. À 20 Mbit/s, 11 traces et 281 points, l’écart-type moyen par trace passe de 13,632 à 10,084 Mbit/s et le délai à 90 % de 354 à 411 ms après le premier point. À 400 Mbit/s, 7 traces et 232 points, le délai reste de 134 ms. Sur un échelon simulé de 20 à 100, le seuil de 92 est atteint en 1,35 s dans les deux cas.
- Sur un transport HTTP local simulant quatre envois de 750 000 octets suivis de rejets 413 en 5 s, l’ancien compteur pouvait donner 4,8 Mbit/s. Les rejets ne produisent plus de mesure UL valide.
- Huit essais natifs à un et deux flux ont réussi en IPv4 et IPv6, en réception et en envoi. Les couples 1/4 en IPv4 et 2/1 en IPv6 ont abouti sur un même démon et un même port par couple, avec les comptes vérifiés côté serveur.

## Validation et reproduction

Xcode 27.3 (27C47), simulateur iPhone 17 Pro, iOS 27.0, app et tests Debug compilés avec `build-for-testing`. Les deux régressions de référence ont d’abord échoué sur la base (trois assertions). Elles passent sur le code corrigé.

| Passe sur le worktree | Réussites | Écartés | Échecs |
| --- | ---: | ---: | ---: |
| Tests ciblés en français, dont moteur, historique, Drive Test et CarPlay | 403 | 4 | 0 |
| Rendu en anglais et traductions | 15 | 0 | 0 |
| Interface, GO, arrêt, relance, étapes et menus | 2 | 0 | 0 |

Les quatre cas écartés écrivent dans un backend isolé et requièrent une activation explicite. Les tests de vouvoiement ont été exécutés dans la passe française. Il s’agit de suites ciblées. Le reste de l’application ne fait pas partie de ce décompte.

**Trois parcours GO supplémentaires sur une copie instrumentée** ont chacun vérifié le changement annoncé de A (IPv4 occupé) vers B (IPv6 monoport), les deux transferts positifs et le retour à l’état initial sans sauvegarde. Premier passage à 16/16 avant ajout des sélecteurs, puis deux passages après leur intégration. Les valeurs des réglages de ces deux passages sont injectées au lancement. La manipulation et la mémorisation des menus sont vérifiées séparément dans la suite d’interface.

| Profil demandé | Flux observés DL/UL | Mbit/s DL/UL |
| --- | ---: | ---: |
| 16/16 | 16/16 | 40,01 / 19,69 |
| Auto, refus contrôlé des paliers 16 puis 8 en UL | 16/4 | 39,98 / 19,99 |
| Manuel asymétrique | 1/4 | 40,01 / 19,99 |

Les captures montrent les réglages après relance et la préparation du scénario déterministe, puis les trois étapes de la mesure Auto sur la boucle locale. La latence inférieure à 0,5 ms s’arrondit à zéro. La jauge est photographiée en cours de mesure.

| Choix 1/4 | Préparation | Latence sur B | Réception | Envoi |
| --- | --- | --- | --- | --- |
| ![Réglages après relance](flux.png) | ![Préparation sans valeur](preparation.png) | ![Latence sur le second serveur](bascule.png) | ![Réception en cours](reception.png) | ![Envoi en cours](envoi.png) |

Régressions à rejouer en priorité dans `SpeedtestTests` avec le schéma `SignalQuest` et `-parallel-testing-enabled NO` pour le catalogue de test partagé.

- `testBusyBeforePingReusesReadyPortAndCancels`, `testMonoportBusyChangesHostBeforeLatency`, `testInvalidHandshakeNeverEmitsPingOrLoadedMetrics`, `testLossOfTargetAfterPingStartsFreshOnNextHost` et `testSetupBudgetIsSharedAcrossPortsAndHosts`.
- `testIndependentStreamSettingsAndAutomaticUploadLadder` vérifie toutes les paires manuelles et les plafonds par moteur. `testLegacyStreamSettingsAndLocalCountsDoNotAlterSubmissionSchema` couvre les réglages antérieurs et la sérialisation.
- Les suites `SpeedtestUploadStreamLadderTests`, `SpeedtestIcmpLiveProgressTests`, `IPerfLoadedProbePortTests` et les cas HTTP locaux de `SpeedtestBackendInteropTests` exercent les confirmations partielles, le silence ICMP, les rejets et les échéances.

Les tests unitaires de transport utilisent des ports éphémères sur la boucle locale. Pour le contrôle visuel, compiler en Debug sur un simulateur dédié avec `SQ_ISOLATED_HOST_TEST=YES`, les deux origines `SQ_API_BASE_URL` et `SQ_APP_BASE_URL` à `http://127.0.0.1:9` et sans configuration Firebase embarquée. Après vérification des origines de l’app compilée, lancer `SignalQuestUITests/SpeedtestPreparationQATests` avec `TEST_RUNNER_SQ_SPEEDTEST_SETTINGS_QA=loopback-9-verified`. Le scénario d’interface utilise des étapes déterministes. Les tests d’intégration avec ESnet utilisent une copie instrumentée séparée du projet, un catalogue limité à la boucle locale, les moteurs externes bloqués et une interruption avant enregistrement.

## Ce qui reste à vérifier

- **P1** Reproduire sur appareil réel, en Wi-Fi et en cellulaire, les délais de connexion, le premier octet, la chauffe et le débit utile, avec le même serveur et le même profil de flux. Tester les pertes, les transitions en cours de mesure, le VPN et les changements entre deux réseaux Wi-Fi ayant la même signature. La comparaison avec nPerf sur iPhone reste ouverte.
- **P1** Valider hors de cette PR les définitions et fenêtres statistiques interplateformes, la notation, les champs absents des historiques distants et le contrat API avant toute extension. Les données historiques distantes ne permettent pas de retrouver les deux nombres de flux.
- **P2** Vérifier les ports du catalogue servi, le fonctionnement hors ligne prolongé et les démarrages directs de Drive Test ou CarPlay avant ouverture du test standard. Le cache disque peut servir jusqu’à 30 jours hors ligne. Tester la présentation sur écran automobile et appareil réel.

Aucune charge sur des serveurs publics, aucune publication de mesure, aucune installation sur téléphone et aucun changement des moteurs web ou Android.
