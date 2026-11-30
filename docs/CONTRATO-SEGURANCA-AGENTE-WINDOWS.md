# Contrato de segurança e operação do Agente Windows

**Projeto:** Arquivo Digital  
**Status:** especificação de arquitetura para revisão — não é código executável  
**Compatibilidade pretendida:** Windows 10, Windows 11 e Windows Server  
**Branch:** `desenvolvimento-sincronizacao`

## 1. Objetivo e limites

O agente é um serviço local instalado no Windows. Ele mantém uma ou mais raízes escolhidas pelo administrador sincronizadas com o Arquivo Digital, inclusive quando o navegador está fechado.

O agente deve:
- receber comandos destinados exclusivamente ao dispositivo autenticado;
- observar alterações locais e reconciliar eventos perdidos por uma varredura periódica;
- transferir PDFs e metadados por HTTPS;
- confirmar cada operação com resultado verificável;
- continuar trabalhando com fila local durável durante indisponibilidade de rede;
- nunca importar automaticamente um arquivo novo encontrado no disco;
- nunca apagar ou sobrescrever silenciosamente uma versão divergente.

O agente não é um servidor de arquivos aberto na rede e não aceita comandos arbitrários do navegador.

## 2. Arquitetura de confiança

Fluxo de comandos:

1. A interface web solicita uma ação à API segura.
2. A API valida usuário, perfil, permissão, acesso ao documento, dispositivo-alvo e estado atual.
3. A API grava a operação na fila durável em uma transação.
4. O agente consulta a API por conexão HTTPS de saída, autenticada e limitada ao seu próprio identificador.
5. O agente valida o comando e executa somente uma operação permitida dentro da raiz registrada.
6. O agente envia confirmação com o ID da operação, resultado, revisão, hash e detalhes técnicos não sensíveis.
7. A API valida a confirmação, atualiza manifesto/estado e encerra a operação.

Supabase Realtime pode notificar que há trabalho novo, mas não será a única fonte de entrega. O agente também consulta a fila periodicamente e recupera operações pendentes após reinício.

**Proibido:** colocar `service_role`, chave secreta administrativa ou senha de banco no HTML, JavaScript, aplicativo desktop ou configuração legível do agente.

## 3. Identidade e credenciais do dispositivo

- Cada instalação gera um `device_instance_id` aleatório e persistente.
- O registro inicial exige aprovação por administrador ou fluxo de pareamento de uso único, com validade curta.
- Após o pareamento, o agente recebe credencial individual revogável, com escopo limitado ao próprio dispositivo.
- Segredos devem ser armazenados protegidos pelo Windows (por exemplo, DPAPI sob a identidade do serviço), nunca em texto puro.
- A API armazena apenas material de verificação/segredo protegido, em área inacessível aos clientes comuns.
- Deve existir rotação de credencial, revogação imediata e registro de auditoria.
- Um dispositivo revogado não recebe novos comandos nem pode publicar alterações.
- Nome do computador e nome da raiz são rótulos, não mecanismos de autenticação.

## 4. Escopo de caminhos e proteção do disco

- O caminho absoluto da raiz é configurado e mantido localmente pelo administrador.
- A nuvem recebe apenas a identidade lógica da raiz e caminhos relativos normalizados.
- O agente rejeita caminhos absolutos, caminhos UNC inesperados, segmentos `..`, nomes que escapem da raiz, caracteres inválidos e destinos fora da raiz autorizada.
- O agente não segue junctions, symlinks ou reparse points para fora da raiz sem política explícita e validada.
- Não aceitar caminho de destino arbitrário enviado pela interface.
- Não executar comandos de shell, PowerShell, scripts, executáveis ou instruções SQL recebidos da nuvem.
- Toda operação de arquivo deve ser construída a partir de um tipo enumerado e de identificadores/path keys previamente validados.

## 5. Catálogo inicial de comandos permitidos

| Comando | Comportamento exigido |
|---|---|
| `download_file` | Baixar para arquivo temporário, validar tamanho e SHA-256, depois publicar atomicamente |
| `upload_file` | Ler arquivo dentro da raiz autorizada, calcular hash e enviar para API/Storage |
| `create` / `update` | Atualizar metadados e, quando aplicável, conteúdo com revisão-base |
| `move` | Mover dentro da mesma raiz após validar origem, destino e colisões |
| `archive` | Aplicar estrutura/nome de arquivamento definido pela regra validada no servidor |
| `trash` | Mover para área de lixeira controlada; não excluir permanentemente |
| `restore` | Restaurar somente se destino não causar colisão; caso contrário gerar conflito |
| `folder_create` | Criar pasta dentro da raiz autorizada |
| `folder_rename` / `folder_move` | Renomear/mover pasta dentro da raiz, validando recursivamente colisões |
| `folder_tombstone` | Marcar pasta para remoção lógica; remoção física depende de regra segura e pasta vazia |
| `reconcile` | Comparar manifesto com disco e relatar diferenças, sem sobrescrita automática |

Comandos desconhecidos, campos extras críticos, caminhos inválidos ou combinações incompatíveis devem ser rejeitados e registrados.

## 6. Regras de execução segura

- Cada operação tem UUID e chave de idempotência. Repetir a mesma entrega não pode duplicar a ação.
- Antes de executar, validar que o dispositivo, raiz e documento ainda estão ativos e autorizados.
- Verificar revisão-base e hash esperado.
- Para escrita: criar arquivo temporário na mesma unidade, validar SHA-256 e tamanho, então substituir por operação atômica quando suportada.
- Para movimento: validar origem, destino, colisão e revisão; não substituir destino existente.
- Para exclusão: usar tombstone/lixeira lógica. Exclusão física exige política separada, retenção, confirmação e auditoria.
- Em erro, manter o original e registrar código/diagnóstico. Não repetir indefinidamente uma operação não recuperável.
- O agente confirma sucesso somente depois de validar o estado final no disco.
- Operações de pasta devem registrar a lista/efeito esperado, para impedir que uma ordem ampla atinja conteúdo não relacionado.

## 7. Alterações locais detectadas

O agente combina monitoramento de eventos do sistema de arquivos com varredura periódica e comparação de SHA-256/tamanho.

- Alteração causada pelo próprio agente deve ser correlacionada ao ID da operação para não ser reenviada como alteração externa.
- Eventos duplicados ou fora de ordem são consolidados por caminho e hash.
- Arquivo novo é cadastrado como candidato em **Arquivos aguardando importação**.
- A descoberta não faz upload definitivo, não cria documento ativo e não move/apaga o arquivo.
- A tela de revisão mostra caminho relativo, nome, tamanho, data e hash, além de possíveis duplicidades.
- A verificação de duplicidade é uma sugestão; não descarta registros nem arquivos automaticamente.
- Somente após aprovação explícita o fluxo de importação cria o documento e transfere o PDF.
- Arquivo alterado, renomeado ou removido localmente é relatado à nuvem; a API aplica regras de conflito e permissões antes de atualizar o documento central.

## 8. Concorrência e conflitos

- Cada documento tem revisão monotônica no servidor.
- Toda mutação sincronizável declara a revisão-base que leu.
- Se a revisão atual divergir da revisão-base, não aplicar atualização destrutiva.
- Preservar snapshot local e snapshot da nuvem, registrar conflito e permitir resolução explícita.
- Se dois dispositivos alterarem o mesmo arquivo, manter ambas as versões até decisão.
- Uma exclusão concorrente com edição nunca apaga a edição sem política explícita.
- Hash igual pode permitir otimização de armazenamento, mas não autoriza mesclar ou apagar registros documentais distintos.

## 9. Fila, repetição e recuperação

Estados mínimos: `pending`, `processing`, `completed`, `retry`, `failed`, `cancelled`.

- Reivindicação de operação deve usar lease com prazo e transação atômica.
- Lease expirado pode ser retomado por outro ciclo do mesmo agente, sem duplicar efeito.
- Aplicar backoff progressivo para erros transitórios.
- Erros permanentes vão para estado de falha e aparecem no painel.
- Persistir fila localmente para que reinício do Windows não perca trabalho ainda não confirmado.
- Na inicialização, reconciliar operações em andamento antes de aceitar novos comandos.
- Manter heartbeat/última atividade, versão do agente e estado da raiz.

## 10. Auditoria e observabilidade

Registrar, no mínimo:
- dispositivo e raiz;
- ID da operação e chave de idempotência;
- usuário que originou a ação, quando houver;
- tipo de operação e documento/pasta afetados;
- revisão-base e revisão final;
- hash e tamanho antes/depois quando aplicável;
- início, fim, tentativas e resultado;
- erro técnico sem incluir senhas, tokens ou conteúdo sensível.

A interface deve mostrar última comunicação, última varredura, itens aguardando importação, fila pendente, falhas e conflitos.

## 11. API segura — responsabilidades obrigatórias

A API/Edge Functions deve:
- autenticar a credencial do dispositivo e restringir cada consulta ao dispositivo autenticado;
- validar sessão/permissões do usuário para ações iniciadas pela interface;
- validar acesso ao documento e regras de grupo existentes;
- gerar operações com payload mínimo e esquema versionado;
- reivindicar operações atomicamente e controlar leases;
- validar hash, tamanho, tipo MIME e limite de upload;
- validar confirmações contra operação, dispositivo, revisão e hash esperados;
- impedir que o agente altere `owner_user_id`, status de revogação ou identidade do próprio dispositivo;
- limitar taxa, tamanho de payload e frequência de polling;
- registrar auditoria e rejeitar replay fora da janela/estado permitido.

## 12. Testes obrigatórios antes da ativação

1. Windows 10, Windows 11 e Windows Server suportados no ambiente-alvo.
2. Reinício do serviço e reinício completo do computador.
3. Internet indisponível durante horas e recuperação posterior.
4. Queda durante upload, download, rename e move.
5. Entrega duplicada da mesma operação.
6. Dois dispositivos alterando o mesmo documento.
7. Arquivo novo detectado sem importação automática.
8. Caminho com `..`, UNC, junction, symlink e colisão de nomes.
9. Revogação de dispositivo com comandos pendentes.
10. Usuário sem permissão tentando consultar, alterar ou excluir documento.
11. Hash divergente e arquivo corrompido.
12. Lixeira/restauração e retenção sem perda de conteúdo.

## 13. Decisões ainda abertas — não presumir

- Versão mínima exata do Windows Server e do Windows 10 a suportar.
- Tecnologia/versão final do runtime do agente.
- Se o serviço será instalado por máquina ou por usuário.
- Política de retenção e aprovação para exclusão física definitiva.
- Se cada usuário poderá registrar dispositivos ou se somente administradores.
- Limites de tamanho e política para arquivos PDF grandes.
- Como será o pareamento inicial e recuperação de credencial perdida.

Essas decisões devem ser fechadas antes de implementar o agente e antes de liberar operações destrutivas.
