import fs from 'node:fs';
import assert from 'node:assert/strict';

const html = fs.readFileSync('index.html', 'utf8');
assert.match(html, /id="restoreBackupInput"/, 'backup restore file picker must exist');
assert.match(html, /function restoreBackupPayload\(payload\)/, 'full restore handler must exist');
assert.match(html, /state = \{\s*\.\.\.currentDefaults/, 'restore must replace rather than merge local state');
assert.match(html, /profilesFieldUpdatedAt: \{ A: now, B: now \}/, 'restored profiles must be marked for cloud upload');
assert.match(html, /categoriesUpdatedAt: now/, 'restored categories must be marked for cloud upload');
assert.match(html, /items: restoredItems\.map/, 'restored items must be marked for cloud upload');
assert.match(html, /cloudConfig\.enabled && cloudConfig\.room/, 'restore must be blocked while a room is connected');
assert.match(html, /Объединить данные/, 'partner merge must remain available separately');
assert.match(html, /Восстановить библиотеку из резервной копии/, 'restore instructions must be visible');
console.log('Backup restore contract passed.');
