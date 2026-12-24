import assert from 'node:assert/strict'
import { motiveSeeds, evidenceMix, beforeNaming, relationSeeds, clockWindows, sourceTimeline } from '../Scripts/knowledge_probe/motive.mjs'

function row(id, role, at, text, channel=role, origin=id) {
  return {id, role, channel, origin, at, title:'', text}
}
const repeated = Array.from({length:120},(_,i)=>row('s'+i,'user','2025-01-05','星图项目需要验证 '+i,'chat','a'))
const rows = [
  ...repeated, row('r','team',null,'星图 组织分工，负责验证','docs'),
  row('b','event','2025-01-08','讨论星图的使用场景','audio'),
  row('c','event','2025-01-09','启动时发现不满意，需要调整产品定位','audio'),
  row('d','user','2025-01-01','我希望星图项目能引入外部合作','im'),
  row('x','unknown','2025-01-05','我希望星图项目全部完成')
]
const ids=motiveSeeds(rows,['星图'],10)
for(const id of ['r','b','c','d'])assert.ok(ids.includes(id),id)
assert.ok(!ids.includes('x'))
assert.ok(ids.length<=10)
assert.equal(new Set(ids).size,ids.length)
assert.deepEqual(ids,motiveSeeds([...rows].reverse(),['星图'],10))
const mix=evidenceMix(rows,['b','b','d','r','s0','s1'])
assert.deepEqual(mix.docs,{items:1,origins:1,days:0,undated:1})
assert.equal(mix.chat.origins,1)
assert.equal(mix.audio.items,1)
assert.deepEqual(motiveSeeds([],['星图']),[])
assert.deepEqual(motiveSeeds(rows,['星图'],0),[])
assert.throws(()=>evidenceMix(rows,['missing']))
const early = row('early','user','2024-12-11','我们组因为创业要验证新项目和市场，明确业务目标','im')
const solo=[...rows, early]
assert.ok(beforeNaming(solo,['星图']).includes('early'))
assert.ok(!beforeNaming(solo,['星图']).includes('d'))
assert.ok(relationSeeds(solo,['星图']).includes('r'))
assert.deepEqual(beforeNaming(solo,['未出现']),[])
const timed = [
  {...early,instant:'2024-12-11T13:10:10+08:00'},
  {...early,id:'e',role:'event',channel:'audio',instant:'2024-12-11T13:55:20+08:00'},
  {...early,id:'late',role:'event',channel:'audio',instant:'2024-12-11T16:00:00+08:00'},
  {...early,id:'undated',channel:'note',instant:'2024-12-11'},
  {...early,id:'bad',channel:'note',instant:'not-a-clock'},
  {...early,id:'other',at:'2024-12-12',instant:'2024-12-12T13:10:10+08:00'}
]
assert.deepEqual(clockWindows(timed,['early']),['early','e'])
assert.deepEqual(clockWindows(timed,['early'],{minutes:5}),[])
assert.deepEqual(clockWindows(timed,[]),[])
assert.throws(()=>clockWindows(timed,['early'],{minutes:0}))
assert.deepEqual(sourceTimeline(timed,['e','early','e']).map(r=>r.id),['early','e'])
assert.equal(sourceTimeline(timed,['bad'])[0].instant,null)
assert.throws(()=>sourceTimeline(timed,['invisible']))
console.log('Motive source, relationship and date checks passed')
