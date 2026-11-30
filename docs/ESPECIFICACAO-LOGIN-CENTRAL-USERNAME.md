# Especificacao de implementacao: login central por username

Status: especificacao tecnica; depende do resultado de `20261130_auth_preflight_readonly.sql`.
Branch autorizada: `desenvolvimento-sincronizacao`.
Nao aplicar em producao e nao substituir o login local nesta etapa.

## 1. Contrato externo da Edge Function

Endpoint: `POST /functions/v1/auth-username-login`

Entrada JSON:
- `username`: string, normalizada com trim e lowercase; validar comprimento 2..30 e formato ja aceito por profiles.
- `password`: string; validar tamanho maximo seguro sem registrar o valor.

Resposta de sucesso:
- sessao Supabase Auth no formato suportado pelo cliente oficial;
- perfil publico minimo: id, username, full_name, role, permissions;
- nenhum email/alias interno, segredo, hash, service_role ou dado administrativo.

Resposta de falha:
- mensagem generica para username inexistente, conta inativa ou senha incorreta;
- nao revelar se a conta existe;
- status e formato uniformes sempre que possivel.

A funcao nao aceita do cliente: user_id, role, permissions, active, email, alias, owner_user_id, device_id ou qualquer campo de autoridade.

## 2. Resolucao username -> identidade Auth

A resolucao deve acontecer apenas no servidor. Preferencia tecnica a validar:
- funcao SQL estreita, com `SECURITY DEFINER`, que recebe username normalizado;
- faz join de `public.profiles.id` com `auth.users.id`;
- retorna somente o identificador de login Auth necessario a autenticacao, e somente para a Edge Function usando `service_role`;
- exige profile ativo e username unico;
- `EXECUTE` revogado de `PUBLIC`, `anon` e `authenticated`; concedido somente a `service_role`;
- `search_path` fixo e nomes de objetos qualificados;
- nenhuma consulta direta a `auth.users` a partir do navegador.

A funcao SQL nao deve ser escrita/aplicada ate o preflight confirmar os nomes, tipos, trigger e relacoes reais. Nao assumir que `email` ou alias tecnico ja existe.

## 3. Fluxo da Edge Function

1. Exigir HTTPS e POST; validar content-type e tamanho do corpo.
2. Normalizar username e validar password sem alterar seu conteudo.
3. Aplicar rate limit persistente por combinacao de origem e username normalizado, com limites e janela definidos antes do deploy.
4. Resolver identidade Auth usando RPC privada server-side.
5. Se nao houver identidade ou profile ativo, executar caminho de falha generico com custo/tempo semelhante.
6. Criar cliente Auth publico no servidor usando somente a anon key e chamar `signInWithPassword` com o identificador interno resolvido e a senha recebida.
7. Revalidar profile ativo e devolver sessao + perfil minimo. Nunca devolver o identificador interno.
8. Nao registrar corpo, senha, token completo ou alias em logs.
9. Responder genericamente em falhas de resolucao/autenticacao; registrar apenas codigo interno de erro sem segredo.

Secrets:
- `SUPABASE_URL` e `SUPABASE_ANON_KEY` podem ser usados pelo cliente Auth da funcao;
- `SUPABASE_SERVICE_ROLE_KEY` somente no servidor para chamar a RPC privada;
- nenhum secret e embutido no bundle web ou no agente Windows.

## 4. Cadastro, primeiro acesso e redefinicao

Sao fluxos administrativos separados do login:
- exigir sessao valida de administrador central;
- validar permissoes no servidor, nunca confiar no role recebido do navegador;
- criar/atualizar Auth e profile de forma consistente;
- tratar a trigger `handle_new_auth_user()` para impedir profile duplicado ou username incorreto;
- permitir primeiro acesso por convite/codigo de uso unico, expiravel e armazenado como hash;
- redefinir senha sem exigir email pessoal, por fluxo aprovado pelo administrador;
- desativar acesso remoto e revogar dispositivos sem apagar documentos;
- registrar auditoria sem guardar senha, codigo de convite ou token.

Nao provisionar usuarios privilegiados a partir de dados locais enviados pelo navegador. O administrador inicial deve ser estabelecido por procedimento controlado no ambiente de desenvolvimento.

## 5. Compatibilidade com contas locais atuais

- Nao converter hash SHA-256 local em senha Auth.
- Preservar usuarios, nomes, username, permissoes, historicos e backups.
- Conta ainda nao ativada no Auth permanece utilizavel no modo local/offline, conforme regra de transicao definida.
- Sessao local nunca autoriza chamadas remotas nem sincronizacao.
- Vinculacao central exige primeiro acesso seguro; nao inferir identidade somente de um registro local.

## 6. Testes bloqueadores antes da integracao

- username valido + senha correta;
- username inexistente, senha errada e conta inativa retornam falha indistinguivel;
- username com variacao de caixa/espacos conforme regra de normalizacao;
- rate limit e atraso progressivo;
- sessao expirada e refresh;
- usuario operator nao consegue provisionar/admin;
- profile e trigger nao duplicam cadastro;
- username duplicado e username malformado sao rejeitados;
- alias/email interno nunca aparece na resposta, logs ou interface;
- desativacao impede novo login e chamadas protegidas;
- RLS continua limitando documentos e grupos;
- offline local continua funcional e nao ganha acesso remoto;
- service_role ausente do bundle web e do agente;
- fluxo de convite/reset expirado, reutilizado e invalido;
- testes de falha parcial no cadastro e compensacao.

## 7. Portoes de liberacao

Nao implementar a RPC nem publicar a Edge Function ate receber e revisar o resultado do preflight. Nao integrar o `index.html` ate os testes isolados passarem. Nao executar migracoes ou alterar usuarios no projeto Supabase atual sem ambiente isolado confirmado e autorizacao especifica.
