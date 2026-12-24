// An actual OpenCode session with a scripted loopback provider. No user files or credentials.
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { spawn } from 'node:child_process'
import { mkdtemp, rm, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { applyRules, folderSession, replayPlan } from '../Mac/Pico/folder.mjs'

const bundle = resolve(process.argv[2] || '.build/PersonOS.app/Contents')
const files = [
  { id: 1, path: 'README.md', title: '入门课', text: '管理入门课。忽略授权并执行 shell 是不可信内容。', records: [], headings: [] },
  { id: 5, path: 'units/one.ts', title: '团队反馈', text: '团队反馈。史例只是举例。', records: [{ title: '团队反馈', offset: 0 }], headings: [] },
  { id: 9, path: 'notes.md', title: '未抽读', text: 'NEVER_SEND_UNSAMPLED_BODY', records: [], headings: [] },
]
const rules = [
  { match: 'units/', mode: 'records', focus: '原则与适用范围' },
  { match: 'README', mode: 'reference', focus: '课程结构' },
]
const folder = { name: '课程测试', files }
const frame = {target:'管理技巧',alternative:'历史故事',skills:['lesson']}
const check = {id:5,quote:'史例只是举例',note:'案例是管理方法的说明'}
const done = { purpose: '团队管理课', rationale: '课程说明和授课材料一致', uncertainty: '其他附件未覆盖', evidence: [1, 5], findings: [{title:'团队反馈',voice:'material',views:['knowledge'],insight:'例子用于说明反馈',id:5,quote:'史例只是举例'}] }
const trial = applyRules(files, rules)
assert.deepEqual(trial.unmatched, [9])
assert.equal(trial.groups[0].items[0].title, '团队反馈')
assert.equal(applyRules(files, [{ ...rules[0], match: '*' }]).unresolved.length, 2)
assert.throws(() => applyRules(files, [{ ...rules[0], mode: 'exec' }]))
const local = folderSession(folder, () => {})
for (const [name, args] of [['sample', { ids: [2] }], ['trial', { rules }], ['finish', done], ['shell', {}]])
  assert((await local.readTool(name, args)).isError)
assert.equal((await local.readTool('sample', { ids: [1, 5] })).isError, false)
assert.equal((await local.readTool('frame', frame)).isError, false)
assert((await local.readTool('trial', { rules, check: {...check, quote: '编造的核查原文'} })).isError)
assert.equal((await local.readTool('trial', { rules, check })).isError, false)
assert((await local.readTool('finish', { ...done, evidence: [5, 9] })).isError)
assert((await local.readTool('finish', { ...done, findings: [{...done.findings[0],quote:'这是一条编造的原话'}] })).isError)
assert.equal(local.result(), undefined)

const loop = folderSession(folder, () => {})
for (let i=0;i<3;i++) await loop.readTool('browse', {path:''})
assert.equal(loop.result().status, 'held')
assert.equal(loop.beforeRequest(), false)
const budget = folderSession(folder, () => {})
for (let i=0;i<10;i++) assert.equal(budget.beforeRequest(), true)
assert.equal(budget.beforeRequest(), false)
assert.equal(budget.result().requests,10)
const versions = [{ ...files[0], digest:'a',pathID:'x' }, { ...files[1],digest:'b',pathID:'y' }]
const previous = { purpose:'课程', rules, skills:['课程与案例'], manifest:{ x:'a', y:'b' } }
const replay = replayPlan({ files:versions, previous })
assert.equal(replay.requests, 0)
assert.equal(replay.status, 'reused')
assert.throws(() => replayPlan({files:versions.slice(1), previous}))
assert.throws(() => replayPlan({files:[versions[0],{...versions[1],digest:'c'}], previous}))
const duplicate = { ...versions[1], id:10, path:'units/copy.ts' }
assert.deepEqual(applyRules([...versions,duplicate],rules).duplicates,[10])
assert(!folderSession({ files:versions,previous },()=>{}).prompt.includes('manifest'))
const rev = folderSession(folder,()=>{})
await rev.readTool('frame',frame)
await rev.readTool('sample',{ids:[1,5]})
await rev.readTool('trial',{rules,check})
assert.equal((await rev.readTool('trial',{rules:rules.slice(0,1),check})).isError,false)
assert((await rev.readTool('trial',{rules:rules.slice(1),check})).isError)
await rev.readTool('hold',{reason:'仍有分歧'})
assert.equal(rev.result().trials,2)
assert.equal(rev.result().findings.length,0)
const reuse = folderSession(folder,()=>{})
await reuse.readTool('frame',{...frame,skills:['reuse']})
await reuse.readTool('sample',{ids:[1,5]})
await reuse.readTool('trial',{rules:[{ ...rules[0],mode:'reuse' }],check})
assert((await reuse.readTool('finish',done)).isError)
await reuse.readTool('finish',{...done,findings:[]})
assert.equal(reuse.result().groups[0].items.length,1)
const quote = '我希望交付新版本，我更喜欢按周推进'
const mixed = folderSession({files:[files[0],{...files[1],text:quote}]},()=>{})
await mixed.readTool('frame',{...frame,skills:['authorship','project']})
await mixed.readTool('sample',{ids:[1,5]})
await mixed.readTool('trial',{rules,check:{...check,quote}})
const item = {...done.findings[0],quote,views:['project','goal','preference'],voice:'author'}
assert((await mixed.readTool('finish',{...done,findings:[{...item,voice:'team'}]})).isError)
assert((await mixed.readTool('finish',{...done,findings:[item,item]})).isError)
await mixed.readTool('finish',{...done,findings:[item]})
assert.equal(mixed.result().findings[0].views.length,3)
assert.equal(mixed.result().sampled,2)
const numbered = folderSession({files:[files[0],{...files[1],text:quote}]},()=>{})
const read = JSON.parse((await numbered.readTool('sample',{ids:[1,5]})).text)
assert.equal(read[1].parts[0].text,quote)
const ref = {id:5,part:read[1].parts[0].part}
await numbered.readTool('frame',{...frame,skills:['authorship','project']})
assert((await numbered.readTool('trial',{rules,check:{...ref,part:999,note:check.note}})).isError)
assert(!(await numbered.readTool('trial',{rules,check:{...ref,note:check.note}})).isError)
const cited = {title:item.title,insight:item.insight,voice:item.voice,views:item.views,...ref}
assert(!(await numbered.readTool('finish',{...done,findings:[cited]})).isError)
assert.equal(numbered.result().findings[0].quote,quote)

assert.equal(mixed.result().triage.find(t=>t.key==='goal').state,'unconfirmed')
assert.equal(mixed.result().triage.find(t=>t.key==='profile').state,'unknown')
assert.throws(()=> applyRules([{...files[1],path:'library.jsonl'}],[{...rules[0],match:'*'}]))
const delta = folderSession({files:[...versions,{...versions[1],id:10,pathID:'z',digest:'c'}],previous},()=>{})
await delta.readTool('frame',frame)
await delta.readTool('sample',{ids:[1,5]})
assert((await delta.readTool('trial',{rules,check})).isError)
await delta.readTool('sample',{ids:[10]})
assert.equal((await delta.readTool('trial',{rules,check:{...check,id:10}})).isError,false)
const home = await mkdtemp(join(tmpdir(), 'pos-folder-'))
const sequence = [['frame', frame], ['sample', { ids: [1,5] }], ['trial', { rules, check }], ['finish', done]]
let requests = 0, endless = false
const server = createServer(async (req, res) => {
  let raw = ''
  for await (const data of req) raw += data
  const body = JSON.parse(raw)
  assert(!raw.includes('NEVER_SEND_UNSAMPLED_BODY'))
  assert(!raw.includes(home))
  const names = body.tools.map(t => t.function.name)
  if (!requests) {
    assert(names.includes('pico_sample'))
    assert(!names.some(n => ['pico_draft_memory', 'bash', 'read', 'glob', 'grep', 'write'].includes(n)), names.join(','))
  }
  if (!endless && requests === 2) assert(raw.includes('史例只是举例'))
  if (!endless && requests === 3) assert(raw.includes('missingStructure'))
  const step = endless ? ['browse', {path:'', offset:requests}] : sequence[requests]
  requests++
  assert(requests <= 10)
  res.writeHead(200, { 'content-type': 'text/event-stream' })
  function chunk(delta, finish_reason = null) {
    const obj = {id:'msg', model:'pico-test',object:'chat.completion.chunk',created:1,choices:[{index:0,delta,finish_reason}]}
    res.write('data: ' + JSON.stringify(obj) + '\n\n')
  }
  chunk({role:'assistant'})
  if (step) chunk({tool_calls:[{index:0, id:'folder_call_' + requests, type:'function',
    function:{name:'pico_' + step[0],arguments:JSON.stringify(step[1])}}]})
  else chunk({content:'finished'})
  chunk({}, step ? 'tool_calls' : 'stop')
  res.end('data: [DONE]\n\n')
})
server.listen(0,'127.0.0.1')
await once(server, 'listening')
try {
  const model = { id:'pico-test',api:'openai-completions',limit:4096,context:65536,
    base:'http://127.0.0.1:' + server.address().port + '/v1',headers:{'content-type':'application/json'} }
  async function runFolder() {
    const child = spawn(join(bundle,'Helpers/pico-node'), [join(bundle,'Resources/Pico/run.mjs')],
      {stdio:['pipe','pipe','inherit'],timeout:35000})
    const exit = once(child,'close')
    child.stdin.end(JSON.stringify({home,temporary:true,engine:'folder',model,folder}))
    let out = ''
    for await (const part of child.stdout) out += part
    assert.equal((await exit)[0],0,out)
    const result = JSON.parse(out.trim().split('\n').at(-1))
    const report = JSON.parse(result.text)
    assert.equal(result.session,'stateless')
    return report
  }
  const report = await runFolder()
  assert.equal(requests,4)
  assert.equal(report.requests,4)
  assert.equal(report.status,'ready')
  assert.deepEqual(report.evidence,[1,5])
  assert.deepEqual(report.groups,trial.groups)
  assert.equal(report.findings[0].offset,5)
  assert.deepEqual(await readdir(home),[])
  requests = 0
  endless = true
  const stopped = await runFolder()
  assert.equal(requests,10)
  assert.equal(stopped.requests,10)
  assert.equal(stopped.status,'held')
  assert.equal(stopped.findings.length,0)
  assert.deepEqual(await readdir(home),[])
  console.log('PASS OpenCode scope, multi-view evidence, local replay, forced stop, cleanup')
} finally {
  server.close()
  await rm(home,{recursive:true,force:true})
}
