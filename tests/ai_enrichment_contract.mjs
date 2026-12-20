import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');

assert.match(
  html,
  /target_item_id:\s*typeof job\.target_item_id === 'string' \? job\.target_item_id : null/,
  'browser worker must pass target_item_id to the metadata prompt'
);
assert.match(
  html,
  /existing_data:\s*job\.existing_data && typeof job\.existing_data === 'object'/,
  'browser worker must pass existing_data to the metadata prompt'
);
assert.match(
  html,
  /existing_item:\s*job\.existing_data/,
  'metadata prompt must serialize existing card context'
);
assert.match(
  html,
  /target_item_id:\s*typeof job\.target_item_id === 'string'/,
  'metadata prompt must serialize the target item ID'
);
assert.match(
  html,
  /category: item\.category/,
  'existing card category must be passed to the model'
);
assert.match(
  html,
  /poster_type:\s*!item\.poster \? 'missing'/,
  'existing poster metadata must be passed without copying embedded image bytes'
);
assert.match(
  html,
  /state\.items\.unshift\(candidate\)/,
  'create mode must still create a new library item'
);
assert.match(
  html,
  /poster_present:\s*Boolean\(item\.poster\)/,
  'enrichment request must include poster presence'
);
assert.match(
  html,
  /mergeAiEnrichmentIntoItem\(existing, result\)/,
  'acceptance must merge into the live existing item'
);
assert.match(
  html,
  /if \(String\(updated\[field\] \|\| ''\)\.trim\(\)\) return/,
  'enrichment must not replace populated user fields'
);
assert.match(
  html,
  /if \(!updated\.poster && typeof result\.poster_url === 'string'/,
  'enrichment must not replace an existing poster'
);
assert.match(
  html,
  /const existing = state\.items\.find\(item => item\.id === job\.target_item_id\)/,
  'acceptance must resolve the latest live card, not a queued snapshot'
);

const scriptBodies = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)]
  .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());
assert.ok(scriptBodies.length > 0, 'expected inline JavaScript blocks');
console.log(`AI enrichment source contract: passed (${scriptBodies.length} inline blocks found)`);

assert.ok(!html.includes('function getSupabaseClient('), 'unused Supabase client wrapper must stay removed');
const helperStart = html.indexOf('function mergeAiEnrichmentIntoItem(');
const helperEnd = html.indexOf('async function acceptAiDraft(', helperStart);
assert.ok(helperStart >= 0 && helperEnd > helperStart, 'enrichment merge helper must exist');
const helperSource = html.slice(helperStart, helperEnd);
const sandbox = {
  cleanText: (value, limit) => String(value || '').trim().slice(0, limit),
  safePoster: value => String(value).startsWith('https://') ? String(value) : '',
};
runInNewContext(helperSource + '\\nthis.mergeAiEnrichmentIntoItem = mergeAiEnrichmentIntoItem;', sandbox);

const concurrentEdit = {
  id: 'existing-1',
  title: 'User title',
  category: 'movie',
  description: 'Description edited by user while model was running',
  duration: '',
  poster: 'data:image/png;base64,LOCAL_POSTER',
  note: 'My personal note',
  updatedAt: 10,
  _fieldUpdatedAt: { description: 10 },
};
const merged = sandbox.mergeAiEnrichmentIntoItem(concurrentEdit, {
  title: 'Model title must be ignored',
  category: 'series',
  description: 'Model description must be ignored',
  duration: '124 мин',
  poster_url: 'https://example.com/poster.jpg',
  release_year: 2020,
}, 20);
assert.equal(merged.item.title, 'User title');
assert.equal(merged.item.category, 'movie');
assert.equal(merged.item.description, concurrentEdit.description);
assert.equal(merged.item.duration, '124 мин');
assert.equal(merged.item.poster, concurrentEdit.poster);
assert.equal(merged.item.note, 'My personal note');
assert.deepEqual([...merged.changedFields], ['duration']);

const emptyCard = {
  id: 'existing-2', title: 'Existing', category: 'movie',
  description: '', duration: '', poster: '', note: '',
  updatedAt: 1, _fieldUpdatedAt: {},
};
const filled = sandbox.mergeAiEnrichmentIntoItem(emptyCard, {
  description: 'New description',
  duration: '90 мин',
  poster_url: 'https://example.com/cover.jpg',
  release_year: 2019,
}, 30);
assert.equal(filled.item.description, 'New description');
assert.equal(filled.item.duration, '90 мин');
assert.equal(filled.item.poster, 'https://example.com/cover.jpg');
assert.equal(filled.item.note, 'Год выпуска: 2019');
assert.equal(filled.changedFields.length, 4);
console.log('AI enrichment merge behavior: passed');

