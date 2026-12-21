#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DESTINATION="$HOME/.local/share/nota-models"
mkdir -p "$DESTINATION"
xcrun swiftc -parse-as-library -O macos/Resumo.swift -o "$DESTINATION/nota-summary"
echo 'Motor de resumo local preparado. A disponibilidade depende do Apple Intelligence neste Mac.'
