// Use the packaged binaries and a loopback model. No real provider request.
import { createServer } from 'node:http'
import { once } from 'node:events'
import { spawn } from 'node:child_process'
import { mkdtemp, rm, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import assert from 'node:assert/strict'

const bundle = resolve(process.argv[2] || '.build/PersonOS.app/Contents')
const node = join(bundle, 'Helpers/pico-node')
const root = await mkdtemp(join(tmpdir(), 'pico-test-'))
const requests = []
const model = createServer(async (req, res) => {
  let data = ''
  for await (const c of req) data += c
  const body = JSON.parse(data)
  assert.equal(req.headers.authorization, 'Bearer test-only')
  assert(!data.includes('test-only'))
  assert.equal(req.url, '/v1/chat/completions')
  requests.push(body)
  res.writeHead(200, { 'content-type': 'text/event-stream' })
  const chunk = (delta, finish_reason = null) =>
    res.write(
      'data: ' +
        JSON.stringify({
          id: 'msg',
          model: 'pico-test',
          object: 'chat.completion.chunk',
          created: 1,
          choices: [{ index: 0, delta, finish_reason }],
        }) +
        '\n\n',
    )
  chunk({ role: 'assistant' })
  chunk({ content: 'SUCCESS' })
  chunk({}, 'stop')
  res.end('data: [DONE]\n\n')
})
model.listen(0, '127.0.0.1')
await once(model, 'listening')
const base = 'http://127.0.0.1:' + model.address().port + '/v1'
const input = {
  engine: 'opencode',
  home: join(root, 'scopeA'),
  instructions: 'You are Pico.',
  seed: '',
  readTools: [
    {
      name: 'list_connectors',
      description: 'List authorized connectors',
      inputSchema: { type: 'object', properties: {} },
    },
  ],
  model: {
    id: 'pico-test',
    api: 'openai-completions',
    limit: 4096,
    context: 65536,
    base,
    headers: { 'content-type': 'application/json', authorization: 'Bearer test-only' },
  },
}
async function ask(prompt, overrides = {}) {
  const child = spawn(node, [join(bundle, 'Resources/Pico/run.mjs')], {
    timeout: 22000,
    stdio: ['pipe', 'pipe', 'inherit'],
  })
  const finished = once(child, 'close')
  child.stdin.end(JSON.stringify({ ...input, prompt, ...overrides }))
  let output = ''
  for await (const chunk of child.stdout) output += chunk
  const [code] = await finished
  assert.equal(code, 0, 'unexpected helper exit: ' + output)
  const frames = output
    .trim()
    .split('\n')
    .map((row) => JSON.parse(row))
  const reply = frames.at(-1)
  assert.equal(reply.type, 'done')
  assert.equal(reply.text, 'SUCCESS')
  assert(!output.includes(prompt), 'Question echoed as a response')
  assert.equal(reply.action, undefined)
  if (prompt === 'ORIGINAL-917')
    assert.equal(
      frames
        .filter((f) => f.type === 'delta')
        .map((f) => f.text)
        .join(''),
      'SUCCESS',
      output,
    )
  return reply
}
try {
  const first = await ask('ORIGINAL-917')
  const offered = requests[0].tools.map((t) => t.function.name)
  console.log('Tools offered:', offered)
  assert(offered.includes('pico_list_connectors'))
  assert(!offered.includes('pico_draft_memory'))
  assert(
    !offered.some((t) =>
      ['read', 'bash', 'edit', 'write', 'webfetch', 'task', 'glob', 'grep'].includes(t),
    ),
  )
  for (let i = 2; i <= 9; i++) {
    const next = await ask('Turn ' + i, { resume: first.session })
    assert.equal(next.session, first.session)
  }
  assert(JSON.stringify(requests.at(-1).messages).includes('ORIGINAL-917'))
  console.log('PASS nine turns with process restarts')
  await ask('今天我主要在忙什么', { resume: first.session })
  assert(JSON.stringify(requests.at(-1).messages.at(-1)).includes('今天我主要在忙什么'))
  console.log('PASS questions reach the model without local actions')
  const home = join(root, 'scopeB')
  const fresh = await ask('NEW', { home, temporary: true })
  assert.notEqual(fresh.session, first.session)
  assert(!JSON.stringify(requests.at(-1)).includes('ORIGINAL-917'))
  assert.deepEqual(await readdir(home), [])
  console.log('PASS isolation and temporary cleanup')
} finally {
  model.closeAllConnections()
  model.close()
  await rm(root, { recursive: true, force: true })
}
