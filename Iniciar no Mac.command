#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Execute este iniciador no macOS. Para a CLI, use python3 instalar_cli.py.' >&2
  exit 2
fi
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
XCODE=""
if [[ -n "${DEVELOPER_DIR:-}" && -d "$DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]]; then
  XCODE="$DEVELOPER_DIR"
elif [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  XCODE=/Applications/Xcode.app/Contents/Developer
elif selected="$(xcode-select -p 2>/dev/null)" && [[ -d "$selected/Platforms/iPhoneOS.platform" ]]; then
  XCODE="$selected"
fi
if [[ -n "$XCODE" ]]; then
  export DEVELOPER_DIR="$XCODE"
  open "$ROOT/ios/Nota.xcodeproj" || echo 'Abra ios/Nota.xcodeproj no Xcode.'
else
  echo 'Xcode completo não encontrado. Instale pela App Store, abra o Xcode e conclua as etapas da Apple.'
  open 'https://apps.apple.com/app/xcode/id497799835' || true
fi
if command -v python3 >/dev/null && { [[ -n "$XCODE" ]] || [[ "$(command -v python3)" != /usr/bin/python3 ]]; }; then
  if python3 instalar_cli.py; then
    "$HOME/.local/bin/nota" --help || true
  else
    echo 'Confira a mensagem da CLI acima. É possível refazer a instalação sem apagar notas.'
  fi
else
  echo 'Conclua a instalação do Xcode ou do Python 3.9+ e abra este iniciador de novo.'
fi
PROMPT="$(cat "$ROOT/docs/Retomar-no-Mac.md" && printf '\n\n' && cat "$ROOT/docs/Prompt-Codex-Nota.md")"
CODEX_BIN="$(command -v codex || true)"
if [[ -z "$CODEX_BIN" ]]; then
  for path in /Applications/Codex.app/Contents/Resources/codex /Applications/ChatGPT.app/Contents/Resources/codex "$HOME/Applications/Codex.app/Contents/Resources/codex"; do
    if [[ -x "$path" ]]; then CODEX_BIN="$path"; break; fi
  done
fi
if [[ -n "$CODEX_BIN" ]]; then
  echo 'Abrindo o projeto e o desenho com as preferências locais do Codex. Use /model para escolher o modelo e o esforço disponíveis.'
  if "$CODEX_BIN" -C "$ROOT" -i "$ROOT/docs/tela-inicial-ios.png" -- "$PROMPT"; then
    exit 0
  fi
  echo 'O Codex CLI não concluiu a sessão. Se o modelo foi recusado, use /model e reenvie a mensagem.'
fi
echo "Abra no Codex a pasta $ROOT. Selecione um modelo disponível e cole o texto de docs/Retomar-no-Mac.md."
open -R "$ROOT/docs/Retomar-no-Mac.md" || true
open -a "Codex" 2>/dev/null || open -a "ChatGPT" 2>/dev/null || true
if [[ -n "$XCODE" ]]; then
  echo 'Tentando validar a versão atual no Xcode...'
  bash macos/validar.sh --abrir
fi
