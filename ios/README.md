# Nota no iPhone

Abra `Nota.xcodeproj` no Xcode 26 ou posterior e selecione o esquema compartilhado **Nota**. O alvo requer iOS 26 e usa Swift em modo de linguagem 5. Os frameworks são do sistema. O projeto inclui o aplicativo e o alvo **NotaTests**, sem pacote ou gerador adicional.

Para verificar no Mac, execute `bash macos/validar.sh --abrir` na raiz do projeto. Para instalar no iPhone pessoal, selecione o dispositivo e a sua equipe em **Signing & Capabilities**, mantenha a assinatura automática e execute com **Run**. Se necessário, substitua o identificador inicial `pessoal.nota.iphone` por um identificador seu e conserve o mesmo nas atualizações. Evite apagar o aplicativo. A cópia local, os rascunhos, as sugestões e os áudios ficam fora do backup do sistema.

## Uso

- A barra de baixo traz **Ajustes** à esquerda e, à direita, **Opções** (•••), busca, assistente e microfone. **Opções** reúne nova nota de texto, seleção, sincronização manual, categorias e excluídas. A lupa troca a barra pelo campo de busca.
- Em **Ajustes › Transcrição**, use **Baixar português do Brasil** com conexão, se o botão aparecer. O app consulta o suporte e os recursos instalados em pt-BR. Escolhe o SpeechTranscriber ou o DictationTranscriber local quando disponível. A revisão automática é opcional e depende separadamente do Apple Intelligence.
- Toque no microfone no canto inferior direito. Conceda a permissão de uso e fale. O cronômetro acompanha a gravação. O botão no mesmo local para e inicia a transcrição. Cancelar com confirmação move a gravação para **Excluídas**. Dentro de uma nota resumida, o microfone com **+** acrescenta uma fala: a transcrição ganha o trecho e o resumo é reorganizado no aparelho, com **Desfazer** e a versão anterior no histórico. Itens marcados e imagens não mudam; se algo se perderia, os itens novos só entram no fim. Em ••• › **Revisar resumo**, o app corrige o português e a formatação do resumo e o que contradiz a transcrição, também com **Desfazer**. Antes de revisar, um comentário opcional diz o que mudar ("a viagem é em maio", "tira o item do hotel"); ele vale mais que a transcrição. O título e a linha da lista só mudam se o resumo novo os desmentir, se tiverem erro de escrita ou se o comentário pedir.
- Toque na nota para escrever, inclusive durante a transcrição. Cada alteração é gravada no SQLite. A indicação **Salvo no aparelho** passa para **Sincronizado** após o aceite da versão atual. Use **Confirmar texto** uma vez em cada nota de voz para liberar o texto atual e as edições seguintes. A confirmação independe da configuração do servidor.
- O menu do editor permite revisar, exportar Markdown, abrir versões anteriores e excluir. A comparação mostra o texto atual e a sugestão integral, além da entrada quando a versão mudou. O filtro local recusa várias omissões, mudanças de números, nomes e identificadores. É uma heurística. Confira o sentido antes de aceitar. **Ver original** permite recuperar a transcrição como outra versão.
- Uma ligação ou a saída do app da tela interrompe a captura. Os arquivos CAF são fechados a cada cinco segundos aproximadamente. Após reinício inesperado, confira os trechos e tente transcrever de novo. O último trecho em escrita pode ficar incompleto. Gravações longas precisam de espaço para uma cópia temporária de processamento. Só **Apagar áudio**, após confirmação, apaga os trechos gravados. Mover para Excluídas mantém esses arquivos.

## Sincronização

No servidor, gere uma credencial individual para o iPhone. Em **Ajustes › Servidor pessoal**, preencha a origem HTTPS sem caminho e o token e toque em **Conectar**. Confira o endereço antes de autorizar. Para testes no simulador, use a origem HTTP de loopback do Mac. No telefone físico, localhost se refere ao próprio iPhone.

A origem fica vinculada ao banco local. O token fica nas Chaves deste dispositivo. Desativar a sincronização ou remover o token mantém a fila. A conexão usa HTTPS sem seguir redirecionamentos autenticados. O administrador do VPS pode ler o texto confirmado e o histórico. A transcrição bruta não acompanha a nota em campo separado. Se você confirmar o texto sem alterações, essas palavras serão o corpo da nota.

O registro da nota e suas operações ficam juntos na mesma transação. Digitação contínua atualiza a próxima versão ainda não enviada. Antes do envio, o app congela a operação e seu UUID. Se a resposta se perder, a mesma operação é repetida. Uma edição posterior aguarda em outra operação com a base seguinte. O app aplica cada página e o cursor juntos, ignora versões antigas e respeita exclusões. Em conflito, confira os dois textos e escolha uma versão ou combine os conteúdos. A resolução local usa a revisão do servidor como nova base.

O app tenta sincronizar na abertura, ao voltar ao primeiro plano, após uma pausa na edição e ao recuperar conectividade em uso. O segundo plano só oferece uma oportunidade breve. Com o app encerrado, a fila aguarda a reabertura.

## Validação

O alvo XCTest inclui casos de consentimento, recuperação, operações repetidas, conflitos, histórico, Markdown, revisão e montagem de áudio sintético. Execute **Product > Test** no simulador. Siga [o roteiro físico](../docs/Validacao.md) no iPhone, inclusive em modo avião. A disponibilidade e a qualidade dos recursos em português dependem do sistema e do aparelho.

Referências da Apple sobre [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer), [ditado local](https://developer.apple.com/documentation/speech/dictationtranscriber), [modelos de idioma](https://developer.apple.com/documentation/speech/assetinventory) e [Foundation Models](https://developer.apple.com/documentation/foundationmodels).
