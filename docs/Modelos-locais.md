# Modelos locais

O banco e a edição funcionam sem modelos. Preparar um motor e baixar seus arquivos requer conexão uma vez; a inferência usa os arquivos locais. Não há fallback para API remota. O áudio nunca faz parte da sincronização. O VPS pode executar a CLI e seus motores locais, mas o serviço HTTP não executa IA nem recebe gravações.

## Whisper

Origem: [whisper.cpp](https://github.com/ggml-org/whisper.cpp), versão `v1.9.6`, licença MIT. O modelo multilíngue `base` usado nesta máquina ocupa aproximadamente 141 MiB. Para Mac e VPS, recomenda-se `large-v3-turbo-q5_0` (547 MiB), que errou bem menos em pt-BR na comparação registrada em [Iteração local](Iteracao-local.md). O app iOS usa qualquer `ggml-*.bin` colocado em `ios/Models`. Seu download vem do repositório [ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp), utilizado pelo script oficial do projeto. O aplicativo proprietário Whisper Notes não é uma dependência.

Depois de obter e extrair a versão oficial, na pasta do código do Whisper:

```sh
bash models/download-ggml-model.sh base
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_TESTS=OFF
cmake --build build --target whisper-cli -j 4
```

Passe `--whisper /caminho/whisper.cpp/build/bin/whisper-cli` e `--model /caminho/whisper.cpp/models/ggml-base.bin` à CLI. A compilação estática evita depender de bibliotecas privadas que não estejam no caminho de execução. Nesta máquina, a instalação já existente em `~/.local/share/nota-whisper` usou bibliotecas dinâmicas e recebeu um RPATH relativo a `../lib` no próprio executável, sem alterar ferramentas globais.

Para iOS, na raiz do Nota:

```sh
bash macos/preparar_whisper.sh /caminho/whisper.cpp
mkdir -p ios/Models
bash models/download-ggml-model.sh large-v3-turbo-q5_0   # na pasta do whisper.cpp
cp /caminho/whisper.cpp/models/ggml-large-v3-turbo-q5_0.bin ios/Models/
bash macos/validar.sh --abrir
```

O script produz um XCFramework estático para iPhone arm64 e simulador arm64/x86_64. Modelo e licença ficam nos recursos do app; não precisam ser baixados no telefone. Os binários gerados são ignorados pelo Git e não constam do ZIP original. O iOS prefere Whisper quando esse recurso está presente; sem ele, a implementação mantém o reconhecimento local da Apple, sujeito aos recursos de idioma instalados. Não há reconhecimento remoto automático.

O iOS serializa inferências, converte trechos recuperáveis para mono/16 kHz e reconhece lotes de aproximadamente 30 segundos, liberando o contexto ao concluir. Não concatena gravações inteiras na memória para Whisper. A qualidade do modelo base ainda não foi aprovada: a fala sintética de teste teve erros em nomes, prazo e termos técnicos. É necessário comparar voz real e, se preciso, um modelo maior antes de confiar em ditados importantes.

## Título e resumo

No iPhone, Foundation Models usa `SystemLanguageModel.default`, verifica disponibilidade e pt-BR, e mantém a transcrição editável se o modelo não estiver pronto. No Mac, `bash macos/preparar_resumo.sh` compila o mesmo tipo de integração. Foundation Models da Apple não é um motor portátil para Linux.

A alternativa explícita para Mac e Linux usa [llama.cpp](https://github.com/ggml-org/llama.cpp), licença MIT, e [Qwen3-0.6B-GGUF](https://huggingface.co/Qwen/Qwen3-0.6B-GGUF). A integração atual formata a entrada para Qwen3, não para modelos GGUF arbitrários. A versão testada de llama.cpp é o commit `6a72ead8115d17ffe8d37bd32d49cd1135548f96`; o arquivo do modelo é `Qwen3-0.6B-Q8_0.gguf`, aproximadamente 610 MiB. Obtenha-os dessas origens oficiais e execute:

```sh
bash desktop/preparar_llama.sh /caminho/llama.cpp
nota summarize ID --backend llama --model /caminho/Qwen3-0.6B-Q8_0.gguf
nota summarize ID --accept
```

O script instala o motor no perfil do usuário, sem sudo, servidor residente ou publicação. Não baixa modelos. O executável desta versão chama-se `llama-completion`. A saída precisa conter JSON completo; o marcador final conhecido desse executável é removido, mas texto inesperado e JSON truncado são rejeitados. Variáveis do motor capazes de ativar logs ou downloads não são herdadas. O texto entra por arquivo temporário privado, nunca por argumento de processo; a pasta temporária é removida ao terminar.

O resumo tem limite explícito de 6.000 caracteres de entrada. A proposta fica local até ser aceita. Aceitar cria Markdown com resumo primeiro e transcrição integral depois, preservando histórico; isso mantém compatibilidade com o protocolo v1. Uma edição concorrente bloqueia aceitar uma proposta desatualizada. A validação estrutural não prova fidelidade semântica: confira nomes, números, negações e prazos antes de aceitar.

O motor portátil foi compilado e exercitado no Mac; execução em VPS Linux e Windows ainda exige validação nesses sistemas. O modelo da Apple depende das condições reais de cada aparelho, não apenas da versão do SDK.
