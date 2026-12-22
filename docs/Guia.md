# Nota

Grave no iPhone, confira a transcrição e continue a escrever no terminal. Cada aparelho mantém suas notas localmente. O VPS só é necessário para sincronizar com outros dispositivos.

## Comece no Mac

1. Extraia o ZIP em uma pasta sua. Abra **Iniciar no Mac.command** pelo Finder. Se preferir o Terminal, abra a pasta extraída e execute `bash "Iniciar no Mac.command"`.
2. O iniciador procura o Xcode completo. Se estiver ausente, abre a [página oficial do Xcode](https://apps.apple.com/app/xcode/id497799835). Conclua a instalação com a sua conta e abra o Xcode uma primeira vez. Instale a plataforma iOS e um simulador de iPhone com iOS 26 ou posterior. Execute o iniciador novamente.
3. Com Python 3.9 ou posterior e SQLite, o iniciador instala a CLI no seu perfil em `~/.local/bin/nota`. Não precisa de sudo. Se seu terminal não encontrar o comando, execute `export PATH="$HOME/.local/bin:$PATH"` ou use o caminho completo. O script não altera o arquivo de configuração do seu shell.
4. Com o Codex CLI disponível, o iniciador abre uma sessão no Terminal dentro do projeto e envia o prompt atualizado e o PNG original. Ele usa suas preferências locais de modelo e esforço. Para escolher o nível mais alto disponível, use `/model` no Codex. Se o modelo for recusado com `model_not_in_accessible_catalog`, selecione outro modelo disponível e reenvie a mensagem. Se a sessão não abrir, selecione esta pasta no app Codex do Mac e envie o texto de [Retomar no Mac](docs/Retomar-no-Mac.md).
5. A primeira compilação, a escolha da equipe da Apple e a validação do microfone exigem o ambiente Apple. Se preferir testar sem enviar nada ao Codex, abra `ios/Nota.xcodeproj` e execute as etapas manuais abaixo, sem usar o iniciador.

### Instalação e testes manuais

Na raiz deste projeto, rode os comandos desejados. A validação com o Xcode requer macOS. As outras etapas também funcionam em Linux com Python.

```sh
python3 instalar_cli.py
"$HOME/.local/bin/nota" --help
python3 -B -m unittest discover -s tests -v
python3 -B -m unittest discover -s desktop/tests -v
bash macos/validar.sh
```

O validador verifica o projeto, compila o esquema compartilhado `Nota` e tenta executar os testes com um simulador instalado. Acrescente `--abrir` ao comando de validação para instalar e iniciar o app no simulador depois dos testes. Se o Xcode estiver em outro diretório, indique a pasta Developer com `DEVELOPER_DIR`. O iniciador não troca as ferramentas do sistema globalmente.

### Primeiro uso da CLI

```sh
export PATH="$HOME/.local/bin:$PATH"
printf '%s' 'Perguntar à Ana se o host é o kvm02.' | nota new --title 'Reunião'
nota list
nota search 'Ana'
nota status
```

Use o prefixo de ID exibido pela lista com `nota edit ID`, `nota show ID` ou `nota export ID`. Para escolher o editor, defina `VISUAL` ou `EDITOR`. A CLI começa sem servidor configurado. Consulte [o manual da CLI](desktop/README.md) para sincronização, conflitos, histórico, Windows e Linux.

## Acompanhe o Mac pelo iPhone

O acesso remoto exige vincular o computador ao telefone. No app do ChatGPT no Mac, procure **Settings → Connections → Control this Mac → Set up** ou **Add**. Escaneie o QR com o iPhone e confirme a mesma conta e espaço de trabalho. O Mac deve permanecer ligado, acordado, conectado e com o app aberto. No iPhone procure **Codex** ou **Remote**, selecione o Mac e abra um chat no projeto extraído. A disponibilidade da interface pode variar. Consulte a [orientação oficial de conexões remotas](https://developers.openai.com/codex/app/remote/).

O iniciador abre uma conversa de terminal quando o Codex CLI está disponível. Para acompanhar pelo app móvel, use uma conversa compatível do Mac e a instrução de [retomada](docs/Retomar-no-Mac.md). Evite duas sessões editando os mesmos arquivos simultaneamente.

## Teste no iPhone

A revisão local está registrada em [Iteração local](docs/Iteracao-local.md). Nesta cópia, o projeto usa Whisper.cpp embarcado e o modelo multilíngue `large-v3-turbo-q5_0` em `ios/Models`. O modelo aumenta o app em aproximadamente 547 MiB e funciona sem download no telefone. O app usa qualquer `ggml-*.bin` dessa pasta; para voltar ao `base` (141 MiB, menos preciso), troque o arquivo e recompile. Após a transcrição, o modelo local da Apple tenta sugerir título e resumo, quando disponível. Confira a proposta no editor antes de aceitar.

Para reconstruir a dependência a partir do código oficial de Whisper.cpp v1.9.6, use `bash macos/preparar_whisper.sh CAMINHO_DO_WHISPER_CPP`. O script requer CMake e Xcode e gera `ios/Vendor/whisper.xcframework`. Coloque um modelo multilíngue, como `ggml-large-v3-turbo-q5_0.bin`, em `ios/Models` antes de compilar. As dependências geradas e os modelos não estão incluídos no ZIP original de Downloads.

1. No Xcode, abra `ios/Nota.xcodeproj`. Em **Signing & Capabilities** do alvo Nota, mantenha a assinatura automática e escolha sua equipe pessoal. Se necessário troque o identificador de pacote por outro único e estável. Não mude o identificador depois de guardar notas importantes.
2. Conecte o iPhone, confirme a confiança e o Modo de Desenvolvedor se o sistema solicitar. Escolha o iPhone como destino do esquema Nota e use Run. Consulte [a orientação da Apple sobre dispositivos](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device) e [a validade da assinatura pessoal](https://developer.apple.com/br/help/account/basics/about-your-developer-account/). Com assinatura gratuita é preciso recompilar e reinstalar quando o perfil de sete dias expira.
3. Na barra de baixo ficam os Ajustes, à esquerda, e as opções (•••, com nova nota de texto), a busca, o assistente e o microfone, à direita. A lista agrupa as notas por dia da última alteração, com o dia em destaque e o horário da nota mais recente do grupo. Em Ajustes, confira a disponibilidade da fala local e do Apple Intelligence. O teclado permanece disponível quando a voz ou o modelo não estiverem prontos.
4. Na lista, toque no microfone no canto inferior direito e fale. Pare, abra a nota e confira o texto. O primeiro envio de uma nota de voz requer confirmação do texto no aparelho. A revisão é opcional. O áudio é transcrito no dispositivo e, com a sincronização ativa, enviado em `.m4a` à pasta da nota no VPS (desligue em Ajustes › Sincronização › Enviar áudio e imagens). Evite bloquear o telefone durante a gravação.
5. Teste em modo avião, depois reinicie o app. O comportamento e a qualidade no aparelho ainda precisam ser verificados. Consulte o [roteiro de aceitação](docs/Validacao.md).

## Transcrição no terminal

Com Whisper.cpp instalado localmente, confira uma gravação em português com o comando abaixo. O arquivo original é preservado. O comando mostra a transcrição sem criar uma nota. Acrescente `--save` para confirmar a criação após conferir o resultado. A sincronização posterior segue a configuração habitual da CLI.

```sh
nota transcribe gravacao.wav --model "$HOME/Library/Application Support/NotaModels/ggml-large-v3-turbo-q5_0.bin"
```

O executável é procurado no PATH e em `~/.local/share/nota-whisper/bin/whisper-cli`. Para outro local, use `--whisper /caminho/whisper-cli`. Em Linux ou Windows, forneça o caminho do modelo local e do executável correspondente. Não há download automático nem envio de áudio.

## Sincronize com seu VPS

Siga o [manual do servidor](server/README.md) para o teste local ou para configurar domínio, HTTPS, Caddy, Docker Compose, credenciais por dispositivo e backups. Guarde um token diferente no iPhone e no Mac. Não coloque tokens, gravações ou bancos de dados no repositório ou no chat.

O banco SQLite do servidor mantém o histórico e as exclusões. A pasta Markdown é uma cópia de leitura gerada automaticamente. O serviço não acessa o microfone e não executa modelos de IA. O administrador do VPS pode ler as notas sincronizadas. O transporte por HTTPS não fornece criptografia ponta a ponta.

## Resumo local na CLI

No Mac, execute `bash macos/preparar_resumo.sh` para compilar o motor local de Foundation Models. O Apple Intelligence precisa estar habilitado e com o modelo pronto. O estado atual desta máquina está registrado no relatório de validação.

```sh
nota summarize ID
nota summarize ID --accept
nota summarize ID --discard
```

O primeiro comando guarda uma proposta privada e mostra título e resumo. Escolha aceitar ou descartar após conferir. Aceitar preserva a transcrição integral abaixo do resumo, acrescenta uma versão ao histórico e enfileira a alteração confirmada. Se a nota mudar durante a geração, a aceitação é bloqueada até gerar uma proposta atualizada.

Para um modelo portátil em Mac ou Linux, use llama.cpp com um modelo Qwen3 GGUF local. Esta integração usa o formato de conversa do Qwen3 e o executável `llama-completion`.

Compile e instale o motor com `bash desktop/preparar_llama.sh CAMINHO_DO_LLAMA_CPP`. A CLI também procura o executável em `~/.local/share/nota-models/llama-completion`, dispensando `--engine` nesse caso. Consulte [Modelos locais](docs/Modelos-locais.md) para versões, origens, reconstrução e limitações.

```sh
nota summarize ID --backend llama --engine /caminho/llama-completion --model /caminho/Qwen3-0.6B-Q8_0.gguf
```

O áudio e as propostas não aceitas permanecem no computador de origem. A geração funciona offline depois de instalar o motor e o modelo. Nenhum serviço de IA remoto é chamado automaticamente. Os resumos aceitam até 6.000 caracteres de entrada nesta versão.

## Materiais de projeto

- [Prompt atualizado de implementação](docs/Prompt-Codex-Nota.md) com o [esboço original](docs/tela-inicial-ios.png).
- [Planejamento inicial](docs/Plano-Codex.md) com as alternativas consideradas e [contrato HTTP](docs/protocolo.md) comum aos clientes.
- O aplicativo visual do Mac é uma etapa posterior. A primeira versão de desktop é a CLI textual. Ela usa Python e SQLite. O cliente nativo do iPhone usa SwiftUI e SQLite, Whisper embarcado e modelos locais da Apple quando disponíveis.
