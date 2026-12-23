#!/bin/bash
# Renova a assinatura de desenvolvimento do Nota no iPhone.
# Com o time pessoal (Apple ID gratuito), o perfil vence em 7 dias e o app deixa de abrir.
# Este script reconstrói e reinstala o app quando faltam menos de RENOVAR_DIAS dias,
# pelo cabo ou pela rede (iPhone pareado na mesma Wi-Fi). A reinstalação preserva as notas.
#
# Uso: ios/tools/renovar.sh [--agora]
set -uo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# O aparelho e a equipe ficam em local.env, na raiz do projeto, fora do git. Veja local.env.example.
if [ -f "$ROOT/local.env" ]; then . "$ROOT/local.env"; fi
DEVICE="${NOTA_DEVICE:?Defina NOTA_DEVICE em local.env (xcrun devicectl list devices)}"
TEAM="${NOTA_TEAM:?Defina NOTA_TEAM em local.env}"
DAYS="${RENOVAR_DIAS:-3}"
STATE="$HOME/Library/Application Support/NotaRenovacao"
BUILD="$STATE/build"
APP="$BUILD/Build/Products/Release-iphoneos/Nota.app"
mkdir -p "$STATE"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
notify() {
  /usr/bin/osascript -e "display notification \"$1\" with title \"Nota\"" >/dev/null 2>&1 || true
}

expiry() {
  # Vencimento do perfil embutido no último app instalado, em segundos desde 1970.
  [ -f "$STATE/vence" ] && cat "$STATE/vence" || echo 0
}

remaining=$(( ( $(expiry) - $(date +%s) ) / 86400 ))
if [ "${1:-}" != "--agora" ] && [ "$remaining" -ge "$DAYS" ]; then
  log "Assinatura válida por mais $remaining dia(s). Nada a fazer."
  exit 0
fi

if ! xcrun devicectl device info details --device "$DEVICE" >/dev/null 2>&1; then
  log "iPhone fora de alcance. Faltam $remaining dia(s)."
  notify "Conecte o iPhone (cabo ou mesma Wi-Fi) para renovar o app. Vence em $remaining dia(s)."
  exit 1
fi

log "Construindo o Nota…"
if ! xcodebuild -project "$ROOT/ios/Nota.xcodeproj" -scheme Nota -configuration Release \
     -destination "id=$DEVICE" -derivedDataPath "$BUILD" DEVELOPMENT_TEAM="$TEAM" \
     -allowProvisioningUpdates build > "$STATE/ultimo-build.log" 2>&1; then
  log "Falha na construção. Veja $STATE/ultimo-build.log"
  notify "Não foi possível renovar o app: falha na construção. Abra o Xcode e confira a conta."
  exit 1
fi

log "Instalando no iPhone…"
if ! xcrun devicectl device install app --device "$DEVICE" "$APP" > "$STATE/ultima-instalacao.log" 2>&1; then
  log "Falha na instalação. Veja $STATE/ultima-instalacao.log"
  notify "Não foi possível instalar o app no iPhone. Desbloqueie o aparelho e tente de novo."
  exit 1
fi

date -j -u -f "%Y-%m-%dT%H:%M:%SZ" \
  "$(security cms -D -i "$APP/embedded.mobileprovision" | plutil -extract ExpirationDate raw -)" +%s > "$STATE/vence"
log "Renovado. Vence em $(( ( $(expiry) - $(date +%s) ) / 86400 )) dia(s)."
