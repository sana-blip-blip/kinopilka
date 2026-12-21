begin;

insert into public.kinopolka_rooms(room_id, access_token, data)
values ('diag-test-room', repeat('a', 64), '{"items":[]}'::jsonb)
on conflict (room_id) do update set access_token = excluded.access_token;

insert into public.kinopolka_room_changes(room_id, revision, change_id, changes)
values ('diag-test-room', 987654, '98765400-0000-4000-8000-000000000001', '{"items":[{"id":"redacted-test"}]}'::jsonb);

do $$
begin
  if has_table_privilege('anon', 'public.kinopolka_server_logs', 'select') then
    raise exception 'anon must not read server logs';
  end if;
  if has_table_privilege('authenticated', 'public.kinopolka_server_logs', 'select') then
    raise exception 'authenticated must not read server logs';
  end if;
  if not has_table_privilege('service_role', 'public.kinopolka_server_logs', 'select') then
    raise exception 'service_role must be able to read server logs';
  end if;
  if not has_function_privilege(
    'anon',
    'public.kinopolka_report_client_event(text,text,text,text,text,text)',
    'execute'
  ) then
    raise exception 'anon must be able to submit token-validated failure reports';
  end if;
end;
$$;

select set_config(
  'request.headers',
  '{"x-kinopolka-room-token":"' || repeat('a', 64) || '"}',
  true
);
set local role anon;
select public.kinopolka_report_client_event(
  'diag-test-room',
  'sync.failed',
  'HTTP_503',
  'sync-test-123',
  'device-test-123',
  'session-test-123'
);
reset role;

do $$
declare
  v_commits integer;
  v_failures integer;
begin
  select count(*) into v_commits
  from public.kinopolka_server_logs
  where room_hash = md5('diag-test-room') and event = 'sync.commit';
  select count(*) into v_failures
  from public.kinopolka_server_logs
  where room_hash = md5('diag-test-room') and event = 'sync.failed'
    and error_code = 'HTTP_503';
  if v_commits <> 1 then raise exception 'successful room change was not logged'; end if;
  if v_failures <> 1 then raise exception 'client failure report was not logged'; end if;
  if exists (
    select 1 from public.kinopolka_server_logs
    where room_hash = md5('diag-test-room')
      and (room_hash = 'diag-test-room' or error_code like '%aaaaaaaa%')
  ) then
    raise exception 'raw room identifier or token leaked into logs';
  end if;
end;
$$;

rollback;
