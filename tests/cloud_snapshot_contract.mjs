import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
assert.match(html, /items: buildCloudSnapshotItems\(\)/, 'cloud sync must build delta item payloads');
assert.match(html, /const ITEM_SYNC_FIELDS = Object\.freeze\(\[/, 'delta sync field list must be defined');
assert.match(html, /function isCurrentCloudContext\(context\)/, 'sync responses must be scoped to the active room');
assert.match(html, /if \(!isCurrentCloudContext\(syncContext\)\) return;/, 'stale sync responses must not merge into a different room');
assert.match(html, /cloudConfigEpoch \+= 1;/, 'room changes must invalidate in-flight requests');


assert.match(html, /kinopolka_sync_room_delta/, 'client must use the revisioned delta push RPC');
assert.match(html, /kinopolka_pull_room_changes/, 'client must use the paginated delta pull RPC');
assert.match(html, /kinopolka_room_snapshot_page/, 'new clients must bootstrap existing rooms through paginated snapshot RPC');
assert.match(html, /p_limit: 5/, 'bootstrap snapshot pages must stay small to bound poster response size');
assert.match(html, /p_snapshot_revision: snapshotRevision/, 'snapshot pages must share one captured room revision');
assert.match(html, /room_snapshot_changed_restart/, 'server must reject a snapshot whose revision changed between pages');
assert.match(html, /if \(cursor === null && syncContext\.allowCreate\)/, 'new room creation must avoid echoing a full snapshot response');

assert.match(html, /CLOUD_REVISION_KEY/, 'client must persist a per-room revision cursor');
assert.match(html, /CLOUD_PENDING_KEY/, 'client must persist retryable idempotent push payloads');
assert.match(html, /p_limit: 250/, 'client must bound journal pull pages');
assert.match(html, /function expandCloudJournalPayload\(payload\)/, 'partial journal cards must be expanded before sanitizing');
assert.match(html, /function applyCloudJournalPage\(entries\)/, 'client must apply journal entries in order');
const bootstrapSaveIndex = html.indexOf('saveState(true);', html.indexOf('const initial = await initialResponse.json()'));
const bootstrapCursorIndex = html.indexOf('setCloudRevision(initial.revision)', html.indexOf('const initial = await initialResponse.json()'));
assert.ok(bootstrapSaveIndex >= 0 && bootstrapCursorIndex > bootstrapSaveIndex, 'bootstrap data must be saved before its revision cursor');
const pageApplyIndex = html.indexOf('applyCloudJournalPage(page.changes)');
const pageSaveIndex = html.indexOf('saveState(true);', pageApplyIndex);
const pageCursorIndex = html.indexOf('setCloudRevision(cursor)', pageApplyIndex);
assert.ok(pageApplyIndex >= 0 && pageSaveIndex > pageApplyIndex && pageCursorIndex > pageSaveIndex, 'each pulled page must be saved before advancing its revision cursor');
assert.match(html, /cloudDeltaMode = 'legacy'/, 'client must retain compatibility with databases without delta migrations');

const patchStart = html.indexOf('function expandCloudJournalPayload(payload)');
const patchEnd = html.indexOf('function applyCloudJournalPage(entries)', patchStart);
assert.ok(patchStart >= 0 && patchEnd > patchStart, 'journal patch helper must be available');
const patchSandbox = {
  ITEM_SYNC_FIELDS: ['title', 'category', 'status', 'duration', 'epCurrent', 'epTotal', 'ratingA', 'ratingB', 'commentA', 'commentB', 'poster', 'description', 'note'],
  state: {
    items: [{
      id: 'patch-card', title: 'Local newer title', status: 'planned', ratingA: 8,
      ratingB: null, poster: '', note: '', updatedAt: 30,
      _fieldUpdatedAt: { title: 30, status: 10, ratingA: 10, ratingB: 10, poster: 10, note: 10 },
    }],
  },
};
runInNewContext(
  html.slice(patchStart, patchEnd) + '\nthis.expandCloudJournalPayload = expandCloudJournalPayload;',
  patchSandbox,
);
const expandedPatch = patchSandbox.expandCloudJournalPayload({
  items: [{
    id: 'patch-card', ratingA: 9, updatedAt: 31,
    _fieldUpdatedAt: { title: 20, status: 20, ratingA: 31, ratingB: 20, poster: 20, note: 20 },
  }],
});
assert.equal(expandedPatch.items[0].title, 'Local newer title', 'omitted title must retain the local value');
assert.equal(expandedPatch.items[0]._fieldUpdatedAt.title, 30, 'omitted title timestamp must not be advanced by the sender full timestamp map');
assert.equal(expandedPatch.items[0].ratingA, 9, 'included field must be patched');
assert.equal(expandedPatch.items[0]._fieldUpdatedAt.ratingA, 31, 'included field timestamp must be applied');

const logicalClockStart = html.indexOf('function nextItemTimestamp(item)');
const logicalClockEnd = html.indexOf('function itemFieldTimestamp(item, field)', logicalClockStart);
assert.ok(logicalClockStart >= 0 && logicalClockEnd > logicalClockStart, 'logical item clock helper must exist');
const logicalClockSandbox = { Date: { now: () => 100 } };
runInNewContext(html.slice(logicalClockStart, logicalClockEnd) + '\nthis.nextItemTimestamp = nextItemTimestamp;', logicalClockSandbox);
assert.equal(logicalClockSandbox.nextItemTimestamp({ updatedAt: 500, _fieldUpdatedAt: { ratingA: 700 } }), 701, 'local item edits must advance beyond remote field timestamps even when the device clock is behind');
assert.equal(logicalClockSandbox.nextItemTimestamp({ updatedAt: 50, _fieldUpdatedAt: { ratingA: 60 } }), 101, 'logical item clock must still follow a newer local wall clock');

const start = html.indexOf('function itemFieldTimestamp(item, field)');
const end = html.indexOf('\n    let cloudPollTimer', start);
assert.ok(start >= 0 && end > start, 'field acknowledgement helpers must exist');

const sandbox = {
  ITEM_SYNC_FIELDS: ['title', 'status', 'ratingA', 'ratingB', 'poster', 'note'],
  CLOUD_POSTER_ACK_KEY: 'test-field-ack',
  cloudConfig: { room: 'room-a' },
  cloudRoomStoreId: () => 'room-a',
  cloudPosterAck: {
    'room-a': {
      legacy: 10,
      existing: { title: 10, status: 10, ratingA: 10, ratingB: 10, poster: 10, note: 10 },
    },
  },
  state: {
    items: [
      {
        id: 'legacy', title: 'Legacy', status: 'planned', ratingA: null, ratingB: null,
        poster: 'data:image/png;base64,OLD', note: '', updatedAt: 10,
        _fieldUpdatedAt: { title: 10, status: 10, ratingA: 10, ratingB: 10, poster: 10, note: 10 },
      },
      {
        id: 'existing', title: 'Existing', status: 'planned', ratingA: 8, ratingB: null,
        poster: 'data:image/png;base64,UNCHANGED', note: '', updatedAt: 11,
        _fieldUpdatedAt: { title: 10, status: 10, ratingA: 12, ratingB: 10, poster: 10, note: 10 },
      },
      {
        id: 'new', title: 'New card', status: 'planned', ratingA: null, ratingB: null,
        poster: 'data:image/png;base64,NEW', note: '', updatedAt: 20,
        _fieldUpdatedAt: { title: 20, status: 20, ratingA: 20, ratingB: 20, poster: 20, note: 20 },
      },
    ],
  },
  localStorage: {
    value: null,
    setItem(key, value) { this.value = { key, value }; },
  },
};
runInNewContext(
  html.slice(start, end) +
  '\nthis.buildCloudSnapshotItems = buildCloudSnapshotItems;' +
  '\nthis.acknowledgeCloudPosters = acknowledgeCloudPosters;',
  sandbox,
);

const delta = sandbox.buildCloudSnapshotItems();
assert.equal(delta.length, 3, 'legacy items must resend fields not covered by the old poster-only acknowledgement');
const legacy = delta.find(item => item.id === 'legacy');
assert.ok(legacy, 'legacy item must still send non-poster fields because old ack covered only poster');
assert.equal(legacy.title, 'Legacy', 'legacy item must resend its unacknowledged title');
assert.equal(Object.hasOwn(legacy, 'poster'), false, 'legacy acknowledged poster must not be resent');
const existing = delta.find(item => item.id === 'existing');
assert.deepEqual(Object.keys(existing).sort(), ['_fieldUpdatedAt', 'id', 'ratingA', 'updatedAt'].sort(),
  'only the changed rating field and synchronization metadata should be sent');
assert.equal(existing.ratingA, 8);
assert.equal(Object.hasOwn(existing, 'poster'), false, 'unchanged Base64 poster must be omitted');
const newItem = delta.find(item => item.id === 'new');
assert.equal(newItem.title, 'New card', 'new cards must send their content');
assert.equal(newItem.poster, 'data:image/png;base64,NEW', 'new cards must send their poster');

sandbox.acknowledgeCloudPosters([
  {
    id: 'existing', updatedAt: 12,
    _fieldUpdatedAt: { title: 10, status: 10, ratingA: 12, ratingB: 10, poster: 10, note: 10 },
  },
]);
assert.equal(sandbox.cloudPosterAck['room-a'].existing.ratingA, 12, 'server field timestamps must be acknowledged');
assert.ok(sandbox.localStorage.value, 'field acknowledgement must persist locally');

sandbox.cloudPosterAck['room-a'].legacy = {
  title: 10, status: 10, ratingA: 10, ratingB: 10, poster: 10, note: 10,
};
sandbox.cloudPosterAck['room-a'].new = {
  title: 20, status: 20, ratingA: 20, ratingB: 20, poster: 20, note: 20,
};
assert.equal(sandbox.buildCloudSnapshotItems().length, 0, 'fully acknowledged room items must be omitted');

const contextStart = html.indexOf('function isCurrentCloudContext(context)');
const contextEnd = html.indexOf('\n    function itemFieldTimestamp', contextStart);
assert.ok(contextStart >= 0 && contextEnd > contextStart, 'active room context guard must exist');
const contextSandbox = {
  cloudConfig: { enabled: true, url: 'https://project.supabase.co', room: 'room-a', roomToken: 'token-a' },
  cloudConfigEpoch: 4,
};
runInNewContext(
  html.slice(contextStart, contextEnd) + '\nthis.isCurrentCloudContext = isCurrentCloudContext;',
  contextSandbox,
);
const activeContext = {
  epoch: 4,
  url: 'https://project.supabase.co',
  room: 'room-a',
  roomToken: 'token-a',
};
assert.equal(contextSandbox.isCurrentCloudContext(activeContext), true);
contextSandbox.cloudConfigEpoch = 5;
assert.equal(contextSandbox.isCurrentCloudContext(activeContext), false, 'old room responses must be invalidated');
contextSandbox.cloudConfigEpoch = 4;
contextSandbox.cloudConfig.enabled = false;
assert.equal(contextSandbox.isCurrentCloudContext(activeContext), false, 'disconnected room responses must be ignored');

console.log('Cloud field-delta acknowledgement and room context contract: passed');
