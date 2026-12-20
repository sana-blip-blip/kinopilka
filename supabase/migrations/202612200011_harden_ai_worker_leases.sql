-- Harden AI worker lease ownership and reject explicit NULL lease durations.
-- Existing signatures and grants are preserved; only input/ownership validation changes.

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
  if p_lease_seconds is null or p_lease_seconds < 30 or p_lease_seconds > 600 then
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
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80}
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80} from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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

create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80}
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
 then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80}
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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

create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80} or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
 then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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

create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80} or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
 then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
 then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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
       and (
         jsonb_typeof(p_draft->'release_year') <> 'number'
         or p_draft->>'release_year' !~ '^[0-9]{4}'
         or char_length(p_draft->>'release_year') <> 4
       )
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
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80}
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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

create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80} or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
 then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  select * into v_job from public.kinopolka_ai_jobs
  where job_id = p_job_id for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing' or v_job.lease_owner is distinct from p_agent_id or v_job.lease_expires_at is null or v_job.lease_expires_at <= now() then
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
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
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

create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_agent_id is null or p_agent_id !~ '^[A-Za-z0-9_-]{8,80} or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner is distinct from p_agent_id
     or v_job.lease_expires_at is null
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$; then
    raise exception 'agent_id_invalid' using errcode = '22023';
  end if;
  if p_lease_seconds is null or p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

comment on function public.kinopolka_claim_ai_job(text, text, text[], integer) is
  'Claims one room-scoped AI job with a bounded non-null lease and validated agent ID.';
comment on function public.kinopolka_complete_ai_job(uuid, text, jsonb) is
  'Completes a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_fail_ai_job(uuid, text, text) is
  'Fails a leased AI job only for the exact non-null lease owner.';
comment on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) is
  'Renews a lease only for the exact non-null lease owner and bounded duration.';
