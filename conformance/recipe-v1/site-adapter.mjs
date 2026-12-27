// Reference adapter for the same local validator and download used by the web editor.
import { readFileSync } from 'node:fs';
import exchange from '../../site/recipes/exchange.js';

const bytes = readFileSync(0);
let text, result;
try {
  text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
  result = exchange.validate(text);
} catch {
  process.stdout.write('reject\n');
}
if (result) {
  process.stdout.write(result.kind + '\n');
  process.stdout.write(new Uint8Array(await exchange.download(text).arrayBuffer()));
}
