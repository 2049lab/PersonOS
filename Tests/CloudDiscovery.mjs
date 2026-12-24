// Optional live check. Only public OAuth metadata GETs leave this process.
// Intercept registration and stop before navigating or exchanging a code.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const resources = resolve(process.argv[2] ?? '.build/PersonOS.app/Contents/Resources')
const { openClient } = await import(pathToFileURL(resources + '/Pico/cloud.mjs'))
const apps = JSON.parse(readFileSync(resources + '/CloudApps/catalog.json')).filter(app => app.direct)
const origins = new Set()
let failures = 0
async function check(app) {
  const key = app.direct + app.path
  if (origins.has(key)) return
  origins.add(key)
  const stop = Error('Browser intercepted')
  let server, registered
  async function intercept(input, init) {
    const req = new Request(input, init)
    const url = new URL(req.url)
    if (req.method === 'POST') {
      assert.equal(req.url, server.registration_endpoint)
      assert.ok(server.token_endpoint_auth_methods_supported.includes('none'))
      assert.ok(server.code_challenge_methods_supported.includes('S256'))
      const body = await req.json()
      assert.equal(body.token_endpoint_auth_method, 'none')
      registered = true
      return Response.json({ ...body, client_name: app.consentName ?? body.client_name, client_id: 'fixture-public-client' })
    }
    assert.equal(req.method, 'GET')
    assert.equal(req.headers.has('authorization'), false)
    assert.ok(url.pathname.startsWith('/.well-known/'))
    const res = await fetch(req)
    if (res.ok) {
      const metadata = await res.clone().json()
      if (metadata.authorization_endpoint) server = metadata
    }
    return res
  }
  try {
    await openClient(app, undefined, event => {
      const browser = new URL(event.browser)
      assert.equal(browser.hostname, app.oauthHost ?? app.direct)
      assert.equal(browser.searchParams.get('code_challenge_method'), 'S256')
      assert.ok(registered)
      throw stop
    }, intercept)
    throw Error('Expected browser event')
  } catch (error) {
    if (error !== stop) {
      console.error('FAIL', app.slug, error.message.slice(0,140))
      failures++
    } else console.log('PASS', app.slug, 'metadata and local authorization URL')
  }
}
for (let index = 0; index < apps.length; index += 4)
  await Promise.all(apps.slice(index,index+4).map(check))
assert.equal(failures, 0)
console.log('Checked', origins.size, 'services for', apps.length, 'apps')
