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
