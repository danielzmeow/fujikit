import { fileURLToPath } from 'node:url';
import { check } from '../recipe-v1/runner.mjs';
import { cases } from './cases.mjs';
import { decode } from './archive.mjs';

const [mode, ...args] = process.argv.slice(2);
if (mode === '--reference' && !args.length) {
  args.push(process.execPath, fileURLToPath(new URL('adapter.mjs', import.meta.url)));
} else if (mode !== '--' || !args[0]) {
  console.error('Usage: node conformance/recipe-archive-v2/check.mjs --reference | -- PROGRAM [ARG ...]');
  process.exit(mode === '--help' ? 0 : 2);
}
const suite = cases();
let failures = 0;
for (const item of suite) {
  try {
    const problem = check(item, args, decode);
    if (problem) { console.error('FAIL', item.id, problem); failures++; }
  } catch (error) {
    console.error('ERROR', item.id, error.message);
    process.exit(2);
  }
}
console.log('Recipe Archive v2 — ' + (suite.length - failures) + '/' + suite.length + ' passed (interchange only).');
if (failures) process.exitCode = 1;
