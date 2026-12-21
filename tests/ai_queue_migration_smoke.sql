\set ON_ERROR_STOP on
begin;

insert into public.kinopolka_rooms(room_id, access_token, data)
values (
  'ci-room',
  repeat('a', 64),
  '{"items":[{"id":"poster-check","title":"Poster check","category":"movie","status":"planned","poster":"data:image/png;base64,KEEP","updatedAt":10,"_fieldUpdatedAt":{"title":10,"category":10,"status":10,"poster":10}}],"categories":{"movie":{},"series":{},"games":{}}}'::jsonb
)
on conflict (room_id) do update set access_token = excluded.access_token;

set local role anon;
select set_config('request.headers', '{"x-kinopolka-room-token":"' || repeat('a', 64) || '"}', true);

-- Direct table reads must be denied, while the token-checked SECURITY DEFINER RPC
-- remains usable by the browser client.
do $room_access_test$
declare
  v_denied boolean := false;
  v_journal_denied boolean := false;
  v_internal_denied boolean := false;
  v_result jsonb;
begin
  begin
    perform 1 from public.kinopolka_rooms where room_id = 'ci-room';
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'anon unexpectedly has direct SELECT on kinopolka_rooms';
  end if;

  begin
    perform 1 from public.kinopolka_room_changes;
  exception when insufficient_privilege then
    v_journal_denied := true;
  end;
  if not v_journal_denied then
    raise exception 'anon unexpectedly has direct access to the room change journal';
  end if;

  begin
    perform public.kinopolka_sync_room_merge_internal('ci-room', '{"items":[]}'::jsonb, false);
  exception when insufficient_privilege then
    v_internal_denied := true;
  end;
  if not v_internal_denied then
    raise exception 'anon unexpectedly can execute the internal room merge function';
  end if;

  v_result := public.kinopolka_sync_room('ci-room', '{"items":[]}'::jsonb, false);
  if v_result->'data' is null then
    raise exception 'token-validated room RPC failed after direct SELECT was revoked';
  end if;

  v_result := public.kinopolka_room_head('ci-room');
  if v_result->>'updated_at' is null or v_result ? 'data' then
    raise exception 'room head probe must return only updated_at';
  end if;

  v_result := public.kinopolka_room_snapshot_page('ci-room', null, 5, null);
  if jsonb_array_length(v_result->'data'->'items') <> 1
     or v_result->'data'->'items'->0->>'id' <> 'poster-check'
     or v_result->>'has_more' <> 'false' then
    raise exception 'paginated snapshot RPC did not return the first bounded page: %', v_result;
  end if;
end
$room_access_test$;

-- Revisioned journal must preserve ordered deltas and make retries idempotent.
do $room_delta_test$
declare
  v_bootstrap jsonb;
  v_first jsonb;
  v_retry jsonb;
  v_pull jsonb;
  v_revision bigint;
  v_cursor bigint;
  v_change_id uuid := '11111111-1111-4111-8111-111111111111';
begin
  v_bootstrap := public.kinopolka_sync_room_delta(
    'ci-room',
    '{"items":[]}'::jsonb,
    '00000000-0000-4000-8000-000000000001',
    null,
    false
  );
  v_cursor := (v_bootstrap->>'revision')::bigint;
  if v_bootstrap->'data'->'items' is null then
    raise exception 'first delta connection did not return a canonical room snapshot: %', v_bootstrap;
  end if;

  v_first := public.kinopolka_sync_room_delta(
    'ci-room',
    '{"items":[{"id":"delta-check","title":"Delta card","updatedAt":30,"_fieldUpdatedAt":{"title":30}}]}'::jsonb,
    v_change_id,
    v_cursor,
    false
  );
  v_revision := (v_first->>'revision')::bigint;
  if v_revision < 1 or jsonb_array_length(v_first->'changes') <> 0 then
    raise exception 'delta push response must stay bounded and return no journal page: %', v_first;
  end if;

  v_retry := public.kinopolka_sync_room_delta(
    'ci-room',
    '{"items":[{"id":"delta-check","title":"Delta card","updatedAt":30,"_fieldUpdatedAt":{"title":30}}]}'::jsonb,
    v_change_id,
    0,
    false
  );
  if (v_retry->>'revision')::bigint <> v_revision then
    raise exception 'replayed change_id allocated another revision';
  end if;

  perform public.kinopolka_sync_room_delta(
    'ci-room',
    '{"items":[{"id":"delta-check-2","title":"Second delta","updatedAt":31,"_fieldUpdatedAt":{"title":31}}]}'::jsonb,
    '22222222-2222-4222-8222-222222222222',
    v_revision,
    false
  );

  v_pull := public.kinopolka_pull_room_changes('ci-room', v_revision - 1, 1);
  if (v_pull->>'revision')::bigint <> v_revision + 1
     or (v_pull->>'next_revision')::bigint <> v_revision
     or v_pull->>'has_more' <> 'true'
     or jsonb_array_length(v_pull->'changes') <> 1
     or v_pull->'changes'->0->'changes'->'items'->0->>'id' <> 'delta-check' then
    raise exception 'paginated delta pull did not return the ordered journal entry: %', v_pull;
  end if;

  v_pull := public.kinopolka_pull_room_changes('ci-room', v_revision, 1);
  if (v_pull->>'next_revision')::bigint <> v_revision + 1
     or v_pull->>'has_more' <> 'false'
     or jsonb_array_length(v_pull->'changes') <> 1
     or v_pull->'changes'->0->'changes'->'items'->0->>'id' <> 'delta-check-2' then
    raise exception 'second paginated journal page is missing: %', v_pull;
  end if;

  perform public.kinopolka_sync_room_delta(
    'ci-room',
    '{
      "items":[{"id":"tombstone-card","title":"Must stay deleted","category":"movie","status":"planned","updatedAt":60,"_fieldUpdatedAt":{"title":60,"category":60,"status":60}}],
      "deletedIds":{"tombstone-card":60},
      "deletedCategories":{"old-cat":60},
      "categories":{"movie":{},"series":{},"games":{},"custom-cat":{"label":"Custom"},"old-cat":{"label":"Old"}},
      "categoriesUpdatedAt":60,
      "profiles":{"A":{"name":"Alice","emoji":"A"},"B":{"name":"Bob","emoji":"B"}},
      "profilesUpdatedAt":60,
      "profilesFieldUpdatedAt":{"A":50,"B":60}
    }'::jsonb,
    '33333333-3333-4333-8333-333333333333',
    v_revision + 1,
    false
  );

end
$room_delta_test$;

-- Inspect stored state as the migration owner; anon must not SELECT the room table.
reset role;
do $room_delta_semantics_test$
declare
  v_data jsonb;
begin
  select data into v_data from public.kinopolka_rooms where room_id = 'ci-room';
  if exists (
    select 1 from jsonb_array_elements(v_data->'items') as cards(item)
    where item->>'id' = 'tombstone-card'
  ) then
    raise exception 'delta push resurrected a card with a tombstone';
  end if;
  if v_data->'profiles'->'A'->>'name' <> 'Alice'
     or v_data->'profiles'->'B'->>'name' <> 'Bob' then
    raise exception 'delta push did not preserve independent profile values: %', v_data->'profiles';
  end if;
  if not (v_data->'categories' ? 'custom-cat')
     or (v_data->'categories' ? 'old-cat') then
    raise exception 'delta push did not merge categories and category tombstones: %', v_data->'categories';
  end if;
end
$room_delta_semantics_test$;
set local role anon;

-- A partial card update without the poster field must preserve the acknowledged
-- server-side Base64 poster and its original field timestamp.
do $poster_preservation_test$
declare
  v_result jsonb;
  v_item jsonb;
begin
  v_result := public.kinopolka_sync_room(
    'ci-room',
    '{"items":[{"id":"poster-check","updatedAt":20,"ratingA":8,"_fieldUpdatedAt":{"poster":10,"ratingA":20}}]}'::jsonb,
    false
  );
  select item into v_item
  from jsonb_array_elements(v_result->'data'->'items') as cards(item)
  where item->>'id' = 'poster-check';

  if v_item is null then
    raise exception 'partial snapshot update removed the poster-check card';
  end if;
  if v_item->>'poster' <> 'data:image/png;base64,KEEP' then
    raise exception 'partial snapshot update removed an acknowledged poster: %', v_item;
  end if;
  if v_item->>'ratingA' <> '8' then
    raise exception 'partial snapshot update did not apply rating: %', v_item;
  end if;
  if v_item->'_fieldUpdatedAt'->>'poster' <> '10' then
    raise exception 'partial snapshot update changed poster timestamp: %', v_item;
  end if;
end
$poster_preservation_test$;

-- Reject malformed and oversized room payloads before changing stored data.
do $payload_validation_test$
declare
  v_rejected boolean := false;
  v_large_items jsonb;
begin
  begin
    perform public.kinopolka_sync_room('ci-room', '{"items":"not-an-array"}'::jsonb, false);
  exception when invalid_parameter_value then
    v_rejected := true;
  end;
  if not v_rejected then
    raise exception 'room RPC accepted a non-array items payload';
  end if;

  select jsonb_agg(to_jsonb(n)) into v_large_items
  from generate_series(1, 5001) as gs(n);
  v_rejected := false;
  begin
    perform public.kinopolka_sync_room(
      'ci-room',
      jsonb_build_object('items', v_large_items),
      false
    );
  exception when invalid_parameter_value then
    v_rejected := true;
  end;
  if not v_rejected then
    raise exception 'room RPC accepted more than 5000 items';
  end if;
end
$payload_validation_test$;

insert into public.kinopolka_ai_room_settings(room_id, primary_provider, fallback_providers)
values ('ci-room', 'gigachat', array['ollama'])
on conflict (room_id) do update
set primary_provider = excluded.primary_provider, fallback_providers = excluded.fallback_providers;

insert into public.kinopolka_ai_jobs(room_id, title, entity_type, provider_order)
values ('ci-room', 'Arrival', 'movie', array['gigachat', 'ollama']);

do $$
declare
  v_job uuid;
  v_claimed integer;
begin
  select job_id into v_job from public.kinopolka_ai_jobs
  where room_id = 'ci-room' and title = 'Arrival' order by created_at desc limit 1;

  v_claimed := 0;
  begin
    perform public.kinopolka_claim_ai_job('ci-room', 'agent-giga-001', array['gigachat'], null);
  exception when invalid_parameter_value then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'claim RPC accepted a NULL lease duration';
  end if;

  select count(*) into v_claimed
  from public.kinopolka_claim_ai_job('ci-room', 'agent-giga-001', array['gigachat'], 180);
  if v_claimed <> 1 then
    raise exception 'primary provider was not claimed; rows %, job %', v_claimed, v_job;
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_heartbeat_ai_job(v_job, null, 180);
  exception when invalid_parameter_value then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'heartbeat RPC accepted a NULL agent ID';
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_heartbeat_ai_job(v_job, 'agent-giga-001', null);
  exception when invalid_parameter_value then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'heartbeat RPC accepted a NULL lease duration';
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_complete_ai_job(
      v_job, null,
      '{"title":"Arrival","category":"movie"}'::jsonb
    );
  exception when invalid_parameter_value then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'complete RPC accepted a NULL agent ID';
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_complete_ai_job(
      v_job, 'agent-other-001',
      '{"title":"Arrival","category":"movie"}'::jsonb
    );
  exception when serialization_failure then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'complete RPC accepted a different lease owner';
  end if;

  if public.kinopolka_heartbeat_ai_job(v_job, 'agent-other-001', 180) then
    raise exception 'heartbeat RPC accepted a different lease owner';
  end if;

  if not public.kinopolka_complete_ai_job(
    v_job,
    'agent-giga-001',
    '{"title":"Arrival","category":"movie","description":"","duration":"","release_year":2016,"poster_url":null}'::jsonb
  ) then
    raise exception 'draft completion failed';
  end if;
  if not exists (select 1 from public.kinopolka_ai_jobs where job_id = v_job and status = 'draft_ready') then
    raise exception 'completed job did not enter draft_ready';
  end if;
end $$;

insert into public.kinopolka_ai_jobs(room_id, title, entity_type, provider_order)
values ('ci-room', 'Dune', 'movie', array['gigachat', 'ollama']);

do $$
declare
  v_job uuid;
  v_claimed integer;
  v_next text;
begin
  select job_id into v_job from public.kinopolka_ai_jobs
  where room_id = 'ci-room' and title = 'Dune' order by created_at desc limit 1;

  select count(*) into v_claimed
  from public.kinopolka_claim_ai_job('ci-room', 'agent-giga-001', array['gigachat'], 180);
  if v_claimed <> 1 then
    raise exception 'second primary provider was not claimed';
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_fail_ai_job(v_job, null, 'provider_unavailable');
  exception when invalid_parameter_value then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'fail RPC accepted a NULL agent ID';
  end if;

  v_claimed := 0;
  begin
    perform public.kinopolka_fail_ai_job(v_job, 'agent-other-001', 'provider_unavailable');
  exception when serialization_failure then
    v_claimed := -1;
  end;
  if v_claimed <> -1 then
    raise exception 'fail RPC accepted a different lease owner';
  end if;

  v_next := public.kinopolka_fail_ai_job(v_job, 'agent-giga-001', 'provider_unavailable');
  if v_next <> 'ollama' then
    raise exception 'fallback was not selected after primary failure: %', v_next;
  end if;

  select count(*) into v_claimed
  from public.kinopolka_claim_ai_job('ci-room', 'agent-ollama-01', array['ollama'], 180);
  if v_claimed <> 1 then
    raise exception 'fallback provider was not claimed';
  end if;

  perform public.kinopolka_complete_ai_job(
    v_job,
    'agent-ollama-01',
    '{"title":"Dune","category":"movie","description":"","duration":"","release_year":2021,"poster_url":null}'::jsonb
  );
  if not exists (select 1 from public.kinopolka_ai_jobs where job_id = v_job and status = 'draft_ready') then
    raise exception 'fallback draft did not enter draft_ready';
  end if;
end $$;

insert into public.kinopolka_ai_jobs(room_id, title, entity_type, provider_order)
values ('ci-room', 'Solaris', 'movie', array['gigachat', 'ollama']);

reset role;
update public.kinopolka_ai_jobs
set provider_deadline_at = now() - interval '1 second'
where room_id = 'ci-room' and title = 'Solaris';
set local role anon;

do $timeout_test$
declare
  v_job uuid;
  v_claimed integer;
begin
  select job_id into v_job from public.kinopolka_ai_jobs
  where room_id = 'ci-room' and title = 'Solaris' order by created_at desc limit 1;

  select count(*) into v_claimed
  from public.kinopolka_claim_ai_job('ci-room', 'agent-ollama-01', array['ollama'], 180);
  if v_claimed <> 1 then
    raise exception 'fallback was not claimed after primary availability timeout';
  end if;
  if not exists (
    select 1 from public.kinopolka_ai_jobs
    where job_id = v_job and attempted_providers = array['gigachat']
      and assigned_provider = 'ollama'
  ) then
    raise exception 'primary timeout was not recorded before fallback';
  end if;
end $timeout_test$;

-- A wrong room token must not reveal settings or call the room RPC.
select set_config('request.headers', '{"x-kinopolka-room-token":"' || repeat('b', 64) || '"}', true);
do $wrong_token_test$
declare
  v_denied boolean := false;
begin
  if exists (select 1 from public.kinopolka_ai_room_settings where room_id = 'ci-room') then
    raise exception 'wrong room token revealed settings';
  end if;
  if exists (select 1 from public.kinopolka_ai_jobs where room_id = 'ci-room') then
    raise exception 'wrong room token revealed AI jobs';
  end if;
  if exists (select 1 from public.kinopolka_ai_attempts where room_id = 'ci-room') then
    raise exception 'wrong room token revealed AI attempts';
  end if;

  begin
    perform public.kinopolka_sync_room('ci-room', '{"items":[]}'::jsonb, false);
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'room RPC accepted a wrong room token';
  end if;

  v_denied := false;
  begin
    perform public.kinopolka_room_head('ci-room');
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'room head probe accepted a wrong room token';
  end if;

  v_denied := false;
  begin
    perform public.kinopolka_sync_room_delta(
      'ci-room', '{"items":[]}'::jsonb,
      '44444444-4444-4444-8444-444444444444', 0, false
    );
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'delta push accepted a wrong room token';
  end if;

  v_denied := false;
  begin
    perform public.kinopolka_pull_room_changes('ci-room', 0, 10);
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'delta pull accepted a wrong room token';
  end if;

  v_denied := false;
  begin
    perform public.kinopolka_room_snapshot_page('ci-room', null, 5, null);
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'snapshot page RPC accepted a wrong room token';
  end if;
end
$wrong_token_test$;

reset role;
set local role authenticated;
do $authenticated_read_test$
declare
  v_denied boolean := false;
begin
  begin
    perform 1 from public.kinopolka_rooms;
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'authenticated unexpectedly has direct SELECT on kinopolka_rooms';
  end if;
end
$authenticated_read_test$;

rollback;
