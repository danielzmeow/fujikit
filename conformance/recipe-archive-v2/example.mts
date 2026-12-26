import { readFileSync } from 'node:fs';
import { decode, encode, pack, type Archive } from './archive.mjs';

const original = decode(readFileSync(new URL('examples/white-priority.json', import.meta.url)));
const edited: Archive = pack({ ...original.recipe, shadow: 0.5 }, original.extras);
console.log(edited.extras.white_balance ?? edited.recipe.white_balance);
console.log(encode(edited));
