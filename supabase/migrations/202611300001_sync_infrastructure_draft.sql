-- ARQUIVO DIGITAL
-- RASCUNHO DE MIGRACAO: infraestrutura de sincronizacao
-- Compatibilidade-alvo do agente: Windows 10, Windows 11 e Windows Server.
--
-- ATENCAO:
-- 1. ESTE ARQUIVO E UM RASCUNHO PARA REVISAO. NAO EXECUTAR EM PRODUCAO.
-- 2. Nao altera nem remove registros existentes.
-- 3. Todas as tabelas novas ficam com RLS habilitado.
-- 4. Escritas do agente devem ocorrer por Edge Functions/RPC controladas,
--    usando credencial privilegiada somente no servidor. Nunca expor service_role.
-- 5. Antes da execucao: revisar politicas, grants, identidade do agente,
--    rotacao de credenciais, retencao e fluxo de revogacao.

begin;

-- Revisao otimista: cada alteracao sincronizavel do documento incrementa revision.
-- O incremento devera ser feito por uma funcao/servico transacional na integracao.
alter table public.documents
  add column if not exists revision bigint not null default 1;

comment on column public.documents.revision is
  'Revisao monotonicamente crescente do documento para controle de concorrencia na sincronizacao.';

-- A revisao e definida no banco, nunca aceita como valor escolhido pelo cliente.
create or replace function public.sync_bump_document_revision()
returns trigger
language plpgsql
set search_path = pg_catalog, public
as $function$
begin
  new.revision := old.revision + 1;
  new.updated_at := now();
  return new;
end;
$function$;

drop trigger if exists documents_set_sync_revision on public.documents;
create trigger documents_set_sync_revision
before update on public.documents
for each row execute function public.sync_bump_document_revision();

revoke all on function public.sync_bump_document_revision() from public, anon, authenticated;

-- Dispositivos registrados. instance_key e um identificador persistente gerado
-- pelo agente; nao e uma senha nem substitui autenticacao.
create table if not exists public.sync_devices (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references public.profiles(id) on delete restrict,
  instance_key text not null,
  device_name text not null,
  platform text not null default 'windows',
  os_version text,
  agent_version text,
  status text not null default 'pending'
    check (status in ('pending','active','offline','revoked','error')),
  last_seen_at timestamptz,
  revoked_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_devices_instance_key_nonempty check (length(trim(instance_key)) > 0),
  constraint sync_devices_device_name_nonempty check (length(trim(device_name)) > 0),
  constraint sync_devices_platform_check check (platform in ('windows'))
);

create unique index if not exists sync_devices_owner_instance_uidx
  on public.sync_devices(owner_user_id, instance_key);

create index if not exists sync_devices_owner_status_idx
  on public.sync_devices(owner_user_id, status);

-- Raizes logicas de sincronizacao. O caminho absoluto fica preferencialmente
-- na configuracao local do agente; root_key e um identificador estavel local.
create table if not exists public.sync_roots (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  root_key text not null,
  label text not null,
  enabled boolean not null default true,
  status text not null default 'pending'
    check (status in ('pending','active','paused','error','removed')),
  last_scan_at timestamptz,
  last_reconcile_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_roots_root_key_nonempty check (length(trim(root_key)) > 0),
  constraint sync_roots_label_nonempty check (length(trim(label)) > 0),
  constraint sync_roots_id_device_uidx unique (id, device_id)
);

create unique index if not exists sync_roots_device_key_uidx
  on public.sync_roots(device_id, root_key);

create index if not exists sync_roots_device_enabled_idx
  on public.sync_roots(device_id, enabled);

-- Manifesto: relacao entre documento e localizacao em cada dispositivo.
-- relative_path e sempre relativo a raiz; nunca usar diskPath absoluto como
-- identificador global. path_key deve ser normalizado pelo agente.
create table if not exists public.sync_file_manifest (
  id uuid primary key default gen_random_uuid(),
  document_id uuid not null references public.documents(id) on delete restrict,
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  root_id uuid not null references public.sync_roots(id) on delete restrict,
  relative_path text not null,
  path_key text not null,
  sha256 text,
  file_size bigint,
  file_modified_at timestamptz,
  document_revision bigint not null default 1,
  sync_state text not null default 'pending'
    check (sync_state in ('pending','synced','missing','changed','error','conflict')),
  last_synced_at timestamptz,
  last_seen_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_manifest_relative_path_nonempty check (length(trim(relative_path)) > 0),
  constraint sync_manifest_path_key_nonempty check (length(trim(path_key)) > 0),
  constraint sync_manifest_file_size_nonnegative check (file_size is null or file_size >= 0),
  constraint sync_manifest_sha256_format check (sha256 is null or sha256 ~ '^[0-9a-fA-F]{64}

create unique index if not exists sync_manifest_root_path_uidx
  on public.sync_file_manifest(root_id, path_key);

create index if not exists sync_manifest_document_idx
  on public.sync_file_manifest(document_id);

create index if not exists sync_manifest_device_state_idx
  on public.sync_file_manifest(device_id, sync_state);

-- Fila duravel. Cada registro representa uma operacao direcionada a um agente.
-- O processamento/lease e a idempotencia serao implementados no endpoint seguro.
create table if not exists public.sync_operations (
  id uuid primary key default gen_random_uuid(),
  target_device_id uuid not null references public.sync_devices(id) on delete restrict,
  origin_device_id uuid references public.sync_devices(id) on delete restrict,
  document_id uuid references public.documents(id) on delete restrict,
  created_by uuid references public.profiles(id) on delete set null,
  entity_type text not null default 'document'
    check (entity_type in ('document','folder','root','catalog','system')),
  operation_type text not null
    check (operation_type in (
      'create','update','move','archive','trash','restore','tombstone',
      'download_file','upload_file','folder_create','folder_rename',
      'folder_move','folder_tombstone','reconcile'
    )),
  idempotency_key text not null,
  base_revision bigint,
  target_revision bigint,
  payload jsonb not null default '{}'::jsonb,
  file_sha256 text,
  status text not null default 'pending'
    check (status in ('pending','processing','completed','retry','failed','cancelled')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  completed_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_operations_idempotency_nonempty check (length(trim(idempotency_key)) > 0)
);

create unique index if not exists sync_operations_device_idempotency_uidx
  on public.sync_operations(target_device_id, idempotency_key);

create index if not exists sync_operations_queue_idx
  on public.sync_operations(target_device_id, status, next_attempt_at, created_at);

create index if not exists sync_operations_document_idx
  on public.sync_operations(document_id, created_at desc);

-- Conflitos: preservar os dois lados para resolucao explicita.
create table if not exists public.sync_conflicts (
  id uuid primary key default gen_random_uuid(),
  document_id uuid references public.documents(id) on delete restrict,
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  operation_id uuid references public.sync_operations(id) on delete restrict,
  conflict_type text not null
    check (conflict_type in (
      'concurrent_edit','file_content_changed','path_collision',
      'delete_vs_update','revision_mismatch','unknown'
    )),
  local_snapshot jsonb not null default '{}'::jsonb,
  cloud_snapshot jsonb not null default '{}'::jsonb,
  status text not null default 'open'
    check (status in ('open','resolving','resolved','ignored')),
  resolution text,
  resolved_by uuid references public.profiles(id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists sync_conflicts_open_idx
  on public.sync_conflicts(status, created_at desc);

create index if not exists sync_conflicts_document_idx
  on public.sync_conflicts(document_id, created_at desc);

-- Arquivos descobertos no disco aguardando aprovacao humana.
-- A descoberta nunca importa nem remove o arquivo automaticamente.
create table if not exists public.sync_file_candidates (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  root_id uuid not null references public.sync_roots(id) on delete restrict,
  relative_path text not null,
  path_key text not null,
  file_name text not null,
  sha256 text,
  file_size bigint,
  file_modified_at timestamptz,
  status text not null default 'awaiting_review'
    check (status in (
      'awaiting_review','duplicate_candidate','approved','imported',
      'ignored','error','missing'
    )),
  possible_duplicate_document_id uuid references public.documents(id) on delete set null,
  imported_document_id uuid references public.documents(id) on delete set null,
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_candidates_relative_path_nonempty check (length(trim(relative_path)) > 0),
  constraint sync_candidates_path_key_nonempty check (length(trim(path_key)) > 0),
  constraint sync_candidates_file_name_nonempty check (length(trim(file_name)) > 0),
  constraint sync_candidates_file_size_nonnegative check (file_size is null or file_size >= 0),
  constraint sync_candidates_sha256_format check (sha256 is null or sha256 ~ '^[0-9a-fA-F]{64}

create unique index if not exists sync_candidates_root_path_uidx
  on public.sync_file_candidates(root_id, path_key);

create index if not exists sync_candidates_review_idx
  on public.sync_file_candidates(device_id, status, last_seen_at desc);

create index if not exists sync_candidates_hash_idx
  on public.sync_file_candidates(sha256)
  where sha256 is not null;

-- RLS e privilegios: clientes nao podem escrever diretamente nestas tabelas.
-- As Edge Functions/RPCs seguras terao operacoes server-side controladas.
revoke all on table public.sync_devices, public.sync_roots,
  public.sync_file_manifest, public.sync_operations,
  public.sync_conflicts, public.sync_file_candidates
from anon, authenticated;

grant select on table public.sync_devices, public.sync_roots,
  public.sync_file_manifest, public.sync_operations,
  public.sync_conflicts, public.sync_file_candidates
to authenticated;

-- RLS: usuarios autenticados podem consultar apenas dados autorizados.
alter table public.sync_devices enable row level security;
alter table public.sync_roots enable row level security;
alter table public.sync_file_manifest enable row level security;
alter table public.sync_operations enable row level security;
alter table public.sync_conflicts enable row level security;
alter table public.sync_file_candidates enable row level security;

create policy sync_devices_select_owner_or_admin
  on public.sync_devices for select to authenticated
  using (
    public.is_active_user()
    and (owner_user_id = auth.uid() or public.is_admin())
  );

create policy sync_roots_select_owner_or_admin
  on public.sync_roots for select to authenticated
  using (
    public.is_active_user()
    and (
      public.is_admin()
      or exists (
        select 1 from public.sync_devices d
        where d.id = sync_roots.device_id and d.owner_user_id = auth.uid()
      )
    )
  );

create policy sync_manifest_select_owner_or_admin
  on public.sync_file_manifest for select to authenticated
  using (
    public.is_active_user()
    and public.can_access_document(sync_file_manifest.document_id)
    and (
      public.is_admin()
      or exists (
        select 1 from public.sync_devices d
        where d.id = sync_file_manifest.device_id and d.owner_user_id = auth.uid()
      )
    )
  );

create policy sync_operations_select_owner_or_admin
  on public.sync_operations for select to authenticated
  using (
    public.is_active_user()
    and (
      public.is_admin()
      or exists (
        select 1 from public.sync_devices d
        where d.id = sync_operations.target_device_id and d.owner_user_id = auth.uid()
      )
    )
  );

create policy sync_conflicts_select_owner_or_admin
  on public.sync_conflicts for select to authenticated
  using (
    public.is_active_user()
    and (
      public.is_admin()
      or exists (
        select 1 from public.sync_devices d
        where d.id = sync_conflicts.device_id and d.owner_user_id = auth.uid()
      )
    )
  );

create policy sync_candidates_select_owner_or_admin
  on public.sync_file_candidates for select to authenticated
  using (
    public.is_active_user()
    and (public.is_admin() or public.has_permission('importar'))
    and (
      public.is_admin()
      or exists (
        select 1 from public.sync_devices d
        where d.id = sync_file_candidates.device_id and d.owner_user_id = auth.uid()
      )
    )
  );

comment on table public.sync_devices is
  'Dispositivos Windows autorizados para sincronizacao; credenciais do agente nao ficam em texto puro nesta tabela.';
comment on table public.sync_roots is
  'Raizes logicas por dispositivo; caminho absoluto permanece preferencialmente local.';
comment on table public.sync_file_manifest is
  'Manifesto de caminhos relativos e hashes por dispositivo.';
comment on table public.sync_operations is
  'Outbox/fila duravel de operacoes direcionadas aos agentes.';
comment on table public.sync_conflicts is
  'Conflitos preservados para resolucao explicita, sem sobrescrita silenciosa.';
comment on table public.sync_file_candidates is
  'Arquivos detectados no disco aguardando aprovacao explicita para importacao.';

commit;

-- REVISAO OBRIGATORIA ANTES DE EXECUTAR:
-- A) Confirmar se o usuario deve enxergar apenas os dispositivos que registrou
--    ou se administradores terao visao global (as policies acima permitem admin).
-- B) Criar fluxo seguro de bootstrap/registro e revogacao do agente.
-- C) Implementar RPC/Edge Functions transacionais para incrementar documents.revision,
--    criar operacoes, reivindicar fila com lease e confirmar resultados.
-- D) Definir grants explicitos e validar privileges/default privileges do schema.
-- E) Revisar se status e tipos de operacao cobrem pastas, catálogos e futuras entidades.
-- F) Testar em projeto/branch de desenvolvimento antes de qualquer aplicacao real.
),
  constraint sync_manifest_relative_path_safe check (
    relative_path !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_manifest_path_key_safe check (
    path_key !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_manifest_root_device_fk
    foreign key (root_id, device_id)
    references public.sync_roots(id, device_id) on delete restrict
);

create unique index if not exists sync_manifest_root_path_uidx
  on public.sync_file_manifest(root_id, path_key);

create index if not exists sync_manifest_document_idx
  on public.sync_file_manifest(document_id);

create index if not exists sync_manifest_device_state_idx
  on public.sync_file_manifest(device_id, sync_state);

-- Fila duravel. Cada registro representa uma operacao direcionada a um agente.
-- O processamento/lease e a idempotencia serao implementados no endpoint seguro.
create table if not exists public.sync_operations (
  id uuid primary key default gen_random_uuid(),
  target_device_id uuid not null references public.sync_devices(id) on delete restrict,
  origin_device_id uuid references public.sync_devices(id) on delete restrict,
  document_id uuid references public.documents(id) on delete restrict,
  created_by uuid references public.profiles(id) on delete set null,
  entity_type text not null default 'document'
    check (entity_type in ('document','folder','root','catalog','system')),
  operation_type text not null
    check (operation_type in (
      'create','update','move','archive','trash','restore','tombstone',
      'download_file','upload_file','folder_create','folder_rename',
      'folder_move','folder_tombstone','reconcile'
    )),
  idempotency_key text not null,
  base_revision bigint,
  target_revision bigint,
  payload jsonb not null default '{}'::jsonb,
  file_sha256 text,
  status text not null default 'pending'
    check (status in ('pending','processing','completed','retry','failed','cancelled')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  completed_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_operations_idempotency_nonempty check (length(trim(idempotency_key)) > 0)
);

create unique index if not exists sync_operations_device_idempotency_uidx
  on public.sync_operations(target_device_id, idempotency_key);

create index if not exists sync_operations_queue_idx
  on public.sync_operations(target_device_id, status, next_attempt_at, created_at);

create index if not exists sync_operations_document_idx
  on public.sync_operations(document_id, created_at desc);

-- Conflitos: preservar os dois lados para resolucao explicita.
create table if not exists public.sync_conflicts (
  id uuid primary key default gen_random_uuid(),
  document_id uuid references public.documents(id) on delete restrict,
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  operation_id uuid references public.sync_operations(id) on delete restrict,
  conflict_type text not null
    check (conflict_type in (
      'concurrent_edit','file_content_changed','path_collision',
      'delete_vs_update','revision_mismatch','unknown'
    )),
  local_snapshot jsonb not null default '{}'::jsonb,
  cloud_snapshot jsonb not null default '{}'::jsonb,
  status text not null default 'open'
    check (status in ('open','resolving','resolved','ignored')),
  resolution text,
  resolved_by uuid references public.profiles(id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists sync_conflicts_open_idx
  on public.sync_conflicts(status, created_at desc);

create index if not exists sync_conflicts_document_idx
  on public.sync_conflicts(document_id, created_at desc);

-- Arquivos descobertos no disco aguardando aprovacao humana.
-- A descoberta nunca importa nem remove o arquivo automaticamente.
create table if not exists public.sync_file_candidates (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  root_id uuid not null references public.sync_roots(id) on delete restrict,
  relative_path text not null,
  path_key text not null,
  file_name text not null,
  sha256 text,
  file_size bigint,
  file_modified_at timestamptz,
  status text not null default 'awaiting_review'
    check (status in (
      'awaiting_review','duplicate_candidate','approved','imported',
      'ignored','error','missing'
    )),
  possible_duplicate_document_id uuid references public.documents(id) on delete set null,
  imported_document_id uuid references public.documents(id) on delete set null,
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_candidates_relative_path_nonempty check (length(trim(relative_path)) > 0),
  constraint sync_candidates_path_key_nonempty check (length(trim(path_key)) > 0),
  constraint sync_candidates_file_name_nonempty check (length(trim(file_name)) > 0),
  constraint sync_candidates_file_size_nonnegative check (file_size is null or file_size >= 0)
);

create unique index if not exists sync_candidates_root_path_uidx
  on public.sync_file_candidates(root_id, path_key);

create index if not exists sync_candidates_review_idx
  on public.sync_file_candidates(device_id, status, last_seen_at desc);

create index if not exists sync_candidates_hash_idx
  on public.sync_file_candidates(sha256)
  where sha256 is not null;

-- RLS: habilitar em todas as tabelas novas.
-- Nesta primeira etapa, usuarios autenticados podem consultar apenas seus
-- dispositivos e dados associados. Escritas ficam bloqueadas para clientes
-- diretos ate a implementacao dos endpoints/RPCs seguros.
alter table public.sync_devices enable row level security;
alter table public.sync_roots enable row level security;
alter table public.sync_file_manifest enable row level security;
alter table public.sync_operations enable row level security;
alter table public.sync_conflicts enable row level security;
alter table public.sync_file_candidates enable row level security;

create policy sync_devices_select_owner_or_admin
  on public.sync_devices for select to authenticated
  using (owner_user_id = auth.uid() or public.is_admin());

create policy sync_roots_select_owner_or_admin
  on public.sync_roots for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_roots.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_manifest_select_owner_or_admin
  on public.sync_file_manifest for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_manifest.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_operations_select_owner_or_admin
  on public.sync_operations for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_operations.target_device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_conflicts_select_owner_or_admin
  on public.sync_conflicts for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_conflicts.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_candidates_select_owner_or_admin
  on public.sync_file_candidates for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_candidates.device_id and d.owner_user_id = auth.uid()
    )
  );

comment on table public.sync_devices is
  'Dispositivos Windows autorizados para sincronizacao; credenciais do agente nao ficam em texto puro nesta tabela.';
comment on table public.sync_roots is
  'Raizes logicas por dispositivo; caminho absoluto permanece preferencialmente local.';
comment on table public.sync_file_manifest is
  'Manifesto de caminhos relativos e hashes por dispositivo.';
comment on table public.sync_operations is
  'Outbox/fila duravel de operacoes direcionadas aos agentes.';
comment on table public.sync_conflicts is
  'Conflitos preservados para resolucao explicita, sem sobrescrita silenciosa.';
comment on table public.sync_file_candidates is
  'Arquivos detectados no disco aguardando aprovacao explicita para importacao.';

commit;

-- REVISAO OBRIGATORIA ANTES DE EXECUTAR:
-- A) Confirmar se o usuario deve enxergar apenas os dispositivos que registrou
--    ou se administradores terao visao global (as policies acima permitem admin).
-- B) Criar fluxo seguro de bootstrap/registro e revogacao do agente.
-- C) Implementar RPC/Edge Functions transacionais para incrementar documents.revision,
--    criar operacoes, reivindicar fila com lease e confirmar resultados.
-- D) Definir grants explicitos e validar privileges/default privileges do schema.
-- E) Revisar se status e tipos de operacao cobrem pastas, catálogos e futuras entidades.
-- F) Testar em projeto/branch de desenvolvimento antes de qualquer aplicacao real.
),
  constraint sync_candidates_relative_path_safe check (
    relative_path !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_candidates_path_key_safe check (
    path_key !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_candidates_root_device_fk
    foreign key (root_id, device_id)
    references public.sync_roots(id, device_id) on delete restrict
);

create unique index if not exists sync_candidates_root_path_uidx
  on public.sync_file_candidates(root_id, path_key);

create index if not exists sync_candidates_review_idx
  on public.sync_file_candidates(device_id, status, last_seen_at desc);

create index if not exists sync_candidates_hash_idx
  on public.sync_file_candidates(sha256)
  where sha256 is not null;

-- RLS: habilitar em todas as tabelas novas.
-- Nesta primeira etapa, usuarios autenticados podem consultar apenas seus
-- dispositivos e dados associados. Escritas ficam bloqueadas para clientes
-- diretos ate a implementacao dos endpoints/RPCs seguros.
alter table public.sync_devices enable row level security;
alter table public.sync_roots enable row level security;
alter table public.sync_file_manifest enable row level security;
alter table public.sync_operations enable row level security;
alter table public.sync_conflicts enable row level security;
alter table public.sync_file_candidates enable row level security;

create policy sync_devices_select_owner_or_admin
  on public.sync_devices for select to authenticated
  using (owner_user_id = auth.uid() or public.is_admin());

create policy sync_roots_select_owner_or_admin
  on public.sync_roots for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_roots.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_manifest_select_owner_or_admin
  on public.sync_file_manifest for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_manifest.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_operations_select_owner_or_admin
  on public.sync_operations for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_operations.target_device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_conflicts_select_owner_or_admin
  on public.sync_conflicts for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_conflicts.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_candidates_select_owner_or_admin
  on public.sync_file_candidates for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_candidates.device_id and d.owner_user_id = auth.uid()
    )
  );

comment on table public.sync_devices is
  'Dispositivos Windows autorizados para sincronizacao; credenciais do agente nao ficam em texto puro nesta tabela.';
comment on table public.sync_roots is
  'Raizes logicas por dispositivo; caminho absoluto permanece preferencialmente local.';
comment on table public.sync_file_manifest is
  'Manifesto de caminhos relativos e hashes por dispositivo.';
comment on table public.sync_operations is
  'Outbox/fila duravel de operacoes direcionadas aos agentes.';
comment on table public.sync_conflicts is
  'Conflitos preservados para resolucao explicita, sem sobrescrita silenciosa.';
comment on table public.sync_file_candidates is
  'Arquivos detectados no disco aguardando aprovacao explicita para importacao.';

commit;

-- REVISAO OBRIGATORIA ANTES DE EXECUTAR:
-- A) Confirmar se o usuario deve enxergar apenas os dispositivos que registrou
--    ou se administradores terao visao global (as policies acima permitem admin).
-- B) Criar fluxo seguro de bootstrap/registro e revogacao do agente.
-- C) Implementar RPC/Edge Functions transacionais para incrementar documents.revision,
--    criar operacoes, reivindicar fila com lease e confirmar resultados.
-- D) Definir grants explicitos e validar privileges/default privileges do schema.
-- E) Revisar se status e tipos de operacao cobrem pastas, catálogos e futuras entidades.
-- F) Testar em projeto/branch de desenvolvimento antes de qualquer aplicacao real.
),
  constraint sync_manifest_relative_path_safe check (
    relative_path !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_manifest_path_key_safe check (
    path_key !~ '(^/|^[A-Za-z]:|(^|/)\.\.(/|$)|\\\\)'
  ),
  constraint sync_manifest_root_device_fk
    foreign key (root_id, device_id)
    references public.sync_roots(id, device_id) on delete restrict
);

create unique index if not exists sync_manifest_root_path_uidx
  on public.sync_file_manifest(root_id, path_key);

create index if not exists sync_manifest_document_idx
  on public.sync_file_manifest(document_id);

create index if not exists sync_manifest_device_state_idx
  on public.sync_file_manifest(device_id, sync_state);

-- Fila duravel. Cada registro representa uma operacao direcionada a um agente.
-- O processamento/lease e a idempotencia serao implementados no endpoint seguro.
create table if not exists public.sync_operations (
  id uuid primary key default gen_random_uuid(),
  target_device_id uuid not null references public.sync_devices(id) on delete restrict,
  origin_device_id uuid references public.sync_devices(id) on delete restrict,
  document_id uuid references public.documents(id) on delete restrict,
  created_by uuid references public.profiles(id) on delete set null,
  entity_type text not null default 'document'
    check (entity_type in ('document','folder','root','catalog','system')),
  operation_type text not null
    check (operation_type in (
      'create','update','move','archive','trash','restore','tombstone',
      'download_file','upload_file','folder_create','folder_rename',
      'folder_move','folder_tombstone','reconcile'
    )),
  idempotency_key text not null,
  base_revision bigint,
  target_revision bigint,
  payload jsonb not null default '{}'::jsonb,
  file_sha256 text,
  status text not null default 'pending'
    check (status in ('pending','processing','completed','retry','failed','cancelled')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  completed_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_operations_idempotency_nonempty check (length(trim(idempotency_key)) > 0)
);

create unique index if not exists sync_operations_device_idempotency_uidx
  on public.sync_operations(target_device_id, idempotency_key);

create index if not exists sync_operations_queue_idx
  on public.sync_operations(target_device_id, status, next_attempt_at, created_at);

create index if not exists sync_operations_document_idx
  on public.sync_operations(document_id, created_at desc);

-- Conflitos: preservar os dois lados para resolucao explicita.
create table if not exists public.sync_conflicts (
  id uuid primary key default gen_random_uuid(),
  document_id uuid references public.documents(id) on delete restrict,
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  operation_id uuid references public.sync_operations(id) on delete restrict,
  conflict_type text not null
    check (conflict_type in (
      'concurrent_edit','file_content_changed','path_collision',
      'delete_vs_update','revision_mismatch','unknown'
    )),
  local_snapshot jsonb not null default '{}'::jsonb,
  cloud_snapshot jsonb not null default '{}'::jsonb,
  status text not null default 'open'
    check (status in ('open','resolving','resolved','ignored')),
  resolution text,
  resolved_by uuid references public.profiles(id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists sync_conflicts_open_idx
  on public.sync_conflicts(status, created_at desc);

create index if not exists sync_conflicts_document_idx
  on public.sync_conflicts(document_id, created_at desc);

-- Arquivos descobertos no disco aguardando aprovacao humana.
-- A descoberta nunca importa nem remove o arquivo automaticamente.
create table if not exists public.sync_file_candidates (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sync_devices(id) on delete restrict,
  root_id uuid not null references public.sync_roots(id) on delete restrict,
  relative_path text not null,
  path_key text not null,
  file_name text not null,
  sha256 text,
  file_size bigint,
  file_modified_at timestamptz,
  status text not null default 'awaiting_review'
    check (status in (
      'awaiting_review','duplicate_candidate','approved','imported',
      'ignored','error','missing'
    )),
  possible_duplicate_document_id uuid references public.documents(id) on delete set null,
  imported_document_id uuid references public.documents(id) on delete set null,
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sync_candidates_relative_path_nonempty check (length(trim(relative_path)) > 0),
  constraint sync_candidates_path_key_nonempty check (length(trim(path_key)) > 0),
  constraint sync_candidates_file_name_nonempty check (length(trim(file_name)) > 0),
  constraint sync_candidates_file_size_nonnegative check (file_size is null or file_size >= 0)
);

create unique index if not exists sync_candidates_root_path_uidx
  on public.sync_file_candidates(root_id, path_key);

create index if not exists sync_candidates_review_idx
  on public.sync_file_candidates(device_id, status, last_seen_at desc);

create index if not exists sync_candidates_hash_idx
  on public.sync_file_candidates(sha256)
  where sha256 is not null;

-- RLS: habilitar em todas as tabelas novas.
-- Nesta primeira etapa, usuarios autenticados podem consultar apenas seus
-- dispositivos e dados associados. Escritas ficam bloqueadas para clientes
-- diretos ate a implementacao dos endpoints/RPCs seguros.
alter table public.sync_devices enable row level security;
alter table public.sync_roots enable row level security;
alter table public.sync_file_manifest enable row level security;
alter table public.sync_operations enable row level security;
alter table public.sync_conflicts enable row level security;
alter table public.sync_file_candidates enable row level security;

create policy sync_devices_select_owner_or_admin
  on public.sync_devices for select to authenticated
  using (owner_user_id = auth.uid() or public.is_admin());

create policy sync_roots_select_owner_or_admin
  on public.sync_roots for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_roots.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_manifest_select_owner_or_admin
  on public.sync_file_manifest for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_manifest.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_operations_select_owner_or_admin
  on public.sync_operations for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_operations.target_device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_conflicts_select_owner_or_admin
  on public.sync_conflicts for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_conflicts.device_id and d.owner_user_id = auth.uid()
    )
  );

create policy sync_candidates_select_owner_or_admin
  on public.sync_file_candidates for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.sync_devices d
      where d.id = sync_file_candidates.device_id and d.owner_user_id = auth.uid()
    )
  );

comment on table public.sync_devices is
  'Dispositivos Windows autorizados para sincronizacao; credenciais do agente nao ficam em texto puro nesta tabela.';
comment on table public.sync_roots is
  'Raizes logicas por dispositivo; caminho absoluto permanece preferencialmente local.';
comment on table public.sync_file_manifest is
  'Manifesto de caminhos relativos e hashes por dispositivo.';
comment on table public.sync_operations is
  'Outbox/fila duravel de operacoes direcionadas aos agentes.';
comment on table public.sync_conflicts is
  'Conflitos preservados para resolucao explicita, sem sobrescrita silenciosa.';
comment on table public.sync_file_candidates is
  'Arquivos detectados no disco aguardando aprovacao explicita para importacao.';

commit;

-- REVISAO OBRIGATORIA ANTES DE EXECUTAR:
-- A) Confirmar se o usuario deve enxergar apenas os dispositivos que registrou
--    ou se administradores terao visao global (as policies acima permitem admin).
-- B) Criar fluxo seguro de bootstrap/registro e revogacao do agente.
-- C) Implementar RPC/Edge Functions transacionais para incrementar documents.revision,
--    criar operacoes, reivindicar fila com lease e confirmar resultados.
-- D) Definir grants explicitos e validar privileges/default privileges do schema.
-- E) Revisar se status e tipos de operacao cobrem pastas, catálogos e futuras entidades.
-- F) Testar em projeto/branch de desenvolvimento antes de qualquer aplicacao real.

-- Reforco explicito: nenhuma escrita direta via anon/authenticated.
revoke insert, update, delete, truncate, references, trigger
on table public.sync_devices, public.sync_roots, public.sync_file_manifest,
  public.sync_operations, public.sync_conflicts, public.sync_file_candidates
from anon, authenticated;

-- A funcao de trigger e interna; nao e endpoint publico.
revoke execute on function public.sync_bump_document_revision()
from public, anon, authenticated;
