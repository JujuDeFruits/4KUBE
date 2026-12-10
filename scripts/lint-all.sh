#!/usr/bin/env bash
# Verifie tous les charts composants de charts/ (sauf la library et les dossiers _*) :
#   0. appVersion (Chart.yaml) = image.tag (values.yaml)
#   1. helm dependency update
#   2. helm lint --strict
#   3. helm template
#   4. helm template | kubectl apply --server-side --dry-run=server -n $NAMESPACE
#      (sautee avec un avertissement si aucun cluster n'est joignable ou si le namespace n'existe pas)
# S'arrete a la premiere erreur en affichant le chart fautif.
#
# Usage   : scripts/lint-all.sh [dossier_des_charts]
# Options : NAMESPACE=fleetman (defaut)   KUBE_CONTEXT=<contexte kubectl> (defaut : contexte courant)
set -Eeuo pipefail

racine="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
charts_dir="${1:-$racine/charts}"
namespace="${NAMESPACE:-fleetman}"
contexte="${KUBE_CONTEXT:-}"
chart_courant=""

# Message affiche une seule fois (set -E propage aussi le piege dans les $(...))
trap 'if [ "$BASH_SUBSHELL" -eq 0 ]; then echo "ECHEC sur le chart : ${chart_courant:-aucun (preparation)}" >&2; fi' ERR

# kubectl avec le contexte choisi (ou le contexte courant)
kube() {
  if [ -n "$contexte" ]; then kubectl --context "$contexte" "$@"; else kubectl "$@"; fi
}

# Lance une commande en masquant sa sortie, sauf en cas d'erreur
lancer() {
  local sortie
  if ! sortie="$("$@" 2>&1)"; then
    echo "$sortie" >&2
    return 1
  fi
}

# appVersion (Chart.yaml) doit valoir image.tag (values.yaml) : on change les deux ensemble
verifier_version() {
  local dir="$1" app tag
  app="$(sed -n 's/^appVersion:[[:space:]]*//p' "$dir/Chart.yaml" | sed 's/#.*//' | tr -d "\"' \r")"
  tag="$(sed -n 's/^[[:space:]][[:space:]]*tag:[[:space:]]*//p' "$dir/values.yaml" | head -n 1 | sed 's/#.*//' | tr -d "\"' \r")"
  if [ -z "$app" ]; then
    echo "appVersion absent de Chart.yaml (doit valoir image.tag = ${tag:-?})" >&2
    return 1
  fi
  if [ "$app" != "$tag" ]; then
    echo "appVersion ($app) different de image.tag ($tag) : changer les deux ensemble" >&2
    return 1
  fi
}

for outil in helm kubectl; do
  if ! command -v "$outil" >/dev/null 2>&1; then
    echo "ERREUR : $outil introuvable dans le PATH" >&2
    exit 1
  fi
done
if [ ! -d "$charts_dir" ]; then
  echo "ERREUR : dossier de charts introuvable : $charts_dir" >&2
  exit 1
fi

# Cluster joignable et namespace present ? Sinon, pas de validation serveur.
valider=1
# MSYS_NO_PATHCONV=1 : sinon Git Bash (Windows) transforme /readyz en C:/Program Files/Git/readyz
if ! (export MSYS_NO_PATHCONV=1; kube get --raw /readyz --request-timeout=5s >/dev/null 2>&1); then
  echo "AVERTISSEMENT : aucun cluster joignable (contexte : ${contexte:-courant}), validation --dry-run=server SAUTEE" >&2
  valider=0
elif ! kube get namespace "$namespace" --request-timeout=5s >/dev/null 2>&1; then
  echo "AVERTISSEMENT : namespace $namespace absent du cluster, validation --dry-run=server SAUTEE" >&2
  valider=0
else
  echo "Validation serveur : contexte ${contexte:-$(kubectl config current-context)}, namespace $namespace"
fi

nb=0
for dir in "$charts_dir"/*/; do
  [ -d "$dir" ] || continue
  dir="${dir%/}"
  nom="$(basename "$dir")"
  case "$nom" in
    fleetman-lib|_*) echo "-- $nom : ignore (library ou modele)"; continue ;;
  esac
  if [ ! -f "$dir/Chart.yaml" ]; then
    echo "-- $nom : pas de Chart.yaml, ignore"
    continue
  fi

  chart_courant="$nom"
  echo "== $nom"
  echo "   0/4 appVersion = image.tag"
  verifier_version "$dir"
  echo "   1/4 helm dependency update"
  lancer helm dependency update "$dir"
  echo "   2/4 helm lint --strict"
  lancer helm lint --strict "$dir"
  echo "   3/4 helm template"
  rendu="$(helm template "$nom" "$dir" --namespace "$namespace")"
  if [ "$valider" -eq 1 ]; then
    echo "   4/4 kubectl apply --server-side --dry-run=server -n $namespace"
    sortie="$(printf '%s\n' "$rendu" | kube apply --server-side --dry-run=server -n "$namespace" -f - 2>&1)" || { echo "$sortie" >&2; false; }
    # kubectl ne fait qu'avertir pour PodSecurity : on en fait une erreur
    if printf '%s\n' "$sortie" | grep -q 'would violate PodSecurity'; then
      echo "$sortie" >&2
      false
    fi
  else
    echo "   4/4 validation serveur sautee"
  fi
  nb=$((nb + 1))
done

chart_courant=""
if [ "$nb" -eq 0 ]; then
  echo "AVERTISSEMENT : aucun chart composant trouve dans $charts_dir" >&2
fi
if [ "$valider" -eq 1 ]; then
  echo "OK : $nb chart(s) valide(s)"
else
  echo "OK : $nb chart(s) valide(s), SANS validation serveur"
fi
