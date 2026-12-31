// Runs once per Mac request. The shared MCP client owns discovery, PKCE and the loopback callback.
import { lstatSync, readFileSync, writeFileSync, writeSync } from 'node:fs'
import { isAbsolute, join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { openClient } from './cloud.mjs'
import { checkTrello, trelloCards } from './trello-cards.mjs'

const origin = 'https://mcp.trello.com'
const scopes = new Set(['read:me', 'read:account', 'offline_access', 'read:board:trello', 'read:member:trello'])

function readOnly(scope) {
  return typeof scope === 'string' && scope.split(' ').every(value => scopes.has(value))
}

function validGrant(grant) {
  return grant?.origin === origin && grant.client?.client_id && grant.tokens?.access_token &&
    (!grant.tokens.scope || readOnly(grant.tokens.scope))
}

function publish(output, cards, tokens) {
  if (cards.length === 0) return
  const payload = JSON.stringify(cards)
  if (Buffer.byteLength(payload) > 8 * 1024 * 1024 ||
      [tokens.access_token, tokens.refresh_token].some(value => value && payload.includes(value)))
    throw Error('Invalid snapshot')
  // The Mac imports this private, per-run directory only after the worker succeeds.
  writeFileSync(join(output, 'trello.posfeed'), payload, { mode: 0o600, flag: 'wx' })
}

export async function runTrello(input, send, fetchFn = fetch) {
  let client, grant
  try {
    const interactive = input.action === 'connect'
    if (interactive) {
      if (input.credentials || input.output) throw Error('Unexpected login parameters')
    } else if (input.action !== 'sync' || !validGrant(input.credentials) ||
               !isAbsolute(input.output) || !lstatSync(input.output).isDirectory()) {
      throw Error('Invalid sync request')
    }
    // The SDK may try dynamic registration again when refresh is rejected.
    // Scheduled reads cannot establish a new client or start a consent flow.
    const transport = interactive ? fetchFn : (url, init) => {
      const target = new URL(url instanceof Request ? url.url : url)
      if (target.origin !== origin && !target.pathname.startsWith('/.well-known/') &&
          target.pathname !== '/oauth/token') throw Error('Unexpected background request')
      return fetchFn(url, init)
    }
    client = await openClient({ slug: 'trello' }, input.credentials, event => {
      if (event.browser) {
        const url = new URL(event.browser)
        if (!interactive || url.origin !== 'https://auth.atlassian.com' || url.pathname !== '/authorize' ||
            !readOnly(url.searchParams.get('scope'))) throw Error('Unexpected authorization request')
        send({ browser: url.href })
      } else {
        if (!validGrant(event.credentials)) throw Error('Unexpected grant')
        grant = event.credentials
        // A rotated refresh token must survive a subsequent card read failure.
        if (!interactive) send({ credentials: grant })
      }
    }, transport)
    if (interactive) {
      if (!grant) throw Error('Missing grant')
      await checkTrello(client)
      send({ credentials: grant })
    } else {
      const cards = await trelloCards(client)
      publish(input.output, cards, input.credentials.tokens)
    }
    send({ connected: true })
  } catch (error) {
    const failure = error.code === 'DECLINED' ? 'DECLINED'
      : error.code === 'TOOL_UNAVAILABLE' ? 'tool' : client ? 'request' : 'login'
    send({ failure })
  } finally {
    await client?.close()
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const parent = process.ppid
  const watchdog = setInterval(() => { if (process.ppid !== parent) process.exit(1) }, 1000)
  let done = false, deadline
  const send = event => {
    if (done) return
    done = Boolean(event.failure || event.connected)
    process.stdout.write(JSON.stringify(event) + '\n')
  }
  try {
    const input = JSON.parse(readFileSync(0, 'utf8'))
    const interactive = input.action === 'connect'
    deadline = setTimeout(() => {
      if (!done) writeSync(1, JSON.stringify({ failure: interactive ? 'login' : 'request' }) + '\n')
      process.exit(1)
    }, interactive ? 240000 : 180000)
    await runTrello(input, send)
  } catch {
    send({ failure: 'login' })
  } finally {
    clearInterval(watchdog)
    clearTimeout(deadline)
  }
}
