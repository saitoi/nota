#!/usr/bin/env bash
# Teste de ponta a ponta: servidor local + CLI + código de sincronização do iOS no simulador.
# Usa apenas dados temporários; não toca no banco pessoal nem no VPS.
set -euo pipefail
cd "$(dirname "$0")/.."
RAIZ="$(mktemp -d "${TMPDIR:-/tmp}/nota-sync.XXXXXX")"
PORTA="${NOTA_PORTA_TESTE:-8799}"
URL="http://127.0.0.1:$PORTA"
SERVIDOR_PID=""
limpar() { [[ -n "$SERVIDOR_PID" ]] && kill "$SERVIDOR_PID" 2>/dev/null || true; rm -rf "$RAIZ"; }
trap limpar EXIT

python3 server/nota_server.py --data "$RAIZ/servidor" issue mac >| "$RAIZ/token-mac"
python3 server/nota_server.py --data "$RAIZ/servidor" issue iphone >| "$RAIZ/token-iphone"
python3 server/nota_server.py --data "$RAIZ/servidor" serve --port "$PORTA" > "$RAIZ/servidor.log" 2>&1 &
SERVIDOR_PID=$!
for _ in $(seq 1 50); do curl -fs "$URL/healthz" >/dev/null 2>&1 && break; sleep 0.2; done

TOKEN_MAC="$(grep -Eo '[A-Za-z0-9_-]{20,}' "$RAIZ/token-mac" | tail -1)"
TOKEN_IPHONE="$(grep -Eo '[A-Za-z0-9_-]{20,}' "$RAIZ/token-iphone" | tail -1)"
cli() { NOTA_HOME="$RAIZ/mac" NOTA_URL="$URL" NOTA_TOKEN="$TOKEN_MAC" NOTA_AUTO_SYNC=0 \
        python3 -B desktop/nota.py "$@"; }

printf '%s' 'Criada na CLI para o teste de sincronização.' | cli new --title 'Da CLI' > /dev/null
cli sync > /dev/null
echo "1/3 CLI criou e enviou a nota."

DESTINO="${NOTA_SIMULATOR_ID:-}"
[[ -n "$DESTINO" ]] || DESTINO="$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1)"
TEST_RUNNER_NOTA_SYNC_URL="$URL" TEST_RUNNER_NOTA_SYNC_TOKEN="$TOKEN_IPHONE" \
  xcodebuild test -project ios/Nota.xcodeproj -scheme Nota -derivedDataPath .build/DerivedData \
  -destination "id=$DESTINO" -only-testing:NotaTests/NotaTests/testLiveSyncWithLocalServer \
  > "$RAIZ/ios.log" 2>&1 || { grep -E 'error|failed|XCTAssert' "$RAIZ/ios.log" | head -20; exit 1; }
grep -q "skipped" "$RAIZ/ios.log" && grep -q "testLiveSyncWithLocalServer.*skipped" "$RAIZ/ios.log" \
  && { echo "O teste iOS foi ignorado: variáveis não chegaram ao simulador." >&2; exit 1; }
echo "2/3 iOS sincronizou, resolveu conflito, excluiu e reenviou sem duplicar."

cli sync > /dev/null
python3 - "$(cli --json list)" "$(cli --json list --trash)" <<'PY'
import json, sys
ativas, lixeira = json.loads(sys.argv[1]), json.loads(sys.argv[2])
da_cli = [n for n in ativas if n["displayTitle"] == "Da CLI"]
assert len(da_cli) == 1, ativas
assert any(n["displayTitle"] == "Do iPhone" for n in lixeira), lixeira
assert not any(n["displayTitle"] == "Do iPhone" for n in ativas), ativas
PY
CORPO="$(cli show "$(cli --json list | python3 -c 'import json,sys; print([n["id"] for n in json.load(sys.stdin) if n["displayTitle"]=="Da CLI"][0])')")"
for trecho in "Editada no iPhone." "Editada no segundo aparelho." "Última linha."; do
  grep -qF "$trecho" <<<"$CORPO" || { echo "A CLI não recebeu: $trecho" >&2; exit 1; }
done
echo "3/3 CLI recebeu edições, combinação e exclusão do iPhone."
echo "Sincronização de ponta a ponta aprovada."
