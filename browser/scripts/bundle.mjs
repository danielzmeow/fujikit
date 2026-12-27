import { build } from 'esbuild'
import { frames } from '../demo/frames.js'
import { readFile, writeFile } from 'node:fs/promises'
const source = (path) => readFile(path, 'utf8')
const result = await build({
  entryPoints: ['demo/lab.js'],
  bundle: true,
  write: false,
  minify: true,
  plugins: [
    {
      name: 'offline-reference',
      setup(b) {
        b.onLoad({ filter: /frames\.js$/ }, async () => {
          const urls = await Promise.all(
            frames.map(
              async (p) => 'data:image/jpeg;base64,' + (await readFile('demo/' + p)).toString('base64')
            )
          )
          return { contents: 'export const frames = ' + JSON.stringify(urls) }
        })
      },
    },
  ],
  platform: 'browser',
  target: 'es2022',
})
const css = await source('demo/lab.css')
const html = (await source('demo/index.html'))
  .replace('<link rel="stylesheet" href="lab.css">', () => '<style>' + css + '</style>')
  .replace(
    '<script type="module" src="lab.js"></script>',
    () => '<script>' + result.outputFiles[0].text + '</script>'
  )
const licenses = (await source('LICENSE')) + '\n' + (await source('THIRD_PARTY_NOTICES.md'))
await writeFile('dist/FujiKit-Lab.html', html + '\n<!--\n' + licenses.replaceAll('--', '—') + '\n-->\n')
