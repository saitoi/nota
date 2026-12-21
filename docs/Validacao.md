# Validação do Nota

## Testes reproduzíveis no computador

Na raiz do projeto, `python3 -B -m unittest discover -s tests -v` cria bancos isolados, sobe o serviço em loopback e instala a CLI em uma pasta temporária. O fluxo entre computadores usa o comando instalado e requisições HTTP. O telefone é representado por dados no formato do protocolo. O teste do iniciador para Mac simula os programas externos e confere a pasta, o prompt completo e o PNG entregues ao Codex. Também verifica que o iniciador preserva as preferências locais de modelo e esforço. Ele não instala o Xcode nem inicia uma solicitação de IA.

## Verificações históricas antes do Mac

As suítes em `tests` e `desktop/tests` foram executadas em Linux com Python 3.12 e 3.13. No computador de desenvolvimento, os 31 testes passaram. O teste de HTTPS local gerou um certificado temporário, verificou a recusa da cadeia não confiável e sincronizou com confiança configurada para o teste. Houve testes reais de sincronização via HTTP de loopback com duas instâncias da CLI, edições simultâneas, repetição após perder uma resposta, resolução de edição contra exclusão, carregamento em várias páginas, revogação de credenciais e restauração em outro diretório. As chamadas ao Keychain e a abertura do Codex no Mac foram simuladas. Não houve instalação em computador pessoal ou implantação no VPS.

A estrutura do projeto, o esquema do Xcode, os arquivos de configuração e o ícone foram verificados estaticamente. Apenas a execução do Xcode no Mac consegue confirmar a compilação iOS, os testes XCTest e o funcionamento no simulador. O servidor de produção, o contêiner e a configuração de domínio com TLS também exigem validação no ambiente de destino.

## Validação realizada neste Mac

Em 20/12/2026, Xcode 27.3 e runtime iOS 27.3 executaram o app e 16 testes XCTest com sucesso, inclusive Whisper embarcado sobre áudio sintético. O build Release arm64 sem assinatura também passou. A CLI instalada passou no fluxo local de transcrição e resumo reais, usando bancos temporários; 27 testes de CLI e 14 de integração/API passaram, com um caso exclusivo de Linux ignorado. O Keychain foi exercitado com uma credencial fictícia exclusiva e removida ao concluir.

A interface foi inspecionada com lista vazia e preenchida, temas claro e escuro e letras grandes. Consulte [o registro detalhado e as pendências](Iteracao-local.md) e as imagens em `verificacoes`. A inferência real de Qwen no Mac não comprova disponibilidade de Foundation Models: o modelo Apple continua `modelNotReady`. A precisão do Whisper base apresentou erros e ainda exige avaliação com voz real.

## Validação pendente no aparelho e no destino

Use dados fictícios e tokens de teste. Em um Mac com Xcode, execute `bash macos/validar.sh`, abra o projeto e selecione o aparelho pessoal. Os itens a seguir são resultados esperados. Não constituem medições.

| Cenário | O que verificar |
| --- | --- |
| Lista inicial | Conforme a correção visual posterior ao PNG original: Opções embaixo à esquerda e microfone embaixo à direita. Lista nativa agrupada por dia, com data e horário da última alteração de cada grupo; dias e notas mais recentes primeiro. |
| Datas e busca | Criar notas fictícias em dias diferentes, pesquisar e conferir os cabeçalhos. Alterar o fuso e verificar que a divisão usa o dia local, inclusive perto da meia-noite. Uma nota editada muda para o grupo da nova alteração. |
| Acessibilidade | Modo escuro, letras grandes, VoiceOver, teclado aberto, lista longa. A última linha e o botão devem continuar acessíveis. |
| Permissão negada | A criação pelo teclado deve funcionar sem o microfone. Reativar nas permissões do iOS e repetir. |
| Sem conexão | Preparar o idioma online e testar depois de fechar e reabrir em modo avião. Gravar 10, 30 e 60 segundos e verificar o texto e o áudio local. |
| Fala e revisão | Ditar “Não pagar os R$ 1.500 antes de sexta. Perguntar à Ana se o host é o kvm02”. Verificar valor, prazo, nome, identificador e negação. Rejeitar a sugestão e conferir o original. Repetir aceitando outra sugestão. |
| Interrupção | Tirar o app do primeiro plano durante uma gravação de teste e reabrir. Verificar se os trechos finalizados podem ser reproduzidos e transcritos novamente. |
| Edição durante IA | Digitar enquanto o modelo trabalha. Verificar que o resultado não apaga a edição posterior. |
| Recursos indisponíveis | Desabilitar a revisão ou usar dispositivo sem o modelo. A digitação e a transcrição, quando disponível, devem continuar independentes. |
| Sincronização | Criar e confirmar no iPhone offline. Reconectar com o app ativo. Usar `nota sync`, editar no Mac e sincronizar novamente. Voltar ao telefone e verificar a nova versão. |
| Conflito | Modificar o mesmo texto offline nas duas pontas. Sincronizar uma de cada vez e confirmar que as duas alternativas estão acessíveis e podem ser conciliadas. |
| Privacidade | Conferir se o VPS recebeu somente os campos do protocolo, sem arquivos de áudio ou rascunhos de voz não confirmados. |
| Recuperação | Fazer backup, restaurar em pasta vazia e verificar histórico, exclusões, espelho e revogação de credenciais. |

Para avaliar a voz, anote duração, latência entre parar e visualizar o texto, versão do iOS, idioma e erros de transcrição. Compare as palavras com uma transcrição humana e registre falhas envolvendo nomes e números separadamente. Verifique o custo de memória e energia com Instruments. Não confunda execução no simulador com medição no telefone.
