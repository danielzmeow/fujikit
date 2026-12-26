// Node or a bundler with CommonJS support. Reuse the exact v1 wire parser.
import exchange from '../../site/recipes/exchange.js';

export const format = 'fujikit.recipe-archive.v2';
const effects = ['Off', 'Weak', 'Strong'];
const mono = value => Number.isInteger(value) && Math.abs(value) <= 18;
const checks = {
  white_balance: (v, r) => r.white_balance === 'Auto' && ['Auto White Priority', 'Underwater'].includes(v),
  dynamic_range: (v, r) => r.dynamic_range === 'DR100' && v === 'Auto',
  smooth_skin: v => effects.includes(v),
  d_range_priority: v => v === 'Auto' || effects.includes(v),
  mono_wc: mono, mono_mg: mono,
};

export function decode(input) {
  const text = typeof input === 'string' ? input :
    new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(input);
  const doc = exchange.parse(text);
  if (doc?.format !== format || Object.keys(doc).length !== 3 ||
      typeof doc.recipe?.why !== 'string' || !doc.extras ||
      typeof doc.extras !== 'object' || Array.isArray(doc.extras) ||
      exchange.validate(JSON.stringify(doc.recipe)).kind !== 'recipe') {
    throw Error('Expected a complete Recipe Archive v2.');
  }
  for (const [key, value] of Object.entries(doc.extras)) {
    if (!Object.hasOwn(checks, key) || !checks[key](value, doc.recipe)) throw Error('Invalid archive extra or fallback.');
  }
  return doc;
}

export function encode(doc) {
  const text = JSON.stringify(doc, (_, value) => {
    if (value === undefined) throw Error('Omit unset fields explicitly.');
    return value;
  });
  decode(text);
  return text;
}

export function pack(recipe, extras = {}) {
  return decode(encode({ format, recipe, extras }));
}

export function downgrade(doc, { allowLossy = false } = {}) {
  const { recipe, extras } = decode(encode(doc));
  const dropped = Object.keys(extras).sort();
  if (dropped.length && allowLossy !== true) throw Error('Would drop ' + dropped.join(', '));
  return { recipe, dropped };
}
