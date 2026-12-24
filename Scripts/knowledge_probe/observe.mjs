// Offline driver. Only the owner of a private directory should publish snapshots here.
// The caller atomically replaces input.json after every complete authorized source update.
import { mkdtemp, readFile, rename, rm, stat, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { tmpdir } from 'node:os'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { setTimeout as wait } from 'node:timers/promises'
import { digest, prepare } from '../../Mac/Pico/evidence.mjs'

process.umask(0o077)
const [directory, port, id, flag] = process.argv.slice(2)
if (!directory || !/^\d{1,5}$/.test(port) || +port < 1 || +port > 65535 ||
    !/^[a-zA-Z0-9._-]{1,128}$/.test(id ?? '') || (flag && flag !== '--watch'))
  throw Error('Usage: node Scripts/knowledge_probe/observe.mjs PRIVATE_DIR LOCAL_PORT MODEL [--watch]')
const input = join(directory, 'input.json')
const output = join(directory, 'review.json')
const bundle = resolve('.build/ProbeOnly/Contents')
const base = 'http://127.0.0.1:' + port + '/v1'
const flash = /^deepseek-v4\.1-flash(?:-1017|-1214)?$/i.test(id)
const model = { id, api:'openai-completions', limit:flash ? 32768 : 4096, context:flash ? 262144 : 65536,
  base, headers:{'content-type':'application/json'} }

async function run(snapshot, previous) {
  const home = await mkdtemp(join(tmpdir(), 'investigation-'))
  try {
    const child = spawn(join(bundle, 'Helpers/pico-node'), [join(bundle, 'Resources/Pico/run.mjs')],
      { stdio: ['pipe','pipe','ignore'], timeout: 190000 })
    const exit = once(child, 'close')
    child.stdin.on('error', () => child.kill())
    child.stdin.end(JSON.stringify({ home, temporary:true, engine:'investigate', snapshot, previous, model }))
    let raw = ''
    for await (const data of child.stdout) raw += data
    if ((await exit)[0] !== 0) throw Error('Isolated worker failed')
    return JSON.parse(JSON.parse(raw.trim().split('\n').at(-1)).text)
  } finally {
    await rm(home, { recursive:true, force:true })
  }
}

async function publish(data) {
  const tmp = output + '.' + process.pid
  await writeFile(tmp, JSON.stringify(data), { flag:'wx', mode:0o600 })
  await rename(tmp, output)
}

async function tick(raw, generation) {
  let previous
  try {
    const saved = JSON.parse(await readFile(output, 'utf8'))
    if (saved.format !== 'investigation-1') throw Error('Refusing to replace an unrelated file')
    previous = saved.state
  } catch (err) {
    if (err.code !== 'ENOENT') throw err
  }
  const snapshot = JSON.parse(raw)
  const { state, changed, summary } = prepare(snapshot, previous)
  const save = report => publish({ format:'investigation-1', generation, ...report })
  if (!changed.length) {
    const status = summary.removed || summary.reset || summary.withdrawn ? 'pruned' : 'unchanged'
    await save({ status, state, summary: { ...summary, requests:0 } })
    console.log(status, JSON.stringify(summary))
    return
  }
  // Retract invalid rows before inference. Never restore them when the provider fails.
  // Missing hashes mark unfinished new work so the next invocation can retry after interruption.
  const unfinished = new Set(changed.map(r => r.key))
  await save({ status:'checking', state: { ...state, manifest: state.manifest.filter(([k]) => !unfinished.has(k)) } })
  const report = await run(snapshot, previous)
  if (digest(await readFile(input)) !== generation) {
    console.log('Snapshot changed, discarded the late result.')
    return
  }
  await save(report)
  console.log(report.status, JSON.stringify(report.summary))
}

let last, lastStamp
do {
  const file = await stat(input, { bigint:true })
  const stamp = [file.ino, file.size, file.mtimeNs, file.ctimeNs].join('/')
  if (stamp !== lastStamp) {
    const raw = await readFile(input)
    const generation = digest(raw)
    if (generation !== last) {
      await tick(raw, generation)
      last = generation
    }
    lastStamp = stamp
  }
  if (flag === '--watch') await wait(5000)
} while (flag === '--watch')
