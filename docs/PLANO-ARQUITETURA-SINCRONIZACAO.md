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
