// Offline only. This module selects windows from already authorized records.
// It never opens paths, issues model calls, or writes to a memory store.
import { createHash } from 'node:crypto'

const intent = /我.{0,10}(?:希望|想要|想去|以后想|要成为|想学|准备|考虑|很想|打算|决定|主攻|刚开始|最近|缺乏|缺少|不足|需要学|更看重|真正要|想成为|为什么要)|我的.{0,6}(?:目标|人生|理想|愿望|主线|规划)|我个人|长期来看|对我而言|未来几年/
const personal = /职业|收入|工作机会|跳槽|转行|工作年限|找工作|身心|健康|焦虑|迷茫|熬夜|孤独|压力很|婚姻|小孩|父母|生活方式|生活水平|我的生活|家庭|想去|搬到|换城市|出国|签证|人生|退休|自由|生活习惯|全职|副业|主业|个人能力|自己的人生|我最大的|我个人/
const reconsider = /本来|改成|当初|改口|放弃|不再|暂停|这个月|不应该|现阶段|不同意|推翻|更正|我认为|我之前|我一直|重新想|后来|取代|最终|反过来|我们原来|还没定|不能|我发现|不想/
const decision = /里程碑|交付|起因|最初|归属|责任人|验收|主责|负责人|拆解|分工|目标|内测|对外|上线|承诺|优先|进度|实际|截止|约定|考核|方案|复盘|达成|放弃|失败|做完|阻塞|决定|否决|上线|实测|反馈|修复|验证|OKR|\bKR[0-9 .]/
const connect = /串起|共同|实战|验证|集成|试点|打通|沉淀|协同|复用|配合|联动|作为|带动|相互|对接|结合|服务于|用于|迁移|对比|同时|依赖|共享|拆出|关系|借助|组织|拆成/
const low = /^(?:你是|你现在是|我已|我将|已完成|以下是|下面是|你现在的任务|根据你|#|<|Here is|This is)|代理 CEO|自动触发|自动生成|助手回复|测试数据|代码示例|虚构场景|任务派发|上个窗口|来自系统/
const boilerplate = /\b(?:import|struct|class|from|async|def|const|function|public)\b|<\/?[a-z]+[ >]|\/[a-z0-9_-]+\/[a-z0-9_-]+\/|={4}|^https?:/i
const outline = /README|项目概览|核心目标|目标拆解|项目定位|项目说明|愿景|基本理念|课程大纲|导读|研究方向|产品定义|战略|工作规划|总体规划|路线图|总纲|项目简介|项目背景|背景与目标|决策|OVERVIEW|ROADMAP/i
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const byScore = (a,b) => b.rank-a.rank || String(b.row.at||'').localeCompare(a.row.at||'') || a.row.id.localeCompare(b.row.id)
export function signals(row) {
  const {text,title,role} = row
  const self = role === 'user'
  const clue = intent.test(text)
  const titleHit = outline.test(title)
  const credit = (self ? 3:0) + (row.at ? 1:0) + (text.length>30 && text.length<700 ? 2:0)
  const noise = (self && low.test(text)? 12:0) + (boilerplate.test(text)?5:0) + (text.length<14?4:0)
  const rank = credit - noise + (clue ? 5:0) + (decision.test(text)?2:0) + (titleHit?3:0)
  return {
    row, rank, self, clue, titleHit,
    life: self && personal.test(text) && /我|自己|本人/.test(text),
    change: self && reconsider.test(text),
    bridge: connect.test(text) && (decision.test(text)||clue),
    contract: /OKR|\bKR[0-9 .]|主责|目标拆解|验收标准|责任人|实绩|我拍的|内部目标|交付标准|工作分工/.test(text),
  }
}

// Prefer different months and source streams, then distinct threads. A long
// conversation can still contribute a later correction or another decision.
function diverse(scored, count, taken, bucket) {
  const sorted = scored.slice().sort(byScore)
  const picked=[], seen = new Set()
  for (const key of [bucket, r=>r.channel+'|'+r.origin, r=>r.id]) {
    seen.clear()
    for (const x of sorted) {
      const row=x.row
      if (picked.length>=count) return picked
      if (taken.has(row.id) || seen.has(key(row))) continue
      picked.push(row)
      taken.add(row.id)
      seen.add(key(row))
    }
  }
  return picked
}
const period = r => [r.channel,r.at?.slice(0,7)].join('|')
export function panorama(records) {
  const all=records.map(signals), taken=new Set(), out=[]
  const choose=(items,n,bucket=period)=>out.push(...diverse(items,n,taken,bucket))
  choose(all.filter(x=>x.life).map(x=>({...x,rank:x.rank+(/我.{0,7}(?:想|希望|未来|当时|个人|很|现在)|我的|自己|打算/.test(x.row.text)?3:0)})),44)
  choose(all.filter(x=>x.self && x.clue),62)
  choose(all.filter(x=>x.change),26)
  choose(all.filter(x=>x.bridge && x.self),27)
  choose(all.filter(x=>x.contract && x.self),24)
  choose(all.filter(x=>x.self && x.rank>2),38,r=>[r.at?.slice(0,7),r.channel,r.title.slice(0,8)].join('|'))
  const projects = all.filter(x=>x.row.group && x.row.offset===0)
  choose(projects.map(x=>({...x,rank:x.rank+(/README|概览|OVERVIEW/i.test(x.row.title)?14:0)})),new Set(projects.map(x=>x.row.group)).size,r=>r.group)
  choose(all.filter(x=>!x.self && x.contract && x.row.role!=='unknown').map(x=>({...x,rank:x.rank+(/目标拆解|分工|OKR|项目概览|总体目标/i.test(x.row.title)?9:0)})),32,r=>r.origin)
  choose(all.filter(x=>!x.self && x.row.role==='material' && !x.row.group),14,r=>r.channel)
  return out.sort((a,b)=>String(a.at||'9999').localeCompare(b.at||'9999'))
}

export function fingerprint(row) {
  return hash([row.id,row.at,row.channel,row.role,row.origin,row.title,row.text,row.group,row.revision])
}
export function changePlan(previous, records, claims) {
  const now = Object.fromEntries(records.map(r=>[r.id,fingerprint(r)]))
  const removed = Object.keys(previous).filter(k=>!Object.hasOwn(now,k))
  const revised = records.filter(r=>Object.hasOwn(previous,r.id) && previous[r.id]!==now[r.id])
  const added = records.filter(r=>!Object.hasOwn(previous,r.id))
  const lost = new Set([...removed,...revised.map(r=>r.id)])
  const pending=[], keep=[], withdraw=[]
  const candidates=[...revised,...added]
  const matched = new Set()
  for (const claim of claims) {
    if (claim.refs.some(k=>lost.has(k)||!Object.hasOwn(now,k))) {withdraw.push(claim.id);continue}
    const hits=candidates.filter(r=>claim.aliases.some(a=>a.trim().length>1&&(r.title+' '+r.text).toLowerCase().includes(a.trim().toLowerCase())))
    if (hits.length) {
      pending.push({id:claim.id,evidence:hits.map(r=>r.id)})
      for (const h of hits) matched.add(h.id)
    } else keep.push(claim.id)
  }
  return {now,added:added.map(r=>r.id),revised:revised.map(r=>r.id),removed,keep,withdraw,pending,
    explore:candidates.filter(x=>!matched.has(x.id)).map(r=>r.id)}
}


const schema = {type:'array',items:{type:'string'},minItems:1,maxItems:6}
const turning = /我刚开始|我决定|我想成为|我主攻|我的职业|我经常|我认为最|我的主业|我希望学|我不想|我自己.{0,6}目标|我拍的|我个人|我的目标|最大的困难/
const relation = /(?:\bKR\s*\d[.\d]*|负责人|主责|项目目标|责任分工|目标拆解|验收标准).{0,70}?(?:复用|借助|试点|实践|协作|沉淀|跑通)/
const joint = /\bKR\s*\d+\.\d+.{0,28}?[A-Za-z]{4,}.{0,28}?(?:跑通|引入|对接|复用|应用|接入|集成|验证).{0,16}?[A-Za-z]{4,}/i

export function focal(row) {
  const cues = row.role === 'user' ? [turning,intent,personal,connect] :
    [joint,relation, /负责人|主责|分工|承担|目标|为什么|定位|理念|设计初衷/,decision]
  for (const cue of cues) {
    const match = row.text.match(cue)
    if (match) return match[0].toLowerCase()
  }
  return ''
}
const tool = (name,description,properties,required)=>({name,description,
  inputSchema:{type:'object',properties,required,additionalProperties:false}})
const readTools = [
  tool('thread','按编号回同一来源、同一会话，查“这个”指谁、下一步是否真的做过。返回附近片段及首尾，不代表完整时间线。',{ids:schema},['ids']),
  tool('probe','按线索回查原始片段。terms 每项独立检索，空格连接多个必备词。每个词尽量跨时期、来源和线程。view 用来查本人、反证、项目资料、现场事件或团队责任。可多次。',{terms:schema,view:{type:'string',enum:['all','user','event','team','material','contrary','contract']}},['terms','view']),
  tool('inspect','核查出处，展开指定编号及同一天同一原件前后文。',{ids:schema},['ids'])
]
function window(row,term='',size=200) {
  const i=term?row.text.toLowerCase().indexOf(term):-1
  const start=Math.max(0,Math.min(row.text.length-size,i-Math.floor(size/3)))
  return [row.id,row.at||'日期未知',row.channel,row.role,row.title.slice(0,67),row.text.slice(start,start+size)]
}
export function investigate(rows,{task,overview=[],context='',limit=8},meter=()=>({})) {
  const byId=new Map(rows.map(r=>[r.id,r]))
  if(byId.size!==rows.length)throw Error('Duplicate evidence ID')
  const seen=new Set(), calls=new Set(), indexed=rows.map(row=>({...signals(row),hay:(row.title+' '+row.text).toLowerCase()}))
  function emit(row,term,size){
    seen.add(row.id)
    return window(row,term,size)
  }
  let requests=0,result
  const prompt=JSON.stringify({context,columns:['ID','日','来源','角色','标题','原文节选'],evidence:overview.map(r=>emit(byId.get(r.id),focal(byId.get(r.id)),250))})
  function readTool(name,args){
    const sig=JSON.stringify([name,args])
    if(calls.has(sig)||calls.size>=24)return {text:'本查询重复或到达预算，请按已查原件收尾。',isError:false}
    calls.add(sig)
    const data=[]
    if(name==='thread'){
      const included=new Set()
      for(const id of args.ids.slice(0,3)){
        const row=byId.get(id)
        if(!row?.origin)continue
        const thread=rows.filter(r=>r.origin===row.origin && r.channel===row.channel && r.role===row.role)
        const i=thread.indexOf(row)
        const selected=new Set([...thread.slice(0,2),...thread.slice(Math.max(0,i-5),i+9),...thread.slice(-2)])
        for(const r of selected)if(!included.has(r.id)){
          included.add(r.id)
          data.push(emit(r,'',r===row?600:245))
        }
      }
    }else if(name==='inspect'){
      for(const id of args.ids.slice(0,6)){
        const row=byId.get(id)
        if(!row)continue
        const i=rows.indexOf(row)
        for (const r of rows.slice(Math.max(0,i-1),i+2)) {
          if(r.origin===row.origin && r.at===row.at && r.channel===row.channel)data.push(emit(r,'',r===row?860:180))
        }
      }
    }else if(name==='probe'){
      const picked=new Set()
      const terms=args.terms.slice(0,6)
      for(const term of terms){
        const words=term.trim().toLowerCase().split(/\s+/).filter(w=>w.length>0)
        if(!words.length)continue
        const exact=[], partial=[]
        for(const x of indexed){
          const matched=words.filter(w=>x.hay.includes(w))
          if(!matched.length)continue
          if(args.view==='contrary'?!reconsider.test(x.row.text):args.view==='contract'?!x.contract:args.view!=='all'&&x.row.role!==args.view) continue
          const rank=x.rank+(x.contract?4:0)+(x.bridge?2:0)+(x.life?2:0)+(x.change?2:0)+(seen.has(x.row.id)?-7:0)+(words.every(w=>x.row.text.toLowerCase().includes(w))?7:0)
          const target=matched.length===words.length?exact:partial
          target.push({row:x.row,rank:rank+matched.length*8})
        }
        const quota=Math.floor(30/terms.length)
        const hits=diverse(exact,quota,picked,period)
        for(const r of hits) data.push(emit(r,words.at(-1),265))
        if (hits.length < 2 && words.length>1) {
          for(const r of diverse(partial,quota-hits.length,picked,period)){
            const matched=words.filter(w=>r.text.toLowerCase().includes(w))
            data.push({partial:matched,record:emit(r,matched.at(-1)||focal(r),240)})
          }
        }
      }
    }else throw Error('Unknown research tool')
    return {text:JSON.stringify({remainingRounds:Math.max(0,limit-requests),meter:meter(),data}),isError:false}
  }
  return {instructions:task,prompt,readTools,readTool,beforeRequest:()=>++requests<=limit+1,result:()=>result,
    complete(text){
      const refs=[...new Set(text.match(/\b(?:S[0-9a-f]{9}|E[1-9][0-9]*)\b/g)||[])]
      result={text,refs,seen:[...seen],missing:refs.filter(id=>!seen.has(id)),status:'review'}
    }}
}
