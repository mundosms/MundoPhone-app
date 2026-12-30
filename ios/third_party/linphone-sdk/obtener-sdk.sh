#!/bin/bash
# Deja nuestro linphone-sdk para iOS (paquete Swift «linphonesw» con sus xcframeworks) en third_party/linphone-sdk-swift-ios,
# que es el paquete local al que apunta LinphoneApp.xcodeproj. Sin él, Xcode no resuelve linphonesw y la app no compila.
#
# Uso: obtener-sdk.sh [<caché>]
#   La versión y la suma salen de SHA256SUMS (una sola línea, linphone-sdk-swift-ios-<versión>.zip). El zip se busca en
#   <caché> (por defecto SDK_CACHE o ~/.cache/mundophone-sdk-ios); si no está o su suma no cuadra, se baja de la release
#   «sdk-<versión>» de GITHUB_REPOSITORY (el CI lo pone) o, si no está, de mundosms/MundoPhone-app, que es público. Si hay
#   GH_TOKEN o GITHUB_TOKEN se usa (nunca se imprime), y hace falta para un repositorio privado.
#
# Falla cerrado: si la suma no cuadra o no se puede bajar, sale con error y NO deja paquete, así que la app no se compila
# (con el SDK oficial de Belledonne en su lugar se compilaría «bien» sin nuestros parches).
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
DEST=$(cd "$DIR/.." && pwd)/linphone-sdk-swift-ios
CACHE=${1:-${SDK_CACHE:-$HOME/.cache/mundophone-sdk-ios}}
REPO=${GITHUB_REPOSITORY:-mundosms/MundoPhone-app}
TOKEN=${GH_TOKEN:-${GITHUB_TOKEN:-}}
AUTH=()
[ -z "$TOKEN" ] || AUTH=(-H "Authorization: Bearer $TOKEN")

# sha256 de un fichero, en Linux y en macOS
suma() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{ print $1 }'; }

LINEA=$(grep -E '^[0-9a-f]{64}  linphone-sdk-swift-ios-[^ ]+\.zip$' "$DIR/SHA256SUMS" || true)
[ "$(printf '%s\n' "$LINEA" | grep -c .)" = 1 ] || { echo "SHA256SUMS debe tener UNA línea linphone-sdk-swift-ios-<versión>.zip" >&2; exit 2; }
EXPECTED=${LINEA%%  *}
ASSET=${LINEA#*  }
VERSION=${ASSET#linphone-sdk-swift-ios-}
VERSION=${VERSION%.zip}
mkdir -p "$CACHE"
ZIP="$CACHE/$ASSET"

if [ -f "$ZIP" ] && [ "$(suma "$ZIP")" = "$EXPECTED" ]; then
  echo "$ASSET en la caché y comprobado"
else
  release=$(curl -fsSL "${AUTH[@]}" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO/releases/tags/sdk-$VERSION") ||
    { echo "No se puede leer la release sdk-$VERSION de $REPO" >&2; exit 2; }
  asset_id=$(printf '%s' "$release" | tr -d '\n ' | sed 's/{"url"/\
{"url"/g' | grep "\"name\":\"$ASSET\"" | sed -n 's/^{"url":"[^"]*","id":\([0-9]*\),.*/\1/p' | head -1)
  [ -n "$asset_id" ] || { echo "La release sdk-$VERSION no tiene $ASSET" >&2; exit 2; }
  curl -fsSL "${AUTH[@]}" -H "Accept: application/octet-stream" \
    "https://api.github.com/repos/$REPO/releases/assets/$asset_id" -o "$ZIP.part"
  mv "$ZIP.part" "$ZIP"
  [ "$(suma "$ZIP")" = "$EXPECTED" ] || { echo "sha256 de $ASSET no cuadra" >&2; rm -f "$ZIP"; exit 3; }
  echo "$ASSET descargado; sha256 comprobado"
fi

# Se descomprime aparte y se cambia de sitio al final: si algo falla a medias no queda un paquete incompleto
TMP=$(mktemp -d "$DIR/../.linphone-sdk-swift-ios.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
unzip -q "$ZIP" -d "$TMP"
[ "$(cat "$TMP/linphone-sdk-swift-ios/VERSION")" = "$VERSION" ] || { echo "El paquete no es la versión $VERSION" >&2; exit 3; }
test -f "$TMP/linphone-sdk-swift-ios/Package.swift"
if command -v xcrun > /dev/null; then "$DIR/comprueba-ios-minimo.sh" "$TMP/linphone-sdk-swift-ios" 15.0; fi
rm -rf "$DEST"
mv "$TMP/linphone-sdk-swift-ios" "$DEST"
echo "linphone-sdk $VERSION listo en $DEST"
