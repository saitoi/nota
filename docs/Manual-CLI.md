# Manual da CLI do Nota

A CLI é o Nota no terminal do Mac, do Linux ou do Windows. Ela faz o mesmo que o app do iPhone:
grava, transcreve, resume, organiza e sincroniza as notas com o seu VPS.

## Como ela funciona por dentro

- É escrita em **Python**, só com a biblioteca padrão (não é Go). O código fica em `desktop/`.
- A instalação junta tudo num único arquivo executável, `~/.local/bin/nota`:
  ```bash
  python3 instalar_cli.py
  ```
- As notas ficam num banco SQLite local (`nota.sqlite3`) e funcionam **sem internet**.
- Cada nota é **Markdown**. Uma nota de voz tem `## Resumo` e depois `## Transcrição`.
- A **transcrição** roda no seu computador, com o Whisper (`whisper-cli`). O **resumo** também é local: no Mac usa o Apple Intelligence quando ele está pronto e, senão, o Qwen (`llama.cpp`). Nada vai para serviços externos.
- A **sincronização** envia e recebe notas do `https://notas.example.com`. No Mac, o token fica nas Chaves.
- O **áudio** fica numa pasta ao lado do banco: `audio/<id>.wav`.

### O que é o "ID"

Cada nota tem um ID longo (`d326f925-...`). Nos comandos, basta usar o começo dele, a partir de quatro
caracteres. A lista mostra os oito primeiros:

```
d326f925  ☐ 21/12 07:34  Categorização de notas: Tarefas
                         Tarefas iniciais classificadas como To Do…
```

- `d326f925` é o ID curto.
- `☐` indica que a nota é uma tarefa.
- `*` indica que ainda falta sincronizar; `!` indica um conflito.
- A segunda linha é a linha-resumo.

---

## O dia a dia

### Ver suas notas

```bash
nota                  # lista as notas (a mais nova primeiro)
nota lista -c tarefa  # só as tarefas
nota lista -c registro
nota lista --trash    # a lixeira
```

### Ler uma nota

```bash
nota ver d326                 # resumo + transcrição
nota ver d326 --transcricao   # só o que você falou
```

### Gravar uma nota de voz

```bash
nota gravar
```

- Fale normalmente.
- **Enter** para e salva. **Ctrl+C** descarta.
- O Nota transcreve, cria título e resumo, salva e sincroniza.
- Se não houver fala na gravação, nada é salvo.

> Na primeira vez, o macOS pede permissão de microfone para o Terminal. Aceite.

### Transformar um áudio que você já tem em nota

```bash
nota voz ~/Downloads/reuniao.m4a
nota voz ~/Downloads/reuniao.m4a -t "Reunião com a Ana"   # com título seu
```

Aceita m4a, mp3, wav, ogg e outros formatos que o ffmpeg abre.

### Escrever uma nota rápida

```bash
nota nova "Comprar pão e leite"
nota nova -t "Ideias" "Fazer um app de receitas"
echo "texto vindo de outro programa" | nota nova --stdin
nota nova                      # abre o seu editor de texto
```

### Acrescentar coisas a uma nota existente

Útil para uma lista de tarefas que cresce sem virar várias notas:

```bash
nota gravar --nota 236e                  # grava mais um trecho e soma ao fim
nota voz lembrete.m4a --nota 236e        # o mesmo, a partir de um arquivo
```

O trecho novo vai para o fim da transcrição, e os itens novos entram no fim do resumo. O que você já
marcou continua como está.

### Ouvir o áudio de uma nota

```bash
nota ouvir d326
```

### Buscar

```bash
nota buscar dentista
nota buscar "cartao de credito"   # acentos não importam
```

---

## Organizar

### Categorias

As notas são **tarefa** (coisas a fazer) ou **registro** (relatos, ideias, lembranças). O resumo
automático já escolhe a categoria, mas você pode trocar:

```bash
nota categoria 78e2 tarefa
nota categoria 78e2 registro
nota categoria 78e2 nenhuma
```

### Editar

```bash
nota editar d326                 # abre no editor
nota editar d326 -t "Novo título"
```

### Gerar o resumo de novo

```bash
nota resumir d326
```

### Apagar e recuperar

```bash
nota apagar d326          # vai para a lixeira (pede confirmação)
nota apagar d326 -y       # sem perguntar
nota restaurar d326       # volta da lixeira
nota history d326         # versões anteriores
nota restaurar d326 --version 3
```

---

## Exportar

```bash
nota exportar                          # todas as notas num ZIP
nota exportar -c tarefa                # só as tarefas
nota exportar d326 cbc4 -o semana.zip  # notas escolhidas
nota export d326 -o nota.md            # uma nota só, em Markdown
```

O ZIP tem uma pasta por nota, com o nome `2026-12-21 07h34 - Título`. Dentro de cada pasta ficam o `nota.md` e o áudio.

---

## Sincronizar com o VPS

A sincronização já acontece sozinha depois de cada comando que altera notas. Para forçar:

```bash
nota sincronizar
nota status        # pendências, conflitos e última sincronização
```

Para configurar num computador novo:

```bash
nota config --url https://notas.example.com
nota config --token        # cola o token (fica guardado nas Chaves do Mac)
```

No Linux e no Windows, o token vai na variável `NOTA_TOKEN`.

Para emitir um token novo (no Mac), sem que ele apareça na tela:

```bash
ssh meu-vps 'docker exec nota python /app/nota_server.py issue notebook' | nota config --token-stdin
```

Se a mesma nota mudar em dois lugares ao mesmo tempo, o Nota guarda as duas versões:

```bash
nota conflicts
nota resolve <id-da-copia> --use local    # fica a sua
nota resolve <id-da-copia> --use remote   # fica a do servidor
nota resolve <id-da-copia> --use both     # mantém as duas
```

Para trabalhar sem rede, adicione `--offline` a qualquer comando.

---

## Usar com o Claude (MCP)

`nota mcp` deixa um assistente ler, buscar, criar e completar suas notas. Para ligar no Claude Code:

```bash
claude mcp add --scope user nota -- ~/.local/bin/nota mcp
```

Depois disso, você pode pedir coisas como "quais tarefas eu tenho pendentes?" ou "acrescente
'ligar para o banco' na nota de tarefas de amanhã".

---

## Para scripts

Todo comando aceita `--json`:

```bash
nota lista --json | jq '.[].displayTitle'
nota ver d326 > nota.md    # em pipe, sai o Markdown exato
```

---

## Atalhos

| Comando | Também funciona como |
|---|---|
| `list` | `lista`, `ls` |
| `search` | `buscar`, `busca` |
| `new` | `nova`, `escrever` |
| `show` | `ver` |
| `edit` | `editar` |
| `delete` | `apagar`, `rm` |
| `restore` | `restaurar` |
| `sync` | `sincronizar` |
| `gravar` | `rec` |
| `audio` | `voz` |
| `ouvir` | `play` |
| `resumir` | `resume` |
| `exportar` | `zip` |

Ajuda de qualquer comando: `nota COMANDO --help`.

## Problemas comuns

| Mensagem | O que fazer |
|---|---|
| "Instale o ffmpeg" | `brew install ffmpeg` |
| "Nenhuma fala detectada" | O áudio estava em silêncio; nada foi salvo. |
| "Nenhum motor de resumo local" | Veja `docs/Modelos-locais.md`. |
| "O servidor recusou o token" | Emita um token novo (veja Sincronizar). |
| "A gravação precisa de um terminal" | Use `nota voz ARQUIVO` em scripts. |
