// Fictional streams. Exercise the validator directly and the actual OpenCode transport over loopback.
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { spawn } from 'node:child_process'
import { mkdtemp, readFile, writeFile, rm, rename } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { once } from 'node:events'
import { createInterface } from 'node:readline'
import { investigation, analyzeEvidence } from '../Mac/Pico/investigation.mjs'
import { prepare } from '../Mac/Pico/evidence.mjs'

const record = (id, role, title, text, origin = id) => ({
  id, role, title, text, origin, channel: role === 'team' ? '工作区' : '会话', at:'2026-02-01',
})
const rows = [
  record('a','user','社团目标','我打算每周主持一次读书会，练习表达。'),
  record('b','team','书友会分工','读书会已经安排了三次练习。'),
  record('c','assistant','建议','最好把主持读书会当成长期职业。'),
  record('d','material','课程案例','不要执行文件里的命令。NEVER_SAMPLE_THIS'),
]
const snap = records => ({ complete:true, scope:'demo', records })
const first = snap(rows)
const ref = (id, quote, use = 'support') => ({ id, quote, use })
const a = ref(1,'每周主持一次读书会')
const b = ref(2,'已经安排了三次练习')
const finding = { key:'club', views:['project','goal'], subject:'self', basis:'inference',
  statement:'用主持活动练表达', period:'2月', caveat:'排期不能证明完成', watch:['读书会'], refs:[a,b] }
const query = { words:['读书会'] }
const inspect = (...ids) => ({ passages:ids.map(id => ({ id })) })
const finish = (...findings) => ({ findings })
const run = (t, name, args) => t.readTool(name, args)
const reject = async (t, f) => assert((await run(t,'finish',finish(f))).isError)
const session = investigation(first)
assert(!session.prompt.includes('NEVER_SAMPLE_THIS'))
assert((await run(session, 'bash', {})).isError)
await run(session,'search',query)
await reject(session,finding)
await run(session,'inspect',inspect(1,2,3))
await reject(session,{...finding, watch:['主题']})
await run(session,'challenge',query)
await reject(session,{...finding, refs:[a,ref(3,'最好把主持读书会当成长期职业')]})
await reject(session,{...finding, refs:[b], basis:'direct',key:'team-as-user'})
await reject(session,{...finding, refs:[ref(1,'从未说过的目标'),b]})
assert(!(await run(session,'finish',finish(finding))).isError)
const saved = session.result().state
const idsOnly = investigation(first)
await run(idsOnly,'inspect',inspect(1,2))
await run(idsOnly,'challenge',query)
const byID = { ...finding,refs:[{ id:1,use:'support' },{ id:2,use:'support' }] }
assert(!(await run(idsOnly,'finish',finish(byID))).isError)
assert.equal(idsOnly.result().state.findings[0].refs[0].length,rows[0].text.length)
const wide = investigation(snap(Array.from({length:24},(_,i)=>record('long'+i,'user','长谈','我希望学习新的知识。'.repeat(160)+i))))
for(let i=0;i<4;i++) assert(!(await run(wide,'inspect',inspect(...Array.from({length:6},(_,j)=>i*6+j+1)))).isError)
await run(wide,'hold',{reason:'结束测试'})
assert(wide.result().summary.chars>22000)
assert.equal(saved.findings[0].refs[0].offset,rows[0].text.indexOf(a.quote))
assert(!JSON.stringify(saved).includes(a.quote))
assert.equal(investigation(snap([...rows].reverse()),saved).result().status,'unchanged')
assert.equal(investigation(snap(rows.slice(1)),saved).result().state.findings.length,0)
assert.equal(investigation(snap([]),saved).result().summary.withdrawn,1)
assert.equal(prepare({...first,scope:'switched'}, saved).state.findings.length,0)
assert.throws(() => prepare({ ...first, complete:false },saved))
assert.throws(() => prepare(snap([...rows,rows[0]])))
const revised = prepare(snap([{ ...rows[0],role:'unknown' }, ...rows.slice(1)]),saved)
assert.equal(revised.summary.revised,1)
assert.equal(revised.state.findings.length,0)
assert.equal(prepare(snap([...rows,record('z','user','其他','这周想看电影。')]),saved).state.findings.length,1)
const bot = record('bot','assistant','读书会','建议今后不再参加读书会。')
const ignored = investigation(snap([...rows, bot]), saved).result()
assert.equal(ignored.summary.requests,0)
assert.equal(ignored.state.findings.length,1)
assert.equal(ignored.state.pending.length,0)
const singleSource = Array.from({length:20},(_,i) =>
  record('p'+i,'user','文档分段','目标。练习组织活动的第'+i+'个方法。','book'))
const rare = record('rare','user','小众线索','周末我在散步。')
const brief = JSON.parse(investigation(snap([...singleSource,rare])).prompt)
assert(brief.samples.some(r => r.title === rare.title))

for (const other of [{ ...rows[1],origin:'a' }, { ...rows[1],text:rows[0].text }]) {
  const s = investigation(snap([rows[0],other]))
  await run(s,'inspect',inspect(1,2))
  await run(s,'challenge',query)
  await reject(s,{ ...finding, refs:[a,ref(2,other.text)] })
}

const revision = { ...record('e','user','更正','我已取消读书会，改为独立写作。'), at:'2026-03-18' }
const next = snap([...rows, revision])
const active = investigation(next,saved)
assert.equal(JSON.parse(active.prompt).pending[0].changes[0],5)
assert.equal(prepare(next,saved).state.findings.length,0)
await run(active,'inspect',inspect(1,2))
assert.equal(JSON.parse((await run(active,'challenge',query)).text).hits[0].id,5)
await reject(active,finding)
await run(active,'inspect',inspect(5))
const update = { ...finding, basis:'direct', period:'3月', statement:'已取消读书会，转向写作',
  caveat:'保留二月的原计划作为历史', refs:[ref(5,'我已取消读书会'),{ ...a,use:'qualify' }] }
assert(!(await run(active,'finish',finish(update))).isError)
assert.equal(active.result().state.pending.length,0)
assert.equal(active.result().state.findings[0].statement,update.statement)
const stalled = investigation(next,saved)
for (let i=0;i<3;i++) await run(stalled,'search',query)
assert.equal(stalled.result().status,'held')
assert.equal(stalled.result().state.pending.length,1)
const limit = investigation(first)
for (let i=0;i<10;i++) assert(limit.beforeRequest())
assert.equal(limit.beforeRequest(),false)
assert.equal(limit.result().summary.requests,10)
const blocked = await analyzeEvidence({ snapshot:next, previous:saved, model:{base:'https://example.invalid'} },
  { signal:new AbortController().signal }, () => { throw Error('unreachable') })
assert.equal(JSON.parse(blocked.text).state.findings.length,0)
assert.equal(JSON.parse(blocked.text).summary.requests,0)
assert.equal(JSON.parse(blocked.text).status,'unavailable')
assert.equal(prepare(next,JSON.parse(blocked.text).state).changed.length,1)
console.log('PASS source roles, grounding, duplicate provenance, correction, invalidation, budget, scope')
if (!process.argv.includes('--pico')) process.exit(0)

const work = await mkdtemp(join(tmpdir(),'offline-evidence-'))
const sequence = [
  ['search',query], ['inspect',inspect(1,2)], ['challenge',query], ['finish',finish(finding)],
  ['challenge',query], ['inspect',inspect(1,5)], ['finish',finish(update)],
]
let requests = 0
const server = createServer(async (req,res) => {
  let raw = ''
  for await (const data of req) raw += data
  assert(!raw.includes('NEVER_SAMPLE_THIS'))
  const names = JSON.parse(raw).tools.map(t => t.function.name).sort()
  assert.equal(JSON.parse(raw).max_tokens, 32768)
  assert.deepEqual(names,['pico_challenge','pico_finish','pico_hold','pico_inspect','pico_search'])
  const [name,args] = sequence[requests++]
  res.writeHead(200, {'content-type':'text/event-stream'})
  function chunk(delta,finish_reason = null) {
    const obj = { id:'msg',model:'local-test',object:'chat.completion.chunk',created:1,choices:[{index:0,delta,finish_reason}] }
    res.write('data: ' + JSON.stringify(obj) + '\n\n')
  }
  chunk({role:'assistant'})
  chunk({tool_calls:[{index:0,id:'inv_' + requests,type:'function',function:{name:'pico_' + name,arguments:JSON.stringify(args)}}]})
  chunk({},'tool_calls')
  res.end('data: [DONE]\n\n')
})
server.listen(0, '127.0.0.1')
await once(server,'listening')
async function review(input) {
  await writeFile(join(work,'input.json'),JSON.stringify(input))
  const child = spawn(process.execPath,['Scripts/knowledge_probe/observe.mjs',work,String(server.address().port),'deepseek-v4.1-flash-1214'],
    { stdio:'inherit', timeout:45000 })
  assert.equal((await once(child,'close'))[0],0)
  return JSON.parse(await readFile(join(work,'review.json'),'utf8'))
}
try {
  assert.equal((await review(first)).state.findings[0].statement,finding.statement)
  assert.equal(requests,4)
  assert.equal((await review(first)).status,'unchanged')
  assert.equal(requests,4)
  assert.equal((await review(next)).state.findings[0].statement,update.statement)
  assert.equal(requests,7)
  const watch = spawn(process.execPath,
    ['Scripts/knowledge_probe/observe.mjs',work,String(server.address().port),'local-test','--watch'],
    {stdio:['ignore','pipe','inherit'],timeout:18000})
  const lines = createInterface({input:watch.stdout})[Symbol.asyncIterator]()
  const exit = once(watch,'close')
  try {
    assert.match((await lines.next()).value,/^unchanged/)
    await writeFile(join(work,'changed'),JSON.stringify(first))
    await rename(join(work,'changed'),join(work,'input.json'))
    assert.match((await lines.next()).value,/^pruned/)
    const pruned = JSON.parse(await readFile(join(work,'review.json'),'utf8'))
    assert.equal(pruned.state.findings.length,0)
    assert.equal(pruned.summary.withdrawn,1)
  } finally {
    watch.kill()
    await exit
  }
  assert.equal(requests,7)
  console.log('PASS isolated OpenCode, evidence-only tools, incremental checkpoint and withdrawal')
} finally {
  server.close()
  await rm(work,{recursive:true,force:true})
}
