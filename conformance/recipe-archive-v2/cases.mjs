import { readFileSync } from 'node:fs';

export function cases() {
  const base = JSON.parse(readFileSync(new URL('./examples/white-priority.json', import.meta.url)));
  const suite = [];
  function add(id, document, valid = false) {
    suite.push({ id, document, valid, kind: 'archive' });
  }
  function raw(id, text, valid = false) {
    suite.push({ id, raw: text, valid, kind: 'archive' });
  }
  const extra = extras => ({ ...base, extras });
  const recipe = changes => ({ ...base, recipe: { ...base.recipe, ...changes } });
  add('all-extras', base, true);
  add('absent', extra({}), true);
  add('underwater', extra({ white_balance: 'Underwater' }), true);
  add('inactive-dials', extra({ mono_wc: -18, mono_mg: 18, d_range_priority: 'Auto' }), true);
  add('explicit-zero', extra({ mono_wc: 0, smooth_skin: 'Off', d_range_priority: 'Off' }), true);
  add('strong', extra({ smooth_skin: 'Strong', d_range_priority: 'Strong' }), true);
  add('acros', recipe({ film_sim: 'Acros+R', why: '', shadow: 3.5 }), true);
  add('unicode', recipe({ name: '氷: "A" 🌞', why: 'e\u0301, 😀 {3e6} \\\\:' }), true);
  add('kelvin', { ...recipe({ white_balance: 'Kelvin', kelvin: 2510, dynamic_range: 'DR400' }), extras: {} }, true);
  add('v1', base.recipe);
  add('missing-extras', { ...base, extras: undefined });
  add('missing-format', { ...base, format: undefined });
  add('other-format', { ...base, format: base.format + '.1' });
  add('unknown-root', { ...base, source: 'unknown' });
  add('missing-why', recipe({ why: undefined }));
  add('wrong-why', recipe({ why: null }));
  add('wrong-carrier', { ...base, recipe: [base.recipe] });
  add('wb-conflict', recipe({ white_balance: 'Daylight' }));
  add('dr-conflict', recipe({ dynamic_range: 'DR200' }));
  add('unknown-recipe-key', recipe({ smooth_skin: 'Off' }));
  add('bad-adjustment', recipe({ color: 5 }));
  add('invalid-kelvin', { ...recipe({ white_balance: 'Kelvin', kelvin: 0 }), extras: {} });
  add('bad-step', recipe({ kelvin: 2501 }));
  add('bad-tone', recipe({ shadow: 0.25 }));
  add('wrong-film', recipe({ film_sim: 'Acros+Blue' }));
  add('empty-array', extra([]));
  add('null-extras', extra(null));
  add('unknown-extra', extra({ later: true }));
  add('prototype', extra({ constructor: 1 }));
  add('unknown-priority', extra({ d_range_priority: 'Medium' }));
  add('bad-skin', extra({ smooth_skin: 'Auto' }));
  add('redundant-wb', extra({ white_balance: 'Auto' }));
  add('redundant-dr', extra({ dynamic_range: 'DR100' }));
  add('null-dial', extra({ mono_mg: null }));
  add('bool-dial', extra({ mono_wc: false }));
  add('over-dial', extra({ mono_wc: 19 }));
  add('under-dial', extra({ mono_mg: -19 }));
  add('half-dial', extra({ mono_wc: 1.5 }));
  const text = JSON.stringify(base);
  raw('duplicate', text.replace('"extras":', '"extras":{},"extras":'));
  raw('escaped-duplicate', text.replace('"mono_mg":', '"mono_\\u006dg":0,"mono_mg":'));
  raw('nested-duplicate', text.replace('"why":', '"why":"hidden","why":'));
  raw('precision', text.replace('-0.5', '-0.50000000000000001'));
  raw('exponent', text.replace('-0.5', '-5e-1'));
  raw('decimal', text.replace('-0.5', '-0.50000').replace(':-4', ':-4.0'), true);
  raw('long-decimal', text.replace(':-4', ':0.' + '0'.repeat(256)), true);
  raw('dangling-dot', text.replace(':-4', ':0.'));
  raw('multiple-dots', text.replace(':-4', ':0.0.0'));
  const minus = text.replace('"mono_mg":0', '"mono_mg":-0');
  raw('negative-zero-at-limit', minus.replace('Window', 'Window' + 'x'.repeat(1048576 - Buffer.byteLength(minus))), true);
  raw('trailing-comma', text.slice(0, -1) + ',}');
  raw('bom', '\uFEFF' + text);
  raw('surrogate', text.replace('Window', '\\udfff'));
  raw('bad-utf8', Buffer.concat([Buffer.from(text.split('Window')[0]), Buffer.from([255]), Buffer.from(text.split('Window')[1])]));
  const limit = text + ' '.repeat(1048576 - Buffer.byteLength(text));
  raw('byte-limit', limit, true);
  raw('over-limit', limit + ' ');
  return suite;
}
