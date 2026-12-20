#!/usr/bin/env bash
set -euo pipefail

: "${PGPASSWORD:?PGPASSWORD must be set by the workflow}"

psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 <<'SQL'
insert into public.kinopolka_rooms(room_id, access_token, data)
values ('ci-concurrency', repeat('c', 64), '{"items":[],"categories":{"movie":{},"series":{},"games":{}}}'::jsonb)
on conflict (room_id) do update
set access_token = excluded.access_token, data = excluded.data;
SQL

payload_a='{"items":[{"id":"device-a","title":"Device A","category":"movie","status":"planned","updatedAt":10,"_fieldUpdatedAt":{"title":10,"category":10,"status":10}},{"id":"shared-card","title":"Shared","category":"movie","status":"planned","ratingA":8,"updatedAt":20,"_fieldUpdatedAt":{"title":20,"category":20,"status":20,"ratingA":20}}]}'
payload_b='{"items":[{"id":"device-b","title":"Device B","category":"movie","status":"planned","updatedAt":11,"_fieldUpdatedAt":{"title":11,"category":11,"status":11}},{"id":"shared-card","title":"Shared","category":"movie","status":"planned","ratingB":9,"updatedAt":21,"_fieldUpdatedAt":{"title":21,"category":21,"status":21,"ratingB":21}}]}'

run_sync() {
  local payload="$1"
  psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 -q -c "
    select set_config('request.headers', '{\"x-kinopolka-room-token\":\"$(printf 'c%.0s' {1..64})\"}', false);
    select pg_sleep(0.15);
    select public.kinopolka_sync_room('ci-concurrency', '$payload'::jsonb, false);
  " >/dev/null
}

run_sync "$payload_a" &
pid_a=$!
run_sync "$payload_b" &
pid_b=$!
wait "$pid_a"
wait "$pid_b"

psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 <<'SQL'
do $legacy_check$
declare
  v_data jsonb;
  v_shared jsonb;
begin
  select data into v_data
  from public.kinopolka_rooms
  where room_id = 'ci-concurrency';

  if jsonb_array_length(v_data->'items') <> 3 then
    raise exception 'concurrent sync lost a card: %', v_data->'items';
  end if;

  select item into v_shared
  from jsonb_array_elements(v_data->'items') as cards(item)
  where item->>'id' = 'shared-card';

  if v_shared->>'ratingA' <> '8' or v_shared->>'ratingB' <> '9' then
    raise exception 'concurrent field merge lost independent ratings: %', v_shared;
  end if;
  if (select sync_revision from public.kinopolka_rooms where room_id = 'ci-concurrency') <> 2
     or (select count(*) from public.kinopolka_room_changes where room_id = 'ci-concurrency') <> 2 then
    raise exception 'legacy room RPC writes were not appended to the delta journal';
  end if;
end $legacy_check$;
SQL

echo "Concurrent two-device room merge: passed"

# Exercise the revisioned protocol too: concurrent device pushes must serialize
# into distinct journal revisions while preserving independent card fields.
psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 <<'SQL'
insert into public.kinopolka_rooms(room_id, access_token, data)
values ('ci-delta-concurrency', repeat('d', 64), '{"items":[],"categories":{"movie":{},"series":{},"games":{}}}'::jsonb)
on conflict (room_id) do update
set access_token = excluded.access_token, data = excluded.data, sync_revision = 0;
delete from public.kinopolka_room_changes where room_id = 'ci-delta-concurrency';
SQL

delta_a='{"items":[{"id":"shared-delta","title":"Shared delta","category":"movie","status":"planned","ratingA":7,"updatedAt":40,"_fieldUpdatedAt":{"title":40,"category":40,"status":40,"ratingA":40}}]}'
delta_b='{"items":[{"id":"shared-delta","title":"Shared delta","category":"movie","status":"planned","ratingB":9,"updatedAt":41,"_fieldUpdatedAt":{"title":41,"category":41,"status":41,"ratingB":41}}]}'

run_delta() {
  local payload="$1"
  local change_id="$2"
  psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 -q -c "
    select set_config('request.headers', jsonb_build_object('x-kinopolka-room-token', repeat('d', 64))::text, false);
    select pg_sleep(0.15);
    select public.kinopolka_sync_room_delta(
      'ci-delta-concurrency', '$payload'::jsonb,
      '$change_id'::uuid, 0, false
    );
  " >/dev/null
}

run_delta "$delta_a" "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" &
delta_pid_a=$!
run_delta "$delta_b" "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" &
delta_pid_b=$!
wait "$delta_pid_a"
wait "$delta_pid_b"

# The same change_id may be retried concurrently after a client timeout.
run_delta "$delta_a" "cccccccc-cccc-4ccc-8ccc-cccccccccccc" &
retry_pid_a=$!
run_delta "$delta_a" "cccccccc-cccc-4ccc-8ccc-cccccccccccc" &
retry_pid_b=$!
wait "$retry_pid_a"
wait "$retry_pid_b"

psql -h localhost -U postgres -d kinopolka_test -v ON_ERROR_STOP=1 <<'SQL'
do $$
declare
  v_data jsonb;
  v_card jsonb;
  v_revision bigint;
  v_changes integer;
begin
  select data, sync_revision into v_data, v_revision
  from public.kinopolka_rooms where room_id = 'ci-delta-concurrency';
  select item into v_card
  from jsonb_array_elements(v_data->'items') as cards(item)
  where item->>'id' = 'shared-delta';
  select count(*) into v_changes
  from public.kinopolka_room_changes where room_id = 'ci-delta-concurrency';

  if v_card->>'ratingA' <> '7' or v_card->>'ratingB' <> '9' then
    raise exception 'concurrent delta merge lost independent ratings: %', v_card;
  end if;
  if v_revision <> 3 or v_changes <> 3 then
    raise exception 'concurrent delta pushes did not allocate two ordered revisions: %, %', v_revision, v_changes;
  end if;
end $$;
SQL

echo "Concurrent revisioned two-device delta merge: passed"
