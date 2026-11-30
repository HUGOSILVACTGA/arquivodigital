# Plano de testes e critérios de aceite — Arquivo Digital

**Status:** especificação de testes; ainda não executada.  
**Branch de desenvolvimento:** `desenvolvimento-sincronizacao`  
**Objetivo:** demonstrar integridade, segurança e previsibilidade antes de habilitar sincronização real.

## 1. Regras bloqueadoras

Nenhum teste pode:
- usar dados reais sem cópia de segurança e ambiente isolado;
- apagar ou sobrescrever um PDF sem confirmação explícita e registro recuperável;
- tratar falha de rede como confirmação de gravação;
- importar automaticamente arquivos novos encontrados no disco;
- permitir que uma sessão local/offline acesse dados centrais;
- executar limpeza global por meio de reset do navegador;
- alterar a branch `main` ou executar migração em produção.

Todo teste destrutivo deve usar fixtures descartáveis e validar a restauração ao final.

## 2. Ambientes e massa de teste

Manter três ambientes separados:
1. **Unitário/local:** agente e lógica de fila com diretórios temporários.
2. **Integração isolada:** projeto Supabase de desenvolvimento, Storage privado e usuários fictícios.
3. **Aceitação:** cópia do backup, nunca o único exemplar dos documentos.

Massa mínima:
- PDF pequeno, PDF próximo do limite configurado e arquivo inválido;
- dois PDFs com bytes idênticos e dois PDFs visualmente iguais, mas com bytes diferentes;
- nomes com acentos, espaços, parênteses e nomes longos;
- diretórios aninhados e nomes com caracteres reservados do Windows;
- documentos arquivados, pendentes e na lixeira;
- usuários admin e operador, com permissões diferentes;
- dois dispositivos sincronizando a mesma raiz.

Cada fixture deve ter hash SHA-256 conhecido, tamanho esperado e localização inicial/final documentada.

## 3. Testes do agente Windows

| ID | Cenário | Resultado obrigatório |
|---|---|---|
| AG-01 | Instalar em Windows 10, 11 e Windows Server suportados | Instalação e inicialização documentadas; sem exigir navegador aberto |
| AG-02 | Reiniciar o Windows | Serviço volta conforme configuração, sem duplicar operações |
| AG-03 | Revogar credencial do dispositivo | Agente deixa de acessar a API e informa estado de autenticação |
| AG-04 | Perder internet durante envio | Operação permanece na fila persistente e é retomada |
| AG-05 | Encerrar o processo durante uma transferência | Retomada segura, sem arquivo final parcial considerado válido |
| AG-06 | Alterar, renomear e mover arquivo no Windows | Evento é detectado; reconciliação corrige eventos perdidos |
| AG-07 | Alterar arquivo repetidamente em sequência | Eventos são agrupados sem perder o estado final |
| AG-08 | Remover permissão da pasta raiz | Erro explícito; nenhuma exclusão remota inferida |
| AG-09 | Pasta raiz indisponível ou unidade desconectada | Estado degradado; nenhuma operação destrutiva |
| AG-10 | Reiniciar agente com fila pendente | Fila sobrevive ao reinício e mantém idempotência |

## 4. Testes de sincronização e integridade

| ID | Cenário | Resultado obrigatório |
|---|---|---|
| SY-01 | Arquivar documento pela aplicação | PDF e estrutura de pastas chegam ao destino local correto |
| SY-02 | Renomear documento pela aplicação | Nome sincronizado sem alterar o conteúdo do PDF |
| SY-03 | Mover documento entre pastas | Movimento refletido nos dois lados e registrado no histórico |
| SY-04 | Criar pasta pela aplicação | Pasta aparece no diretório Windows |
| SY-05 | Criar pasta manualmente no Windows | Catálogo é reconciliado sem criar estruturas duplicadas |
| SY-06 | Adicionar PDF manualmente no Windows | Surge como candidato aguardando aprovação; não entra automaticamente no acervo |
| SY-07 | Aprovar candidato | Documento é importado uma única vez, com hash e metadados conferidos |
| SY-08 | Rejeitar candidato | Arquivo original permanece no disco e a rejeição fica auditada |
| SY-09 | Excluir documento na aplicação | Exclusão lógica/lixeira é sincronizada; remoção física não ocorre silenciosamente |
| SY-10 | Restaurar documento da lixeira | Documento retorna ao local definido, sem criar cópia indevida |
| SY-11 | Dois PDFs com hash igual | Storage pode deduplicar bytes; registros documentais continuam independentes |
| SY-12 | Dois PDFs diferentes com mesmo nome | Nenhum arquivo é sobrescrito; conflito é apresentado |
| SY-13 | Alterar bytes do PDF fora do sistema | Nova versão/candidato ou conflito explícito; nunca substituir silenciosamente o original |
| SY-14 | Perder eventos do watcher | Reconciliação periódica encontra a diferença e registra a correção |
| SY-15 | Repetir a mesma operação/API | Idempotência impede efeitos duplicados |

## 5. Concorrência e conflitos

Executar com dois dispositivos e duas sessões:
- mesmo documento editado nos dois lados;
- renomeação em um lado e movimentação no outro;
- exclusão lógica em um lado e alteração de conteúdo no outro;
- dispositivo offline por período prolongado e depois reconectado;
- revisão remota mais nova que a revisão local.

**Aceite:** comparar revisões e fingerprints; preservar as duas versões quando não houver resolução segura; registrar dispositivo, usuário, horário e decisão. Nunca usar simplesmente “última gravação vence” para conteúdo documental.

## 6. Segurança e permissões

- Usuário inativo não autentica nem executa operações.
- Operador não realiza ações administrativas sem permissão explícita.
- Usuário sem acesso ao grupo não lista, baixa ou altera seus documentos.
- Documento sem grupo segue exatamente a regra de acesso já existente.
- Credencial de dispositivo não concede privilégios de usuário.
- Tokens e segredos não aparecem em logs, HTML, arquivos de configuração legíveis ou mensagens de erro.
- Chamadas sem autenticação, com token expirado ou dispositivo revogado são negadas.
- API valida tamanho, hash, caminho, revisão e vínculo entre dispositivo e raiz.
- Caminhos com traversal, caminhos absolutos não autorizados, UNC inesperado, links simbólicos/junctions fora da raiz e nomes reservados do Windows são rejeitados com segurança.
- Limites de taxa e tentativas de login são aplicados no servidor.

**Aceite:** todas as negativas são verificadas também no servidor/RLS, não apenas escondendo botões na interface.

## 7. Banco, Storage e auditoria

Após aplicar a migração somente em ambiente isolado:
- executar o script de verificação de schema;
- confirmar RLS, grants, policies, FKs, triggers e revisão;
- confirmar bucket privado e ausência de acesso público;
- validar que o cliente não possui `service_role`;
- confirmar que cada operação concluída tem registro auditável;
- testar falha parcial entre metadados e Storage e comprovar recuperação/reconciliação;
- confirmar que falhas não deixam documentos marcados como sincronizados.

Não considerar a migração aprovada apenas porque executou sem erro: os testes funcionais e de autorização também precisam passar.

## 8. Backup, restauração e migração de dados

- Conferir contagem de registros antes/depois.
- Conferir hash e tamanho de cada PDF.
- Preservar documentos arquivados, pendentes e na lixeira.
- Preservar histórico, auditoria, regras e modelos de aprendizado.
- Preservar registros distintos mesmo quando compartilham o mesmo hash.
- Repetir importação do mesmo backup e confirmar que não duplica dados.
- Simular interrupção e retomar importação.
- Restaurar backup em ambiente vazio e comparar totais e hashes.

**Aceite:** nenhuma diferença inexplicada; toda divergência deve ter relatório e resolução antes da liberação.

## 9. Critérios para liberar cada etapa

### Etapa A — Preparação
- [ ] Diagnóstico somente leitura de autenticação concluído.
- [ ] Schema e triggers existentes confirmados.
- [ ] Projeto Supabase de desenvolvimento identificado e isolado.
- [ ] Backup verificado e cópia de teste preparada.

### Etapa B — Banco e autenticação
- [ ] Migração revisada e executada apenas no ambiente isolado.
- [ ] Verificação pós-migração aprovada.
- [ ] Login por usuário e senha testado sem exigir e-mail pessoal.
- [ ] RLS e permissões negativas aprovadas.

### Etapa C — API e agente
- [ ] Contratos de API implementados e testados.
- [ ] Pareamento e revogação de dispositivos aprovados.
- [ ] Fila persistente, retry e idempotência aprovados.
- [ ] Watcher e reconciliação aprovados.

### Etapa D — Piloto
- [ ] Piloto com cópia do backup de casa.
- [ ] Relatório de contagem, hash, conflitos e falhas aprovado.
- [ ] Restauração testada.
- [ ] Nenhuma perda ou sobrescrita não autorizada.

### Etapa E — Produção
- [ ] Aprovação explícita do responsável.
- [ ] Plano de rollback testado.
- [ ] Monitoramento e suporte operacional definidos.
- [ ] Branch e versão de produção revisadas antes de qualquer publicação.

## 10. Relatório obrigatório por execução

Cada rodada deve registrar:
- versão/commit do sistema e do agente;
- ambiente, versão do Windows e versão do schema;
- quantidade de documentos e arquivos;
- hashes divergentes;
- operações concluídas, repetidas, pendentes e falhas;
- conflitos detectados e resolução aplicada;
- testes aprovados/reprovados;
- evidências e responsável pela aprovação.

**Regra final:** qualquer falha de integridade, autorização, recuperação ou rastreabilidade bloqueia a liberação.