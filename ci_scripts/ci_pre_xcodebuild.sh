#!/bin/sh

# Xcode Cloud hook. The target build phase runs the same validator again, but
# this early check fails before dependency compilation on a bad Beta workflow.

set -eu

if [ "${CONFIGURATION:-}" = "Staging" ]; then
  "${CI_PRIMARY_REPOSITORY_PATH:-$(pwd)}/ci_scripts/validate_build_environment.sh"
fi

# Flux « TestFlight sur étiquette » (choix d'Alexandre du 20/12) : une étiquette build-N posée
# sur main lance l'archive et l'envoi. Xcode Cloud remplace CFBundleVersion par son propre
# compteur (CI_BUILD_NUMBER), et App Store Connect refuse un numéro déjà envoyé, mais seulement
# après dix minutes d'archive (« The bundle version must be higher… ») : vérifier avant de
# compiler que l'étiquette annonce bien le numéro que Xcode Cloud va envoyer.
if [ "${CI_XCODEBUILD_ACTION:-}" = "archive" ] && [ -n "${CI_TAG:-}" ]; then
  wanted="${CI_TAG#build-}"
  case "$CI_TAG" in
    build-[0-9]*) ;;
    *) echo "error: étiquette « $CI_TAG » : attendu build-<numéro>, par exemple build-215."; exit 1 ;;
  esac
  case "$wanted" in
    *[!0-9]*) echo "error: étiquette « $CI_TAG » : attendu build-<numéro>, par exemple build-215."; exit 1 ;;
  esac
  assigned="${CI_BUILD_NUMBER:-}"
  if [ "$assigned" != "$wanted" ]; then
    echo "error: l'étiquette $CI_TAG annonce la build $wanted, mais Xcode Cloud a attribué le numéro ${assigned:-inconnu} à ce run."
    case "$assigned" in
      ''|*[!0-9]*) behind=1 ;;
      *) [ "$assigned" -lt "$wanted" ] && behind=1 || behind=0 ;;
    esac
    if [ "$behind" = 1 ]; then
      echo "       Régler le prochain numéro de build à $wanted dans App Store Connect"
      echo "       (Xcode Cloud > Réglages > Numéro de build), puis reposer l'étiquette $CI_TAG."
    else
      echo "       Chaque run consomme un numéro : poser l'étiquette build-$(( assigned + 1 )) pour le prochain."
    fi
    exit 1
  fi
  project="${CI_PRIMARY_REPOSITORY_PATH:-$(pwd)}/SignalQuest.xcodeproj/project.pbxproj"
  versions="$(grep -o 'CURRENT_PROJECT_VERSION = [0-9]*' "$project" | sed 's/.* = //' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  if [ "$versions" != "$wanted" ]; then
    echo "warning: le projet porte le numéro $versions ; Xcode Cloud enverra $wanted. Aligner project.yml au prochain commit de version."
  fi
  echo "Étiquette $CI_TAG : Xcode Cloud enverra la build $wanted."
fi
