# Nota · Contrato HTTP v1

Um usuário, vários tokens individuais. A URL configurada é a origem sem barra final. HTTPS obrigatório, com HTTP apenas para localhost, 127.0.0.1 ou [::1] em testes locais. Nenhum redirecionamento autenticado. Autenticação em cada chamada a /v1 com `Authorization: Bearer TOKEN`. JSON UTF-8. Datas RFC3339 UTC em strings com segundos inteiros ("2026-12-20T12:30:00Z"). UUID v4 canônico em string, aceitar caixa alta ou baixa, servidor devolve minúsculas. Versões, base e cursores são inteiros. Limites em bytes UTF-8, título 1024, texto 1048576, corpo JSON 8 MiB. Campos extras nas respostas são ignorados. Nunca enviar áudio ou uma propriedade separada para original/sugestão.

## Operação

POST /v1/operations com um único objeto por requisição. Exemplo de criação.

```json
{"opId":"52452b0a-6f13-4310-963c-84b9ec169431","id":"97056c52-0d60-4114-bdc9-f4b5ccc08aeb","base":0,"title":"Rascunho","body":"Dizer oi","deleted":false}
```

A base 0 cria. Toda nova alteração usa a versão remota conhecida. A exclusão mantém título e texto no histórico, com deleted=true. Para restaurar, envie deleted=false usando a versão atual e o conteúdo desejado. O servidor atribui updatedAt, incrementa rev por nota e guarda o par opId/resultado de modo atômico. Resposta 200 inclusive em reenvio idêntico. Valores a seguir representam a forma canônica de uma nota.

```json
{"note":{"id":"97056c52-0d60-4114-bdc9-f4b5ccc08aeb","rev":1,"title":"Rascunho","body":"Dizer oi","deleted":false,"updatedAt":"2026-12-20T12:30:00Z"}}
```

Base divergente retorna HTTP 409 {"error":"conflict","note":NOTA_ATUAL}. Base maior que zero para ID inexistente retorna 409 {"error":"unknown_note"} e preserva a fila local. Reutilizar opId com outro conteúdo retorna 409 {"error":"op_id_reused"}. Outros erros seguem {"error":"codigo"}. 400, 401, 413, 415, 500 não confirmam nada.

## Leitura

GET /v1/changes?cursor=0&limit=50 retorna 200 {"notes":[NOTA_1,NOTA_2],"cursor":2,"hasMore":false}. A primeira página começa em 0. Ordem crescente de alteração global, preservando todas as revisões e exclusões, podendo incluir mais de uma alteração da mesma nota. Salvar lote e cursor juntos. Ignorar revisões já conhecidas sem regredir estados. Limite entre 1 e 100. Cursor à frente do servidor retorna 409 {"error":"cursor_invalid"}. Não descartar alterações locais. GET /healthz é público, sem conteúdo pessoal.

## Conflitos e falhas

Enviar pendências antes de puxar. Persistir opId e conteúdo imutável antes do envio. Se surgir edição durante o envio, salvar a nova versão separadamente e só enviá-la com outro opId e base atualizada após o aceite do primeiro. Em queda, repetir exatamente a operação pendente. Uma opção para conflito é preservar uma cópia local independente, com novo UUID, título de conflito e versão local mesmo na edição contra exclusão. Neste caso, deixar a versão do servidor no ID original e a cópia visível ao usuário, inclusive quando a versão local marcava exclusão, informando a intenção. Não descartar dados em falha. Não misturar servidores diferentes sem confirmação.
