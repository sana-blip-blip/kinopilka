import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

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
