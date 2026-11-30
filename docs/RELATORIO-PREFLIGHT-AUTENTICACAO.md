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
