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
  mkdir dist/Kalandra
  cp target/release/kalandra* dist/Kalandra/
  rm -f dist/Kalandra/*.d dist/Kalandra/*.pdb
  cp -r ../renderer/dist dist/Kalandra/page
  find dist/Kalandra/page -name '*.map' -delete
  cp -r ../LICENSE* dist/Kalandra/
  exit
fi

app=dist/Kalandra.app
version=$(awk -F '"' '/^version/ { print $2; exit }' Cargo.toml)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/release/kalandra "$app/Contents/MacOS/Kalandra"
cp -r ../main/build/icons/icon.icns ../LICENSE* "$app/Contents/Resources/"
rsync -a --exclude '*.map' ../renderer/dist/ "$app/Contents/Resources/page/"
sed "s/VERSION/$version/" Info.plist > "$app/Contents/Info.plist"

# macOS ties the Accessibility permission to the certificate, and to the exact build for an ad hoc signature
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk 'NR == 1 && /[0-9A-F]{40}/ { print $2 }')}
codesign --force --options runtime --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built host/$app $version"
