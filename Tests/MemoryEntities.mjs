import assert from 'node:assert/strict'
import { compile, project } from '../Scripts/knowledge_probe/entities.mjs'
import { archiveSlice, leads } from '../Scripts/knowledge_probe/discover.mjs'

const records=['我希望用一张纸','我不要用一张纸，需要装订','阅读方法','我希望再试一张纸'].map((text,i)=>({
  id:'s'+i,channel:i?'B':'A',origin:String(i),title:'future',at:i===2?null:'2025-01-0'+(i+1),
  role:i===2?'material':'user',text
}))
const draft={entities:[{id:'g',kind:'goal',name:'整理笔记'},{id:'k',kind:'knowledge',name:'活页'}],
  claims:[
    {id:'one',owner:'self',subject:'g',text:'单页',refs:['s0'],state:'意愿',horizon:'阶段'},
    {id:'two',owner:'self',subject:'g',text:'装订',refs:['s1'],state:'决定',horizon:'阶段',replaces:'one',links:[{to:'k',label:'参考'}]},
    {id:'three',owner:'material',subject:'k',text:'材料',refs:['s2'],state:'资料'}
  ]}
const scope={scopeID:'fixture',seen:records.map(r=>r.id)}
const snap=compile(draft,records,scope)
assert.equal(project(snap,records,scope).claims[0].historical,true)
const past=project(snap,records,{...scope,until:'2025-01-01'})
assert.deepEqual(past.claims.map(c=>c.id),['one'])
assert.equal(past.claims[0].historical,false)
assert.equal(project(snap,records,{...scope,until:'2025-01-03'}).claims[1].links.length,0)
assert.deepEqual(project(snap,records,{...scope,exclude:['A']}).claims.map(c=>c.id),['three'])
assert.deepEqual(project(snap,records.filter(r=>r.id!=='s1'),scope).evidence.map(e=>e.id),['s2'])
assert.throws(()=>project(snap,records,{scopeID:'other'}))
assert.throws(()=>compile(draft,records,{...scope,seen:['s1','s2']}))
const changed=structuredClone(records)
changed[1].text='新版本'
assert.deepEqual(project(snap,changed,scope).entities.map(e=>e.id),['k'])
for(const change of [{owner:'team'},{refs:['s2']},{links:[{to:'no',label:'对象'}]},
  {refs:['s0']},{metric:{name:'数量',unit:'本',value:'2',period:'本月'}},{horizon:'长期'}]){
  const next=structuredClone(draft)
  Object.assign(next.claims[1],change)
  assert.throws(()=>compile(next,records,scope))
}
const before=archiveSlice(records,'2025-01-02')
assert.equal(before.length,2)
assert.ok(before.every(r=>r.title===r.channel))
assert.deepEqual(new Set(leads(before).ids),new Set(['s0','s1']))
console.log('PASS  memory entities, evidence, scope, replacement, time slices and leads')

import { review,refresh } from '../Scripts/knowledge_probe/review.mjs'
import { investigate } from '../Scripts/knowledge_probe/chronicle.mjs'
import { parseTree } from '../Scripts/knowledge_probe/portfolio.mjs'
const task=investigate([...records, {...records[0],id:'s4'}],{task:'fixture'})
const read=task.readTool('thread',{ids:['s0']})
assert.deepEqual(JSON.parse(read.text).data.map(row=>row[0]),['s0','s4'])
const base=[{...records[0],text:'我的目标是验证 Rover 效果。'}]
const testRows=[
  ['g','goal','方向','改善移动','self','意愿','提高移动效率','','["s0"]','[]'],
  ['b','goal','结果','降低成本','self','计划','降低费用','',['s0'],[]],
  ['p','project','','Rover','self','计划','测试轮子','',['s0'],['g','b']]
]
const log=[]
const previous=await review(base,{...scope,asOf:'2025-02-01',run:async (name,agent)=>{
  log.push(name)
  agent.readTool('probe',{terms:['Rover'],view:'all'})
  if (name==='relations')return JSON.stringify(['g','b'].map(k=>({
    id:'edge-'+k+'-p',why:'为了改善移动',alternative:'练习设计',verdict:'direct',refs:['s0']
  })))
  return name==='structure'?JSON.stringify(testRows):name==='intent'?'[]':'Rover'
}})
assert.deepEqual(log,['overview','branches','structure','relations','intent'])
assert.equal(previous.snapshot.entities.length,3)
assert.deepEqual(refresh(previous,base,scope.scopeID).reviewIDs,[])
assert.deepEqual(new Set(refresh(previous,[...base,{...records[1],text:'Rover 暂缓'}],scope.scopeID).reviewIDs),new Set(['p','b','g']))
assert.equal(refresh(previous,[],scope.scopeID).snapshot.entities.length,0)
const cyclic=structuredClone(testRows)
cyclic[0][9]=['b']
cyclic[1][9]=['g']
assert.throws(()=>compile(parseTree(JSON.stringify(cyclic)),base,scope),/cycle/)
console.log('PASS  portfolio stages, multiple parents, changed branches, cycle rejection')

import { panels, framing, charter } from '../Scripts/knowledge_probe/framing.mjs'
import { assess } from '../Scripts/knowledge_probe/models.mjs'
const projectRows = [{...records[0],text:'我定的项目目标是试运行。'}]
const trial = {entities:[{id:'rover',kind:'project',name:'Rover'}],claims:[
  {id:'start',subject:'rover',owner:'self',state:'计划',text:'当时希望试运行',refs:['s0'],
    projectGoal:{setBy:'self',period:'春季',validity:'historical'}}]}
const tested=compile(trial,projectRows,scope)
assert.deepEqual(tested.claims[0].projectGoal,trial.claims[0].projectGoal)
assert.equal(tested.entities.length,1)
assert.throws(()=>compile(trial,[{...projectRows[0],role:'team'}],scope))
const newer=structuredClone(trial)
newer.claims.push({...trial.claims[0],id:'new',replaces:'start',refs:['s3'],
  projectGoal:{...trial.claims[0].projectGoal,period:'秋季'}})
assert.throws(()=>compile(newer,records,scope),/replacement/)
const goal=structuredClone(testRows[0])
goal[4]='team'
assert.throws(()=>parseTree(JSON.stringify([goal])))
assert.equal(parseTree('[]').entities.length,0)
assert.equal(parseTree(JSON.stringify([[...testRows[2].slice(0,9),[]]])).claims.length,1)
const offer=(type,act,ref='s0')=>({type,object:'Rover',a:'车轮',b:'试验',limit:'未核实',support:[{act,ref}]})
const options=assess([offer('project','request'),offer('goal','request'),offer('cognition','request'),
  offer('knowledge','explanation','s2'),offer('profile','identity','s2'),offer('project','record','s1'),
  offer('person','record','s2'),offer('goal','aspiration','s2'),offer('goal','aspiration'),
  offer('cognition','reason')],records,['s0','s2'])
assert.deepEqual(options.candidates.map(x=>x.type),['project','knowledge','goal','cognition'])
assert.equal(options.candidates[0].status,'仅曾提出')
assert.equal(options.held.length,6)
const many=Array.from({length:30},(_,i)=>({...records[0],id:'t'+i,text:'t'+i,origin:String(i%8)}))
const {discover,challenge}=panels(many)
assert.ok(challenge.length && !challenge.some(x=>discover.some(y=>x.origin===y.origin)))
assert.deepEqual(challenge,panels(many).challenge)
assert.ok(framing(discover).seeds.every(k=>!challenge.some(r=>r.id===k)))
const sessions=[]
await review([records[2]],{...scope,asOf:'2025-01-08',run:async(name,t)=>{
  assert.ok(t.instructions.includes(charter))
  assert.deepEqual(t.readTools.map(x=>x.name),['thread','probe','inspect'])
  sessions.push(name)
  return '[]'
}})
assert.deepEqual(sessions,['intent'])
console.log('PASS  source holdout, independent model evidence, project targets, no personal tree for a library')

import {verifyRelations} from '../Scripts/knowledge_probe/models.mjs'
const form=parseTree(JSON.stringify(testRows))
const answers=['g','b'].map(k=>({id:'edge-'+k+'-p',why:'同一个领域',alternative:'不同目的',verdict:'area',refs:['s0']}))
const check=verifyRelations(form,answers,records,['s0'])
assert.equal(check.draft.claims.filter(c=>c.links.length).length,1)
assert.equal(check.decisions[1].verdict,'unverified')
assert.ok(verifyRelations(form,answers,records,[]).draft.claims.every(c=>!c.links.length))
const maybe=verifyRelations(form,[{...answers[0],verdict:'possible'}],records,['s0'])
assert.equal(maybe.draft.claims.find(c=>c.links.length).links[0].kind,'related')
const rolePlay=[{...records[0],text:'请你作为编辑，写一篇“我想成为音乐家”的作文。'}]
assert.equal(assess([offer('goal','aspiration')],rolePlay,['s0']).candidates.length,0)
console.log('PASS  area vs purpose, insufficient relationship evidence, quoted brief')

import {passages,resolvePassages} from '../Scripts/knowledge_probe/models.mjs'
import {lifeStory,narrate} from '../Scripts/knowledge_probe/narrative.mjs'
const mixed=[{...records[0],text:'请你作为编辑，改进一份稿件。我想自己出版一本书。'}]
const packets=[offer('goal','aspiration')]
const input=passages(mixed,packets,assess(packets,mixed,['s0']).held,['s0'])
const answer={i:0,unit:'u1',act:'aspiration',claim:'想出书',limit:'未出版',refs:['u1']}
const resolved=resolvePassages(input,[answer],packets,['s0'])
assert.equal(resolved.length,1)
assert.equal(mixed[0].text.slice(resolved[0].start,resolved[0].end),'我想自己出版一本书。')
assert.equal(resolvePassages(input,[{...answer,unit:'u0'}],packets,['s0']).length,0)
const noisyDay=many.map((x,i)=>({...x,id:'E'+(i+1),role:'event'}))
assert.ok(lifeStory(noisyDay,'2025-01-02').seeds.length<=2)
const output=await narrate([...noisyDay,records[3]],{scopeID:'sample',asOf:'2025-01-02',run:async(stage,q)=>{
  assert.ok(!q.prompt.includes('2025-01-04'))
  return stage==='story'?'发生过 E1':'不成立 E999'
}})
assert.ok(output.story)
assert.equal(output.comparisons,null)
assert.deepEqual(output.missing,['E999'])
console.log('PASS  speech-act offsets, narrative sampling and independent references')
