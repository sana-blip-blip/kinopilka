import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const migration = readFileSync(
  new URL('../supabase/migrations/202612210002_server_diagnostics.sql', import.meta.url),
  'utf8'
).toLowerCase();

assert.match(migration, /create table if not exists public\.kinopolka_server_logs/);
assert.match(migration, /enable row level security/);
assert.match(migration, /revoke all on table public\.kinopolka_server_logs from public, anon, authenticated/);
assert.match(migration, /grant select on table public\.kinopolka_server_logs to service_role/);
assert.match(migration, /after insert on public\.kinopolka_room_changes/);
assert.match(migration, /create or replace function public\.kinopolka_report_client_event\(/);
assert.match(migration, /x-kinopolka-room-token/);
assert.match(migration, /interval '5 minutes'/);
assert.match(migration, /p_device_id !~ '\^\[A-Za-z0-9\._:-\]\{1,80\}\
assert.doesNotMatch(migration, /access_token\s*,|room_token\s*,|p_data\s*,/);

assert.match(html, /async function diagReportServerFailure\(/);
assert.match(html, /rest\/v1\/rpc\/kinopolka_report_client_event/);
assert.match(html, /diagReportServerFailure\('sync\.failed', err\)/);
assert.match(html, /diagReportServerFailure\('sync\.head_probe\.failed', err\)/);
assert.match(html, /diagReportServerFailure\('sync\.snapshot\.failed', err\)/);

console.log('Server diagnostics contract: passed');
/);
assert.doesNotMatch(migration, /access_token\s*,|room_token\s*,|p_data\s*,/);

assert.match(html, /async function diagReportServerFailure\(/);
assert.match(html, /rest\/v1\/rpc\/kinopolka_report_client_event/);
assert.match(html, /diagReportServerFailure\('sync\.failed', err\)/);
assert.match(html, /diagReportServerFailure\('sync\.head_probe\.failed', err\)/);
assert.match(html, /diagReportServerFailure\('sync\.snapshot\.failed', err\)/);

console.log('Server diagnostics contract: passed');
