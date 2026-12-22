# Nota no terminal

Crie, edite e procure notas em Markdown sem internet. Cada gravação é local. O comando `nota sync` troca texto, títulos, versões e exclusões com o servidor pessoal. A interface permanece textual; a CLI também pode transcrever um arquivo de áudio existente com Whisper local.

## Comandos rápidos

Os mesmos recursos do iPhone, em comandos curtos. Cada comando tem um nome em português e um equivalente em inglês.

| Comando | O que faz |
| --- | --- |
| `nota` | Lista as notas (o mesmo que `nota ls`). |
| `nota gravar` | Grava pelo microfone até Enter (Ctrl+C descarta), transcreve com Whisper, resume, salva e sincroniza. Sem fala, nada é salvo. |
| `nota voz arquivo.m4a` | O mesmo para um arquivo de áudio em qualquer formato que o ffmpeg leia. `-t "Título"` define o título. |
| `nota nova "Comprar pão"` | Nota de texto rápida. Sem texto, abre o editor. |
| `nota ver ID` | Mostra resumo e transcrição. `--transcricao` mostra só a transcrição. |
| `nota ouvir ID` | Toca o áudio guardado neste computador. |
| `nota resumir ID` | Gera título e resumo locais e aplica direto. O título que você escreveu é mantido. |
| `nota buscar texto` · `nota editar ID` · `nota apagar ID` · `nota restaurar ID` · `nota sincronizar` | Busca, edita, move para a lixeira, recupera e sincroniza. |

O `ID` aceita os oito primeiros caracteres mostrados na lista. O modelo Whisper é escolhido sozinho: `NOTA_WHISPER_MODEL`, ou o melhor `ggml-*.bin` em `~/.local/share/nota-models` ou `~/Library/Application Support/NotaModels` (turbo, depois small, depois base). O resumo usa o Foundation Models do Mac quando estiver pronto e, senão, o llama.cpp com o `.gguf` dessas mesmas pastas (ou `NOTA_SUMMARY_MODEL`). Tudo roda no computador, sem serviço remoto. A gravação usa o ffmpeg (`brew install ffmpeg`); no Mac, o Terminal precisa de permissão de microfone. No Linux, a fonte padrão é o PulseAudio/PipeWire; no Windows, defina `NOTA_MIC` com o nome do microfone. O áudio fica em `audio/` ao lado do banco. O `nota sync` explícito o envia à pasta da nota no VPS (`audio.wav`, `audio-2.m4a`…); a sincronização automática, curta, envia só o texto. Para não enviar áudio: `sqlite3 "$NOTA_HOME/nota.sqlite3" "INSERT OR REPLACE INTO settings VALUES('media','0')"`.

### Categorias, exportação e acréscimos

```bash
nota lista -c tarefa            # só tarefas (☐ marca as tarefas na lista)
nota categoria ID registro      # tarefa, registro ou nenhuma
nota gravar --nota ID           # grava mais um trecho e soma ao fim da nota
nota voz arquivo.m4a --nota ID  # o mesmo, a partir de um arquivo
nota exportar                   # ZIP com uma pasta por nota: nota.md e o áudio
nota exportar ID ID -o semana.zip
```

A categoria, a linha-resumo e a data de criação ficam num cabeçalho YAML no início do Markdown
(`categoria:`, `linha:`, `criada:`), o mesmo usado pelo iPhone e pelo VPS. A lista é ordenada pela criação.

### MCP

`nota mcp` é um servidor MCP local (stdio) com as ferramentas `listar_notas`, `buscar_notas`, `ler_nota`,
`criar_nota`, `acrescentar_nota`, `definir_categoria` e `sincronizar`. Para usar no Claude Code:

```bash
claude mcp add --scope user nota -- ~/.local/bin/nota mcp
```

## Instalar

Use Python 3.9 ou posterior com SQLite 3.24 ou posterior. Não há pacotes para instalar com pip. No macOS ou Linux, abra a pasta que contém `instalar_cli.py` no terminal.

```sh
python3 instalar_cli.py
export PATH="$HOME/.local/bin:$PATH"
nota --help
```

No Windows, abra a pasta do instalador no PowerShell com o inicializador Python disponível.

```powershell
py -3 instalar_cli.py
$env:Path = "$HOME\.local\bin;$env:Path"
nota --help
```

O instalador cria o comando no perfil do usuário. A alteração do PATH acima dura só nesta sessão. Para atualizar o programa, repita a instalação. Para executar o código diretamente, use `python3 desktop/nota.py` ou `py -3 desktop\nota.py` no lugar de `nota`.

## Primeira nota

```sh
printf '%s' 'Não pagar os R$ 1.500 antes de sexta.' | nota new --title 'Pendências'
nota list
nota search 'pendencias'
nota status
```

O comando de criação imprime o UUID. Nos exemplos abaixo, substitua `ID` por esse número ou por um prefixo único de pelo menos quatro dígitos hexadecimais. A lista mostra oito dígitos, com as mudanças mais recentes primeiro. A data está em UTC. Um asterisco indica envio pendente e uma exclamação identifica uma cópia em conflito. Em caso de prefixos iguais, consulte `nota list --json` para obter os IDs completos.

| Comando | Efeito |
| --- | --- |
| `nota new` | Abre o editor em um terminal ou lê o texto recebido por pipe. |
| `nota new --stdin --title "Compras" < lista.md` | Importa o corpo UTF-8 e guarda o título separadamente. |
| `nota list` e `nota list --offline` | Lista ativa. A segunda forma dispensa a tentativa automática de atualização. |
| `nota search "reuniao"` | Pesquisa trecho no título e no texto locais, ignorando caixa e acentos. |
| `nota show ID` | Mostra o corpo. Ao redirecionar a saída, mantém exatamente os bytes UTF-8. |
| `nota edit ID` | Edita o corpo. Use `--stdin` para substituí-lo por texto de um pipe. |
| `nota edit ID --title "Novo título"` | Renomeia. Use `--title ""` para remover o título ou acrescente `--editor` para editar o corpo também. |
| `nota delete ID` | Pede confirmação antes de mover para a lixeira. Automação exige `--yes`. |
| `nota list --trash` e `nota search "reuniao" --trash` | Consulta somente as notas excluídas. |
| `nota restore ID` | Recupera a nota da lixeira com o mesmo UUID. |
| `nota history ID` e `nota history ID --version N` | Lista versões locais e consulta o corpo de uma delas. |
| `nota restore ID --version N` | Recupera o conteúdo escolhido como nova edição, inclusive se a nota estava na lixeira. |
| `nota export ID -o copia.md` | Cria um arquivo novo. Se já existir, falha sem sobrescrever. Sem `-o`, escreve em stdout. |
| `nota status` | Exibe a origem, a fila, os conflitos e a última sincronização completa, sem acessar a rede. |
| `nota sync` | Envia a fila e lê as mudanças do servidor. O prazo padrão é 30 s. Use `--timeout 120` para uma primeira carga longa. |
| `nota config` | Mostra banco, servidor, modo de sincronização e origem da credencial. O token fica oculto. |
| `nota transcribe audio.wav --model modelo.bin` | Mostra uma transcrição local para conferência, sem criar nota. `--save` confirma a criação; não sincroniza neste comando. |
| `nota summarize ID` | Gera e guarda uma proposta privada de título e resumo. Exige um motor local pronto. |
| `nota summarize ID --accept` | Aplica a proposta conferida, mantendo a entrada integral abaixo do resumo e uma versão anterior no histórico. |
| `nota summarize ID --discard` | Descarta somente a proposta, sem alterar a nota. |

O Markdown exportado inclui uma linha `# Título` seguida de uma linha vazia quando há título explícito. Nenhum UUID ou dado de sincronização vai no arquivo. Para obter só o corpo, use `nota show ID > corpo.md`. O redirecionamento do shell pode substituir um arquivo. Título e corpo aceitam até 1.024 e 1.048.576 bytes UTF-8, respectivamente.

O editor é escolhido por `VISUAL`, depois `EDITOR`, depois `vi` ou `notepad.exe`. Ele deve aguardar o fechamento do arquivo, como em `export VISUAL="code --wait"`. Um resultado em branco, cancelamento, saída com erro ou ausência de mudança deixa a nota intacta. Se outra edição chegar enquanto o editor está aberto, sua versão fica em uma cópia de conflito. Se a gravação falhar após o editor retornar, procure no erro o caminho do rascunho recuperável. Após recuperar o texto, remova a cópia temporária. O editor escolhido pode ter seu próprio histórico ou criar arquivos auxiliares.

## Voz e resumo locais

O Whisper exige um modelo multilíngue e o executável `whisper-cli`. O arquivo de áudio informado nunca é removido nem enviado ao VPS. Não há captura de microfone na CLI nesta versão. A prévia JSON de transcrição é separada da criação confirmada com `--save`.

No Mac, `summarize` usa Foundation Models por padrão, por meio do auxiliar compilado com `bash macos/preparar_resumo.sh`. O modelo precisa estar disponível para pt-BR. A indisponibilidade não aciona outro modelo automaticamente. Para Mac ou Linux, selecione explicitamente `--backend llama --model /caminho/Qwen3-0.6B-Q8_0.gguf`; o motor é instalado com `bash desktop/preparar_llama.sh /caminho/llama.cpp`, ou informado por `--engine`. Veja [as instruções de modelos](../docs/Modelos-locais.md).

As propostas de resumo ficam somente no SQLite local. `--accept` verifica a versão e o conteúdo de entrada dentro da transação: se outra edição chegou, a nota atual não é sobrescrita. A operação aceita entra na fila, para o próximo comando de sincronização. O corpo compartilhado contém resumo e transcrição confirmados; áudio e propostas não aceitas ficam fora do protocolo. O limite atual do resumo é 6.000 caracteres; não há truncamento silencioso. Sempre confira os dados importantes, pois modelos locais também podem errar.

## Configurar o VPS e as credenciais

Gere um token exclusivo para este computador conforme o [manual do servidor](../server/README.md). Troque o domínio de exemplo pelo seu. No Mac, o primeiro comando solicita o token com a entrada oculta.

```sh
nota config --url https://notas.example.com --token
nota sync
```

O Mac usa o Acesso às Chaves por meio de `/usr/bin/security`. Para trocar de token, repita `nota config --token`. Para fornecê-lo por um pipe seguro de um gerenciador de segredos, use `nota config --token-stdin`. A opção `nota config --forget-token` remove a cópia nas Chaves. Revogar a credencial no VPS é uma ação separada.

Nos três sistemas, a variável `NOTA_TOKEN` tem prioridade sobre as Chaves. No Linux e no Windows, injete essa variável pelo gerenciador de senhas ou informe o segredo apenas na sessão. Em Bash, o comando `read -rs` oculta a digitação do token.

```bash
nota config --url https://notas.exemplo.org
read -rs -p "Token do computador: " NOTA_TOKEN
printf '\n'
export NOTA_TOKEN
nota sync
unset NOTA_TOKEN
```

O exemplo para PowerShell remove a variável assim que a sincronização termina.

```powershell
nota config --url https://notas.exemplo.org
$segredo = Read-Host "Token do computador" -AsSecureString
try {
    $env:NOTA_TOKEN = [System.Net.NetworkCredential]::new("", $segredo).Password
    nota sync
} finally {
    Remove-Item Env:NOTA_TOKEN -ErrorAction SilentlyContinue
    $segredo.Dispose()
}
```

Evite colar o token na linha de comando ou em arquivos de inicialização. Variáveis de ambiente podem ser herdadas por processos filhos. A CLI omite `NOTA_TOKEN` ao abrir o editor. O token não entra no SQLite nem nas mensagens da CLI.

A configuração aceita a origem HTTPS sem caminho. HTTP só é permitido em `localhost`, `127.0.0.1` ou `[::1]` para um servidor de teste no próprio computador. O cliente recusa redirecionamentos e valida o certificado HTTPS. `NOTA_URL` pode fornecer a origem durante a execução. O banco fica vinculado à origem configurada ou à primeira utilizada para sincronizar com credencial. Para testar outro servidor, use uma pasta nova em `NOTA_HOME`. Reutilizar outra origem com o mesmo banco é recusado para impedir a mistura de dados.

### O que acontece sem rede

Com servidor e token configurados, após uma alteração sincronizável ou ao executar `nota list`, a CLI tenta sincronizar por até 1,5 s. Não fica nenhum serviço residente. Se falhar, o aviso vai para stderr e o dado salvo continua local. Para desativar a tentativa, use `nota config --auto off`, `NOTA_AUTO_SYNC=0` ou `--offline` em um comando. Ative novamente com `nota config --auto on`. A variável de ambiente tem prioridade sobre a preferência persistida. `nota sync` funciona também em modo manual.

O SQLite registra a versão e sua operação na mesma transação. Uma resposta perdida faz a CLI repetir o mesmo identificador e conteúdo. A edição seguinte só recebe sua base quando a anterior for confirmada. A leitura grava cada página e o cursor juntos. Se houver edição local durante a leitura, a CLI envia a fila antes de reler aquela página. A última sincronização completa indica que o cliente alcançou a última página naquela ocasião. Conflitos ainda podem aguardar sua decisão.

Se o servidor indicar cursor à frente, UUID ausente ou regressão de revisão, a CLI interrompe a sincronização. Verifique a origem e o backup restaurado antes de tentar de novo. Preserve a pasta local, exporte notas importantes e use um `NOTA_HOME` separado para comparar os dados do servidor sem descartar pendências.

## Comparar e resolver

`nota conflicts` mostra o ID da cópia local e o ID da nota original. Em conflito com o VPS, o original segue a versão do servidor, inclusive quando está na lixeira. Em conflito com outro editor, o original contém a edição que já tinha sido salva. Consulte os dois com `nota show ID`. A cópia local fica visível, mesmo se a intenção era excluir, e aguarda uma decisão antes de qualquer envio.

| Comando | Escolha |
| --- | --- |
| `nota resolve COPIA --use remote` | Mantém o original atual e retira a cópia da lista. |
| `nota resolve COPIA --use local` | Aplica a cópia ao ID original. Se a intenção local era excluir, envia uma exclusão. |
| `nota resolve COPIA --use both` | Preserva o original e transforma a cópia em uma segunda nota ativa, com UUID próprio. |
| `nota resolve COPIA --use editor` | Abre os dois textos. Combine-os e remova as três linhas marcadoras. A nota resultante fica ativa com o título local. |

O argumento `COPIA` é o ID da cópia, não o do original. Também é possível editar a cópia antes de decidir. Para enviar a escolha em modo manual, execute `nota sync`. Uma nova alteração concorrente pode gerar outro conflito.

## Scripts e armazenamento

Use `--json` antes ou depois do comando. As consultas de listas devolvem vetores. As criações, alterações e consultas de nota devolvem um objeto com `id`, `title`, `body`, `deleted`, `updatedAt`, `version`, `rev`, `pending`, `displayTitle`, `conflictOf`, `conflictDeleted` e `conflictReason`. `version` é um número local do histórico e `rev` é a revisão remota conhecida. Cancelar ou salvar sem alteração devolve `{"changed":false}`. `status` e `sync` incluem `pending`, `conflicts`, `cursor` e `lastSync`. A saída JSON pode conter texto privado.

| Saída | Significado |
| --- | --- |
| 0 | Sucesso, inclusive cancelamento sem alteração. Uma tentativa automática de rede pode ter gerado aviso. |
| 1 | Erro local, por exemplo, nota ausente ou arquivo de saída já existente. |
| 2 | Uso inválido, prefixo ambíguo ou confirmação ausente. |
| 3 | Conflito preservado. A saída normal pode conter a cópia ou o estado da sincronização. |
| 4 | Falha da sincronização explícita, de credencial ou de vinculação da origem. |

Os diagnósticos da CLI vão para stderr. Em modo JSON, cada erro traz `code` e `error`, e um aviso traz `code` igual a zero e `warning`.

O arquivo `nota.sqlite3` fica em `~/Library/Application Support/Nota` no Mac, `$XDG_DATA_HOME/nota` ou `~/.local/share/nota` no Linux e `%LOCALAPPDATA%\Nota` no Windows. A variável `NOTA_HOME` substitui essa pasta. Use uma pasta privada por perfil em disco local. Para copiar o banco, encerre os comandos antes e faça backup da pasta inteira. O arquivo contém texto, versões e exclusões em claro. Proteja o disco e as cópias. O servidor pessoal também consegue ler o conteúdo sincronizado. O áudio e as sugestões privadas do iPhone ficam no iPhone.

## Verificar

Na raiz do projeto, execute `python3 -B -m unittest discover -s desktop/tests -v` para testar a CLI em pastas temporárias. A suíte usa um servidor local de teste e simula o utilitário das Chaves do Mac. A suíte de integração em `tests` exercita o programa instalado com a API. No Mac, valide também o acesso efetivo às Chaves, a rotação de credenciais e o editor preferido. No Windows, confirme o inicializador, a entrada UTF-8 e o editor em um perfil de teste.

### Tarefas

Em notas da categoria `tarefa`, os itens do resumo viram caixas `- [ ]`. Marcar ou concluir altera o texto
da nota, então a mudança vai e volta pela sincronização como qualquer edição. Notas de qualquer categoria podem
ser concluídas, e marcar a última caixa conclui a nota.

```bash
nota marcar ID          # lista os itens numerados
nota marcar ID 1 3      # alterna os itens 1 e 3 (--desmarcar para desmarcar)
nota concluir ID        # conclui a nota e marca todos os itens (--desfazer reabre e desmarca)
```

Marcar o último item pendente conclui a nota; desmarcar um item a reabre e mantém os outros marcados. A conclusão fica no cabeçalho
como `concluida: <data>`. No MCP: `marcar_item` e `concluir_nota`.

### Categorias

Além de `tarefa` e `registro`, qualquer nome serve (até 40 caracteres, sem `:` nem `#`). A categoria fica no
cabeçalho da nota e viaja pela sincronização; acentos e maiúsculas não diferenciam.

```bash
nota categoria ID "Saúde"     # cria a categoria se ainda não existir
nota categorias               # lista as categorias e quantas notas há em cada
nota list -c saude            # filtra pela categoria
```

No MCP: `listar_categorias`, e `definir_categoria`/`criar_nota` aceitam nomes novos.

