// Only the selected session's visible assistant output crosses the UI boundary.
// Never forward raw events, reasoning, tool arguments, provider errors or summaries.
const tools = new Map([
  ['pico_search', '搜索资料'],
  ['pico_inspect', '核对摘录'],
  ['pico_challenge', '核对反例'],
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
      progress('正在分析')
      send({ type: 'delta', text: p.delta })
    }
    if (type === 'session.compacted') {
      send({ type: 'step', text: '已整理分析上下文' })
      progress('正在分析')
    }
    if (type === 'session.status' && p.status.type === 'retry') {
      progress('正在重试 · 第 ' + p.status.attempt + ' 次')
      send({ type: 'step', text: '第 ' + p.status.attempt + ' 次重试' })
    }
  }
}
