import { createServer } from 'node:http'
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { contextPolicy } from './limits.mjs'

// Keep provider headers in the parent, as in ThinkShaper. OpenCode gets only
// a short-lived loopback URL. Neither the model nor the worker picks the target.
const formats = {
  'anthropic-messages': ['@ai-sdk/anthropic', '/v1/messages'],
  'google-generative-ai': ['@ai-sdk/google', '/models/'],
  'openai-completions': ['@ai-sdk/openai-compatible', '/chat/completions'],
  'openai-responses': ['@ai-sdk/openai', '/responses'],
}

async function readBody(req, limit) {
  const parts = []
  let length = 0
  for await (const part of req) {
    length += part.length
    if (length > limit) throw Error('Request too large')
    parts.push(part)
  }
  return JSON.parse(Buffer.concat(parts))
}

async function forward(req, res, model, path, signal, state, privateHome) {
  const google = model.api === 'google-generative-ai'
  const expected = formats[model.api][1]
  const [pathname] = path.split('?')
  const prefix = '/models/' + model.id
  const streaming = pathname === prefix + ':streamGenerateContent'
  if (google ? !streaming && pathname !== prefix + ':generateContent' : pathname !== expected)
    return res.writeHead(404).end()

  const body = await readBody(req, 32 * 1024 * 1024)
  if (!google && body.model !== model.id) return res.writeHead(400).end()
  if (state.beforeRequest && !state.beforeRequest()) return res.writeHead(403).end()
  if (model.api === 'openai-responses') body.store = false
  if (
    model.api === 'openai-completions' &&
    model.maxField === 'max_completion_tokens' &&
    body.max_tokens
  ) {
    body.max_completion_tokens = body.max_tokens
    delete body.max_tokens
  }
  const controller = new AbortController()
  res.once('close', () => controller.abort())
  const result = await fetch(model.base + pathname + (streaming ? '?alt=sse' : ''), {
    method: 'POST',
    headers: model.headers,
    redirect: 'error',
    // OpenCode inserts its working directory into the system context.
    body: JSON.stringify(body, privateHome ? (_, value) =>
      typeof value === 'string' ? value.replaceAll(privateHome, '/workspace') : value : undefined),
    signal: AbortSignal.any([signal, controller.signal, AbortSignal.timeout(125000)]),
  })
  if (!result.ok) {
    state.status = result.status
    await result.body?.cancel()
    return res
      .writeHead(result.status, { 'content-type': 'application/json' })
      .end('{"error":"Provider rejected request"}')
  }
  res.writeHead(result.status, {
    'content-type': result.headers.get('content-type') || 'application/json',
  })
  if (result.body) await pipeline(Readable.fromWeb(result.body), res)
  else res.end()
}

// Only the host's declared reads are reachable from the model.
async function tools(req, res, definitions, readTool) {
  const { id, method, params } = await readBody(req, 128 * 1024)
  if (id === undefined) return res.writeHead(202).end()
  const reply = (result, error) =>
    res
      .writeHead(200, { 'content-type': 'application/json' })
      .end(JSON.stringify({ jsonrpc: '2.0', id, result, error }))
  if (method === 'initialize')
    return reply({
      protocolVersion: params.protocolVersion,
      capabilities: { tools: {} },
      serverInfo: { name: 'pico', version: '1' },
    })
  if (method === 'ping') return reply({})
  if (method === 'tools/list') return reply({ tools: definitions })
  if (method !== 'tools/call' || !definitions.some((t) => t.name === params?.name))
    return reply(undefined, { code: -32601, message: 'Unknown operation' })
  const result = await readTool(params.name, params.arguments ?? {})
  return reply({ isError: result.isError, content: [{ type: 'text', text: result.text }] })
}

export async function bridge({ model, readTools = [], beforeRequest }, signal, readTool, privateHome) {
  const { limit } = contextPolicy(model)
  const prefix = '/' + randomUUID()
  const state = { beforeRequest }
  const server = createServer((req, res) => {
    if (req.method !== 'POST' || req.headers.origin || !req.url.startsWith(prefix + '/'))
      return res.writeHead(404).end()
    const path = req.url.slice(prefix.length)
    const request =
      path === '/mcp'
        ? tools(req, res, readTools, readTool)
        : forward(req, res, model, path, signal, state, privateHome)
    request.catch(() => {
      if (!res.headersSent) res.writeHead(502)
      res.end()
    })
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const url = 'http://127.0.0.1:' + server.address().port + prefix
  return {
    state,
    provider: {
      name: 'PersonOS',
      npm: formats[model.api][0],
      options: {
        apiKey: 'pico-local',
        baseURL: url + (model.api === 'anthropic-messages' ? '/v1' : ''),
      },
      models: {
        [model.id]: {
          name: model.id,
          tool_call: true,
          limit,
        },
      },
    },
    mcp: { type: 'remote', url: url + '/mcp', oauth: false, timeout: readTools.length ? 120000 : 10000 },
    close() {
      server.close()
      server.closeAllConnections()
    },
  }
}
