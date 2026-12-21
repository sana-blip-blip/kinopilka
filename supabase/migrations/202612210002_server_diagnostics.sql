-- Server-side diagnostics for Kinopolka.
-- Stores successful room writes and explicitly reported client-side RPC failures.
-- Never stores room tokens, item payloads, ratings, comments, names, or posters.

create table if not exists public.kinopolka_server_logs (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  severity text not null check (severity in ('INFO', 'WARN', 'ERROR')),
  category text not null check (category in ('sync', 'network', 'runtime')),
  event text not null check (event ~ '^[a-z0-9_.-]{3,100}$'),
  room_hash text not null check (room_hash ~ '^[a-f0-9]{32}$'),
  revision bigint,
  change_id uuid,
  item_count integer,
  error_code text,
  device_id text,
  session_id text,
  correlation_id text
);

create index if not exists kinopolka_server_logs_created_at_idx
  on public.kinopolka_server_logs (created_at desc);
create index if not exists kinopolka_server_logs_room_created_at_idx
  on public.kinopolka_server_logs (room_hash, created_at desc);

alter table public.kinopolka_server_logs enable row level security;
revoke all on table public.kinopolka_server_logs from public, anon, authenticated;
grant select on table public.kinopolka_server_logs to service_role;
revoke all on sequence public.kinopolka_server_logs_id_seq from public, anon, authenticated;

create or replace function public.kinopolka_log_room_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_item_count integer;
begin
  v_item_count := case
    when jsonb_typeof(new.changes->'items') = 'array'
      then jsonb_array_length(new.changes->'items')
    else 0
  end;

  insert into public.kinopolka_server_logs (
    severity, category, event, room_hash, revision, change_id, item_count
  ) values (
    'INFO', 'sync', 'sync.commit', md5(new.room_id),
    new.revision, new.change_id, least(v_item_count, 5000)
  );
  return new;
end;
$$;

revoke all on function public.kinopolka_log_room_change() from public, anon, authenticated;
drop trigger if exists kinopolka_room_change_server_log on public.kinopolka_room_changes;
create trigger kinopolka_room_change_server_log
  after insert on public.kinopolka_room_changes
  for each row execute function public.kinopolka_log_room_change();

create or replace function public.kinopolka_report_client_event(
  p_room_id text,
  p_event text,
  p_error_code text,
  p_correlation_id text default null,
  p_device_id text default null,
  p_session_id text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_room_hash text;
  v_recent_count integer;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );

  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$'
     or p_event is null or p_event not in (
       'sync.failed', 'sync.head_probe.failed', 'sync.snapshot.failed',
       'sync.push.failed', 'sync.pull.failed', 'network.rpc.failed'
     )
     or p_error_code is null or p_error_code !~ '^(HTTP_[1-5][0-9]{2}|SQLSTATE_[0-9A-Z]{5}|NETWORK_ERROR|CLIENT_EXCEPTION|UNKNOWN)$'
     or (p_correlation_id is not null and p_correlation_id !~ '^[A-Za-z0-9._:-]{1,80}
    raise exception 'kinopolka_diagnostics_payload_invalid' using errcode = '22023';
  end if;

  select md5(r.room_id) into v_room_hash
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if v_room_hash is null then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  -- Per-room throttle: at most 20 client-reported failures in five minutes.
  perform pg_advisory_xact_lock(hashtextextended(v_room_hash, 17));
  select count(*) into v_recent_count
  from public.kinopolka_server_logs
  where room_hash = v_room_hash
    and category = 'network'
    and created_at > now() - interval '5 minutes';
  if v_recent_count >= 20 then
    return jsonb_build_object('accepted', false, 'reason', 'rate_limited');
  end if;

  insert into public.kinopolka_server_logs (
    severity, category, event, room_hash, error_code,
    correlation_id, device_id, session_id
  ) values (
    'ERROR', 'network', p_event, v_room_hash, p_error_code,
    left(p_correlation_id, 80), left(p_device_id, 80), left(p_session_id, 80)
  );

  return jsonb_build_object('accepted', true);
end;
$$;

revoke all on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  from public, authenticated;
grant execute on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  to anon;

comment on table public.kinopolka_server_logs is
  'Restricted server-side diagnostics. Readable only by service_role; no user content or room tokens.';
comment on function public.kinopolka_report_client_event(text, text, text, text, text, text) is
  'Token-validated, rate-limited client failure report. Stores only event and coarse error code.';

notify pgrst, 'reload schema';
)
     or (p_device_id is not null and p_device_id !~ '^[A-Za-z0-9._:-]{1,80}
    raise exception 'kinopolka_diagnostics_payload_invalid' using errcode = '22023';
  end if;

  select md5(r.room_id) into v_room_hash
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if v_room_hash is null then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  -- Per-room throttle: at most 20 client-reported failures in five minutes.
  perform pg_advisory_xact_lock(hashtextextended(v_room_hash, 17));
  select count(*) into v_recent_count
  from public.kinopolka_server_logs
  where room_hash = v_room_hash
    and category = 'network'
    and created_at > now() - interval '5 minutes';
  if v_recent_count >= 20 then
    return jsonb_build_object('accepted', false, 'reason', 'rate_limited');
  end if;

  insert into public.kinopolka_server_logs (
    severity, category, event, room_hash, error_code,
    correlation_id, device_id, session_id
  ) values (
    'ERROR', 'network', p_event, v_room_hash, p_error_code,
    left(p_correlation_id, 80), left(p_device_id, 80), left(p_session_id, 80)
  );

  return jsonb_build_object('accepted', true);
end;
$$;

revoke all on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  from public, authenticated;
grant execute on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  to anon;

comment on table public.kinopolka_server_logs is
  'Restricted server-side diagnostics. Readable only by service_role; no user content or room tokens.';
comment on function public.kinopolka_report_client_event(text, text, text, text, text, text) is
  'Token-validated, rate-limited client failure report. Stores only event and coarse error code.';

notify pgrst, 'reload schema';
)
     or (p_session_id is not null and p_session_id !~ '^[A-Za-z0-9._:-]{1,80}
    raise exception 'kinopolka_diagnostics_payload_invalid' using errcode = '22023';
  end if;

  select md5(r.room_id) into v_room_hash
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if v_room_hash is null then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  -- Per-room throttle: at most 20 client-reported failures in five minutes.
  perform pg_advisory_xact_lock(hashtextextended(v_room_hash, 17));
  select count(*) into v_recent_count
  from public.kinopolka_server_logs
  where room_hash = v_room_hash
    and category = 'network'
    and created_at > now() - interval '5 minutes';
  if v_recent_count >= 20 then
    return jsonb_build_object('accepted', false, 'reason', 'rate_limited');
  end if;

  insert into public.kinopolka_server_logs (
    severity, category, event, room_hash, error_code,
    correlation_id, device_id, session_id
  ) values (
    'ERROR', 'network', p_event, v_room_hash, p_error_code,
    left(p_correlation_id, 80), left(p_device_id, 80), left(p_session_id, 80)
  );

  return jsonb_build_object('accepted', true);
end;
$$;

revoke all on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  from public, authenticated;
grant execute on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  to anon;

comment on table public.kinopolka_server_logs is
  'Restricted server-side diagnostics. Readable only by service_role; no user content or room tokens.';
comment on function public.kinopolka_report_client_event(text, text, text, text, text, text) is
  'Token-validated, rate-limited client failure report. Stores only event and coarse error code.';

notify pgrst, 'reload schema';
) then
    raise exception 'kinopolka_diagnostics_payload_invalid' using errcode = '22023';
  end if;

  select md5(r.room_id) into v_room_hash
  from public.kinopolka_rooms r
  where r.room_id = p_room_id and r.access_token = v_token;
  if v_room_hash is null then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  -- Per-room throttle: at most 20 client-reported failures in five minutes.
  perform pg_advisory_xact_lock(hashtextextended(v_room_hash, 17));
  select count(*) into v_recent_count
  from public.kinopolka_server_logs
  where room_hash = v_room_hash
    and category = 'network'
    and created_at > now() - interval '5 minutes';
  if v_recent_count >= 20 then
    return jsonb_build_object('accepted', false, 'reason', 'rate_limited');
  end if;

  insert into public.kinopolka_server_logs (
    severity, category, event, room_hash, error_code,
    correlation_id, device_id, session_id
  ) values (
    'ERROR', 'network', p_event, v_room_hash, p_error_code,
    left(p_correlation_id, 80), left(p_device_id, 80), left(p_session_id, 80)
  );

  return jsonb_build_object('accepted', true);
end;
$$;

revoke all on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  from public, authenticated;
grant execute on function public.kinopolka_report_client_event(text, text, text, text, text, text)
  to anon;

comment on table public.kinopolka_server_logs is
  'Restricted server-side diagnostics. Readable only by service_role; no user content or room tokens.';
comment on function public.kinopolka_report_client_event(text, text, text, text, text, text) is
  'Token-validated, rate-limited client failure report. Stores only event and coarse error code.';

notify pgrst, 'reload schema';
