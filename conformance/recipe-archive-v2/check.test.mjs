import assert from 'node:assert/strict';
import test from 'node:test';
import { check } from '../recipe-v1/runner.mjs';
import { cases } from './cases.mjs';
import { decode, downgrade, encode, pack } from './archive.mjs';

const suite = cases();
const base = suite[0].document;

test('all reference cases, including original bytes', () => {
  assert.equal(new Set(suite.map(v => v.id)).size, suite.length);
  for (const v of suite) {
    const input = v.raw ?? JSON.stringify(v.document);
    if (!v.valid) assert.throws(() => decode(input), v.id);
    else assert.deepEqual(decode(encode(decode(input))), JSON.parse(JSON.stringify(JSON.parse(input))), v.id);
  }
});

test('zero and Off count as real losses, mutation is validated', () => {
  const doc = pack(base.recipe, { mono_mg: 0, smooth_skin: 'Off' });
  assert.throws(() => downgrade(doc), /mono_mg/);
  assert.deepEqual(downgrade(doc, { allowLossy: true }).dropped, ['mono_mg', 'smooth_skin']);
  assert.deepEqual(downgrade(pack(base.recipe)).dropped, []);
  doc.extras.mono_mg = 19;
  assert.throws(() => encode(doc));
});

test('packing or downgrading cannot silently erase extras during serialization', () => {
  const hidden = Object.defineProperty({}, 'mono_wc', { value: 1 });
  for (const extras of [
    new Map([['mono_wc', 1]]), new Set(['mono_wc']), hidden,
    { mono_wc: undefined }, { mono_wc: () => 1 }, { [Symbol('mono_wc')]: 1 },
    { mono_wc: 1, toJSON() { return {}; } },
  ]) {
    assert.throws(() => pack(base.recipe, extras));
    assert.throws(() => downgrade({ ...base, extras }));
  }
  const extras = Object.assign(Object.create(null), { mono_wc: 0 });
  assert.deepEqual(pack(base.recipe, extras).extras, { mono_wc: 0 });
});

test('verify exported bytes and fields independently of adapter verdict', () => {
  const response = text => [process.execPath, '-e',
    "require('node:fs').readFileSync(0); process.stdout.write(" + JSON.stringify('archive\n' + text) + ")"];
  assert.match(check(suite[0], response(encode(pack(base.recipe))), decode), /changed .*extras/);
  assert.match(check(suite[0], response(suite.find(item => item.id === 'duplicate').raw), decode), /invalid export/);
});
