# Arquivo Digital — plano de arquitetura da sincronização

## Objetivo

Evoluir o Arquivo Digital sem danificar a versão atual, mantendo compatibilidade com Windows 10, Windows 11 e Windows Server. O administrador poderá escolher uma pasta raiz do Windows para armazenar os PDFs organizados.

A sincronização deve funcionar mesmo quando o navegador estiver fechado, desde que o computador que hospeda a pasta e o serviço de sincronização estejam ligados e conectados.

## Estado atual observado no index.html

- Os documentos e PDFs são armazenados principalmente no IndexedDB `arquivo-docs-v1`.
- Os usuários, permissões e auditoria locais ficam no IndexedDB `arquivo-digital-auth-v1`.
- O acesso a pastas físicas usa File System Access API (`showDirectoryPicker`), que depende do navegador, de autorização do usuário e da sessão aberta.
- As ações de arquivar, restaurar e excluir atualizam o banco local; algumas também copiam ou removem arquivos quando a pasta do navegador está autorizada.
- Portanto, o mecanismo atual não é um serviço de sincronização permanente e não detecta de forma confiável alterações externas feitas nas pastas enquanto o navegador está fechado.

## Arquitetura proposta

### 1. Aplicação web

- Continua sendo a interface de trabalho dos usuários.
- Usa Supabase Auth, banco PostgreSQL, RLS e Storage privado para o modo multiusuário.
- Registra operações de arquivo e pasta em uma fila persistente no banco.
- Mostra estado de sincronização: aguardando, em andamento, sincronizado, conflito ou erro.
- Não recebe credenciais administrativas do Supabase nem tenta acessar diretamente o disco do servidor.

### 2. Agente Windows universal

- Serviço em segundo plano, implementado como .NET Worker Service, distribuído preferencialmente como executável autocontido para reduzir dependências na instalação.
- Compatível com Windows 10, Windows 11 e Windows Server dentro dos requisitos mínimos da versão do .NET escolhida.
- Instalado e configurado uma vez por computador que hospede uma pasta sincronizada.
- O administrador seleciona a pasta raiz, por exemplo `D:\Arquivo Digital`, e pode cadastrar mais de uma raiz se o projeto exigir.
- Usa FileSystemWatcher para resposta rápida e varreduras periódicas para reconciliação, pois eventos do sistema de arquivos podem ser perdidos ou agrupados.
- Comunica-se com a nuvem por HTTPS de saída; não exige abrir uma porta pública no Windows.
- Mantém fila local persistente para continuar após queda de internet ou reinicialização.
- Reporta execução e resultado de cada operação; não marca como sincronizado antes de conferir o resultado no disco.

### 3. Banco e Storage

Entidades adicionais a projetar, sem executar SQL ainda:

- `sync_devices`: identidade, estado, versão e última comunicação de cada agente.
- `sync_roots`: pastas raiz configuradas e seus dispositivos.
- `sync_operations`: fila durável de comandos com identificador idempotente, ação, documento, origem, destino, revisão e tentativas.
- `sync_file_manifest`: relação entre documento, dispositivo, raiz, caminho relativo, tamanho, SHA-256 e última revisão sincronizada.
- `sync_conflicts`: divergências detectadas, versões envolvidas e estado de resolução.

Os PDFs ficam no bucket privado do Supabase Storage. O banco guarda metadados, hashes e referências; o agente transfere os binários diretamente entre Storage e disco, sem trafegar PDF dentro de linhas do PostgreSQL.

## Fluxo de sincronização

### Ação iniciada no Arquivo Digital

1. A aplicação valida a permissão do usuário e grava a alteração de metadados e uma operação de sincronização durável.
2. O agente recebe a operação por Supabase Realtime quando disponível e também consulta a fila periodicamente como mecanismo de recuperação.
3. O agente valida o dispositivo, a raiz e a revisão esperada.
4. Executa a cópia, criação de pasta, renomeação, movimentação ou envio à lixeira de forma segura.
5. Confere existência, tamanho e SHA-256 quando aplicável.
6. Registra confirmação ou erro. A interface só apresenta sincronização concluída depois da confirmação.

### Alteração feita diretamente no Windows

1. O agente detecta evento do FileSystemWatcher.
2. Agrupa eventos transitórios e verifica se o arquivo terminou de ser gravado.
3. Calcula SHA-256 e compara com o manifesto conhecido.
4. Identifica adição, alteração, renomeação, movimentação ou exclusão.
5. Envia o novo conteúdo ao Storage quando necessário e atualiza os metadados/manifesto por operação autorizada.
6. Se não conseguir identificar o documento com segurança, envia para uma área de revisão/conflito em vez de sobrescrever ou apagar dados.

## Regras de segurança e integridade

- Nunca colocar `service_role` ou segredo administrativo no HTML, navegador ou instalador distribuído.
- A identidade do agente deve ser própria, revogável e limitada ao dispositivo/raízes autorizados; operações privilegiadas serão mediadas por endpoint seguro (por exemplo, Supabase Edge Function) com validação explícita.
- RLS continua sendo aplicada para usuários humanos. O agente não deve simular um usuário administrador.
- Toda operação terá ID idempotente, revisão esperada, tentativas, timestamps e resultado.
- Não usar nome do arquivo como identidade. A associação é feita por UUID do documento e manifesto.
- SHA-256 e tamanho são usados para detectar conteúdo diferente; hashes iguais não autorizam apagar registros duplicados.
- Conflitos entre alterações simultâneas preservam ambas as versões e exigem resolução explícita.
- Exclusão comum significa mover para a lixeira/tombstone. Exclusão física só ocorre por política explícita e auditada.
- A primeira vinculação de uma pasta existente será precedida por inventário e prévia; nunca executar uma importação ou espelhamento destrutivo automaticamente.
- Eventos do FileSystemWatcher não são garantia de entrega; varreduras de reconciliação com manifesto são obrigatórias.
- A sincronização é de baixa latência (normalmente segundos), não uma promessa de tempo instantâneo absoluto. Quedas de rede e arquivos em uso podem atrasar a conclusão.

## Etapas de implementação

1. **Preservação e inventário:** manter `main` intacta; desenvolver somente na branch `desenvolvimento-sincronizacao`; mapear ações e modelo de dados atuais.
2. **Correções de segurança Supabase:** revisar RLS, permissões, identidade do usuário e fluxo de bootstrap antes de habilitar escrita multiusuário.
3. **Modelo de sincronização:** desenhar e revisar SQL de dispositivos, raízes, fila, manifesto e conflitos; só executar após aprovação e backup.
4. **Agente Windows:** criar serviço, configuração de pasta, identidade do dispositivo, fila local, monitoramento e reconciliação.
5. **Integração web:** adaptar operações existentes para criar comandos e exibir estados, preservando o modo local durante a transição.
6. **Migração/importação:** importar backups com prévia, deduplicação segura e preservação de arquivados, pendentes, lixeira, histórico, usuários e aprendizado.
7. **Testes:** validar múltiplos PCs, perda de internet, reinício, arquivo em uso, renomeação externa, alteração simultânea, permissões, duplicados e restauração.
8. **Publicação:** somente após testes e aprovação, preparar merge para `main` e plano de retorno.

## Decisões ainda abertas

- Política para arquivos novos colocados diretamente na pasta: importar automaticamente para uma área de entrada ou exigir confirmação.
- Política de nomes/pastas físicos e como mapear pastas existentes para o catálogo do sistema.
- Se uma raiz será compartilhada por vários PCs via rede ou se cada PC terá uma cópia local.
- Regras de retenção da lixeira e de exclusão física.
- Versão mínima suportada do Windows/.NET, a confirmar antes de empacotar o agente.

## Limite desta etapa

Este documento registra o desenho proposto. Nenhuma tabela nova foi criada, nenhum SQL foi executado e nenhum comportamento do sistema foi alterado nesta etapa.


## Decisão confirmada — arquivos externos detectados no disco

Em 30/11/2026, foi confirmada a regra de que arquivos colocados diretamente na pasta sincronizada do Windows **não entram automaticamente** no cadastro do Arquivo Digital.

Comportamento obrigatório do agente:
1. Detectar arquivos novos ou alterados por meio do monitoramento do diretório e da reconciliação periódica.
2. Registrar esses itens numa área própria da aplicação, denominada **“Arquivos aguardando importação”**.
3. Exibir informações suficientes para revisão (nome, caminho relativo, tamanho, data e, quando calculado, hash).
4. Verificar candidatos a duplicidade antes de permitir a importação, sem apagar nem descartar automaticamente arquivos ou registros.
5. Aguardar uma ação explícita do usuário para importar cada item ou um conjunto selecionado.
6. Só após a confirmação, criar o registro documental e transferir o PDF para o armazenamento gerenciado, mantendo trilha de auditoria.
7. Se o arquivo for alterado enquanto aguarda revisão, atualizar sua identificação e exigir nova validação antes da importação.

Arquivos externos detectados devem permanecer intactos na pasta física enquanto aguardam decisão. Falhas, duplicidades potenciais e conflitos devem ser apresentados sem sobrescrita silenciosa.


## Inventário funcional do sistema atual — primeira passagem

Análise da versão de desenvolvimento de `index.html` (5.849 linhas; leitura direcionada das rotinas de documentos, disco, backup, pastas e autenticação).

### Armazenamento e backup local
- Documentos e PDFs ficam no IndexedDB `arquivo-docs-v1`, stores `docs` e `meta`. O objeto documental contém o Blob PDF e metadados; a gravação confirmada verifica tamanho e, quando disponível, SHA-256/conteúdo.
- Usuários, permissões, catálogos, auditoria e histórico ficam em outro IndexedDB, `arquivo-digital-auth-v1`.
- O ZIP `arquivo-digital-backup-v1` exporta registros documentais, PDFs, textos, regras/modelos de aprendizado, configurações e snapshot de usuários/histórico/auditoria quando disponível.
- A importação atual do ZIP evita registros com o mesmo ID local, preserva os campos recebidos via cópia do objeto e mantém os estados archived/trash/pending. A deduplicação atual não é suficiente para identificar o mesmo documento quando IDs de origem diferem; a futura importação central deverá usar fingerprint/hash como candidatos, sem descartar registros automaticamente.
- Há também um backup lógico em `_DADOS_DO_SISTEMA/banco-local.json`, com metadados documentais e metadados do IndexedDB (sem os Blobs PDF e sem handles de diretórios); PDFs permanecem na árvore física e textos em arquivos separados.

### Operações que afetam arquivos e pastas físicas
- `writeDoc`: cria diretórios derivados do caminho documental e grava o PDF; escolhe nome alternativo se houver colisão.
- `verifyDocOnDisk`: verifica tamanho e SHA-256/conteúdo.
- `removeFromDisk`: remove o PDF e tenta remover diretórios vazios ascendentes.
- Arquivar pode gravar/conferir o PDF e então alterar o status do documento.
- Enviar à lixeira altera o estado no banco local, mas mantém o PDF físico; restaurar altera o estado de volta.
- Excluir definitivamente tenta remover o PDF físico e só depois remove o registro local; pode permanecer na lixeira se a remoção física falhar.
- Edição de campos que afetam pasta/nome invalida o caminho físico anterior; a gravação na nova estrutura depende de ação posterior de sincronização/arquivamento.
- Exclusão de pasta só permite diretório vazio e executa remoção física; catálogos de pastas/tipos/empresas são mantidos separadamente no banco de autenticação.
- A ferramenta “Sincronizar com o computador” é uma reconciliação manual: verifica documentos arquivados conhecidos e grava os PDFs que faltam após confirmação. Não percorre a árvore inteira para descobrir arquivos novos e não acompanha mudanças externas continuamente.

### Limitações confirmadas
- O código usa File System Access API do navegador e handles persistidos no IndexedDB; permissões podem exigir nova autorização.
- Não existe serviço Windows, watcher contínuo, fila de comandos na nuvem ou reconciliação em segundo plano quando o navegador está fechado.
- O sistema atual não oferece um fluxo para arquivos externos aguardando aprovação; a decisão confirmada acima deve ser implementada no novo agente e na interface.
- A árvore física atual é derivada de regras de caminho (letra/nome/subpasta/ano/mês/dia), e não há ainda um contrato central de movimentação/renomeação/exclusão compartilhado entre vários dispositivos.
- Operações de reset local e exclusão definitiva são destrutivas; na arquitetura nova devem virar operações auditadas, com tombstone/retenção e confirmação, sem apagar silenciosamente cópias de outros dispositivos.

### Próxima etapa técnica
Concluir o mapeamento dos campos documentais e de todos os pontos de mutação antes de propor migração. Em seguida, definir contrato de operações e manifesto de arquivos, com migração preservando integralmente cada registro e seu estado; só depois iniciar alterações de código na branch de desenvolvimento.


## Inventário funcional — campos e pontos de mutação

### Campos observados no objeto documental local

A criação inicial em `addFiles` e as rotinas de edição/revisão confirmam, no mínimo, os seguintes campos:
- Identidade e arquivo: `id`, `originalName`, `newName`, `blob`, `pdfSize`, `pdfSha256`, `size`, `diskPath`, `diskErr`.
- Estado e datas: `status` (reading, pending, archived, trash), `addedAt`, `archivedAt`, `trashAt`, `trashFrom`, `date`, `folderDate`, `dateOrig`.
- Classificação: `type`, `issuer`, `person`, `value`, `docNumber`, `folderName`, `subFolder`, `kbFolder`.
- Leitura e análise: `text`, `noText`, `ocr`, `ocrError`, `readError`, `nativeQ`, `ocrReason`, `rawIssuer`, `rawPerson`, campos de confiança/revisão e metadados auxiliares.
- O código também anexa campos dinâmicos durante OCR, revisão, aprendizado e importação. A migração deve preservar o objeto completo em JSONB `metadata`, além de mapear campos de consulta; não limitar-se a uma lista fechada nem descartar chaves futuras.

### Pontos de mutação que precisam gerar operações de sincronização

1. Entrada de PDF: `addFiles` cria ID local, guarda Blob, calcula SHA-256 e tamanho, extrai texto/OCR e cria estado pending.
2. Arquivamento: `archiveIds` define nome e pastas, atualiza status, data e caminho; pode gravar PDF na pasta local.
3. Edição/revisão: `saveEdit`, `saveArchReview`, `fixSaveDate`, alterações diretas na fila/revisão, reaplicação de aprendizado e releitura podem mudar metadados e caminho derivado.
4. Lixeira/restauração: `deleteIds` muda status para trash e guarda `trashFrom`; `restoreTrash` restaura o status anterior.
5. Exclusão definitiva/reset: `purgeIds`, `resetAll` e `hardReset` removem dados e, dependendo da opção/permissão, PDFs físicos ou o banco local.
6. Pasta física: seleção/troca de raiz, gravação, remoção, varredura de pastas, exclusão de pasta vazia e sincronização manual.
7. Importação/restauração: ZIP `bkImportFile` e restauração da pasta `sxRestore` inserem documentos, PDFs, textos, aprendizado e configurações.
8. Dados auxiliares: catálogos de tipos, pastas, empresas; usuários, perfis, permissões, auditoria e histórico; regras/modelos de aprendizado; configurações e agendamento de backup.

### Fragilidades do código atual que afetam a integração

- `dbPut` e `dbDel` resolvem suas Promises mesmo quando há erro de IndexedDB; não são confirmação confiável de persistência. `dbPutConfirmed` é mais segura, mas hoje é usada em alguns fluxos, não em todas as edições.
- Algumas alterações de campos são salvas por debounce chamando `dbPut`; outras por `dbPutConfirmed`. Para sincronização confiável, será necessário um repositório central de gravação que confirme transações e gere uma operação/outbox após a persistência.
- O wrapper de auditoria envolve ações principais, mas não captura de forma uniforme cada alteração direta, catálogo, configuração ou operação de disco. Auditoria e sincronização não podem depender apenas desses wrappers.
- `diskPath` é um caminho físico local e não deve ser tratado como caminho universal na nuvem. O identificador central deve ser o documento; cada dispositivo mantém seu próprio caminho relativo no manifesto.
- A exclusão definitiva atual remove o registro local e pode remover o PDF. Na nuvem, a operação deverá primeiro criar tombstone/solicitação auditada e aplicar retenção/propagação segura antes de qualquer remoção física.
- O reset local não pode virar comando global por padrão. Reset de um navegador/dispositivo deve limpar apenas o cache/estado local após confirmação e nunca apagar os dados centrais ou pastas compartilhadas implicitamente.
- A varredura `histScan` é um recurso separado de indexação/pesquisa: percorre PDFs, compara caminho, tamanho e mtime e indexa texto; não é o agente de sincronização e não importa documentos para o cadastro principal.

### Contrato técnico decorrente

A integração deverá interceptar alterações num único nível de repositório/serviço, e não espalhar chamadas de sincronização por cada botão. Cada alteração persistida deve produzir uma operação idempotente com:
- ID de operação e ID estável do documento;
- dispositivo/origem, revisão anterior e revisão nova;
- tipo de ação (create/update/move/archive/trash/restore/delete);
- snapshot/patch de metadados e referência do binário/hash quando aplicável;
- estado da fila, tentativas, erro e timestamps.

As operações físicas são aplicadas pelo agente Windows a partir da fila confirmada na nuvem. O agente registra o resultado e o manifesto local. Ações simultâneas ou versões divergentes criam conflito e preservam as cópias, em vez de sobrescrever silenciosamente.


## Análise de aderência do Supabase e modelo complementar — 30/11/2026

### 1. O que o schema atual já cobre

O schema existente oferece uma base útil e deve ser reaproveitado:
- `documents`: cadastro central, status, classificação, datas, hash, tamanho, texto extraído e `metadata jsonb`.
- `profiles`: perfil vinculado ao Supabase Auth, com username, nome, função, ativo e permissões.
- `document_types`, `folder_catalog`, `companies`: catálogos.
- `app_groups`, `group_members`, `document_group_access`: grupos e acesso por documento.
- `document_history`, `activity_history`, `audit_events`: histórico e auditoria.
- `learning_rules`, `learning_models`: aprendizado.
- `backup_imports`, `backup_import_items`: trilha de importação de backups.
- Storage privado `arquivo-documentos`: PDFs organizados por UUID do documento.

### 2. Mapeamento inicial do documento local para a nuvem

| Campo local | Campo central / destino |
|---|---|
| `id` | `legacy_id` + `source_instance_id`; o UUID central será `documents.id` |
| `originalName` | `original_name` |
| `newName` | `new_name` |
| `status` | `status`; normalizar o estado transitório `reading` antes da gravação central |
| `type` | `doc_type` |
| `person` | `person` |
| `issuer` | `issuer` |
| `date` | `document_date` |
| `value` | `amount` |
| `docNumber` | `document_number` |
| `folderName` | `folder_name` |
| `subFolder` | `sub_folder` |
| `trashFrom` | `trash_from` |
| `archivedAt` | `archived_at` |
| `trashAt` | `trash_at` |
| `addedAt` | `added_at` |
| `pdfSha256` | `pdf_sha256` |
| `pdfSize` / `size` | `pdf_size` |
| `text` | `extracted_text` |
| campos auxiliares e futuros | preservar no `metadata jsonb` |

Regras do mapeamento:
- O ID local não deve ser convertido diretamente em UUID nem descartado. Deve ser preservado como identificador legado, associado à instalação de origem.
- O UUID central passa a ser a identidade compartilhada do documento.
- O Blob PDF não entra no JSONB. Ele é enviado ao Storage privado.
- `diskPath`, handles do navegador e caminhos absolutos não entram nos metadados globais. O caminho relativo de cada cópia física pertence ao manifesto do dispositivo.
- Antes de compor `metadata`, remover Blob, handles, referências transitórias do navegador e segredos. Preservar os demais campos dinâmicos sem perda.
- Hashes iguais são candidatos a reaproveitamento do mesmo conteúdo binário, nunca motivo para eliminar registros documentais distintos.
- O estado local `reading` é transitório e precisa terminar como pendente ou erro revisável antes de criar um documento central.

### 3. Estruturas que faltam para a sincronização

As tabelas abaixo são propostas de desenho; ainda não foram criadas nem há SQL executado para elas.

#### `sync_devices`
Representa cada computador/instalação que executa o agente Windows.
Campos conceituais:
- `id uuid` — identidade do dispositivo.
- `owner_user_id uuid` — usuário que cadastrou/gerencia o dispositivo.
- `device_key_hash` — hash de credencial revogável; nunca armazenar segredo em texto puro.
- `device_name`, `os_name`, `os_version`, `agent_version`.
- `status` — pending, active, revoked, offline ou error.
- `last_seen_at`, `created_at`, `updated_at`.

#### `sync_roots`
Representa cada raiz física autorizada em um dispositivo.
Campos conceituais:
- `id uuid`, `device_id uuid`.
- `root_label` — nome amigável escolhido pelo administrador.
- `root_fingerprint` — identificador estável da raiz no dispositivo.
- `enabled`, `status`, timestamps.
- Não publicar o caminho absoluto do Windows para todos os usuários. O caminho absoluto deve permanecer na configuração local protegida do agente; no servidor, guardar somente o identificador/descrição estritamente necessários.

#### `sync_operations`
Fila durável de comandos e eventos de sincronização.
Campos conceituais:
- `id uuid` — ID idempotente da operação.
- `origin_device_id uuid`, `target_device_id uuid` opcional.
- `entity_type`, `document_id uuid`, `operation_type`.
- `idempotency_key text` com unicidade adequada.
- `base_revision bigint`, `target_revision bigint`.
- `payload jsonb` — snapshot/patch validado, sem binário.
- `file_sha256 text`, `storage_path text` quando aplicável.
- `status` — pending, processing, completed, error, cancelled.
- `attempts integer`, `next_attempt_at`, `last_error`, `created_at`, `processed_at`.
- A retirada da fila deve usar claim atômico/lease para impedir que dois agentes executem o mesmo comando simultaneamente. A confirmação também deve ser idempotente.

#### `sync_file_manifest`
Relaciona o documento central à localização física em cada dispositivo.
Campos conceituais:
- `id uuid`, `document_id uuid`, `device_id uuid`, `root_id uuid`.
- `relative_path text`, `file_name text`.
- `sha256 text`, `size bigint`, `modified_at`.
- `document_revision bigint`, `last_synced_at`, `sync_state`.
- Restrições devem impedir duas localizações ativas conflitantes para a mesma combinação documento/dispositivo/raiz, sem impedir cópias autorizadas em dispositivos diferentes.

#### `sync_conflicts`
Preserva divergências que exigem decisão.
Campos conceituais:
- `id uuid`, `document_id uuid`, `operation_id uuid`, `device_id uuid`.
- `conflict_type`, `local_snapshot jsonb`, `cloud_snapshot jsonb`.
- Referências/hash das versões binárias quando houver.
- `status` — open, resolved, dismissed.
- `resolution`, `resolved_by`, `created_at`, `resolved_at`.
- Resolver conflito nunca deve apagar automaticamente a versão preterida; manter versão recuperável e histórico.

#### `pending_file_candidates`
Área de entrada para arquivos encontrados diretamente no Windows.
Campos conceituais:
- `id uuid`, `device_id uuid`, `root_id uuid`.
- `relative_path text`, `file_name text`, `size bigint`, `modified_at`, `sha256 text`.
- `status` — awaiting_review, duplicate_candidate, approved, imported, ignored, changed, error.
- `duplicate_document_id uuid` opcional.
- `detected_at`, `reviewed_by`, `reviewed_at`, `error_message`.
- O agente registra o candidato, mas não cria o documento oficial nem o remove do disco até aprovação explícita.

### 4. Revisões e consistência

- Adicionar uma revisão monotônica ao documento central (por exemplo, `revision bigint not null default 1`) e atualizá-la de forma transacional a cada mudança sincronizável.
- A aplicação cria a alteração central e a operação de saída na mesma transação lógica/servidora. Não depender de uma chamada separada do browser que possa falhar depois de salvar o documento.
- Cada agente reivindica operações por lease, executa localmente e confirma o resultado. Expiração do lease permite retentativa após queda do computador.
- O agente mantém uma fila local durável e um journal de operações aplicadas para não interpretar sua própria gravação como uma nova alteração externa.
- FileSystemWatcher acelera a detecção; a varredura periódica com SHA-256/manifesto reconcilia eventos perdidos.
- Para arquivos externos novos, o agente só registra candidato. Para arquivos já gerenciados, mudanças inesperadas devem ir para conflito ou fluxo de revisão, não sobrescrever o Storage sem validação.
- Exclusão e renomeação são operações explícitas versionadas. Exclusão lógica/tombstone precede retenção e qualquer remoção física.
- O agente só marca uma operação como concluída após confirmar o resultado no disco e atualizar o manifesto.

### 5. Segurança: pontos do schema atual que precisam de revisão antes da escrita multiusuário

A configuração observada ainda não deve ser considerada pronta para produção:
1. A policy de UPDATE de `documents` tem `WITH CHECK` limitado a usuário ativo; precisa validar também as permissões e a autorização sobre o documento/novo estado.
2. Inserções em históricos permitem revisar se o usuário autenticado pode informar livremente `actor_user_id` ou registrar evento em nome de outro usuário. A identidade do ator deve ser derivada de `auth.uid()` no servidor.
3. A policy de INSERT de documentos precisa definir autoria e escopo: usuário comum não deve inserir com `created_by` de outra pessoa.
4. A policy de INSERT do Storage depende de `can_access_document`, que por sua vez exige visualizar. Isso pode bloquear um usuário com permissão de importar, mas sem visualizar. A regra deve ser alinhada ao modelo de permissões sem abrir leitura indevida.
5. O cadastro de perfil não possui fluxo de INSERT direto; criar usuário precisa ser uma operação administrativa segura, com Auth e profile coordenados.
6. O login atual é username + senha. Supabase Auth não deve ser chamado do browser com um email inventado nem exigir email real. A resolução username → identidade Auth precisa ocorrer em endpoint seguro, com rate limit, resposta genérica e sem revelar se o usuário existe.
7. Definir se documentos sem grupo são visíveis a todo usuário ativo com permissão `visualizar` (comportamento atual observado) ou se cada documento deverá pertencer a pelo menos um grupo.
8. Revisar privilégios padrão de novas tabelas e policies RLS; habilitar RLS não cria policies automaticamente. Novas tabelas devem nascer com privilégios mínimos.

### 6. Decisões preservadas

- O modo local continua disponível e não depende da nuvem para abrir dados locais.
- Arquivos novos detectados no disco aguardam aprovação explícita.
- O agente Windows não recebe `service_role`; credenciais administrativas permanecem apenas em ambiente server-side.
- Nenhuma tabela nova, alteração de policy ou migração de dados foi executada nesta etapa.
- Nenhuma alteração foi feita em `main`; este plano pertence à branch de desenvolvimento.


### 7. Verificação adicional do módulo de autenticação local

A leitura direta do módulo `arquivoAuthModule` confirma:
- O primeiro acesso cria um administrador inteiramente no IndexedDB local.
- Usuários locais são validados no browser por username e hash SHA-256 próprio com salt.
- A sessão local é indicada por `sessionStorage` e o módulo carrega usuários, permissões, auditoria e histórico do IndexedDB.
- O usuário ativo e suas permissões são verificados por funções JavaScript no navegador; isso protege a interface local, mas não constitui controle de acesso confiável para dados compartilhados na nuvem.
- O sistema tem permissões funcionais como importar, visualizar, revisar, editar, arquivar, excluir, exportar, pastas, aprendizado, backup e auditoria.

Consequências para a migração:
1. Não migrar o hash SHA-256 local como credencial do Supabase Auth. O formato atual não deve ser tratado como equivalente a um esquema de senha moderno gerenciado pelo provedor.
2. Preservar username, nome, função, ativo e permissões como dados de perfil; criar credencial Auth por fluxo de convite/definição de senha ou migração assistida, sem exigir email real como nome de login.
3. O primeiro administrador da nuvem deve ser criado por procedimento de bootstrap seguro, executado uma única vez e protegido no servidor. Não permitir que qualquer navegador se autoproclame administrador ao detectar tabela vazia.
4. A sessão da nuvem deve ser validada pelo Supabase Auth e RLS em cada operação; esconder botões na interface não substitui RLS.
5. A senha mínima de quatro caracteres atualmente aceita no modo local não deve ser carregada como padrão de segurança da autenticação central. Definir política mais forte para novas credenciais, sem bloquear o modo local legado enquanto a transição estiver em andamento.
6. A migração de usuários deve preservar IDs legados e relacionar cada usuário local ao UUID do profile central, sem fundir contas apenas porque nomes de usuário coincidem entre backups de computadores diferentes. Colisões devem ir para revisão administrativa.
7. O logout e a limpeza do navegador não podem revogar nem apagar a conta central; devem encerrar a sessão daquele dispositivo.

### 8. Limite de acesso às ferramentas nesta etapa

A inspeção do schema do Supabase foi baseada nos resultados e definições já obtidos e registrados nesta conversa. Não há, nesta sessão, uma ferramenta conectada que execute consultas diretamente no banco Supabase. Portanto, este documento é uma análise de projeto, não uma nova leitura em tempo real do banco. Antes de qualquer migração, as definições atuais deverão ser reconferidas no SQL Editor do projeto.


---

## Diagnóstico confirmado do Supabase — 30/11/2026

O diagnóstico somente-leitura confirmou as tabelas, colunas, restrições, políticas RLS e triggers. Nenhuma alteração foi executada no banco.

### Estrutura existente

Tabelas confirmadas: `activity_history`, `app_groups`, `app_settings`, `audit_events`, `backup_import_items`, `backup_imports`, `companies`, `document_group_access`, `document_history`, `document_types`, `documents`, `folder_catalog`, `group_members`, `learning_models`, `learning_rules` e `profiles`.

`documents` já possui UUID central, `legacy_id`, `source_instance_id`, `source_fingerprint`, nomes, status, classificação, datas, valores, empresa, pastas, lixeira, hash/tamanho do PDF, caminho no Storage, texto extraído, JSONB `metadata`, autor e timestamps. O bucket `arquivo-documentos` é privado. Existe o trigger `documents_guard_update`.

### Lacunas de sincronização

Ainda não existem tabelas específicas para dispositivos/agentes Windows, raízes por dispositivo, manifesto de caminhos relativos e hashes, fila durável de operações, conflitos de versões concorrentes, arquivos encontrados aguardando aprovação e eventos técnicos do agente.

### Mapa local → nuvem

| Campo local | Destino | Regra |
|---|---|---|
| `id` | `documents.legacy_id` + UUID central | Preservar ID original; não presumir que seja UUID. |
| Instância | `source_instance_id` | Identificar a instalação de origem. |
| Fingerprint | `source_fingerprint` | Auxiliar de identidade; sem unicidade global automática. |
| `originalName`, `newName` | `original_name`, `new_name` | Mapeamento direto. |
| `status` | `status` | Preservar archived, pending e trash. |
| `type`, `person`, `issuer` | `doc_type`, `person`, `issuer` | Mapeamento direto. |
| `date`, `value`, `docNumber` | `document_date`, `amount`, `document_number` | Converter com validação, preservando o valor original em metadata quando necessário. |
| Empresa | `company_name` e/ou metadata | Confirmar propriedade local exata antes da migração. |
| `folderName`, `subFolder` | `folder_name`, `sub_folder` | Nomes lógicos; caminho físico fica no manifesto. |
| `trashFrom`, `archivedAt`, `trashAt`, `addedAt` | Campos equivalentes | Preservar valores e unidade temporal. |
| `pdfSha256`, `pdfSize`, `text` | `pdf_sha256`, `pdf_size`, `extracted_text` | Conferir hash/tamanho contra o PDF. |
| Campos dinâmicos restantes | `documents.metadata` | Preservar JSON completo, excluindo Blob, handles, segredos e estado estritamente local. |
| `blob` | Storage privado | Não inserir binário no JSONB. |
| `diskPath` | Manifesto por dispositivo | Caminho absoluto de um PC não é caminho universal. |

### Novas estruturas propostas — ainda não executadas

1. `sync_devices`: identidade do agente, usuário responsável, nome amigável, versão do agente/SO, estado e último contato. Segredos rotacionáveis e nunca armazenados em texto puro.
2. `sync_roots`: raiz lógica vinculada ao dispositivo; caminho absoluto permanece na configuração local sempre que possível.
3. `sync_file_manifest`: documento, dispositivo/raiz, caminho relativo, SHA-256, tamanho, revisão e último sincronismo.
4. `sync_operations`: fila durável/idempotente com origem, entidade, tipo de operação, chave idempotente, revisão-base/alvo, payload, estado, tentativas, próximo retry, erro e timestamps.
5. `sync_conflicts`: snapshots local/nuvem, dispositivo, documento, tipo, estado e resolução; nunca sobrescrever silenciosamente.
6. `sync_file_candidates`: arquivos descobertos no Windows, caminho relativo, tamanho, mtime, hash, possível duplicidade e estado de revisão. Não importar sem aprovação explícita.
7. `sync_operation_events` (opcional): trilha técnica das tentativas e respostas do agente.

Os nomes e colunas finais serão fechados antes do SQL. O agente terá identidade e escopo mínimos, por endpoints/RPC/Edge Functions controlados. Nunca fornecer `service_role` ao navegador ou ao agente.

### Alertas de segurança

- `documents_update_authorized` tem `WITH CHECK` apenas `is_active_user()`; restringir estado final e campos protegidos.
- `documents_insert_authorized` não exige explicitamente `created_by = auth.uid()`; definir fluxo seguro para importação/admin.
- INSERT em `activity_history`, `audit_events` e `document_history` não valida completamente ator e vínculo; prevenir falsificação de eventos.
- Storage INSERT depende de `can_access_document`; testar usuário com importar/backup mas sem visualizar.
- Documentos sem grupo ficam visíveis a qualquer usuário ativo com `visualizar`; decidir se essa regra é desejada.
- Reset de dispositivo nunca pode virar reset global; exclusão física irreversível exige política explícita e retenção/tombstone.

### Sequência

1. Fechar contrato de dispositivo, raiz, revisões, operações e candidatos.
2. Revisar segurança em migração separada.
3. Criar tabelas/índices/RLS de sincronização.
4. Implementar endpoints seguros de registro, leitura de fila, confirmação e envio de alterações/candidatos.
5. Construir agente Windows 10/11/Server com watcher, reconciliação periódica, fila local durável, retries e logs.
6. Integrar o sistema web no repositório central de persistência/outbox, mantendo modo local.
7. Testar offline, reinício, duplicidade, exclusão, restauração e conflitos.
8. Promover para main somente após validação e backup.

**Status:** diagnóstico confirmado; nenhuma tabela de sincronização criada e nenhum código de produção alterado.


## Revisao do rascunho SQL — 30/11/2026

O arquivo `supabase/migrations/202611300001_sync_infrastructure_draft.sql` foi revisado e reforcado na branch de desenvolvimento. A migração continua **nao executada**.

A revisao acrescentou:
- trigger server-side para incrementar `documents.revision` em atualizacoes;
- vinculo composto entre raiz e dispositivo no manifesto e nos candidatos, impedindo associacao cruzada;
- validacoes de hash SHA-256, tamanho e formato relativo de caminhos;
- leitura do manifesto, fila e conflitos condicionada ao acesso ao documento quando houver documento associado;
- revogacao explicita de escrita direta por `anon` e `authenticated` nas tabelas de sincronizacao;
- leitura autenticada somente sob RLS; operacoes de escrita ficam reservadas a API/RPC server-side.

Validacao estatica realizada no arquivo salvo:
- uma transacao `BEGIN/COMMIT`;
- cada uma das seis tabelas aparece uma unica vez;
- trigger de revisao presente;
- FKs compostas de raiz/dispositivo presentes;
- estados de aprovacao de candidatos presentes;
- policies verificam acesso a documentos;
- nenhum comando altera Storage nesta etapa.

**Limite da validacao:** isso e uma verificacao estatica do texto, nao substitui executar em banco de desenvolvimento isolado. A migracao ainda precisa de teste real de sintaxe, grants herdados/default privileges, RLS e comportamento dos triggers antes de ser aplicada no projeto Supabase existente.
