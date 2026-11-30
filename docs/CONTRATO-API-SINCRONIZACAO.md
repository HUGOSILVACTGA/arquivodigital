# Contrato da API de sincronização — Arquivo Digital

**Status:** especificação para implementação e revisão. Nenhuma função foi implantada.  
**Branch:** `desenvolvimento-sincronizacao`  
**Base:** Supabase Auth + Edge Functions + Postgres + Storage privado + agente Windows.

## 1. Princípios obrigatórios

1. O navegador nunca fala diretamente com o agente por uma porta aberta no Windows.
2. O agente inicia conexões HTTPS de saída para a API.
3. Cada agente só consulta e confirma operações do próprio `device_id`.
4. A chave `service_role` permanece exclusivamente no ambiente servidor das Edge Functions.
5. A API valida autorização do usuário e do dispositivo em cada operação.
6. Toda mutação é idempotente e auditável.
7. Nenhuma atualização baseada em revisão antiga pode sobrescrever silenciosamente uma versão mais nova.
8. A API não recebe nem executa SQL, PowerShell, shell commands ou caminhos absolutos arbitrários.
9. O Storage permanece privado; URLs assinadas são curtas e específicas para um único objeto/operação.
10. A indisponibilidade da nuvem não deve apagar nem corromper arquivos locais.

## 2. Separação dos dois tipos de identidade

### Usuário do sistema
- Autenticado pelo fluxo do Arquivo Digital.
- Login principal continua sendo nome de usuário + senha.
- A API resolve username para identidade Supabase Auth em serviço server-side.
- Email não deve ser exigido como nome de usuário nem inventado para contornar o fluxo.
- Cada ação originada pela interface é validada com o perfil, permissões e regras de grupo do usuário.

### Dispositivo/agente
- Identificado por `sync_devices.id`.
- Usa credencial individual, revogável e diferente da sessão do usuário.
- Não herda permissões administrativas do usuário que fez o pareamento.
- Só pode consultar fila, enviar resultados e reportar mudanças para seu próprio dispositivo/raízes.
- Não pode mudar o próprio dono, estado de aprovação, identidade ou revogação.

## 3. Endpoints propostos

Todos sob Supabase Edge Functions. Os nomes são contratos propostos; ainda não existem no projeto.

| Endpoint lógico | Chamador | Responsabilidade |
|---|---|---|
| `sync-device-pair` | Interface autenticada | Iniciar pareamento autorizado |
| `sync-device-approve` | Administrador | Aprovar/revogar dispositivo |
| `sync-agent-enroll` | Agente com código de uso único | Trocar código por credencial do dispositivo |
| `sync-agent-heartbeat` | Agente | Atualizar atividade e versão |
| `sync-agent-poll` | Agente | Reivindicar operações destinadas a si |
| `sync-agent-complete` | Agente | Confirmar operação e resultado |
| `sync-agent-report` | Agente | Enviar diferenças do disco e candidatos |
| `sync-file-transfer` | Agente | Obter autorização limitada para upload/download |
| `sync-conflict-resolve` | Interface autenticada | Resolver conflito após validar permissões |

O nome definitivo e o método HTTP poderão ser ajustados durante a implementação, mantendo as garantias deste contrato.

## 4. Fluxo de pareamento

1. Usuário autenticado solicita adicionar computador.
2. API verifica permissão administrativa ou política de registro definida pelo administrador.
3. API cria código aleatório de uso único, com validade curta, uso único e vínculo ao usuário/solicitação.
4. Administrador confirma o computador que está sendo pareado.
5. Agente envia código e identificador local.
6. API consome o código atomicamente, cria/ativa o dispositivo e emite credencial individual.
7. Agente protege a credencial no Windows (DPAPI sob a conta do serviço).
8. Código não pode ser reutilizado. Credencial deve ser revogável e rotacionável.

Não retornar token em logs, mensagens de erro, telemetria ou tela de auditoria.

## 5. Reivindicação de fila — poll

### Requisição conceitual

```json
{
  "device_id": "uuid-do-dispositivo",
  "agent_version": "1.0.0",
  "max_items": 10,
  "wait_seconds": 0
}
```

O identificador enviado deve coincidir com o dispositivo da credencial autenticada; não é confiável por si só.

### Regras do servidor

- Identificar o dispositivo pela credencial, não por um `device_id` arbitrário do corpo.
- Confirmar dispositivo ativo e raiz elegível.
- Reivindicar itens com transação atômica e lease com expiração.
- Não entregar item já concluído/cancelado ou reservado por outro lease válido.
- Limitar quantidade, tamanho do payload e frequência.
- Ordenar operações de forma que dependências de pasta/documento sejam respeitadas.
- Devolver somente payloads destinados àquele dispositivo.
- Se não houver operação, devolver lista vazia; o agente volta a consultar conforme backoff.

### Resposta conceitual

```json
{
  "operations": [
    {
      "id": "uuid-da-operacao",
      "idempotency_key": "chave-unica",
      "entity_type": "document",
      "entity_id": "uuid-do-documento",
      "operation_type": "download_file",
      "base_revision": 4,
      "target_revision": 5,
      "payload": {
        "root_id": "uuid-da-raiz",
        "relative_path": "2026/Fornecedor/documento.pdf",
        "expected_sha256": "64-caracteres-hexadecimais",
        "expected_size": 123456
      },
      "lease_expires_at": "timestamp-utc"
    }
  ]
}
```

A resposta real deve conter apenas os campos necessários para a operação e URLs assinadas quando necessárias; nunca credenciais administrativas.

## 6. Confirmação de operação — complete

O agente confirma com:
- ID da operação e chave de idempotência;
- estado final (`completed`, `retry` ou `failed`);
- revisão efetivamente aplicada;
- hash e tamanho efetivamente verificados;
- código de resultado estruturado;
- mensagem técnica sanitizada;
- timestamp do agente como informação auxiliar (o servidor registra seu próprio timestamp).

O servidor valida que a operação pertence ao dispositivo autenticado, que o lease é válido ou recuperável e que a confirmação corresponde ao comando. Não confiar apenas em `success: true`.

Uma confirmação repetida com a mesma chave deve retornar o resultado já gravado, sem repetir a mutação.

## 7. Relato de mudanças locais — report

O agente envia lotes limitados de diferenças:
- raiz lógica;
- caminho relativo normalizado;
- nome, tamanho, data de modificação;
- SHA-256 calculado;
- tipo de evento detectado;
- ID da operação de origem, se foi alteração feita pelo próprio agente;
- cursor/identificador de lote para retomar envio.

### Regra especial para arquivos novos

Arquivo novo encontrado no disco vira `sync_file_candidate` com estado `awaiting_review`. O endpoint:
- não cria documento ativo;
- não arquiva;
- não move;
- não remove;
- não faz upload definitivo para a biblioteca documental;
- pode verificar metadados e comparar hash para sugerir duplicidade.

A aprovação explícita pela interface inicia o fluxo de importação. A API verifica permissão `importar`, acesso à raiz e duplicidade candidata antes de criar o documento e autorizar a transferência.

### Arquivos conhecidos alterados ou removidos

A API compara hash/revisão com manifesto e documento central. Se a mudança for compatível, cria operação de atualização. Se houver divergência ou revisão concorrente, abre conflito e preserva ambas as versões.

## 8. Transferência de PDFs

- PDFs ficam no bucket privado `arquivo-documentos`.
- O agente não recebe permissão genérica para listar ou apagar o bucket.
- A API valida documento, dispositivo, operação, tamanho e hash esperado.
- Para upload, cria intenção de transferência vinculada à operação; URL assinada curta e restrita ao objeto.
- Para download, cria URL assinada de leitura para objeto específico.
- Após transferência, a API verifica hash/tamanho por meio do fluxo de confirmação e, quando necessário, valida o objeto no servidor.
- O nome/caminho no Storage é gerado pelo servidor, por exemplo `<document_uuid>/<nome-sanitizado>.pdf`.
- O agente nunca escolhe um caminho Storage arbitrário.
- A política de 50 MB atual deve ser revisada antes de aceitar arquivos maiores; não elevar limite sem testar memória, timeout e retomada.

## 9. Mutação de documento e controle de revisão

A API deve executar numa transação:
1. validar identidade e permissão;
2. bloquear/ler documento atual;
3. comparar `base_revision`;
4. aplicar metadados/estado permitidos;
5. incrementar `revision` no servidor;
6. registrar histórico/auditoria;
7. criar operações de saída para os dispositivos relevantes;
8. confirmar a transação.

A coluna `documents.revision` adicionada no rascunho SQL **não se incrementa sozinha**. A implementação deverá criar uma função/trigger controlado ou fazer todas as mutações por uma camada transacional única. Não aceitar revisão enviada pelo cliente como valor autoritativo.

## 10. Autorização e grupos

- Preservar inicialmente a regra já existente: documento sem grupo continua acessível a usuário ativo com permissão `visualizar`.
- Documento com grupo exige participação no grupo, salvo administrador conforme a regra atual.
- Não confiar em botão oculto ou validação JavaScript.
- Para cada documento, validar permissão de ação específica: visualizar, importar, editar, arquivar, excluir, backup e pastas.
- Para operações em lote, validar cada item individualmente.
- O agente não concede acesso ao conteúdo; apenas materializa no disco local documentos que a API autorizou para aquele dispositivo/usuário.

## 11. Limites, erros e respostas

- `400`: payload inválido ou tipo de operação desconhecido.
- `401`: credencial ausente/inválida.
- `403`: usuário/dispositivo sem autorização ou revogado.
- `404`: recurso não acessível (evitar revelar existência de documentos sem permissão).
- `409`: revisão divergente, colisão ou conflito.
- `410`: código de pareamento/lease expirado.
- `413`: payload/arquivo acima do limite.
- `429`: limite de chamadas excedido.
- `5xx`: falha transitória; agente preserva dados e tenta novamente com backoff.

Respostas de erro não devem revelar tokens, SQL, stack traces, nomes de outros usuários ou dados de documentos sem autorização.

## 12. Funções transacionais que precisam existir

Implementar no servidor, após revisão do schema:
- `register_sync_device`: validar e concluir enrollment;
- `claim_sync_operations`: reivindicar lote com lease e isolamento por dispositivo;
- `complete_sync_operation`: confirmar idempotentemente;
- `record_sync_report`: gravar diferenças/candidatos com validação de raiz;
- `apply_document_mutation`: comparar revisão, mutar documento e gerar histórico/outbox;
- `approve_sync_candidate`: validar aprovação e criar fluxo de importação;
- `resolve_sync_conflict`: aplicar resolução escolhida, com nova revisão;
- `revoke_sync_device`: revogar credencial e impedir novos comandos.

As funções devem ter `search_path` fixo, validar `auth.uid()` quando chamadas por usuário, privilégios EXECUTE mínimos e não aceitar identificadores de ator/owner sem validação server-side.

## 13. Pontos de revisão encontrados no SQL preliminar

Antes de executar a migração:
1. `documents.revision` precisa de incremento garantido no servidor; o simples `ADD COLUMN` não implementa isso.
2. `sync_file_manifest.root_id` e `device_id` precisam ser comprovadamente do mesmo dispositivo. Recomenda-se FK composta ou validação transacional.
3. `sync_file_candidates.root_id` e `device_id` precisam da mesma validação.
4. Os caminhos relativos devem ser validados no agente e também no endpoint; constraints no banco podem bloquear formatos obviamente inválidos, mas não substituem validação Windows.
5. A policy de leitura das tabelas de sincronização deve ser revista para evitar vazamento de nomes/caminhos entre dispositivos; a visão administrativa deve ser intencional.
6. A tabela de operações não deve permitir que clientes comuns insiram, alterem estado, mudem lease ou confirmem comandos.
7. A migração deve definir grants explícitos e testar privilégios herdados/default privileges, não apenas RLS.
8. O limite de 50 MB do bucket e a forma de transferência devem ser tratados antes de habilitar sincronização de PDFs grandes.

## 14. Ordem recomendada de implementação

1. Fechar e testar o schema SQL em projeto de desenvolvimento.
2. Implementar autenticação username/senha server-side compatível com o login atual.
3. Implementar enrollment, identidade, rotação e revogação do agente.
4. Implementar fila/lease/complete com testes de idempotência.
5. Implementar transferências privadas de PDF.
6. Implementar relatório de mudanças e candidatos aguardando aprovação.
7. Integrar mutações da interface web com outbox transacional.
8. Implementar serviço Windows e reconciliador.
9. Testar conflitos, falhas, reinícios e segurança em cópia de dados.
10. Só então habilitar sincronização real em ambiente controlado.
