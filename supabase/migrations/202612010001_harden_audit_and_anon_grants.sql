-- ARQUIVO DIGITAL
-- Protecao de autoria da auditoria e remocao de grants anon desnecessarios.
-- Alvo: projeto principal existente, apos revisao e validacao em ambiente de teste.
--
-- EFEITOS:
-- 1) Novos registros feitos por usuarios autenticados recebem a autoria do auth.uid()
--    e os dados correspondentes de public.profiles.
-- 2) Escritas confiaveis via service_role/SQL administrativo podem preservar autoria
--    historica fornecida pelo processo de importacao.
-- 3) anon perde grants diretos nas 16 tabelas existentes; authenticated e service_role
--    mantem os grants atuais, e as politicas RLS continuam sendo aplicadas.
--
-- NAO EXECUTAR antes de validar no ambiente de teste e conferir o fluxo de importacao.

begin;

create or replace function public.set_audit_actor()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_user_id uuid;
  v_username text;
  v_full_name text;
begin
  v_user_id := auth.uid();

  if v_user_id is not null then
    select p.username, p.full_name
      into v_username, v_full_name
    from public.profiles p
    where p.id = v_user_id
      and p.active = true;

    if not found then
      raise exception 'Perfil ativo nao encontrado para registrar a auditoria.'
        using errcode = '42501';
    end if;

    -- Nunca confiar na autoria enviada pelo navegador.
    new.actor_user_id := v_user_id;
    new.actor_login := v_username;
    new.actor_name := coalesce(nullif(btrim(v_full_name), ''), v_username);

    return new;
  end if;

  -- Importacoes e rotinas administrativas confiaveis podem preservar
  -- a autoria original dos registros legados.
  if coalesce(auth.role(), '') = 'service_role'
     or session_user in ('postgres', 'supabase_admin') then
    return new;
  end if;

  raise exception 'Autoria nao autenticada: gravacao de auditoria recusada.'
    using errcode = '42501';
end;
$function$;

revoke all on function public.set_audit_actor()
  from public, anon, authenticated, service_role;

drop trigger if exists activity_history_set_actor on public.activity_history;
create trigger activity_history_set_actor
before insert on public.activity_history
for each row execute function public.set_audit_actor();

drop trigger if exists audit_events_set_actor on public.audit_events;
create trigger audit_events_set_actor
before insert on public.audit_events
for each row execute function public.set_audit_actor();

-- Todas as 16 tabelas atuais possuem RLS ativo e politicas destinadas
-- a authenticated. Nao existe politica anon identificada na auditoria.
revoke all privileges on table
  public.activity_history,
  public.app_groups,
  public.app_settings,
  public.audit_events,
  public.backup_import_items,
  public.backup_imports,
  public.companies,
  public.document_group_access,
  public.document_history,
  public.document_types,
  public.documents,
  public.folder_catalog,
  public.group_members,
  public.learning_models,
  public.learning_rules,
  public.profiles
from anon;

commit;
