// Each relation has its own burden of proof. Labels are model hypotheses.
// A passing packet is eligible for human review only, never an executable instruction.
export const models = {
  goal: ['本人想得到什么变化，为什么值得投入？', '本人追求的结果','受益者与时间范围','aspiration'],
  project: ['哪个产物或问题在持续推进？','具体边界或产物','当时能证实的参与或阶段','activity','decision','request','record'],
  projectGoal: ['谁在什么时候为哪个项目设过目标？','目标对象和结果','制定方与适用期','target'],
  person: ['谁在什么事情里参与过？','角色与对象','具体互动或分工','activity','decision','record'],
  cognition: ['什么条件下会怎样取舍？','适用条件和选择','本人依据或反例','reason'],
  profile: ['本人如何描述自己？','自述的角色或偏好','适用场景或时段','identity'],
  knowledge: ['这份材料教人解决什么问题？','可复用的原理或方法','适用条件或局限','explanation']
}
export const rubric=Object.entries(models).map(([type,[question,a,b,...acts]])=>
  [type,question,a,b,acts.join('/')].join(' | ')).join('\n')
// A quoted brief can describe an intended reader, persona or destination.
// Require an attributable statement in addition to the model's speech-act guess.
const explicitSelf=/我(?!们).{0,12}(?:想|希望|要|打算|追求|主攻|准备|决定|计划|目标|成为|尝试|学习|需要|理想|为了|以后|练习|长远|个人)/u
const brief=/请(?:你)?(?:扮演|作为|以一名)|你是(?:一名|一个)|评审文件|评审要求|请逐项|角色设定|委派任务|模拟用户|以用户身份|^任务[:：]/u
function personalBasis(row) {
  return row.role==='user' && !brief.test(row.text) && explicitSelf.test(row.text)
}
const direct=new Set(['aspiration','identity','reason','request'])
const valid=s=>typeof s==='string' && !!s.trim()
export function assess(items,rows,seen) {
  if(!Array.isArray(items)||items.length>40)throw Error('Expected bounded evidence packets')
  const index=new Map(rows.map(r=>[r.id,r])), permitted=new Set(seen)
  const candidates=[],held=[]
  for(const [i,x] of items.entries()) {
    function hold(reason){held.push({index:i,reason})}
    if(!x||!Object.hasOwn(models,x.type)||![x.object,x.a,x.b,x.limit].every(valid)||
      !Array.isArray(x.support)||!x.support.length){hold('incomplete');continue}
    if(!x.support.every(s=>s&&index.has(s.ref)&&permitted.has(s.ref))){hold('unseen');continue}
    const acts=models[x.type].slice(3)
    const support=[],origins=new Set()
    for(const {ref,act} of x.support) {
      const r=index.get(ref)
      if(!acts.includes(act)||!r.role||['event','unknown'].includes(r.role)) continue
      if(direct.has(act) && r.role!=='user') continue
      if(x.type!=='knowledge' && !['user','team','artifact'].includes(r.role))continue
      if(x.type==='projectGoal'&&(!r.at||!['self','team','unknown'].includes(x.actor)||
        (x.actor==='self'&&r.role!=='user')))continue
      origins.add(JSON.stringify([r.channel,r.origin]))
      support.push({ref,act})
    }
    if(support.length!==x.support.length){hold('unsupported');continue}
    if(x.type==='goal' && !support.some(s=>personalBasis(index.get(s.ref)))){
      hold('no independent personal intent');continue
    }
    if(['profile','cognition'].includes(x.type)&&support.every(s=>brief.test(index.get(s.ref).text))){
      hold('brief only');continue
    }
    const {type,object,a,b,limit}=x
    candidates.push({type,object,a,b,limit,support,origins:origins.size,
      ...(type==='projectGoal'?{actor:x.actor,validity:'historical'}:{}),
      ...(support.every(s=>s.act==='request')?{status:'仅曾提出'}:{})})
  }
  return {candidates,held}
}

export function packetJob(seeds,context='') {
  return {seeds,clean:true,overview:false,input:context,
    task:'按以下建模问题回到原件。先判断一段话正在做什么，再决定关联。输出候选，不评定当前状态。\n类型 | 问题 | a | b | 可以证明它的行为\n'+rubric+
    '\n同一编号可支持多种关系，每种独立给证据。命令句本身只算request，不能证明完成或稳定偏好。转述、例子、助手建议不得标为本人。教程要对照导言和不同案例，避免把例子当对象。目标必须有直接的个人期望，产品要求另列。跨项目推断不算本人自述。对照方向与项目，再补人物、认知、画像、知识。对不同类型材料各找有价值的部分，允许空项。最多四轮查询。'+
    '只输出纯JSON数组，约12到22项。每项 {type,object:简洁对象名,a,b,limit:什么仍不成立,support:[{ref:原始编号,act:表中英文行为}]}。projectGoal 另写 actor 为 self/team/unknown 表示制定人。人只用角色代称。每字段简短。'}
}
export function decodeJSON(text) {
  return JSON.parse(text.trim().replace(/^```(?:json)?/i,'').replace(/```$/,''))
}

export function relationJob(draft) {
  const nodes=new Map(draft.entities.map(e=>[e.id,[e.kind,e.level,e.name]]))
  const links=draft.claims.filter(c=>c.links.some(l=>l.kind==='child'))
  const input=JSON.stringify({unverified:links.map(c=>[c.id,nodes.get(c.subject),nodes.get(c.links[0].to)])})
  return {clean:true,overview:false,seeds:[...new Set(draft.claims.flatMap(c=>c.refs))],input,
    task:'审查关系。输入每行 [关系编号,上层意图,子目标或项目] 只是待证假设。先分清这条边在问所属领域，还是目的与手段。area=在该领域中具体研究、学习或推进的项目或分支，要求本人在该领域的具体参与，不能据此推断动机。只有上层是方向时可用area。若问目的与手段，逐条查本人为什么做它。有该项目以及有该目标分别成立，仍不能证明二者有关系。要找到本人把手段和目的连起来的陈述。用工具回到原件，检验它是否同样可能服务于另一个目的。不要为了树好看强挂，目录、同词、同领域、同时间、上级分工、产品功能和合理想象均不能证明目的。area和direct二者只选更贴切的一个。direct=本人的确交代用它达成这个目的，须指出证据如何连接两边。possible=合理但没有明说，none=不支持或相反。只返回JSON数组，每条 {id:关系编号,verdict:"area"或"direct"或"possible"或"none",why:证据如何支持或为何不足,alternative:另一种合理解释,refs:[本轮看到的原始编号]}。最多查四轮。'}
}

// A hypothesis never becomes a structural edge simply by being in the first tree.
export function verifyRelations(draft,answers,rows,seen) {
  if(!Array.isArray(answers)||answers.length>180)throw Error('Invalid relation review')
  const byID=new Map(rows.map(r=>[r.id,r])), allowed=new Set(seen)
  const claims=[],decisions=[]
  for(const c of draft.claims){
    if(!c.links.some(l=>l.kind==='child')){claims.push(c);continue}
    const hits=answers.filter(x=>x?.id===c.id)
    const a=hits[0]
    const ok=hits.length===1 && ['area','direct','possible','none'].includes(a.verdict) &&
      valid(a.why) && valid(a.alternative) && Array.isArray(a.refs) && a.refs.length &&
      a.refs.every(k=>allowed.has(k)&&byID.has(k)) &&
      (!['direct','area'].includes(a.verdict)||a.refs.some(k=>byID.get(k).role==='user'&&!brief.test(byID.get(k).text))) &&
      (a.verdict!=='area'||draft.entities.some(e=>e.id===c.subject&&e.level==='方向'))
    if(!ok){decisions.push({id:c.id,verdict:'unverified'});continue}
    const {id,why,alternative,verdict,refs}=a
    decisions.push({id,why,alternative,verdict,refs})
    if(verdict==='none')continue
    const direct=['direct','area'].includes(verdict)
    claims.push({...c,text:why,caveat:alternative,state:direct?'判断':'线索',
      refs:[...new Set([...c.refs,...refs])],
      links:c.links.map(l=>({...l,kind:direct?'child':'related',label:verdict==='area'?'所属领域':direct?'服务于该目标':'可能关联'}))})
  }
  return {draft:{entities:draft.entities,claims},decisions}
}

// On ambiguous records investigate a smaller speech act. The model points to
// local offsets by ID. It never has to reproduce the original characters.
export function passages(rows,items,held,seen) {
  const index=new Map(rows.map(r=>[r.id,r])), allowed=new Set(seen)
  const units=[], cases=[]
  for(const {index:i,reason} of held){
    if(['incomplete','unseen'].includes(reason)) continue
    const item=items[i], keys=[]
    for(const {ref} of item.support) {
      if(!allowed.has(ref)) continue
      const r=index.get(ref)
      if(!r||r.role!=='user')continue
      const spans=[...r.text.matchAll(/[^。！？；\n]{1,200}[。！？；\n]?/gu)]
      const chosen=new Set([...spans.slice(0,2),...spans.filter(m=>explicitSelf.test(m[0])).slice(0,6),...spans.slice(-2)])
      for(const span of spans)if(chosen.has(span)) {
        const id='u'+units.length
        units.push({id,ref,start:span.index,end:span.index+span[0].length,text:span[0],at:r.at})
        keys.push(id)
      }
    }
    if(keys.length)cases.push({i,question:models[item.type][0],keys})
    if(cases.length>=8)break
  }
  return {units,cases}
}

export function passageJob({units,cases}) {
  return {clean:true,overview:false,seeds:[...new Set(units.map(u=>u.ref))],
    input:JSON.stringify({units,cases}),task:'独立核对有多种说话行为的材料。每个问题只能使用对应 keys 的句段作核心证据。历史指令中也可能夹有自述，先看前后语境分辨说话人。按问题缩小断言。个人长期意图要区分当时愿望和后来状态，用工具查较晚的反例。项目只见请求则只记请求，涉及人物须确认具体他人参与，用户要求助手扮演的角色不可用。不得自行改题或补全。只返回 JSON 数组，每项 {i:问题序号数字,unit:最能作证的一个句段id,act:表中英文行为,claim:最窄的成立陈述,limit:不能推出什么,refs:[可选上下文原始编号]}。对证据仍不够的题只返回 {i,act:"unknown"}。最多三轮查询。'}
}

export function resolvePassages(input,answers,items,seen) {
  if(!Array.isArray(answers)||answers.length>32)throw Error('Invalid passage review')
  const allowed=new Set(seen), result=[]
  for(const {i,keys} of input.cases) {
    const hits=answers.filter(a=>a?.i===i)
    const a=hits[0], type=items[i].type
    if(hits.length!==1 || !keys.includes(a.unit)|| !models[type].slice(3).includes(a.act) ||
      !valid(a.claim)||!valid(a.limit)||!Array.isArray(a.refs))continue
    const refs=a.refs.map(k=>keys.includes(k)?input.units.find(v=>v.id===k)?.ref:k)
    if(!refs.every(k=>allowed.has(k)))continue
    const u=input.units.find(x=>x.id===a.unit)
    if(!allowed.has(u.ref)||type==='goal' && !personalBasis({role:'user',text:u.text}))continue
    result.push({index:i,type,act:a.act,claim:a.claim,limit:a.limit,at:u.at,
      status:a.act==='request'?'仅曾提出':'当时表述',ref:u.ref,start:u.start,end:u.end,
      refs:[...new Set([u.ref,...refs])]})
  }
  return result
}
