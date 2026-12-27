// Offline checks for the evidence table. Never execute a client named in the manifest.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import v1 from '../../site/recipes/exchange.js';
import { cases } from '../recipe-archive-v2/cases.mjs';
import { decode, downgrade, encode, pack } from '../recipe-archive-v2/archive.mjs';

const file = name => new URL(name, import.meta.url);
const read = name => readFileSync(file(name), 'utf8');
const args = process.argv.slice(2);
assert(args.length === 0 || (args.length === 1 && args[0] === '--write'), 'Usage: node check.mjs [--write]');
const manifest = JSON.parse(read('manifest.json'));
assert.equal(manifest.format, 'fujikit.client-evidence.v1');
assert.match(manifest.checkedOn, /^\d{4}-\d{2}-\d{2}$/);

const suite = cases();
const hash = createHash('sha256');
let accepted = 0;
for (const vector of suite) {
  const bytes = Buffer.from(vector.raw ?? JSON.stringify(vector.document));
  hash.update(JSON.stringify([vector.id, vector.valid, bytes.length])).update(bytes);
  if (!vector.valid) {
    assert.throws(() => decode(bytes), vector.id);
    continue;
  }
  accepted++;
  const original = decode(bytes);
  // JSON.stringify normalizes -0 to 0. No field or text may disappear.
  assert.deepEqual(decode(encode(original)), JSON.parse(JSON.stringify(JSON.parse(bytes))), vector.id);
  const keys = Object.keys(original.extras).sort();
  if (keys.length) assert.throws(() => downgrade(original), /Would drop/, vector.id);
  else assert.deepEqual(downgrade(original).recipe, original.recipe);
  assert.deepEqual(downgrade(original, { allowLossy: true }).dropped, keys);
}
const observed = { accepted, rejected: suite.length - accepted, sha256: hash.digest('hex') };
assert.deepEqual(observed, manifest.archiveSuite, 'Suite changed. Rerun the external check before updating its evidence. ' + JSON.stringify(observed));

// Test the file boundary independently of the upstream app claims.
const sample = manifest.example;
const original = decode(read('../recipe-archive-v2/examples/white-priority.json'));
assert.deepEqual(suite.find(v => v.id === sample.case)?.document, original);
const { recipe, dropped } = downgrade(original, { allowLossy: true });
assert.deepEqual(dropped, sample.lost);
assert.equal(original.extras.mono_mg, 0);
assert.equal(original.extras.smooth_skin, 'Off');
assert.equal(v1.validate(JSON.stringify(recipe)).kind, 'recipe');
assert.equal(v1.validate(JSON.stringify([recipe])).kind, 'list');
assert.throws(() => v1.validate(encode(original)));
for (const key of ['white_balance', 'dynamic_range']) {
  assert.equal(original.extras[key], sample.effective[key]);
  assert.equal(recipe[key], sample.fallback[key]);
}
const edited = pack({ ...recipe, shadow: 0.5 }, original.extras);
assert.deepEqual(decode(encode(edited)), { ...original, recipe: { ...recipe, shadow: 0.5 } });
assert.throws(() => pack({ ...recipe, white_balance: 'Daylight' }, original.extras));
assert.throws(() => pack({ ...recipe, dynamic_range: 'DR400' }, original.extras));
const legacy = JSON.parse(read('../recipe-v1/vectors.json')).vectors;
const look = id => legacy.find(v => v.id === id).document;
assert.deepEqual(downgrade(pack(look('inactive-kelvin'))).recipe, look('inactive-kelvin'));
assert.equal(v1.validate(JSON.stringify(look('kelvin-no-note'))).kind, 'recipe');
assert.throws(() => pack(look('kelvin-no-note')));

const rows = [
  '<!-- evidence:start -->',
  '',
  `Checked ${manifest.checkedOn}. **Native v2 file support is unverified for every snapshot below.** The independent checks were run separately by FujiKit. Adoption and camera compatibility remain separate questions.`,
  '',
  '| Upstream snapshot | Recipe handling or relevant feature | Independent check | Limits |',
  '| --- | --- | --- | --- |',
];
const revision = /^[0-9a-f]{40}$/;
const descriptions = {
  'model-only': 'Swift model only',
  'single-or-list': 'Single recipe or list',
  'reader-writer': 'V1 reader and writer',
  unverified: 'V1 unverified',
};
const names = new Set();
for (const app of manifest.clients) {
  assert.match(app.repo, /^[\w.-]+\/[\w.-]+$/);
  assert.match(app.revision, revision);
  assert(!names.has(app.repo), 'Duplicate project');
  names.add(app.repo);
  assert.equal(app.v2, 'unverified', 'Review the native support statement before adding a verified v2 client.');
  assert(Object.hasOwn(descriptions, app.v1));
  assert(['isolated-model', 'simulated-session', 'archive-adapter', 'source-only'].includes(app.check));
  for (const field of [app.name, app.upstream, app.limit, ...(app.check === 'source-only' ? [] : [app.result])]) {
    assert.match(field, /^[^|\r\n]+$/);
  }
  const base = 'https://github.com/' + app.repo;
  const source = app.source ? `blob/${app.revision}/${app.source}`
    : app.release ? 'releases/tag/' + app.release : 'commit/' + app.revision;
  const ref = app.checkRevision ?? app.revision;
  assert.match(ref, revision);
  let check = 'Source review only.';
  if (app.check !== 'source-only') {
    check = `[${ref.slice(0, 7)}](${base}/tree/${ref}) · ${app.result}`;
    if (app.check === 'archive-adapter') check += ` All ${suite.length} cases passed (${accepted} valid, ${observed.rejected} rejected).`;
  }
  rows.push(`| [${app.name}](${base}/${source}) | **${descriptions[app.v1]}** · ${app.upstream} | ${check} | ${app.limit} |`);
}
assert(names.size > 0);
rows.push('', `**Example downgrade.** The sample changes from ${sample.effective.white_balance} and DR ${sample.effective.dynamic_range} to ${recipe.white_balance} and ${recipe.dynamic_range}. A v1 export drops ${dropped.length} fields — ${dropped.map(key => '\u0060' + key + '\u0060').join(', ')}. FujiKit refuses this conversion by default.`, '', '<!-- evidence:end -->');
const current = read('README.md');
const section = /<!-- evidence:start -->[\s\S]*?<!-- evidence:end -->/g;
assert.equal(current.match(section)?.length, 1, 'Expected one generated table');
const expected = current.replace(section, () => rows.join('\n'));
if (args[0] === '--write') writeFileSync(file('README.md'), expected);
else assert(current === expected, 'Stale evidence table. Run node conformance/clients/check.mjs --write and review.');
console.log(`${names.size} client records · ${suite.length} reference cases · v1/v2 preservation and refusal checks passed.`);
