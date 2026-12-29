// A synthetic model on a random local port, used with Tests/run.sh --pico.
import { createServer } from 'node:http'
import { writeFile } from 'node:fs/promises'
import { once } from 'node:events'
import assert from 'node:assert/strict'

// Exercise the packaged folder tools without offering any external connector.
function folderTurn({ messages, tools }) {
  const request = messages.findLast(m => m.role === 'user')
  assert(JSON.stringify(request).includes('fixture-course-912'))
  assert(!tools.some(tool => /connector|gmail|sayver|search_personos/.test(tool.function.name)))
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
  if (text.includes('INSIGHT-FIXTURE')) {
    assert.ok(!body.tools && !text.includes('DEMO-NEVER-SHARE'))
    const input = body.input ?? body.messages?.at(-1)?.content ?? body.contents?.[0].parts[0].text
    assert.deepEqual(input.match(/^\[\d+\]/gm), ['[1]', '[2]'])
    assert.ok(input.includes('眼镜\nINSIGHT-FIXTURE 海边的蓝调时刻') && input.includes('手记\n下次日落后多留十分钟拍海面'))
    if (path === '/responses') assert.equal(body.store, false)
    const result = JSON.stringify({ observation: '两条记录都与海边的暮色有关。', question: '日落之后还想拍什么？', evidence: [2, 1] })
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
  const id = 'msg_' + Date.now()
  assert.equal(path, '/chat/completions')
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
  const response = folderTurn(body)
  chunk(response)
  chunk({}, response.tool_calls ? 'tool_calls' : 'stop')
  res.write('data: [DONE]\n\n')
  res.end()
})
server.listen(0, '127.0.0.1')
await once(server, 'listening')
await writeFile(process.argv[2], String(server.address().port))
