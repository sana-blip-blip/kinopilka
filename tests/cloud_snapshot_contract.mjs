import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
assert.match(html, /items: buildCloudSnapshotItems\(\)/, 'cloud sync must build poster-aware snapshots');
assert.match(html, /function isCurrentCloudContext\(context\)/, 'sync responses must be scoped to the active room');
assert.match(html, /if \(!isCurrentCloudContext\(syncContext\)\) return;/, 'stale sync responses must not merge into a different room');
assert.match(html, /cloudConfigEpoch \+= 1;/, 'room changes must invalidate in-flight requests');

const start = html.indexOf('function posterFieldTimestamp(item)');
const end = html.indexOf('\n    let cloudPollTimer', start);
assert.ok(start >= 0 && end > start, 'poster acknowledgement helpers must exist');

const sandbox = {
  CLOUD_POSTER_ACK_KEY: 'test-poster-ack',
  cloudConfig: { room: 'room-a' },
  cloudPosterAck: { 'room-a': { existing: 10 } },
  state: {
    items: [
      {
        id: 'existing',
        poster: 'data:image/png;base64,OLD',
        updatedAt: 10,
        _fieldUpdatedAt: { poster: 10 },
      },
      {
        id: 'changed',
        poster: 'data:image/png;base64,NEW',
        updatedAt: 11,
        _fieldUpdatedAt: { poster: 11 },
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

const snapshotItems = sandbox.buildCloudSnapshotItems();
assert.equal(Object.hasOwn(snapshotItems[0], 'poster'), false, 'acknowledged poster must be omitted');
assert.equal(snapshotItems[1].poster, 'data:image/png;base64,NEW', 'changed poster must be included');
assert.equal(sandbox.state.items[0].poster, 'data:image/png;base64,OLD', 'snapshot building must not mutate local state');

sandbox.acknowledgeCloudPosters([
  { id: 'existing', updatedAt: 12, _fieldUpdatedAt: { poster: 12 }, poster: 'https://example.com/poster.jpg' },
]);
assert.equal(sandbox.cloudPosterAck['room-a'].existing, 12, 'server poster timestamp must be acknowledged');
assert.ok(sandbox.localStorage.value, 'poster acknowledgement must persist locally');

const contextStart = html.indexOf('function isCurrentCloudContext(context)');
const contextEnd = html.indexOf('\n    function posterFieldTimestamp', contextStart);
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

console.log('Cloud poster acknowledgement and room context contract: passed');
