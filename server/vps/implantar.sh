#!/usr/bin/env bash
# Atualiza o Nota no VPS: copia o servidor, reconstrói e reinicia o contêiner.
# Uso: bash server/vps/implantar.sh [host-ssh]   (padrão: meu-vps)
# A primeira instalação (Caddy e timer de backup) está descrita em server/vps/README.md.
set -euo pipefail
host="${1:-meu-vps}"
here="$(cd "$(dirname "$0")" && pwd)"
ssh "$host" 'mkdir -p /opt/nota && install -d -o 10001 -g 10001 -m 700 /var/lib/nota'
scp -q "$here/../Dockerfile" "$here/../nota_server.py" "$here/../requirements.txt" "$here/../.dockerignore" \
    "$here/compose.yaml" "$here/nota-backup.service" "$here/nota-backup.timer" "$host:/opt/nota/"
ssh "$host" 'cd /opt/nota && docker compose build -q && docker compose up -d && sleep 3 && docker compose ps --format "{{.Name}} {{.Status}}"'
