#!/bin/bash
# Compila linphone-sdk para iOS (dispositivo arm64 + simulador arm64) con los parches ya aplicados, y deja el paquete
# Swift en <compilación>/linphone-sdk-swift-ios y, comprimido, en <compilación>/linphone-sdk-swift-ios-<versión>.zip,
# que es lo que se publica en la release «sdk-<versión>» y lo que baja obtener-sdk.sh.
#
# Uso: SDK_VERSION=<base>-mundosms.<n> compila-sdk-ios.sh <fuentes> [<compilación>] [<herramientas>]
#   <fuentes>       clon de linphone-sdk con submódulos y con los parches aplicados (README.md)
#   <compilación>   por defecto <fuentes>/build-ios. Tiene que estar DENTRO de <fuentes>: el generador del envoltorio de
#                   Swift (genwrapper.py) hace «git describe» en la carpeta de compilación y fuera del repositorio falla.
#   <herramientas>  las de prepara-mac.sh (por defecto ~/sdk-tools)
# Mismas opciones que el trabajo ios-ninja-spm del CI de Belledonne (preset ios-sdk, RelWithDebInfo), salvo las
# arquitecturas: aquí no se compila el simulador x86_64.
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
S=$(cd "${1:?fuentes}" && pwd)
B=${2:-$S/build-ios}
T=${3:-$HOME/sdk-tools}
V=${SDK_VERSION:?SDK_VERSION=<base>-mundosms.<n>}
case "$B" in "$S"/*) ;; *) echo "La carpeta de compilación tiene que estar dentro de $S" >&2; exit 2 ;; esac
export PATH=$T/venv/bin:$T/bin:/usr/bin:/bin:/usr/sbin:/sbin

MIN_IOS=15.0  # el IPHONEOS_DEPLOYMENT_TARGET de LinphoneApp.xcodeproj

cd "$S"
git submodule update --init --recursive --jobs 6
git describe --tags
cmake --preset=ios-sdk -G Ninja -B "$B" -DCMAKE_BUILD_TYPE=RelWithDebInfo -DLINPHONESDK_IOS_ARCHS=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" -DLINPHONESDK_IOS_PLATFORM=Both -DLINPHONESDK_VERSION="$V" -DPython3_EXECUTABLE="$T/venv/bin/python"
nice -n 10 cmake --build "$B"

[ "$(cat "$B/linphone-sdk-swift-ios/VERSION")" = "$V" ] || { echo "El paquete no dice la versión $V" >&2; exit 3; }
"$DIR/comprueba-ios-minimo.sh" "$B/linphone-sdk-swift-ios" "$MIN_IOS"
ZIP=$B/linphone-sdk-swift-ios-$V.zip
rm -f "$ZIP"
(cd "$B" && zip -qr -X "$ZIP" linphone-sdk-swift-ios)
shasum -a 256 "$ZIP" | sed "s|  .*/|  |"
