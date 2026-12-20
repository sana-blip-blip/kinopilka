-- Paginated room change journal reads.
-- Replaces the unbounded two-argument pull RPC with a bounded page API.

drop function if exists public.kinopolka_pull_room_changes(text, bigint);

create or replace function public.kinopolka_pull_room_changes(
  p_room_id text,
  p_since_revision bigint,
  p_limit integer default 250
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_revision bigint;
  v_updated_at timestamptz;
  v_limit integer;
  v_changes jsonb;
  v_next_revision bigint;
  v_has_more boolean;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$'
     or p_since_revision is null or p_since_revision < 0
     or p_limit is null or p_limit < 1 or p_limit > 500 then
    raise exception 'room_delta_pull_invalid' using errcode = '22023';
  end if;
  v_limit := p_limit;

  select r.sync_revision, r.updated_at
  into v_revision, v_updated_at
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if not found then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  with page as (
    select c.revision, c.change_id, c.changes
    from public.kinopolka_room_changes c
    where c.room_id = p_room_id and c.revision > p_since_revision
    order by c.revision
    limit v_limit
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'revision', revision,
      'change_id', change_id,
      'changes', changes
    ) order by revision), '[]'::jsonb),
    coalesce(max(revision), p_since_revision)
  into v_changes, v_next_revision
  from page;

  select exists (
    select 1 from public.kinopolka_room_changes c
    where c.room_id = p_room_id and c.revision > v_next_revision
  ) into v_has_more;

  return jsonb_build_object(
    'revision', v_revision,
    'updated_at', v_updated_at,
    'next_revision', v_next_revision,
    'has_more', v_has_more,
    'changes', v_changes
  );
end;
$$;

revoke all on function public.kinopolka_pull_room_changes(text, bigint, integer) from public, authenticated;
grant execute on function public.kinopolka_pull_room_changes(text, bigint, integer) to anon;

comment on function public.kinopolka_pull_room_changes(text, bigint, integer) is
  'Token-validated paginated room journal read; each response is bounded to at most 500 entries.';

-- Refresh PostgREST's function cache after installing the new RPC signature.
notify pgrst, 'reload schema';
