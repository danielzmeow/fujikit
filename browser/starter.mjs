// No camera, installation, network access or write to disk needed.
import { connect, parseBackup, slotToArchive } from './dist/index.js'
import { SimulatedCamera, simulatedUSB, simulatedRAF } from './dist/simulator.js'

const body = new SimulatedCamera()
const camera = await connect({ usb: simulatedUSB(body), allowWrites: true, allowDevelop: true })
try {
  const initial = await camera.backup()
  const look = initial.slots[1]
  console.log(
    'Simulated X100VI ·',
    initial.slots.length,
    'slots ·',
    slotToArchive(look).archive.recipe.film_sim
  )
  // An in-memory sink is only appropriate for this disposable simulated camera.
  const snapshots = []
  const options = {
    saveBackup: (json) => {
      snapshots.push(parseBackup(json))
      return true
    },
  }
  await camera.writeRecipe(7, look, options)
  const restored = await camera.restoreSlot(snapshots[0], 7, options)
  if (JSON.stringify(restored.after) !== JSON.stringify(initial)) throw Error('Restore mismatch')
  console.log('C7 verified. All seven slots restored.')
  const inputs = [1, 2, 3].map((i) => ({ name: 'frame-' + i + '.RAF', load: () => simulatedRAF() }))
  for await (const shot of camera.developBatch(inputs, initial.slots.slice(0, 2))) {
    console.log(shot.filename, shot.jpeg.length, 'bytes (gray placeholder)')
  }
  console.log('Uploads', body.commands.filter((c) => c === '900d').length)
} finally {
  await camera.close()
}
