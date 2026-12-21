#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="${1:?Informe a pasta do código oficial llama.cpp}"
SOURCE="$(cd "$SOURCE" && pwd)"
BUILD="${NOTA_LLAMA_BUILD:-$PWD/.build/llama}"
DESTINATION="$HOME/.local/share/nota-models"
cmake -S "$SOURCE" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_OPENSSL=OFF \
  -DGGML_METAL_EMBED_LIBRARY=ON
cmake --build "$BUILD" --target llama-completion --config Release -j 4
mkdir -p "$DESTINATION"
STAGING="$(mktemp -d "$DESTINATION/.llama.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
cp "$BUILD/bin/llama-completion" "$STAGING/llama-completion"
chmod 755 "$STAGING/llama-completion"
cp "$SOURCE/LICENSE" "$DESTINATION/llama-LICENSE"
mv "$STAGING/llama-completion" "$DESTINATION/llama-completion"
echo "Motor local instalado em $DESTINATION/llama-completion. Informe um modelo Qwen3 GGUF local."
