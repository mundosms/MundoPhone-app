#!/bin/bash
# Herramientas para compilar linphone-sdk para iOS en un Mac, sin sudo ni Homebrew, todas en versión fija, en <dir>
# (por defecto ~/sdk-tools). Además hace falta Xcode (el de las versiones de la app) y perl/git del sistema.
#   - venv: cmake, ninja, pystache y six (los pide el preset ios-sdk) y meson (para AV1);
#   - doxygen 1.12.0 (lo pide el envoltorio de Swift: lo genera a partir de la documentación XML);
#   - yasm 1.3.0 compilado de fuentes, con su sha256 (lo pide ENABLE_VPX).
# Uso: prepara-mac.sh [<dir>]
set -euo pipefail
T=${1:-$HOME/sdk-tools}
mkdir -p "$T/bin" "$T/src"

[ -x "$T/venv/bin/python" ] || /usr/bin/python3 -m venv "$T/venv"
"$T/venv/bin/pip" install -q --disable-pip-version-check cmake==3.31.6 ninja==1.11.1.4 pystache==0.6.8 six==1.17.0 meson==1.6.1

if [ ! -x "$T/bin/doxygen" ]; then
  curl -fsSL -o "$T/src/doxygen.dmg" https://www.doxygen.nl/files/Doxygen-1.12.0.dmg
  mkdir -p "$T/mnt"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$T/mnt" "$T/src/doxygen.dmg"
  cp "$T/mnt/Doxygen.app/Contents/Resources/doxygen" "$T/bin/doxygen"
  hdiutil detach -quiet "$T/mnt"
  rm -f "$T/src/doxygen.dmg"
fi

if [ ! -x "$T/bin/yasm" ]; then
  cd "$T/src"
  curl -fsSL -o yasm-1.3.0.tar.gz https://www.tortall.net/projects/yasm/releases/yasm-1.3.0.tar.gz
  echo "3dce6601b495f5b3d45b59f7d2492a340ee7e84b5beca17e48f862502bd5603f  yasm-1.3.0.tar.gz" | shasum -a 256 -c -
  rm -rf yasm-1.3.0 && tar xzf yasm-1.3.0.tar.gz && cd yasm-1.3.0
  # El código de 2014 no compila con los avisos que el clang actual trata como error
  CFLAGS="-O2 -Wno-implicit-function-declaration -Wno-int-conversion" ./configure --prefix="$T" --disable-nls > ../yasm-configure.log 2>&1
  make -j8 > ../yasm-make.log 2>&1
  make install > ../yasm-install.log 2>&1
fi

"$T/venv/bin/cmake" --version | head -1
echo "ninja $("$T/venv/bin/ninja" --version)"
"$T/venv/bin/meson" --version
"$T/bin/doxygen" --version
"$T/bin/yasm" --version | head -1
