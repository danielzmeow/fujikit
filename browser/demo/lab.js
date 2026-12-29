import { frames } from './frames.js'
import {
  connect,
  parseBackup,
  stringifyBackup,
  slotToArchive,
  stringifyArchive,
  parseArchive,
  parseRecipes,
  archiveToSlot,
  fromCLIBackup,
  toCLIBackup,
} from '../dist/index.js'
import { SimulatedCamera, simulatedUSB, simulatedRAF } from '../dist/simulator.js'

const el = (id) => document.getElementById(id)
const node = (tag, text) => {
  const n = document.createElement(tag)
  n.textContent = text
  return n
}
let camera,
  cameraBackup,
  backup,
  current,
  imported,
  archive,
  source,
  controller,
  busy = false
const note = (id, message, level = '') => {
  el(id).textContent = message
  el(id).className = (id === 'message' ? 'notice ' : '') + level
}
const saveJSON = (name, text) => {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  const a = document.createElement('a')
  a.download = name
  a.href = url
  a.click()
  setTimeout(() => URL.revokeObjectURL(url), 5000)
}

function action(id, work, target = 'message', event = 'click') {
  el(id).addEventListener(event, async () => {
    if (busy) return
    busy = true
    const controls = [...document.querySelectorAll('button,input,select')].filter((x) => x.id !== 'stop')
    const wasDisabled = controls.filter((x) => x.disabled)
    for (const control of controls) control.disabled = true
    note('message', '')
    try {
      await work()
    } catch (error) {
      note(
        target,
        error.name === 'AbortError' ? 'Cancelled. Earlier files are preserved.' : error.message,
        'bad'
      )
    } finally {
      busy = false
      for (const control of controls) control.disabled = wasDisabled.includes(control)
      el('export').disabled = !archive
      counts()
      el('compare').disabled = !current?.settings.d192 || !frames[current.settings.d192]
    }
  })
}

el('original').src = frames[0]
function updateSplit() {
  el('plate').style.setProperty('--split', el('wipe').value + '%')
  el('wipe').setAttribute('aria-valuetext', el('wipe').value + '% camera original')
}
el('wipe').oninput = updateSplit
el('compare').onclick = () => {
  const single = el('plate').classList.toggle('single')
  el('compare').setAttribute('aria-pressed', String(!single))
  el('compare').textContent = single ? 'Compare' : 'Hide split'
  if (!single && ['0', '100'].includes(el('wipe').value)) {
    el('wipe').value = 50
    updateSplit()
  }
}

function showView(view) {
  for (const b of el('tabs').children) {
    const active = b.dataset.view === view
    b.setAttribute('aria-pressed', String(active))
    el(b.dataset.view).hidden = !active
  }
}
for (const b of el('tabs').children) b.onclick = () => showView(b.dataset.view)
function step(delta, focus = false) {
  if (!current || busy || !backup.slots.length) return
  const i = (backup.slots.indexOf(current) + delta + backup.slots.length) % backup.slots.length
  inspect(backup.slots[i])
  if (focus) el('list').children[i].focus()
}
el('prev').onclick = () => step(-1)
el('next').onclick = () => step(1)
document.addEventListener('keydown', (e) => {
  if (
    e.altKey ||
    e.metaKey ||
    e.ctrlKey ||
    e.shiftKey ||
    e.target.closest('input,select,textarea,pre,[contenteditable]')
  )
    return
  if (['ArrowLeft', 'ArrowRight'].includes(e.key)) {
    e.preventDefault()
    step(e.key === 'ArrowLeft' ? -1 : 1, !!e.target.closest('.slot'))
  }
})
function counts() {
  const photos = camera ? el('raw').files.length : 3
  const selected = el('looks').querySelectorAll(':checked').length
  el('count').textContent =
    photos +
    ' RAF' +
    (photos === 1 ? '' : 's') +
    ' × ' +
    selected +
    ' look' +
    (selected === 1 ? '' : 's') +
    ' = ' +
    photos * selected +
    (camera ? ' JPEGs' : ' test outputs')
  el('run').disabled = !photos || !selected
}
el('looks').onchange = () => {
  counts()
  note('results', '')
}
const scenarios = {
  normal: {},
  cursor: { ignore_writes: ['d18c'] },
  dropped: { ignore_writes: ['d18d'] },
  refused: { reject_props: ['d192'] },
  disconnect: { disconnect_on_write: 11 },
  firmware: { firmware: '1.33' },
}
function snippet() {
  el('snippet').textContent =
    "import { SimulatedCamera, simulatedUSB } from '@maam00/fujikit-web/simulator'\n\nconst body = new SimulatedCamera(" +
    JSON.stringify(scenarios[el('fault').value], null, 2) +
    ')\nconst usb = simulatedUSB(body)\n// Pass usb to your WebUSB client.'
  el('copy').textContent = 'Copy TypeScript'
}
el('copy').onclick = async () => {
  try {
    await navigator.clipboard.writeText(el('snippet').textContent)
    el('copy').textContent = 'Copied'
  } catch {
    const r = document.createRange()
    r.selectNodeContents(el('snippet'))
    const s = getSelection()
    s.removeAllRanges()
    s.addRange(r)
    el('copy').textContent = 'Code selected. Copy to clipboard.'
  }
}
for (const name of ['backup', 'cli', 'camera-file']) el(name + '-mobile').onclick = () => el(name).click()

function inspect(item) {
  current = item
  archive = undefined
  for (const itemButton of el('list').children)
    itemButton.setAttribute('aria-pressed', String(itemButton.value === String(item.number)))
  el('name').textContent = imported?.[item.number - 1]?.recipe.name || item.name || 'Unnamed'
  el('slot').textContent = 'C' + item.number + '  /  ' + backup.model
  el('extra').replaceChildren()
  el('advanced').hidden = true
  const photo = item.settings.d192 && frames[item.settings.d192]
  el('preview').src = photo || frames[0]
  el('film').textContent = photo ? 'Base look' : 'Camera Provia'
  el('caption').textContent = photo ? 'Base simulation only' : 'No preview for this setting'
  el('compare').disabled = !photo
  el('plate').classList.toggle('single', !photo || el('compare').getAttribute('aria-pressed') === 'false')
  el('details').replaceChildren()
  el('loss').hidden = true
  el('code').textContent = JSON.stringify(item, null, 2)
  el('export').textContent = 'Export recipe'
  el('export').disabled = true
  note('report', '')
  el('log').hidden = true
  try {
    const result = imported
      ? { archive: imported[item.number - 1], losses: [] }
      : slotToArchive(item, { allowLossy: true })
    archive = result.archive
    if (result.losses.length) {
      el('loss').hidden = false
      el('loss').textContent = 'Review before export. ' + result.losses.join('. ')
      el('export').textContent = 'Export with changes'
    }
    const { recipe: r, extras: x } = archive
    el('film').textContent = r.film_sim
    const wb = x.white_balance ?? r.white_balance
    const pairs = [
      ['Film simulation', r.film_sim],
      ['White balance', wb === 'Kelvin' ? r.kelvin + ' K' : wb],
      ['Dynamic range', x.dynamic_range ?? r.dynamic_range],
      ['Grain', r.grain],
      ['Highlight / Shadow', r.highlight + ' / ' + r.shadow],
      ['Color / Clarity', r.color + ' / ' + r.clarity],
      ['WB shift', 'R ' + r.wb_shift_r + '  ·  B ' + r.wb_shift_b],
      ['Sharpness / NR', r.sharpness + ' / ' + r.noise_reduction],
      ['Color Chrome', r.color_chrome],
      ['Chrome FX Blue', r.color_chrome_fx_blue],
      ['D-range priority', x.d_range_priority],
      ['Smooth skin', x.smooth_skin],
      ['Mono warm / cool', x.mono_wc],
      ['Mono magenta / green', x.mono_mg],
    ]
    for (const [name, v] of pairs) {
      if (v === undefined) continue
      const group = document.createElement('div')
      group.append(node('dt', name), node('dd', v))
      if (el('details').childElementCount < 6) el('details').append(group)
      else {
        el('extra').append(group)
        el('advanced').hidden = false
      }
    }
    el('code').textContent = stringifyArchive(archive)
    el('export').disabled = false
  } catch (e) {
    el('loss').textContent = e.message + '. The original slot is available in the backup.'
    el('loss').hidden = false
  }
}

function display(doc, title, originals) {
  if (!doc.slots.length) throw new Error('No slots in this file')
  imported = originals
  backup = doc
  source = title
  for (const suffix of ['', '-mobile']) {
    el('camera-file' + suffix).hidden = !cameraBackup || cameraBackup === doc
    el('backup' + suffix).textContent =
      cameraBackup && cameraBackup !== doc ? 'Save imported slots ↓' : 'Save backup ↓'
  }
  el('review').hidden = true
  el('model').textContent = doc.model
  el('status').textContent = (camera ? 'USB connected · ' : '') + source
  el('list').replaceChildren()
  el('looks').replaceChildren()
  note('results', '')
  doc.slots.forEach((item, i) => {
    const name = item.name || 'Unnamed'
    const b = node('button', '')
    b.value = item.number
    b.className = 'slot'
    const thumb = document.createElement('img')
    thumb.src = frames[item.settings.d192] ?? frames[0]
    thumb.alt = ''
    const desc = document.createElement('div')
    desc.append(node('b', 'C' + item.number), node('span', name))
    b.setAttribute('aria-label', 'C' + item.number + ' ' + name)
    b.title = 'C' + item.number + ' ' + name
    b.append(thumb, desc)
    b.onclick = () => {
      if (!busy) inspect(item)
    }
    el('list').append(b)
    const check = document.createElement('input')
    check.type = 'checkbox'
    check.checked = i < 2
    const label = node('label', '')
    label.append(check, 'C' + item.number + ' · ' + name)
    el('looks').append(label)
  })
  el('fault').value = 'normal'
  snippet()
  inspect(doc.slots[0])
  el('integration').open = false
  showView('recipe')
  updateConnection()
}

function updateConnection() {
  const live = !!camera
  document.body.classList.toggle('live', live)
  el('status').textContent = (live ? 'USB connected · ' : '') + source
  el('model').textContent = backup?.model ?? ''
  counts()
  el('mode').textContent = live ? 'Physical X100VI' : 'Simulator'
  el('connect').textContent = live ? 'Disconnect' : 'Connect X100VI'
  el('run').textContent = live ? 'Choose folder & develop' : 'Rehearse batch'
  el('raw').value = ''
  counts()
  el('raw').hidden = !live
  note('results', '')
  el('run').disabled = live
  el('guide').textContent = live
    ? 'Select X100VI RAFs and looks. A new folder will hold the JPEGs. Each RAF goes to your connected camera. Temporary objects stay on the camera.'
    : 'Run three synthetic RAFs through the selected looks. Rehearsal JPEGs are gray placeholders. Connect an X100VI to develop your photos.'
}

async function demo() {
  if (camera) {
    const previous = camera
    camera = undefined
    updateConnection()
    await previous.close()
  }
  const fake = await connect({ usb: simulatedUSB(new SimulatedCamera()) })
  try {
    cameraBackup = undefined
    display(await fake.backup(), 'Simulator · FW 1.32')
  } finally {
    await fake.close()
  }
}
action('reset', demo)
action('connect', async () => {
  if (camera) {
    const previous = camera
    camera = undefined
    updateConnection()
    await previous.close()
    return
  }
  const device = await connect({ allowDevelop: true })
  try {
    const { model, firmware, supported } = device.info
    if (!supported) throw new Error(model + ' ' + firmware + ' is identification only in this preview.')
    const doc = await device.backup()
    camera = device
    cameraBackup = doc
    display(doc, 'Camera backup · FW ' + firmware)
  } catch (error) {
    await device.close().catch(() => {})
    throw error
  }
})
el('import').onclick = () => el('json').click()
action(
  'json',
  async () => {
    const file = el('json').files[0]
    el('json').value = ''
    if (!file) return
    if (file.size > 1048576) throw new Error('Use a backup or recipe smaller than 1 MiB.')
    const bytes = new Uint8Array(await file.arrayBuffer())
    const hint = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
    let doc,
      originals,
      losses = []
    if (hint?.format === 'fujikit.recipe-archive.v2' || hint?.film_sim || Array.isArray(hint)) {
      originals = hint?.format ? [parseArchive(bytes)] : parseRecipes(bytes)
      const slots = originals.map((look, i) => {
        const name = /^[ -~]{0,25}$/.test(look.recipe.name) ? look.recipe.name : 'Look ' + (i + 1)
        const { slot } = archiveToSlot(look, i + 1, { allowLossy: true, name })
        if (name !== look.recipe.name)
          losses.push('C' + (i + 1) + ' uses “' + name + '” in slot files. Recipe export keeps the full name')
        return slot
      })
      if (originals.some((look) => look.recipe.why))
        losses.push('Recipe notes stay in the recipe export only')
      doc = { kind: 'fuji-slots', model: 'X100VI', slots }
    } else if (hint?.kind) doc = parseBackup(bytes)
    else if (hint?.slots) ({ backup: doc, losses } = fromCLIBackup(bytes, { allowLossy: true }))
    else throw new Error('Choose a recipe, a pack of up to seven looks, a v2 archive or a slot backup.')
    display(doc, file.name, originals)
    if (losses.length) {
      el('review').textContent = 'Keep the original file. ' + losses.join('. ')
      el('review').hidden = false
    }
  },
  'message',
  'change'
)
action('backup', () => {
  const name = cameraBackup && cameraBackup !== backup ? 'imported-fuji-slots.json' : 'fuji-slots.json'
  saveJSON(name, stringifyBackup(backup))
})
action('camera-file', () => saveJSON('camera-fuji-slots.json', stringifyBackup(cameraBackup)))
action('cli', () => saveJSON('fuji-cli-slots.json', toCLIBackup(backup)))
action('export', () => saveJSON('C' + current.number + '.recipe.json', stringifyArchive(archive)))
el('fault').onchange = () => {
  snippet()
  el('log').hidden = true
  note('report', '')
}
action(
  'test',
  async () => {
    const fault = el('fault').value
    const scenario = scenarios[fault]
    const io = new SimulatedCamera(scenario)
    const demoCamera = await connect({ usb: simulatedUSB(io), allowWrites: true })
    let saved
    const options = {
      saveBackup: (json) => {
        saved = parseBackup(json)
        return true
      },
    }
    try {
      const name = current.name === 'Classic Neg' && fault === 'dropped' ? 'Test look' : current.name
      const result = await demoCamera.writeRecipe(7, { name, settings: current.settings }, options)
      await demoCamera.restoreSlot(saved, 7, options)
      note('report', 'C7 verified and restored. All seven slots checked. ' + result.notes.join(' '), 'good')
    } catch (e) {
      note(
        'report',
        'Simulator stopped. ' + e.message + (saved ? ' A recovery snapshot was captured in memory.' : ''),
        'bad'
      )
    } finally {
      el('log').hidden = false
      el('log-title').textContent = 'PTP log · ' + io.commands.length + ' operations'
      el('commands').textContent = io.commands.join('\n')
      await demoCamera.close()
    }
  },
  'report'
)

el('raw').onchange = () => {
  counts()
  note('results', '')
}
el('stop').onclick = () => controller?.abort()
async function outputFolder() {
  if (!window.showDirectoryPicker)
    throw new Error('Choose a browser with local folder access for batch saving.')
  const root = await window.showDirectoryPicker({ mode: 'readwrite' })
  return root.getDirectoryHandle('FujiKit-' + crypto.randomUUID(), { create: true })
}
async function store(folder, name, contents) {
  const file = await folder.getFileHandle(name, { create: true })
  const writer = await file.createWritable()
  try {
    await writer.write(contents)
    await writer.close()
  } catch (error) {
    await writer.abort().catch(() => {})
    throw error
  }
}
action(
  'run',
  async () => {
    const boxes = el('looks').querySelectorAll('input')
    const looks = backup.slots
      .filter((_, i) => boxes[i].checked)
      .map((s) => ({ ...s, name: s.name || 'C' + s.number }))
    if (!looks.length) throw new Error('Select a look to run.')
    if (camera && backup.model !== camera.info.model)
      throw new Error('The backup model differs from the camera.')
    const inputs = camera
      ? Array.from(el('raw').files)
      : [1, 2, 3].map((i) => ({ name: 'Frame-' + i + '.RAF', load: () => simulatedRAF() }))
    const total = inputs.length * looks.length
    const directory = camera && (await outputFolder())
    const worker = camera ?? (await connect({ usb: simulatedUSB(new SimulatedCamera()), allowDevelop: true }))
    const notes = new Set(),
      completed = []
    controller = new AbortController()
    el('stop').hidden = false
    try {
      for await (const photo of worker.developBatch(inputs, looks, {
        signal: controller.signal,
        onProgress: (e) =>
          note('results', e.stage + ' · ' + e.photo + ' · ' + completed.length + ' / ' + total),
      })) {
        photo.notes.forEach((message) => notes.add(message))
        const { jpeg, ...receipt } = photo
        if (directory) await store(directory, photo.filename, jpeg)
        completed.push(receipt)
      }
      if (directory) await store(directory, 'results.json', JSON.stringify(completed, null, 2))
      const summary = directory
        ? completed.length + ' JPEGs saved in ' + directory.name
        : completed.length + ' simulated outputs · ' + inputs.length + ' frames × ' + looks.length + ' looks'
      note('results', [summary, ...notes].join('\n'), 'good')
    } catch (e) {
      note(
        'results',
        completed.length +
          ' of ' +
          total +
          ' complete. ' +
          (e.name === 'AbortError' ? 'Cancelled.' : e.message) +
          (directory ? ' Check ' + directory.name + ' before retrying.' : ''),
        'bad'
      )
    } finally {
      el('stop').hidden = true
      if (!camera) await worker.close()
    }
  },
  'results'
)
function followLink() {
  if (location.hash === '#simulator') {
    showView('usb')
    el('integration').open = true
    if (window.matchMedia('(max-width:620px)').matches) el('tabs').scrollIntoView({ block: 'start' })
  } else if (location.hash === '#develop') showView('batch')
}
window.addEventListener('hashchange', followLink)
demo()
  .then(followLink)
  .catch((e) => note('message', e.message, 'bad'))
