#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Esta validação requer um Mac com Xcode completo.' >&2
  exit 2
fi
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --sdk iphoneos --show-sdk-version; then
  echo 'Abra o Xcode e conclua a configuração da plataforma iOS.' >&2
  exit 1
fi
xcodebuild -version
PROJECT=ios/Nota.xcodeproj
PLIST=ios/Nota/Info.plist
if [[ -f "$PLIST" ]]; then plutil -lint "$PLIST"; fi
plutil -lint "$PROJECT/project.pbxproj"
ARGS=(-project "$PROJECT" -scheme Nota -configuration Debug -derivedDataPath "$PWD/.build/DerivedData")
xcodebuild "${ARGS[@]}" -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
DEVICE="${NOTA_SIMULATOR_ID:-$(xcrun simctl list devices available --json | python3 -c '
import json,sys,re
devices=json.load(sys.stdin)["devices"]
versions=[]
for k,items in devices.items():
    match=re.search(r"\.iOS-(\d+)(?:-(\d+))?",k)
    if not match or int(match[1])<26: continue
    for d in items:
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            versions.append((d.get("state")=="Booted",int(match[1]),int(match[2] or 0),d["name"],d["udid"]))
if versions: print(max(versions)[-1])
')}"
if [[ -z "$DEVICE" ]]; then
  echo 'Build concluído. Para os testes, instale um simulador de iPhone com iOS 26+ no Xcode.' >&2
  exit 3
fi
xcodebuild "${ARGS[@]}" -destination "platform=iOS Simulator,id=$DEVICE" CODE_SIGNING_ALLOWED=NO test
echo 'Build e testes do simulador concluídos. Valide microfone, voz e revisão em um iPhone físico.'
if [[ "${1:-}" == "--abrir" ]]; then
  APP="$PWD/.build/DerivedData/Build/Products/Debug-iphonesimulator/Nota.app"
  if [[ ! -d "$APP" ]]; then
    echo 'Build concluído, mas o produto não está no caminho padrão. Use Run no Xcode.' >&2
    exit 4
  fi
  ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
  xcrun simctl bootstatus "$DEVICE" -b
  xcrun simctl install "$DEVICE" "$APP"
  xcrun simctl launch "$DEVICE" "$ID"
  DEVELOPER_PATH="${DEVELOPER_DIR:-$(xcode-select -p)}"
  if [[ -d "$DEVELOPER_PATH/Applications/Simulator.app" ]]; then
    open -a "$DEVELOPER_PATH/Applications/Simulator.app" --args -CurrentDeviceUDID "$DEVICE"
  elif [[ -d "$DEVELOPER_PATH/../Applications/Simulator.app" ]]; then
    open -a "$DEVELOPER_PATH/../Applications/Simulator.app" --args -CurrentDeviceUDID "$DEVICE"
  elif [[ -d "$DEVELOPER_PATH/../Applications/DeviceHub.app" ]]; then
    open -a "$DEVELOPER_PATH/../Applications/DeviceHub.app"
  else
    echo 'App iniciado no simulador. Abra o destino pelo Xcode para visualizar a tela.' >&2
  fi
fi
