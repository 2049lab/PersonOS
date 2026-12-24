// Offline retrieval. Role, time and source diversity are sampling constraints,
// never an estimate of confidence, effort or importance.
const cues = [
  /我们组|我们团队|实验室|老板|团队的|组织.{0,4}分工|团队使命|本职|分工方案|孵化|负责|项目与分工|考核|主业|副业|主线/,
  /我自己|我个人|我.{0,6}希望|我的.{0,6}目标|成长的机会|自主|学会|培养|我.{0,6}想学|我.{0,6}要成为/,
  /为了|服务于|上游|下游|证明|认可|动机|初衷|核心|为什么|本质上|受限|阻碍|自己用|解决.{0,6}问题|第一批|冷启动/,
  /不再|不太想|不满意|没必要|不用管|放弃|不做|不一定|暂时不|独立|新项目|另起|不是.{0,6}项目|而不是|不能|取舍|先不管|质疑/,
  /定位|业务|产品|商业化|市场|推广|营销|宣发|策略|开源|孵化|创业|用户增长|研究成果|判断力|资源使用|品牌|设计流程/,
  /目标|经历|现状|分工|验证|评测|方向|愿景|优先级|转型|方法论|选择|立项|试点|项目进展|职责/
]
function group(map,key,make) {
  if(!map.has(key))map.set(key,make())
  return map.get(key)
}
export function evidenceMix(rows,ids) {
  const byID=new Map(rows.map(r=>[r.id,r])), streams=new Map()
  for(const id of new Set(ids)){
    if(!byID.has(id))throw Error('Evidence outside the supplied snapshot')
    const {channel,at,origin}=byID.get(id)
    const tally=group(streams,channel,()=>({items:0,origins:new Set(),days:new Set(),undated:0}))
    tally.items++
    tally.origins.add(origin)
    if(at)tally.days.add(at.slice(0,10))
    else tally.undated++
  }
  return Object.fromEntries([...streams].map(([k,t])=>[k,{...t,origins:t.origins.size,days:t.days.size}]))
}
function rank(row,terms){
  const text=row.text.toLowerCase(), title=row.title.toLowerCase()
  const hits=terms.reduce((n,t)=>n+(text.includes(t)?6:title.includes(t)?2:0),0)
  const [org,personal,reason,change,product,goal]=cues.map(rx=>Number(rx.test(text)))
  const ownership=Number(/团队使命|我们组|我们团队|主业|主线|分工方案|孵化|独立产品|我个人|项目与分工|创业|创新团队/.test(text))
  const reasonLink=Number(/证明|上游|下游|服务于|新项目|认可|不满意|不用管|初衷|而不是|为何|培养|判断力|因为|本质上|动机/.test(text))
  const score=hits+org*2+personal+reason*2+change+product*2+goal+ownership*3+reasonLink*2+Number(/目标|分工|项目定位|用户增长|主线|项目.{0,5}服务/.test(title))*3
  return {row,score}
}
export function motiveSeeds(rows,query,limit=180) {
  const terms=[...new Set(query.map(t=>t.trim().toLowerCase()).filter(Boolean))]
  const pools=new Map(), used=new Set(), taken=new Map()
  for(const r of rows){
    if(!['user','team','event','material'].includes(r.role))continue
    const item=rank(r,terms)
    if(item.score < (r.role === 'event' ? 0 : 5) || r.role==='material' && !r.group)continue
    group(pools,r.channel+'|'+r.role,()=>[]).push(item)
  }
  const lanes=[...pools.keys()].sort().map(k=>pools.get(k).sort((a,b)=>b.score-a.score||a.row.id.localeCompare(b.row.id)))
  // Interleave dates, then independent documents, before reusing one source.
  const stages = [r=>r.at?.slice(0,r.role==='event'?10:7)||r.origin,r=>r.origin,r=>r.id]
  for(const [stage,key] of stages.entries()){
    const queues=lanes.flatMap(lane=>{
      const unique=new Set()
      const filtered=lane.filter(({row})=>{
        if(used.has(row.id)||unique.has(key(row)))return false
        unique.add(key(row))
        return true
      })
      const role = lane[0].row.role
      const weight = role === 'event' ? 3 : role === 'user' ? 2 : 1
      if (stage < 2) filtered.splice(Math.ceil(limit * (role === 'event' ? .06 : .04)))
      return Array.from({length:weight},(_,i)=>filtered.filter((_,j)=>j%weight===i))
    })
    for(let i=0;queues.some(q=>i<q.length);i++){
      for(const queue of queues){
        if(used.size>=limit)return [...used]
        const r=queue[i]?.row
        if(!r)continue
        const pool=r.channel+'|'+r.role
        const count=taken.get(pool)||0
        const fraction = r.role === 'event' ? .25 : r.role === 'user' ? .25 : r.role === 'team' ? .105 : .04
        if(count>=Math.ceil(limit*fraction))continue
        taken.set(pool,count+1)
        used.add(r.id)
      }
    }
  }
  return [...used]
}

// Pull the vocabulary surrounding a name from firsthand accounts. Use it to
// retrieve earlier problems and other uses even when the name is absent.
export function beforeNaming(rows,query,limit=180) {
  const terms=query.map(t=>t.toLowerCase().trim()).filter(Boolean)
  const named=text=>terms.some(t=>text.toLowerCase().includes(t))
  const anchors=rows.filter(r=>r.role==='user'&&named(r.text))
  if(!anchors.length)return []
  const contexts=new Map()
  for(const row of anchors) {
    const words=row.text.toLowerCase().match(/[a-z][a-z0-9_-]{2,20}|[\u4e00-\u9fff]{2,}/g)||[]
    for(const word of words){
      if(named(word))continue
      if(/^[a-z]/.test(word)) group(contexts,word,()=>new Set()).add(row.origin)
      else for (const rx of cues) {
        for (const term of word.match(new RegExp(rx,'g'))||[])group(contexts,term,()=>new Set()).add(row.origin)
      }
    }
  }
  const aliases=[...contexts].filter(([,s])=>s.size>=2)
    .sort(([a,x],[b,y])=>y.size-x.size||a.localeCompare(b)).slice(0,32).map(([k])=>k)
  const ranked=[]
  for(const r of rows) {
    if(!['user','event','team'].includes(r.role)||named(r.text)||r.group)continue
    const body=r.text.toLowerCase()
    const hits=aliases.filter(k=>body.includes(k)).length
    const link=/以前|最初|当时|验证|谁来|不满意|证明|上游|下游|自身|我们组|自己团队|自主|最终|本质|要同时|主线|成长|独立|目标|营销|推广|创业|算不算|定位|孵化|以后|后面|新项目|使命|分工/.test(body)
    const score=rank(r,[]).score+Math.min(5,hits)*2+Number(link)*4
    if(score<6 && r.role!=='event')continue
    ranked.push({r,score})
  }
  ranked.sort((a,b)=>b.score-a.score||a.r.id.localeCompare(b.r.id))
  const keep=new Set()
  const pools=new Map()
  for(const {r} of ranked){
    // Calendar weeks and original documents are independent keys. Leave
    // unknown dates unknown even when there is a date in a document title.
    const period = !r.at ? r.origin : r.role === 'event' ? r.at.slice(0,10) : Math.floor(Date.parse(r.at.slice(0,10))/604800000)
    const pool=group(pools,r.channel+'|'+r.role,()=>new Map())
    group(pool,period,()=>[]).push(r)
  }
  for(let i=0;i<5;i++){
    for(const key of [...pools.keys()].sort()){
      const lane=pools.get(key)
      const batch=[...lane.values()].map(v=>v[i]).filter(Boolean)
      const share=batch[0]?.role==='event' ? .08 : .05
      for(const r of batch.slice(0,Math.ceil(limit*share))){
        if(keep.size>=limit)return [...keep]
        keep.add(r.id)
      }
    }
  }
  return [...keep]
}

// Look for explicit equivalence, limits and handoffs. Mine co-mentioned
// identifiers, never equate them by co-occurrence. Skip generated archives.
export function relationSeeds(rows,query,limit=140){
  const primary=rows.filter(r=>!r.group && ['user','team','event'].includes(r.role))
  const terms=query.map(x=>x.toLowerCase().trim()).filter(Boolean)
  const names=new Map()
  for (const r of primary) {
    const body=r.text.toLowerCase()
    if(r.role!=='user'||!terms.some(k=>body.includes(k)))continue
    for(const name of body.match(/[a-z][a-z0-9_-]{2,18}/g)||[]){
      group(names,name,()=>new Set()).add(r.origin)
    }
  }
  const aliases=[...names].filter(([,s])=>s.size>=2).sort(([a,x],[b,y])=>y.size-x.size||a.localeCompare(b)).slice(0,20).map(([name])=>name)
  if(!terms.length)return []
  const identity=/就是|也就是|不叫|指的是|可以用上|用来|用的是|叫做|在建|打通|负责|其实是|属于|命名|改名|等于|本质|用作|对应|作为|不一定|独立|耦合|并非|暂时不|新项目|服务于/
  const cause=/主线|分工|使命|孵化|营销|老板|我们组|上游|下游|成长|自主|为什么|证明|不满意|取舍|第一波|创业|能力沉淀|项目管理|团队管理|冷启动|全流程|第一批|个人目标|人生|项目进展|采集端|沉淀|当时|不应该|判断力|想成为|原本|曾经|优先级|希望成为|目标|正在经历/
  const lanes=new Map()
  for(const row of primary){
    const text=row.text.toLowerCase()
    const clues=new Set(text.match(new RegExp(cause,'g'))||[])
    const hits=aliases.filter(a=>text.includes(a)).length
    const direct=terms.some(t=>text.includes(t))
    if(!clues.size&&!direct&&!hits)continue
    if(!identity.test(text)&&!clues.size)continue
    const score=Math.min(3,clues.size)*3+Number(identity.test(text))*4+
      Math.min(2,hits)*2+Number(text.length<170)*2+Number(direct)*2+
      Number(/就是|叫做|对应|沉淀|组的使命|新项目|主线|组织和分工|上游|希望成为|正在经历|我希望|我个人|打通|成长的机会/.test(text))*3
    group(lanes,row.role+':'+row.channel,()=>[]).push({row,score})
  }
  const sorted=[...lanes.keys()].sort().map(k=>lanes.get(k).sort((a,b)=>b.score-a.score||a.row.id.localeCompare(b.row.id)))
  const out=[],count=new Map()
  for(let i=0;sorted.some(l=>i<l.length);i++)for(const lane of sorted){
    const r=lane[i]?.row
    if(!r)continue
    if(out.length>=limit)return out
    if((count.get(r.origin)||0)>=4)continue
    count.set(r.origin,1+(count.get(r.origin)||0))
    out.push(r.id)
  }
  return out
}

// Preselect a bounded same-day comparison from verified timestamps. Date-only
// records stay outside the clock. Temporal proximity is not a causal edge.
export function clockWindows(rows, references, {minutes=60, perSource=7, limit=120}={}) {
  if(!Number.isFinite(minutes)||minutes<=0||!Number.isInteger(perSource)||perSource<1)throw Error('Invalid comparison window')
  const anchors=new Set(references), days=new Map(), selected=new Set()
  for(const row of rows) {
    if(!['event','user'].includes(row.role)||!row.at||!row.instant||
       !/(Z|[+-]\d\d:\d\d)$/.test(row.instant)||!Number.isFinite(Date.parse(row.instant)))continue
    group(days,row.at.slice(0,10),()=>[]).push({row,time:Date.parse(row.instant)})
  }
  const buckets=[]
  for(const day of days.values()) {
    const marks=day.filter(x=>anchors.has(x.row.id))
    if(!marks.length)continue
    const channels=new Map()
    for(const sample of day) {
      const gap=marks.reduce((best,m)=>Math.min(best,Math.abs(m.time-sample.time)),Infinity)
      if(gap>minutes*60000)continue
      const {row}=sample
      const score=rank(row,[]).score+Number(anchors.has(row.id))*5+
        Number(/应该|为什么|对比|希望|反复|项目|目标|优先|分工|作用|价值|决定|^.{1,25}就是/.test(row.text))*4-gap/(60000*minutes)
      group(channels,row.channel,()=>[]).push({...sample,score})
    }
    if(channels.size<2)continue
    const take=[...channels.values()].flatMap(c=>c.sort((a,b)=>b.score-a.score||a.time-b.time).slice(0,perSource))
    buckets.push({count:marks.length,width:channels.size,items:take})
  }
  for(const b of buckets.sort((a,b)=>b.width-a.width||b.count-a.count)){
    if(selected.size+b.items.length>limit)continue
    for(const x of b.items.sort((a,b)=>a.time-b.time))selected.add(x.row.id)
  }
  return [...selected]
}

// The model selects and relates evidence. Only the source supplies the clock,
// the speaker class and the channel. Retain separate events on one recording.
export function sourceTimeline(rows,refs) {
  const byID=new Map(rows.map(r=>[r.id,r]))
  const timeline=[]
  for(const id of new Set(refs)){
    const row=byID.get(id)
    if(!row)throw Error('Citation outside the supplied snapshot')
    const {at,origin,role,channel,instant}=row
    const precise=at && instant && /(Z|[+-]\d\d:\d\d)$/.test(instant) && Number.isFinite(Date.parse(instant))
    timeline.push({id,at,origin,role,channel,instant:precise?instant:null})
  }
  return timeline.sort((a,b)=>(a.at||'9999').localeCompare(b.at||'9999')||
    (a.instant?Date.parse(a.instant):Infinity)-(b.instant?Date.parse(b.instant):Infinity)||a.id.localeCompare(b.id))
}
