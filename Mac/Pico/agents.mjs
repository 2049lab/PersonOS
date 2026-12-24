import { createInterface } from 'node:readline'
import { randomUUID } from 'node:crypto'

// Native sessions always start in a Pico-specific working directory. Never
// continue the user's "latest" coding thread or pass a provider's API key.
async function codex(input, runtime) {
  const child = runtime.startChild(input.executable, [
    'app-server',
    '--listen',
    'stdio://',
    '--disable',
    'hooks',
    '--disable',
    'shell_tool',
    '-c',
    'web_search="disabled"',
    '-c',
    'features.apps=false',
    '-c',
    'features.plugins=false',
    '-c',
    'features.multi_agent=false',
    '-c',
    'mcp_servers={}',
  ])
  const write = (message) => child.stdin.write(JSON.stringify(message) + '\n')
  const call = (id, method, params) => write({ id, method, params })
  const tools = input.readTools ?? []
  call(1, 'initialize', { clientInfo: { name: 'personos', version: '1' }, capabilities: { experimentalApi: true } })
  let preferred
  let session
  const parts = new Map()
  for await (const line of createInterface({ input: child.stdout })) {
    const { id, method, params, result, error } = JSON.parse(line)
    if (method && id != null) {
      if (method === 'item/tool/call' && session && params?.threadId === session &&
          !params.namespace && tools.some(tool => tool.name === params.tool)) {
        const reply = await runtime.readTool(params.tool, params.arguments)
        write({ id, result: { success: !reply.isError, contentItems: [{ type: 'inputText', text: reply.text }] } })
      } else {
        write({ id, error: { code: -32601, message: 'Not available in PersonOS' } })
      }
      continue
    }
    if (error && id !== 2) throw Error('Codex request failed')
    if (id === 1) {
      write({ method: 'initialized', params: {} })
      // The CLI configuration may name a model that this account cannot use.
      call(2, 'model/list', {})
    } else if (id === 2) {
      preferred = result?.data?.find(model => !model.hidden && model.isDefault)
      call(3, 'thread/start', {
        model: preferred?.model,
        cwd: runtime.cwd,
        ephemeral: true,
        dynamicTools: tools.map(tool => ({ type: 'function', ...tool })),
        sandbox: 'read-only',
        approvalPolicy: 'never',
        developerInstructions: input.instructions,
      })
    } else if (id === 3) {
      session = result.thread.id
      const messages = input.seed ? [input.seed, input.prompt] : [input.prompt]
      call(4, 'turn/start', {
        threadId: session, effort: preferred?.defaultReasoningEffort,
        input: messages.map(text => ({ type: 'text', text })),
      })
    } else if (session && params?.threadId === session) {
      if (method === 'item/agentMessage/delta') {
        if (!parts.size) runtime.send({ type: 'progress', text: '正在回答' })
        parts.set(params.itemId, (parts.get(params.itemId) || '') + params.delta)
        runtime.send({ type: 'delta', text: params.delta })
      }
      if (method === 'item/completed' && params.item.type === 'agentMessage')
        parts.set(params.item.id, params.item.text)
      if (method === 'turn/completed') {
        if (params.turn.status !== 'completed') throw Error('Codex failed')
        return { session, text: Array.from(parts.values()).at(-1) }
      }
    }
  }
  throw Error('Codex closed')
}

async function collect(runtime, executable, args, text) {
  const child = runtime.startChild(executable, args)
  let output = '',
    tail = ''
  child.stderr.setEncoding('utf8').on('data', (part) => {
    tail = (tail + part).slice(-2048)
  })
  const done = new Promise((resolve, reject) => {
    child.once('error', reject)
    child.on('close', (code) => (code === 0 ? resolve() : reject(Error('CLI failed'))))
    child.stdout.setEncoding('utf8').on('data', (part) => {
      if (output.length >= 8_000_000) reject(Error('Output too large'))
      else output += part
    })
  })
  child.stdin.end(text)
  await done
  return { output: output.trim(), tail }
}

export async function nativeAgent(input, runtime) {
  runtime.send({ type: 'progress', text: '正在等待回复' })
  const { engine, executable, resume, prompt, instructions } = input
  if (engine === 'codex') return codex(input, runtime)
  const run = (args, message = prompt) => collect(runtime, executable, args, message)
  if (engine === 'claude') {
    const { output } = await run([
      '-p',
      '--output-format',
      'json',
      '--strict-mcp-config',
      '--disable-slash-commands',
      '--tools',
      '',
      '--system-prompt',
      instructions,
      ...(resume ? ['--resume', resume] : []),
    ])
    const result = JSON.parse(output)
    if (result.is_error) throw Error('Claude failed')
    return { session: result.session_id, text: result.result }
  }
  if (engine === 'hermes') {
    // Use the installed Hermes entry point with the query on stdin, keeping it
    // out of the OS process list. Quiet mode prints its session ID on stderr.
    const code =
      'import sys; from hermes_cli.main import main; sys.argv[0]="hermes"; sys.argv.append("--query="+sys.stdin.read()); sys.exit(main())'
    const { output, tail } = await run([
      '-c',
      code,
      'chat',
      '--quiet',
      ...(resume ? ['--resume', resume] : []),
    ])
    const session = tail.match(/session_id:\s*([a-zA-Z0-9_-]+)/)?.[1]
    if (!session) throw Error('Missing Hermes receipt')
    return { session, text: output }
  }
  if (engine === 'openclaw') {
    const session = resume || randomUUID()
    const { output } = await run([
      'agent',
      '--local',
      '--session-id',
      session,
      '--message-file',
      '-',
      '--json',
    ])
    const reply = JSON.parse(output)
    const messages = (reply.result ?? reply).payloads ?? []
    return {
      session,
      text: messages
        .map((m) => m.text)
        .filter(Boolean)
        .join('\n'),
    }
  }
  if (engine === 'dsh') {
    const { output } = await run([
      '--profile',
      'headless',
      '--json',
      ...(resume ? ['--session-id', resume] : []),
    ])
    const final = JSON.parse(output.split('\n').at(-1))
    if (final.type !== 'final') throw Error('Missing dsh receipt')
    return { session: final.sessionId, text: final.text ?? final.answer }
  }
  throw Error('Unsupported agent')
}
