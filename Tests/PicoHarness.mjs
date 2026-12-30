// Run the packaged helper against a local Codex fixture. No account or model is used.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const bundle = resolve(process.argv[2] || '.build/PersonOS.app/Contents')
const node = join(bundle, 'Helpers/pico-node')
const root = await mkdtemp(join(tmpdir(), 'pico-test-'))
const home = join(root, 'analysis')
const executable = join(root, 'fixture.mjs')
const input = {
  engine: 'codex', executable, home, temporary: true,
  instructions: 'Return a JSON observation and evidence.',
  prompt: '[1] 2026-01-01 · A\nCoast\n\n[2] 2026-01-02 · B\nBeach',
}
function run(packet, code) {
  const result = spawnSync(node, [join(bundle, 'Resources/Pico/run.mjs')], {
    timeout: 10000, encoding: 'utf8', input: JSON.stringify(packet) + '\n',
    env: { PATH: root + ':/usr/bin:/bin', HOME: root },
  })
  assert.equal(result.status, code, result.stderr || result.stdout)
  return result.stdout.trim().split('\n').map(line => JSON.parse(line))
}

try {
  await symlink(node, join(root, 'node'))
  await writeFile(executable, `#!/usr/bin/env node
    import assert from 'node:assert/strict'
    import { createInterface } from 'node:readline'
    const send = frame => console.log(JSON.stringify(frame))
    for await (const line of createInterface({ input: process.stdin })) {
      const { id, method, params } = JSON.parse(line)
      if (method === 'initialize') send({ id, result: {} })
      if (method === 'model/list') send({ id, result: { data: [] } })
      if (method === 'thread/start') {
        assert.equal(params.ephemeral, true)
        assert.equal(params.sandbox, 'read-only')
        assert.equal(params.approvalPolicy, 'never')
        assert.deepEqual(params.dynamicTools ?? [], [])
        send({ id, result: { thread: { id: 'temporary-id' } } })
      }
      if (method === 'turn/start') {
        assert.deepEqual(params.input, [{ type: 'text', text: ${JSON.stringify(input.prompt)} }])
        const item = { type: 'agentMessage', id: 'result', text: JSON.stringify({ evidence: [1, 2] }) }
        send({ method: 'item/completed', params: { threadId: 'temporary-id', item } })
        send({ method: 'turn/completed', params: { threadId: 'temporary-id', turn: { status: 'completed' } } })
      }
    }
  `, { mode: 0o700 })
  // Reject retired routes before creating a directory, starting any CLI or sending any model request.
  for (const patch of [
    { engine: 'opencode' }, { engine: 'claude' }, { temporary: false }, { resume: 'stale' },
    { seed: 'prior' }, { readTools: [{ name: 'search_personos' }] }, { engine: 'activity', studio: true },
  ]) {
    assert.deepEqual(run({ ...input, ...patch }, 1), [{ type: 'error', status: 0 }])
  }
  assert(!(await readdir(root)).includes('analysis'))
  const result = run(input, 0).at(-1)
  assert.equal(result.type, 'done')
  assert.equal(result.session, 'stateless')
  assert.deepEqual(JSON.parse(result.text), { evidence: [1, 2] })
  assert.deepEqual(await readdir(home), [])
  console.log('PASS  retired routes rejected, ephemeral Codex analysis and cleanup')
} finally {
  await rm(root, { recursive: true, force: true })
}
