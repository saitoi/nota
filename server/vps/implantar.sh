#!/usr/bin/env bash
# Atualiza o Nota no VPS: copia o servidor, reconstrói e reinicia o contêiner.
# Uso: bash server/vps/implantar.sh [host-ssh]   (padrão: NOTA_VPS de local.env)
# A primeira instalação (Caddy e timer de backup) está descrita em server/vps/README.md.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$here/../../local.env" ]; then . "$here/../../local.env"; fi
host="${1:-${NOTA_VPS:?Informe o host SSH ou defina NOTA_VPS em local.env}}"
ssh "$host" 'mkdir -p /opt/nota && install -d -o 10001 -g 10001 -m 700 /var/lib/nota'
scp -q "$here/../Dockerfile" "$here/../nota_server.py" "$here/../requirements.txt" "$here/../.dockerignore" \
    "$here/compose.yaml" "$here/nota-backup.service" "$here/nota-backup.timer" "$host:/opt/nota/"
ssh "$host" 'cd /opt/nota && docker compose build -q && docker compose up -d && sleep 3 && docker compose ps --format "{{.Name}} {{.Status}}"'
