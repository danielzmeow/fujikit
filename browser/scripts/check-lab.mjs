// Run against the self-contained distribution, in an isolated local Chromium profile.
import { pathToFileURL } from 'node:url'
import { setTimeout as delay } from 'node:timers/promises'
import { join } from 'node:path'
import { checkHandoff } from './check-handoff.mjs'
import { chromium } from 'playwright-core'
import { build } from 'esbuild'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { parseArchive, parseBackup } from '../dist/index.js'
const browser = await chromium.launch(
  process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: 'chrome' }
)
try {
  const page = await browser.newPage({ viewport: { width: 1220, height: 990 } })
  await page.context().setOffline(true)
  page.setDefaultTimeout(10000)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  page.on('console', (msg) => {
    if (msg.type() === 'error') errors.push(msg.text())
  })
  page.on('request', (req) => {
    if (!req.url().startsWith('file:')) errors.push(req.url())
  })
  const site = process.env.FUJIKIT_SITE_DIR
  const lab = site ? pathToFileURL(join(site, 'lab/index.html')) : new URL('../dist/FujiKit-Lab.html', import.meta.url)
  assert.ok((await readFile(lab, 'utf8')).includes('Recipe workbench'))
  await page.goto(lab.href)
  await page.locator('.slot').first().waitFor()
  assert.equal(await page.locator('.slot').count(), 7)
  await page.locator('.slot').nth(1).click()
  assert.equal(await page.locator('#name').textContent(), 'Classic Chrome')
  const screenshot = async (suffix) => {
    if (process.env.SHOT)
      await page.screenshot({ path: process.env.SHOT + '-' + suffix + '.png', fullPage: true })
  }

  assert.equal(await page.locator('#preview').evaluate((img) => img.naturalWidth), 520)
  await page.keyboard.press('ArrowRight')
  assert.equal(await page.locator('#name').textContent(), 'Acros')
  await page.keyboard.press('ArrowLeft')
  await page.click('#compare')
  assert.equal(await page.locator('#wipe').isVisible(), false)
  await page.click('#compare')
  await page.locator('#wipe').press('End')
  assert.equal(await page.locator('#wipe').inputValue(), '100')
  await page.locator('#wipe').press('Home')
  await page.locator('#wipe').press('PageUp')
  await page.locator('#wipe').press('PageUp')
  await page.locator('#wipe').press('PageUp')
  await page.locator('#wipe').press('PageUp')
  await screenshot('recipe')
  await page.click('[data-view=usb]')
  for (const [fault, result] of [
    ['normal', 'verified and restored'],
    ['cursor', 'did not select'],
    ['refused', 'refused'],
    ['dropped', 'mismatch'],
    ['disconnect', 'disconnect'],
    ['firmware', 'firmware'],
  ]) {
    await page.selectOption('#fault', fault)
    await page.click('#test')
    await page.waitForFunction((s) => document.querySelector('#report').textContent.includes(s), result)
    assert.equal(await page.locator('#report').getAttribute('class'), fault === 'normal' ? 'good' : 'bad')
  }
  await page.click('[data-view=batch]')
  await page.click('#run')
  await page.locator('#results.good').waitFor()
  assert.match(await page.locator('#results').textContent(), /6 simulated/)
  await page.click('[data-view=usb]')
  await page.selectOption('#fault', 'normal')
  await page.click('#test')
  await page.locator('#report.good').waitFor()
  await screenshot('desktop')
  const downloads = []
  async function download(selector, expectedName) {
    // Chromium drops rapid bursts of scripted downloads. Pace the fixture
    // loop, keeping each second well below the browser's burst limit.
    if (downloads.length >= 7) {
      const wait = downloads.shift() + 1100 - performance.now()
      if (wait > 0) await delay(wait)
    }
    const [event] = await Promise.all([page.waitForEvent('download'), page.click(selector)])
    downloads.push(performance.now())
    if (expectedName) assert.equal(event.suggestedFilename(), expectedName)
    return readFile(await event.path())
  }
  await page.click('[data-view=recipe]')
  const recipe = await download('#export')
  assert.equal(parseArchive(recipe).recipe.film_sim, 'Classic Chrome')
  const original = await download('#backup')
  assert.equal(parseBackup(original).slots.length, 7)
  const cli = await download('#cli')
  const pack = await readFile('../examples/recipes/classic-chrome-day.json')
  await page.setInputFiles('#json', { name: 'looks.json', mimeType: 'application/json', buffer: pack })
  await page.waitForFunction(() => document.querySelectorAll('.slot').length === 3)
  await page.locator('.slot').nth(1).click()
  assert.deepEqual(parseArchive(await download('#export')).recipe, JSON.parse(pack)[1])
  const longName = { ...JSON.parse(pack)[0], name: 'Lumière d’été at the harbour in Amsterdam' }
  await page.setInputFiles('#json', {
    name: 'summer.json',
    mimeType: 'application/json',
    buffer: Buffer.from(JSON.stringify(longName)),
  })
  await page.waitForFunction(() => document.querySelector('#name').textContent.includes('Lumière'))
  assert.equal(parseArchive(await download('#export')).recipe.name, longName.name)
  assert.equal(parseBackup(await download('#backup')).slots[0].name, 'Look 1')
  assert.match(await page.innerText('#review'), /full name/)
  for (const [name, bytes, count] of [
    ['archive.json', recipe, 1],
    ['cli.json', cli, 7],
    ['single.json', Buffer.from(JSON.stringify(JSON.parse(pack)[0])), 1],
    ['original.json', original, 7],
  ]) {
    await page.setInputFiles('#json', { name, mimeType: 'application/json', buffer: bytes })
    await page.waitForFunction((n) => document.getElementById('status').textContent === n, name)
    assert.equal(await page.locator('.slot').count(), count)
  }
  await page.setInputFiles('#json', {
    name: 'bad.json',
    mimeType: 'application/json',
    buffer: Buffer.from('{}'),
  })
  await page.locator('#message.bad').waitFor()
  assert.equal(await page.locator('.slot').count(), 7)
  await page.goto(lab.href + '#simulator')
  await page.locator('#test').waitFor()
  assert.ok(await page.locator('#snippet').isVisible())
  await page.click('#reset')
  await page.setViewportSize({ width: 375, height: 812 })
  await page.locator('.slot').nth(2).click()
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 375)
  await screenshot('phone')
  await page.click('[data-view=usb]')
  await page.click('#test')
  await page.locator('#report.good').waitFor()
  await page.click('[data-view=batch]')
  await page.click('#run')
  await page.locator('#results.good').waitFor()
  await screenshot('mobile')
  // Separate bundle = separate simulated-device registry. The lab exercises
  // all physical-path guards and captures writes into an in-memory directory.
  // No navigator USB provider or real filesystem picker reaches code under test.
  const stub = await build({
    stdin: {
      resolveDir: process.cwd(),
      contents: `
      import {SimulatedCamera, simulatedUSB} from './dist/simulator.js'
      const body = new SimulatedCamera()
      window.commands = body.commands
      Object.defineProperty(navigator, 'usb', {value:simulatedUSB(body)})
      window.files = []
      window.showDirectoryPicker = async () => ({
        getDirectoryHandle:async name=>({
          name,
          getFileHandle:async file=>({
            createWritable:async()=>({
              write:async bytes=>window.files.push([file,bytes.length]),
              close:async()=>{}
            })
          })
        })
      })
    `,
    },
    bundle: true,
    write: false,
    platform: 'browser',
    target: 'es2022',
  })
  await page.addScriptTag({ content: stub.outputFiles[0].text })
  await page.click('#connect')
  await page.waitForFunction(() => document.getElementById('mode').textContent.includes('Physical'))
  const initialBank = await download('#backup-mobile', 'fuji-slots.json')
  assert.equal(parseBackup(initialBank).slots.length, 7)
  await page.setInputFiles('#json', { name: 'custom.json', mimeType: 'application/json', buffer: pack })
  await page.locator('#camera-file-mobile').waitFor()
  assert.match(await page.innerText('#backup-mobile'), /imported slots/i)
  assert.equal(parseBackup(await download('#backup-mobile', 'imported-fuji-slots.json')).slots.length, 3)
  assert.deepEqual(await download('#camera-file-mobile', 'camera-fuji-slots.json'), initialBank)
  await page.click('[data-view=batch]')
  await page.setInputFiles('#raw', {
    name: 'bad.RAF',
    mimeType: 'application/octet-stream',
    buffer: Buffer.alloc(60),
  })
  await page.click('#run')
  await page.locator('#results.bad').waitFor()
  assert.equal(await page.evaluate(() => window.commands.includes('900c')), false)
  if (process.env.FUJIKIT_RAF) {
    await page.setInputFiles('#raw', process.env.FUJIKIT_RAF)
    await page.click('#run')
    await page.locator('#results.good').waitFor({ timeout: 30000 })
    const files = await page.evaluate(() => window.files)
    assert.equal(files.length, 3)
    assert.ok(files.slice(0, 2).every(([file, n]) => file.endsWith('.jpg') && n === 137))
    assert.equal(files[2][0], 'results.json')
    assert.equal(await page.evaluate(() => window.commands.filter((c) => c === '900d').length), 1)
    console.log('Local RAF exercised two looks on a USB double. Two gray placeholders and receipt in memory.')
  }
  await page.click('#connect')
  assert.deepEqual(await download('#camera-file-mobile', 'camera-fuji-slots.json'), initialBank)
  await page.setViewportSize({ width: 1220, height: 990 })
  assert.deepEqual(await download('#camera-file'), initialBank)
  await page.click('#reset')
  await page.locator('#camera-file').waitFor({state: 'hidden'})
  assert.equal(parseBackup(await download('#backup')).slots.length, 7)
  assert.equal(
    await page.evaluate(() => window.commands.some((c) => c.startsWith('set d18d') || c === '100b')),
    false
  )
  await checkHandoff(page, download, site)
  assert.deepEqual(errors, [])
  console.log(
    'Chrome lab passed. Two viewports, six scenarios, batch, local downloads and imports, no network.'
  )
} finally {
  await browser.close()
}
