import assert from 'node:assert/strict'
import {changePlan, investigate, panorama, focal} from '../Scripts/knowledge_probe/chronicle.mjs'

const base = {channel:'notes',role:'user',origin:'meeting',at:'2026-06-14',title:'Hydro',text:'我希望学会用水量分析，之后再看是否立项。'}
const row = {...base,id:'S000000001'}
const cut = {...base,id:'S000000002',at:'2026-07-03',text:'Hydro 项目暂停，避免继续使用旧计划。'}
const unrelated = {...base,id:'S000000003',title:'Other',text:'我希望参加园艺课',origin:'course'}
const held = [{id:'a',refs:[row.id],aliases:['hydro']}]
const start = changePlan({},[row],[])
const update = changePlan(start.now,[row,cut,unrelated],held)
assert.deepEqual(update.pending,[{id:'a',evidence:[cut.id]}])
assert.deepEqual(update.explore,[unrelated.id])
const same = changePlan(update.now,[row,cut,unrelated],held)
assert.deepEqual([same.added,same.revised,same.removed,same.pending],[[],[],[],[]])
assert.deepEqual(same.keep,['a'])
assert.deepEqual(changePlan(update.now,[cut],held).withdraw,['a'])
assert.deepEqual(changePlan(update.now,[{...row,role:'team'}],held).withdraw,['a'])
assert.deepEqual(changePlan(update.now,[{...row,text:'撤回'}],held).withdraw,['a'])
assert.equal(focal({...row,role:'team',text:'文档备注，KR 2.1 以 Hydro 验证 Carbon 的假设'}),'kr 2.1 以 hydro 验证 carbon')
const data=[row,cut,unrelated]
assert.deepEqual(new Set(panorama(data).map(r=>r.id)),new Set(data.map(r=>r.id)))
const run=investigate(data,{task:'research',overview:[row]})
const report=JSON.parse(run.readTool('probe',{view:'contrary',terms:['Hydro 修改']}).text)
assert.equal(report.data[0].record[0],cut.id)
assert.equal(report.data[0].partial[0],'hydro')
run.complete('已变化 [S000000001][S000000002]，未读 [S000000003]')
assert.deepEqual(run.result().missing,[unrelated.id])
assert.throws(()=>investigate([row,row],{task:'x'}))
console.log('PASS chronology, partial search, incremental update, deletion, evidence scope')
