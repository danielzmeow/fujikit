import { decode, encode } from './archive.mjs';

const chunks = [];
let size = 0;
for await (const chunk of process.stdin) {
  size += chunk.length;
  if (size <= 1048576) chunks.push(chunk);
}
try {
  if (size > 1048576) throw Error('Oversized');
  process.stdout.write('archive\n' + encode(decode(Buffer.concat(chunks))));
} catch {
  console.log('reject');
}
