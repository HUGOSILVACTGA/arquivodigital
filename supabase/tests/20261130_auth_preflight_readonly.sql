-- ARQUIVO DIGITAL
-- DIAGNOSTICO SOMENTE LEITURA: preflight da autenticacao por username.
-- Execute apenas no SQL Editor do projeto de DESENVOLVIMENTO.
-- Nao altera dados, tabelas, funcoes, usuarios ou configuracoes.
-- Nao retorna emails, hashes, tokens ou registros pessoais.

-- 1) Colunas relevantes do perfil (somente estrutura).
select
  column_name,
  data_type,
  is_nullable,
  column_default
from information_schema.columns
where table_schema = 'public'
  and table_name = 'profiles'
order by ordinal_position;

-- 2) Indices e restricoes de username/perfil.
select
  indexname,
  indexdef
from pg_indexes
where schemaname = 'public'
  and tablename = 'profiles'
order by indexname;

select
  con.conname as constraint_name,
  pg_get_constraintdef(con.oid) as definition
from pg_constraint con
join pg_class rel on rel.oid = con.conrelid
join pg_namespace ns on ns.oid = rel.relnamespace
where ns.nspname = 'public'
  and rel.relname = 'profiles'
order by con.conname;

-- 3) Triggers ligadas ao cadastro Auth e aos perfis.
select
  n.nspname as schema_name,
  c.relname as table_name,
  t.tgname as trigger_name,
  pg_get_triggerdef(t.oid, true) as trigger_definition,
  p.proname as function_name,
  pn.nspname as function_schema
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = t.tgfoid
join pg_namespace pn on pn.oid = p.pronamespace
where not t.tgisinternal
  and (
    (n.nspname = 'auth' and c.relname = 'users')
    or (n.nspname = 'public' and c.relname = 'profiles')
  )
order by n.nspname, c.relname, t.tgname;

-- 4) Definicao da funcao que cria o profile automaticamente.
-- O resultado contem codigo SQL, nao dados de usuarios.
select
  n.nspname as function_schema,
  p.proname as function_name,
  pg_get_functiondef(p.oid) as function_definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where p.proname = 'handle_new_auth_user'
  and n.nspname = 'public';

-- 5) Nomes das colunas Auth relevantes para compatibilidade.
-- Somente nomes/tipos; nenhum registro de auth.users e consultado.
select
  column_name,
  data_type,
  is_nullable
from information_schema.columns
where table_schema = 'auth'
  and table_name = 'users'
  and column_name in ('id','email','phone','email_confirmed_at','created_at','raw_user_meta_data','raw_app_meta_data')
order by ordinal_position;

-- 6) RLS e politicas existentes em profiles.
select
  c.relrowsecurity as rls_enabled,
  c.relforcerowsecurity as force_rls
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname = 'profiles';

select
  policyname,
  permissive,
  roles,
  cmd,
  qual,
  with_check
from pg_policies
where schemaname = 'public'
  and tablename = 'profiles'
order by policyname;
