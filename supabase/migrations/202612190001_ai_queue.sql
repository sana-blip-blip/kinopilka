-- Kinopolka AI queue. Additive migration: does not alter existing room sync policies.
create extension if not exists pgcrypto;

create or replace function public.kinopolka_valid_provider_order(
  p_primary text,
  p_fallbacks text[]
) returns boolean
language sql immutable
set search_path = pg_catalog
as $$
  select
    p_primary in ('ollama', 'gigachat')
    and coalesce(cardinality(p_fallbacks), 0) <= 5
    and array_position(coalesce(p_fallbacks, '{}'::text[]), null) is null
    and not (p_primary = any(coalesce(p_fallbacks, '{}'::text[])))
    and coalesce(
      (select bool_and(value in ('ollama', 'gigachat'))
       from unnest(coalesce(p_fallbacks, '{}'::text[])) as providers(value)),
      true
    )
    and cardinality(coalesce(p_fallbacks, '{}'::text[])) =
      (select count(distinct value)::integer
       from unnest(coalesce(p_fallbacks, '{}'::text[])) as providers(value));
$$;

create or replace function public.kinopolka_valid_provider_sequence(p_order text[])
returns boolean
language sql immutable
set search_path = pg_catalog
as $$
  select coalesce(cardinality(p_order), 0) between 1 and 6
    and array_position(p_order, null) is null
    and p_order[1] in ('ollama', 'gigachat')
    and cardinality(p_order) = (
      select count(distinct value)::integer
      from unnest(p_order) as providers(value)
    )
    and coalesce(
      (select bool_and(value in ('ollama', 'gigachat'))
       from unnest(p_order) as providers(value)),
      false
    );
$$;

create or replace function public.kinopolka_ai_room_token_valid(p_room_id text)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1
    from public.kinopolka_rooms r
    where r.room_id = p_room_id
      and length(coalesce(r.access_token, '')) = 64
      and r.access_token = coalesce(
        nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
        ''
      )
  );
$$;

create table if not exists public.kinopolka_ai_room_settings (
  room_id text primary key references public.kinopolka_rooms(room_id) on delete cascade,
  primary_provider text not null,
  fallback_providers text[] not null default '{}'::text[],
  updated_at timestamptz not null default now(),
  constraint kinopolka_ai_room_settings_provider_order
    check (public.kinopolka_valid_provider_order(primary_provider, fallback_providers))
);

create table if not exists public.kinopolka_ai_jobs (
  job_id uuid primary key default gen_random_uuid(),
  idempotency_key uuid not null default gen_random_uuid(),
  room_id text not null references public.kinopolka_rooms(room_id) on delete cascade,
  constraint kinopolka_ai_jobs_room_idempotency unique (room_id, idempotency_key),
  title text not null check (char_length(btrim(title)) between 1 and 200),
  entity_type text not null check (entity_type in ('movie', 'series', 'game', 'book', 'anime', 'other')),
  source_url text check (source_url is null or (char_length(source_url) <= 2048 and source_url ~ '^https://')),
  provider_order text[] not null check (public.kinopolka_valid_provider_sequence(provider_order)),
  attempted_providers text[] not null default '{}'::text[],
  status text not null default 'queued' check (status in ('queued', 'processing', 'draft_ready', 'failed', 'cancelled')),
  assigned_provider text,
  lease_owner text,
  lease_expires_at timestamptz,
  provider_deadline_at timestamptz not null default (now() + interval '120 seconds'), -- primary provider gets a 120-second opportunity; fallback follows if no agent claims it
  result jsonb,
  last_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days'),
  constraint kinopolka_ai_jobs_attempts_valid
    check (cardinality(attempted_providers) <= cardinality(provider_order))
);

create index if not exists kinopolka_ai_jobs_claim_idx
  on public.kinopolka_ai_jobs (room_id, status, provider_deadline_at, created_at);

create table if not exists public.kinopolka_ai_attempts (
  attempt_id bigint generated always as identity primary key,
  job_id uuid not null references public.kinopolka_ai_jobs(job_id) on delete cascade,
  room_id text not null references public.kinopolka_rooms(room_id) on delete cascade,
  provider text not null check (provider in ('ollama', 'gigachat')),
  agent_id text not null,
  outcome text not null check (outcome in ('success', 'failed', 'timed_out', 'unavailable')),
  error_code text,
  created_at timestamptz not null default now()
);

create index if not exists kinopolka_ai_attempts_job_idx
  on public.kinopolka_ai_attempts (job_id, created_at);

alter table public.kinopolka_ai_room_settings enable row level security;
alter table public.kinopolka_ai_jobs enable row level security;
alter table public.kinopolka_ai_attempts enable row level security;

revoke all on public.kinopolka_ai_room_settings, public.kinopolka_ai_jobs, public.kinopolka_ai_attempts from public, anon, authenticated;
grant select, insert, update on public.kinopolka_ai_room_settings to anon;
grant select, insert on public.kinopolka_ai_jobs to anon;
grant select on public.kinopolka_ai_attempts to anon;

drop policy if exists kinopolka_ai_settings_read on public.kinopolka_ai_room_settings;
drop policy if exists kinopolka_ai_settings_insert on public.kinopolka_ai_room_settings;
drop policy if exists kinopolka_ai_settings_update on public.kinopolka_ai_room_settings;
create policy kinopolka_ai_settings_read on public.kinopolka_ai_room_settings
  for select to anon using (public.kinopolka_ai_room_token_valid(room_id));
create policy kinopolka_ai_settings_insert on public.kinopolka_ai_room_settings
  for insert to anon with check (public.kinopolka_ai_room_token_valid(room_id));
create policy kinopolka_ai_settings_update on public.kinopolka_ai_room_settings
  for update to anon using (public.kinopolka_ai_room_token_valid(room_id))
  with check (public.kinopolka_ai_room_token_valid(room_id));

drop policy if exists kinopolka_ai_jobs_read on public.kinopolka_ai_jobs;
drop policy if exists kinopolka_ai_jobs_insert on public.kinopolka_ai_jobs;
create policy kinopolka_ai_jobs_read on public.kinopolka_ai_jobs
  for select to anon using (public.kinopolka_ai_room_token_valid(room_id));
create policy kinopolka_ai_jobs_insert on public.kinopolka_ai_jobs
  for insert to anon
  with check (
    public.kinopolka_ai_room_token_valid(room_id)
    and status = 'queued'
    and cardinality(attempted_providers) = 0
    and assigned_provider is null
    and lease_owner is null
    and lease_expires_at is null
    and result is null
    and last_error_code is null
    and provider_deadline_at between now() and now() + interval '180 seconds'
    and expires_at between now() and now() + interval '7 days'
    and exists (
      select 1 from public.kinopolka_ai_room_settings s
      where s.room_id = kinopolka_ai_jobs.room_id
        and provider_order = array[s.primary_provider] || s.fallback_providers
    )
  );

drop policy if exists kinopolka_ai_attempts_read on public.kinopolka_ai_attempts;
create policy kinopolka_ai_attempts_read on public.kinopolka_ai_attempts
  for select to anon using (public.kinopolka_ai_room_token_valid(room_id));

create or replace function public.kinopolka_claim_ai_job(
  p_room_id text,
  p_agent_id text,
  p_supported_providers text[],
  p_lease_seconds integer default 180
) returns setof public.kinopolka_ai_jobs
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
  v_provider text;
begin
  if not public.kinopolka_ai_room_token_valid(p_room_id) then
    raise exception 'room_token_invalid' using errcode = '42501';
  end if;
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80}$' then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds < 30 or p_lease_seconds > 600 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  if coalesce(cardinality(p_supported_providers), 0) = 0
     or exists (select 1 from unnest(p_supported_providers) p where p not in ('ollama', 'gigachat')) then
    raise exception 'supported_providers_invalid' using errcode = '22023';
  end if;

  for v_job in
    select * from public.kinopolka_ai_jobs
    where room_id = p_room_id and status = 'queued' and provider_deadline_at <= now()
      and cardinality(attempted_providers) < cardinality(provider_order)
    for update skip locked
  loop
    v_provider := v_job.provider_order[cardinality(v_job.attempted_providers) + 1];
    insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome, error_code)
    values (v_job.job_id, v_job.room_id, v_provider, p_agent_id, 'unavailable', 'provider_not_claimed_before_deadline');
    update public.kinopolka_ai_jobs
      set attempted_providers = attempted_providers || v_provider,
          status = case when cardinality(attempted_providers) + 1 >= cardinality(provider_order) then 'failed' else 'queued' end,
          provider_deadline_at = case when cardinality(attempted_providers) + 1 >= cardinality(provider_order) then provider_deadline_at else now() + interval '120 seconds' end,
          last_error_code = 'provider_unavailable',
          updated_at = now()
      where job_id = v_job.job_id;
  end loop;

  for v_job in
    select * from public.kinopolka_ai_jobs
    where room_id = p_room_id and status = 'processing' and lease_expires_at <= now()
    for update skip locked
  loop
    insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome, error_code)
    values (v_job.job_id, v_job.room_id, v_job.assigned_provider, v_job.lease_owner, 'timed_out', 'provider_lease_expired');
    update public.kinopolka_ai_jobs
      set attempted_providers = attempted_providers || assigned_provider,
          status = case when cardinality(attempted_providers) + 1 >= cardinality(provider_order) then 'failed' else 'queued' end,
          assigned_provider = null, lease_owner = null, lease_expires_at = null,
          provider_deadline_at = case when cardinality(attempted_providers) + 1 >= cardinality(provider_order) then provider_deadline_at else now() + interval '120 seconds' end,
          last_error_code = 'provider_timeout',
          updated_at = now()
      where job_id = v_job.job_id;
  end loop;

  select * into v_job
  from public.kinopolka_ai_jobs
  where room_id = p_room_id
    and status = 'queued'
    and expires_at > now()
    and provider_order[cardinality(attempted_providers) + 1] = any(p_supported_providers)
  order by created_at
  for update skip locked
  limit 1;

  if not found then
    return;
  end if;

  v_provider := v_job.provider_order[cardinality(v_job.attempted_providers) + 1];
  update public.kinopolka_ai_jobs
    set status = 'processing',
        assigned_provider = v_provider,
        lease_owner = p_agent_id,
        lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        -- Keep the non-null deadline column valid while this job is leased.
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = v_job.job_id
    returning * into v_job;
  return next v_job;
end;
$$;

create or replace function public.kinopolka_complete_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_draft jsonb
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner <> p_agent_id or v_job.lease_expires_at <= now() then
    raise exception 'job_lease_invalid' using errcode = '40001';
  end if;
  if p_draft is null or jsonb_typeof(p_draft) <> 'object'
     or octet_length(p_draft::text) > 20000
     or not (p_draft ? 'title') or not (p_draft ? 'category')
     or exists (select 1 from jsonb_object_keys(p_draft) as keys(key) where key not in ('title','category','description','duration','release_year','poster_url'))
     or jsonb_typeof(p_draft->'title') <> 'string'
     or char_length(p_draft->>'title') not between 1 and 160
     or jsonb_typeof(p_draft->'category') <> 'string'
     or (
       p_draft ? 'description'
       and p_draft->'description' <> 'null'::jsonb
       and jsonb_typeof(p_draft->'description') <> 'string'
     )
     or char_length(coalesce(p_draft->>'description', '')) > 1200
     or (
       p_draft ? 'duration'
       and p_draft->'duration' <> 'null'::jsonb
       and jsonb_typeof(p_draft->'duration') <> 'string'
     )
     or char_length(coalesce(p_draft->>'duration', '')) > 80
     or (
       p_draft ? 'release_year'
       and p_draft->'release_year' <> 'null'::jsonb
       and case
         when jsonb_typeof(p_draft->'release_year') = 'number'
           and p_draft->>'release_year' ~ '^[0-9]{4}'
           and char_length(p_draft->>'release_year') = 4
         then (p_draft->>'release_year')::integer not between 1888 and 2100
         else true
       end
     )
     or (
       p_draft ? 'poster_url'
       and p_draft->'poster_url' <> 'null'::jsonb
       and (
         jsonb_typeof(p_draft->'poster_url') <> 'string'
         or char_length(p_draft->>'poster_url') > 2048
         or p_draft->>'poster_url' !~ '^https://'
       )
     )
     or not exists (
       select 1 from public.kinopolka_rooms r
       where r.room_id = v_job.room_id
         and coalesce(r.data->'categories', '{}'::jsonb) ? (p_draft->>'category')
     ) then
    raise exception 'draft_invalid' using errcode = '22023';
  end if;

  insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome)
  values (v_job.job_id, v_job.room_id, v_job.assigned_provider, p_agent_id, 'success');
  update public.kinopolka_ai_jobs
    set status = 'draft_ready', result = p_draft, assigned_provider = null,
        lease_owner = null, lease_expires_at = null, updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

create or replace function public.kinopolka_fail_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_error_code text default 'provider_failed'
) returns text
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
  v_next text;
begin
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner <> p_agent_id or v_job.lease_expires_at <= now() then
    raise exception 'job_lease_invalid' using errcode = '40001';
  end if;

  insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome, error_code)
  values (v_job.job_id, v_job.room_id, v_job.assigned_provider, p_agent_id, 'failed',
          left(coalesce(p_error_code, 'provider_failed'),  80));
  v_next := v_job.provider_order[cardinality(v_job.attempted_providers) + 2];
  update public.kinopolka_ai_jobs
    set attempted_providers = attempted_providers || assigned_provider,
        status = case when v_next is null then 'failed' else 'queued' end,
        assigned_provider = null, lease_owner = null, lease_expires_at = null,
        provider_deadline_at = case when v_next is null then provider_deadline_at else now() + interval '120 seconds' end,
        last_error_code = left(coalesce(p_error_code, 'provider_failed'), 80),
        updated_at = now()
    where job_id = p_job_id;
  return coalesce(v_next, 'failed');
end;
$$;

revoke all on function public.kinopolka_valid_provider_sequence(text[]) from public, authenticated;
revoke all on function public.kinopolka_ai_room_token_valid(text) from public, authenticated;
revoke all on function public.kinopolka_claim_ai_job(text, text, text[], integer) from public, authenticated;
revoke all on function public.kinopolka_complete_ai_job(uuid, text, jsonb) from public, authenticated;
revoke all on function public.kinopolka_fail_ai_job(uuid, text, text) from public, authenticated;
grant execute on function public.kinopolka_valid_provider_sequence(text[]) to anon;
grant execute on function public.kinopolka_ai_room_token_valid(text) to anon;
grant execute on function public.kinopolka_claim_ai_job(text, text, text[], integer) to anon;
grant execute on function public.kinopolka_complete_ai_job(uuid, text, jsonb) to anon;
grant execute on function public.kinopolka_fail_ai_job(uuid, text, text) to anon;

comment on table public.kinopolka_ai_jobs is 'Room-scoped AI metadata jobs. Drafts require human approval; agents use RPC leases.';
comment on table public.kinopolka_ai_attempts is 'Append-only provider attempt history for fallback/audit visibility.';

         then (p_draft->>'release_year')::integer not between 1888 and 2100
         else true
       end
     )
     or (
       p_draft ? 'poster_url'
       and p_draft->'poster_url' <> 'null'::jsonb
       and (
         jsonb_typeof(p_draft->'poster_url') <> 'string'
         or char_length(p_draft->>'poster_url') > 2048
         or p_draft->>'poster_url' !~ '^https://'
       )
     )
     or not exists (
       select 1 from public.kinopolka_rooms r
       where r.room_id = v_job.room_id
         and coalesce(r.data->'categories', '{}'::jsonb) ? (p_draft->>'category')
     ) then
    raise exception 'draft_invalid' using errcode = '22023';
  end if;

  insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome)
  values (v_job.job_id, v_job.room_id, v_job.assigned_provider, p_agent_id, 'success');
  update public.kinopolka_ai_jobs
    set status = 'draft_ready', result = p_draft, assigned_provider = null,
        lease_owner = null, lease_expires_at = null, updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

create or replace function public.kinopolka_fail_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_error_code text default 'provider_failed'
) returns text
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
  v_next text;
begin
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner <> p_agent_id or v_job.lease_expires_at <= now() then
    raise exception 'job_lease_invalid' using errcode = '40001';
  end if;

  insert into public.kinopolka_ai_attempts(job_id, room_id, provider, agent_id, outcome, error_code)
  values (v_job.job_id, v_job.room_id, v_job.assigned_provider, p_agent_id, 'failed',
          left(coalesce(p_error_code, 'provider_failed'),  80));
  v_next := v_job.provider_order[cardinality(v_job.attempted_providers) + 2];
  update public.kinopolka_ai_jobs
    set attempted_providers = attempted_providers || assigned_provider,
        status = case when v_next is null then 'failed' else 'queued' end,
        assigned_provider = null, lease_owner = null, lease_expires_at = null,
        provider_deadline_at = case when v_next is null then provider_deadline_at else now() + interval '120 seconds' end,
        last_error_code = left(coalesce(p_error_code, 'provider_failed'), 80),
        updated_at = now()
    where job_id = p_job_id;
  return coalesce(v_next, 'failed');
end;
$$;

revoke all on function public.kinopolka_valid_provider_sequence(text[]) from public, authenticated;
revoke all on function public.kinopolka_ai_room_token_valid(text) from public, authenticated;
revoke all on function public.kinopolka_claim_ai_job(text, text, text[], integer) from public, authenticated;
revoke all on function public.kinopolka_complete_ai_job(uuid, text, jsonb) from public, authenticated;
revoke all on function public.kinopolka_fail_ai_job(uuid, text, text) from public, authenticated;
grant execute on function public.kinopolka_valid_provider_sequence(text[]) to anon;
grant execute on function public.kinopolka_ai_room_token_valid(text) to anon;
grant execute on function public.kinopolka_claim_ai_job(text, text, text[], integer) to anon;
grant execute on function public.kinopolka_complete_ai_job(uuid, text, jsonb) to anon;
grant execute on function public.kinopolka_fail_ai_job(uuid, text, text) to anon;

comment on table public.kinopolka_ai_jobs is 'Room-scoped AI metadata jobs. Drafts require human approval; agents use RPC leases.';
comment on table public.kinopolka_ai_attempts is 'Append-only provider attempt history for fallback/audit visibility.';
