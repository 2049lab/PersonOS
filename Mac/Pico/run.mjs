import { spawn } from 'node:child_process'
import { mkdir, mkdtemp, rm } from 'node:fs/promises'
import { join, resolve, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { once } from 'node:events'
import { createInterface } from 'node:readline'
import { analyzeFolder, replayPlan } from './folder.mjs'
import { analyzeEvidence } from './investigation.mjs'
import { openCode } from './opencode.mjs'
import { nativeAgent } from './agents.mjs'
import { activityText } from './activity.mjs'

process.umask(0o077)
const helpers = resolve(dirname(fileURLToPath(import.meta.url)), '../../Helpers')
const controller = new AbortController()
const { signal } = controller
const send = (message) => process.stdout.write(JSON.stringify(message) + '\n')
const parent = process.ppid
let child
function terminate() {
  controller.abort()
  if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return
  const stop = (sig) => {
    try {
      process.kill(-child.pid, sig)
    } catch (err) {
      if (err.code !== 'ESRCH') throw err
    }
  }
  stop('SIGTERM')
  const timer = setTimeout(() => stop('SIGKILL'), 1200)
  child.once('close', () => clearTimeout(timer))
}
process.once('SIGTERM', terminate)
process.once('SIGINT', terminate)
process.stdout.on('error', terminate)
const watchdog = setInterval(() => {
  if (process.ppid !== parent) terminate()
}, 1000)
const deadline = setTimeout(terminate, 180000)

async function main() {
  // The native host keeps the pipe open for correlated read-only MCP replies.
  const lines = createInterface({ input: process.stdin, signal })[Symbol.asyncIterator]()
  const input = JSON.parse((await lines.next()).value)
  if (input.engine === 'folderReplay') {
    return { type: 'done', session: 'stateless', text: JSON.stringify(replayPlan(input.folder)) }
  }
  if (input.engine === 'activity') {
    return { type: 'done', session: 'stateless', text: await activityText(input, signal) }
  }
  if (['folder', 'investigate'].includes(input.engine) && !input.temporary) throw Error('Temporary session required')
  let serial = 0
  async function readTool(name, args) {
    signal.throwIfAborted()
    const id = ++serial
    if (id > 8) return { isError: true, text: '本轮已达查询上限。请根据现有结果回答。' }
    send({ type: 'connector', id, name, arguments: args })
    const row = JSON.parse((await lines.next()).value)
    if (row.id !== id || typeof row.text !== 'string' || typeof row.isError !== 'boolean')
      throw Error('Invalid connector reply')
    return row
  }
  await mkdir(input.home, { recursive: true, mode: 0o700 })
  const home = input.temporary ? await mkdtemp(join(input.home, 'temporary-')) : input.home
  const cwd = join(home, 'work')

  const startChild = (file, args, env = process.env) => {
    signal.throwIfAborted()
    child = spawn(file, args, { cwd, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] })
    child.stdin.on('error', () => {})
    child.stderr.resume()
    child.on('error', () => controller.abort())
    return child
  }
  const runtime = { home, cwd, helpers, startChild, signal, send, readTool }
  try {
    await mkdir(cwd, { recursive: true, mode: 0o700 })
    const result =
      input.engine === 'folder'
        ? await analyzeFolder(input, runtime, openCode)
        : input.engine === 'investigate'
        ? await analyzeEvidence(input, runtime, openCode)
        : input.engine === 'opencode'
        ? await openCode(input, runtime)
        : await nativeAgent(input, runtime)
    signal.throwIfAborted()
    if (!result.text?.trim() || !/^[a-zA-Z0-9_-]{1,180}$/.test(result.session))
      throw Error('Incomplete response')
    return { type: 'done', ...result }
  } finally {
    const exit =
      child?.pid && child.exitCode === null && child.signalCode === null
        ? once(child, 'close')
        : null
    terminate()
    if (exit) await exit
    if (input.temporary) await rm(home, { recursive: true, force: true, maxRetries: 2 })
  }
}

try {
  send(await main())
} catch (err) {
  send({ type: 'error', status: Number(err.status) || 0 })
  process.exitCode = 1
} finally {
  process.stdin.destroy()
  clearInterval(watchdog)
  clearTimeout(deadline)
}
