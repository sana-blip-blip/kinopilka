import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)]
  .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());

if (!scripts.length) throw new Error('No inline JavaScript blocks found');

const directory = mkdtempSync(join(tmpdir(), 'kinopolka-js-'));
try {
  let checked = 0;
  for (let index = 0; index < scripts.length; index += 1) {
    const [, attributes, body] = scripts[index];
    if (/\btype\s*=\s*["']application\/(?:json|ld\+json)["']/i.test(attributes)) continue;
    const path = join(directory, 'inline-' + (index + 1) + '.js');
    writeFileSync(path, body, 'utf8');
    const result = spawnSync('node', ['--check', path], { encoding: 'utf8' });
    if (result.status !== 0) {
      process.stderr.write('Syntax error in inline script #' + (index + 1) + '\n');
      process.stderr.write(result.stderr || result.stdout);
      process.exitCode = result.status || 1;
      break;
    }
    checked += 1;
  }
  if (!process.exitCode) console.log('JavaScript syntax: passed (' + checked + ' inline blocks checked)');
} finally {
  rmSync(directory, { recursive: true, force: true });
}
