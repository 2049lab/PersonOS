// Static read operations only. A remote tools/list response may confirm a tool, never add a new action.
import { sayverQuery, sayverReply, sayverTools } from './sayver.mjs'

const lookups = {
  jira: 'getAccessibleAtlassianResources',
  confluence: 'getAccessibleAtlassianResources',
  typeform: 'accounts-list_accounts',
  calendly: 'users-get_current_user',
}
const aliases = {
  jira: ['getVisibleJiraProjects'],
  confluence: ['getConfluenceSpaces'],
}
function unavailable() {
  return Object.assign(Error('Read operation unavailable'), { code: 'TOOL_UNAVAILABLE' })
}

function toolKey(name) {
  return name.replace(/[_.-]/g, '').toLowerCase()
}

async function discover(client, app) {
  const sayver = app.slug === 'sayver'
  const wanted = sayver ? sayverTools : [app.tool, lookups[app.slug]].filter(Boolean)
  const found = new Map()
  const seen = new Set()
  let cursor
  do {
    if (seen.has(cursor) || seen.size >= 20) throw unavailable()
    seen.add(cursor)
    const page = await client.listTools(cursor ? { cursor } : {})
    for (const tool of page.tools) {
      if (tool.annotations?.destructiveHint === true) continue
      if (sayver) {
        if (wanted.includes(tool.name) && tool.annotations?.readOnlyHint === true) found.set(tool.name, tool)
        continue
      }
      for (const name of wanted) {
        const accepted = name === app.tool ? [name, ...aliases[app.slug] ?? []] : [name]
        if (accepted.some(candidate => toolKey(candidate) === toolKey(tool.name))) {
          if (!found.has(name) || name === tool.name) found.set(name, tool)
        }
      }
    }
    if (found.size === wanted.length) return found
    cursor = page.nextCursor
  } while (cursor)
  throw unavailable()
}

function decode(value) {
  if (typeof value !== 'string') return value
  const text = value.trim().replace(/^```(?:json)?\s*([\s\S]+?)\s*```$/i, '$1')
  try { return JSON.parse(text) } catch { return text }
}

function unwrap(value) {
  for (let i = 0; i < 4; i++) {
    value = decode(value)
    if (!value || typeof value !== 'object' || Array.isArray(value)) break
    if (value.error || value.successful === false) throw Error('Tool error')
    const nested = value.data ?? value.result
    if (nested == null) break
    value = nested
  }
  return value
}

async function read(client, tool, args) {
  // Some servers describe their optional query parameters as required nullable fields.
  const { properties = {}, required = [] } = tool.inputSchema ?? {}
  const params = { ...args }
  for (const key of required) {
    if (Object.hasOwn(params, key)) continue
    const prop = properties[key]
    if (prop?.anyOf?.some(option => option.type === 'null') ||
        (Array.isArray(prop?.type) && prop.type.includes('null'))) params[key] = null
    else throw unavailable()
  }
  const result = await client.callTool({ name: tool.name, arguments: params })
  if (result.isError) throw Error('Tool failed')
  if (result.structuredContent) return unwrap(result.structuredContent)
  const parts = (result.content ?? []).filter(item => item.type === 'text').map(item => unwrap(item.text))
  if (!parts.length) throw Error('Empty response')
  return parts.length === 1 ? parts[0] : parts
}

// The only values carried over between tool calls are verified provider IDs, never URLs from the user.
function choices(data, slug) {
  const rows = Array.isArray(data) ? data : data?.accounts ?? data?.items ?? data?.resources ?? data?.sites
  if (!Array.isArray(rows)) throw Error('Missing account list')
  const result = new Map()
  for (const row of rows) {
    const id = row?.id ?? row?.cloudId ?? row?.account_id
    if (typeof id !== 'string' || !/^[a-zA-Z0-9_-]{1,128}$/.test(id)) continue
    if (slug !== 'typeform' && Array.isArray(row.scopes) && row.scopes.length > 0 &&
        !row.scopes.some(s => String(s).includes(slug))) continue
    const name = row.name ?? row.account_name ?? row.display_name
    const label = typeof name === 'string' && name.trim() ? name.trim().slice(0, 100) : id
    result.set(id, { id, name: label })
  }
  return [...result.values()]
}

function eventHost(data) {
  const uri = (data?.resource ?? data?.user ?? data)?.uri
  if (typeof uri !== 'string' || !/^https:\/\/api\.calendly\.com\/users\/[a-zA-Z0-9_-]+$/.test(uri))
    throw Error('Invalid Calendly host')
  return uri
}

function previewLines(data, slug, titles) {
  const names = titles(data, slug)
  if (names.length) return names
  // Sentry and Todoist can return Markdown when the client doesn't render MCP Apps.
  const parts = Array.isArray(data) ? data : [data]
  for (const text of parts) {
    if (typeof text !== 'string') continue
    for (const line of text.split(/\r?\n/)) {
      let label
      if (slug === 'sentry') {
        label = line.match(/^#{2,3}\s+(?:\*\*|\x60)?([a-zA-Z0-9_-]+)(?:\*\*|\x60)?\s*$/)?.[1]
      } else if (slug === 'todoist') {
        label = line.match(/^(?:[-*]|\d+\.)\s+(?:\*\*|\[)([^\]*]+?)(?:\*\*|\])/u)?.[1]
      }
      if (label && !/https?:|token|password|secret/i.test(label)) names.push(label.trim().slice(0, 140))
      if (names.length >= 10) return names
    }
  }
  return names
}

export async function directRequest(client, app, input, titles) {
  const query = app.slug === 'sayver' ? sayverQuery(app, input) : null
  const tools = await discover(client, app)
  if (query) {
    const data = await read(client, tools.get(query.tool), query.args)
    return sayverReply(query, data)
  }
  if (input.action !== 'preview') return { connected: true }
  const tool = tools.get(app.tool)
  const args = { ...app.args }
  const lookup = tools.get(lookups[app.slug])
  if (lookup) {
    const data = await read(client, lookup, {})
    if (app.slug === 'calendly') args.user = eventHost(data)
    else {
      const options = choices(data, app.slug)
      if (!options.length) return { connected: true, lines: [] }
      const selected = options.length === 1 && !input.selection ? options[0] : options.find(x => x.id === input.selection)
      if (!selected) return { connected: true, options }
      if (app.slug === 'typeform') args.account_id = selected.id
      else args.cloudId = selected.id
    }
  }
  const data = await read(client, tool, args)
  return { connected: true, lines: previewLines(data, app.slug, titles) }
}
