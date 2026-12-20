-- Room data is only accessible through the token-validating SECURITY DEFINER RPC.
-- The browser never reads kinopolka_rooms directly. In particular, do not expose
-- access_token through PostgREST SELECT responses.
revoke select on table public.kinopolka_rooms from public, anon, authenticated;

drop policy if exists "kinopolka_room_token_read" on public.kinopolka_rooms;

comment on table public.kinopolka_rooms is
  'Private room storage. Browser clients must use kinopolka_sync_room; direct SELECT is revoked to protect access_token.';
