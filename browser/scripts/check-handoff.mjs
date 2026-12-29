// Run the actual exported Lab files through the editor in local Chromium.
import assert from 'node:assert/strict'
import { cp, mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { parseArchive } from '../dist/index.js'

export async function checkHandoff(page, download, site) {
  const exports = []
  await page.click('[data-view=recipe]')
  for (let i = 0; i < 7; i++) {
    await page.locator('.slot').nth(i).click()
    const bytes = await download('#export', 'C' + (i + 1) + '.recipe.json')
    assert.equal(parseArchive(bytes).recipe.name, await page.innerText('#name'))
    exports.push(bytes)
  }

  // In a checkout, the reviewed photos live in browser/demo/film. Use the
  // actual staged paths instead whenever a Pages directory was supplied.
  const directory = site || (await mkdtemp(join(tmpdir(), 'fuji-editor-')))
  try {
    if (!site) {
      await cp('../site/recipes', join(directory, 'recipes'), { recursive: true })
      await cp('demo/film', join(directory, 'looks'), { recursive: true })
    }
    await page.goto(pathToFileURL(join(directory, 'recipes', 'index.html')).href)
    await page.click('#check')
    const open = async (buffer) => {
      await page.setInputFiles('#file', { name: 'look.json', mimeType: 'application/json', buffer })
      await page.waitForFunction(() => document.getElementById('status').textContent.length > 0)
    }
    for (const bytes of exports) {
      await open(bytes)
      assert.match(await page.innerText('#status'), /Archive v2/)
      assert.equal(await page.locator('#contents li').count(), Object.keys(parseArchive(bytes).extras).length)
      assert.deepEqual(await download('#download', 'fujikit-archive-v2.json'), bytes)
    }

    const fixture = await readFile('../conformance/recipe-archive-v2/examples/white-priority.json', 'utf8')
    const windows = Buffer.from(fixture.replace(/\r?\n/g, '\r\n'))
    await open(windows)
    assert.match(await page.innerText('#contents'), /Auto White Priority → Auto/)
    assert.match(await page.innerText('#contents'), /Auto → DR100/)
    assert.equal(await page.locator('#contents li').count(), 6)
    assert.ok(await page.isDisabled('#contents button'))
    assert.deepEqual(await download('#download'), windows)
    await page.check('#contents input[type=checkbox]')
    await page.click('#contents button')
    assert.deepEqual(JSON.parse(await download('#download', 'fujikit-recipe.json')), JSON.parse(fixture).recipe)
    await page.click('#check')
    assert.deepEqual(await download('#download'), windows)

    const sample = await readFile('../examples/recipes/street-chrome.json')
    for (const bad of [Buffer.alloc(1048577), Buffer.from([255]), Buffer.from('{"format":"bogus"}')]) {
      await open(sample)
      assert.deepEqual(await download('#download'), sample)
      await open(bad)
      assert.ok(await page.isDisabled('#download'))
      assert.ok(await page.isDisabled('#copy'))
      assert.equal(await page.locator('#contents button').count(), 0)
    }
    await open(exports[0])
    await page.evaluate(() => {
      const file = new File(['{}'], 'pending.json')
      file.arrayBuffer = () => new Promise((resolve) => { window.finishRead = resolve })
      const files = new DataTransfer()
      files.items.add(file)
      document.getElementById('pasted').dispatchEvent(new DragEvent('drop', { dataTransfer: files }))
    })
    assert.ok(await page.isDisabled('#download'))
    await page.click('#create')
    await page.click('#check')
    await page.evaluate(() => window.finishRead(new ArrayBuffer(0)))
    assert.match(await page.innerText('#status'), /interrupted/)
    assert.ok(await page.isDisabled('#download'))
    assert.ok(await page.isDisabled('#copy'))
    await page.click('#example')
    assert.equal(JSON.parse(await download('#download')).length, 3)
    console.log('Recipe Exchange passed. Seven Lab archives, reviewed v1 copy and refused stale exports.')
  } finally {
    if (!site) await rm(directory, { recursive: true, force: true })
  }
}
