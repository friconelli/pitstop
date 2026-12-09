#!/bin/bash
# Pubblica una versione: imposta il numero, compila, comprime l'app e crea la release su GitHub
# da cui l'app scarica gli aggiornamenti (allegato Pitstop.zip).
# Uso: Scripts/release.sh 1.1.0 "Novità"
set -euo pipefail

VERSION="${1:?Uso: Scripts/release.sh <versione> [note]}"
NOTES="${2:-Pitstop $VERSION}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -n "$(git status --porcelain)" ]]; then
    echo "Prima fai commit delle modifiche: la release viene taggata sul commit attuale." >&2
    exit 1
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Resources/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" Resources/Info.plist

Scripts/build_app.sh
rm -f .build/Pitstop.zip
ditto -c -k --keepParent .build/Pitstop.app .build/Pitstop.zip

git add Resources/Info.plist
git commit -m "Release $VERSION" || true
git tag "v$VERSION"
git push
git push origin "v$VERSION"
gh release create "v$VERSION" .build/Pitstop.zip --title "Pitstop $VERSION" --notes "$NOTES"
echo "==> Pubblicata v$VERSION"
