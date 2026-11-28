#!/bin/bash
# Compila la app de barra de menú y arma Grabador.app (no hace falta Xcode).
#
#   scripts/crear-app.sh                 # deja la app en ~/Applications/Grabador.app
#   DESTINO=/Applications scripts/crear-app.sh
#   IDENTIDAD="Grabador Dev" scripts/crear-app.sh   # firma con un certificado propio (ver README)
#
# Sin IDENTIDAD se firma "ad hoc": funciona, pero macOS vuelve a pedir los permisos
# cada vez que recompilas, porque la firma cambia con cada compilación.
set -euo pipefail

cd "$(dirname "$0")/.."
DESTINO="${DESTINO:-$HOME/Applications}"
IDENTIDAD="${IDENTIDAD:--}"
APP="$DESTINO/Grabador.app"

echo "▶ Compilando (release)…"
swift build -c release --product GrabadorApp
BINARIO="$(swift build -c release --show-bin-path)/GrabadorApp"

echo "▶ Armando $APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BINARIO" "$APP/Contents/MacOS/Grabador"
cp App/Info.plist "$APP/Contents/Info.plist"

echo "▶ Firmando (identidad: $IDENTIDAD)"
codesign --force --sign "$IDENTIDAD" "$APP"
codesign --verify "$APP"

echo "■ Listo. Ábrela con:  open \"$APP\""
