#!/bin/bash
# Agenda ios/tools/renovar.sh todos os dias às 12h (e ao acordar, se o Mac estava dormindo).
# Para remover: launchctl bootout gui/$UID ~/Library/LaunchAgents/pessoal.nota.renovar.plist
#               e apague o arquivo .plist.
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")" && pwd)/renovar.sh"
PLIST="$HOME/Library/LaunchAgents/pessoal.nota.renovar.plist"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>pessoal.nota.renovar</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$SCRIPT</string></array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/nota-renovar.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/nota-renovar.log</string>
  <key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Renovação diária agendada. Registro em ~/Library/Logs/nota-renovar.log"
