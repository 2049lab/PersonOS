// A synthetic model on a random local port, used with Tests/run.sh --pico.
import { createServer } from 'node:http'
import { writeFile } from 'node:fs/promises'
import { once } from 'node:events'
import assert from 'node:assert/strict'

// Exercise the actual packaged OpenCode tool loop. Model results depend on
// what returned from MCP, not just on the presence of tool names.
function connectorTurn(body) {
  const messages = body.messages
  const start = messages.findLastIndex(m => m.role === 'user')
  const question = JSON.stringify(messages[start])
  if (question.includes('OWNER-FOLLOW-FIXTURE')) {
    assert(!JSON.stringify(messages).includes('test-source-9c21'))
    return {content: question.includes('SOURCE-FOUND') ? 'FOLLOWED' : 'LOST'}
  }
  if (question.includes('LOOKUP-FIXTURE')) {
    assert(body.tools.some(t => t.function.name === 'pico_search_personos'))
    const outputs = messages.slice(start).filter(m => m.role === 'tool')
    if (outputs.length) return {content: JSON.stringify(outputs).includes('test-source-9c21') ? 'SOURCE-FOUND' : 'MISSING'}
    assert(!JSON.stringify(messages).includes('test-source-9c21'))
    return {tool_calls: [{index: 0, id: 'owner', type: 'function',
      function: {name: 'pico_search_personos', arguments: JSON.stringify({query: 'test-source-9c21'})}}]}
  }
  if (question.includes('fixture-course-912')) {
    const step = messages.filter(m => m.role === 'tool').length
    const action = [
      ['frame', { target:'组织管理', alternative:'个人经历', skills:['lesson'] }],
      ['sample', { ids: [1, 2] }],
      ['trial', { check:{id:2,quote:'先明确交付范围',note:'课程讲的是方法'}, rules: [{match: '*', mode: 'document', focus: '教学内容'}] }],
      ['finish', { purpose: '管理入门', rationale: '课程说明和样例一致', uncertainty: '仅核对开头',
        findings: [{id:2, title:'分工', voice:'material', views:['knowledge'], insight:'交接前要有明确边界', quote:'先明确交付范围'}], evidence:[1,2] }],
    ][step]
    if (!action) return {content: 'OK'}
    return {tool_calls:[{index:0, id:'doc' + step, type:'function',
      function:{name:'pico_' + action[0], arguments:JSON.stringify(action[1])}}]}
  }
  const status = question.includes('你能访问我的 gmail 了吗')
  const read = question.includes('查一下未读邮件并总结第一封')
  const slack = question.includes('列出 Slack 的公开频道')
  const sayver = question.includes('查 Sayver 方案会的待办')
  const denied = question.includes('拒绝读取测试')
  const revoked = question.includes('已移除邮箱')
  if (!status && !read && !slack && !sayver && !denied && !revoked) return
  const names = body.tools.map(t => t.function.name)
  const history = JSON.stringify(body.messages)
  const output = messages.slice(start).filter(m => m.role === 'tool')
  const last = JSON.stringify(output.at(-1) ?? {})
  assert.ok(names.includes('pico_list_connectors'))
  assert.ok(!names.some(name => /send|delete|write|execute|manage/.test(name)))
  assert.equal(names.includes('pico_gmail_search'), !revoked)
  assert.equal(names.includes('pico_gmail_read'), !revoked)
  assert.ok(!history.includes('DEMO-NEVER-SHARE'))
  if (revoked) {
    assert.ok(!history.includes('DEMO-AGENDA'))
    assert.ok(!history.includes('Gmail (gmail)'))
    return { content: 'REMOVED' }
  }
  assert.ok(history.includes('Gmail (gmail)'))
  const call = (name, args) => ({ tool_calls: [{
    index: 0, id: 'test' + Date.now(), type: 'function',
    function: { name: 'pico_' + name, arguments: JSON.stringify(args) },
  }] })
  if (status) {
    if (!output.length) return call('list_connectors', {})
    assert.ok(last.includes('Gmail') && !last.includes('DEMO-AGENDA'))
    return { content: 'CONNECTED' }
  }
  if (slack) {
    if (!output.length) return call('read_connector', { app: 'slack' })
    assert.ok(last.includes('demo-public'))
    return { content: 'CHANNELS' }
  }
  if (sayver) {
    assert.ok(names.includes('pico_sayver_list_todos'))
    if (!output.length) return call('sayver_search_events', { start: '2026-12-15', end: '2026-12-15', query: '方案' })
    if (output.length === 1) {
      const text = output[0].content
      const hits = JSON.parse(typeof text === 'string' ? text : text[0].text).result.events
      assert.ok(hits[0].event_ref && !hits[0].recording_id && !hits[0].event_id)
      return call('sayver_read_event', { event_ref: hits[0].event_ref })
    }
    assert.ok(last.includes('DEMO-TODO'))
    return { content: 'SAYVER-SUMMARY' }
  }
  if (!output.length) return call('gmail_search', { query: 'in:inbox is:unread', limit: 3 })
  if (denied) {
    assert.ok(last.includes('未允许') && !last.includes('DEMO-AGENDA'))
    return { content: 'DENIED' }
  }
  if (output.length === 1) {
    assert.ok(last.includes('192fa183543e982a') && last.includes('DEMO-SUBJECT'))
    return call('gmail_read', { message_id: '192fa183543e982a' })
  }
  assert.ok(last.includes('DEMO-AGENDA'))
  return { content: 'MAIL-SUMMARY' }
}

const server = createServer(async (req, res) => {
  let text = ''
  for await (const c of req) text += c
  const body = JSON.parse(text)
  const path = req.url.split('?')[0]
  const authorized =
    req.headers.authorization === 'Bearer fictional' ||
    req.headers['x-api-key'] === 'fictional' ||
    req.headers['x-goog-api-key'] === 'fictional'
  if (!authorized || req.headers['x-probe'] !== 'ok' || text.includes('fictional')) {
    res.writeHead(403).end()
    return
  }
  assert.ok(!text.includes('LOCAL-INSIGHT-'), 'Insight disclosed a withheld excerpt or local metadata')
  const insight = text.includes('INSIGHT-FIXTURE')
  if (insight || text.includes('判断新消息属于') || text.includes('你为私人助手整理活动')) {
    assert.ok(!body.tools && !text.includes('DEMO-NEVER-SHARE'))
    const input = body.input ?? body.messages?.at(-1)?.content ?? body.contents?.[0].parts[0].text
    let result
    if (insight) {
      assert.deepEqual(input.match(/^\[\d+\]/gm), ['[1]', '[2]'])
      assert.ok(input.includes('眼镜\nINSIGHT-FIXTURE 海边的蓝调时刻') && input.includes('手记\n下次日落后多留十分钟拍海面'))
      if (path === '/responses') assert.equal(body.store, false)
      result = JSON.stringify({ observation: '两条记录都与海边的暮色有关。', question: '日落之后还想拍什么？', evidence: [2, 1] })
    } else {
      const prompt = JSON.parse(input)
      const selection = prompt.activities?.find(item => item.title === '山野手册封面校样')
      const match = prompt.question === 'invalid' ? 500 : prompt.question.includes('纸样') ? selection?.index : 0
      result = JSON.stringify(prompt.activities ? { match } : {
        title: '山野手册封面校样', summary: '纸张已定为暖白色，周五核对样张。', topic: 'writing',
      })
    }
    const payload = {
      '/chat/completions': { choices: [{ message: { content: result } }] },
      '/responses': { output: [{ type: 'message', content: [{ type: 'output_text', text: result }] }] },
      '/v1/messages': { content: [{ type: 'text', text: result }] },
      '/models/pico-test:generateContent': { candidates: [{ content: { parts: [{ text: result }] } }] },
    }[path]
    assert.ok(payload)
    res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(payload))
    return
  }
  res.writeHead(200, { 'Content-Type': 'text/event-stream' })
  const send = (data) => res.write('data: ' + JSON.stringify(data) + '\n\n')
  const event = (data) => {
    res.write('event: ' + data.type + '\n')
    send(data)
  }
  const id = 'msg_' + Date.now()
  const result = text.includes('FIRST-681') ? 'FIRST-RECEIVED' : 'ANSWER'
  if (path === '/chat/completions') {
    if (!body.max_completion_tokens || body.max_tokens) throw Error('maxTokensField lost')
    const chunk = (delta, finish_reason = null) =>
      send({
        id,
        model: body.model,
        created: 1,
        object: 'chat.completion.chunk',
        choices: [{ index: 0, delta, finish_reason }],
      })
    chunk({ role: 'assistant' })
    const response = connectorTurn(body) ?? { content: result }
    chunk(response)
    chunk({}, response.tool_calls ? 'tool_calls' : 'stop')
    res.write('data: [DONE]\n\n')
  } else if (path === '/responses') {
    if (body.store !== false) throw Error('Unexpected storage')
    const item = { type: 'message', id, role: 'assistant', content: [], status: 'in_progress' }
    const response = {
      id: 'resp_1',
      object: 'response',
      created_at: 1,
      model: body.model,
      status: 'in_progress',
      output: [],
    }
    event({ type: 'response.created', response })
    event({ type: 'response.output_item.added', output_index: 0, item })
    event({
      type: 'response.output_text.delta',
      output_index: 0,
      item_id: id,
      content_index: 0,
      delta: result,
    })
    item.content = [{ type: 'output_text', text: result, annotations: [] }]
    item.status = 'completed'
    event({ type: 'response.output_item.done', output_index: 0, item })
    event({
      type: 'response.completed',
      response: {
        ...response,
        status: 'completed',
        output: [item],
        usage: { input_tokens: 51, output_tokens: 8, total_tokens: 59 },
      },
    })
  } else if (path === '/v1/messages') {
    const usage = { input_tokens: 51, output_tokens: 8 }
    event({
      type: 'message_start',
      message: { id, type: 'message', role: 'assistant', model: body.model, content: [], usage },
    })
    event({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } })
    event({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: result } })
    event({ type: 'content_block_stop', index: 0 })
    event({ type: 'message_delta', delta: { stop_reason: 'end_turn', stop_sequence: null }, usage })
    event({ type: 'message_stop' })
  } else if (path === '/models/pico-test:streamGenerateContent') {
    send({
      candidates: [
        { content: { role: 'model', parts: [{ text: result }] }, finishReason: 'STOP', index: 0 },
      ],
      usageMetadata: { promptTokenCount: 51, candidatesTokenCount: 8, totalTokenCount: 59 },
    })
  } else throw Error('Unexpected route ' + path)
  res.end()
})
server.listen(0, '127.0.0.1')
await once(server, 'listening')
await writeFile(process.argv[2], String(server.address().port))
