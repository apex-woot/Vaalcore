#!/bin/bash
# Builds the page in renderer/ and the host, and puts them in host/dist/: an app on a Mac, a folder elsewhere.
# On a Mac, SIGN_IDENTITY picks a certificate. The default is the first one for code signing, or an ad hoc signature.
set -euo pipefail
cd "$(dirname "$0")"

(
  cd ../renderer
  [ -d node_modules ] || npm ci
  npm run make-index-files
  npm run build
)
cargo build --release

rm -rf dist
mkdir dist
if [ "$(uname)" != Darwin ]; then
  mkdir dist/Vaalcore
  cp target/release/vaalcore* dist/Vaalcore/
  rm -f dist/Vaalcore/*.d dist/Vaalcore/*.pdb
  cp -r ../renderer/dist dist/Vaalcore/page
  find dist/Vaalcore/page -name '*.map' -delete
  cp -r ../LICENSE* dist/Vaalcore/
  exit
fi

app=dist/Vaalcore.app
version=$(awk -F '"' '/^version/ { print $2; exit }' Cargo.toml)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/release/vaalcore "$app/Contents/MacOS/Vaalcore"
cp -r ../main/build/icons/icon.icns ../LICENSE* "$app/Contents/Resources/"
rsync -a --exclude '*.map' ../renderer/dist/ "$app/Contents/Resources/page/"
sed "s/VERSION/$version/" Info.plist > "$app/Contents/Info.plist"

# macOS ties the Accessibility permission to the certificate, and to the exact build for an ad hoc signature
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk 'NR == 1 && /[0-9A-F]{40}/ { print $2 }')}
codesign --force --options runtime --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built host/$app $version"
