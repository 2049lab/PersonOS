// Exercise the real loopback callback. All provider requests use synthetic responses.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const worker = process.argv[2] ? pathToFileURL(resolve(process.argv[2], 'Pico/browser-login.mjs')) :
  new URL('../Mac/Pico/browser-login.mjs', import.meta.url)
const { browserLogin } = await import(worker)
const seen = new Set()

async function exercise(slug, mode = 'ok') {
  const mastodon = slug === 'mastodon'
  const host = mastodon ? 'https://mastodon.social' : 'https://lichess.org'
  const scope = mastodon ? 'profile' : 'puzzle:read'
  const messages = []
  let registered, browser, callback, exchanges = 0, checks = 0
  async function visit(url) {
    const params = url.searchParams
    assert.equal(url.origin, host)
    assert.equal(url.pathname, mastodon ? '/oauth/authorize' : '/oauth')
    assert.equal(params.get('scope'), scope)
    assert.equal(params.get('client_id'), mastodon ? 'registered-id' : 'personos-mac')
    assert.equal(params.get('response_type'), 'code')
    assert.equal(params.get('code_challenge_method'), 'S256')
    assert(!params.has('client_secret') && !params.has('code_verifier'))
    const state = params.get('state')
    assert.match(state, /^[A-Za-z0-9_-]{43}$/)
    assert(!seen.has(state))
    seen.add(state)
    const redirect = params.get('redirect_uri')
    assert.match(redirect, /^http:\/\/127\.0\.0\.1:\d+\/callback$/)
    if (mastodon) assert.equal(registered, redirect)
    const signal = AbortSignal.timeout(3000)
    const callback = redirect + '?state=' + state
    for (const invalid of [redirect + '?state=bad', callback + '&state=bad', callback.replace('/callback', '/extra')]) {
      assert.equal((await fetch(invalid + '&code=opaque', { signal })).status, 400)
    }
    const result = await fetch(callback + (mode === 'cancel' ? '&error=access_denied' : '&code=opaque'), { signal })
    assert.equal(result.status, 200)
    assert.equal(result.headers.get('cache-control'), 'no-store')
    assert(!(await result.text()).includes('opaque'))
  }
  async function transport(url, options) {
    assert.equal(options.redirect, 'error')
    assert(options.signal instanceof AbortSignal)
    const form = options.body
    if (url === 'https://mastodon.social/api/v1/apps') {
      assert(mastodon)
      assert.equal(form.get('client_name'), 'PersonOS')
      assert.equal(form.get('scopes'), scope)
      registered = form.get('redirect_uris')
      return Response.json({ client_id: 'registered-id', client_secret: 'private' })
    }
    if (url === host + (mastodon ? '/oauth/token' : '/api/token')) {
      exchanges++
      assert.equal(form.get('code'), 'opaque')
      assert.equal(form.get('grant_type'), 'authorization_code')
      assert.equal(form.get('client_id'), browser.searchParams.get('client_id'))
      assert.equal(form.get('client_secret'), mastodon ? 'private' : null)
      assert.equal(form.get('redirect_uri'), browser.searchParams.get('redirect_uri'))
      const challenge = createHash('sha256').update(form.get('code_verifier')).digest('base64url')
      assert.equal(challenge, browser.searchParams.get('code_challenge'))
      return Response.json({ token_type: 'Bearer', access_token: 'sample-token',
        scope: mode === 'wide' ? 'write' : mastodon ? scope : undefined })
    }
    checks++
    assert.equal(url, host + (mastodon ? '/api/v1/accounts/verify_credentials' : '/api/account'))
    assert.equal(options.headers.Authorization, 'Bearer sample-token')
    return Response.json(mode === 'invalid' ? {} : { id: mastodon ? '1234' : 'sample', name: 'Not forwarded' })
  }
  await browserLogin({ action: 'connect', slug }, event => {
    if (event.browser) {
      browser = new URL(event.browser)
      callback = visit(browser)
    } else messages.push(event)
  }, transport)
  await callback
  assert(browser)
  assert.equal(exchanges, mode === 'cancel' ? 0 : 1)
  assert.equal(checks, ['ok', 'invalid'].includes(mode) ? 1 : 0)
  const failure = { cancel: 'DECLINED', invalid: 'request', wide: 'login' }[mode]
  assert.deepEqual(messages, failure ? [{ failure }] : [{ credentials: { token: 'sample-token' } }, { connected: true }])
}

for (const slug of ['lichess', 'mastodon']) {
  for (const mode of ['ok', 'cancel', 'invalid', 'wide']) await exercise(slug, mode)
}
for (const input of [{ action: 'connect', slug: 'other' }, { action: 'sync', slug: 'mastodon' }]) {
  const output = []
  await browserLogin(input, event => output.push(event), () => output.push('unexpected request'))
  assert.deepEqual(output, [{ failure: 'login' }])
}
console.log('PASS  browser login, PKCE, callback validation, refusal, account check and scope limits')
