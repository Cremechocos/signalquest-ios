---
name: SignalQuest Halo
description: Mesurer, comprendre et partager le signal sur iPhone et iPad.
colors:
  carmin: "#A8123A"
  carmin-dark: "#FF5C7A"
  papier: "#F4F2EC"
  surface: "#FFFFFF"
  fill: "#ECEAE1"
  encre: "#1C201E"
  encre-secondary: "#545B57"
  nuit: "#0F1312"
  nuit-surface: "#181D1B"
  nuit-fill: "#232927"
  nuit-encre: "#F1F4F1"
  nuit-secondary: "#98A29C"
  succes: "#187B38"
  ambre: "#8C6313"
  danger: "#C5363B"
typography:
  display:
    fontFamily: "Sora, SF Pro Display, sans-serif"
    fontSize: "22pt"
    fontWeight: 700
    lineHeight: 1.1
  title:
    fontFamily: "Sora, SF Pro Display, sans-serif"
    fontSize: "18pt"
    fontWeight: 700
    lineHeight: 1.15
  headline:
    fontFamily: "Sora, SF Pro Text, sans-serif"
    fontSize: "15pt"
    fontWeight: 600
    lineHeight: 1.25
  body:
    fontFamily: "Sora, SF Pro Text, sans-serif"
    fontSize: "15pt"
    fontWeight: 400
    lineHeight: 1.45
  label:
    fontFamily: "Sora, SF Pro Text, sans-serif"
    fontSize: "15pt"
    fontWeight: 600
    lineHeight: 1.2
  caption:
    fontFamily: "Sora, SF Pro Text, sans-serif"
    fontSize: "12pt"
    fontWeight: 400
    lineHeight: 1.35
rounded:
  sm: "10pt"
  md: "14pt"
  lg: "20pt"
  xl: "22pt"
  xxl: "26pt"
  pill: "999pt"
spacing:
  xxs: "2pt"
  xs: "4pt"
  sm: "8pt"
  md: "12pt"
  lg: "16pt"
  xl: "20pt"
  xxl: "24pt"
  xxxl: "32pt"
  huge: "40pt"
components:
  button-primary:
    backgroundColor: "{colors.encre}"
    textColor: "{colors.papier}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
  card:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.encre}"
    rounded: "{rounded.xl}"
    padding: "14pt"
  chip:
    backgroundColor: "{colors.fill}"
    textColor: "{colors.encre}"
    rounded: "{rounded.pill}"
---

# SignalQuest sur iPhone et iPad

## Identité et lecture

Le fond papier, les chiffres lisibles et les formes continues donnent son identité à Halo. Sora suit Dynamic Type. Le corps mesure 15 pt à la taille standard, les légendes au moins 12 pt. Le titre d’onglet s’adapte à la largeur disponible. Les en-têtes de section peuvent utiliser les petites capitales de SQKicker.

Le carmin ne marque que ce qui se touche (lien, action, hashtag, choix ouvrable, crayon, étoile active, sélection d’un contrôle) ou ce qui est nouveau (point ou pastille de non-lu, anneau d’une story pas vue).
Tout le reste passe à l’encre (SQColor.label) ou à l’encre secondaire (SQColor.ink2, labelSecondary) : chiffres, dates, points, niveaux, icônes décoratives, en-têtes de section, valeurs d’une fiche, fond des pastilles (SQColor.chip).
Restent inchangés : le rouge d’alerte (danger, dangerInk), les couleurs d’opérateur, de génération, de signal et de débit, les courbes, tracés et barres de progression. Un élément qui était carmin et seul porteur de l’information garde un autre signe (graisse, pastille).

Le bouton principal utilise les encres SQColor.label et onInk. Sur les aplats de couleur, associer onAccent, accentInk ou dangerInk au fond prévu. Conserver les couleurs des opérateurs et les échelles métier, avec une indication textuelle ou graphique indépendante de la couleur.

## Surfaces

| Rôle | Halo | Liquid Glass |
| --- | --- | --- |
| Fond | Papier chaud ou nuit | Dégradé tonal discret |
| Contenu | Cartes opaques, rayon 22 pt, ombre brève | Cartes opaques, filet fin et ombre réduite |
| Navigation | Dock sur papier, sélection sur capsule | Verre système, sélection par symbole plein et repère |
| Feuille | Fond opaque et coins continus | Matériau de présentation iOS et contenu de lecture stable |
| Commande | Contraste par aplat | Verre interactif hors des surfaces déjà vitrées |

Le réglage est disponible à partir d’iOS 26. Les commandes en verre sont centralisées dans SQLiquidGlass. Les présentations passent par sqPresent et sqCover. Une feuille utilise SQPageSurface pour son fond et conserve les couleurs opaques de ses cartes de lecture. Les aperçus de partage conservent le rendu du fichier exporté.

Le noir intense garde un fond noir en mode sombre. Le mode terrain, le contraste augmenté et la réduction de transparence donnent priorité à la lisibilité. Le choix reste mémorisé. Les animations respectent Réduire les animations.

## Interaction et mise en page

Les actions occupent au moins 44 pt dans chaque direction. Le titre et le mode disposent de leur propre espace sur les écrans étroits. Pour les très grands textes, empiler les valeurs, déporter les actions et préserver la lecture des mots entiers. Réserver la hauteur des commandes fixes avant de dimensionner les contenus.

En Liquid Glass, la page passe sous la barre du bas et s’éteint doucement vers le bord : jamais de fond uni derrière la capsule. Sur iPhone Duo, iOS range ses barres à la verticale sous l’heure (`sqDockEdge`) : la barre fait de même dans les deux styles, l’action de l’onglet se pose juste au-dessus d’elle (`SQSideAction`) et rien d’autre n’occupe la bande, car une activité en direct y fait descendre l’heure. Vérifier plié, à moitié ouvert et déplié.

Les surfaces cartographiques restent bord à bord. Les commandes et légendes doivent laisser visibles les mentions légales. Maintenir les alertes et la commande d’arrêt accessibles durant un trajet.

Sur iPad, limiter la largeur des paragraphes, exploiter la grille de l’accueil et la double colonne de Messages. Une conversation en colonne doit rester refermable au toucher et au clavier. Vérifier la rotation et le redimensionnement avec un brouillon en cours.

## Recette

Comparer les deux styles en clair et sombre en français et anglais. Inclure les états chargement, vide, hors ligne et erreur. Vérifier les tailles d’accessibilité, le clavier, la lecture VoiceOver et les états de confidentialité. Les tests de couleurs seuls ne mesurent pas la lisibilité du verre au-dessus d’une carte ou d’une photo.
