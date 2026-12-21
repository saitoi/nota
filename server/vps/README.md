# Nota no VPS (meu-vps)

Produção em `https://notas.example.com`. O VPS já tem um Caddy no host com outros sites, então o Nota não usa o `compose.yaml` da pasta `server` (que traria um segundo Caddy). O Nota segue o padrão do Vaultwarden.

| Peça | Onde |
| --- | --- |
| Contêiner `nota` (rede do host, só em `127.0.0.1:8787`) | `/opt/nota/compose.yaml` |
| Dados: SQLite, espelho Markdown e backups | `/var/lib/nota` (UID 10001, modo 700) |
| Site HTTPS | bloco `notas.example.com` no fim de `/etc/caddy/Caddyfile` (backup em `Caddyfile.before-nota-*`) |
| Backup diário 03:40 UTC, 30 dias | `nota-backup.timer` → `/var/lib/nota/backups` |
| DNS | registro A `notas` → 203.0.113.10 no registro.br |

## Atualizar o servidor

```sh
bash server/vps/implantar.sh
```

## Aparelhos

```sh
ssh meu-vps 'docker exec nota python /app/nota_server.py devices'
ssh meu-vps 'docker exec nota python /app/nota_server.py revoke iphone'
```

Para emitir um token e levá-lo ao iPhone sem exibi-lo, copie-o para a área de transferência universal, cole em Ajustes › Sincronizar com o VPS e depois limpe a área de transferência:

```sh
ssh meu-vps 'docker exec nota python /app/nota_server.py issue iphone' | pbcopy
pbcopy < /dev/null
```

No Mac, o token vai direto para as Chaves:

```sh
ssh meu-vps 'docker exec nota python /app/nota_server.py issue mac-mini' | nota config --url https://notas.example.com --token-stdin
```

## Primeira instalação (já feita em 21/12/2026)

1. `bash server/vps/implantar.sh`
2. Copiar `/etc/caddy/Caddyfile` para `Caddyfile.before-nota-<data>`, acrescentar `Caddyfile.site`, rodar `caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` e depois `systemctl reload caddy`.
3. Copiar `nota-backup.service` e `nota-backup.timer` para `/etc/systemd/system`, depois `systemctl daemon-reload` e `systemctl enable --now nota-backup.timer`.
