import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sqlStart = html.indexOf('const SUPABASE_SQL = "');
const sqlEnd = html.indexOf('";\n\n    let cloudConfig = loadCloudConfig();', sqlStart);
assert.ok(sqlStart >= 0 && sqlEnd > sqlStart, 'copyable Supabase setup SQL must exist');
const setupSql = JSON.parse(html.slice(sqlStart + 'const SUPABASE_SQL = '.length, sqlEnd + 1)).toLowerCase();

assert.match(
  setupSql,
  /revoke select on table public\.kinopolka_rooms from public, anon, authenticated/,
  'copyable setup SQL must revoke direct room table reads'
);
assert.doesNotMatch(
  setupSql,
  /grant\s+select\s+on\s+(?:table\s+)?public\.kinopolka_rooms\s+to\s+anon/,
  'copyable setup SQL must not grant direct room table reads'
);
assert.doesNotMatch(
  setupSql,
  /create\s+policy\s+"kinopolka_room_token_read"/,
  'copyable setup SQL must not recreate the obsolete direct read policy'
);
assert.match(
  setupSql,
  /create or replace function public\.kinopolka_room_head\(\s*p_room_id text\s*\)/,
  'copyable setup SQL must include the lightweight token-validated room probe'
);
assert.match(setupSql, /create or replace function public\.kinopolka_sync_room_delta\(/, 'copyable setup SQL must include revisioned delta push');
assert.match(setupSql, /create or replace function public\.kinopolka_pull_room_changes\(\s*p_room_id text,\s*p_since_revision bigint,\s*p_limit integer/, 'copyable setup SQL must include paginated delta pull');
assert.match(setupSql, /create table if not exists public\\.kinopolka_server_logs/, 'copyable setup SQL must include server diagnostics storage');
assert.match(setupSql, /create or replace function public\\.kinopolka_report_client_event\\(/, 'copyable setup SQL must include the protected failure-report RPC');
assert.match(setupSql, /notify pgrst, 'reload schema'/, 'copyable setup SQL must refresh the PostgREST schema cache');
assert.match(html, /async function checkCloudChanges\(\)/, 'client polling must use the lightweight room probe');
assert.match(html, /rest\/v1\/rpc\/kinopolka_room_head/, 'client must call the lightweight room probe');

const migration = readFileSync(
  new URL('../supabase/migrations/202612200009_revoke_room_table_select.sql', import.meta.url),
  'utf8'
).toLowerCase();
assert.match(migration, /revoke select on table public\.kinopolka_rooms from public, anon, authenticated/);
assert.match(migration, /drop policy if exists "kinopolka_room_token_read"/);

const syncMigration = readFileSync(
  new URL('../supabase/migrations/202612200003_atomic_room_sync.sql', import.meta.url),
  'utf8'
).toLowerCase();
assert.match(syncMigration, /security definer[\s\S]*?set search_path = pg_catalog, public/);
assert.match(syncMigration, /grant execute on function public\.kinopolka_sync_room\(text, jsonb, boolean\) to anon/);

const headMigration = readFileSync(
  new URL('../supabase/migrations/202612200010_room_head_probe.sql', import.meta.url),
  'utf8'
).toLowerCase();
assert.match(headMigration, /security definer[\s\S]*?set search_path = pg_catalog, public/);
assert.match(headMigration, /grant execute on function public\.kinopolka_room_head\(text\) to anon/);

const leaseMigration = readFileSync(
  new URL('../supabase/migrations/202612200011_harden_ai_worker_leases.sql', import.meta.url),
  'utf8'
).toLowerCase();
assert.match(leaseMigration, /p_agent_id is null or p_agent_id !~/);
assert.match(leaseMigration, /p_lease_seconds is null/);
assert.match(leaseMigration, /lease_owner is distinct from p_agent_id/);

const snapshotMigration = readFileSync(
  new URL('../supabase/migrations/202612210001_paginated_room_snapshot.sql', import.meta.url),
  'utf8'
).toLowerCase();
assert.match(snapshotMigration, /create or replace function public\.kinopolka_room_snapshot_page\(/);
assert.match(snapshotMigration, /p_limit integer default 5/);
assert.match(snapshotMigration, /p_snapshot_revision bigint default null/);
assert.match(snapshotMigration, /room_snapshot_changed_restart/);
assert.match(snapshotMigration, /grant execute on function public\.kinopolka_room_snapshot_page\(text, text, integer, bigint\) to anon/);
assert.match(html, /rest\/v1\/rpc\/kinopolka_room_snapshot_page/);


console.log('Supabase room access contract: passed');
