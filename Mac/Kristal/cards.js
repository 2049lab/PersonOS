'use strict';
// Only data cross the native boundary. The renderer and math engine ship with the app.
function knowledgeReader(json, ui = {}) {
 const cards = JSON.parse(json).map(c => ({
    method: '', application: '', kind: '知识', cardType: 'concept', reviewGroup: '其他',
    aliases: [], chartLessons: [], originalTitle: c.title, ...c, ...c.view
 }));
 const $=s=>document.querySelector(s), byId=new Map(cards.map(c=>[c.id,c]));
 const article=$('article'), main=$('main'), expand=$('#expand');
const norm=s=>String(s||'').normalize('NFKC').toLowerCase().replace(/[\s_\-—–\/·]/g,'');
const esc=s=>String(s??'').replace(/[&<>"']/g, ch=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[ch]);
const markdown = knowledgeMarkdown();
const arrow='<svg class="ic" viewBox="0 0 24 24"><path d="m9 6 6 6-6 6"/></svg>';
let timer;
function notice(msg){
 clearTimeout(timer);
 $('#notice').hidden=false;
 $('#notice').textContent=msg;
 timer=setTimeout(()=>$('#notice').hidden=true,2600);
}

const index=new Map(cards.map(c=>[c,{
 exact:[c.title,c.originalTitle].map(norm),
 base:norm(c.title.replace(/(策略|因子)$/,'')),
 lessons:c.chartLessons.map(x=>norm(x.name)),
 short:[c.term,c.signals,...c.aliases,c.content.split('\n\n',2).join(' ')].join(' '),
 aliases:[...c.aliases,...(c.variants||[]).map(t=>t.title)].map(norm),
 impl:(c.implementations||[]).map(f=>norm(f.name)),
 info:norm([c.reviewGroup,knowledgeTopic(c.reviewGroup,ui),c.kind,c.term,c.heading,c.aliases,...(c.variants||[]).map(v=>v.title),c.signals].join(' ')),
 text:norm(c.content)
}]));

function rank(c,q,word){
 const v=index.get(c),s=v.exact[0];
 if(v.exact.includes(q)||v.base===q)return 0;
 if(c.lookupNote&&c.aliases.some(alias=>norm(alias)===q))return .1;
 if(v.lessons.includes(q))return .25;
 if(v.impl.includes(q))return 1;
 if(v.aliases.includes(q))return 2;
 if(s.startsWith(q))return 3;
 if(!word&&v.exact.some(x=>x.includes(q)))return 4;
 if(v.impl.some(x=>x.includes(q))&&q.length>2)return 5;
 if(word)return word.test(v.short)?6:20;
 if(v.info.includes(q))return 6;
 if(v.text.includes(q))return 7;
 return 20
}
function lookup(value){
 const q=norm(value);
 if(!q) return [];
 const keys=new Set([q,...value.trim().split(/\s+/).map(norm).filter(Boolean)]);
 const tokens=[...keys].map(key=>[key,/^[a-z]{1,3}$/.test(key)?new RegExp('(?:^|[^a-z])'+key+'(?:[^a-z]|$)','i'):null]);
 const found=[];
 for(const c of cards){
  let score=rank(c,...tokens[0]);
  if(tokens.length>1&&score>0){
   let parts=0;
   for(let i=1;i<tokens.length&&parts<score;i++)parts=Math.max(parts,rank(c,...tokens[i]));
   score=Math.min(score,parts);
  }
  if(score<10)found.push([c,score]);
 }
 return found.sort((a,b)=>a[1]-b[1]).map(([c])=>c);
}

function heading(c,root){
 const title=document.createElement('h1');
 title.textContent=c.title;
 const term=c.term||'';
 const parts=term.match(/^(.+?)（(.+)）$/);
 const first=root.querySelector('.lead')?.firstChild;
 // Only lift a known alias out of a plain-text opening. Never rewrite arbitrary Markdown.
 const intro=parts&&first?.nodeType===Node.TEXT_NODE&&first.data.startsWith(term);
 if(intro)first.replaceData(0,term.length,parts[1]);
 const block=document.createDocumentFragment();
 block.append(title);
 if(parts&&(intro||!c.content.startsWith(term))){
  const alias=document.createElement('div');
  alias.className='en';
  alias.textContent=parts[2].replaceAll('，',' · ');
  block.append(alias);
 }
 return block;
}
function diagrams22(fig){
 const blue='#3d5fc1',green='#078579',red='#c55054',grey='#707990',ink='#232c51',grid='#e4e9f3';
 const tx=(x,y,s,c=grey,z=12,b=500)=>'<text x="'+x+'" y="'+y+'" text-anchor="middle" font-size="'+z+'" font-weight="'+b+'" fill="'+c+'">'+esc(s)+'</text>';
 const path=(x,y,u,v,c=grid,w=1,d='')=>'<path d="M'+x+' '+y+'L'+u+' '+v+'" stroke="'+c+'" stroke-width="'+w+'" stroke-linecap="round" stroke-dasharray="'+d+'" fill="none"/>';
 const rect=(x,y,w,h,c)=>'<rect x="'+x+'" y="'+y+'" width="'+w+'" height="'+h+'" rx="3" fill="'+c+'"/>';
 let s='',h=216;
 if(fig.special==='pnf'){
  for(let p=102;p<=110;p+=2){
   const y=20+(110-p)*18;
   s+=tx(27,y+4,p)+path(53,y,345,y);
   fig.columns.forEach((col,i)=>{
    if(!col.includes(p))return;
    const x=101+98*i;
    s+=rect(x-16,y-16,32,32,i===1?'#fceff1':'#e5f7f4')+tx(x,y+6,i===1?'O':'X',i===1?red:green,17,670);
   })
  }
  for(let i=0;i<3;i++)s+=tx(101+98*i,195,['上涨','回落','反弹'][i],ink);
  h=205;
 }else if(fig.special==='kagi'){
  const y=p=>23+(108-p)*12;
  for(let n of [108,105,102,99,96,95]){
   s+=path(40,y(n),342,y(n),grid,1,'3 3');
   if(n!==95)s+=tx(20,y(n)+4,n);
  }
  const [a,b,c,d]=fig.turns, [u,v]=fig.breaks;
  s+=path(69,y(a),69,y(b),blue,1.8)+path(69,y(b),163,y(b),blue,1.8)+path(163,y(b),163,y(u),blue,1.8)+path(163,y(u),163,y(c),blue,6)+path(163,y(c),257,y(c),blue,6)+path(257,y(c),257,y(v),blue,6)+path(257,y(v),257,y(d),blue,1.8);
  s+=tx(210,13,'肩 · 108',ink)+tx(115,184,'腰 · 96',ink)+tx(300,172,'跌破前腰',ink)+tx(125,100,'转粗',blue)+tx(257,199,'95',blue);
 }else if(fig.special==='recurrence'){
   const [rows,...cols]=fig.sequences;
   h=186;
   for(let j=0;j<2;j++){
    const x=42+j*179;
    s+=tx(x+52,14,j?'顺序改变':'同序重现',ink,13,600);
    for(let i=0;i<3;i++){
     s+=tx(x+i*36+16,39,cols[j][i])+tx(x-14,68+i*36,rows[i]);
     for(let k=0;k<3;k++)s+=rect(x+36*k,48+i*36,32,32,rows[i]===cols[j][k]?blue:'#eff2f9')
    }
   }
   s+=tx(92,177,'DET = 1',blue)+tx(271,177,'DET = 0',blue)
 }else if(fig.special==='rotation'){
  const X=x=>176+9*(x-100),Y=y=>115-9*(y-100);
  h=253;
  for(let [name,x,y,c] of [['改善',37,15,'#e9f2ff'],['领先',178,15,'#e2f6ec'],['落后',37,117,'#fceeee'],['转弱',178,117,'#fcf3df']]){
    s+=rect(x,y,137,98,c)+tx(x+(x===37?24:113),y+(y===15?18:88),name,ink)
  }
  s+=tx(17,29,'110')+tx(17,119,'100')+tx(17,208,'90')+tx(86,230,'90')+tx(176,230,'100')+tx(266,230,'110')+tx(176,248,'横轴为相对水平，纵轴为相对动量',ink);
  fig.series.forEach(([a,b,c],i)=>{
    let x=X(b),y=Y(100*b/a),u=X(c),v=Y(100*c/b),color=i?green:blue;
    s+=path(x,y,u,v,color,2.4)+'<circle cx="'+x+'" cy="'+y+'" r="4" stroke="'+color+'" fill="white" stroke-width="2"/><circle cx="'+u+'" cy="'+v+'" r="5" fill="'+color+'"/>'+tx(u+(i?-17:17),v+4,i?'乙':'甲',color,13,650);
    let r=Math.atan2(v-y,u-x);
    for(let t of [-.53,.53])s+=path(u,v,u-12*Math.cos(r+t),v-12*Math.sin(r+t),color,2);
  });
 }
 return '<figure class="market mini"><div class="chartTitle"><b>'+esc(fig.title)+'</b><span>'+esc(ui.example ?? '合成示例')+'</span></div><svg role="img" aria-label="'+esc(fig.caption)+'" viewBox="0 0 354 '+h+'">'+s+'</svg><figcaption>'+esc(fig.caption)+'</figcaption></figure>';
}
function grid22(c){
 const g=c.grid;
 if(!g)return '';
 return '<figure class="market miniGrid"><div class="chartTitle"><b>'+esc(g.title)+'</b></div><table><thead><tr><th></th>'+g.columns.map(t=>'<th scope="col">'+esc(t)+'</th>').join('')+'</tr></thead><tbody>'+g.rows.map(r=>'<tr><th scope="row">'+esc(r[0])+'</th>'+r.slice(1).map(t=>'<td>'+esc(t)+'</td>').join('')+'</tr>').join('')+'</tbody></table><figcaption>'+esc(g.caption)+'</figcaption></figure>';
}

function paint(c,narrow){
 const fig=c.chart;
 if(!fig)return '';if(fig.special)return diagrams22(fig);
 for(const p of fig.panels)for(const l of p.lines){
  if(!/^#[0-9a-f]{6}$/i.test(l.color))l.color='#345bc2';
  if(!['line','dash','dots','slope','signed','bar'].includes(l.style))l.style='line';
 }
 const width=narrow?354:700,cut=narrow?51:63,fs=narrow?11.8:13.5,dates=fig.dates,N=dates.length,W=width-cut-6,step=W/N;
 const sx=i=>6+(i+.5)*step;
 const svg=(h,body,alt)=>'<svg role="img" aria-label="'+esc(alt)+'" viewBox="0 0 '+width+' '+h+'">'+body+'</svg>';
 const path=(x,y,x2,y2,col,w=1,d='')=>'<path d="M'+x+' '+y+'L'+x2+' '+y2+'" stroke="'+col+'" stroke-width="'+w+'" stroke-dasharray="'+d+'" fill="none"/>';
 const text=(x,y,t,color='#63708b',a='middle',bold=false)=>'<text font-size="'+fs+'" x="'+x+'" y="'+y+'" text-anchor="'+a+'" fill="'+color+'" font-weight="'+(bold?670:480)+'">'+esc(t)+'</text>';
 const box=(x,y,w,h,color)=>'<rect x="'+x+'" y="'+y+'" width="'+w+'" height="'+h+'" fill="'+color+'" rx=".7"/>';
 const green='#078679',red='#ce5361',grid='#e4e8f1',strong='#807aa1';
 let content='<div class="chartTitle"><b>'+esc(fig.title)+'</b><span>'+esc(c.editedBatch||fig.axis&&fig.axis!=='日序' ? ui.teaching ?? '教学示例' : ui.daily ?? '合成日线')+'</span></div>';
 if(fig.ladder){
   const levels=fig.ladder,lines=fig.panels[0].lines,H=narrow?31:34;
   const peak=Math.max(...lines.flatMap(x=>x.values)),mid=width/2,extent=mid-61;
   let b=text(mid,15,(ui.yuan ?? '元'),'#485470','middle',true);
   for(let side=0;side<2;side++){
     const l=lines[side];
     b+=text(side?mid+30:mid-30,15,l.label+' · '+fig.panels[0].unit,l.color,side?'start':'end',true);
     for(let i=0;i<levels.length;i++){
       const y=24+(levels.length-i-1)*H,n=l.values[i],w=extent*n/peak;
       if(!side)b+=text(mid,y+H/2+4,levels[i],'#303454','middle',true);
       b+=box(side?mid+26:mid-26-w,y+5,w,H-10,l.color);
       b+=text(side?mid+30+w:mid-30-w,y+H/2+4,n,'#45516a',side?'start':'end')
     }
   }
   content+=svg(H*levels.length+28,b,fig.title+'。'+fig.caption);
   return '<figure class="market">'+content+'<figcaption>'+esc(fig.caption)+'</figcaption></figure>';
 }
 if(fig.matrix){
   const split=fig.matrixMode==='split',useT=fig.matrixMode==='tpo';
   const rows=fig.matrix,h=narrow?28:31,pad=narrow?36:56,sp=narrow?13:32;
   const x2=split?pad+(width-pad+sp)/2:pad+(width-pad)*.52+sp/2;
   const w1=x2-pad-sp,w2=width-x2,barMax=split?90:100;
   let b=text(pad,16,split?(ui.lotsAD ?? 'A–D · 手数'):(ui.period ?? '时段 · 每格 30 分钟'),'#384056','start',true)+text(x2,16,split?(ui.lotsEH ?? 'E–H · 手数'):(ui.volume ?? '成交量 · 手'),'#384056','start',true);
   let total=v=>v.reduce((p,x)=>p+x,0);
   function bar(x,y,len,n,hot){
     if(n)b+=box(x,y+5,(len-34)*n/barMax,h-10,hot?'#6142bd':'#7493c9');
     b+=text(x+4+(len-34)*n/barMax,y+h*.5+4,n,hot?'#453299':'#465470','start',hot);
   }
   let area=fig.areas[useT?1:0];
   for(let k=0;k<N;k++){
    const n=dates[k],r=rows[k],y=24+h*(N-1-k),hits=r.filter(x=>x>0).length;
    if(!split&&n>=area[0]&&n<=area[1])b+=box(0,y,width,h,'#f0eefc');
    b+=text(pad-8,y+h*.5+4,n,'#485470','end');
    if(split){
     const left=total(r.slice(0,4)),right=total(r.slice(4));
     bar(pad,y,w1,left,left===40);bar(x2,y,w2,right,right===90);
    }else{
     const step=(w1-20)/8;
     r.forEach((v,i)=>{
      const co=pad+i*step;
      b+=box(co,y+4,step-2,h-8,v?useT&&hits===6?'#6142bd':'#cfdfef':'#f4f6fa');
      if(v)b+=text(co+(step-2)/2,y+h*.5+4,'ABCDEFGH'[i],useT&&hits===6?'#ffffff':'#243b69','middle',true)
     });
     b+=text(pad+w1-3,y+h*.5+4,hits,'#453b78','end',true);
     bar(x2,y,w2,total(r),!useT&&total(r)===100)
    }
   }
   b+=text(pad-8,16,(ui.yuan ?? '元'),'#485470','end',true);
   content+=svg(26+h*N,b,fig.title+'。'+fig.caption);
   return '<figure class="market">'+content+'<figcaption>'+esc(fig.caption)+'</figcaption></figure>'
 }
 fig.panels.forEach((p,j)=>{
  const bottom=j===fig.panels.length-1,top=j===0;
  let legend='<div class="key"><strong>'+esc(p.name)+'</strong>'+(p.unit?'<span class="unit">'+esc(p.unit)+'</span>':'');
  for(const l of p.lines)legend+='<span><i class="'+l.style+'" style="--legend:'+l.color+';background:'+l.color+'"></i>'+esc(l.label)+'</span>';
  content+=legend+'</div>';
  const y0=top&&fig.marks.length?28:8,H=(p.candles?(narrow?130:157):fig.panels.length>2?(narrow?68:80):narrow?114:137);
  const y1=y0+H;
  let all=p.lines.flatMap(l=>l.values).filter(Number.isFinite).concat(...(p.candles||[]),p.levels);
  let mn=Math.min(...all),mx=Math.max(...all);
  if(mn===mx){mn-=1;mx+=1}
  function nice(v){
   let t=Math.pow(10,Math.floor(Math.log10(v)));return [1,1.5,2,2.5,3,4,5,6,8,10].find(d=>d*t>=v-1e-12)*t||v;
  }
  const tick=nice((mx-mn)/(H<95?3:4));
  const extra=(mx-mn)*.06;
  let lo=mn-extra,hi=mx+extra;
  let sy=q=>y1-H*(q-lo)/(hi-lo);
  let body='';
  const refs=new Set(p.levels);
  const ticks=[];for(const x of refs)if(ticks.every(z=>Math.abs(sy(z)-sy(x))>fs*1.15))ticks.push(x);
  for(let i=Math.ceil(mn/tick-1e-7);i<=Math.floor(mx/tick+1e-7);i++){
   const v=+((tick*i).toPrecision(6));if(ticks.every(z=>Math.abs(sy(z)-sy(v))>fs*1.44))ticks.push(v)
  }
  function axis(x){
   if(Math.abs(x)>=1e6)return +(x/1e6).toFixed(1)+'M';
   if(Math.abs(x)>=10000)return +(x/1000).toFixed(1)+'k';
   if(x!==0&&Math.abs(x)<.001)return x.toExponential(0);
   return String(+x.toFixed(Math.abs(x)<1?4:2))
  }
  for (const v of ticks){
   const y=sy(v),ref=refs.has(v);
   body+=path(5,y,W+6,y,ref?'#858da6':grid,ref?1.15:.8,ref&&v!==0?'4 3':'');
   body+=text(W+11,y+fs*.34,axis(v),ref?'#384056':'#64728c','start',ref)
  }
  if(fig.cloud){
   const [a,b]=p.lines.map(l=>l.values);
   const shade=(x,y,u,v,m,n,t)=>'<path d="M'+x+' '+y+'L'+u+' '+v+'L'+u+' '+n+'L'+x+' '+m+'Z" fill="'+(t?'#cdeee7':'#f8dadd')+'"/>';
   for(let i=1;i<N;i++){
    let x=sx(i-1),u=sx(i),y=sy(a[i-1]),z=sy(a[i]),m=sy(b[i-1]),n=sy(b[i]);
    const t=y<m;
    if((y-m)*(z-n)<0){
     const f=(m-y)/(z-y-n+m),xp=x+f*(u-x),yp=y+f*(z-y);
     body+=shade(x,y,xp,yp,m,yp,t)+shade(xp,yp,u,z,yp,n,!t)
    }else body+=shade(x,y,u,z,m,n,t)
   }
  }
  fig.marks.forEach((v,i)=>{
   const x=sx(dates.indexOf(v));
   const shift=fig.marks.some(a=>a!==v&&Math.abs(dates.indexOf(a)-dates.indexOf(v))*step<23)?(i?6:-6):0;
   body+=path(x,top?22:y0-2,x,y1+1,strong,1,'3 3');
   if(top)body+='<circle cx="'+(x+shift)+'" cy="11.5" r="10.3" fill="#5946b7"/>'+text(x+shift,15.7,(fig.tags?.[i]||'ABCDEFGHIJ'[i]),'white','middle',true);
  });
  if(p.candles)p.candles.forEach(([o,h,l,cl],i)=>{
   const x=sx(i),col=cl>=o?green:red,w=Math.max(1.8,step*.65);
   body+=(p.bollinger?box(x-w/2,sy(h),w,sy(l)-sy(h),'#5785de'):path(x,sy(h),x,sy(l),col,narrow?.95:1.15))+box(x-w/2,sy(Math.max(o,cl)),w,Math.max(1,Math.abs(sy(o)-sy(cl))),col)
  });
  for(const l of p.lines.filter(l=>['signed','bar','slope'].includes(l.style)))l.values.forEach((v,i)=>{
   if(v==null)return;
   const w=step*.73,y=sy(v),color=l.style==='slope'?(i===0?'#94a5c8':v>=l.values[i-1]?green:red):l.style==='signed'?(v>=0?green:red):l.color;
   body+=box(sx(i)-w/2,Math.min(y,sy(0)),w,Math.max(.55,Math.abs(y-sy(0))),color);
  });
  for(const l of p.lines.filter(l=>!['signed','bar','slope'].includes(l.style))){
   let d='',empty=true;
   l.values.forEach((v,i)=>{
    if(v==null){empty=true;return}
    if(l.style==='dots'){body+='<circle cx="'+sx(i)+'" cy="'+sy(v)+'" r="'+(narrow?1.8:2.6)+'" fill="'+l.color+'"/>';return;}
    d+=(empty?'M':'L')+sx(i).toFixed(2)+' '+sy(v).toFixed(2)+' ';empty=false;
   });
   body+='<path d="'+d+'" stroke="'+l.color+'" fill="none" stroke-width="'+(narrow?1.75:2.3)+'" stroke-linejoin="round" stroke-linecap="round" '+(l.style==='dash'?'stroke-dasharray="5 3"':'')+'/>';
  }
  if(bottom){
   const labelDates=[...fig.marks];
   const candidates=[dates[0],dates[N-1],...(N<=6?dates:[dates[Math.floor((N-1)/2)],dates[Math.floor((N-1)/4)],dates[Math.floor((N-1)*.75)]])];
   for(const v of candidates)if(!labelDates.includes(v)&&labelDates.every(z=>Math.abs(dates.indexOf(z)-dates.indexOf(v))*step>Math.max(32,(String(v).length+String(z).length)*4+7)))labelDates.push(v);
   for(const v of labelDates){const x=sx(dates.indexOf(v));const offset=fig.marks.some(a=>a!==v&&Math.abs(dates.indexOf(a)-dates.indexOf(v))*step<23)?(fig.marks.indexOf(v)>0?6:-6):0;
   body+=text(Math.min(W-1,Math.max(Math.max(13,4*String(v).length),x))+offset,y1+17,v,fig.marks.includes(v)?'#5445a6':'#69718a','middle',fig.marks.includes(v))}
   body+=text(width-2,y1+17,fig.axis && fig.axis !== '日序' ? fig.axis : ui.day ?? '日序','#69718a','end')
  }
  content+=svg(y1+(bottom?24:4),body,p.name+'，'+p.lines.map(l=>l.label).join('、')+'。'+fig.caption)
 });
 return '<figure class="market">'+content+'<figcaption>'+esc(fig.caption)+'</figcaption></figure>';
}


function reference(c){
 const x=c.chartLessons[0];
 let tag=c.needsExternal?'<span>'+esc(ui.requiresData ?? '含数据要求')+'</span>':'';
 if(!x&&!byId.has(c.bridge))return tag;if(!x){const t=byId.get(c.bridge);return '<a href="#'+esc(t.id)+'">'+esc(ui.compare ?? '对照')+' '+esc(t.title)+' →</a>'+tag;}
 return '<a href="'+esc(x.url)+'" target="_blank" rel="noopener noreferrer">'+esc(x.type==='主讲' ? ui.original ?? '原文' : ui.sources ?? '参考资料')+' ↗</a>'+tag;
}

function lesson(c,query,narrow){
 const root=document.createElement('div');
 root.className='prose';
 root.innerHTML=markdown.render(c.content, {figures:c.view?.figures, byId});
 for(const marker of root.querySelectorAll('[data-figure]')){
  const kind=marker.dataset.figure;
  if(!c[kind])continue;
  const holder=marker.parentElement;
  const next=holder.nextElementSibling;
  if(next?.textContent.trim()===c[kind].caption?.trim())next.remove();
  holder.outerHTML=kind==='chart'?'<div class="frame">'+paint(c,narrow)+'</div>':grid22(c);
 }
 formatLesson(root,c.view,norm(query),arrow);
 const content=heading(c,root);
 content.append(root);
 let html='';
 const source=reference(c);
 if(source) html+='<div class="byline">'+source+'</div>';
 const rel=[...new Set([...(c.related||[]),...(c.insight?.relatedTopics||[])])].map(x=>byId.get(x)).filter(Boolean).slice(0,7);
 if(rel.length)html+='<nav><b>'+esc(ui.related ?? '对照阅读')+'</b>'+rel.map(t=>'<a href="#'+esc(t.id)+'">'+esc(t.title)+'</a>').join('')+'</nav>';
 if(html){
  const footer=document.createElement('footer');
  footer.innerHTML=html;
  content.append(footer);
 }
 return content;
}
function fitMath(){
 const lines=[...article.querySelectorAll('.equation')];
 for(const line of lines)line.style.removeProperty('font-size');
 const changes=[];
 for(const line of lines){
  const width=line.clientWidth;
  if(!width)continue;
  const child=line.querySelector('.katex-display > .katex');
  if(!child||child.offsetWidth<=width-4)continue;
  const px=(width-5)/child.offsetWidth*parseFloat(getComputedStyle(line).fontSize);
  changes.push([line,Math.max(12.4,px)]);
 }
 for(const [line,px] of changes)line.style.fontSize=px+'px';
}
return {cards, byId, $, article, main, expand, arrow, notice, lookup, lesson, fitMath, paint, esc, markdown};
}

// Bind only the reader controls declared in cards.html, before rendering any card.
function knowledgeControls(ui, language) {
 document.documentElement.lang = language;
 for (const [marker, attribute] of [['label','aria-label'], ['title','title'], ['placeholder','placeholder'], ['text',null]]) {
  const name = 'data-ui-' + marker;
  for (const element of document.querySelectorAll('[' + name + ']')) {
   const label = ui[element.getAttribute(name)];
   if (typeof label !== 'string') continue;
   if (attribute) element.setAttribute(attribute, label);
   else element.textContent = label;
  }
 }
}

window.showKnowledge = function (json, initialID, ui = {}, language = 'zh-Hans') {
knowledgeControls(ui, language);
const {cards, byId, $, article, main, expand, arrow, notice, lookup, lesson, fitMath, paint} = knowledgeReader(json, ui);
let current=null, narrow=true, sections=[];
const jump=$('#jump'), progress=$('#progress'), crumb=$('#crumb');
$('#chapters').insertAdjacentHTML('beforeend',arrow);
function chapters(){
 sections=[article.querySelector('h1')];
 const options=[new Option(ui.start ?? '从头阅读')];
 let math=false;
 for(const el of article.querySelectorAll('.prose > :is(h2,details,.frame,figure),.equation,footer nav')){
  let name;
  if(el.matches('.equation')){
   if(math||el.closest('details'))continue;
   math=true;
   name=ui.formula ?? '计算公式';
  }else if(el.matches('.frame,figure'))name=el.querySelector('.chartTitle b')?.textContent||(ui.chart ?? '图表');
  else if(el.tagName==='DETAILS')name=el.querySelector('summary').textContent;
  else if(el.tagName==='NAV')name=ui.related ?? '对照阅读';
  else name=el.textContent;
  sections.push(el);
  options.push(new Option(name));
 }
 jump.replaceChildren(...options);
 jump.hidden=sections.length<2;
}
jump.onchange=()=>{
 const target=sections[jump.selectedIndex];
 if(!target)return;
 if(target.tagName==='DETAILS')target.open=true;
 layoutArticle();
 article.scrollTop=target===sections[0]?0:target.offsetTop-14;
 article.focus({preventScroll:true});
 scrollHint();
};
function scrollHint(){
 if(!current)return;
 const total=article.scrollHeight-article.clientHeight;
 const offset=Math.max(0,article.scrollTop);
 let i=0;
 while(i+1<sections.length&&sections[i+1].offsetTop<=offset+20)i++;
 const title=offset>sections[0].offsetHeight?current.title:knowledgeTopic(current.reviewGroup,ui);
 article.classList.toggle('more',offset<total-4);
 article.classList.toggle('scrolled',offset>2);
 progress.style.transform='scaleX('+(total?Math.min(1,offset/total):0)+')';
 if(crumb.textContent!==title)crumb.textContent=title;
 if(jump.selectedIndex!==i)jump.selectedIndex=i;
}
function layoutArticle(){
 if(!current)return;
 const compact=article.clientWidth<=630;
 if(compact!==narrow){
  narrow=compact;
  const frame=article.querySelector('.frame');
  if(frame&&current.chart)frame.innerHTML=paint(current,narrow);
 }
 fitMath();
 scrollHint();
}
article.onscroll=scrollHint;
new ResizeObserver(layoutArticle).observe(article);
document.addEventListener('toggle',e=>{
 if(e.target.tagName==='DETAILS')layoutArticle();
},true);
// Reading changes only the overlay. The canvas and its camera stay mounted.
function setExpanded(on){
 main.classList.toggle('expanded',on);
 expand.title=on?(ui.collapse ?? '收起阅读'):(ui.expand ?? '展开阅读');
 expand.setAttribute('aria-label',expand.title);
}
function go(c,query=''){
 if(!c)return;
 current=c;
 main.hidden=false;
 narrow=!main.classList.contains('expanded')||article.clientWidth<=630;
 article.replaceChildren(lesson(c,query,narrow));
 chapters();
 article.scrollTop=0;
 document.title=c.title+' · '+(ui.cards ?? '知识卡片');
 sky.select(sky.node(c.id));
 article.focus({preventScroll:true});
 layoutArticle();
 if(document.fonts.status==='loading')document.fonts.ready.then(()=>{if(current===c)layoutArticle()});
}
function dismiss(){
 if(main.hidden)return false;
 current=null;
 main.hidden=true;
 setExpanded(false);
 sky.select(null);
 document.title=ui.galaxy ?? '知识星云';
 $('#stars').focus({preventScroll:true});
 return true;
}
const sky=knowledgeSky({cards,ui,lookup,read:go,dismiss,occupied:()=>!main.hidden});
window.findKnowledge=()=>{dismiss();sky.focus()};
$('#backSky').onclick=dismiss;
expand.onclick=()=>{
 // The chart and text reflow by different amounts. Preserve a visible block, not a percentage.
 const y=article.scrollTop;
 let anchor=sections[0];
 if(y>0){
  const blocks=article.querySelectorAll('.prose > *, .inner > *, .equation, footer');
  for(const block of blocks){
   if(!block.offsetHeight)continue;
   if(block.offsetTop>y+80)break;
   if(block.offsetTop+block.offsetHeight>=y)anchor=block;
  }
 }
 const offset=anchor.offsetTop-y;
 const within=Math.max(0,-offset)/Math.max(1,anchor.offsetHeight);
 setExpanded(!main.classList.contains('expanded'));
 layoutArticle();
 sky.place();
 article.scrollTop=y===0?0:anchor.offsetTop+within*anchor.offsetHeight-Math.max(0,offset);
 scrollHint();
};
new ResizeObserver(()=>sky.place()).observe(main);
document.addEventListener('click',e=>{
 const link=e.target.closest('a[href^="#"]');
 if(link){e.preventDefault();go(byId.get(link.getAttribute('href').slice(1)))}
});
document.addEventListener('keydown',e=>{
 if(e.isComposing||e.metaKey||e.ctrlKey||e.altKey)return;
 if(e.key==='Escape'&&dismiss()){e.preventDefault();return}
 if(e.key==='/'&&e.target.tagName!=='INPUT'){e.preventDefault();window.findKnowledge();return}
 if(main.hidden)sky.key(e);
});
window.openKnowledge=id=>{
 if(byId.has(id))go(byId.get(id));
 else notice(ui.missing ?? '这张卡片已不在当前集合中');
};
sky.show();
if(initialID)window.openKnowledge(initialID);
};
