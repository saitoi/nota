# Revisão local em 20 de dezembro de 2026

O projeto desta sessão foi recuperado do ZIP em Downloads para `~/Documents/Nota`. A pasta temporária registrada pelo Xcode já não existia. A conversa “Aplicativo necessário” confirmou o ZIP como entrega e não indicou outra pasta persistente. O ZIP original permanece intacto.

O trabalho mantém o escopo de iPhone nativo, CLI textual e API privada. Não foi criado aplicativo gráfico de Mac, conta paga, publicação, push remoto ou implantação externa.

## Verificações

- Xcode 27.3, SDK e runtime iOS 27.3 disponíveis, sem troca global das ferramentas. O mínimo do projeto continua iOS 26.
- CLI atualizada com `python3 instalar_cli.py`; comando `nota` confirmado em `~/.local/bin/nota`.
- Integração/API: 15 testes executados, 14 aprovados e um teste exclusivo de Linux ignorado no Mac.
- CLI: 27 testes aprovados, incluindo transcrição, propostas privadas, edição concorrente, saída truncada, timeout e isolamento das configurações do motor.
- iOS: 16 testes XCTest aprovados no simulador, incluindo inferência real do Whisper sobre um CAF sintético e preservação de seus bytes. A última suíte levou aproximadamente 8 segundos; isso não mede desempenho do iPhone.
- `bash macos/validar.sh --abrir` concluiu build, testes, instalação e lançamento. Corrigida a abertura da interface: esta versão do Xcode usa DeviceHub.app. O script também mantém compatibilidade com Simulator.app e aceita `NOTA_SIMULATOR_ID`.
- Build Release para `generic/platform=iOS` aprovado com assinatura desabilitada. O produto local ocupa aproximadamente 149 MiB. Isso valida compilação arm64, não instalação física.
- Interface conferida contra o PNG: lista vazia e preenchida, modo claro, escuro e maior tamanho de acessibilidade. Evidências em `docs/verificacoes`. Menu superior esquerdo, linhas nativas e microfone inferior direito foram preservados.
- Criado o simulador “Nota validação temporária”; o primeiro boot ficou lento, então a execução final usou o iPhone 17 já disponível. O app foi iniciado com banco temporário e notas fictícias, sem ler o armazenamento pessoal.
- Whisper.cpp v1.9.6 compilado para Mac, iPhone e simulador. Modelo multilíngue base incluído nos recursos do iOS.
- CLI instalada executou transcrição real de fala sintética pt-BR. A prévia não criou nota; `--save` criou uma operação pendente e preservou o áudio. O modelo base errou palavras e nomes, incluindo sexta, Ana e host. Sua precisão ainda não está aprovada para uso diário.
- llama.cpp e Qwen3-0.6B-Q8_0 executaram resumo real no Mac. A nota fictícia de pagamento manteve “Não”, “R$ 1.500”, “sexta-feira”, “Ana” e “kvm02”. Uma execução levou 6,57 segundos; não é benchmark nem garantia semântica. Aceite, histórico, exclusão e recuperação passaram com a CLI instalada e banco temporário.
- O teste real encontrou o marcador `[end of text]` na saída do llama.cpp. O parser foi corrigido para remover somente esse marcador final, mantendo a rejeição a JSON incompleto e texto inesperado.
- Keychain real: criação, leitura, rotação e remoção de uma credencial fictícia com serviço UUID exclusivo passaram. Nenhuma credencial preexistente foi consultada ou alterada.
- Foundation Models no Mac informa `modelNotReady`. O auxiliar compilou; a indisponibilidade preservou a nota. Não houve inferência real bem-sucedida com o modelo da Apple.

## Funcionamento entregue nesta iteração

O iOS gera uma proposta local de título e resumo com Foundation Models após a transcrição. O resumo aparece antes do texto no editor. Aceitar acrescenta seções Markdown de resumo e transcrição integral e preserva o histórico. Uma edição posterior impede aceitar uma proposta desatualizada. A confirmação da nota de voz continua necessária para o primeiro envio.

O formato Markdown mantém compatibilidade com o contrato HTTP v1 e com a CLI textual. A proposta não aceita fica no aparelho. O texto confirmado contém o resumo e a transcrição que o usuário decidiu compartilhar. O original bruto separado e o áudio continuam locais.

O resumo aceita até 6.000 caracteres nesta iteração. Textos maiores permanecem editáveis e recebem uma indicação de limite. Falhas e indisponibilidade do modelo preservam a transcrição. A precisão semântica exige conferência humana.

`nota transcribe AUDIO --model MODELO --whisper EXECUTAVEL` usa Whisper local em português e mostra a transcrição para conferência. Acrescentar `--save` confirma a criação de uma nota pendente. Não dispara sincronização no comando de transcrição. Os comandos seguintes mantêm a política normal de sincronização automática. O arquivo de áudio fornecido permanece no lugar e não é incluído no protocolo.

`nota summarize ID` gera uma proposta; `--accept` aplica e `--discard` descarta. No Mac, o padrão é Foundation Models. A alternativa explícita `--backend llama --model ARQUIVO` usa Qwen3 local, sem fallback remoto. Motores, origens e reconstrução estão documentados em [Modelos locais](Modelos-locais.md).

Na tela vazia, o restante da lista fica livre. Durante a gravação, o microfone oferece Parar, tempo e cancelamento protegido. A linha da nota indica o processamento, sem impedir edição após a captura. No editor, a proposta de resumo vem antes da transcrição; o menu oferece revisão, original, histórico, exclusão e exportação Markdown. O estado distingue “Salvo no aparelho” de “Sincronizado”. Nenhum resumo é aceito automaticamente.

## Ajuste visual solicitado após a primeira conferência

O [novo desenho anotado](tela-inicial-ios-por-dia.png) substitui a posição original do menu: “Opções” passa para o canto inferior esquerdo, alinhado ao microfone no canto inferior direito. Durante a gravação, o mesmo espaço esquerdo oferece o cancelamento protegido. Os controles continuam nativos, com área segura e margem reservada na lista.

A lista agora usa seções por dia da última alteração, respeitando o calendário e o fuso do aparelho. A data aparece em destaque; abaixo, o horário da alteração mais recente daquele grupo. Dias e notas ficam em ordem decrescente, com desempate estável. A busca mantém o mesmo agrupamento para seus resultados. As linhas e os cabeçalhos são nativos; as marcações vermelhas da imagem não fazem parte da interface.

Após esse ajuste, `bash macos/validar.sh --abrir` passou novamente: 19 testes iOS, incluindo três novos casos de agrupamento, mudança de fuso, meia-noite, lista vazia e ordenação estável. As alterações visuais não mudam o banco nem o protocolo de sincronização.

## Pendências de validação física e outros sistemas

Validar microfone, pt-BR real, modo avião, interrupções, reprodução, memória, bateria e latência no iPhone físico. Comparar a precisão do Whisper base com fala real e, se insuficiente, avaliar um modelo maior sem baixar ou substituir modelos automaticamente. Os testes sintéticos não aprovam a qualidade linguística.

Os dispositivos conectados listados pelo Xcode têm fidelidade `simulated`; nenhum iPhone físico foi detectado. Para instalar no aparelho, o titular precisa conectar e autorizar o iPhone, escolher sua equipe pessoal no Xcode e habilitar o Modo de Desenvolvedor se solicitado. A assinatura continua automática e nenhuma equipe foi inventada. Não foi necessário solicitar login ou aceitar termos nesta iteração.

Concluir a preparação do Apple Intelligence no dispositivo para testar título, resumo e revisão com o modelo real da Apple. Testar VoiceOver, teclado e lista longa no aparelho. Validar os motores portáteis em Linux/Windows e o ciclo iPhone–CLI–VPS no destino autorizado. Não foi acessado nem implantado nenhum VPS.

As suítes automatizadas usam dados temporários. O ZIP de Downloads permanece intacto; as alterações e dependências estão na pasta persistente `~/Documents/Nota`. Os resultados XCTest permanecem em `.build/DerivedData/Logs/Test`.

## Referências

[Whisper.cpp oficial](https://github.com/ggml-org/whisper.cpp) oferece execução local em iOS, macOS, Linux e outras plataformas. [SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) representa o modelo de texto local da Apple, sujeito à disponibilidade no dispositivo.

# Continuação com Claude Code em 20 de dezembro de 2026

O projeto passou a ter Git local (`main`, sem remoto). Cada etapa abaixo tem um commit próprio.

## Correções no iPhone

- **Gravação com a tela bloqueada.** `UIBackgroundModes` inclui `audio`; sair do app ou bloquear o telefone não encerra mais a captura. Ligações e desconexão do microfone encerram a captura e **transcrevem o que já foi gravado**, em vez de exigir um toque extra.
- **Transcrição e resumo em segundo plano.** Ambos pedem tempo extra ao iOS. Se o app for encerrado durante a transcrição, ela é retomada ao abrir (no máximo duas tentativas, para não repetir uma falha).
- **Whisper.** Os lotes de 30 s são cortados no ponto de menor energia dos últimos 5 s, e não mais no meio da palavra. O texto do lote anterior serve de contexto; há prompt inicial em pt-BR; lotes silenciosos são ignorados, assim como segmentos com alta probabilidade de não-fala e frases fantasmas conhecidas ("Legendas pela comunidade Amara.org"). O app usa qualquer `ggml-*.bin` em `ios/Models`.
- **Editor.** Notas com resumo aceito mostram o seletor **Resumo | Transcrição**; cada parte é editada separadamente e o Markdown é recomposto (compatível com CLI e protocolo v1).
- **Lista.** Separadores "Hoje", "Ontem" e dia da semana; a prévia mostra o resumo, sem marcadores `##`; estados "Resumindo" e "Resumo para conferir".
- **Resumo.** Rejeitado se trouxer números ausentes da nota (iOS e CLI). Na CLI, marcadores `<|im_start|>`/`<|im_end|>` dentro da nota não fecham mais o prompt do Qwen.
- **Sincronização.** Páginas de 100 notas em vez de 5.

## Verificações

- iOS: 25 testes (1 ignorado fora do script de sincronização). CLI: 29. API: 15 no Mac (1 só para Linux).
- `bash macos/testar_sincronizacao.sh`: servidor local + CLI + código de sincronização do iOS no simulador. Cobre recebimento, edição, criação, conflito entre dois aparelhos com combinação, exclusão sem ressurreição e reenvio idempotente. Aprovado.
- Contêiner de produção (Waitress) construído e executado: dois clientes CLI sincronizaram, revogação bloqueou o aparelho, espelho Markdown e backup gerados, nenhum token nos logs.
- Linux (aarch64, `python:3.13-slim`): API 16/16 e CLI 29/29. whisper.cpp v1.9.6 compilado no contêiner; `nota transcribe` transcreveu e salvou nota.
- Capturas: [editor](verificacoes/editor-resumo-transcricao.png) e [lista](verificacoes/lista-ios-hoje-ontem.png).

## Comparação de modelos Whisper (Mac, Metal, voz sintética Luciana, 10 frases)

| Modelo | Tamanho | WER | Tempo por frase (~6 s) |
| --- | --- | --- | --- |
| base (atual) | 141 MiB | 19,5% | 0,6 s |
| small-q5_1 | 181 MiB | 20,0% | 0,9 s |
| small | 465 MiB | 18,5% | 1,5 s |
| large-v3-turbo-q5_0 | 547 MiB | **12,9%** | 2,7 s |

A WER conta "9" contra "nove" e "R$ 1.500" contra "mil e quinhentos" como erro, então exagera. O turbo acertou "R$ 1.500", "sexta-feira", "Ana" e "KVM02"; o base escreveu "ser esta feira" e "KV em 102". Vozes robóticas (Eddy, Flo) derrubaram todos os modelos para WER acima de 70%; voz real ainda precisa ser testada. Os modelos baixados estão em `~/Library/Application Support/NotaModels`.

## Pendências

- iPhone físico: conectado, mas sem conta Apple no Xcode (0 identidades de assinatura) e sem imagem de desenvolvedor montada. Depende do titular.
- Escolher o modelo do iPhone (base ou turbo, +406 MiB no app) depois de testar com voz real.
- Medir o turbo na CPU do VPS real.
- Foundation Models continua `modelNotReady` neste Mac.

## Modelo do iPhone: large-v3-turbo-q5_0

Por decisão do titular, `ios/Models` passou a conter `ggml-large-v3-turbo-q5_0.bin` (547 MiB); o `base` continua em `~/Library/Application Support/NotaModels`. O app no simulador ocupa 560 MiB. A biblioteca do iPhone inclui Metal com shaders embutidos e Accelerate.

No Mac, o trecho de teste de 7,3 s levou 2,7 s com Metal e 8,4 s só com CPU, com transcrição correta ("R$ 1.500", "sexta", "Ana", "KVM02"). No simulador, que desliga a GPU, o mesmo trecho levou 84 s; isso não representa o aparelho. Tempo, memória e bateria no iPhone ainda precisam de medição física.

## iPhone físico (iPhone 17, iOS 27.0.1)

Assinatura automática com a equipe pessoal. A suíte XCTest rodou no aparelho, com dados temporários: 29 testes, 1 ignorado (sincronização ao vivo), 0 falhas. O Whisper `large-v3-turbo-q5_0` com Metal transcreveu o trecho de 7,3 s em **1,8 s, incluindo o carregamento do modelo**: "Não o pagar os R$ 1.500 antes de sexta. Perguntar a Ana se o host é o KVM02." Para testar no aparelho pela linha de comando, passe `DEVELOPMENT_TEAM=<equipe>`, porque o alvo de testes não guarda a equipe.

## Ajustes de interface pedidos pelo titular

- Opções com reticências; botão de nova nota de texto ao lado do microfone; linhas sem a seta.
- Deslizar uma nota para qualquer lado mostra a lixeira (move para Excluídas, recuperável). Em Excluídas, deslizar restaura.
- Ao gravar: o botão vira Parar, a lixeira substitui Opções, o cronômetro aparece e a nota "Gravando" surge no topo da lista, com animação.
- Gravação sem fala: a nota e o áudio são descartados, com um aviso breve.
- O texto transcrito já nasce confirmado. O resumo é aplicado automaticamente; o título digitado pelo usuário é preservado, e a versão anterior fica no histórico.
- Editor sem "Salvo no aparelho", "Ver original" e "Confirmar texto". O Markdown é renderizado (títulos, listas, tarefas marcáveis, ênfase) e um toque entra em edição. O botão flutuante no canto inferior direito alterna Resumo e Transcrição. "Ouvir gravação" e "Recuperar original" ficaram no menu.
- Capturas: [lista](verificacoes/lista-ios-v2.png) e [editor](verificacoes/editor-markdown-v2.png).

## Segunda rodada de ajustes e VPS

- iPhone: sem a barra "OK" sobre o teclado (deslize o texto para baixo para fechar o teclado); botão de ouvir a gravação à esquerda de Resumo/Transcrição; bolinhas maiores e centradas; gravação sem fala some sem aviso.
- Whisper: idioma `pt` (o Whisper não distingue variantes regionais), com prompt inicial em português do Brasil, que puxa grafia e pontuação brasileiras. O reconhecedor da Apple, usado como alternativa, roda em `pt-BR`.
- CLI: comandos rápidos (`nota gravar`, `nota voz`, `nota nova`, `nota ver`, `nota ouvir`, `nota resumir`), com escolha automática do modelo, detecção de silêncio igual à do iPhone e resumo aplicado direto. 31 testes passam.
- VPS: servidor em produção em `https://notas.example.com`, atrás do Caddy existente, com backup diário. O Mac está conectado. Detalhes em [server/vps/README.md](../server/vps/README.md).

## Terceira rodada: features ditadas nas notas (21/12/2026)

As notas do iPhone foram sincronizadas com o VPS (10 notas). Oito delas pediam features, implementadas aqui:

- **Sincronização no iPhone sem digitar token**: em builds de desenvolvimento, o app lê
  `tmp/nota-sync-setup.json` deixado no contêiner por `devicectl device copy to`, guarda o token nas
  Chaves e apaga o arquivo. O token vai do servidor ao iPhone sem passar pela tela.
- **Categorias e linha-resumo**: cabeçalho YAML no início do Markdown (`categoria`, `linha`, `criada`),
  compatível com o protocolo v1. O resumo local gera os três; notas antigas são classificadas no
  aparelho, uma de cada vez. A lista tem filtro Todas/Tarefas/Registros e é ordenada pela criação.
- **Hora à direita de cada nota** e **uma linha de resumo** na lista.
- **Áudio que continua tocando** fora da nota, com barra no topo (pausar, arrastar para avançar, parar);
  some no fim do áudio.
- **Acrescentar por voz** (`mic.badge.plus` na nota): o trecho novo vai ao fim da transcrição e os
  itens novos ao fim do resumo, sem reescrever o que foi marcado ou editado.
- **Selecionar e exportar**: toque longo › Selecionar (ou ••• › Selecionar e exportar). ZIP com uma
  pasta por nota: `nota.md`, `audio.m4a` e `imagens/`.
- **Imagens**: menu da nota › Adicionar imagem. JPEG até 2048 px na pasta da nota, referenciado em
  Markdown (`![](imagens/x.jpg)`). Ainda não sincroniza (ver abaixo).
- **Ícone novo**: barras de voz que viram linhas de texto, com o ponto final laranja
  (`ios/tools/icone.swift`), com variante escura.
- **VPS navegável**: `/var/lib/nota/notas/AAAA-MM/<data - título>/nota.md`, excluídas em `lixeira/`.
- **CLI**: `nota lista -c tarefa`, `nota categoria`, `nota gravar --nota ID`, `nota exportar`, `nota mcp`.
- **Renovação semanal da assinatura**: `ios/tools/renovar.sh` reinstala o app quando faltam menos de
  3 dias para o perfil gratuito vencer; `ios/tools/instalar_renovacao.sh` agenda isso todo dia às 12h
  (launchd `pessoal.nota.renovar`, registro em `~/Library/Logs/nota-renovar.log`).

Ficaram de fora, por decisão do titular: envio de áudio e imagens ao VPS (o protocolo atual só leva
texto, e o projeto foi definido sem envio de áudio) e a versão Android.

Validação: iOS 35 testes (1 pulado), CLI 35, servidor 15. App instalado no iPhone 17; classificação
no aparelho e sincronização conferidas pela CLI do Mac.

## Envio de áudio e imagens ao VPS (decisão do titular, 21/12/2026)

O titular decidiu enviar a mídia, revertendo a regra inicial de manter o áudio só no aparelho.
A transcrição e o resumo continuam locais.

- Servidor: `PUT /v1/media/<id>/<nome>` (SHA-256 obrigatório, até 256 MiB) e `GET /v1/media/<id>`.
  Original em `/var/lib/nota/midia/<id>/`, com links diretos na pasta da nota em `notas/`.
  Caddy aceita 256 MiB só em `/v1/media/*` (texto continua limitado a 8 MiB).
- iPhone: depois de sincronizar o texto, junta os trechos num `audio.m4a` (AAC 64 kbps) e envia,
  além de `imagens/*`. Reenvia só o que mudou (acréscimos por voz geram um novo `audio.m4a`).
  Não envia no Modo de Dados Reduzido. Ajustes › Enviar áudio e imagens (ligado por padrão).
- CLI: `nota sync` envia os áudios gravados no Mac (`audio.wav`, `audio-2.m4a`…).
- Backup diário: além do SQLite, cópia por links diretos de `midia/` (protege contra substituição
  ou exclusão pelo app; não substitui um backup fora do VPS).

Validação: servidor 17 testes, CLI 35, iOS 36. No iPhone real, os 11 áudios chegaram ao VPS
(3,2 MB), cada um como `audio.m4a` AAC na pasta da sua nota.

## Categorias livres, assistente local e busca BM25 (21/12/2026)

- Categorias: além de tarefa e registro, o titular cria as suas (menu Categoria › Nova categoria…, filtro no
  topo da lista, seleção múltipla para agrupar). As usadas viajam nas notas; as criadas sem notas ficam no aparelho.
- Assistente (✨ na barra inferior): Foundation Models com ferramentas (buscarNotas, listarNotas, lerNota,
  concluirNotas, definirCategoria, criarCategoria, marcarItem, criarNota). O modelo vê só referências curtas
  (n1, n2…), títulos, linhas-resumo, resumos e itens; nunca o banco inteiro nem a transcrição. Não há ferramenta
  de exclusão. Cada ação aparece na conversa e abre a nota ao tocar.
- Busca do assistente: BM25 em memória (título com peso 2, linha e texto), sem acentos, sem palavras vazias e
  com variações da mesma raiz (compras ↔ comprar). O próprio modelo expande a consulta com sinônimos antes de
  chamar a ferramenta, o que cobre parte do ganho de uma busca semântica sem custo de memória.
- Puxar a lista para baixo no topo (como para atualizar) abre a busca.
- Voz no assistente: o microfone grava, o Whisper do app transcreve no aparelho e o pedido é enviado; quando o
  pedido vem por voz, a resposta é lida em voz alta (AVSpeechSynthesizer, pt-BR). O áudio do pedido é apagado.

### Assistente só por voz e exclusões (21/12/2026)

- ✨ abre o painel já ouvindo; a gravação para sozinha 1,3 s depois que você termina de falar (ou em 8 s sem
  fala). A resposta é lida em voz alta e o painel volta a ouvir; tocar na cápsula interrompe ou retoma.
- O assistente age sem pedir confirmação e ganhou apagarNotas (vão para Excluídas, recuperáveis) e
  apagarCategorias (as notas ficam sem categoria; Tarefas e Registros são fixas).
- ••• › Categorias lista as categorias com a contagem de notas; criar, deslizar para apagar ou Editar para
  apagar várias de uma vez.
