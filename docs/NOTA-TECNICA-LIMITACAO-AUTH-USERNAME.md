# Nota tecnica: login por username no Supabase Auth

Data: 2026-11-30
Branch: `desenvolvimento-sincronizacao`
Status: analise documental; nenhuma conta ou configuracao foi alterada.

## Resultado confirmado

A estrutura consultada mostra que `auth.users.email` aceita NULL e que os metadados de usuario sao JSONB. Isso descreve o schema do banco, mas nao define os identificadores aceitos pelo fluxo de autenticacao.

A API oficial `signInWithPassword` aceita email+senha ou telefone+senha. Ela nao oferece username como identificador nativo. A API administrativa `createUser` documenta a criacao com email ou telefone. Portanto, nao devemos implementar uma chamada de login usando somente username diretamente no Supabase Auth, nem criar usuarios com email NULL presumindo que poderao autenticar por senha.

Fontes oficiais:
- Sign in with password: https://supabase.com/docs/reference/javascript/auth-signinwithpassword
- Admin createUser: https://supabase.com/docs/reference/javascript/auth-admin-createuser
- Password-based Auth: https://supabase.com/docs/guides/auth/passwords

## Caminho em avaliacao

Manter a tela publica com username+senha e fazer a resolucao username -> identidade de autenticacao exclusivamente no servidor. Uma possibilidade e um alias tecnico interno, unico e gerado pelo servidor, associado ao usuario Auth. O alias nunca sera mostrado ao usuario nem retornado ao navegador.

Esse caminho ainda NAO esta aprovado. Precisa ser testado em projeto Supabase isolado, incluindo:
1. Aceitacao do formato de alias pelo Auth.
2. Criacao administrativa com confirmacao sem envio de email.
3. Login por senha com o alias.
4. Garantia de que nenhum email seja enviado para endereco inexistente.
5. Recuperacao e troca de senha sem email pessoal.
6. Unicidade, rotacao, desativacao e resposta generica contra enumeracao.
7. Compatibilidade com o trigger `handle_new_auth_user()` e a constraint de username.

Nao usar dominio de terceiros, email real de outra pessoa, nem dominio reservado sem validar o comportamento do provedor. Nao persistir alias em campos editaveis pelo usuario. A resolucao e os segredos privilegiados permanecem server-side.

## Alternativa se alias nao for confiavel

Nao forcar Supabase Auth a cumprir um fluxo que nao suporta nativamente. Comparar outro provedor de identidade que aceite username+password ou uma arquitetura de identidade propria com revisao de seguranca, avaliando impacto em JWT, RLS e sincronizacao. Essa decisao exige teste antes de qualquer migracao.

## Limites desta etapa

- Nao alterar `index.html`.
- Nao criar usuarios no projeto atual.
- Nao alterar Auth settings, triggers, policies ou tabelas.
- Nao executar migrations.
- Nao mexer na branch `main`.
- Preservar login local/offline e todos os dados existentes.
