import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');

assert.match(html, /const DIAG_DB_NAME = 'kinopolka_diagnostics_v1'/);
assert.match(html, /const DIAG_MAX_EVENTS = 5000/);
assert.match(html, /indexedDB\.open\(DIAG_DB_NAME, 1\)/);
assert.match(html, /function diagSanitize\(/);
assert.match(html, /roomToken\|service_role/);
assert.match(html, /poster\|base64\|comment\|note\|description/);
assert.match(html, /window\.addEventListener\('error'/);
assert.match(html, /window\.addEventListener\('unhandledrejection'/);
assert.match(html, /window\.addEventListener\('offline'/);
assert.match(html, /window\.addEventListener\('online'/);
assert.match(html, /sync\.started/);
assert.match(html, /sync\.push\.response/);
assert.match(html, /sync\.pull\.applied/);
assert.match(html, /snapshot\.page\.received/);
assert.match(html, /sync\.failed/);
assert.match(html, /id="diagLogList"/);
assert.match(html, /id="btnDiagExportJson"/);
assert.match(html, /id="btnDiagExportTxt"/);
assert.match(html, /id="btnDiagClear"/);

console.log('Diagnostics logging contract: passed');
