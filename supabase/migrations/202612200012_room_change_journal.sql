-- Revisioned room change journal and token-validated delta pull.
alter table public.kinopolka_rooms
  add column if not exists sync_revision bigint not null default 0;

create table if not exists public.kinopolka_room_changes (
  room_id text not null references public.kinopolka_rooms(room_id) on delete cascade,
  revision bigint not null,
  change_id uuid not null,
  changes jsonb not null,
  created_at timestamptz not null default now(),
  primary key (room_id, revision),
  unique (room_id, change_id)
);

revoke all on table public.kinopolka_room_changes from public, anon, authenticated;
alter table public.kinopolka_room_changes enable row level security;

-- Keep legacy clients compatible after delta migrations are installed.
-- The old RPC name becomes a journal-aware wrapper; the original atomic merge
-- implementation is retained privately and reused by the idempotent delta RPC.
alter function public.kinopolka_sync_room(text, jsonb, boolean)
  rename to kinopolka_sync_room_merge_internal;
revoke all on function public.kinopolka_sync_room_merge_internal(text, jsonb, boolean)
  from public, anon, authenticated;

create or replace function public.kinopolka_sync_room_delta(
  p_room_id text,
  p_data jsonb,
  p_change_id uuid,
  p_since_revision bigint default null,
  p_create_if_missing boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_revision bigint;
  v_updated_at timestamptz;
  v_data jsonb;
  v_changes jsonb;
  v_existing boolean;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$'
     or p_change_id is null
     or (p_since_revision is not null and p_since_revision < 0)
     or p_data is null or jsonb_typeof(p_data) <> 'object'
     or octet_length(p_data::text) > 32000000 then
    raise exception 'room_delta_payload_invalid' using errcode = '22023';
  end if;

  -- Serialize retries for the same room before checking change_id. Without this
  -- lock two simultaneous retries can both pass EXISTS and one then fail on the
  -- unique constraint instead of returning the original revision.
  perform pg_advisory_xact_lock(hashtextextended(p_room_id, 0));

  select exists (
    select 1 from public.kinopolka_room_changes
    where room_id = p_room_id and change_id = p_change_id
  ) into v_existing;

  if not v_existing then
    -- The existing atomic merge locks the room row. The lock remains held for
    -- this outer transaction, so revision allocation and journal insert are ordered.
    perform public.kinopolka_sync_room_merge_internal(p_room_id, p_data, p_create_if_missing);

    update public.kinopolka_rooms
    set sync_revision = sync_revision + 1
    where room_id = p_room_id and access_token = v_token
    returning sync_revision, updated_at, data
    into v_revision, v_updated_at, v_data;

    if not found then
      raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
    end if;

    insert into public.kinopolka_room_changes(room_id, revision, change_id, changes)
    values (p_room_id, v_revision, p_change_id, p_data);
  else
    select r.sync_revision, r.updated_at, r.data
    into v_revision, v_updated_at, v_data
    from public.kinopolka_rooms r
    where r.room_id = p_room_id and r.access_token = v_token;
    if not found then
      raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
    end if;
  end if;

  if p_since_revision is null then
    -- First connection needs one canonical snapshot to establish local state.
    return jsonb_build_object(
      'revision', v_revision,
      'updated_at', v_updated_at,
      'data', v_data,
      'changes', '[]'::jsonb
    );
  end if;

  -- Push acknowledges the new head only. The client fetches journal entries
  -- through the paginated pull RPC, preventing an old offline cursor from
  -- producing an unbounded response from this write endpoint.
  return jsonb_build_object(
    'revision', v_revision,
    'updated_at', v_updated_at,
    'changes', '[]'::jsonb
  );
end;
$$;

-- Backward-compatible legacy RPC: old browser tabs still append a journal
-- record, so delta clients never miss writes from an older client version.
create or replace function public.kinopolka_sync_room(
  p_room_id text,
  p_data jsonb,
  p_create_if_missing boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_result jsonb;
  v_revision bigint;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );
  v_result := public.kinopolka_sync_room_merge_internal(p_room_id, p_data, p_create_if_missing);

  update public.kinopolka_rooms
  set sync_revision = sync_revision + 1
  where room_id = p_room_id and access_token = v_token
  returning sync_revision into v_revision;
  if not found then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  insert into public.kinopolka_room_changes(room_id, revision, change_id, changes)
  values (p_room_id, v_revision, gen_random_uuid(), p_data);

  return v_result;
end;
$$;

revoke all on function public.kinopolka_sync_room(text, jsonb, boolean) from public, authenticated;
grant execute on function public.kinopolka_sync_room(text, jsonb, boolean) to anon;
comment on function public.kinopolka_sync_room(text, jsonb, boolean) is
  'Backward-compatible token-validated atomic room merge that appends a journal revision.';

create or replace function public.kinopolka_pull_room_changes(
  p_room_id text,
  p_since_revision bigint
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_revision bigint;
  v_updated_at timestamptz;
  v_changes jsonb;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$'
     or p_since_revision is null or p_since_revision < 0 then
    raise exception 'room_delta_pull_invalid' using errcode = '22023';
  end if;

  select r.sync_revision, r.updated_at
  into v_revision, v_updated_at
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if not found then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'revision', c.revision,
    'change_id', c.change_id,
    'changes', c.changes
  ) order by c.revision), '[]'::jsonb)
  into v_changes
  from public.kinopolka_room_changes c
  where c.room_id = p_room_id and c.revision > p_since_revision;

  return jsonb_build_object(
    'revision', v_revision,
    'updated_at', v_updated_at,
    'changes', v_changes
  );
end;
$$;

revoke all on function public.kinopolka_sync_room_delta(text, jsonb, uuid, bigint, boolean) from public, authenticated;
revoke all on function public.kinopolka_pull_room_changes(text, bigint) from public, authenticated;
grant execute on function public.kinopolka_sync_room_delta(text, jsonb, uuid, bigint, boolean) to anon;
grant execute on function public.kinopolka_pull_room_changes(text, bigint) to anon;

comment on table public.kinopolka_room_changes is
  'Append-only, token-gated room change journal. Direct browser access is revoked.';
