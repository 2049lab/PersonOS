'use strict'
const {rows,types,status:stats,texts}=window.sayver
const $=id=>document.getElementById(id)
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))
const tabs={'画像':['profile','current'],'人生来信':['letter'],'关系':['graph','person','shared'],'人生事件':['life','fact'],'日月年':['chapter'],'录音':['recording'],'录音事件':['event'],'待办':['todo'],'活动':['activities'],'声音':['clips']}
const off=new Set(stats.disabled||[])
const selections=window.sayver.options||[]
const choices=selections.flatMap(s=>s.children.length?s.children:[s])
const audio=choices.some(s=>s.id==='audio'&&s.enabled&&s.available)&&!off.has('audio')
const group={current:'profile',graph:'relations',person:'relations',shared:'relations',fact:'life'}
for(const [name,items] of Object.entries(tabs))if(items.every(k=>off.has(group[k]||k)))delete tabs[name]
const tabOf=r=>Object.keys(tabs).find(key=>tabs[key].includes(r.kind))
const showTime=r=>r.at.slice(0,19).replace('T',' ')
const offset=ms=>[ms/3600000,ms/60000%60,ms/1000%60].map(n=>String(Math.floor(n)).padStart(2,'0')).join(':')
const byID=new Map(rows.map(r=>[r.id,r]))
const recordings=new Map(rows.filter(r=>r.kind==='recording').map(r=>[r.meta.recording,r]))
const profiles=rows.filter(r=>r.kind==='profile'||r.kind==='current').sort((a,b)=>a.at.localeCompare(b.at)||a.seen.localeCompare(b.seen))
rows.sort((a,b)=>b.at.localeCompare(a.at)||b.seen.localeCompare(a.seen))
const days=new Set()
for(const r of rows){
  if(r.at.length>=10)days.add(r.at.slice(0,10))
  for(const day of Object.keys(r.meta.days||{}))days.add(day)
}
for(const day of [...days].sort().reverse())$('date').add(new Option(day,day))
$('date').disabled=!days.size
if(off.has('transcript'))$('query').placeholder='搜索全部标题和正文'

let active='全部', selected, visible=[], page=0
let query='', generation=0, timer, scanning=false, missed=0
const pageSize=60
// Only pre-migration exports omit the connection zone.
const timeZone=window.sayver.timezone??'Asia/Shanghai'
const localTime=new Intl.DateTimeFormat('sv-SE',{timeZone,year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit',hourCycle:'h23'})
const fileFor=r=>!off.has('transcript')&&r.kind==='recording'&&texts[r.meta.recording]
const loading=new Map()
// file: pages cannot fetch JSON. Each local script delivers only to its own pending reader.
window.showTranscript=(key,lines)=>document.currentScript?.receive?.(key,lines)
function readLines(r){
  const file=fileFor(r), key=r.meta.recording
  if(!file||!/^[0-9a-f]{16}-[0-9]+\.js$/.test(file)||!file.startsWith(key+'-'))return Promise.resolve(null)
  if(!loading.has(file)){
    const pending=new Promise(resolve=>{
      const script=document.createElement('script')
      script.receive=(id,lines)=>resolve(id===key&&Array.isArray(lines)?lines:null)
      script.onload=script.onerror=()=>{script.remove();resolve(null)}
      script.src='texts/'+file
      document.head.append(script)
    })
    loading.set(file,pending.finally(()=>loading.delete(file)))
  }
  return loading.get(file)
}
function snippet(text){
  const i=text.toLowerCase().indexOf(query)
  if(i<0)return ''
  const start=Math.max(0,i-14), end=Math.min(text.length,i+query.length+32)
  return (start?'…':'')+esc(text.slice(start,i))+'<mark>'+esc(text.slice(i,i+query.length))+'</mark>'+
    esc(text.slice(i+query.length,end))+(end<text.length?'…':'')
}
function redraw(preferred,at,invalid=false){
  const token=++generation, day=$('date').value
  clearTimeout(timer)
  query=$('query').value.trim().toLowerCase()
  $('tabs').innerHTML=['全部',...Object.keys(tabs)].map(k=>'<button class="'+(active===k?'active':'')+'" data-tab="'+k+'">'+k+'</button>').join('')
  $('tabs').querySelector('.active')?.scrollIntoView({block:'nearest',inline:'nearest'})
  visible=[]
  const files=[]
  for(const row of rows){
    if(active!=='全部'&&!tabs[active].includes(row.kind))continue
    const same=!day||row.at.startsWith(day)
    const line=row.meta.days?.[day]
    if(query&&fileFor(row)&&(!day||line!=null))files.push(row)
    if(!same&&(query||line==null))continue
    const excerpt=query&&(snippet(row.body)||snippet(row.title)||snippet(row.basis))
    if(query&&!excerpt)continue
    visible.push({row,excerpt,line:same?undefined:line,time:same?showTime(row):day})
  }
  scanning=files.length>0
  missed=0
  selected=invalid?null:visible.find(hit=>hit.row===preferred)||visible[0]
  if(selected&&at!=null)selected.at=at
  page=Math.max(0,Math.floor(visible.indexOf(selected)/pageSize))
  list()
  if(invalid)missing()
  else detail(null,at!=null)
  $('list').scrollTo(0,0)
  $('list').querySelector('.active')?.scrollIntoView({block:'nearest',inline:'nearest'})
  if(scanning)timer=setTimeout(()=>scan(files,day,token),160)
}
async function scan(files,day,token){
  let last=performance.now(), shown=visible.length
  for(const row of files){
    if(token!==generation)return
    const lines=await readLines(row)
    if(token!==generation)return
    if(!lines){missed++;continue}
    const base=Date.parse(row.at)
    for(let i=0;i<lines.length;i++){
      if(i%500===0&&performance.now()-last>40){
        if(shown!==visible.length){
          list()
          shown=visible.length
        }
        await new Promise(resolve=>setTimeout(resolve,0))
        if(token!==generation)return
        last=performance.now()
      }
      const [at,,text]=lines[i]
      const excerpt=snippet(text)
      if(!excerpt)continue
      const time=localTime.format(base+at)
      if(day&&!time.startsWith(day))continue
      const hit={row,line:i,time,excerpt,at}
      visible.push(hit)
      if(!selected){selected=hit;detail(lines)}
    }
  }
  scanning=false
  list()
  if(!selected)detail()
}
function list(){
  $('total').textContent=visible.length.toLocaleString('zh-CN')+' 条'
  $('progress').textContent=scanning?'正在搜索本机逐字稿…':missed?missed+' 份逐字稿未能读取，请刷新后重试。':''
  const from=page*pageSize
  $('list').innerHTML=(page?'<button id="previous">上一页</button>':'')+
    visible.slice(from,from+pageSize).map((hit,i)=>{
      const r=hit.row
      const label=hit.line!=null?'原话':active==='全部'?types[r.kind]:r.basis
      return '<button data-hit="'+(from+i)+'" class="'+(hit===selected?'active':'')+'"><small>'+
        esc(hit.time)+'　'+esc(label)+'</small><strong>'+esc(r.title)+'</strong>'+
        (hit.excerpt?'<span class="excerpt">'+hit.excerpt+'</span>':'')+'</button>'
    }).join('')+(from+pageSize<visible.length?'<button id="more">下一页</button>':'')
}
const jump=(r,label)=>r?'<button data-go="'+r.id+'">'+esc(label)+'</button>':''
function portrait(r){
  const i=profiles.indexOf(r), before=profiles[i-1], after=profiles[i+1]
  const keys=Object.keys({...before?.meta.fields,...r.meta.fields})
  const delta=r.meta.changed
  const intro=before?(delta.length?'对比 '+before.at+'，'+delta.length+' 项有变化。':'与上一版相同。'):'这是已读取的第一份版本。'
  const field=k=>'<h3>'+esc(k)+(delta.includes(k)?'　<mark>有变化</mark>':'')+'</h3><p>'+esc(r.meta.fields[k]||'本版未提供')+'</p>'+
    (delta.includes(k)?'<details><summary>查看上版</summary><p>'+esc(before?.meta.fields[k]||'上版未提供')+'</p></details>':'')
  return '<div class="line">'+jump(before,'← 上一版')+jump(after,'下一版 →')+'</div><p>'+esc(intro)+
     '这些内容是 Sayver 当时的解读。</p>'+delta.map(field).join('')+
     (delta.length&&delta.length<keys.length?'<details><summary>其余字段</summary>'+keys.filter(k=>!delta.includes(k)).map(field).join('')+'</details>':
      keys.filter(k=>!delta.includes(k)).map(field).join(''))
}
const canPlay=r=>audio&&r.kind==='recording'&&/^[0-9a-f]{16}$/.test(r.meta.recording)
function validTime(r,ms){
  const end=r.meta.ended_at
  return Number.isSafeInteger(ms)&&ms>=0&&(end==null||ms<end-Date.parse(r.at))
}
const command=(key,ms)=>'~/.local/bin/personos-sayver play '+key+' --at-ms '+ms
async function copyCommand(button,text,output){
  try{
    await navigator.clipboard.writeText(text)
    if(output&&output.textContent!==text)return
    button.textContent='已复制'
    setTimeout(()=>{if(button.textContent==='已复制')button.textContent='复制播放命令'},1800)
  }catch{
    if(output&&output.textContent!==text)return
    if(!output){
      output=document.createElement('code')
      output.textContent=text
      button.replaceWith(output)
    }else button.textContent='请手动复制'
    const range=document.createRange()
    range.selectNodeContents(output)
    window.getSelection().removeAllRanges()
    window.getSelection().addRange(range)
  }
}
function positionPicker(r){
  const button=$('copy'), output=$('cmd')
  const inputs=Array.from($('position').querySelectorAll('input'))
  function update(){
    const ms=inputs.reduce((seconds,input)=>seconds*60+input.valueAsNumber,0)*1000
    button.disabled=!inputs.every(input=>input.validity.valid)||!validTime(r,ms)
    button.textContent='复制播放命令'
    output.textContent=button.disabled?'请输入录音范围内的时间，分和秒请填 0 到 59。':command(r.meta.recording,ms)
  }
  $('position').oninput=update
  button.onclick=()=>copyCommand(button,output.textContent,output)
  update()
}
function recording(r){
  const file=fileFor(r)
  return '<p>'+esc(r.body)+'</p>'+(canPlay(r)?$('playback').innerHTML:'')+
    (file&&['unavailable','pending'].includes(r.meta.status)?'<p>本次不可读，以下为上次读到的历史版本。</p>':'')+
    (off.has('transcript')?'':'<div id="words">'+(file?'读取逐字稿…':'此版本暂无可读原句。')+'</div>')
}
function highlight(container){
  if(!query)return
  const nodes=document.createTreeWalker(container,NodeFilter.SHOW_TEXT)
  while(nodes.nextNode()){
    const node=nodes.currentNode, i=node.data.toLowerCase().indexOf(query)
    if(i<0)continue
    const match=node.splitText(i)
    match.splitText(query.length)
    const mark=document.createElement('mark')
    match.replaceWith(mark)
    mark.append(match)
    const folded=mark.closest('details')
    if(folded)folded.open=true
    return mark
  }
}
function reveal(element,explicit){
  if(!element)return
  if(explicit)element.scrollIntoView({block:'center'})
  else if($('detail').scrollHeight>$('detail').clientHeight){
    const pane=$('detail')
    pane.scrollTop+=element.getBoundingClientRect().top-pane.getBoundingClientRect().top-pane.clientHeight/3
  }
}
async function transcript(hit,lines,explicit){
  const r=hit.row,key=r.meta.recording,pane=$('words')
  lines=lines||await readLines(r)
  if(hit!==selected||!pane.isConnected)return
  if(!lines){pane.textContent='逐字稿更新中，请刷新后重试。';return}
  const target=hit.line??(hit.at==null?null:lines.findIndex(([at])=>at===hit.at))
  if(target===-1){
    $('detail').querySelector('.playback')?.remove()
    pane.textContent='本机逐字稿中没有这个时间点的原话，请重新搜索。'
    return
  }
  if(target!=null)history.replaceState(null,'','#'+r.id+'@'+lines[target][0])
  const line=([at,who,txt],index)=>{
    const button=canPlay(r)&&validTime(r,at)?'<button data-at="'+at+'">复制播放命令</button>':''
    const time=offset(at)+(at%1000?'.'+String(at%1000).padStart(3,'0'):'')
    return '<p'+(index===target?' class="target"':'')+'><small>'+esc(time)+'　'+esc(who)+button+'</small><span>'+esc(txt)+'</span></p>'
  }
  let start=target==null?0:Math.max(0,target-8)
  function draw(){
    const end=Math.min(start+100,lines.length)
    pane.innerHTML=(start?'<button id="earlier">查看前文</button>':'')+
      lines.slice(start,end).map((turn,i)=>line(turn,start+i)).join('')+
      (!lines.length?'暂无可读原句。':end<lines.length?'<button id="further">查看后文</button>':'')
    const focus=pane.querySelector('.target span')
    if(focus)highlight(focus)
  }
  pane.onclick=e=>{
    const button=e.target.closest('button')
    if(!button)return
    if(button.dataset.at)copyCommand(button,command(key,Number(button.dataset.at)))
    else{
      start=button.id==='earlier'?Math.max(0,start-100):start+100
      draw()
      pane.scrollIntoView({block:'start'})
    }
  }
  draw()
  reveal(pane.querySelector('.target'),explicit)
}
function missing(){
  $('detail').innerHTML='<p>本机没有这条记录，可能已更新或关闭同步。请重新搜索。</p>'
}
function detail(lines,explicit=false){
  const r=selected?.row
  if(!r){
    const message=!rows.length?'暂无同步内容，请检查同步设置。':scanning?'正在查找原话…':
      query?'没有找到匹配内容。试试更短的关键词，或重置日期和分类。':'当前筛选下没有资料。'
    $('detail').innerHTML='<p>'+message+'</p>'+(rows.length&&!scanning?'<button id="clear">查看全部资料</button>':'')
    history.replaceState(null,'',location.href.split('#')[0])
    return
  }
  const info=r.meta, key=info.recording
  let content=info.fields?portrait(r):r.kind==='recording'?recording(r):'<p>'+esc(r.body)+'</p>'
  if(r.kind!=='recording'&&key)content+='<div class="line">'+jump(recordings.get(key),'查看关联录音')+'</div>'
  if(info.truncated)content+='<p>摘要仅返回一部分。</p>'
  $('detail').innerHTML='<div><small>'+esc(types[r.kind])+'　·　'+esc(r.basis)+' '+esc(showTime(r))+
    (r.precision==='observed'?'　来源未给时间':'')+'</small><h2>'+esc(r.title)+'</h2>'+
    (info.period?'<small>材料涉及 '+esc(info.period)+'</small>':'')+'<div id="body">'+content+'</div>'+
    '<p><small>本机首次观察到此版本　'+esc(r.seen.slice(0,19).replace('T',' '))+'</small></p></div>'
  $('detail').scrollTop=0
  if($('position'))positionPicker(r)
  history.replaceState(null,'','#'+r.id+(selected.at==null?'':'@'+selected.at))
  if(selected.line==null&&selected.at==null&&query){
    reveal(highlight($('detail').querySelector('h2'))||highlight($('body')),explicit)
  }
  if(fileFor(r))transcript(selected,lines,explicit)
  else if(selected.at!=null)missing()
}
function reset(){ $('date').value='';$('query').value='';active='全部' }
function followLink(){
  reset()
  const match=/^#([0-9a-f]{24})(?:@(\d+))?$/.exec(location.hash)
  const row=location.hash?byID.get(match?.[1]):profiles.at(-1)||rows[0]
  const at=match?.[2]==null?undefined:Number(match[2])
  const invalid=!!location.hash&&(!row||(at!=null&&(!Number.isSafeInteger(at)||!fileFor(row))))
  active=row?tabOf(row):'全部'
  redraw(row,at,invalid)
}
window.addEventListener('hashchange',followLink)
document.addEventListener('click',e=>{
  const b=e.target.closest('button')
  if(!b)return
  const {tab,hit,go}=b.dataset
  if(tab){active=tab;redraw()}
  if(hit!=null){selected=visible[Number(hit)];list();detail(null,true)}
  if(go){const row=byID.get(go);reset();active=tabOf(row);redraw(row)}
  if(b.id==='more'||b.id==='previous'){
    page+=b.id==='more'?1:-1
    list()
    $('list').scrollTo(0,0)
  }
  if(b.id==='reset'||b.id==='clear'){reset();redraw()}
})
$('query').oninput=()=>{active='全部';redraw()}
$('date').onchange=()=>{active='全部';redraw()}
$('status').textContent=window.syncProblem?'同步需检查':'已检查 '+stats.checked.slice(5,16).replace('T',' ')
$('status').classList.toggle('error',!!window.syncProblem)
$('status').onclick=()=>{
  const names={portrait:'当前画像',portrait_history:'历史画像',life_events:'人生事件',
    people:'人物',graph:'关系图',letter_history:'历史来信',day:'日回顾',month:'月回顾',year:'年回顾'}
  for(const item of choices)names[item.id]=item.title
  const scope=selections.map(s=>{
    const enabled=s.children.filter(item=>item.enabled).map(item=>item.title)
    return s.title+'　'+(!s.enabled?'已关闭':enabled.join('、')||'已开启')
  })
  const unavailable=stats.unavailable.map(k=>names[k]||k)
  const notes=[
    window.syncProblem?'最近同步未完成（'+window.syncProblem+'）。':'',
    choices.every(x=>!x.enabled)?'已关闭所有类别，后台不会请求资料。':
      '上次检查 '+stats.checked.slice(0,19).replace('T',' ')+'，发现 '+stats.tools+' 个只读工具，共发出 '+stats.requests+' 次请求。刷新页面可查看更新。',
    scope.join('\n'),
    choices.some(x=>x.enabled&&x.available&&['event','transcript','activities','audio','clips'].includes(x.id))?
      '每次检查最近三天并补查离线期间。更早的改动按日期轮流核对。'+
      (stats.history_before?'下一轮从 '+stats.history_before+' 往前查。':''):'',
    choices.some(x=>x.enabled&&x.available&&['profile','life','chapter','relations','letter'].includes(x.id))?
      '当前画像、来信、关系图和最近三天的日回顾每次检查。历史资料分批复查。':'',
    unavailable.length?'本轮未能读取 '+unavailable.join('、')+'。':'',
    stats.pending?'还有 '+stats.pending+' 份逐字稿待检查。':'',
    stats.events_cut?'有 '+stats.events_cut+' 条事件的摘要不完整。':'',
    stats.unclassified?'有 '+stats.unclassified+' 条活动暂无场景标签。':'',
    audio?'只有在本机终端执行播放命令时才读取原声。':'',
    stats.grant_started?'授权开始　'+stats.grant_started.slice(0,19).replace('T',' '):'',
    (stats.grant_expires?'授权到期　'+stats.grant_expires.slice(0,19).replace('T',' '):'授权到期时间暂未提供。')+
      '\n需要续期或更改授权范围时，请在终端执行 ~/.local/bin/personos-sayver renew。',
    '时间均按 Sayver 时区（'+timeZone+'）呈现。首次看到只说明本机何时取得该版本。事件与画像是来源解读，不能充当录音之外的独立证据。'
  ]
  $('coverage').innerHTML=notes.filter(Boolean).map(t=>'<p>'+esc(t)+'</p>').join('')
  document.querySelector('dialog').showModal()
}
$('close').onclick=()=>document.querySelector('dialog').close()
followLink()
