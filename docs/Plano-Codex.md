# Nota · Plano técnico para iPhone, terminal e VPS

**Versão histórica do planejamento do GPT‑6.3 Ultra.** A implementação já foi autorizada. Siga o prompt atualizado e o código desta pasta em caso de divergência. A CLI e a API usam Python, o iOS usa SwiftUI e SQLite, e a exclusão de áudio é manual. As sugestões abaixo documentam o raciocínio de projeto anterior à implementação.

O objetivo é abrir o app, tocar no microfone, falar em português brasileiro e continuar a edição pelo terminal, mesmo que a internet falhe no caminho. O primeiro escopo inclui app nativo para iPhone, CLI de desktop e VPS pessoal. A interface gráfica do Mac fica para depois. A principal hipótese a validar é a qualidade da transcrição no iPhone de uso diário.

## Experiência no iPhone

Inspecionei o PNG original. Vi o botão de três linhas no alto à esquerda, a lista logo abaixo e o microfone circular no canto inferior direito. A grade, a moldura e as anotações ficam fora da interface.

| Estado | Comportamento proposto |
| --- | --- |
| Vazio | Espaço livre. O menu “Opções” reúne “Nova nota de texto”, “Sincronizar agora” e “Ajustes”. |
| Lista | Alterações recentes primeiro, título ou primeira linha útil e prévia. Puxar revela a busca. Reservar espaço para a última linha, o microfone e o teclado. |
| Gravação | Após permissão e início válido, criar UUID e rascunho visível como “Gravando”. O microfone vira “Parar”, com cronômetro. Cancelar exige confirmação. |
| Processamento | “Transcrevendo” identifica a linha. É possível sair, digitar ou editar. Em caso de falha, oferecer reprodução, nova tentativa e descarte confirmado. |
| Editor | Tocar na linha abre o editor. Uma folha compara integralmente original e sugestão, com ações para aceitar ou descartar. O menu permite recuperar o original como nova versão, exportar Markdown e excluir. |

Usar [controles nativos do iOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-ios) com SwiftUI, NavigationStack, List, Menu, TextEditor e SF Symbols. Respeitar a área segura, alvos de toque de pelo menos 44 pontos, VoiceOver, tipografia dinâmica e cores do sistema. Mostrar “Salvo no aparelho” após a transação e “Sincronizado” após confirmação da versão atual, sem pendências.

## Voz, revisão e instalação

Proponho Xcode 26 ou posterior e iOS 26 como alvo mínimo inicial. AVFoundation captura independentemente dos modelos. [SpeechAnalyzer e SpeechTranscriber](https://developer.apple.com/videos/play/wwdc2025/277/) processam a fala localmente. Conferir [disponibilidade e idiomas](https://developer.apple.com/documentation/speech/speechtranscriber), suporte específico a pt-BR e recursos instalados. Preparar os recursos com AssetInventory enquanto houver rede.

Para revisão opcional, verificar separadamente a disponibilidade do modelo local de [Foundation Models](https://developer.apple.com/documentation/foundationmodels/supporting-languages-and-locales-with-foundation-models), o idioma com `supportsLocale`, o estado do Apple Intelligence e a prontidão dos recursos. Sem revisão, manter o texto editável. Nenhuma falha autoriza processamento remoto.

**Validação física.** Após preparar o aparelho, repetir os testes em modo avião. Se faltar suporte ou precisão, comparar [Whisper multilíngue embarcado](https://github.com/ggml-org/whisper.cpp) nas mesmas gravações, medindo erros, tamanho, memória, bateria e tempo. Evitar um segundo download por padrão. Whisper Notes é um aplicativo independente.

Gravar segmentos curtos com índice recuperável. Finalizar o arquivo antes de transcrever. Persistir o original antes de revisar. Vincular resultados à versão de entrada e oferecer comparação se houve edição posterior. Uma política a aprovar é apagar o áudio 24 horas após a confirmação do texto e a verificação da gravação no banco. Conservar gravações pendentes ou com falha até decisão explícita.

Aplicar a instrução de revisão proposta no prompt. Dividir notas longas por parágrafo, reservando espaço para a resposta. Conferir cobertura, final de cada bloco, erros de limite e diferenças em nomes, negações, datas, números e identificadores. Bloquear sugestões incompletas ou com mudanças críticas detectadas. A comparação humana continua necessária.

**Instalação pessoal.** Entrar no Xcode com a Conta Apple, escolher equipe, assinatura automática e identificador estável, parear o iPhone, ativar o Modo de Desenvolvedor e executar. Com a [Personal Team gratuita](https://developer.apple.com/br/help/account/basics/about-your-developer-account/), o perfil expira em sete dias. Planejar recompilar e reinstalar semanalmente sem apagar o app. A adesão paga tem renovação anual e ainda exige acompanhar a validade dos perfis.

## Dados e sincronização

```mermaid
flowchart LR
  A["Áudio local"] --> B["Original local"]
  B --> C["Editor e revisão opcional"]
  K["Teclado"] --> C
  C --> D[("iPhone · SQLite e fila")]
  D <-->|HTTPS| E["API Go"]
  E <-->|HTTPS| F[("CLI · SQLite e fila")]
  F <--> G["Editor do terminal"]
  E <--> H[("VPS · SQLite e histórico")]
  H --> I["Espelho Markdown"]
  H --> J["Backup criptografado"]
```

Separar domínio, persistência, sincronização, captura, transcrição, revisão e interface. Recomendo [GRDB sobre SQLite](https://github.com/groue/GRDB.swift) pelas transações e migrações explícitas. SQLite direto exige mais trabalho manual. SwiftData simplifica modelos, mas traz menos controle sobre as consultas da fila.

Sincronizar UUID, título opcional, Markdown confirmado, datas, revisão base e exclusão. Manter localmente original, áudio, propostas, temporários, cursor e fila. Para preservar o ditado bruto no aparelho, proponho confirmar o primeiro texto de voz antes de enviá-lo. Cada alteração confirmada grava a versão e a operação na mesma transação, sem exigir autenticação ou rede.

- `POST /v1/operations` recebe identificador único da operação, nota, ação, versão base e conteúdo. O servidor registra resultado e alteração atomicamente. Reenvios idênticos recebem o mesmo resultado. Enviar em ordem por nota, mantendo novas edições atrás da operação em trânsito.
- `GET /v1/changes?cursor=…` retorna mudanças e exclusões. Persistir página e cursor juntos. Manter marcadores de exclusão. Cursor expirado exige uma cópia atual completa, preservando pendências para reconciliação.
- Base divergente gera um conflito por operação, inclusive na edição contra exclusão. Preservar as duas versões, permitir escolher ou combinar e enviar nova versão sobre a base atual. Os relógios locais não decidem qual versão vence.

Tentar sincronizar ao abrir, voltar ao primeiro plano, salvar, recuperar a conexão em atividade ou por comando. Aproveitar o segundo plano quando o sistema permitir. Com clientes encerrados, aguardar a próxima execução.

**Exemplo de ponta a ponta.** No modo avião, o iPhone grava o áudio, transcreve e guarda o texto aprovado na fila. Ao recuperar conexão com o app ativo, o VPS confirma a revisão 1. No computador, `nota sync` baixa a revisão, `nota edit <id>` abre o editor e a próxima sincronização envia a alteração sobre a base 1. Ao reabrir o iPhone, a revisão 2 aparece. Se o iPhone também editou a revisão 1, o sistema preserva ambas para resolução.

## Terminal, VPS e Mac

Recomendo Go para CLI e API. Binários por plataforma e [SQLite sem cgo](https://pkg.go.dev/modernc.org/sqlite) simplificam a instalação. Swift reutilizaria o domínio Apple, mas exigiria validar o empacotamento e a integração SQLite nos três sistemas.

A CLI oferece `nota list`, `nota search`, `nota new` via editor ou entrada padrão, `nota show`, `nota edit`, `nota delete` com confirmação, `nota restore`, `nota status`, `nota sync` e `nota export` em Markdown puro. Oferecer `--json`, erros em stderr e códigos de saída previsíveis. Reservar 0 para sucesso, 1 para erro local, 2 para uso inválido, 3 para conflito e 4 para falha de sincronização explícita. Cancelamento ou ausência de mudança preserva a nota. Conferir a versão ao fechar o editor. Usar sincronização automática breve, sem processo residente.

No VPS, usar um serviço Go, HTTPS e SQLite persistente. Propor tokens revogáveis por dispositivo, Keychain nas plataformas Apple, Credential Manager no Windows e Secret Service no Linux quando disponível. Omitir conteúdo e credenciais dos logs. HTTPS protege o transporte. O administrador do VPS consegue ler as notas e o histórico. Gerar `<uuid>.md` por troca atômica. Edições diretas no espelho serão sobrescritas. Fazer [backup consistente](https://www.sqlite.org/backup.html) diário, criptografado e externo.

No [Mac futuro](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos), reutilizar os módulos Swift e os testes. Planejar SwiftUI com barra lateral, editor, menus, atalhos e janelas redimensionáveis. Usar AppKit conforme necessário. A proposta é dar à CLI e à interface bancos e identidades separados, sincronizados pelo mesmo protocolo.

## Marcos e testes de aceitação

1. **Voz no aparelho.** Validar pt-BR offline. Comparar Whisper se necessário e desabilitar a revisão se houver alterações de sentido.
2. **Ciclo mínimo.** Ditar, confirmar, sincronizar, editar na CLI e receber no iPhone. Corrigir o protocolo antes de avançar se houver perda ou duplicação.
3. **Recuperação.** Simular falhas e restaurar em ambiente isolado. Rever retenção e backups se houver divergências.

| Teste | Resultado esperado |
| --- | --- |
| Áudios de 10, 30 e 60 segundos em modo avião | Texto completo após preparação. Em repetições suficientes, medir latência mediana e p95, erros por palavra, memória e energia. |
| “Não pagar os R$ 1.500 antes de sexta. Perguntar à Ana se o host é o kvm02” | Rejeitar perda da negação, troca de valor, nome, prazo ou host e resposta à pergunta. |
| Permissão negada, ligação, pouca memória ou espaço, reinício | Teclado disponível, aviso contextual e recuperação dos segmentos finalizados. |
| VPS indisponível, resposta perdida e reenvio | Fila persistente e uma única revisão remota. |
| Edições simultâneas, exclusão e cliente antigo | Conflito recuperável, sem restauração automática de uma nota excluída. |
| Restaurar backup | Conferir integridade, textos, histórico, exclusões e espelho regenerado. |

## Decisões antes da prova de conceito

- Confirmar o iPhone e a versão do iOS usados na validação, incluindo a disponibilidade dos recursos de idioma.
- Decidir se o primeiro envio de uma nota de voz exige confirmação e se o áudio deve ser apagado após 24 horas. São sugestões ainda sem aprovação.
- Confirmar o recorte textual da CLI. Importar áudio acrescenta modelos e formatos. Gravar também exige permissões e captura por sistema.

As medições de voz continuam dependendo de validação em um iPhone físico.
