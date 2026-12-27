// Build an offline kit from an allowlist. No checkout metadata, fixtures or user photos.
import { execFileSync } from 'node:child_process'
import { mkdtemp, copyFile, readFile, writeFile, readdir, rm, mkdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createHash } from 'node:crypto'
const out = resolve(process.argv[2] ?? 'dist/FujiKit-Web.zip')
const dir = await mkdtemp(join(tmpdir(), 'fujikit-web-'))
const root = join(dir, 'FujiKit-Web')
const npm = process.env.npm_execpath
if (!npm) throw Error('Run npm run kit')
try {
  await mkdir(join(root, 'dist'), { recursive: true })
  await writeFile(
    join(root, 'package.json'),
    JSON.stringify({ name: 'fujikit-web-starter', private: true, type: 'module' }, null, 2) + '\n'
  )
  for (const name of ['starter.mjs', 'README.md', 'LICENSE', 'THIRD_PARTY_NOTICES.md'])
    await copyFile(name, join(root, name))
  const modules = (await readdir('src')).filter((n) => n.endsWith('.ts')).map((n) => n.slice(0, -3))
  for (const name of modules.flatMap((n) => [n + '.js', n + '.d.ts']))
    await copyFile('dist/' + name, join(root, 'dist', name))
  await copyFile('dist/FujiKit-Lab.html', join(root, 'FujiKit-Lab.html'))
  const packed = JSON.parse(
    execFileSync(process.execPath, [npm, 'pack', '--ignore-scripts', '--json', '--pack-destination', root], {
      encoding: 'utf8',
    })
  )[0]
  for (const { path } of packed.files) {
    if (
      !/^(?:dist\/[a-z-]+\.(?:js|d\.ts)|dist\/FujiKit-Lab\.html|demo\/(?:lab\.(?:js|css)|index\.html)|LICENSE|THIRD_PARTY_NOTICES\.md|README\.md|package\.json)$/.test(
        path
      )
    ) {
      throw Error('Unexpected package member: ' + path)
    }
  }
  const names = (await readdir(root, { recursive: true })).filter((n) => n !== 'dist').sort()
  const hashes = []
  for (const name of names)
    hashes.push(
      createHash('sha256')
        .update(await readFile(join(root, name)))
        .digest('hex') +
        '  ' +
        name
    )
  await writeFile(join(root, 'SHA256SUMS'), hashes.join('\n') + '\n')
  execFileSync(process.execPath, ['starter.mjs'], { cwd: root, stdio: 'inherit' })
  execFileSync('zip', ['-q', '-X', '-r', join(dir, 'kit.zip'), 'FujiKit-Web'], { cwd: dir })
  await copyFile(join(dir, 'kit.zip'), out)
  console.log('Kit ready', out)
} finally {
  await rm(dir, { force: true, recursive: true })
}
