#!/bin/bash
# Copia suas gravações do servidor e as prepara para o ModelLabTests (conjunto "minhas-falas").
# Os originais e o mapa nota→fala ficam em ~/Library/Application Support/NotaBenchmark (só no Mac);
# os clipes de 16 kHz ficam em NotaTests/Fixtures/minhas-falas, que o git ignora.
# Um gabarito já revisado (referencias.json) é preservado; falas novas entram com texto vazio.
# Uso: bash ios/tools/preparar-minhas-falas.sh [host-ssh]   (padrão: NOTA_VPS de local.env)
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ -f "$HERE/../local.env" ]; then . "$HERE/../local.env"; fi
HOST="${1:-${NOTA_VPS:?Informe o host SSH ou defina NOTA_VPS em local.env}}"
FIXTURE="$HERE/NotaTests/Fixtures/minhas-falas"
PRIVATE="$HOME/Library/Application Support/NotaBenchmark"
mkdir -p -m 700 "$PRIVATE/originais" "$FIXTURE"
chmod 700 "$FIXTURE"
ssh "$HOST" 'cd /var/lib/nota/midia && find . -type f \( -name "*.m4a" -o -name "*.wav" -o -name "*.caf" \) -print0 | tar cf - --null -T -' \
    | tar xf - -C "$PRIVATE/originais"
python3 -I - "$PRIVATE" "$FIXTURE" <<'EOF'
import json, subprocess, sys
from pathlib import Path
private, fixture = Path(sys.argv[1]), Path(sys.argv[2])
mapa = private / "mapa.json"
mapping = json.loads(mapa.read_text()) if mapa.exists() else {}
known = set(mapping.values())
for path in sorted((private / "originais").rglob("*")):
    rel = "./" + str(path.relative_to(private / "originais"))
    if path.is_file() and rel not in known:
        mapping[f"fala-{len(mapping) + 1:02d}"] = rel
mapa.write_text(json.dumps(mapping, indent=1) + "\n")
refs_path = fixture / "referencias.json"
refs = json.loads(refs_path.read_text()) if refs_path.exists() else {}
for name, rel in mapping.items():
    clip = fixture / name / "parte-0001.caf"
    if not clip.exists():
        clip.parent.mkdir(exist_ok=True)
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16@16000", "-c", "1",
                        str(private / "originais" / rel), str(clip)], check=True)
    refs.setdefault(name, "")
refs_path.write_text(json.dumps(dict(sorted(refs.items())), ensure_ascii=False, indent=1) + "\n")
print(f"{len(mapping)} gravações; {sum(1 for v in refs.values() if not v)} sem gabarito.")
EOF
