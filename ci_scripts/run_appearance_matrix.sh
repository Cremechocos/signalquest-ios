#!/bin/bash
# Parcours de démonstration. Fournir le .xctestrun du build-for-testing courant.
set -euo pipefail
cd "$(dirname "$0")/.."
runner="${1:?Indiquer le fichier .xctestrun du build à vérifier}"
device="${SQ_AUDIT_DEVICE:-SQ-UI-Audit}"
locale="${SQ_UI_TEST_LOCALE:-fr}"
out="${SQ_RESULT_ROOT:-$PWD/build/appearance}/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
revision="$(git rev-parse --short HEAD)"
if ! git diff --quiet HEAD -- SignalQuestApp SignalQuestUITests SignalQuestTests; then
  revision="$revision-$(git diff HEAD -- SignalQuestApp SignalQuestUITests SignalQuestTests | shasum -a 256 | cut -c1-10)"
fi
test -f "$runner"
booted="$(xcrun simctl list devices booted | grep -F "$device (" || true)"
xcrun simctl bootstatus "$device" -b >/dev/null
old="$(xcrun simctl ui "$device" appearance)"
restore() {
  xcrun simctl ui "$device" appearance "$old"
  if [[ -z "$booted" ]]; then xcrun simctl shutdown "$device"; fi
}
trap restore EXIT
export TEST_RUNNER_SQ_AUDIT2_TOUR=1 TEST_RUNNER_SQ_AUDIT_REVISION="$revision" TEST_RUNNER_SQ_UI_TEST_LOCALE="$locale"
printf '%s\n' "$revision" "$device" "$locale" > "$out/source.txt"
xcodebuild -version >> "$out/source.txt"
status=0
for style in light dark; do
  xcrun simctl ui "$device" appearance "$style"
  bundle="$out/$style.xcresult"
  xcodebuild test-without-building -xctestrun "$runner" \
    -destination "platform=iOS Simulator,name=$device" \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    -only-testing:SignalQuestUITests/Audit2TourQATests/testAppearanceMatrix \
    -resultBundlePath "$bundle" -testLanguage "$locale" || status=1
  xcrun xcresulttool get test-results summary --path "$bundle" > "$out/$style.json"
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$out/$style"
  python3 - "$out" "$style" <<'PY' || status=1
from pathlib import Path
import json, sys
root, style = Path(sys.argv[1]), sys.argv[2]
summary = json.loads((root / (style + '.json')).read_text())
assert summary['passedTests'] == 1 and not summary['skippedTests'], summary['result']
groups = json.loads((root / style / "manifest.json").read_text())
names = [a['suggestedHumanReadableName'] for group in groups for a in group['attachments']]
for theme in ['halo', 'glass']:
    for marker in ['home', 'map-search-open', 'speedtest-mode', 'feed-mode', 'conversation', 'drawer', 'appearance']:
        assert any(f'-{theme}-{style}-{marker}_0_' in name for name in names), (style, theme, marker)
PY
done
# Index local des seules captures nommées du parcours de démo.
python3 - "$out" <<'PY_INDEX'
from pathlib import Path
import html, json, sys
root = Path(sys.argv[1])
rows = {}
variants = ['halo-light','glass-light','halo-dark','glass-dark']
for style in ['light', 'dark']:
    for group in json.loads((root / style / "manifest.json").read_text()):
        for item in group["attachments"]:
            name = item["suggestedHumanReadableName"].split("_0_")[0]
            for variant in variants:
                _, found, page = name.partition("-" + variant + "-")
                if found and item["exportedFileName"].endswith(".png"):
                    rows.setdefault(page, {})[variant] = style + "/" + item["exportedFileName"]
content = ['<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>SignalQuest · Comparatif</title>\n<style>nav{position:sticky;top:0;padding:12px 0;background:#f4f2ec}select{font:inherit;border:1px solid #acb0aa;padding:8px;border-radius:12px;color:#1c201e;background:white}h2{scroll-margin:80px}body{background:#f4f2ec;color:#1c201e;font:16px system-ui;margin:4vw}section{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(230px,100%),1fr));gap:16px}figure{margin:0}img{margin-top:8px;width:100%;border-radius:16px}h2{border-top:1px solid #ccc;padding-top:20px}p{color:#545b57}</style>\n<h1>SignalQuest · Comparatif des apparences</h1>']
content.append("<p>" + html.escape(" · ".join((root/"source.txt").read_text().splitlines())) + "</p>")
titles = {
    "home": "Accueil", "map-search-open": "Carte", "speedtest-mode": "Tester",
    "feed-mode": "Communauté", "messages-mode": "Messages à l’ouverture", "inbox": "Liste des conversations",
    "conversation": "Conversation", "new-message": "Nouveau message", "drawer": "Ton espace",
    "profile-settings": "Réglages", "appearance": "Apparence", "edit": "Modifier le profil",
    "profile-subscription": "Premium", "profile-menu-sessions": "Trajets",
    "profile-menu-measurements": "Mes mesures", "profile-menu-radioLogs": "Logs antennes",
    "profile-menu-identifications": "Mes identifications", "profile-menu-photos": "Photos",
    "profile-menu-antennaReports": "Signalements d’antenne", "profile-menu-outages": "Pannes signalées",
    "profile-menu-favorites": "Antennes suivies", "profile-menu-sentinelle": "Sentinelle",
    "profile-menu-antennaStats": "Statistiques des antennes", "profile-menu-antennaChanges": "Carte des modifications",
    "profile-progression-tile-Classements": "Classements", "profile-progression-tile-Récompenses": "Récompenses",
    "profile-menu-territories": "Carte de conquête"
}
content.append("<p>Captures de démonstration. Certains services nécessitent une session réelle et affichent ici leur état d’erreur. Sélectionnez une image pour l’ouvrir à sa taille originale.</p>")
content.append('<nav><label>Écran <select onchange="location.hash=this.value"><option value="">Aller à…</option>')
for page in titles:
    if page in rows:
        content.append(f'<option value="{html.escape(page)}">{html.escape(titles[page])}</option>')
content.append('</select></label></nav>')
for page in sorted(rows, key=lambda p: list(titles).index(p) if p in titles else len(titles)):
    files = rows[page]
    content.append('<h2 id="' + html.escape(page) + '">' + html.escape(titles.get(page,page)) + "</h2><section>")
    for key, title in zip(variants, ['Halo clair', 'Liquid Glass clair', 'Halo sombre', 'Liquid Glass sombre']):
        href = html.escape(files.get(key, ''), quote=True)
        preview = f'<a href="{href}"><img loading="lazy" alt="{title}" src="{href}"></a>' if href else '<p>Capture manquante</p>'
        content.append(f'<figure><figcaption>{title}</figcaption>{preview}</figure>')
    content.append("</section>")
(root/"index.html").write_text("\n".join(content) + "</html>")
if set(titles) - set(rows) or any(len(files) != 4 for files in rows.values()):
    sys.exit("Comparaison incomplète")
PY_INDEX
echo "$out"
exit "$status"
