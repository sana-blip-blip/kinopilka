-- Lightweight room change probe. This lets clients poll without uploading the
-- full snapshot (including embedded Base64 posters) every few seconds.
create or replace function public.kinopolka_room_head(
  p_room_id text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_token text;
  v_updated_at timestamptz;
begin
  v_token := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-kinopolka-room-token',
    ''
  );

  if p_room_id is null
     or p_room_id !~ '^[A-Za-z0-9_-]{2,64}$'
     or v_token !~ '^[a-f0-9]{64}$' then
    raise exception 'room_token_invalid' using errcode = '42501';
  end if;

  select r.updated_at
  into v_updated_at
  from public.kinopolka_rooms r
  where r.room_id = p_room_id
    and r.access_token = v_token;

  if not found then
    raise exception 'room_not_found_or_unauthorized' using errcode = '42501';
  end if;

  return jsonb_build_object('updated_at', v_updated_at);
end;
$$;

revoke all on function public.kinopolka_room_head(text) from public, authenticated;
grant execute on function public.kinopolka_room_head(text) to anon;

comment on function public.kinopolka_room_head(text) is
  'Token-validated lightweight room timestamp probe; does not return room data.';
