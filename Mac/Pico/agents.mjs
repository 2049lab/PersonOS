import { createInterface } from 'node:readline'

// Native sessions always start in a Pico-specific working directory. Never
// continue the user's "latest" coding thread or pass a provider's API key.
export async function codexInsight(input, runtime) {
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
  call(1, 'initialize', { clientInfo: { name: 'personos', version: '1' }, capabilities: { experimentalApi: true } })
  let preferred
  let session
  const parts = new Map()
  for await (const line of createInterface({ input: child.stdout })) {
    const { id, method, params, result, error } = JSON.parse(line)
    if (method && id != null) {
      write({ id, error: { code: -32601, message: 'Not available in PersonOS' } })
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
        sandbox: 'read-only',
        approvalPolicy: 'never',
        developerInstructions: input.instructions,
      })
    } else if (id === 3) {
      session = result.thread.id
      call(4, 'turn/start', {
        threadId: session, effort: preferred?.defaultReasoningEffort,
        input: [{ type: 'text', text: input.prompt }],
      })
    } else if (session && params?.threadId === session) {
      if (method === 'item/agentMessage/delta') {
        parts.set(params.itemId, (parts.get(params.itemId) || '') + params.delta)
      }
      if (method === 'item/completed' && params.item.type === 'agentMessage')
        parts.set(params.item.id, params.item.text)
      if (method === 'turn/completed') {
        if (params.turn.status !== 'completed') throw Error('Codex failed')
        return { session: 'stateless', text: Array.from(parts.values()).at(-1) }
      }
    }
  }
  throw Error('Codex closed')
}
