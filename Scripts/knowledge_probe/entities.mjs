// Pure projections of one account's authorized snapshot. No IO or automatic promotion.
import { fingerprint } from './chronicle.mjs'

const types = new Set(['goal','project','person','cognition','profile','knowledge'])
const owners = new Set(['self','team','material','unknown'])
const states = new Set(['意愿','探索','计划','行动','决定','否决','未做','达成','判断','线索','分工','资料'])
const horizons = new Set(['长期','年度','阶段','项目','未定'])
const string = s=>typeof s==='string' && !!s.trim()
function requireValue(ok, message) {
  if (!ok) throw new Error(message)
}
function unique(items) {
  const out=new Map()
  for(const item of items) {
    requireValue(string(item.id) && !out.has(item.id),'Missing or duplicate ID')
    out.set(item.id,item)
  }
  return out
}

function checkClaim(c, entities, rows, seen) {
  const entity=entities.get(c.subject)
  requireValue(entity && owners.has(c.owner) && states.has(c.state) && string(c.text),'Invalid claim')
  requireValue(Array.isArray(c.refs) && c.refs.length && c.refs.every(k=>seen.has(k)&&rows.has(k)),'Unseen evidence')
  const refs=[...new Set(c.refs)]
  const cited=refs.map(k=>rows.get(k))
  const personal=cited.some(x=>x.role==='user')
  const project=cited.some(x=>['user','team','artifact'].includes(x.role))
  requireValue(c.owner!=='self'||personal,'No first-party evidence')
  requireValue(!['goal','person','profile'].includes(entity.kind)||project,'Unattributed participation')
  requireValue(entity.kind!=='profile'||(personal && c.owner==='self'),'Unsupported profile')
  requireValue(!['达成','决定','行动','分工','否决'].includes(c.state)||project,'No decision maker')
  requireValue(entity.kind!=='goal'||horizons.has(c.horizon),'Missing goal horizon')
  requireValue(c.state!=='判断'||string(c.caveat),'Missing qualification')
  if (c.projectGoal) {
    const {setBy,period,validity}=c.projectGoal
    requireValue(entity.kind==='project' && project && string(period) &&
      ['self','team','unknown'].includes(setBy) && setBy===c.owner &&
      ['historical','unknown'].includes(validity) && cited.some(r=>r.at &&
        (setBy!=='self'||r.role==='user')), 'Invalid project target')
  }
  if (c.metric) requireValue((entity.kind==='goal'||c.projectGoal) && string(c.metric.name) && string(c.metric.unit)
    && string(c.metric.value) && string(c.metric.period),'Invalid metric')
  const links=(c.links||[]).map(({to,label,kind='related'})=>{
    requireValue(to!==c.subject && entities.has(to) && string(label),'Invalid relationship')
    requireValue(kind==='related'||(kind==='child' && entity.kind==='goal' &&
      ['goal','project'].includes(entities.get(to).kind)), 'Invalid goal branch')
    return {to,label,kind}
  })
  const at=cited.every(r=>r.at)?cited.map(r=>r.at).sort().at(-1):null
  const out={id:c.id,subject:c.subject,owner:c.owner,state:c.state,text:c.text,
    caveat:typeof c.caveat==='string'?c.caveat:'',refs,links,at}
  if(c.projectGoal) {
    const {setBy,period,validity}=c.projectGoal
    out.projectGoal={setBy,period,validity}
  }
  if(c.metric)out.metric={name:c.metric.name,value:c.metric.value,unit:c.metric.unit,period:c.metric.period}
  if(entity.kind==='goal') out.horizon=c.horizon
  if(c.replaces)out.replaces=c.replaces
  return out
}
const scope=c=>[c.subject,c.owner,c.horizon,c.projectGoal?.setBy,c.projectGoal?.period,c.metric?.name,c.metric?.unit,c.metric?.period].join('|')

export function compile(draft, records, {seen,scopeID}={}) {
  requireValue(string(scopeID)&&Array.isArray(seen),'Missing scope or evidence log')
  const rows=unique(records), allowed=new Set(seen)
  const entities=unique(draft.entities.map(({id,kind,name,cardID,level})=>{
    requireValue(types.has(kind)&&string(name),'Unknown entity')
    if(level)requireValue(kind==='goal' && ['生活','方向','能力','结果','阶段'].includes(level),'Invalid goal level')
    return {id,kind,name,...(level?{level}:{}),...(kind==='knowledge' && string(cardID)?{cardID}:{})}
  }))
  const claims=draft.claims.map(c=>checkClaim(c,entities,rows,allowed))
  const indexed=unique(claims),superseded=new Set()
  for(const c of claims) if(c.replaces) {
    const prev=indexed.get(c.replaces)
    requireValue(prev && scope(c)===scope(prev) && prev.at && c.at && prev.at<c.at &&
      !superseded.has(prev.id) && c.refs.some(id=>!prev.refs.includes(id)), 'Ambiguous replacement')
    superseded.add(prev.id)
  }
  const used=new Set(claims.flatMap(c=>c.refs))
  const evidence=[...used].map(k=>{
    const r=rows.get(k)
    return {id:k,at:r.at??null,channel:r.channel,role:r.role,title:r.title,
      excerpt:r.excerpt||r.text,digest:fingerprint(r)}
  })
  const subjects=new Set(claims.map(c=>c.subject))
  requireValue(subjects.size===entities.size,'Orphan entity')
  hierarchy({claims,entities:[...entities.values()]})
  return {version:1,scopeID,entities:[...entities.values()],claims,evidence}
}

// A single project may serve several goals. Context links do not create a parent.
export function hierarchy({claims,entities}) {
  const children=new Map(), hasParent=new Set(), old=new Set(claims.map(c=>c.replaces))
  for(const c of claims) if(!old.has(c.id)) for(const link of c.links) {
    if(link.kind!=='child')continue
    if(!children.has(c.subject))children.set(c.subject,new Set())
    children.get(c.subject).add(link.to)
    hasParent.add(link.to)
  }
  const done=new Set(),stack=new Set()
  function visit(id) {
    requireValue(!stack.has(id),'Goal cycle')
    if(done.has(id))return
    stack.add(id)
    for(const child of children.get(id)||[])visit(child)
    stack.delete(id)
    done.add(id)
  }
  for(const id of children.keys())visit(id)
  return {roots:entities.filter(e=>e.kind==='goal'&&!hasParent.has(e.id)).map(e=>e.id),children,
    unattached:entities.filter(e=>e.kind==='project'&&!hasParent.has(e.id)).map(e=>e.id)}
}

export function project(snapshot,records,{scopeID,until,exclude=[]}={}) {
  requireValue(snapshot.version===1 && scopeID===snapshot.scopeID,'Wrong snapshot scope')
  const rows=unique(records)
  const lost=new Set(snapshot.evidence.filter(e=>!rows.has(e.id)||
    fingerprint(rows.get(e.id))!==e.digest||exclude.includes(e.channel)).map(e=>e.id))
  const hidden=new Set(snapshot.claims.filter(c=>c.refs.some(k=>lost.has(k))).map(c=>c.id))
  // The replacement graph consists of disjoint chains, even if input order is arbitrary.
  const chain=new Map()
  for(const c of snapshot.claims) if(c.replaces) {
    for(const [a,b] of [[c.id,c.replaces],[c.replaces,c.id]]) {
      if(!chain.has(a))chain.set(a,[])
      chain.get(a).push(b)
    }
  }
  for(const id of hidden) for(const k of chain.get(id)||[]) hidden.add(k)
  const active=snapshot.claims.filter(c=>!hidden.has(c.id)&&(!until||(c.at && c.at<=until)))
  const visible=new Set(active.map(c=>c.subject))
  const used=new Set(active.flatMap(c=>c.refs))
  const old=new Set(active.map(c=>c.replaces).filter(Boolean))
  const claims=active.map(c=>({...c,historical:old.has(c.id),links:c.links.filter(l=>visible.has(l.to))}))
  return {version:1,scopeID,entities:snapshot.entities.filter(e=>visible.has(e.id)),claims,
    evidence:snapshot.evidence.filter(e=>used.has(e.id))}
}
