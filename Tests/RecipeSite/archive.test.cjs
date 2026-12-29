'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const path = require('node:path');
const site = path.resolve(process.env.FUJIKIT_SITE_DIR || path.join(__dirname, '../../site'));
const tool = require(path.join(site, 'recipes/exchange.js'));
const v1 = require('../../conformance/recipe-v1/vectors.json').vectors;
const sample = require('../../conformance/recipe-archive-v2/examples/white-priority.json');

test('file inspector preserves v1 types and accepts v2 only through the archive path', async () => {
  for (const vector of v1) {
    const text = vector.raw ?? JSON.stringify(vector.document);
    if (vector.valid) {
      assert.equal(tool.inspect(text).kind, vector.kind, vector.id);
      assert.throws(() => tool.download(text, { archive: true }), vector.id);
    } else assert.throws(() => tool.inspect(text), vector.id);
  }
  const { cases } = await import('../../conformance/recipe-archive-v2/cases.mjs');
  for (const vector of cases()) {
    const text = vector.raw ?? JSON.stringify(vector.document);
    if (vector.valid) {
      const result = tool.inspect(text);
      assert.equal(result.kind, 'archive', vector.id);
      assert.deepEqual(result.doc, JSON.parse(text), vector.id);
      assert.equal(await tool.download(text, { archive: true }).text(), text, vector.id);
      assert.throws(() => tool.validate(text), vector.id);
      assert.throws(() => tool.download(text), vector.id);
    } else if (vector.id === 'v1') {
      assert.equal(tool.inspect(text).kind, 'recipe');
    } else assert.throws(() => tool.inspect(text), vector.id);
  }
});

test('archive wire bytes, dormant settings and long names survive review', async () => {
  const recipe = { ...sample.recipe, name: '氷 '.repeat(60), kelvin: 5600 };
  const text = JSON.stringify({ ...sample, recipe }, null, 2).replaceAll('\n', '\r\n');
  assert.deepEqual(tool.inspect(text).doc.recipe, recipe);
  assert.equal(await tool.download(text, { archive: true }).text(), text);
});
