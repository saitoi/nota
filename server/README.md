# Serviço pessoal de sincronização

Cada aparelho recebe uma credencial própria, mas todos os aparelhos autorizados compartilham **as mesmas notas**. Use este serviço para uma pessoa. A API recebe o texto confirmado e metadados. O áudio, a transcrição bruta separada e as sugestões pendentes permanecem no telefone. O texto que você confirmar, inclusive a transcrição se escolher usá-la sem alterações, passa a integrar o histórico do servidor.

O serviço depende de Python 3.9+ com SQLite. O modo de desenvolvimento usa apenas a biblioteca padrão e escuta em loopback. Para o VPS, o contêiner adiciona Waitress e o Compose prepara HTTPS com Caddy. A URL remota deve ser uma origem HTTPS sem caminho extra.

## Teste no computador

Execute estes comandos dentro de `server`, sempre com o mesmo diretório de dados.

```sh
python3 nota_server.py --data ./data issue computador
python3 nota_server.py --data ./data issue simulador
python3 nota_server.py --data ./data serve
```

Cada emissão imprime um segredo uma única vez. Guarde-o de forma privada. Use `http://127.0.0.1:8787` apenas dentro do computador de teste. No iPhone físico, 127.0.0.1 aponta para o próprio telefone. Use a origem HTTPS do serviço. O endpoint público `GET /healthz` devolve um campo `ok`.

## Hospedagem no VPS

O exemplo supõe Docker Compose, domínio próprio com DNS apontando para o servidor, e portas 80 e 443 livres. Se já houver um proxy no VPS, adapte o serviço gateway antes de subir. Não exponha a porta interna 8787 à internet.

Dentro de `server`, copie o exemplo de configuração e troque o domínio por um domínio seu.

```sh
cp -n .env.example .env
${EDITOR:-vi} .env
docker compose config --quiet
docker compose up -d --build
docker compose ps
docker compose exec -T nota python /app/nota_server.py issue iphone
docker compose exec -T nota python /app/nota_server.py issue mac
```

Os dois últimos comandos geram segredos diferentes. No app, informe a origem e a credencial do iPhone em Ajustes. No Mac, execute `nota config --url https://SEU-DOMINIO --token`. Digite o segredo do Mac quando solicitado. Rode `nota sync`. Para listar e revogar, use o nome do aparelho registrado.

```sh
docker compose exec -T nota python /app/nota_server.py devices
docker compose exec -T nota python /app/nota_server.py revoke mac
```

Revogar impede novas requisições autenticadas. Os dados já baixados permanecem no aparelho. Para emitir outro segredo, use `issue` após a revogação. O banco armazena resumos SHA-256 dos tokens aleatórios. HTTPS protege o transporte. O administrador da máquina pode ler o banco, a pasta Markdown e backups sem criptografia. Não há criptografia de ponta a ponta ou separação entre usuários.

## Pasta Markdown e histórico

No contêiner, o volume contém `/data/nota.sqlite3` e o arquivo navegável `/data/notas/AAAA-MM/<AAAA-MM-DD HHhMM - Título>/nota.md`, com as excluídas em `/data/notas/lixeira/`. Cada `nota.md` tem um cabeçalho YAML (título, categoria, linha-resumo, criação, modificação e id). O fuso dos nomes de pasta vem de `NOTA_TZ`. Cada revisão aceita fica no banco, e as exclusões permanecem no histórico, inclusive seu texto. Ao renomear ou excluir uma nota, a pasta inteira é movida, levando junto o que houver além do `nota.md`. Alterações diretas no `nota.md` são sobrescritas. O arquivo é regenerado ao iniciar o serviço, ou sob demanda com `mirror`. Áudio e imagens chegam por `PUT /v1/media/<id>/<nome>` (nomes `audio*.m4a|wav|…` e `imagens/*.jpg|png|…`, até 256 MiB, com o cabeçalho `X-Content-SHA256` conferido antes de gravar). O original fica em `/data/midia/<id>/` e a pasta da nota recebe links diretos. `GET /v1/media/<id>` lista o que já está no servidor.

```sh
umask 077
pasta="$(mktemp -d)"
docker compose cp nota:/data/notas "$pasta/"
```

## Backup e restauração

O comando `backup` usa a API de backup do SQLite e verifica integridade. O destino deve ser um arquivo novo. O backup contém texto e histórico privados, sem as credenciais dos dispositivos. Programe a execução e a cópia externa criptografada no seu sistema de backups. A configuração incluída não envia arquivos a terceiros nem agenda cópias automaticamente.

```sh
umask 077
mkdir -p backups
nome="nota-$(date -u +%Y%m%dT%H%M%SZ).sqlite3"
docker compose exec -T nota python /app/nota_server.py backup "/data/$nome"
docker compose cp "nota:/data/$nome" "./backups/$nome"
python3 nota_server.py --data "./backups/teste-$nome" restore "./backups/$nome"
```

Confirme as notas em `./backups/teste-.../notas`. O comando de restauração recusa destinos não vazios. Para recuperação real, preserve os dados atuais, pare o serviço e monte o diretório recém-restaurado em `/data` com acesso pelo UID 10001, em vez de sobrescrever o original. Reemita os tokens após restaurar e compare as cópias dos aparelhos antes de reconectar. Se o backup for antigo, salve as edições mais recentes dos clientes à parte e reconcilie os históricos manualmente antes de usar um banco local novo. Nunca apague o único banco com edições pendentes.

As cópias em `/data` e o ensaio de restauração ocupam espaço. Aplique sua política de retenção depois de testar as cópias externas. A configuração não remove o histórico automaticamente.
