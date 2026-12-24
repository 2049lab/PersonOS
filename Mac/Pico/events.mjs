// Only the selected session's visible assistant output crosses the UI boundary.
// Never forward raw events, reasoning, tool arguments, provider errors or summaries.
const tools = new Map([
  ['pico_list_connectors', '查看已连接应用'],
  ['pico_read_connector', '查询云端应用'],
  ['pico_gmail_search', '搜索 Gmail'],
  ['pico_gmail_read', '读取 Gmail 邮件'],
  ['pico_sayver_search_events', '搜索 Sayver 事件'],
  ['pico_sayver_read_event', '读取 Sayver 事件摘要'],
  ['pico_sayver_list_todos', '查询 Sayver 待办'],
])

export function turnEvents(sessionID, send) {
  const assistants = new Set()
  const visible = new Set()
  const reported = new Set()
  let status
  function progress(text) {
    if (text === status) return
    status = text
    send({ type: 'progress', text })
  }
  return ({ type, properties: p }) => {
    if (p?.sessionID !== sessionID) return
    if (type === 'message.updated' && p.info.role === 'assistant') {
      if (p.info.summary) progress('正在整理上下文')
      else assistants.add(p.info.id)
    }
    if (type === 'message.part.updated') {
      const part = p.part
      if (part.type === 'compaction') progress('正在整理上下文')
      if (!assistants.has(part.messageID)) return
      if (part.type === 'reasoning' && !part.time?.end) progress('正在思考')
      if (part.type === 'text' && !part.synthetic && !part.ignored) visible.add(part.id)
      if (part.type === 'tool' && tools.has(part.tool)) {
        const name = tools.get(part.tool)
        if (part.state.status === 'running') progress('正在' + name)
        if (['completed', 'error'].includes(part.state.status) && !reported.has(part.id)) {
          reported.add(part.id)
          send({ type: 'step', text: name + (part.state.status === 'error' ? '失败' : '') })
          progress('正在处理工具结果')
        }
      }
    }
    if (type === 'message.part.delta' && p.field === 'text' && visible.has(p.partID)) {
      progress('正在回答')
      send({ type: 'delta', text: p.delta })
    }
    if (type === 'session.compacted') {
      send({ type: 'step', text: '已整理对话上下文' })
      progress('正在回答')
    }
    if (type === 'session.status' && p.status.type === 'retry') {
      progress('正在重试 · 第 ' + p.status.attempt + ' 次')
      send({ type: 'step', text: '第 ' + p.status.attempt + ' 次重试' })
    }
  }
}
