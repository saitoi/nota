<div align="center">

<img src="docs/imagens/icone.png" width="148" alt="Ícone do Nota: uma pessoa falando, com um lápis na mão">

# Nota

**Fale. O resto é texto.**

Notas de voz que viram Markdown no próprio iPhone, sem internet,<br>
e continuam no terminal pelo seu próprio servidor.

![iOS 26+](https://img.shields.io/badge/iOS-26%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-Liquid%20Glass-0A84FF?style=flat-square&logo=swift&logoColor=white)
![Python 3.9+](https://img.shields.io/badge/Python-3.9%2B-0A84FF?style=flat-square&logo=python&logoColor=white)
![Funciona offline](https://img.shields.io/badge/offline-primeiro-0A84FF?style=flat-square)
[![Licença GPLv3](https://img.shields.io/badge/licen%C3%A7a-GPLv3-0A84FF?style=flat-square)](LICENSE)

<br>

<img src="docs/imagens/lista.png" width="250" alt="Lista de notas agrupadas por dia">&nbsp;&nbsp;
<img src="docs/imagens/nota.png" width="250" alt="Nota aberta, com resumo e itens de marcar">&nbsp;&nbsp;
<img src="docs/imagens/revisar.png" width="250" alt="Revisão do resumo com um comentário opcional">

<sub>Telas com notas fictícias.</sub>

</div>

## O que ele faz

- **Grava e transcreve no aparelho.** O Whisper vai dentro do app. Funciona em modo avião e com a tela bloqueada.
- **Resume sem mandar nada para fora.** O modelo local da Apple sugere título, resumo, itens de marcar e categoria.
- **Acrescenta por voz.** Fale mais um trecho e o resumo é reorganizado, não só esticado.
- **Revisa o resumo.** Corrige a escrita e o que contradiz a sua fala. Se quiser, diga o que mudar: "a viagem é em maio", "tira o item do hotel".
- **Conversa com as suas notas.** Um assistente local, por texto ou voz, procura, cria e organiza.
- **Tem volta.** As mudanças automáticas trazem Desfazer, e cada nota guarda as versões anteriores.
- **Vai junto para o terminal.** A CLI `nota` grava, transcreve, resume e busca no Mac, no Linux e no Windows, e traz um servidor MCP para usar com assistentes.

## Como as peças se encaixam

```mermaid
flowchart LR
  F(("Sua voz")) --> I["iPhone<br>SwiftUI · SQLite<br>Whisper · Foundation Models"]
  I <-->|HTTPS| S["Seu servidor<br>Python · SQLite<br>cópia em Markdown"]
  S <-->|HTTPS| C["Terminal<br>CLI · MCP"]
```

Cada aparelho guarda as próprias notas e funciona sozinho. O servidor só serve para sincronizar: ele não roda nenhum modelo de IA. A conexão usa HTTPS, mas não há criptografia ponta a ponta, então quem administra o servidor consegue ler as notas.

| Pasta | O que tem |
| --- | --- |
| [`ios/`](ios/README.md) | App nativo para iPhone |
| [`desktop/`](desktop/README.md) | CLI e servidor MCP, só com a biblioteca padrão do Python |
| [`server/`](server/README.md) | API de sincronização, com Docker e Caddy |
| [`macos/`](macos) | Scripts para compilar o Whisper e validar o projeto |
| [`docs/`](docs) | Guia de instalação, manual da CLI, protocolo e registros do projeto |

## Comece

**No terminal**

```sh
python3 instalar_cli.py
nota --help
```

**No iPhone** (Mac com Xcode e iOS 26 ou posterior)

1. Compile o Whisper com `bash macos/preparar_whisper.sh CAMINHO_DO_WHISPER_CPP`.
2. Coloque um modelo multilíngue, como o `ggml-large-v3-turbo-q5_0.bin`, em `ios/Models`. Ele não vem no repositório: são cerca de 547 MiB.
3. Crie `ios/Local.xcconfig` com a linha `DEVELOPMENT_TEAM = SUA_EQUIPE`, abra `ios/Nota.xcodeproj` e rode no aparelho.

O resumo, a revisão e o assistente dependem do Apple Intelligence. Sem ele, gravar, transcrever e escrever continuam funcionando.

**Sincronização** (opcional): suba o [servidor](server/README.md) e crie um token para cada aparelho.

O passo a passo completo está no [guia de instalação](docs/Guia.md), e os comandos do terminal, no [manual da CLI](docs/Manual-CLI.md).

## Testes

```sh
python3 -B -m unittest discover -s tests
python3 -B -m unittest discover -s desktop/tests
bash macos/validar.sh   # compila e testa o app no simulador
```

## Licença

Copyright © 2026 Pedro Saito. Distribuído sob a [GNU GPL versão 3](LICENSE): você pode usar, estudar, mudar e redistribuir, desde que as versões que distribuir continuem abertas, sob a mesma licença. O programa vem sem garantia.

O Whisper (OpenAI) e o whisper.cpp são MIT; o FluidAudio é Apache 2.0.

---

<div align="center">
<sub>Projeto pessoal, feito para uso próprio.</sub>
</div>
