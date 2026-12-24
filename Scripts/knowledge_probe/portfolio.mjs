import { packetJob } from './models.mjs'
import { archiveSlice } from './discover.mjs'

const higher = /我.{0,8}(?:打算|未来|主业|副业|希望成为|长期|最重要|想以后|想成为|想做一个|个人的目标|职业|理想|梦想|人生|个人.{0,3}追求|以后想|主要目的|主攻|未来几年|想去|想搬|在人生|愿景|希望培养|负责|能力|人力|自己做|自己拍的)|我的.{0,6}(?:主线|目标|规划|人生|核心|短板)|财富自由|财务自由|自由职业|时间自由|个人的目标|职业规划|主线.{0,9}项目|工作以外|不靠工资|主业|副业|停止.{0,9}换|可以创业|我有个目标|对我而言|我真正/
const ownership = /核心目标|项目初衷|项目目标|年度计划|(?:本月|本周|这个月|季度|今年|年底|本期|双月|明年|年度|我们|个人|团队).{0,8}(?:目标|规划|方向)|第一阶段|我.{0,6}(?:负责|定的|拍的|角色|做了一个)|主要的目的|创业者|核心价值|路线图|投入.{0,5}精力|核心规划|当前战略|我们的主线|什么程度|人力有限/
const shift = /我.{0,8}(?:不想|暂时|觉得太重|以后|倾向|希望通过|希望把|希望能|原来|刚开始|打算|决定|之前|精力有限|主攻)|主线|初衷|转型|重心|值得做|赌.{0,6}产品|聚焦|能不能靠|自举|转向|阶段目标|不应该局限|产品定位|战略|独立项目|我认为|还没想好|真正.{0,6}价值|自己.{0,5}体系|用.{0,7}验证/
const action = /进展|调整|当前|实测|联动|自举|迁移|优先|试用|上线|构建|替代|缺什么|还差|现状|过重|接入|目前|打通|实盘|落地|放弃|决定|交付|改名|接上|直接用|初衷|发布|负责|启动/
const reject = /^你是|模拟个|假设你是|我是一个用户|^#|^请将|交接|自动化|系统通知|写一篇|模拟用户|任务派发|避免泄露|工作日报|人设|^我已完成|以用户身份/
const weight = r=>4*Number(higher.test(r.text))+3*Number(ownership.test(r.text))+
  2*Number(shift.test(r.text))+Number(action.test(r.text))+Number(r.text.length>=40)+Number(r.text.length<=450)
const month=r=>r.at?.slice(0,7)
function sample(items,count,key) {
  const used=new Map(), result=[]
  const sorted=items.map(x=>[x,weight(x)]).sort((a,b)=>b[1]-a[1]||String(b[0].at).localeCompare(String(a[0].at)))
  for(const [row] of sorted) {
    const k=key(row)
    if(!used.has(k))used.set(k,[])
    used.get(k).push(row)
  }
  for(let n=0;result.length<count;n++){
    const prev=result.length
    for(const list of used.values()) if(list[n] && result.length<count)result.push(list[n])
    if(prev===result.length)break
  }
  return result
}
const projectTokens = r=>r.text.match(/[A-Za-z][A-Za-z0-9_+-]{2,}/g)||[]
export function portfolio(records) {
  const rows=archiveSlice(records)
  const self=rows.filter(r=>r.role==='user' && r.at && r.text.length<820 && !reject.test(r.text))
  const grouped=new Map()
  for(const r of self) {
    const k=month(r)
    if(!grouped.has(k))grouped.set(k,[])
    grouped.get(k).push(r)
  }
  const chapters=[...grouped].sort(([a],[b])=>a.localeCompare(b)).map(([period,rs])=>{
    const counts=new Map()
    for(const r of rs)for(const w of new Set(projectTokens(r).map(t=>t.toLowerCase()))) {
      if(!counts.has(w))counts.set(w,new Set())
      counts.get(w).add(r.origin)
    }
    const hints=[...counts].filter(([,v])=>v.size>=2).sort((a,b)=>b[1].size-a[1].size)
      .slice(0,18).map(([w,v])=>w+'('+v.size+')')
    return {period,fragments:rs.length,terms:hints}
  })
  const decisions=self.filter(r=>higher.test(r.text))
  const plans=self.filter(r=>ownership.test(r.text))
  const projectDocs=rows.filter(r=>r.group && r.offset===0)
  const dirs=[...new Set(projectDocs.map(r=>r.group))]
  const seeds=new Set()
  function add(list,n,key){for(const r of sample(list,n,key))seeds.add(r.id)}
  add(decisions,135,r=>r.origin)
  add(plans,90,r=>r.origin)
  add(self.filter(r=>shift.test(r.text)),90,r=>month(r)+'|'+r.channel)
  add(self.filter(r=>action.test(r.text)),86,r=>r.at.slice(0,7)+'|'+r.origin)
  add(projectDocs.filter(r=>/README|OVERVIEW|概览/i.test(r.title)),dirs.length,r=>r.group)
  add(rows.filter(r=>r.role==='event' && /目标|方向|重心|推进|意义|愿景|战略|主线|分工/.test(r.text)),26,r=>r.at)
  return {seeds:[...seeds],overview:false,clean:true,
    input:JSON.stringify({months:chapters,folders:dirs,note:'月份词频按独立会话数，仅用于回查；目录、频次不证明参与和投入。记得找被近期淹没的长期追求。'}),
    task:'今天是{asOf}。先画整个人的方向图，目标是还原主次和层级。先自己找定义或修正人生方向的本人表述，不能把产品愿景写成个人愿望。按生活里想获得的结果、长期承担的主副方向、个人成长、当时的项目目标、项目及当时的选择分层，允许交叉，不强行指定唯一人生目标。按行动追查最重要的主线，找工作以外仍在投入的事，核对最早与最新材料、责任、指标、暂停与转向。把会话中的“我”与摘抄分开，规划和交付分开，未注明日期的档案仅作背景。不要抽成单条记忆，不要聚焦小例子。通过 probe 自主检索至少三轮，第一轮查宏观个人意图与纠正，第二轮查各主线目标和具体项目，第三轮找近期状态和反例，必要时用 thread 查代词。最后只交付紧凑的 Markdown 分层总图，每个父目标明确希望改变什么，项目写清服务哪个目标、最近能证实的阶段，区分明确与推断。每行就近写原始编号。为未知明确留白。最后说一条有证据的跨方向联系，不排优先级。控制在2000字。'}
}

const roleSignal = /(?:一[人个]|一个人|个人的?|自己[的做用]|我们.{0,3}想|做到|达成|孵化|长期|我的|本职|副业|主业|职业|成为|成长|持续|目标是|独立|我要|核心|前提|能力|创业|未来|商业|野心|选择|主线|分享|投入|第一波|定位|职责|精力)/
const coreSignal = /一人[\u4e00-\u9fff]{2}|一个人的|靠自己|自己.{0,3}(?:成立|经营|交易|创业|公司|机构|长期)|判断力|时间换|自己用|孵化|创业|我有个目标|我要成为|主业|副业|自主|战略|目标.{0,6}自己|工作目标|可复用能力|做成一个|个人核心|做一个.{0,5}人|我刚开始|正式.{0,5}项目|我们.{0,6}长期|不负责|我们只做|第一波|我做了一个|我还做了|长期.{0,5}我|主线.{0,8}比重|长期目标|我主攻|能赚|打算但没|跨.{0,6}共享/
export function refinePortfolio(records, first) {
  const source=archiveSlice(records), byID=new Map(source.map(r=>[r.id,r]))
  const refs=new Set((first.refs||[]).filter(k=>byID.has(k) && first.seen.includes(k)))
  const words=new Set([...first.text.matchAll(/\b[a-z][a-z0-9_-]{3,}\b/ig)]
    .map(m=>m[0].toLowerCase()).filter(w=>!/^s[\da-f]{9}$|^e\d+$/.test(w)))
  const personal=source.filter(x=>x.role==='user'&&x.at&&!reject.test(x.text)&&x.text.length<810)
  const core=personal.filter(r=>roleSignal.test(r.text) && coreSignal.test(r.text))
  for(const r of sample(core,180,r=>r.origin))refs.add(r.id)
  const recent=personal.slice().sort((a,b)=>b.at.localeCompare(a.at))
  for(const w of words) {
    const found=recent.filter(r=>(r.title+' '+r.text).toLowerCase().includes(w)&&action.test(r.text))
    for(const r of [...found.slice(0,3),...found.slice(-1)])refs.add(r.id)
    if(refs.size>310)break
  }
  const docs=source.filter(r=>r.group&&r.offset===0&&/README|概览|定位|OVERVIEW|愿景/.test(r.title))
  for(const r of sample(docs,55,r=>r.group))refs.add(r.id)
  const items=new Set([...refs].map(k=>byID.get(k).origin))
  for(const r of sample(recent.filter(r=>!items.has(r.origin)&&shift.test(r.text)),48,r=>r.origin))refs.add(r.id)
  return {clean:true,overview:false,seeds:[...refs],
    input:JSON.stringify({unverified:first.text.split('\n').filter(l=>!first.missing.some(id=>l.includes(id))).join('\n'),
      warning:'上面是机器初稿，绝不是原始资料。引用以本轮证据为准。可能有项目遗漏、阶段过时、虚构因果、团队归属错误或反向关系。'}),
    task:'{asOf}。作为第二轮调查，先基于各长期方向检验上面完整总图、补缺。最终交给本人一份短但完整的层次图。先答更深一层想达成什么，哪些是愿望、实际方向、共用能力、团队交付，再按方向列 个人期待 → 投入的项目 → 本人曾经对项目设定的目标。不要按团队计划的树组织一个人，不提执行建议。先查不同行业里本人反复想成为什么样的角色、想要哪些能力，看看两条主线是否有一项不显眼的共同训练，找原始证据避免强行联系。哪些是用组织资源试，哪些是自己做，哪些当前转向但能力仍在？用probe逐支追查未覆盖方向与较晚记录，注意目录中有初稿遗漏的工程。重要人名用角色代称。项目历史目标与个人选择分列。优先找当事人的目的跨项目延续或变化的证据。别拿旧决定覆盖后续。无证据不下结论。只交付Markdown分层树，一行一个，有出处编号，不需要整段引文。最多2500字。'}
}

export function branchReview(records, pass) {
  const rows=archiveSlice(records), known=new Map(rows.map(r=>[r.id,r]))
  const seeds=new Set(pass.refs.filter(id=>known.has(id)&&pass.seen.includes(id)))
  const invalid=new Set(pass.missing)
  // Unverified text is only a search hypothesis. Don't repeat bad IDs as retrieval hints.
  const hypothesis=pass.text.split('\n').filter(line=>![...invalid].some(k=>line.includes(k)))
    .filter(l=>!l.includes('推断')&&!l.includes('因果')).join('\n')
  const fresh=rows.filter(r=>r.role==='user'&&r.at&&r.text.length<780&&!reject.test(r.text))
  const cues=/一人[\u4e00-\u9fff]{2}|自己用|时间换|我有个目标|当时.*现在|核心希望|个人核心|通用能力|练习|能经营|孵化|第一波|判断力|暂时不|之前的|过重|独立项目|我还做了|个人.*系统|个人.*价值|个人.*生活|我主攻|自举|全流程|主线|主业|副业|原子化|比重最大|未来主业|打算但|正式.{0,5}项目|我决定|开始按照|缺口|自己.{0,6}负责/
  for(const r of sample(fresh.filter(r=>cues.test(r.text)),150,r=>r.origin)) seeds.add(r.id)
  const docs=rows.filter(r=>r.role!=='user'&&r.offset===0&&/README|项目概览|阶段目标/.test(r.title))
  for(const r of sample(docs,55,r=>r.group??r.channel))seeds.add(r.id)
  return {clean:true,overview:false,seeds:[...seeds],
    input:JSON.stringify({hypothesis,warning:'初稿可能错。检查更晚材料。不要复述草稿。只用本轮真实证据。'}),
    task:'今天是{asOf}。构建整张目标树。核对角色归属，不能把团队结果、个人追求、交付项目放同一层。先用工具检查哪些同一用语实属不同领域、后续产品或项目是否被转移、遗漏的独立工程，主动查上级目标与低频分支。一个来源只证明当时语境。不要用旧“先不做”的表述盖掉后续行动。把现在还在做的和讨论过的区分。只输出 JSON 二维数组，每行严格为 [id, kind, level, name, owner, state, text, caveat, refs, parents]。id唯一英文短词；kind是goal或project，目标level按层级只能为生活/方向/能力/结果/阶段，项目level为空串；name是简明的个人结果、主线、阶段目标或具体项目名。owner只能是self/team/unknown，state只能是意愿/探索/计划/行动/判断。text写当时希望达成的结果或最近有证据的阶段。caveat写一个范围限制。refs是本轮看过的编号字符串数组，不带括号。parents是上级目标id数组，可跨分支关联，独立项目和顶层目标的parents均可为空。goal必须是本人期望，owner=self，团队与产品目标不能挂到个人目标里。没有依据则返回空数组。引用必须支持层级关系。项目的父目标是本人为何投入。排期、计划表、指标、历史任务不能作为树的骨架，不要生成待办。仅团队有材料而不知本人目的的项目不要强挂。最多32行，每行不超过100个汉字，优先保全主要方向的层级和分支。最多四轮取证。'}
}

// Strict input from a bounded model stage. Review labels describe provenance,
// never a probability. Any unsupported branch blocks the whole draft.
export function parseTree(text) {
  const array=JSON.parse(text.trim().replace(/^```(?:json)?/i,'').replace(/```$/,''))
  if(!Array.isArray(array)||array.length>60)throw Error('Expected a bounded tree')
  const entities=[],claims=[]
  for(const row of array) {
    if(!Array.isArray(row)||row.length!==10)throw Error('Expected ten fields per node')
    const [id,kind,level,name,owner,state,text,caveat,refList,parentList]=row
    const list=v=>Array.isArray(v)?v:typeof v==='string'?
      (v.trim().startsWith('[')?JSON.parse(v):v.split(',').map(x=>x.trim())):null
    const refs=list(refList),parents=list(parentList)
    if(!Array.isArray(parents)||!['goal','project'].includes(kind)||
      (kind==='goal'&&(!level||owner!=='self')))throw Error('Invalid branch')
    entities.push({id,kind,level,name})
    claims.push({id:'body-'+id,subject:id,owner,state,text,caveat,refs,links:[],
      ...(kind==='goal'?{horizon:({生活:'长期',方向:'长期',能力:'未定',结果:'项目',阶段:'阶段'})[level]}:{})})
    for(const subject of new Set(parents)){
      if(!array.some(r=>r[0]===subject&&r[1]==='goal'))throw Error('Invalid parent')
      claims.push({id:'edge-'+subject+'-'+id,subject,owner:'unknown',state:'线索',text:'归属待核对',caveat:'',
        horizon:'未定',refs,links:[{to:id,kind:'child',label:'关联'}]})
    }
  }
  return {entities,claims}
}

export function intentReview(records,snapshot) {
  const source=archiveSlice(records)
  const seeds=new Set(snapshot.evidence.map(e=>e.id))
  const self=source.filter(r=>r.role==='user'&&r.at&&r.text.length<800&&!reject.test(r.text))
  for(const r of sample(self.filter(r=>higher.test(r.text)||coreSignal.test(r.text)),105,r=>r.origin))
    seeds.add(r.id)
  const materials=source.filter(r=>r.role==='material'&&!r.group)
  for(const r of sample(materials,64,r=>r.channel))seeds.add(r.id)
  const topics=snapshot.entities.filter(e=>e.kind==='project').map(e=>e.name)
  return packetJob([...seeds],JSON.stringify({possible_projects:topics,warning:'名称只供检索。请独立核实。'}))
}
