// Node or a bundler with CommonJS support. Reuse the exact v1 wire parser.
import exchange from '../../site/recipes/exchange.js';

export const format = exchange.archiveFormat;

export function decode(input) {
  const text = typeof input === 'string' ? input :
    new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(input);
  return exchange.parseArchive(text);
}

// Validate the in-memory shape before JSON.stringify can discard an extra,
// coerce a Map into {}, or call a custom toJSON that hides a lossy downgrade.
function checkRecord(record, root = false) {
  if (!record || typeof record !== 'object' ||
      ![Object.prototype, null].includes(Object.getPrototypeOf(record))) {
    throw Error('Expected a plain archive object.');
  }
  for (const key of Reflect.ownKeys(record)) {
    const field = Object.getOwnPropertyDescriptor(record, key);
    if (typeof key !== 'string' || !field.enumerable || !Object.hasOwn(field, 'value')) {
      throw Error('Expected enumerable archive data fields.');
    }
    const value = field.value;
    if (root && (key === 'recipe' || key === 'extras')) checkRecord(value);
    else if (typeof value !== 'string' && !Number.isFinite(value)) {
      throw Error('Expected text or a finite number. Omit unset fields explicitly.');
    }
  }
}

export function encode(doc) {
  checkRecord(doc, true);
  const text = JSON.stringify(doc);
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
