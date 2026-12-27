import {
  connect,
  parseBackup,
  stringifyBackup,
  slotToArchive,
  stringifyArchive,
  parseArchive,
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
  backup,
  current,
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
      el('run').disabled = !!camera && !el('raw').files.length
    }
  })
}

function inspect(item) {
  current = item
  archive = undefined
  for (const itemButton of el('list').children)
    itemButton.setAttribute('aria-pressed', String(itemButton.value === String(item.number)))
  el('name').textContent = item.name || 'Unnamed'
  el('slot').textContent = 'C' + item.number + ' / Recipe'
  el('details').replaceChildren()
  el('loss').hidden = true
  el('code').textContent = JSON.stringify(item, null, 2)
  el('export').textContent = 'Export recipe'
  el('export').disabled = true
  note('report', '')
  el('log').hidden = true
  try {
    const result = slotToArchive(item, { allowLossy: true })
    archive = result.archive
    if (result.losses.length) {
      el('loss').hidden = false
      el('loss').textContent = 'Review before export. ' + result.losses.join('. ')
      el('export').textContent = 'Export with changes'
    }
    const { recipe: r, extras: x } = archive
    const wb = x.white_balance ?? r.white_balance
    const pairs = [
      ['Simulation', r.film_sim],
      ['White balance', wb === 'Kelvin' ? r.kelvin + ' K' : wb],
      ['Dynamic range', x.dynamic_range ?? r.dynamic_range],
      ['Grain', r.grain],
      ['Highlight / Shadow', r.highlight + ' / ' + r.shadow],
      ['Color / Clarity', r.color + ' / ' + r.clarity],
    ]
    for (const [name, v] of pairs) {
      const group = document.createElement('div')
      group.append(node('dt', name), node('dd', v))
      el('details').append(group)
    }
    el('code').textContent = stringifyArchive(archive)
    el('export').disabled = false
  } catch (e) {
    el('loss').textContent = e.message + '. The original slot is available in the backup.'
    el('loss').hidden = false
  }
}

function display(doc, title) {
  if (!doc.slots.length) throw new Error('No slots in this file')
  backup = doc
  source = title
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
    b.append(node('b', 'C' + item.number), node('span', name))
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
  inspect(doc.slots[0])
  updateConnection()
}

function updateConnection() {
  const live = !!camera
  el('status').textContent = (live ? 'USB connected · ' : '') + source
  el('mode').textContent = live ? 'Physical X100VI' : 'Simulator'
  el('connect').textContent = live ? 'Disconnect' : 'Connect X100VI'
  el('run').textContent = live ? 'Choose folder & develop' : 'Rehearse batch'
  el('raw').value = ''
  el('raw').hidden = !live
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
    display(await fake.backup(), 'Simulated X100VI · FW 1.32')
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
      losses = []
    if (hint?.format === 'fujikit.recipe-archive.v2') {
      const result = archiveToSlot(parseArchive(bytes), 1, { allowLossy: true })
      doc = { kind: 'fuji-slots', model: 'X100VI', slots: [result.slot] }
      losses = result.losses
    } else if (hint?.kind) doc = parseBackup(bytes)
    else ({ backup: doc, losses } = fromCLIBackup(bytes, { allowLossy: true }))
    display(doc, file.name)
    if (losses.length) note('message', 'Keep the original file. ' + losses.join('. '))
  },
  'message',
  'change'
)
action('backup', () => saveJSON('fuji-slots.json', stringifyBackup(backup)))
action('cli', () => saveJSON('fuji-cli-slots.json', toCLIBackup(backup)))
action('export', () => saveJSON('C' + current.number + '.recipe.json', stringifyArchive(archive)))
el('fault').onchange = () => {
  el('log').hidden = true
  note('report', '')
}
action(
  'test',
  async () => {
    const fault = el('fault').value
    const scenario = {
      normal: {},
      cursor: { ignore_writes: ['d18c'] },
      dropped: { ignore_writes: ['d18d'] },
      refused: { reject_props: ['d192'] },
      disconnect: { disconnect_on_write: 11 },
      firmware: { firmware: '1.33' },
    }[fault]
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
      el('commands').textContent = io.commands.join('\n')
      await demoCamera.close()
    }
  },
  'report'
)

el('raw').onchange = () => {
  el('run').disabled = !el('raw').files.length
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
demo().catch((e) => note('message', e.message, 'bad'))
