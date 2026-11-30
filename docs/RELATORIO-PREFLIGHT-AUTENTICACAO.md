# Relatorio do preflight de autenticacao

Data: 2026-11-30
Branch: `desenvolvimento-sincronizacao`
Status: diagnostico somente leitura concluido parcialmente; nenhuma alteracao aplicada ao Supabase.

## Resultados confirmados

### Tabela public.profiles

Colunas observadas:
- `id uuid NOT NULL`
- `username text NOT NULL`
- `full_name text NOT NULL DEFAULT ''`
- `role text NOT NULL DEFAULT 'operator'`
- `active boolean NOT NULL DEFAULT true`
- `permissions jsonb NOT NULL DEFAULT '{}'`
- `legacy_user_id text NULL`
- `created_at timestamptz NOT NULL DEFAULT now()`
- `updated_at timestamptz NOT NULL DEFAULT now()`

Indices observados:
- `profiles_pkey`: unico em `id`.
- `profiles_username_lower_uidx`: unico em `lower(username)`; evita duplicidade ignorando maiusculas/minusculas.

Politicas RLS observadas:
- SELECT: usuario autenticado le o proprio perfil; administrador pode ler os demais.
- UPDATE: administrador pode atualizar perfis, com verificacao tambem em `WITH CHECK`.

Nao foram encontrados triggers diretamente em `public.profiles`.

### Criacao automatica do perfil

Foi encontrado o trigger `on_auth_user_created_profile`, AFTER INSERT em `auth.users`, que executa `public.handle_new_auth_user()`.

Definicao observada da funcao:
- cria um perfil com o mesmo UUID de `auth.users`;
- usa `raw_user_meta_data.username`, em minusculas;
- se o metadata username estiver ausente, deriva o username da parte anterior a @ em `email`;
- cria o perfil com role `operator`, active `true` e permissions `{}`.

Implicacao: qualquer fluxo de provisionamento central deve fornecer username valido nos metadados e considerar que o trigger ja cria o perfil. Nao inserir um segundo perfil para o mesmo usuario.

### Contagem de contas

Resultado confirmado duas vezes:
- `total_auth_users = 0`
- `total_profiles = 0`
- `auth_users_without_profile = 0`
- `profiles_without_auth_user = 0`

Nao ha contas centrais existentes a reconciliar no projeto consultado. Isso nao significa que os usuarios locais do navegador possam ser descartados; eles devem ser preservados e tratados em fluxo separado de ativacao central.

## Decisoes para a implementacao

1. Manter username como identificador visivel de login.
2. Resolver username para a identidade Auth somente no servidor.
3. Nao expor leitura geral de `profiles` a usuarios comuns.
4. Nao confiar em role, permissions, active ou user_id enviados pelo cliente.
5. Nao colocar `service_role` ou alias interno no navegador ou no agente Windows.
6. Nao substituir o login local/offline nesta etapa.
7. Nao executar migracoes, criar usuarios ou alterar configuracoes no projeto Supabase atual durante o desenvolvimento.

## Pendencias antes de escrever e testar a implementacao

- Confirmar a estrutura das colunas Auth necessarias, em especial `auth.users.email` e os metadados usados pelo trigger.
- Confirmar restricoes/checks de `profiles.username` e demais constraints relevantes.
- Definir e testar em projeto isolado o formato do identificador tecnico interno, a configuracao de confirmacao Auth e o procedimento seguro de primeiro acesso/reset sem exigir email pessoal.
- Definir rate limit persistente e testes contra enumeracao de usernames.
- Testar o fluxo completo em ambiente isolado antes de qualquer integracao ao `index.html`.

## Seguranca e escopo

Este relatorio registra somente resultados de consultas de leitura fornecidos durante o diagnostico. Nenhuma conta, senha, funcao, tabela, policy, trigger ou configuracao foi modificada. A branch `main` e o ambiente de producao permanecem fora do escopo.

### Colunas Auth relevantes

Consulta somente de estrutura confirmou:
- `auth.users.id uuid NOT NULL`
- `auth.users.email character varying NULL`
- `auth.users.email_confirmed_at timestamptz NULL`
- `auth.users.raw_app_meta_data jsonb NULL`
- `auth.users.raw_user_meta_data jsonb NULL`

A coluna `email` aceitar NULL no banco nao significa que o fluxo de senha do Supabase Auth aceite username diretamente. A documentacao oficial descreve `signInWithPassword` com email+senha ou telefone+senha; nao existe credencial username nativa nesse metodo. Portanto, o alias tecnico continua sendo apenas uma hipotese a validar em projeto isolado. Nao criar contas com email nulo esperando autenticar por username.

Referencias oficiais consultadas em 2026-11-30:
- https://supabase.com/docs/reference/javascript/auth-signinwithpassword
- https://supabase.com/docs/reference/javascript/auth-admin-createuser
- https://supabase.com/docs/guides/auth/passwords

Pendencia adicional: testar em projeto isolado se alias sintetico em dominio reservado, confirmado administrativamente e nunca usado para envio de email, pode ser criado e autenticado de forma confiavel; definir tambem recuperacao/rotacao de senha sem email pessoal. Se nao passar, reavaliar provedor/arquitetura antes de integrar.


### Constraints de public.profiles

Consulta somente de leitura confirmou:
- `profiles_id_fkey`: `profiles.id` referencia `auth.users(id)` com `ON DELETE CASCADE`.
- `profiles_pkey`: chave primaria em `id`.
- `profiles_role_check`: somente `admin` e `operator`.
- `profiles_username_format`: username deve corresponder a `^[a-z0-9._-]{2,30}$`.

Conclusao: usernames comuns com 2 a 30 caracteres, em minusculas, usando letras, numeros, ponto, hifen ou sublinhado, sao compativeis com a constraint atual. O provisionamento precisa normalizar/validar o username antes de criar o usuario Auth e tratar conflito de unicidade. A constraint nao valida nem comprova o formato de alias tecnico de email, nem demonstra que o Supabase Auth aceite esse alias para login por senha.

Nenhuma alteracao foi aplicada ao banco; a validacao do alias continua restrita a ambiente isolado.


### Teste isolado de alias tecnico — 2026-11-30

Executado pelo usuario em projeto Supabase separado (`ArquivoDigital-Testes`), sem alterar o projeto principal:

1. Criacao administrativa de usuario com email tecnico `usuario.teste@login.arquivodigital.invalid` e confirmacao automatica: aceita pelo painel.
2. Autenticacao por senha no endpoint Auth `/auth/v1/token?grant_type=password` usando a Publishable Key: **sucesso confirmado** (`SUCESSO: LOGIN REALIZADO`).

Conclusao: o Supabase Auth aceitou criar a conta com esse alias e autenticar com email+senha. Isso valida a viabilidade tecnica inicial de usar um alias sintetico como identidade interna, mantendo username como identificador apresentado ao usuario.

Limites do teste: ainda nao valida o fluxo completo username -> resolucao server-side -> alias -> Auth; nao valida recuperacao/reset sem email pessoal, rotacao do alias, unicidade, desativacao, rate limit, protecao contra enumeracao, comportamento de notificacoes/envio de email ou integracao com o trigger `handle_new_auth_user()`. Esses itens continuam obrigatorios antes de qualquer uso em producao.

Proximo passo: testar o provisionamento no projeto isolado com metadata `username` valido e confirmar que o trigger cria exatamente um perfil correto; em seguida desenhar a Edge Function/RPC privada de resolucao username para alias. Nenhuma credencial, token ou senha foi registrada neste relatorio.


### Teste de criacao automatica do perfil — 2026-11-30

No projeto isolado `ArquivoDigital-Testes`:
- Foi criada a tabela `public.profiles`, a funcao `handle_new_auth_user()` e o trigger `on_auth_user_created_profile`, sem remover os usuarios de teste.
- Foi criado manualmente o usuario `hugo.teste@login.arquivodigital.invalid`, com confirmacao automatica.
- A consulta de verificacao retornou: email `hugo.teste@login.arquivodigital.invalid`, username `hugo.teste`, full_name vazio, role `operator`, active `true`.

Conclusao: o trigger criou automaticamente um perfil correspondente ao novo usuario Auth. Como o painel nao ofereceu campo de User Metadata e nenhum metadata foi fornecido, o username veio do trecho anterior a @ do alias tecnico, conforme o fallback ja existente na funcao. Este teste confirma o fallback e a criacao do perfil; ainda nao comprova o caminho com `raw_user_meta_data.username` explicitamente preenchido.

Proximo passo: validar o fluxo completo de login usando username como entrada, com resolucao do alias no servidor, e definir o provisionamento de novas contas com username validado. Continuam pendentes recuperacao/rotacao de senha sem email pessoal, rate limit, protecao contra enumeracao, desativacao e testes de conflito/duplicidade.
