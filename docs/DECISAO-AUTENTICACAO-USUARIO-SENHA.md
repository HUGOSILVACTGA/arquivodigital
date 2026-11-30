# Decisao tecnica: autenticacao por usuario e senha

Status: proposta para implementacao e teste em ambiente isolado.
Escopo: branch `desenvolvimento-sincronizacao`. Nao altera a autenticacao em producao.

## Objetivo

Manter a tela e a experiencia de acesso por **usuario + senha**. O usuario nao precisa informar nem possuir um endereco de e-mail para entrar no Arquivo Digital. A autenticacao central passa a ser validada pelo Supabase Auth, sem confiar na senha ou no hash guardado no navegador.

## Decisao de arquitetura

1. O identificador publico da conta continua sendo `profiles.username`, normalizado em minusculas e unico.
2. O Supabase Auth continua sendo o provedor de sessao, tokens e validacao de senha.
3. Uma Edge Function recebe usuario e senha por HTTPS. Ela consulta, usando credencial privilegiada somente no servidor, a identidade Auth associada ao username e realiza a autenticacao. O endereco interno usado pelo Auth, se necessario, e um alias tecnico nao entregavel, gerado pelo servidor; ele nunca aparece na interface nem e solicitado ao usuario.
4. A resposta ao navegador contem somente a sessao Auth e os dados publicos minimos do perfil. Nunca devolve service_role, segredo do agente ou dados internos de autenticacao.
5. Criacao, convite, redefinicao e desativacao de usuarios sao operacoes administrativas server-side. A funcao de criacao valida permissao de administrador e grava Auth + profile de forma consistente; falha parcial deve ser compensada/registrada.
6. O login local atual continua disponivel como modo local/offline durante a transicao. A sessao local nao concede acesso ao Supabase nem habilita sincronizacao remota.
7. A autorizacao de cada operacao continua sendo aplicada por RLS e pelas permissoes/grupos atuais. Estar autenticado nao significa poder ler ou alterar todos os documentos.

## Seguranca obrigatoria

- Nao colocar `service_role`, senha administrativa ou segredo de dispositivo em `index.html`, localStorage, IndexedDB, logs ou instalador.
- Aplicar limite de tentativas por IP e username, respostas genericas para usuario inexistente/senha incorreta e atraso progressivo; nao revelar se um username existe.
- Nao registrar senha, token completo ou alias interno em logs.
- Usar TLS, validacao de entrada, tamanho maximo de campos e protecao contra abuso.
- Revogacao/desativacao deve invalidar o acesso remoto e os dispositivos vinculados, sem apagar documentos.
- A senha Auth deve seguir politica minima configurada no projeto; nunca reutilizar o hash SHA-256 local como senha Auth.
- Nao permitir que a Edge Function aceite `user_id`, `role`, `permissions` ou `owner_user_id` fornecidos pelo cliente como autoridade.

## Transicao das contas existentes

As contas atuais do navegador guardam hashes locais com salt proprio e nao sao credenciais Supabase. Nao existe conversao segura desses hashes para a senha original.

Portanto:
- preservar os usuarios, nomes, usernames, perfis, permissoes e historicos no backup/migracao;
- vincular cada conta a uma identidade Auth central sem copiar o hash local;
- fazer o usuario definir uma senha central por fluxo administrativo seguro ou convite de primeiro acesso;
- manter modo local ate a conta central ser ativada;
- nao criar automaticamente uma conta central privilegiada a partir de dados enviados pelo navegador;
- nao exigir e-mail pessoal. Se a configuracao Auth exigir identificador de email, usar alias interno gerado e mantido exclusivamente no servidor.

## Sequencia de implementacao

1. Validar em projeto Supabase isolado como o projeto atual cria profiles e quais campos Auth sao obrigatorios.
2. Implementar e testar a Edge Function de login por username, sem revelar alias.
3. Implementar provisionamento administrativo e primeiro acesso/reset.
4. Testar login, bloqueio, desativacao, permissoes, sessao expirada e modo offline.
5. Somente depois integrar o `index.html` e as APIs do agente Windows.

## Condicoes para liberar

Nao migrar usuarios, trocar login atual ou executar SQL no projeto existente ate:
- testes passarem em ambiente isolado;
- fluxo de recuperacao/primeiro acesso estar definido;
- administrador inicial estar provisionado de forma segura;
- validacao de RLS e permissoes estar concluida;
- backup restauravel ter sido verificado.

## Riscos conhecidos a resolver no teste

- A funcao `handle_new_auth_user()` existente pode criar profiles automaticamente e precisa ser compatibilizada com o provisionamento por username para evitar duplicidade ou username derivado incorretamente.
- Confirmar se o projeto Auth aceita alias tecnico nao entregavel na configuracao atual e como sera feita a rotacao/recuperacao de senha sem e-mail pessoal.
- Definir rate limit persistente e protecao contra enumeracao de usernames.
- O login local legado nao deve ser tratado como prova de identidade remota.
