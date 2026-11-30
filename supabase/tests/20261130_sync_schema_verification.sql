-- ARQUIVO DIGITAL
-- Verificacao pos-migracao da infraestrutura de sincronizacao.
-- SOMENTE LEITURA: nao cria, altera ou remove objetos/dados.
-- Executar apenas em banco de desenvolvimento depois de aplicar a migracao.

do $$
declare
  v_table text;
  v_tables text[] := array[
    'sync_devices',
    'sync_roots',
    'sync_file_manifest',
    'sync_operations',
    'sync_conflicts',
    'sync_file_candidates'
  ];
  v_rls boolean;
  v_policy_count integer;
begin
  foreach v_table in array v_tables loop
    if to_regclass(format('public.%I', v_table)) is null then
      raise exception 'Tabela ausente: public.%', v_table;
    end if;

    select c.relrowsecurity
      into v_rls
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relname = v_table;

    if not coalesce(v_rls, false) then
      raise exception 'RLS nao esta habilitado em public.%', v_table;
    end if;

    -- Nenhum papel usado pelo cliente pode escrever ou alterar a estrutura.
    if has_table_privilege('anon', format('public.%I', v_table), 'INSERT')
       or has_table_privilege('anon', format('public.%I', v_table), 'UPDATE')
       or has_table_privilege('anon', format('public.%I', v_table), 'DELETE')
       or has_table_privilege('anon', format('public.%I', v_table), 'TRUNCATE')
       or has_table_privilege('anon', format('public.%I', v_table), 'REFERENCES')
       or has_table_privilege('anon', format('public.%I', v_table), 'TRIGGER')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'INSERT')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'UPDATE')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'DELETE')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'TRUNCATE')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'REFERENCES')
       or has_table_privilege('authenticated', format('public.%I', v_table), 'TRIGGER') then
      raise exception 'Privilegio de escrita/DDL encontrado em public.%', v_table;
    end if;

    if not has_table_privilege('authenticated', format('public.%I', v_table), 'SELECT') then
      raise exception 'SELECT ausente para authenticated em public.%', v_table;
    end if;

    select count(*) into v_policy_count
      from pg_policies
     where schemaname = 'public' and tablename = v_table;

    if v_policy_count = 0 then
      raise exception 'Nenhuma policy RLS encontrada em public.%', v_table;
    end if;
  end loop;

  if not exists (
    select 1 from information_schema.columns
     where table_schema = 'public'
       and table_name = 'documents'
       and column_name = 'revision'
       and data_type = 'bigint'
       and is_nullable = 'NO'
  ) then
    raise exception 'Coluna public.documents.revision ausente ou com tipo incorreto';
  end if;

  if not exists (
    select 1 from pg_trigger
     where tgrelid = 'public.documents'::regclass
       and tgname = 'documents_set_sync_revision'
       and not tgisinternal
       and not tgenabled = 'D'
  ) then
    raise exception 'Trigger documents_set_sync_revision ausente ou desabilitado';
  end if;

  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.sync_roots'::regclass
       and contype = 'u'
       and conkey = array[
         (select attnum from pg_attribute
           where attrelid = 'public.sync_roots'::regclass and attname = 'id'),
         (select attnum from pg_attribute
           where attrelid = 'public.sync_roots'::regclass and attname = 'device_id')
       ]::smallint[]
  ) then
    raise exception 'UNIQUE (id, device_id) ausente em sync_roots';
  end if;

  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.sync_file_manifest'::regclass
       and conname = 'sync_manifest_root_device_fk'
       and contype = 'f'
  ) then
    raise exception 'FK composta raiz/dispositivo ausente no manifesto';
  end if;

  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.sync_file_candidates'::regclass
       and conname = 'sync_candidates_root_device_fk'
       and contype = 'f'
  ) then
    raise exception 'FK composta raiz/dispositivo ausente nos candidatos';
  end if;

  raise notice 'OK: tabelas, RLS, privilegios, policies, revisao e vinculos compostos verificados.';
end
$$;

-- Resultado complementar: lista as policies efetivamente instaladas.
select
  schemaname,
  tablename,
  policyname,
  cmd,
  roles,
  qual,
  with_check
from pg_policies
where schemaname = 'public'
  and tablename in (
    'sync_devices','sync_roots','sync_file_manifest',
    'sync_operations','sync_conflicts','sync_file_candidates'
  )
order by tablename, policyname;
