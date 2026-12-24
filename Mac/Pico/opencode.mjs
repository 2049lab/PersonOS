import { createOpencodeClient } from '@opencode-ai/sdk/v2/client'
import { randomUUID } from 'node:crypto'
import { join } from 'node:path'
import { turnEvents } from './events.mjs'
import { bridge } from './bridge.mjs'
import { contextPolicy } from './limits.mjs'

function start(child, signal) {
  return new Promise((resolve, reject) => {
    let buffer = ''
    const fail = () => finish(Error('OpenCode unavailable'))
    const timer = setTimeout(fail, 20000)
    function finish(error, url) {
      clearTimeout(timer)
      child.stdout.off('data', scan)
      child.off('exit', fail)
      signal.removeEventListener('abort', fail)
      if (error) reject(error)
      else resolve(url)
    }
    function scan(chunk) {
      buffer += chunk
      const match = buffer.match(/opencode server listening on (http:\/\/127\.0\.0\.1:\d+)/)
      if (match) finish(null, match[1])
    }
    child.once('error', fail)
    child.once('exit', fail)
    child.stdout.on('data', scan)
    signal.addEventListener('abort', fail, { once: true })
    if (signal.aborted) fail()
  })
}

export async function openCode(input, runtime) {
  const { home, startChild, signal, send } = runtime
  const { compaction } = contextPolicy(input.model)
  const gateway = await bridge(input, signal, runtime.readTool, input.folderAnalysis ? home : undefined)
  const password = randomUUID()
  const config = {
    snapshot: false,
    share: 'disabled',
    autoupdate: false,
    lsp: false,
    formatter: false,
    model: 'pico/' + input.model.id,
    small_model: 'pico/' + input.model.id,
    enabled_providers: ['pico'],
    provider: { pico: gateway.provider },
    mcp: { pico: gateway.mcp },
    default_agent: 'pico',
    agent: {
      pico: { mode: 'primary', prompt: input.instructions, steps: input.folderAnalysis ? 16 : 8 },
      title: { disable: true },
      summary: { disable: true },
    },
    permission: { '*': 'deny', 'pico_*': 'allow' },
    compaction,
  }
  const stop = new AbortController()
  try {
    const child = startChild(
      join(runtime.helpers, 'opencode'),
      ['serve', '--pure', '--hostname=127.0.0.1', '--port=0'],
      {
        HOME: home,
        LANG: 'en_US.UTF-8',
        PATH: '/usr/bin:/bin',
        XDG_CONFIG_HOME: join(home, 'config'),
        XDG_DATA_HOME: join(home, 'data'),
        XDG_CACHE_HOME: join(home, 'cache'),
        XDG_STATE_HOME: join(home, 'state'),
        OPENCODE_DISABLE_AUTOUPDATE: '1',
        OPENCODE_DISABLE_MODELS_FETCH: '1',
        OPENCODE_DISABLE_PROJECT_CONFIG: '1',
        OPENCODE_DISABLE_CLAUDE_CODE: '1',
        OPENCODE_DISABLE_DEFAULT_PLUGINS: '1',
        OPENCODE_DISABLE_FILEWATCHER: '1',
        OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX: String(input.model.limit),
        OPENCODE_SERVER_PASSWORD: password,
        OPENCODE_CONFIG_CONTENT: JSON.stringify(config),
      },
    )
    const baseUrl = await start(child, signal)
    const authorization = 'Basic ' + Buffer.from('opencode:' + password).toString('base64')
    const client = createOpencodeClient({ baseUrl, headers: { authorization }, throwOnError: true })
    const init = { signal: AbortSignal.any([signal, AbortSignal.timeout(15000)]) }
    const mcp = (await client.mcp.status({}, init)).data
    if (mcp.pico?.status !== 'connected') throw Error('MCP unavailable')
    let sessionID = input.resume
    if (sessionID) {
      const previous = await client.session.get({ sessionID }, { ...init, throwOnError: false })
      if (previous.response.status === 404) sessionID = null
      else if (!previous.data) throw Error('Session unavailable')
    }
    if (!sessionID) sessionID = (await client.session.create({ title: input.folderAnalysis ? '资料整理' : '聊天' }, init)).data.id
    const feed = AbortSignal.any([signal, stop.signal])
    const { stream } = await client.event.subscribe({}, { signal: feed, sseMaxRetryAttempts: 1 })
    // The SDK opens SSE lazily. Wait for the handshake before starting the prompt.
    const first = await stream.next()
    if (first.done) throw Error('OpenCode events unavailable')
    const report = turnEvents(sessionID, send)
    const events = (async () => {
      for await (const event of stream) {
        if (feed.aborted) return
        report(event)
        if (event.type === 'session.idle' && event.properties.sessionID === sessionID) {
          return
        }
      }
    })()
    // The final prompt response is still authoritative if SSE disconnects.
    const drained = events.catch(() => {
      if (!feed.aborted) send({ type: 'progress', text: '正在等待完整回答' })
    })
    send({ type: 'progress', text: '正在等待回复' })
    const { data } = await client.session.prompt(
      {
        sessionID,
        agent: 'pico',
        model: { providerID: 'pico', modelID: input.model.id },
        parts: [
          {
            type: 'text',
            text: (!input.resume || input.resume !== sessionID ? input.seed : '') + input.prompt,
          },
        ],
      },
      { signal },
    )
    // The prompt response can overtake the last batch of SSE frames on loopback.
    let timer
    await Promise.race([
      drained,
      new Promise((resolve) => {
        timer = setTimeout(resolve, 300)
      }),
    ])
    clearTimeout(timer)
    if (data.info.error) throw Error('Invalid turn')
    const text = data.parts
      .filter((p) => p.type === 'text' && !p.synthetic && !p.ignored)
      .map((p) => p.text)
      .join('\n')
      .trim()
    return { text, session: sessionID }
  } catch (error) {
    error.status = gateway.state.status
    throw error
  } finally {
    stop.abort()
    gateway.close()
  }
}
