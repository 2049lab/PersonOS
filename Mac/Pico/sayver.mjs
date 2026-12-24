// Only the three public Sayver reads. Never forward model-supplied MCP names or argument bags.
export const sayverTools = ['search_events', 'read_event', 'list_todos']
const uuid = /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i
const day = value => {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return NaN
  const ms = Date.parse(value)
  return Number.isFinite(ms) && new Date(ms).toISOString().startsWith(value) ? ms : NaN
}

export function sayverQuery(app, input) {
  const { action, start, end, query, recording_id, event_id, status } = input
  if (action === 'connect' || action === 'check') return null
  if (action === 'preview') return { tool: app.tool, args: app.args, preview: true }
  if (action === 'sayver_list_todos' && ['open', 'completed', 'all'].includes(status))
    return { tool: 'list_todos', args: { status } }
  if (action === 'sayver_search_events') {
    const days = (day(end) - day(start)) / 86400000
    if (days >= 0 && days < 31 && start >= '1970-01-01' && end < '9999-01-01' &&
        (query === undefined || (typeof query === 'string' && [...query].length <= 100 && !/\p{Cc}/u.test(query))))
      return { tool: 'search_events', args: { start, end, ...(query ? { query } : {}) } }
  }
  if (action === 'sayver_read_event' && typeof recording_id === 'string' && uuid.test(recording_id) &&
      typeof event_id === 'string' && uuid.test(event_id))
    return { tool: 'read_event', args: { recording_id, event_id } }
  throw Error('Invalid Sayver query')
}

function check(ok) {
  if (!ok) throw Error('Unexpected Sayver result')
}

function field(text, length) {
  check(typeof text === 'string')
  return [...text].slice(0, length).join('')
}

function todos(data, limit) {
  check(Array.isArray(data.todos) && data.todos.length <= limit)
  return data.todos.map(row => {
    check(typeof row.completed === 'boolean' && row.text?.trim())
    return {
      text: field(row.text, 1000), completed: row.completed,
      assignee: field(row.assignee ?? '', 100), due_date: field(row.due_date ?? '', 40),
    }
  })
}

function event(row) {
  return { title: field(row.title, 240), local_time: field(row.local_time, 40) }
}

// Keep the permission-dependent distinction between absent and empty related todos.
export function sayverReply({ tool, args, preview }, data) {
  let sayver
  if (tool === 'list_todos') {
    check(data.completion_filter === args.status && typeof data.partial === 'boolean')
    const items = todos(data, 30)
    check(items.every(item => args.status === 'all' || item.completed === (args.status === 'completed')))
    if (preview) {
      const lines = items.slice(0, 10).map(item => field(item.text.replace(/\s+/g, ' ').trim(), 140))
      return { connected: true, lines }
    }
    sayver = { todos: items, partial: data.partial, status: args.status }
  } else if (tool === 'search_events') {
    check(Array.isArray(data.events) && data.events.length <= 20 && typeof data.partial === 'boolean')
    const events = data.events.map(row => {
      check(typeof row.event_id === 'string' && uuid.test(row.event_id) &&
            typeof row.recording_id === 'string' && uuid.test(row.recording_id))
      return { ...event(row), event_id: row.event_id, recording_id: row.recording_id, summary: field(row.summary, 500) }
    })
    sayver = { events, partial: data.partial }
  } else {
    check(tool === 'read_event' && data.recording_id === args.recording_id && data.event_id === args.event_id &&
          typeof data.summary_partial === 'boolean')
    sayver = { ...event(data), summary: field(data.summary, 6000), summary_partial: data.summary_partial,
      short_summary: field(data.short_summary, 500) }
    if (Object.hasOwn(data, 'todos')) {
      check(typeof data.todos_partial === 'boolean')
      sayver.todos = todos(data, 20)
      sayver.todos_partial = data.todos_partial
    }
  }
  return { connected: true, sayver }
}
