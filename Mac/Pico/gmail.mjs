// Chat can only search metadata or open one message from the current search.
// Never forward the provider response, raw headers, MIME payloads or attachments.
const idPattern = /^[a-f0-9]{10,20}$/i

export function mailRequest({ slug, action, query, limit, message_id }) {
  if (slug !== 'gmail') throw Error('Wrong connector')
  if (action === 'gmail_search' && Number.isInteger(limit) && limit >= 1 && limit <= 10 &&
      typeof query === 'string' && query.length <= 512 && !/[\x00-\x1f]/.test(query)) {
    return { tool: 'GMAIL_FETCH_EMAILS', args: {
      query: query.trim() || 'in:inbox', max_results: limit, verbose: false, include_payload: false,
    } }
  }
  if (action === 'gmail_read' && typeof message_id === 'string' && idPattern.test(message_id)) {
    return { tool: 'GMAIL_FETCH_MESSAGE_BY_MESSAGE_ID', args: { message_id, format: 'full' } }
  }
  throw Error('Invalid Gmail query')
}

function clean(value, limit) {
  if (typeof value === 'string') return value.replace(/\s+/g, ' ').trim().slice(0, limit) || undefined
}

function header(row, key) {
  const headers = row.payload?.headers ?? row.headers
  if (Array.isArray(headers)) return headers.find(h => typeof h?.name === 'string' && h.name.toLowerCase() === key)?.value
  return headers?.[key] ?? headers?.[key[0].toUpperCase() + key.slice(1)]
}

function content(part, type, depth = 0) {
  if (!part || depth > 6 || part.filename || part.body?.attachmentId ||
      /^attachment/i.test(header(part, 'content-disposition') ?? '')) return
  if (part.mimeType === type && typeof part.body?.data === 'string') {
    return Buffer.from(part.body.data.slice(0, 65536), 'base64url').toString('utf8')
  }
  if (Array.isArray(part.parts) && part.mimeType !== 'message/rfc822') {
    for (const child of part.parts.slice(0, 30)) {
      const text = content(child, type, depth + 1)
      if (text) return text
    }
  }
}

function message(row, expectedID) {
  if (!row || typeof row !== 'object' || Array.isArray(row) || row.error || row.successful === false)
    throw Error('Invalid message')
  const id = row.messageId ?? row.message_id ?? row.id
  if (expectedID && id && expectedID !== id) throw Error('Wrong message')
  const fields = {
    message_id: typeof id === 'string' && idPattern.test(id) ? id : expectedID,
    subject: clean(row.subject ?? row.Subject ?? header(row, 'subject'), 250),
    sender: clean(row.sender ?? row.from ?? header(row, 'from'), 180),
    date: clean(row.messageTimestamp ?? row.timestamp ?? row.date ?? header(row, 'date'), 96),
    snippet: clean(row.snippet ?? row.preview?.body, 320),
  }
  if (expectedID) {
    const plain = content(row.payload, 'text/plain') ?? row.messageText ?? row.message_text ?? row.text ?? row.body?.text
    const html = typeof plain === 'string' && plain.trim() ? null : content(row.payload, 'text/html')
    const body = html ? html.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ').replace(/<[^>]*>/g, ' ') : plain
    const text = clean(body, 6001)
    if (text) fields.body = text.slice(0, 6000)
    if (text?.length > 6000) fields.truncated = 'true'
    if (!text && !id && !fields.subject && !fields.snippet) throw Error('Missing message')
    if (!text) fields.body_unavailable = 'true'
  }
  const filtered = Object.fromEntries(Object.entries(fields).filter(([, value]) => value))
  if (!Object.keys(filtered).length) throw Error('Missing message fields')
  return filtered
}

export function mailResults(data, request) {
  if (typeof data === 'string') data = JSON.parse(data)
  if (request.action === 'gmail_read') {
    const row = data?.message && typeof data.message === 'object' ? data.message : data
    return [message(row, request.message_id)]
  }
  const rows = Array.isArray(data) ? data : data?.messages ?? data?.emails
  if (!Array.isArray(rows)) throw Error('Unexpected Gmail result')
  return rows.slice(0, request.limit).map(row => message(row))
}
