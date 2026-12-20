-- Atomic room sync.
-- Each client sends its current snapshot; this function serializes writes by locking
-- the room row and merges card fields and deletion tombstones before committing.

create or replace function public.kinopolka_merge_room_item(
  p_current jsonb,
  p_incoming jsonb
) returns jsonb
language plpgsql
immutable
set search_path = pg_catalog, public
as $$
declare
  v_result jsonb;
  v_meta jsonb := '{}'::jsonb;
  v_field text;
  v_current_updated numeric := 0;
  v_incoming_updated numeric := 0;
  v_current_field_ts numeric;
  v_incoming_field_ts numeric;
begin
  if p_current is null then return p_incoming; end if;
  if p_incoming is null then return p_current; end if;

  if coalesce(p_current->>'updatedAt', '') ~ '^[0-9]+([.][0-9]+)?$' then
    v_current_updated := (p_current->>'updatedAt')::numeric;
  end if;
  if coalesce(p_incoming->>'updatedAt', '') ~ '^[0-9]+([.][0-9]+)?$' then
    v_incoming_updated := (p_incoming->>'updatedAt')::numeric;
  end if;
  v_result := case when v_incoming_updated >= v_current_updated then p_incoming else p_current end;

  foreach v_field in array array[
    'title', 'category', 'status', 'duration', 'epCurrent', 'epTotal',
    'ratingA', 'ratingB', 'commentA', 'commentB', 'poster', 'description', 'note'
  ] loop
    v_current_field_ts := v_current_updated;
    v_incoming_field_ts := v_incoming_updated;

    if coalesce(p_current->'_fieldUpdatedAt'->>v_field, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_current_field_ts := (p_current->'_fieldUpdatedAt'->>v_field)::numeric;
    end if;
    if coalesce(p_incoming->'_fieldUpdatedAt'->>v_field, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_incoming_field_ts := (p_incoming->'_fieldUpdatedAt'->>v_field)::numeric;
    end if;

    if v_incoming_field_ts >= v_current_field_ts and p_incoming ? v_field then
      v_result := jsonb_set(v_result, array[v_field], p_incoming->v_field, true);
    elsif p_current ? v_field then
      v_result := jsonb_set(v_result, array[v_field], p_current->v_field, true);
    end if;
    v_meta := jsonb_set(v_meta, array[v_field], to_jsonb(greatest(v_current_field_ts, v_incoming_field_ts)), true);
  end loop;

  v_result := jsonb_set(v_result, '{updatedAt}', to_jsonb(greatest(v_current_updated, v_incoming_updated)), true);
  v_result := jsonb_set(v_result, '{_fieldUpdatedAt}', v_meta, true);
  return v_result;
end;
$$;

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
  v_room public.kinopolka_rooms%rowtype;
  v_current jsonb;
  v_items jsonb;
  v_deleted jsonb;
  v_deleted_categories jsonb;
  v_profiles jsonb;
  v_profiles_field_ts jsonb := '{}'::jsonb;
  v_profiles_ts numeric;
  v_current_profiles_ts numeric;
  v_profile text;
  v_current_profile_ts numeric;
  v_incoming_profile_ts numeric;
  v_categories jsonb;
  v_categories_ts numeric;
  v_current_categories_ts numeric;
  v_merged jsonb;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );

  -- Validate in stages: check the JSON types before calling type-specific functions.
  if p_room_id is null
     or p_room_id !~ '^[A-Za-z0-9_-]{2,64}

  if p_create_if_missing then
    insert into public.kinopolka_rooms(room_id, access_token, data, updated_at)
    values (p_room_id, v_token, p_data, now())
    on conflict (room_id) do nothing;
  end if;

  -- This row lock serializes every write from every device in this room.
  select * into v_room
  from public.kinopolka_rooms
  where room_id = p_room_id
  for update;

  if not found then
    raise exception 'room_not_found_use_invite_or_create_room' using errcode = 'P0002';
  end if;
  if v_room.access_token is distinct from v_token or length(coalesce(v_room.access_token, '')) <> 64 then
    raise exception 'room_token_invalid' using errcode = '42501';
  end if;

  v_current := case
    when jsonb_typeof(v_room.data) = 'object' then v_room.data
    else '{}'::jsonb
  end;

  -- Merge tombstones by the greatest deletion timestamp.
  with tombstones as (
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedIds') = 'object'
        then v_current->'deletedIds' else '{}'::jsonb end
    )
    union all
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedIds') = 'object'
        then p_data->'deletedIds' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(item_id, max_deleted_at), '{}'::jsonb)
  into v_deleted
  from (
    select item_id, max(deleted_at) as max_deleted_at
    from tombstones
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
    group by item_id
  ) merged_tombstones;

  -- Category tombstones prevent an offline device from restoring a deleted category.
  with tombstones as (
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedCategories') = 'object'
        then v_current->'deletedCategories' else '{}'::jsonb end
    )
    union all
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedCategories') = 'object'
        then p_data->'deletedCategories' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(category_id, max_deleted_at), '{}'::jsonb)
  into v_deleted_categories
  from (
    select category_id, max(deleted_at) as max_deleted_at
    from tombstones
    where category_id ~ '^[A-Za-z0-9_-]{1,48}$'
    group by category_id
  ) merged_category_tombstones;

  -- Merge individual fields, so e.g. ratingA and ratingB can be updated by
  -- different devices without one whole-card snapshot overwriting the other.
  with candidates as (
    select item, item->>'id' as item_id, 0 as source_order
    from jsonb_array_elements(
      case when jsonb_typeof(v_current->'items') = 'array'
        then v_current->'items' else '[]'::jsonb end
    ) as current_items(item)
    union all
    select item, item->>'id' as item_id, 1 as source_order
    from jsonb_array_elements(p_data->'items') as incoming_items(item)
  ),
  item_ids as (
    select distinct item_id
    from candidates
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
  ),
  merged_items as (
    select ids.item_id,
      public.kinopolka_merge_room_item(
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 0 limit 1),
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 1 limit 1)
      ) as item
    from item_ids ids
  )
  select coalesce(jsonb_agg(item order by item_id), '[]'::jsonb)
  into v_items
  from merged_items
  where not (v_deleted ? item_id);

  -- Merge profile A and B independently, using legacy global timestamps as fallback.
  v_current_profiles_ts := case
    when coalesce(v_current->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'profilesUpdatedAt')::numeric else 0 end;
  v_profiles_ts := case
    when coalesce(p_data->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'profilesUpdatedAt')::numeric else 0 end;
  foreach v_profile in array array['A', 'B'] loop
    v_current_profile_ts := v_current_profiles_ts;
    v_incoming_profile_ts := v_profiles_ts;

    if coalesce(v_current->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_current_profile_ts := (v_current->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;
    if coalesce(p_data->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_incoming_profile_ts := (p_data->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;

    if v_incoming_profile_ts >= v_current_profile_ts
       and jsonb_typeof(p_data->'profiles') = 'object'
       and p_data->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        p_data->'profiles'->v_profile,
        true
      );
    elsif jsonb_typeof(v_current->'profiles') = 'object'
       and v_current->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        v_current->'profiles'->v_profile,
        true
      );
    else
      v_profiles := jsonb_set(coalesce(v_profiles, '{}'::jsonb), array[v_profile], '{}'::jsonb, true);
    end if;

    v_profiles_field_ts := jsonb_set(
      v_profiles_field_ts,
      array[v_profile],
      to_jsonb(greatest(v_current_profile_ts, v_incoming_profile_ts)),
      true
    );
    v_profiles_ts := greatest(v_profiles_ts, v_current_profile_ts, v_incoming_profile_ts);
  end loop;

  -- Merge categories by key, keeping additions from both devices.
  v_current_categories_ts := case
    when coalesce(v_current->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'categoriesUpdatedAt')::numeric else 0 end;
  v_categories_ts := case
    when coalesce(p_data->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'categoriesUpdatedAt')::numeric else 0 end;
  if v_categories_ts >= v_current_categories_ts then
    v_categories :=
      (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end);
  else
    v_categories :=
      (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end);
  end if;
  v_categories_ts := greatest(v_categories_ts, v_current_categories_ts);
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  into v_categories
  from jsonb_each(v_categories)
  where not (v_deleted_categories ? key);

  v_merged := v_current || p_data;
  v_merged := jsonb_set(v_merged, '{items}', v_items, true);
  v_merged := jsonb_set(v_merged, '{deletedIds}', v_deleted, true);
  v_merged := jsonb_set(v_merged, '{deletedCategories}', v_deleted_categories, true);
  v_merged := jsonb_set(v_merged, '{profiles}', v_profiles, true);
  v_merged := jsonb_set(v_merged, '{profilesUpdatedAt}', to_jsonb(v_profiles_ts), true);
  v_merged := jsonb_set(v_merged, '{profilesFieldUpdatedAt}', v_profiles_field_ts, true);
  v_merged := jsonb_set(v_merged, '{categories}', v_categories, true);
  v_merged := jsonb_set(v_merged, '{categoriesUpdatedAt}', to_jsonb(v_categories_ts), true);

  update public.kinopolka_rooms
  set data = v_merged, updated_at = now()
  where room_id = p_room_id
  returning * into v_room;

  return jsonb_build_object('data', v_room.data, 'updated_at', v_room.updated_at);
end;
$$;

-- The browser writes through the atomic RPC, not via read/merge/upsert.
revoke insert, update on public.kinopolka_rooms from anon, authenticated;
grant select on public.kinopolka_rooms to anon;
drop policy if exists "kinopolka_room_token_insert" on public.kinopolka_rooms;
drop policy if exists "kinopolka_room_token_update" on public.kinopolka_rooms;

revoke all on function public.kinopolka_merge_room_item(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.kinopolka_sync_room(text, jsonb, boolean) from public, authenticated;
grant execute on function public.kinopolka_sync_room(text, jsonb, boolean) to anon;

comment on function public.kinopolka_sync_room(text, jsonb, boolean) is
  'Token-validated atomic room merge. Serializes writes and merges cards field-by-field.';

     or v_token !~ '^[a-f0-9]{64}

  if p_create_if_missing then
    insert into public.kinopolka_rooms(room_id, access_token, data, updated_at)
    values (p_room_id, v_token, p_data, now())
    on conflict (room_id) do nothing;
  end if;

  -- This row lock serializes every write from every device in this room.
  select * into v_room
  from public.kinopolka_rooms
  where room_id = p_room_id
  for update;

  if not found then
    raise exception 'room_not_found_use_invite_or_create_room' using errcode = 'P0002';
  end if;
  if v_room.access_token is distinct from v_token or length(coalesce(v_room.access_token, '')) <> 64 then
    raise exception 'room_token_invalid' using errcode = '42501';
  end if;

  v_current := case
    when jsonb_typeof(v_room.data) = 'object' then v_room.data
    else '{}'::jsonb
  end;

  -- Merge tombstones by the greatest deletion timestamp.
  with tombstones as (
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedIds') = 'object'
        then v_current->'deletedIds' else '{}'::jsonb end
    )
    union all
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedIds') = 'object'
        then p_data->'deletedIds' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(item_id, max_deleted_at), '{}'::jsonb)
  into v_deleted
  from (
    select item_id, max(deleted_at) as max_deleted_at
    from tombstones
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
    group by item_id
  ) merged_tombstones;

  -- Category tombstones prevent an offline device from restoring a deleted category.
  with tombstones as (
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedCategories') = 'object'
        then v_current->'deletedCategories' else '{}'::jsonb end
    )
    union all
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedCategories') = 'object'
        then p_data->'deletedCategories' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(category_id, max_deleted_at), '{}'::jsonb)
  into v_deleted_categories
  from (
    select category_id, max(deleted_at) as max_deleted_at
    from tombstones
    where category_id ~ '^[A-Za-z0-9_-]{1,48}$'
    group by category_id
  ) merged_category_tombstones;

  -- Merge individual fields, so e.g. ratingA and ratingB can be updated by
  -- different devices without one whole-card snapshot overwriting the other.
  with candidates as (
    select item, item->>'id' as item_id, 0 as source_order
    from jsonb_array_elements(
      case when jsonb_typeof(v_current->'items') = 'array'
        then v_current->'items' else '[]'::jsonb end
    ) as current_items(item)
    union all
    select item, item->>'id' as item_id, 1 as source_order
    from jsonb_array_elements(p_data->'items') as incoming_items(item)
  ),
  item_ids as (
    select distinct item_id
    from candidates
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
  ),
  merged_items as (
    select ids.item_id,
      public.kinopolka_merge_room_item(
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 0 limit 1),
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 1 limit 1)
      ) as item
    from item_ids ids
  )
  select coalesce(jsonb_agg(item order by item_id), '[]'::jsonb)
  into v_items
  from merged_items
  where not (v_deleted ? item_id);

  -- Merge profile A and B independently, using legacy global timestamps as fallback.
  v_current_profiles_ts := case
    when coalesce(v_current->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'profilesUpdatedAt')::numeric else 0 end;
  v_profiles_ts := case
    when coalesce(p_data->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'profilesUpdatedAt')::numeric else 0 end;
  foreach v_profile in array array['A', 'B'] loop
    v_current_profile_ts := v_current_profiles_ts;
    v_incoming_profile_ts := v_profiles_ts;

    if coalesce(v_current->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_current_profile_ts := (v_current->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;
    if coalesce(p_data->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_incoming_profile_ts := (p_data->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;

    if v_incoming_profile_ts >= v_current_profile_ts
       and jsonb_typeof(p_data->'profiles') = 'object'
       and p_data->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        p_data->'profiles'->v_profile,
        true
      );
    elsif jsonb_typeof(v_current->'profiles') = 'object'
       and v_current->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        v_current->'profiles'->v_profile,
        true
      );
    else
      v_profiles := jsonb_set(coalesce(v_profiles, '{}'::jsonb), array[v_profile], '{}'::jsonb, true);
    end if;

    v_profiles_field_ts := jsonb_set(
      v_profiles_field_ts,
      array[v_profile],
      to_jsonb(greatest(v_current_profile_ts, v_incoming_profile_ts)),
      true
    );
    v_profiles_ts := greatest(v_profiles_ts, v_current_profile_ts, v_incoming_profile_ts);
  end loop;

  -- Merge categories by key, keeping additions from both devices.
  v_current_categories_ts := case
    when coalesce(v_current->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'categoriesUpdatedAt')::numeric else 0 end;
  v_categories_ts := case
    when coalesce(p_data->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'categoriesUpdatedAt')::numeric else 0 end;
  if v_categories_ts >= v_current_categories_ts then
    v_categories :=
      (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end);
  else
    v_categories :=
      (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end);
  end if;
  v_categories_ts := greatest(v_categories_ts, v_current_categories_ts);
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  into v_categories
  from jsonb_each(v_categories)
  where not (v_deleted_categories ? key);

  v_merged := v_current || p_data;
  v_merged := jsonb_set(v_merged, '{items}', v_items, true);
  v_merged := jsonb_set(v_merged, '{deletedIds}', v_deleted, true);
  v_merged := jsonb_set(v_merged, '{deletedCategories}', v_deleted_categories, true);
  v_merged := jsonb_set(v_merged, '{profiles}', v_profiles, true);
  v_merged := jsonb_set(v_merged, '{profilesUpdatedAt}', to_jsonb(v_profiles_ts), true);
  v_merged := jsonb_set(v_merged, '{profilesFieldUpdatedAt}', v_profiles_field_ts, true);
  v_merged := jsonb_set(v_merged, '{categories}', v_categories, true);
  v_merged := jsonb_set(v_merged, '{categoriesUpdatedAt}', to_jsonb(v_categories_ts), true);

  update public.kinopolka_rooms
  set data = v_merged, updated_at = now()
  where room_id = p_room_id
  returning * into v_room;

  return jsonb_build_object('data', v_room.data, 'updated_at', v_room.updated_at);
end;
$$;

-- The browser writes through the atomic RPC, not via read/merge/upsert.
revoke insert, update on public.kinopolka_rooms from anon, authenticated;
grant select on public.kinopolka_rooms to anon;
drop policy if exists "kinopolka_room_token_insert" on public.kinopolka_rooms;
drop policy if exists "kinopolka_room_token_update" on public.kinopolka_rooms;

revoke all on function public.kinopolka_merge_room_item(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.kinopolka_sync_room(text, jsonb, boolean) from public, authenticated;
grant execute on function public.kinopolka_sync_room(text, jsonb, boolean) to anon;

comment on function public.kinopolka_sync_room(text, jsonb, boolean) is
  'Token-validated atomic room merge. Serializes writes and merges cards field-by-field.';

     or p_data is null then
    raise exception 'room_sync_payload_invalid' using errcode = '22023';
  end if;

  if coalesce(jsonb_typeof(p_data), '') <> 'object' then
    raise exception 'room_sync_payload_invalid' using errcode = '22023';
  end if;

  if coalesce(jsonb_typeof(p_data->'items'), '') <> 'array' then
    raise exception 'room_sync_payload_invalid' using errcode = '22023';
  end if;

  if jsonb_array_length(p_data->'items') > 5000
     or octet_length(p_data::text) > 32000000 then
    raise exception 'room_sync_payload_invalid' using errcode = '22023';
  end if;

  if (p_data ? 'deletedIds' and p_data->'deletedIds' <> 'null'::jsonb and jsonb_typeof(p_data->'deletedIds') <> 'object')
     or (p_data ? 'deletedCategories' and p_data->'deletedCategories' <> 'null'::jsonb and jsonb_typeof(p_data->'deletedCategories') <> 'object')
     or (p_data ? 'profiles' and p_data->'profiles' <> 'null'::jsonb and jsonb_typeof(p_data->'profiles') <> 'object')
     or (p_data ? 'categories' and p_data->'categories' <> 'null'::jsonb and jsonb_typeof(p_data->'categories') <> 'object') then
    raise exception 'room_sync_payload_invalid' using errcode = '22023';
  end if;

  if p_create_if_missing then
    insert into public.kinopolka_rooms(room_id, access_token, data, updated_at)
    values (p_room_id, v_token, p_data, now())
    on conflict (room_id) do nothing;
  end if;

  -- This row lock serializes every write from every device in this room.
  select * into v_room
  from public.kinopolka_rooms
  where room_id = p_room_id
  for update;

  if not found then
    raise exception 'room_not_found_use_invite_or_create_room' using errcode = 'P0002';
  end if;
  if v_room.access_token is distinct from v_token or length(coalesce(v_room.access_token, '')) <> 64 then
    raise exception 'room_token_invalid' using errcode = '42501';
  end if;

  v_current := case
    when jsonb_typeof(v_room.data) = 'object' then v_room.data
    else '{}'::jsonb
  end;

  -- Merge tombstones by the greatest deletion timestamp.
  with tombstones as (
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedIds') = 'object'
        then v_current->'deletedIds' else '{}'::jsonb end
    )
    union all
    select key as item_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedIds') = 'object'
        then p_data->'deletedIds' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(item_id, max_deleted_at), '{}'::jsonb)
  into v_deleted
  from (
    select item_id, max(deleted_at) as max_deleted_at
    from tombstones
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
    group by item_id
  ) merged_tombstones;

  -- Category tombstones prevent an offline device from restoring a deleted category.
  with tombstones as (
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(v_current->'deletedCategories') = 'object'
        then v_current->'deletedCategories' else '{}'::jsonb end
    )
    union all
    select key as category_id,
      case when value #>> '{}' ~ '^[0-9]+([.][0-9]+)?$'
        then (value #>> '{}')::numeric else 0 end as deleted_at
    from jsonb_each(
      case when jsonb_typeof(p_data->'deletedCategories') = 'object'
        then p_data->'deletedCategories' else '{}'::jsonb end
    )
  )
  select coalesce(jsonb_object_agg(category_id, max_deleted_at), '{}'::jsonb)
  into v_deleted_categories
  from (
    select category_id, max(deleted_at) as max_deleted_at
    from tombstones
    where category_id ~ '^[A-Za-z0-9_-]{1,48}$'
    group by category_id
  ) merged_category_tombstones;

  -- Merge individual fields, so e.g. ratingA and ratingB can be updated by
  -- different devices without one whole-card snapshot overwriting the other.
  with candidates as (
    select item, item->>'id' as item_id, 0 as source_order
    from jsonb_array_elements(
      case when jsonb_typeof(v_current->'items') = 'array'
        then v_current->'items' else '[]'::jsonb end
    ) as current_items(item)
    union all
    select item, item->>'id' as item_id, 1 as source_order
    from jsonb_array_elements(p_data->'items') as incoming_items(item)
  ),
  item_ids as (
    select distinct item_id
    from candidates
    where item_id ~ '^[A-Za-z0-9_-]{1,100}$'
  ),
  merged_items as (
    select ids.item_id,
      public.kinopolka_merge_room_item(
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 0 limit 1),
        (select c.item from candidates c where c.item_id = ids.item_id and c.source_order = 1 limit 1)
      ) as item
    from item_ids ids
  )
  select coalesce(jsonb_agg(item order by item_id), '[]'::jsonb)
  into v_items
  from merged_items
  where not (v_deleted ? item_id);

  -- Merge profile A and B independently, using legacy global timestamps as fallback.
  v_current_profiles_ts := case
    when coalesce(v_current->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'profilesUpdatedAt')::numeric else 0 end;
  v_profiles_ts := case
    when coalesce(p_data->>'profilesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'profilesUpdatedAt')::numeric else 0 end;
  foreach v_profile in array array['A', 'B'] loop
    v_current_profile_ts := v_current_profiles_ts;
    v_incoming_profile_ts := v_profiles_ts;

    if coalesce(v_current->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_current_profile_ts := (v_current->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;
    if coalesce(p_data->'profilesFieldUpdatedAt'->>v_profile, '') ~ '^[0-9]+([.][0-9]+)?$' then
      v_incoming_profile_ts := (p_data->'profilesFieldUpdatedAt'->>v_profile)::numeric;
    end if;

    if v_incoming_profile_ts >= v_current_profile_ts
       and jsonb_typeof(p_data->'profiles') = 'object'
       and p_data->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        p_data->'profiles'->v_profile,
        true
      );
    elsif jsonb_typeof(v_current->'profiles') = 'object'
       and v_current->'profiles' ? v_profile then
      v_profiles := jsonb_set(
        coalesce(v_profiles, '{}'::jsonb),
        array[v_profile],
        v_current->'profiles'->v_profile,
        true
      );
    else
      v_profiles := jsonb_set(coalesce(v_profiles, '{}'::jsonb), array[v_profile], '{}'::jsonb, true);
    end if;

    v_profiles_field_ts := jsonb_set(
      v_profiles_field_ts,
      array[v_profile],
      to_jsonb(greatest(v_current_profile_ts, v_incoming_profile_ts)),
      true
    );
    v_profiles_ts := greatest(v_profiles_ts, v_current_profile_ts, v_incoming_profile_ts);
  end loop;

  -- Merge categories by key, keeping additions from both devices.
  v_current_categories_ts := case
    when coalesce(v_current->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (v_current->>'categoriesUpdatedAt')::numeric else 0 end;
  v_categories_ts := case
    when coalesce(p_data->>'categoriesUpdatedAt', '') ~ '^[0-9]+([.][0-9]+)?$'
      then (p_data->>'categoriesUpdatedAt')::numeric else 0 end;
  if v_categories_ts >= v_current_categories_ts then
    v_categories :=
      (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end);
  else
    v_categories :=
      (case when jsonb_typeof(p_data->'categories') = 'object' then p_data->'categories' else '{}'::jsonb end)
      || (case when jsonb_typeof(v_current->'categories') = 'object' then v_current->'categories' else '{}'::jsonb end);
  end if;
  v_categories_ts := greatest(v_categories_ts, v_current_categories_ts);
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  into v_categories
  from jsonb_each(v_categories)
  where not (v_deleted_categories ? key);

  v_merged := v_current || p_data;
  v_merged := jsonb_set(v_merged, '{items}', v_items, true);
  v_merged := jsonb_set(v_merged, '{deletedIds}', v_deleted, true);
  v_merged := jsonb_set(v_merged, '{deletedCategories}', v_deleted_categories, true);
  v_merged := jsonb_set(v_merged, '{profiles}', v_profiles, true);
  v_merged := jsonb_set(v_merged, '{profilesUpdatedAt}', to_jsonb(v_profiles_ts), true);
  v_merged := jsonb_set(v_merged, '{profilesFieldUpdatedAt}', v_profiles_field_ts, true);
  v_merged := jsonb_set(v_merged, '{categories}', v_categories, true);
  v_merged := jsonb_set(v_merged, '{categoriesUpdatedAt}', to_jsonb(v_categories_ts), true);

  update public.kinopolka_rooms
  set data = v_merged, updated_at = now()
  where room_id = p_room_id
  returning * into v_room;

  return jsonb_build_object('data', v_room.data, 'updated_at', v_room.updated_at);
end;
$$;

-- The browser writes through the atomic RPC, not via read/merge/upsert.
revoke insert, update on public.kinopolka_rooms from anon, authenticated;
grant select on public.kinopolka_rooms to anon;
drop policy if exists "kinopolka_room_token_insert" on public.kinopolka_rooms;
drop policy if exists "kinopolka_room_token_update" on public.kinopolka_rooms;

revoke all on function public.kinopolka_merge_room_item(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.kinopolka_sync_room(text, jsonb, boolean) from public, authenticated;
grant execute on function public.kinopolka_sync_room(text, jsonb, boolean) to anon;

comment on function public.kinopolka_sync_room(text, jsonb, boolean) is
  'Token-validated atomic room merge. Serializes writes and merges cards field-by-field.';
