
// Each panel operates on one sample. No text or raw identifiers are loaded here.
const lab={scope:'',word:'', search:'', minimum:1, order:'', span:'share', selected:0, sortLocal:'unique'}
let resizeMap
function resetLab(){
 ruleFilter=reviewFilter='全部';termSearch=reviewSearch=''
 Object.assign(lab,{scope:'',word:'',search:'',minimum:1,order:'',span:'share',selected:0,sortLocal:'unique'})
}
function textPages(){
 const pages=[]
 if(r.mining)pages.push(['正文',()=>docLab(r.mining)])
 if(r.voice)pages.push(['发言分布',voiceLab])
 if(ws.some(mainTerm))pages.push(['词语分布',wordLab])
 if(r.review?.checked)pages.push(['模型复核',reviewLab])
 if(ws.some(x=>mainTerm(x)&&x.signal))pages.push(['统计筛选',stopLab])
 if(r.turns)pages.push(['收发间隔',turnLab])
 if(r.code)pages.push(['代码结构',codeLab])
 if(r.kind!=='document'&&r.rhythm)pages.push(['日历与峰值',rhythmLab])
 if(r.echo)pages.push(['文本复用',echoLab])
 if(r.kind!=='document')pages.push(['局部词串',localLab])
 pages.push(['概览',overview],['计数对照',countMethods],['词表',lexicon],['词簇',clusters],['时段',time])
 if(r.matched)pages.push(['同场对照',contrast])
 if(r.mining||K(D.imports||{}).length&&channel==='doc')pages.push(['导入资料',importLab])
 return [...pages,['方法',methods]]
}
const section=(title,inner)=>`<section class="labsection">${h(title)}${inner}</section>`
const duo=(first,second)=>`<div class="labgrid"><div>${first}</div><div>${second}</div></div>`
const df=(k,v)=>`<div class="datapoint"><span>${k}</span><strong>${v}</strong></div>`
const small=v=>`<small>${v}</small>`
const ratio=(a,b)=>b?pc(a/b):'—'
function bar(label,n,total,color='#657fc8',right=null){
 return `<div class="labbar"><span>${label}</span><div class="meter"><i style="background:${color};width:${total?Math.min(100,100*n/total):0}%"></i></div><span>${right??fmt(n)}</span></div>`
}
const selectLab=(id,caption,labels,value)=>`<label>${caption}<select aria-label="${caption}" id="${id}">${E(labels).map(([k,l])=>`<option value="${esc(k)}" ${k===String(value)?'selected':''}>${esc(l)}</option>`).join('')}</select></label>`
function bindLab(){
 if(resizeMap)resizeMap.disconnect()
 if($('#word-map')){
   fillMap()
   resizeMap=new ResizeObserver(entries=>{if($('#word-map')&&entries[0].contentRect.width>0)drawMap(shownTerms())})
   resizeMap.observe($('#word-map'))
 }
}
const palette=['#168577','#536fca','#c27830']
const dotColor=x=>palette[x.peak/x.n>=.5?2:x.peak/x.n>=.2?1:0]
const limits=()=>Math.max(1,...ws.map(x=>x.rooms))
function wordLab(){
 const m=limits()
 lab.minimum=Math.min(m,lab.minimum)
 const orders={...(r.idf_cap?{specificity:'区分度'}:{}),n:'含词记录',rooms:unit+'覆盖',rest:'移除最大'+unit,rank:'TextRank',diversity:'分布熵'}
 if(r.kind!=='document')orders.g='周峰值 G²'
 if(!orders[lab.order])lab.order=K(orders)[0]
 return `<div class="labhead"><div><h2>出现得多，分布有多广？</h2><p>横轴是含词${record}数，纵轴是覆盖${unit}数。两轴均取对数。</p></div>
 <div class="labtools"><input type="search" id="word-search" aria-label="搜索当前词表" placeholder="在当前词表查找" value="${esc(lab.search)}">${availableScreen()}${selectLab('order','标注依据',orders,lab.order)}</div></div>
 <div class="maplayout"><article class="mapwrap"><div class="lablegend"><span>最大${unit}占比</span>${['不足 20%','20% 至不足 50%','至少 50%'].map((t,i)=>`<span><i style="background:${palette[i]}"></i>${t}</span>`).join('')}<span class="sp" id="word-count"></span></div>
 <div id="word-map"></div>
 <div class="mapcontrols"><label>至少覆盖 <output id="coverage-n">${lab.minimum}</output> 个${unit}<input id="coverage" type="range" min="1" max="${m}" value="${lab.minimum}"></label><span class="sp">点选圆点或右侧词条</span><button id="reset-map">重置</button></div></article>
 <aside class="inspector"><div class="keyline"><select id="word-choice" aria-label="选择词串"></select></div><div id="word-info" aria-live="polite"></div></aside></div>
 <div id="linked-chart"></div>`+
 section('同一批词的不同排序',note('各列独立排序。TextRank 按同一条记录内的共现关系计算，分布熵越高表示命中分散在更多单元中。点词条查看原始计数。')+`<div id="leaders"></div>`+
 `<details><summary>计算方法与限制</summary>${note((r.idf_cap?'区分度按 ln(1 + 命中数) × 结巴 IDF × (0.5 + 同频分位) 排序。IDF 上限为当前范围第 75 百分位，未收录词用该上限，缺少同频分位时取 0.5。该值只用于排序。':'')+'图中每个点是一个候选词。相同坐标可重合，下拉框可逐个选择。各词表独立筛选，不含固定字串。默认保留候选，只排除有明确忽略依据的词。结巴词法隐藏功能词与未对齐片段。TextRank 按默认保留范围的词对计算，未进入图的词没有该数值。共现图排除包含与首尾重叠的词对，至少共同命中 3 条，边权为共同命中数除以两词命中数乘积的平方根。TextRank 阻尼系数 0.85，孤立点留空。分布熵以 2 为底，单位为比特。周峰值只用于描述已有记录。')}</details>`)
}
const weight=(w,order)=>order==='g'?w.burst?.g:order==='rank'?ranked(w):w[order]
function sortedTerms(arr,order){
 return arr.filter(x=>weight(x,order)!=null).sort((a,b)=>weight(b,order)-weight(a,order)||b.n-a.n||(a.word<b.word?-1:1))
}
const shownTerms=()=>sortedTerms(ws.filter(x=>byScope(x,lab.scope)&&x.rooms>=lab.minimum&&x.word.includes(lab.search.trim().toLowerCase())),lab.order)
function fillMap(){
 const rows=shownTerms()
 if(!rows.some(x=>x.word===lab.word))lab.word=rows[0]?.word||''
 $('#word-count').textContent=fmt(rows.length)+' 个词'
 $('#coverage-n').value=lab.minimum
 $('#word-choice').innerHTML=rows.map(w=>`<option value="${esc(w.word)}">${esc(w.word)} · ${fmt(w.n)} 条</option>`).join('')||'<option>无符合条件的词</option>'
 $('#word-choice').value=lab.word
 drawMap(rows)
 inspectTerm()
 const orders=[...(r.idf_cap?['specificity']:[]),'n','rooms','rest','rank','diversity']
 const lists=orders.map(k=>sortedTerms(rows,k).slice(0,10))
 $('#leaders').innerHTML=table([...(r.idf_cap?['区分度']:[]),'含词记录',unit+'覆盖','去掉最大'+unit,'TextRank','分布熵'],lists[0].map((_,i)=>lists.map((a,j)=>{
   const w=a[i],key=orders[j]
   if(!w)return '—'
   return term(w.word)+'　'+small(key==='rank'?ranked(w).toFixed(4):fmt(w[key]))
 })))
}
function drawMap(items){
 const el=$('#word-map'),W=el.clientWidth,H=el.clientHeight
 if(!W||!H)return
 if(!items.length){el.innerHTML=note('此范围没有可绘制的词。可降低覆盖门槛，或换一种标注依据。');return}
 const left=38,right=W-23,top=24,bottom=H-33
 let art=''
 function axis(key,horizontal){
   const vals=items.map(v=>v[key]),a=Math.min(...vals),b=Math.max(...vals)
   const lo=Math.log10(a)-.07,hi=Math.max(lo+.45,Math.log10(b)+.07)
   const pos=n=>horizontal?left+(right-left)*(Math.log10(n)-lo)/(hi-lo):bottom-(bottom-top)*(Math.log10(n)-lo)/(hi-lo)
   let last=-Infinity
   for(let power=0;power<=Math.ceil(hi);power++)for(const base of [1,2,3,5,7]){
    const tick=base*10**power,v=pos(tick)
    if(Math.log10(tick)<lo||Math.log10(tick)>hi||Math.abs(v-last)<(horizontal?48:31))continue
    last=v
    art+=horizontal?`<path d="M${v},${top}V${bottom}" stroke="#e8ecf2"/><text x="${v}" y="${bottom+19}" text-anchor="middle">${fmt(tick)}</text>`:`<path d="M${left},${v}H${right}" stroke="#e8ecf2"/><text x="${left-7}" y="${v+4}" text-anchor="end">${fmt(tick)}</text>`
   }
   return pos
 }
 const px=axis('n',true),py=axis('rooms',false)
 const labels=[],occupied=[],focus=items.find(x=>x.word===lab.word)
 const order=focus?[focus,...items.filter(x=>x!==focus)]:items
 for(const w of order){
   const x=px(w.n),y=py(w.rooms),len=Array.from(w.word).reduce((n,z)=>n+(z.charCodeAt(0)>255?13:8),0)+10
   if(labels.length>=(W<470?7:14))break
   for(const [dx,dy] of [[8,-17],[-len-8,-17],[8,4],[-len-8,4],[8,-32],[-len-8,-32]]){
    const l=x+dx,t=y+dy
    if(l<left-3||l+len>W-2||t<2||t+19>bottom+3||occupied.some(([a,b,c])=>l<a+c+4&&a<l+len+4&&Math.abs(t-b)<22))continue
    occupied.push([l,t,len])
    labels.push(`<g data-focus="${esc(w.word)}"><rect x="${l}" y="${t}" width="${len}" height="18" rx="4" fill="${w===focus?'#203457':'white'}" fill-opacity=".95"/><text class="termname" x="${l+5}" y="${t+13}" fill="${w===focus?'white':'#253755'}">${esc(w.word)}</text></g>`)
    break
   }
 }
 art+=order.reverse().map(w=>{
   const x=px(w.n),y=py(w.rooms)
   return `<g data-focus="${esc(w.word)}"><title>${esc(w.word)} · ${fmt(w.n)} 条 · ${fmt(w.rooms)} 个${unit}</title>${w===focus?`<circle cx="${x}" cy="${y}" r="8" stroke="#243956" fill="none"/>`:''}<circle cx="${x}" cy="${y}" r="${w===focus?5:3.7}" fill="${dotColor(w)}" opacity="${w===focus?1:.68}"/></g>`
 }).join('')
 el.innerHTML=`<svg width="${W}" height="${H}" fill="#667589" role="img" aria-label="词语含词记录与覆盖数散点图">${art}${labels.join('')}</svg>`
}
function inspectTerm(){
 const w=r.words[lab.word]
 if(!w){$('#word-info').innerHTML=msg;$('#linked-chart').innerHTML='';return}
 const links=r.pairs.filter(z=>z.a===w.word||z.b===w.word).map(z=>[z.a===w.word?z.b:z.a,z.n]).filter(([k])=>byScope(r.words[k],lab.scope)).slice(0,4)
 $('#word-info').innerHTML=`<div class="labrow"><h3>${esc(w.word)}</h3><button class="sp labbutton" data-word="${esc(w.word)}">明细 ↗</button></div>`+
 (w.specificity!=null?df('区分度',fmt(w.specificity)):'')+(w.review?df('复核结果',esc(w.review.label)):'')+df('含词'+record,fmt(w.n)+' / '+fmt(r.rows))+df(unit+'覆盖',fmt(w.rooms)+' / '+fmt(r.groups.length))+df('有命中的日期',fmt(w.days)+' 天')+
 '<hr>'+df('最大单个'+unit,ratio(w.peak,w.n))+`<div class="ruler"><i style="background:${dotColor(w)};width:${w.peak/w.n*100}%"></i></div>`+
 df('移除后仍有',fmt(w.rest)+' 条')+df('不同文本',fmt(w.unique)+' 条')+'<hr>'+df('TextRank',ranked(w)?.toFixed(4)??'—')+df('分布熵',fmt(w.diversity)+' bit')+
 (links.length?`<div class="linkrows">${links.map(([k,n])=>`<button class="token" data-focus="${esc(k)}">${esc(k)} · ${n}</button>`).join('')}</div>`:small('当前词表中没有达到门槛的共现词对'))
 $('#linked-chart').innerHTML=weekPlot(w)
}


const dayShift=(d,n)=>new Date(Date.parse(d+'T00:00:00Z')+n*86400000).toISOString().slice(0,10)
function timeline(series){
 if(!series.length)return msg
 const high=Math.max(0,...series.map(d=>d.v))||1
 return `<div class="timeline">${series.map(row=>row.v==null?'<span class="blank"></span>':
 `<button data-tip="${esc(row.label)}" aria-label="${esc(row.label)}" class="${row.selected?'highlight':''}"><i style="height:${row.v?Math.max(2,row.v/high*100):0}%"></i></button>`).join('')}</div>`+
 `<div class="axisline"><span>${esc(series[0].k)}</span><span>${esc(series.at(-1).k)}</span></div><div class="graph-note">${esc((series.find(x=>x.selected)||series.find(x=>x.v===Math.max(...series.map(t=>t.v)))||series[0]).label)}</div>`
}
function weekPlot(w){
 const weeks=r.weeks
 if(!weeks.length)return ''
 const lookup=new Map(weeks.map(x=>[x.start,x])), values=[],b=w.burst
 const dense=(Date.parse(weeks.at(-1).start)-Date.parse(weeks[0].start))<7*86400000*380
 const starts=dense?[]:weeks.map(x=>x.start)
 if(dense)for(let start=weeks[0].start;start<=weeks.at(-1).start;start=dayShift(start,7))starts.push(start)
 for(const k of starts){
   const m=lookup.get(k)?.n||0
   let n=0
   for(let j=0;j<7;j++)n+=w.byDay[dayShift(k,j)]||0
   values.push({k,v:!m?null:lab.span==='hits'?n:n/m,selected:b?.from===k,label:`${k} 当周　${fmt(n)} / ${fmt(m)} 条　${ratio(n,m)}`})
 }
 return `<div class="labsection"><div class="labhead"><h2>${esc(w.word)} · 每周分布</h2><div class="labtools">${selectLab('span','纵轴',{share:'当周占比',hits:'含词条数'},lab.span)}</div></div>`+
 timeline(values)+note((dense?'斜纹代表当周没有可用记录。':'仅列有记录的周，间距不代表日历跨度。')+(b?`深蓝为 G² 最高的一周，命中 ${b.hits} / ${b.total}（${ratio(b.hits,b.total)}），其他周合计 ${b.other} / ${b.outside}（${ratio(b.other,b.outside)}）。`:r.kind==='document'?'采用资料日期，未计算活动峰值。':'没有达到门槛的高占比周。'))+'</div>'
}
function localLab(){
 const words=[...r.local].sort((a,b)=>b[lab.sortLocal]-a[lab.sortLocal])
 return `<div class="labhead"><h2>只出现在一两个${unit}的词串</h2><div class="labtools">${selectLab('local-sort','排序',{unique:'不同文本',n:'含词记录',days:'覆盖天数'},lab.sortLocal)}</div></div>`+
 note('这一组没有达到常规词表的跨'+unit+'门槛。至少命中 6 条、3 种不同文本，保留不同文本数最多的 80 个，不参与常规词簇。')+
 table(['词串','含词记录','不同文本',unit+'数','日期数','最大'+unit+'占比','首次','末次'],words.map(x=>[esc(x.word),x.n,x.unique,x.rooms,x.days,ratio(x.peak,x.n),x.first,x.last]))
}
function rhythmLab(){
 const a=r.rhythm
 const m=Math.max(...a.weekdays.map(x=>x.median||0),1)
 const peaks=sortedTerms(ws.filter(kept),'g').slice(0,40)
 const byDay=a.weekdays.map((x,i)=>bar('周'+'一二三四五六日'[i],x.median||0,m,'#5d78bd',fmt(x.median)+' · '+fmt(x.days)+' 天')).join('')
 const rule=a.method==='mad'?'中位数 ± 3.5 × 1.4826 × MAD':a.method==='iqr'?'四分位距围栏（1.5 倍）':'不足 8 个日期或缺少离散度'
 return stats([['有记录的日期',a.n],['日量中位数',a.median],['绝对偏差中位数',a.mad],['超出范围的日期',a.extreme_count]])+
 section('日量分布',note('只使用有记录的日期。缺失日期不补零。日期按生成报告时的本机时区归属。')+
 duo('<h3>各星期的日量中位数 · 观察天数</h3>'+byDay,
 '<h3>偏离日量中位数最多的日期</h3>'+note(rule+(a.high==null?'。':`，范围 ${fmt(a.low)} 至 ${fmt(a.high)}。`))+
 (a.extremes.length?a.extremes.map(x=>bar(x.day,x.n,Math.max(...a.extremes.map(x=>x.n)),x.n>a.high?'#b87940':'#6685c7')).join(''):note('没有可列出的日期。'))))+
 section('相隔固定天数的日量相关性',note('对两天都存在记录的日期对计算 log(1 + 日量) 的 Pearson 相关系数。少于 10 对或序列为常数时留空。')+
 table(['相隔天数','成对日期','相关系数'],a.lags.map(x=>[x.lag+' 天',fmt(x.pairs),x.r==null?'—':x.r.toFixed(3)])))+
 section('词串的相对高峰',note('按自然周比较含词比例和其余周的比例，展示每个词 G² 最大的一周。至少 3 个有记录的周，目标周至少 3 天、30 条、命中 4 条，其余周至少 60 条。仅描述现有波动，无显著性或预测含义。')+
 table(['词串','周一日期','周内命中','周内占比','其余周占比','G²'],peaks.map(x=>{const b=x.burst;return [term(x.word),b.from,fmt(b.hits)+' / '+fmt(b.total),ratio(b.hits,b.total),ratio(b.other,b.outside),fmt(b.g)]})))
}
function echoLab(){
 const a=r.echo,b=a.near
 return stats([['纳入的'+record,a.n],['不同文本',a.unique],['重复部分',a.repeats],['重复占比',pc(a.rate)]])+
 section('文本长度与重复',note('按整条文本规范化后比较。同一文本最先出现的一条保留，其余计入重复。清洗可能让原本不同的记录变成相同文本。')+
 duo(a.bins.map(x=>bar(x.label+' 字',x.repeats,x.n,'#5577bd',pc(x.rate))).join(''),
 table(['长度','原生条数','不同文本','重复部分'],a.bins.map(x=>[esc(x.label),fmt(x.n),fmt(x.unique),fmt(x.repeats)])))+
 df('至少出现两次的不同文本',fmt(a.repeated))+df('跨日期重复',fmt(a.cross_days))+df('跨'+unit+'重复',fmt(a.cross_rooms)))+
 section('长文本相似度',stats([['至少 20 字的不同文本',b.eligible],['参与比对',b.selected],['相似文本对',b.count],['涉及的不同文本',b.matched]])+
 note(`从去重文本中按稳定哈希最多取 ${fmt(b.limit)} 种，每种最多取前 ${b.chars} 字。按连续四字片段的 Jaccard 相似度筛选，阈值 ${pc(b.threshold)}。有 ${fmt(b.truncated)} 种发生截断。`)+
 df('实际比较 / 所有可能配对',fmt(b.compared)+' / '+fmt(b.possible))+
 note('超过 160 种时使用候选索引，未比较的配对中也可能有相似文本。以上统计不能证明复制或引用关系。'))
}
function turnLab(){
 const a=r.turns,part=a.gaps[lab.selected]||a.gaps[0]
 const bins=['不足 10 秒','10 秒至 1 分','1 至 5 分','5 至 30 分','30 分至 24 小时','至少 24 小时']
 return stats([['候选相邻对',a.candidates],['过滤造成的断点',a.blocked],['同秒顺序不确定',a.tied],['有效相邻对',a.valid]])+
 note(`在同一会话内，先排除断点位置不明的 ${fmt(a.unplaced)} 对，再排除同秒端点和中间存在过滤记录的相邻对。有效率 ${ratio(a.valid,a.candidates)}。间隔不表示谁在回复谁。`)+
 `<div class="labsection"><div class="labhead"><h2>两条消息之间隔了多久？</h2><div class="labtools">${selectLab('gap-kind','方向',Object.fromEntries(a.gaps.map((x,i)=>[i,x.label])),lab.selected)}</div></div>`+
 duo(bins.map((k,i)=>bar(k,part.bins[i],part.n,'#5675bf',ratio(part.bins[i],part.n))).join(''),
 table(['先后方向','相邻对','中位秒数','P90 秒'],a.gaps.map((x,i)=>[`<button data-gap="${i}" class="${i===lab.selected?'focused':''}">${esc(x.label)}</button>`,fmt(x.n),fmt(x.p50),fmt(x.p90)])))+
 note('收表示他人发出，发表示本人发出。区间含左端、不含右端。切换方向可查看各自的分布。')+
 '</div>'+section('统计分母',table(['指标','命中','分母','占比','纳入条件'],r.tags.map(x=>[esc(x.label),fmt(x.hits),fmt(x.total),ratio(x.hits,x.total),esc(x.rule)])))
}
function codeLab(){
 const a=r.code,q=a.questions
 return stats([['纳入输入',a.n],['覆盖会话',a.rooms],['原始格式含问号',q.before],['清洗后含问号',q.after]])+
 note('问号、重试等共同指标在各来源与合计中统一使用清洗后的文本。技术格式另在保留输入的原始结构上匹配，出现命令写法不能证明执行过。')+
 duo(section('输入结构',table(['形式','标记','输入数','占比','会话数'],a.signals.map(x=>[esc(x.kind),esc(x.label),fmt(x.n),ratio(x.n,a.n),fmt(x.rooms)]))),
 section('同一条输入中同时出现',table(['组合','输入数','会话数'],a.pairs.slice(0,30).map(x=>[esc(x.a)+' ＋ '+esc(x.b),fmt(x.n),fmt(x.rooms)]))))
}


function quantiles(obj){
 return table(['统计单位','P10','P25','中位数','P75','P90'],E(obj).map(([label,q])=>[label,...['p10','p25','p50','p75','p90'].map(k=>fmt(q[k]))]))
}
function voiceLab(){
 const a=r.voice, top=a.by_recording[0]
 const share=top?ratio(top.seconds,a.rate_seconds):'—'
 return stats([['总体汉字 / 分钟',a.rate],['符合计速条件的发言',a.rate_turns],['计速录音',a.rate_recordings],['去掉最长贡献录音后',top?.without]])+
 section('同一个平均值，来自哪些录音？',note(`最长贡献录音占计速时长的 ${share}。每条横线按这份录音对总计速时长的贡献绘制，右侧可核对移除后按剩余汉字和秒数重新计算的结果。`)+
 duo('<h3>计速时长占比 · 前 10 份</h3>'+a.by_recording.slice(0,10).map(x=>bar(esc(x.key),x.seconds,a.rate_seconds,'#198479',ratio(x.seconds,a.rate_seconds))).join(''),
 '<h3>字速的变化 · 汉字 / 分钟</h3>'+table(['录音','计入秒数','本份字速','去掉后'],a.by_recording.slice(0,10).map(x=>[esc(x.key),fmt(x.seconds),fmt(x.rate),fmt(x.without)])))+
 note('仅限定稿、本人已确认、无重叠的 2 至 20 秒纯汉字发言。总体字速按合计汉字数除以合计分钟计算。少于 10 条或 2 份录音时总体字速留空。'))+
 section('发言与间隔',stats([['确认本人发言',a.confirmed],['重叠排除',a.overlap],['保留发言',a.turns],['相邻间隔',a.gaps]])+
 quantiles({'发言时长 · 秒':a.duration,'相邻间隔 · 秒':a.gap,'字速 · 汉字 / 分钟':a.rates})+
 note(`同份录音里本人连续两次发言之间，间隔不超过 1 秒的有 ${fmt(a.within_1s)} 对，大于 3 秒的有 ${fmt(a.over_3s)} 对。只看相邻且中间没有其他发言的转写记录，不能据此判断音频是否静音。`)+
 df('本人发言时长 / 有本人发言的录音转写跨度',fmt(a.seconds)+' / '+fmt(a.span_seconds)+' 秒 · '+pc(a.density))+
 note('跨度按各份录音最早到最晚可见发言计算。发言时长保留无重叠记录，词表另有文本清洗条件，计速另有限时与文字条件。'))
}
function visualLab(){
 const a=r.visual
 if(!a?.n)return mediaOverview()
 const m=K(a.months).sort(),months=[]
 const ordinal=k=>+k.slice(0,4)*12+(+k.slice(-2))-1
 const span=ordinal(m.at(-1))-ordinal(m[0])+1
 if(span<=300){
   for(let d=ordinal(m[0]);d<=ordinal(m.at(-1));d++)months.push(Math.floor(d/12)+'-'+String(1+d%12).padStart(2,'0'))
 }else months.push(...m)
 return stats([['有拍摄时间',a.n],['有拍摄的日期',a.days],['单日最高',a.peak],['连续有拍摄的最长天数',a.longest_run]])+
 section('按月拍摄数量',note(`${fmt(r.n)} 份可见原件中，${fmt(r.n-a.n)} 份缺少可用拍摄时间。${span<=300?'斜纹表示没有观测到记录。':'仅显示有记录的月份。'}`)+timeline(months.map(k=>({k,v:a.months[k]??null,label:k+'　'+(a.months[k]?fmt(a.months[k])+' 份':'无可用记录')}))))+
 section('拍摄集中度',duo(
 bar('数量最多的 1 天',a.top_1,1,'#5474b9',pc(a.top_1))+bar('数量最多的 10 天',a.top_10,1,'#5474b9',pc(a.top_10))+bar('有记录日期占比',a.coverage,1,'#198479',pc(a.coverage)),
 df('首末日期跨度',fmt(a.span_days)+' 天')+df('等效拍摄天数',fmt(a.effective_days))+df('相邻拍摄日期相隔 1 天',fmt(a.consecutive)+' / '+fmt(a.gaps)))+
 note('前两项以有拍摄时间的原件为分母。日期占比以首末日期间的日历天数为分母。等效拍摄天数为每日占比平方和的倒数。')+
 quantiles({'每日拍摄 · 份':a.day_counts,'相邻拍摄日期 · 天':a.gap}))
}
function docLab(a){
 if(!a)return note('本来源仅统计原件数量。')
 const near=a.near
 const list=a.blind.slice(0,14), max=list[0]?.blind||1
 const candidates=a.tfidf.filter(x=>x.terms.length)
 return stats([['可读正文',a.bodies],['同时有标题和正文',a.titled],['处理字符',a.chars],['达到截断上限',a.truncated]])+
 section('只看标题会漏掉哪些词？',note('按正文含词、标题未命中的篇数排序。仅比较标题与正文都可用的文档，横线以此列最大篇数为基准。汉字取连续两字，英文取整词。')+
 duo(list.length?list.map(x=>bar(esc(x.word),x.blind,max,'#5575bd',fmt(x.blind)+' 篇')).join(''):msg,
 table(['词串','两处都有','仅正文','正文总计'],list.map(x=>[esc(x.word),fmt(x.both),fmt(x.blind),fmt(x.df)]))+small('正文总计还包括无可用标题的文档。')))+
 section('逐篇 TF-IDF',note('选择匿名文档，查看相对本来源其他文档较集中的词串。单篇最多取前 32,000 字，去同名首行、敏感行和链接。短片段可能不构成完整词。')+
 (candidates.length?`<div class="labtools">${selectLab('doc-key','文档',Object.fromEntries(candidates.map(x=>[x.doc,x.doc])),candidates[0].doc)}</div><div class="divider"></div><div id="doc-terms">${docTerms(candidates[0])}</div>`:msg)+
 note('分值 = (1 + ln 词次) × (1 + ln ((正文篇数 + 1) / (正文命中篇数 + 1)))。编号仅在这次快照的当前来源内有效。'))+
 section('近重复文档候选',stats([['可比文档',near.eligible],['全部可能配对',near.possible],['实际比对',near.compared],['候选对数',near.count]])+
 note('至少 64 字，比较正文前 4,096 字。取连续五字片段的最小 96 个哈希值，集合 Jaccard 达到 0.80 列为候选。超过 160 篇时用分桶筛选，存在未比对的文档对。模板或共用开头也可能命中，不执行合并。')+
 (near.pairs.length?table(['文档 A','文档 B','片段集合相似度'],near.pairs.map(x=>[esc(x.a),esc(x.b),pc(x.score)])):msg))
}
function docTerms(x){
 if(!x?.terms.length)return msg
 return duo(x.terms.map(t=>bar(esc(t.word),t.score,x.terms[0].score)).join(''),
 table(['词串','篇内词次','TF-IDF'],x.terms.map(t=>[esc(t.word),fmt(t.tf),fmt(t.score)])))
}
let importKey=''
function importLab(){
 const items=E(D.imports||{})
 const n=D.inventory?.archive?.files
 const start=h('按导入来源核对')+note(`可见文件原件 ${fmt(n)} 份。本页只分析能与导入批次或文件夹同步标记匹配的文档，不把入库日期算作个人活动。通讯录和健康记录只计数量。微信独立导入库另列在来源库存。`)
 if(!items.length)return start+note('本次没有符合条件的导入文档。')
 if(!Object.hasOwn(D.imports,importKey))importKey=items[0][0]
 return start+`<div class="labtools">${selectLab('import-key','本次来源',Object.fromEntries(items.map(([k,x])=>[k,k+' · '+fmt(x.n)])),importKey)}</div>`+docLab(D.imports[importKey].mine)
}
function checkLab(){
 const a=D.audit
 return h('统计一致性')+note('在同一份快照内重新核对可相加的计数、不同筛选的分母以及跨模块的共同指标。检查通过只能说明这些等式一致。')+
 (a?table(['检查范围','通过项数'],[...a.groups.map(x=>[esc(x.label),fmt(x.checks)]),['合计',fmt(a.checks)]]):msg)
}
function chooseWord(value){
 const w=r.words[value]
 if(!w)return
 if(!shownTerms().includes(w)){
   const selected=lab.scope
   resetLab()
   lab.scope=selected
   $('#word-search').value=''
   $('#coverage').value=1
   lab.order=$('#order').value='n'
 }
 lab.word=value
 fillMap()
}
document.addEventListener('input',e=>{
 if(e.target.id==='compare-find'){termSearch=e.target.value.trim().toLowerCase();$('#compare-list').innerHTML=stopTable()}
 if(e.target.id==='review-find'){reviewSearch=e.target.value.trim().toLowerCase();$('#review-list').innerHTML=reviewTable()}
 if(e.target.id==='coverage'){lab.minimum=+e.target.value;fillMap()}
 if(e.target.id==='word-search'){lab.search=e.target.value;fillMap()}
})
document.addEventListener('click',e=>{
 const target=e.target.closest('[data-focus],[data-gap],#reset-map')
 if(!target)return
 if(target.id==='reset-map'){resetLab();refresh();return}
 if(target.hasAttribute('data-focus'))chooseWord(target.dataset.focus)
 if(target.hasAttribute('data-gap')){lab.selected=+target.dataset.gap;refresh()}
})
document.addEventListener('change',e=>{
 const value=e.target.value
 switch(e.target.id){
 case 'word-choice':chooseWord(value);break
 case 'compare-select':ruleFilter=value;$('#compare-list').innerHTML=stopTable();break
 case 'review-select':reviewFilter=value;$('#review-list').innerHTML=reviewTable();break
 case 'screen':lab.scope=value;lab.word='';fillMap();break
 case 'order':lab.order=value;lab.word='';fillMap();break
 case 'span':lab.span=value;inspectTerm();break
 case 'local-sort':lab.sortLocal=value;refresh();break
 case 'gap-kind':lab.selected=+value;refresh();break
 case 'import-key':importKey=value;refresh();break
 case 'doc-key':{
   const a=($('#import-key')?D.imports[importKey]?.mine:r.mining)
   $('#doc-terms').innerHTML=docTerms(a.tfidf.find(x=>x.doc===value))
   break
 }
 }
})
function chartRead(e){
 const target=e.target.closest('[data-tip]')
 if(target)target.parentNode.parentNode.querySelector('.graph-note').textContent=target.dataset.tip
}
for(const event of ['focusin','mouseover','click'])document.addEventListener(event,chartRead)


// All statistics in this view are computed from the selected source, including its background.
let ruleFilter='全部', termSearch=''
function wordScore(x){
 const s=x.signal
 return s.state==='结构'?'结构标记':s.state==='不足'?'对照不足':s.state
}
function stopTable(){
 const arr=ws.filter(w=>mainTerm(w)&&w.signal&&(!termSearch||w.word.includes(termSearch))&&
    (ruleFilter==='全部'||(ruleFilter==='旧版隐藏'?w.legacy:w.signal.state===ruleFilter)))
 return table(['词串','命中','不同文本¹','覆盖'+unit,'IDF','分布差异 · bit','同频分位','搭配占比','同频中位','结果'],
 arr.map(x=>{
   const s=x.signal
   return [term(x.word),fmt(x.n),fmt(s.support),x.rooms,fmt(s.idf),fmt(s.support_kl),pc(s.pct),pc(s.share),pc(s.typical),esc(wordScore(x))]
 }))
}
function stopLab(){
 const eligible=ws.filter(x=>x.kind!=='固定字串')
 const filtered=eligible.filter(x=>x.common), sparse=eligible.filter(x=>x.signal.state==='不足')
 const raw=sortedTerms(eligible,'n'), clean=raw.filter(x=>!x.common)
 const legacy=raw.filter(x=>!x.legacy), supported=sortedTerms(eligible.filter(x=>x.signal.state!=='结构').map(x=>({...x,linked:x.signal.linked})),'linked').filter(x=>x.linked)
 const idf=eligible.map(x=>({...x,tfidf:Math.log(1+x.n)*x.signal.idf})).sort((a,b)=>b.tfidf-a.tfidf)
 const lists=[raw,legacy,clean,idf,supported]
 return `<div class="labhead"><h2>哪些高频词能区分不同${unit}？</h2><div class="labtools"><input id="compare-find" type="search" placeholder="查词并核对依据" value="${esc(termSearch)}" aria-label="查词并核对依据">${selectLab('compare-select','结果',{'全部':'全部','背景候选':'背景候选','结构':'结构标记','保留':'保留','不足':'对照不足','旧版隐藏':'旧版隐藏'},ruleFilter)}</div></div>`+
 note('先去重，再比较各'+unit+'的命中分布和本来源的整体分布，再检查不同文本里是否反复出现相同搭配。两个指标都处于同频词的中位数或以下，才标为背景候选。原始记录全部保留。')+
 stats([['非固定候选词',eligible.length],['背景候选',filtered.filter(x=>x.signal.state==='背景候选').length],['结构标记',filtered.filter(x=>x.signal.state==='结构').length],['对照不足',sparse.length]])+
 '<div id="compare-list" class="rule-scroll">'+stopTable()+'</div>'+
 note('¹ 去掉整条重复文本和含超过 60 个候选词的超长记录后，用于搭配统计的不同文本数。点词查看字面形态、分布和搭配。')+
 section('同一份词表，五种方法',note('从同一组非固定词开始。前三列显示命中记录数，其后是对数词频 × IDF 和有稳定搭配的不同文本数。列内分别排序。')+
 table(['原始频次','旧版通用词表','自动筛选','TF-IDF','反复搭配'],raw.slice(0,20).map((_,i)=>lists.map((list,j)=>{
    const x=list[i]
    return x?term(x.word)+'　'+small(fmt(j===3?x.tfidf:j===4?x.linked:x.n)):'—'
 }))))+
 section('判定条件',(r.lexical?.enabled?note('结巴 '+esc(r.lexical.version)+' 对每个中文候选抽查至多 12 处。至少 4 处且 75% 为同类才标为实词、功能词或未对齐的片段。片段可能是词典未收录的新词。'):'')+note('IDF 按覆盖单元数计算。分布差异采用 KL 散度，以每个单元实际贡献的记录量为基线。跨组出现的同一文本由各组平分一票。搭配占比衡量去重后的命中文本中有多少条含至少一个反复共现的词，按文本长度分层估计预期共现数，排除重叠词。')+
 note('参照词的不同文本数须为当前词的 ½ 至 2 倍，最多取最接近的 60 个并保留并列。自身少于 12 条、参照少于 10 个或不足 3 个单元时保留原值。每组只有一条时跳过同频判断。至少 6 条命中且超过一半首处呈字段或文件后缀形态，标为结构。停用只影响默认展示与共现分析，无法证明一个词不重要。'))
}
function signalNote(x){
 const s=x.signal
 if(!s)return ''
 const f=s.forms
 const data=[['独立成条','alone'],['句首','first'],['文件后缀形态','suffix'],['引号字段形态','field'],['其余位置','other']]
 return section('自动筛选 · '+esc(wordScore(x)),note(`在 ${fmt(s.peers)} 个可比较的同频词中，分布差异为 ${fmt(s.support_kl)} bit，分位 ${pc(s.pct)}。有稳定搭配的不同文本 ${fmt(s.linked)} / ${fmt(s.support)}，占 ${pc(s.share)}。同频中位数 ${pc(s.typical)}。`)+
 data.map(([name,k])=>bar(name,f[k]||0,x.n,'#5b78bb')).join('')+
 note('以每条清洗后文本中的首次命中为准。位置与标点只能描述表面写法，不能确定缩写的含义。')+
 (s.partners.length?`<div class="linkrows">${s.partners.map(p=>term(p.word,true)+small(fmt(p.n)+' 条')).join('')}</div>`:''))
}


let reviewFilter='全部',reviewSearch=''
const mainTerm=x=>x.kind!=='固定字串'
const lexicalTerm=x=>!['功能词','片段'].includes(x.nlp?.state)
const kept=x=>x&&mainTerm(x)&&x.review?.label!=='忽略'
const keptPair=p=>kept(r.words[p.a])&&kept(r.words[p.b])
const ranked=x=>r.kept_graph?r.kept_graph.ranks[x.word]:x.rank
const currentGraph=()=>r.kept_graph||r
const byScope=(x,k)=>mainTerm(x)&&(k==='raw'||(k==='review'?kept(x):k==='lexical'?lexicalTerm(x):k==='legacy'?!x.legacy:!x.common))
function screens(){
 const modes=r.review?.checked?{review:'保留词',raw:'全部候选'}:{raw:'全部候选'}
 if(r.lexical?.enabled)modes.lexical='结巴 · 词法'
 return {...modes,auto:'统计筛选',legacy:'旧版词表'}
}
function availableScreen(){
 const modes=screens()
 if(!modes[lab.scope])lab.scope=K(modes)[0]
 return selectLab('screen','词表',modes,lab.scope)
}
function reviewNote(x){
 const m=x.review,l=x.nlp
 return (x.inherited?note('沿用来源总表里的候选词，以下计数只来自当前筛选。'):'')+(m?note('模型复核　'+esc(m.label)+' · '+esc(m.reason)):'')+
 (l?.samples?note(`结巴　${esc(l.state)} · ${l.matches} / ${l.samples} 处完整成词 · 词典 IDF ${fmt(l.idf)}　${E(l.tags).map(([k,v])=>esc(k)+' × '+v).join('　')}`):'')
}
function reviewTable(){
 const allowed=x=>reviewFilter==='全部'||(reviewFilter==='统计未选'?(kept(x)&&x.common):reviewFilter==='模型未选'?(!x.common&&!kept(x)):x.review?.label===reviewFilter)
 const a=sortedTerms(ws.filter(x=>x.review&&x.word.includes(reviewSearch)&&allowed(x)),'n')
 return table(['候选词','命中','模型复核','依据类别','统计筛选','结巴词法','完整成词','后缀或字段','独立成条'],a.map(x=>{
  const l=x.nlp,s=x.signal
  return [term(x.word),fmt(x.n),esc(x.review.label),esc(x.review.reason),wordScore(x),l?.samples?esc(l.state):'—',l?.samples?l.matches+' / '+l.samples:'—',pc(s.syntax/x.n),pc((s.forms.alone||0)/x.n)]
 }))
}

function ignoredByReason(words){
 const groups=new Map()
 for (const w of words){
   if(w.review?.label!=='忽略')continue
   const reason=w.review.reason
   if(!groups.has(reason))groups.set(reason,[])
   groups.get(reason).push(w)
 }
 const rows=[...groups].sort((a,b)=>b[1].length-a[1].length)
 if(!rows.length)return note('这个范围没有忽略的候选词。')
 return `<section class="labsection" id="ignore-groups">${h('忽略了哪些词')}${note('按原因分组，每组按命中记录数排序。展开可以核对全部词项。')}${rows.map(([k,ws])=>
   `<details><summary><strong>${esc(k)}　${fmt(ws.length)}</strong><span>${ws.slice(0,6).map(x=>esc(x.word)).join('、')}</span></summary><div class="wordchips">${ws.map(w=>term(w.word,true)).join('')}</div></details>`
 ).join('')}</section>`
}
function promptText(){
 const p=D.review_policy
 if(!p||p.id!==r.review?.prompt)return ''
 return `<details class="prompt-details"><summary>查看本次完整提示词</summary><pre>${esc(p.system)}</pre>${note('用户消息只包含资料类型及逐行的候选词和统计提示。原始句子、日期和会话标识均不发送。')}</details>`
}
function reviewLab(){
 const q=r.review, a=sortedTerms(ws.filter(x=>x.review),'n'),top=a.filter(kept)
 const removed=a.filter(x=>!x.common&&!kept(x))
 const added=top.filter(x=>x.common)
 const group=(text,rows)=>`<div class="mining"><h2>${text}　${rows.length}</h2><div class="wordchips">${rows.slice(0,12).map(x=>term(x.word,true)).join('')||'—'}</div></div>`
 const opts={'全部':'全部','保留':'保留','忽略':'忽略','统计未选':'统计排除后保留','模型未选':'统计展示后忽略'}
 return `<div class="labhead"><div><h2>哪些词能指向具体的人、事或主题？</h2><p>${esc(q.engine)}　·　已复核 ${fmt(q.checked)} / ${fmt(q.selected)} 个候选词</p></div></div>`+
 stats([['保留',q.counts['保留']||0],['忽略',q.counts['忽略']||0],['保留占比',ratio(q.counts['保留']||0,q.checked)],['忽略占比',ratio(q.counts['忽略']||0,q.checked)]])+
 note('保留具体对象、活动和术语。泛称、通用动作、语气和评价不单独入选。可能的名称与缩写仍保留。')+
 promptText()+ignoredByReason(a)+
 duo(group('统计排除后保留',added),group('统计展示后忽略',removed))+
 `<div class="labhead"><h2>逐词对照</h2><div class="labtools"><input id="review-find" type="search" placeholder="查词" aria-label="查找模型复核词" value="${esc(reviewSearch)}">${selectLab('review-select','结果',opts,reviewFilter)}</div></div><div class="rule-scroll" id="review-list">${reviewTable()}</div>`+
 note((r.kind==='im'?'即时通信的相同词只提交一次。各聊天筛选沿用相同的词义判断，在当前范围核对格式证据。':'')+'词性由分词器提供，专名标签按普通名词处理，避免将词性误判当成身份依据。各范围重新计数。')+
 section('相同候选词的前 20 名',compareTops(a))+
 section('保留词的同条共现',pairTable(r.pairs.filter(p=>kept(r.words[p.a])&&kept(r.words[p.b])).slice(0,20))+
  note('只统计两端均保留的词对。沿用原生记录的共现数，显示前 20 对。'))+
 sourceComparison()
}
function compareTops(a){
 const modes=['raw',...(r.lexical?.enabled?['lexical']:[]),'auto','review']
 const m=screens(),lists=modes.map(k=>a.filter(x=>byScope(x,k)))
 return table(modes.map(k=>m[k]),a.slice(0,20).map((_,i)=>lists.map(list=>list[i]?term(list[i].word)+'　'+small(fmt(list[i].n)):'—')))
}


function wordSources(w){
 const rows=E(D.samples).filter(([name,s])=>Object.hasOwn(s.words,w))
 if(!rows.length)return ''
 return section('同一词串在各来源的表现',
  table(['来源','命中','占比','统计筛选','复核'],rows.map(([name,s])=>{
   const x=s.words[w]
   return [esc(name),fmt(x.n),ratio(x.n,s.rows),x.signal?wordScore(x):'—',esc(x.review?.label??'—')]
  }))+note('按来源分别计算，只列出词表中有这个词的来源。缺席可能是未达到入表门槛。'))
}
function sourceComparison(){
 const rows=E(D.samples).filter(([,s])=>s.words&&V(s.words).some(mainTerm))
 return section('各来源的筛选差异',note('每行独立计算，分母为该来源的自动候选词数。结巴只检查中文，词典未收录的词也可能是有用的新词。点击来源可继续查看该词表。')+
 table(['来源','候选','统计展示','结巴功能词','保留','忽略','未复核'],rows.map(([name,s])=>{
   const a=V(s.words).filter(x=>['自动词串','英文整词'].includes(x.kind)),m=s.review?.counts
   const idx=scopes.findIndex(pair=>pair[0]===name&&pair[1]===s)
   return [idx>=0?`<button data-source="${idx}">${esc(name)}</button>`:esc(name),fmt(a.length),fmt(a.filter(w=>!w.common).length),
    s.lexical?.enabled?a.filter(x=>x.nlp?.state==='功能词').length:'—',...['保留','忽略'].map(k=>m?fmt(m[k]||0):'—'),fmt(a.length-(s.review?.checked||0))]
 })))
}
