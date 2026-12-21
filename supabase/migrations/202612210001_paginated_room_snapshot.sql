-- Bounded, keyset-paginated bootstrap snapshot for existing rooms.
-- The first page captures sync_revision. Every following page must use the
-- same revision; if the room changed meanwhile, the client restarts bootstrap
-- instead of silently assembling a mixed snapshot.
create or replace function public.kinopolka_room_snapshot_page(
  p_room_id text,
  p_after_id text default null,
  p_limit integer default 5,
  p_snapshot_revision bigint default null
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
  v_items jsonb;
  v_next_after_id text;
  v_has_more boolean;
  v_limit integer;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$'
     or p_limit is null or p_limit < 1 or p_limit > 25
     or (p_after_id is not null and p_after_id !~ '^[A-Za-z0-9_-]{1,100}$')
     or (p_snapshot_revision is not null and p_snapshot_revision < 0) then
    raise exception 'room_snapshot_page_invalid' using errcode = '22023';
  end if;
  v_limit := p_limit;

  select r.sync_revision, r.updated_at, r.data
  into v_revision, v_updated_at, v_data
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if not found then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  if p_snapshot_revision is not null and p_snapshot_revision <> v_revision then
    raise exception 'room_snapshot_changed_restart' using errcode = '40001';
  end if;

  with page as (
    select item
    from jsonb_array_elements(
      case when jsonb_typeof(v_data->'items') = 'array'
        then v_data->'items' else '[]'::jsonb end
    ) as source(item)
    where coalesce(item->>'id', '') ~ '^[A-Za-z0-9_-]{1,100}$'
      and (p_after_id is null or item->>'id' > p_after_id)
    order by item->>'id'
    limit v_limit + 1
  ),
  numbered as (
    select item, row_number() over (order by item->>'id') as rn
    from page
  )
  select
    coalesce(jsonb_agg(item order by item->>'id') filter (where rn <= v_limit), '[]'::jsonb),
    max(item->>'id') filter (where rn <= v_limit),
    count(*) > v_limit
  into v_items, v_next_after_id, v_has_more
  from numbered;

  return jsonb_build_object(
    'snapshot_revision', v_revision,
    'updated_at', v_updated_at,
    'has_more', v_has_more,
    'next_after_id', case when v_has_more then v_next_after_id else null end,
    'data', jsonb_set(coalesce(v_data, '{}'::jsonb) - 'items', '{items}', v_items, true)
  );
end;
$$;

revoke all on function public.kinopolka_room_snapshot_page(text, text, integer, bigint) from public, authenticated;
grant execute on function public.kinopolka_room_snapshot_page(text, text, integer, bigint) to anon;

comment on function public.kinopolka_room_snapshot_page(text, text, integer, bigint) is
  'Token-validated keyset-paginated initial room snapshot; fails if the room revision changes between pages.';

notify pgrst, 'reload schema';
