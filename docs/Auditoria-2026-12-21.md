# Auditoria do app Nota (iOS), 21/12/2026

Três juízes trabalharam em duas rodadas. Na primeira, cada um auditou sozinho. Na segunda, cada um leu os
relatórios dos outros e respondeu com concordo, discordo ou ajusto.

- **Performance**
- **Usabilidade**
- **Visual (iOS 26 / Liquid Glass)**

Eles leram só o código e capturas com notas fictícias, sem nenhum dado real. Nada foi alterado no app.
Os relatórios completos de cada juiz estão no scratchpad da sessão
(`/private/tmp/claude-501/s/672282802258/scratchpad/auditoria/`).

## Consenso: 12 melhorias

Todos os itens abaixo aparecem na lista final dos três juízes. A ordem segue a prioridade combinada.

| # | Melhoria | Áreas | Esforço |
|---|----------|-------|---------|
| 1 | Desfazer em toda exclusão e deslize com sentido único | Usab., perf. | M |
| 2 | Apagar várias notas pela seleção | Usab. | P |
| 3 | Busca nativa recolhível, num ramo único | Usab., visual, perf. | P |
| 4 | Instalar build otimizado em vez de Debug | Perf. | P |
| 5 | Assistente leve e claro | Perf., usab., visual | P |
| 6 | Whisper carregado enquanto o painel está aberto, com prioridade | Perf., usab. | M |
| 7 | Vidro correto embaixo | Visual | P |
| 8 | "Todas ⌄" sempre como título | Usab., visual | P |
| 9 | Lista e editor sem trabalho repetido | Perf. | M |
| 10 | Tela da nota e tarefas mais claras | Visual, usab. | P |
| 11 | Ajustes e textos sem jargão | Usab., visual | P |
| 12 | Sincronização mais barata | Perf. | P |

### 1. Desfazer em toda exclusão e deslize com sentido único
- Hoje o deslize completo para a direita conclui uma tarefa, mas exclui qualquer outra nota. A exclusão é
  silenciosa, e o assistente apaga sem confirmar.
- Proposta:
  - O deslize para a direita só conclui, e só em tarefas. O deslize para a esquerda é o único que exclui.
  - Toda exclusão (lista, nota, seleção, assistente) mostra um toast "Movida para Excluídas · Desfazer".
  - O balão do assistente também oferece Desfazer. Apagar uma categoria guarda quais notas estavam nela,
    para poder desfazer.
  - O assistente não cria categoria nova sem o pedido explícito de "nova categoria", porque um erro de
    transcrição viraria uma categoria.
- Isso mantém o assistente proativo, mas com uma rede de segurança.

### 2. Apagar várias notas pela seleção
- A lixeira entra no lugar da etiqueta, e a categoria vai para um "…".
- Todas as notas são apagadas de uma vez, numa única gravação no banco.

### 3. Busca nativa recolhível, num ramo único
- `.searchable` fica sempre presente, em `navigationBarDrawer(.automatic)`. A busca aparece ao puxar a lista e
  some ao rolar.
- Saem a regra "mais de 4 notas" e o gesto próprio de puxar, porque o gesto nativo já faz isso.
- A lista deixa de ser recriada e para de perder a posição de rolagem.

### 4. Instalar build otimizado em vez de Debug
- O `renovar.sh` instala o build Debug, sem otimização (`-Onone`). Parse, ordenação e BM25 rodam várias vezes
  mais devagar.
- Proposta: um build otimizado assinado com a mesma conta gratuita. A preparação de testes continua atrás de
  um flag próprio.

### 5. Assistente leve e claro
- A tela inicial é redesenhada cerca de 10 vezes por segundo enquanto o assistente ouve, porque observa o
  nível do microfone.
- Proposta:
  - Tirar a observação da tela inicial. Só as barras de voz observam o nível do microfone.
  - Mostrar "Não ouvi nada" e dar um toque háptico ao começar e ao parar de ouvir.
  - Trocar "Fazendo…" por "Pensando…" e tirar o vermelho de "Ouvindo…" (só as barras ficam coloridas).
  - Alinhar as alturas do ✕ e da cápsula.
  - Não preparar o modelo de novo ao fechar o painel.
  - Usar uma única sessão de áudio (`.playAndRecord`) para gravar e falar.

### 6. Whisper carregado enquanto o painel está aberto, com prioridade
- Hoje cada fala recarrega os 547 MB do Whisper e entra na fila atrás da transcrição de uma nota.
- Proposta:
  - Manter o modelo carregado enquanto o painel estiver aberto, e cerca de 60 s depois.
  - O assistente passa à frente da fila de notas.
  - Se uma nota estiver sendo transcrita, mostrar "Terminando a transcrição de uma nota…".
  - Alternativa a medir: o `SpeechAnalyzer` da Apple em streaming, só para os comandos.

### 7. Vidro correto embaixo
- Hoje os botões de vidro distorcem a última linha da lista, e o painel do assistente usa um véu sólido.
- Proposta:
  - `safeAreaBar` mais `scrollEdgeEffectStyle(.soft)` e `GlassEffectContainer` na barra normal e no painel.
  - Se os balões precisarem de contraste, um véu de material em gradiente no lugar do fundo opaco.

### 8. "Todas ⌄" sempre como título
- O topo hoje fica vazio enquanto nenhuma nota tem categoria, e o filtro some.
- Proposta: "Todas ⌄" sempre visível, porque Tarefas e Registros sempre existem. No menu, esconder as
  categorias sem notas.

### 9. Lista e editor sem trabalho repetido
- Cache por versão de cada nota, com data, categoria, título, linha-resumo e texto de busca. Hoje cada render
  reprocessa o texto de todas as notas.
- A lista filtrada é calculada uma vez por render, e a busca ganha um debounce curto.
- O editor guarda um rascunho e grava com debounce. Hoje cada tecla grava no banco com fsync e redesenha a
  tela inicial.

### 10. Tela da nota e tarefas mais claras
- Um seletor segmentado fixo "Resumo | Transcrição" substitui o rótulo em caixa alta e o botão de largura
  variável.
- Bolinhas e checkboxes ficam numa coluna única, com toque de 44 pt e rótulo de acessibilidade com o texto do
  item.
- Na lista, as tarefas ganham um círculo tocável à direita para concluir. O "concluída" usa sempre o azul do
  app.

### 11. Ajustes e textos sem jargão
- Os toggles valem na hora. O servidor ganha um botão "Conectar" e sai o "Salvar" geral.
- O sucesso da sincronização vira toast, e o alerta fica só para erro, com título claro.
- "Sincronizar agora" fica escondido enquanto a sincronização estiver desligada.
- Textos:
  - "Whisper large-v3-turbo-q5_0" vira "Transcrição offline pronta";
  - "Banco indisponível" vira "Não foi possível abrir suas notas";
  - "VPS" e "Token" viram "Servidor pessoal" e "Chave de acesso";
  - plural certo ("1 selecionada", "3 selecionadas");
  - rodapés de uma frase.

### 12. Sincronização mais barata
- A conferência de mídia passa a usar só a lista da pasta. Hoje cada sincronização abre todos os trechos de
  áudio.
- Não sincronizar de novo no foreground se a última teve sucesso há menos de 60 s.
- Abrir o áudio para tocar fora da thread principal.

## Para depois (consenso de que valem, mas com menos prioridade)
- Cabeçalhos de dia em `.subheadline.semibold` secundário, com espaçamento mais compacto.
- VoiceOver no assistente: anunciar os estados e começar a ouvir só depois de um toque.
- Respeitar Reduzir Movimento.
- Podar a tabela `history` a 30 versões por nota.
- Índice BM25 em cache.
- Imagens do editor com cache.
- Animar a abertura do painel a partir do ✨ (glass morph).
- Simplificar o ícone em camadas no Icon Composer.

## A confirmar no iPhone
- Suspeita do juiz de performance: o Whisper usa a GPU, e o iOS não permite GPU em segundo plano. Teste:
  gravar, parar e bloquear a tela logo em seguida. Se a transcrição falhar, ela passa a usar a CPU em segundo
  plano ou espera o app voltar.

## Divergências resolvidas no debate
- **Topo vazio:** o juiz visual queria esconder a barra. Cedeu para "Todas ⌄" sempre visível, que resolve
  as duas coisas.
- **Busca:** não havia conflito real. É a mesma correção vista de três ângulos.
- **Ajustes:** o juiz de performance vetou salvar a cada tecla nos campos de texto. Ficou assim: os toggles
  valem na hora e o servidor usa o botão "Conectar".
- **Feedback do assistente contra latência:** os dois entram. O feedback (item 5) é barato, mas só o
  item 6 encurta a espera.
- **Barra inferior como toolbar nativa:** adiada. Arrisca o botão de microfone e os estados de gravação e
  seleção. O item 7 resolve o visual com pouco risco.
