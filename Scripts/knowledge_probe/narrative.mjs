// Observation density is a property of the capture device as much as the person.
import { charter } from './framing.mjs'
import { archiveSlice } from './discover.mjs'
import { signals, investigate } from './chronicle.mjs'
import { portfolio } from './portfolio.mjs'

export function lifeStory(rows,asOf) {
  const source=rows.filter(r=>r.at&&r.at<=asOf&&['user','event'].includes(r.role))
  const months=new Map(),days=new Map(),picked=new Set()
  for(const r of source){
    const m=r.at.slice(0,7), k=r.at+'|'+r.role
    if(!months.has(m)) months.set(m,new Map())
    const bySource=months.get(m)
    if(!bySource.has(r.channel))bySource.set(r.channel,new Set())
    bySource.get(r.channel).add(r.at)
    if(!days.has(k))days.set(k,[])
    days.get(k).push(r)
  }
  const coverage=[...months].sort(([a],[b])=>a.localeCompare(b)).map(([m,counts])=>
    [m,[...counts].map(([k,s])=>[k,s.size])])
  const initial=new Set(portfolio(source).seeds)
  const buckets=new Map()
  for(const list of days.values()) {
    const candidates=list.map(r=>{
      const x=signals(r)
      return {r,rank:x.rank+4*Number(x.life)+3*Number(x.change)+6*Number(initial.has(r.id))}
    }).sort((a,b)=>b.rank-a.rank||a.r.id.localeCompare(b.r.id))
    const best=candidates[0]
    const period=best.r.at.slice(0,7)+'|'+best.r.role
    if(!buckets.has(period))buckets.set(period,[])
    buckets.get(period).push(best)
    if(best.r.role==='event'&&list.length>=5) {
      const rest=candidates.filter(x=>x.r.origin!==best.r.origin)
      if(rest.length)buckets.get(period).push(rest[0])
    }
  }
  const periods=[...buckets.values()]
  for(const bucket of periods)bucket.sort((a,b)=>b.rank-a.rank)
  for(let i=0;i<16;i++)for(const b of periods)if(b[i]&&picked.size<220)picked.add(b[i].r.id)
  return {seeds:[...picked],overview:false,clean:true,input:JSON.stringify({coverage_by_month_in_observed_days:coverage}),
    task:'截至'+asOf+'，你只负责第一层，先讲清这个人一段时间在过怎样的生活。不要项目目录，不预设主线数和类型，不拆任务，不强求成长故事。先识别观测空白、来源偏差。按当事人反复想解决的问题和角色变化划阶段，跨片段追查转折。主线看回到同一问题时的选择、投入和变化。主动检索本人如何纠正过别人的概括、低频的生活动机和工作之外的想法，再用过程记录和录音事件找具体场景和替代解释。区分想要、正在做、实际发生。现场摘要可能是他人发言。指令里也可能有一句真自述。不要从没看到推到没有发生。找到一件从前没解决的问题在另一个场景里重新出现的瞬间，并给出另外一种解释。先回答最重要的变化，写有日期和证据编号的四段中文短叙事，像写给本人看的近况，不用口号，最多1000字。最多五轮工具调用。'}
}

export async function narrate(records,{scopeID,run,asOf}) {
  if(!scopeID||!asOf)throw Error('Expected owner and observation date')
  const rows=archiveSlice(records.filter(r=>!r.at||r.at<=asOf))
  const job=lifeStory(rows,asOf)
  if(!job.seeds.length)return {scopeID,asOf,story:null,reason:'no dated firsthand or event observations'}
  const byId=new Map(rows.map(r=>[r.id,r]))
  async function read(stage,proposal) {
    const agent=investigate(rows,{task:charter+proposal.task,context:proposal.input,limit:6,
      overview:proposal.seeds.map(k=>byId.get(k))})
    const text=await run(stage,agent)
    if(!agent.result()&&typeof text==='string')agent.complete(text)
    if(!agent.result()?.text)throw Error('Empty narrative')
    return agent.result()
  }
  const first=await read('story',job)
  const grounded=r=>r.refs.length>0&&!r.missing.length
  const next=grounded(first)?await read('echo',revisit(rows,first)):null
  return {scopeID,asOf,story:grounded(first)?first.text:null,
    comparisons:next&&grounded(next)?next.text:null,refs:first.refs,comparisonRefs:next?.refs||[],
    missing:[...first.missing,...(next?.missing||[])],
    coverage:JSON.parse(job.input).coverage_by_month_in_observed_days,
    seen:new Set([...first.seen,...(next?.seen||[])]).size,reviewOnly:true}
}

// A second look samples other channels on the days the first reader considered
// important. Dates are retrieval clues only. They never prove a causal link.
export function revisit(rows,first) {
  const anchors=new Set(first.refs.filter(id=>first.seen.includes(id)))
  const days=new Map(), seeds=new Set(anchors)
  for(const r of rows)if(anchors.has(r.id)&&r.at) {
    if(!days.has(r.at))days.set(r.at,new Set())
    days.get(r.at).add(r.channel)
  }
  const candidates=new Map()
  for(const r of rows) {
    if(!days.has(r.at)||days.get(r.at).has(r.channel)||!['user','event'].includes(r.role))continue
    const k=r.at+'|'+r.channel
    if(!candidates.has(k))candidates.set(k,[])
    candidates.get(k).push(signals(r))
  }
  for(const group of candidates.values()) {
    for(const s of group.sort((a,b)=>b.rank-a.rank).slice(0,4))if(seeds.size<150)seeds.add(s.row.id)
  }
  // Recover late evidence for a recurring subject even when recent daily samples
  // were occupied by more frequently logged work.
  const own=rows.filter(r=>r.role==='user'&&r.at&&r.text.length<810)
  const recurs=new Map()
  for(const r of own)if(anchors.has(r.id)) {
    const tokens=(r.title+' '+r.text).match(/[a-zA-Z][a-zA-Z0-9_-]{2,}|[\u4e00-\u9fff]{2,}/g)||[]
    for(const token of tokens) {
      const terms=/^[a-z]/i.test(token)?[token.toLowerCase()]:
        Array.from({length:token.length-1},(_,i)=>token.slice(i,i+2))
      for(const term of terms) {
        if(!recurs.has(term))recurs.set(term,new Set())
        recurs.get(term).add(r.origin)
      }
    }
  }
  const probes=[...recurs].filter(([,v])=>v.size>1).map(([k])=>k)
  const counts=new Map(probes.map(k=>[k,0]))
  const ranked=own.map(r=>{
    const text=(r.title+' '+r.text).toLowerCase()
    const hits=probes.filter(k=>text.includes(k))
    for(const k of hits)counts.set(k,counts.get(k)+1)
    return {r,hits}
  })
  const byMonth=new Map()
  for(const {r,hits} of ranked) {
    const distinct=hits.filter(k=>counts.get(k)>4&&counts.get(k)<own.length*.08)
    if(!distinct.length)continue
    const v=signals(r),weight=distinct.reduce((n,k)=>n+recurs.get(k).size/Math.log(counts.get(k)+2),0)
    const score=weight / Math.sqrt(r.text.length+50)+
      Number(v.change||v.clue||/本质|等价|新增|变化|以前|不同|一致|重复|积累|沉淀|核心|自己的|想清楚|值得|我发现|我认为|我觉得/.test(r.text))*.5
    const m=r.at.slice(0,7)
    if(!byMonth.has(m))byMonth.set(m,[])
    byMonth.get(m).push({r,score})
  }
  const limit=240
  for(const m of [...byMonth.keys()].sort().reverse().slice(0,24)){
    const seen=new Set()
    for(const {r} of byMonth.get(m).sort((a,b)=>b.score-a.score)){
      if(seeds.has(r.id)||seen.has(r.origin))continue
      if(seen.size>=9||seeds.size>=limit)break
      seeds.add(r.id)
      seen.add(r.origin)
    }
  }
  const pairedDays=[...days.keys()].filter(day=>new Set(own.filter(r=>r.at===day&&seeds.has(r.id)).map(r=>r.channel)).size>1)
  const stated=own.filter(r=>/我|本人|自己/.test(r.text)&&/主线|主业|副业|人生目标|个人目标|重心|最看重|精力.{0,4}放|工作以外|主要精力|我个人的|我主攻|我的.{0,3}方向|职业规划|对我来说最/.test(r.text))
    .sort((a,b)=>Number(/主业|副业|主线/.test(b.text))-Number(/主业|副业|主线/.test(a.text))||b.at.localeCompare(a.at))
    .slice(0,52)
  for(const r of stated)seeds.add(r.id)
  const input=JSON.stringify({possible_self_descriptions:stated.map(r=>r.id),pairedDays,asOf:rows.map(x=>x.at).filter(Boolean).sort().at(-1)})
  return {input,seeds:[...seeds],clean:true,overview:false,
    task:'先看 possible_self_descriptions 中本人有没有明确说过如何划分自己生活的重心，有没有纠正助手给的分类。排除项目自身的主线、扮演和转述。第一段严格按本人最近明确的自我分类简述当前生活，保留原有层级与范围，不得补入其他高频话题。本人没有自述时写未明确。自己从反复投入归纳的共通能力、愿望、变化单列为观察，不能改写本人分类。先对照同一天在两个渠道说了什么互补的话，再对比相隔很远的两次同类真实工作怎样发生变化。用两条对照解释今天在反复解决什么难题。回答必须落到有日期的动作、取舍和动机，避免抽象口号。人生变化要区分未来设想与当时状态，二者可以同时成立。把本人如何逐步改变问法作为线索。不要任务、建议、产品清单、性格评判。谈话二手摘要仅核对场合，不将其中任何话归给本人。只写一篇给本人看的短文，随后按问题写两到三段，每段都要跨时间比较由过去到今天的变化。禁止按日期列清单。每一段结尾必须附原始 evidence 的 ID 字段值（S开头的编号字符串），缺失则整篇无效。少于750字。主动检索最多四轮。'}
}
