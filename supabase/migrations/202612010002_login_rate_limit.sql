-- ARQUIVO DIGITAL
-- Controle de tentativas de login por usuario e origem.
-- Dependencia: public.profiles existente.
-- A tabela e a RPC sao acessiveis somente pelo service_role no servidor.

begin;

create table if not exists public.login_rate_limits (
  username text not null,
  ip_hash text not null,
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  blocked_until timestamptz,
  last_attempt_at timestamptz not null default now(),
  primary key (username, ip_hash),
  constraint login_rate_limits_username_format
    check (username ~ '^[a-z0-9._-]{2,30}$'),
  constraint login_rate_limits_ip_hash_format
    check (ip_hash ~ '^[0-9a-f]{64}$')
);

alter table public.login_rate_limits enable row level security;

revoke all privileges on table public.login_rate_limits
  from public, anon, authenticated;
grant select, insert, update, delete on table public.login_rate_limits
  to service_role;

create or replace function public.manage_login_rate_limit(
  p_username text,
  p_ip_hash text,
  p_action text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_blocked_until timestamptz;
begin
  if p_username is null
     or p_username !~ '^[a-z0-9._-]{2,30}$'
     or p_ip_hash is null
     or p_ip_hash !~ '^[0-9a-f]{64}$'
     or p_action is null
     or p_action not in ('check', 'failure', 'success') then
    raise exception 'Parametros invalidos para controle de login.'
      using errcode = '22023';
  end if;

  if p_action = 'check' then
    delete from public.login_rate_limits
    where last_attempt_at < now() - interval '24 hours';

    select l.blocked_until
      into v_blocked_until
    from public.login_rate_limits l
    where l.username = p_username
      and l.ip_hash = p_ip_hash;

    return v_blocked_until is null or v_blocked_until <= now();
  end if;

  if p_action = 'failure' then
    insert into public.login_rate_limits (
      username, ip_hash, failed_attempts, blocked_until, last_attempt_at
    )
    values (p_username, p_ip_hash, 1, null, now())
    on conflict (username, ip_hash) do update
      set failed_attempts = public.login_rate_limits.failed_attempts + 1,
          blocked_until = case
            when public.login_rate_limits.failed_attempts + 1 >= 8
              then now() + interval '15 minutes'
            else public.login_rate_limits.blocked_until
          end,
          last_attempt_at = now();

    return true;
  end if;

  delete from public.login_rate_limits
  where username = p_username
    and ip_hash = p_ip_hash;

  return true;
end;
$function$;

revoke all on function public.manage_login_rate_limit(text, text, text)
  from public, anon, authenticated;
grant execute on function public.manage_login_rate_limit(text, text, text)
  to service_role;

commit;
