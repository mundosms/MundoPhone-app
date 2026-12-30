#!/bin/bash
# Falla si algún binario del paquete Swift exige un iOS más nuevo que el que admite la app.
# El iOS mínimo de cada binario. La 5.5.48-mundosms.1 salió con el macOS del Mac que la compiló (26.7): la app decía iOS 15,
# pero enlazaba con funciones de libc++ de iOS 18.4 y en los iPhone anteriores se cerraba al abrirla, sin dejar informe.
#
# Uso: comprueba-ios-minimo.sh <paquete o .app> <iOS mínimo de la app>    (solo en macOS: usa vtool)
set -euo pipefail
P=${1:?paquete}
MAX=${2:?iOS mínimo}
# En el paquete Swift cada framework va en un .xcframework.zip
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
while IFS= read -r z; do unzip -q "$z" -d "$TMP"; done < <(find "$P" -type f -name '*.xcframework.zip')
n=0
mal=0
while IFS= read -r f; do
  file -b "$f" | grep -q Mach-O || continue
  n=$((n + 1))
  for v in $(xcrun vtool -show-build "$f" | awk '/minos/ { print $2 }' | sort -u); do
    if [ "$(printf '%s\n%s\n' "$v" "$MAX" | sort -V | tail -1)" != "$MAX" ]; then
      echo "$f exige iOS $v y la app admite $MAX" >&2
      mal=1
    fi
  done
done < <(find "$P" "$TMP" -type f -path '*.framework/*' ! -name '*.*')
[ "$n" -gt 0 ] || { echo "Sin binarios en $P" >&2; exit 4; }
[ "$mal" = 0 ] || exit 4
echo "$n binarios, todos para iOS $MAX o anterior"
