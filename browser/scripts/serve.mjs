import { createServer } from 'node:http'
import { readFileSync } from 'node:fs'
const html = readFileSync(new URL('../dist/FujiKit-Lab.html', import.meta.url))
const server = createServer((req, res) => {
  if (req.method !== 'GET' || req.url !== '/') return res.writeHead(404).end()
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' })
  res.end(html)
})
server.listen(0, '127.0.0.1', () => console.log('Open http://127.0.0.1:' + server.address().port + '/'))
