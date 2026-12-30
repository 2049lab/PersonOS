'use strict';
const host=document.getElementById('personos-flow');
const $=c=>host.querySelector(c);
const assets={"pos": "images/pos.svg", "mark": "images/mark.svg", "codex": "images/codex.png", "claude": "images/claude.svg", "dsh": "images/dsh.png", "hermes": "images/hermes.png", "openclaw": "images/openclaw.png", "chatgpt": "images/chatgpt.png", "notion": "images/notion.png", "gmail": "images/gmail.png", "googlephotos": "images/googlephotos.png", "googlecalendar": "images/googlecalendar.png", "googledrive": "images/googledrive.png", "github": "images/github.png", "dropbox": "images/dropbox.png", "dia": "images/dia.png", "chrome": "images/chrome.png", "calendar": "images/calendar.png", "linear":"images/linear.png", "trello":"images/trello.png"};
const step = Object.freeze({search:3, vault:4, devices:5, model:6, browser:7, agents:8, apps:9});
const labels = {codex:'Codex',claude:'Claude Code',dsh:'DeepSeek',hermes:'Hermes',openclaw:'OpenClaw',
  notion:'Notion',googledrive:'Google Drive',gmail:'Gmail',github:'GitHub',chrome:'Chrome',dia:'Dia',
  calendar:'Apple Calendar',googlecalendar:'Google Calendar',dropbox:'Dropbox',googlephotos:'Google Photos',linear:'Linear',trello:'Trello'};
const allApps = ['calendar','notion','googledrive','gmail','github','googlecalendar','dropbox','googlephotos','linear','trello'];
const state = {step:0,en:false,browser:0,part:0,device:0,model:2,selected:[]};
const byName=k=>!state.en && ({calendar:'Apple 日历',googlecalendar:'Google 日历',googlephotos:'Google 相册'})[k] || labels[k] || k;
const t=(zh,en)=>state.en?en:zh;
const g={next:'M4 12h15m-6-6 6 6-6 6',prev:'M20 12H5m6 6-6-6 6-6',close:'m6 6 12 12M6 18 18 6',globe:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M3 12h18M12 3c-5 4-5 14 0 18 5-4 5-14 0-18',mac:'M4 5h16v12H4zM2 19h20',server:'M3 4h18v13H3zM8 21h8m-4-4v4',link:'M10 13a4 4 0 0 0 6 .4l3.4-3.5a4.2 4.2 0 0 0-6-6L11.5 6M14 11a4 4 0 0 0-6-.4L4.6 14a4.2 4.2 0 0 0 6 6l1.9-1.9',swap:'M3 8h17l-4-4m5 12H4l4 4',yes:'m4 12 5 5L20 6',key:'M14 14a6 6 0 1 0-4-4l-7 7v4h4v-3h3v-2zM17 7h.2',bookmark:'M5 3h14v18l-7-4-7 4z',return:'M20 7V5m0 0-6 1m6-1A9 9 0 1 0 21 14',spark:'m11 3 2.8 7L21 13l-7.2 3-2.8 6-2.8-6L2 13l6.2-3z',eye:'M2 12Q12 -3 22 12Q12 27 2 12M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0'};
const icon=n=>'<svg aria-hidden="true" class="glyph" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.86" stroke-linecap="round" stroke-linejoin="round"><path d="'+g[n]+'"/></svg>';
const btn=(act,content,name,cls='',extra='')=>'<button type="button" data-act="'+act+'" class="cursor-interaction '+cls+'" aria-label="'+name+'" title="'+name+'" '+extra+'>'+content+'</button>';
function tile(key,w){
 if (!Object.hasOwn(assets,key)) return '<span class="orb" style="--w:'+w+'cqw">'+icon('app')+'</span>';
 const own=['chrome','dia','calendar'].includes(key)?' own':'';
 return '<div class="orb '+key+own+'" style="--w:'+w+'cqw"><img draggable="false" alt="" src="'+assets[key]+'"></div>';
}
function path(d,i,rev=false){return '<path d="'+d+'" class="wire" opacity=".84"/><path d="'+d+'" class="pulse" stroke="#fff" stroke-width="3.15" fill="none" pathLength="220" style="animation-delay:-'+(i*.72)+'s;animation-direction:'+(rev?'reverse':'normal')+'"/>'}
const svg=(content,box='0 0 800 330')=>'<svg class="traces" aria-hidden="true" preserveAspectRatio="none" viewBox="'+box+'">'+content+'</svg>';
function orbit(){
 const icons=[['notion',88,135,10.5,12],['gmail',164,250,7.6,-9],['claude',211,61,8.35,-10],['googledrive',282,299,6.2,9],['dropbox',543,52,8.25,14],['codex',669,125,10.8,11],['googlecalendar',554,276,6.6,7],['googlephotos',722,244,8.95,-11]];
 return '<div class="sky">'+svg(icons.map(([,x,y],i)=>path('M'+x+' '+y+'C'+(x+(400-x)*.75)+' '+y+' '+(x+(400-x)*.33)+' 165 400 165',i)).join(''))+
 icons.map(([k,x,y,w,a],i)=>'<div class="node" style="left:'+x/8+'%;top:'+y/3.3+'%;--r:'+a+'deg;--wait:'+(.12+i*.045)+'s;--float:-'+i*.72+'s">'+tile(k,w)+'</div>').join('')+
 '<div class="node" style="left:50%;top:50%">'+tile('pos',16.65)+'</div></div>';
}
function ridges(){
 const curves=[
 'M0 222 C55 221 80 188 123 195S186 116 242 124S323 166 363 129S422 89 465 122S526 165 593 115S653 134 708 146S760 178 800 143',
 'M0 238 C74 233 90 206 153 201S220 164 254 153S331 220 385 174S439 120 497 152S546 151 597 160S690 108 713 139S758 166 800 167',
 'M0 230 C57 228 132 152 175 167S211 213 270 193S322 119 363 146S406 194 466 193S537 93 580 125S606 169 680 169S758 201 800 173',
 'M0 250 C71 234 95 202 126 205S201 234 258 220S306 178 372 194S441 240 503 195S565 186 604 194S678 155 719 184S767 203 800 211'];
 const colors=[['#bcb8ed','#8d97ed'],['#859be7','#9186ed'],['#ffa485','#bf8dd7'],['#ff804e','#ffb993']];
 const defs=colors.map(([a,b],i)=>'<linearGradient id="poB'+i+'" x1="0" y1="0" x2="1" y2=".42"><stop stop-color="'+a+'"/><stop offset="1" stop-color="'+b+'"/></linearGradient>').join('');
 let content='<defs>'+defs+'<linearGradient id="poFade" x1="0" y1="0" x2="0" y2="1"><stop stop-color="white"/><stop offset=".64" stop-color="white" stop-opacity=".8"/><stop offset="1" stop-color="white" stop-opacity="0"/></linearGradient><mask id="poBlur"><rect width="800" height="286" fill="url(#poFade)"/></mask></defs>';
 content+='<g mask="url(#poBlur)">';
 curves.forEach((d,i)=>{
 content+='<g class="ridge" style="animation-delay:'+i*.088+'s"><path d="'+d+'V295H0Z" fill="url(#poB'+i+')" opacity="'+(.48+i*.105)+'"/>';
 for(let j=1;j<19;j++)content+='<path d="'+d+'" transform="translate(0 '+j*4.3+')" stroke="#fff" stroke-width=".65" fill="none" opacity="'+(.65-j*.025)+'"/>';
 content+='</g>'});
 content+='</g>';
 for(let i=0;i<112;i++){
 const x=78+i*5.84;
 const v=1.6+Math.sin(i*.29)+.8*Math.cos(i*.08);
 for(let j=0;j<3;j++)content+='<rect x="'+x.toFixed(2)+'" y="'+(254+j*6)+'" rx="1.15" width="4.65" height="4.65" fill="'+(i>62?'#ed824e':'#7466c4')+'" opacity="'+(.07+Math.abs(Math.sin(i*13+j))*v*.145).toFixed(2)+'"/>';
 }
 return svg(content);
}
function makeChip(){
 let wires='';
 for(let s of [-1,1])for(let j=-3;j<=3;j++){
 let r=400+s*71,e=400+s*(j===0?275:229-Math.abs(j)*15),end=142+j*38,y=142+15*j;
 const d='M'+r+' '+y+'h'+s*31+' L'+(400+s*(102+23*Math.abs(j)))+' '+end+'H'+e;
 wires+='<path d="'+d+'" fill="none" stroke="#fff" stroke-width="2" opacity=".95"/><path d="'+d+'" fill="none" stroke="'+(s===1?'#9990dd':'#fa9161')+'" stroke-width="2" pathLength="220" class="pulse" style="animation-delay:-'+Math.abs(4+j)*.49+'s"/><circle cx="'+e+'" cy="'+end+'" r="3.4" fill="white"/>';
 }
 return svg(wires)+'<div class="chip"><div class="die">'+(state.model===0?'<img src="'+assets.chatgpt+'" alt="">':state.model===1?icon('key'):icon('clock'))+'</div></div>';
}
Object.assign(g,{
 magnify:'M18 10a8 8 0 1 1-16 0 8 8 0 0 1 16 0M16 16l6 6',
 doc:'M5 3h9l5 5v13H5zM14 3v5h5M8 12h8m-8 4h5',
 pad:'M14 5H4v15h15v-9M21 5l-3-3L9 11l-.5 3.5L12 14z',
 check:'M4 12l5 5L20 6',
 side:'m9 5 7 7-7 7',
 people:'M15 20v-1a6 6 0 0 0-12 0v1M12 7a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0M16 4a3.5 3.5 0 0 1 0 7M17 14c3 1 4 3 4 6',
 tree:'M14 5a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0M7 18a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0M22 18a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0M11.5 7.5v4h-7v4m7-4h8v4',
 flag:'M5 21V4c6-5 9 4 15 0v10c-6 4-9-5-15 0',
 goal:'M21 12a9 9 0 1 0-9 9 9 9 0 0 0 9-9M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0M12 12h.1',
 clock:'M21 12a9 9 0 1 0-18 0 9 9 0 0 0 18 0M12 6v6l4 2',
 keep:'M6 10h12a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2ZM8 10V7a4 4 0 1 1 8 0v3M12 14v3',
 filter:'M3 5h18M6 12h12M9 19h6',arrow:'M5 19 19 5M7 5h12v12',
 app:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z'
});
const brand=()=>'<img draggable="false" src="'+assets.mark+'" alt="">';
const hostModes=()=>[
 [0,t('只用这台 Mac','Use just this Mac'),'mac',t('资料保存在这里','Keep your library here')],
 [1,t('连接另一台 Mac','Connect to another Mac'),'link',t('使用那台 Mac 上的资料库','Use the library on that Mac')],
 [2,t('让其他设备连接这台 Mac','Let devices connect here'),'server',t('把资料汇集到这里','Keep your library on this Mac')]
];
const modelModes=()=>[
 [0,t('ChatGPT 订阅','ChatGPT subscription'),'link',details.services?.codex?
    t('通过本机 Codex 登录','Use Codex on this Mac'):t('需要含 Codex 的 ChatGPT 桌面版','Requires ChatGPT for Mac with Codex')],
 [1,t('使用 API Key','Use an API key'),'key',t('自选模型服务和模型','Choose a provider and model')],
 [2,t('稍后设置','Set up later'),'clock',t('暂不自动生成记忆','Skip automatic memory creation')]
];
const webkeys=['chrome','dia'];
function group(){
 if (state.step===step.devices) return [t('资料库放在哪台 Mac？','Where will your library live?'),
   t('可以只在一台 Mac 上用，也可以让多台设备访问同一个资料库。','Use one Mac or access the same library from multiple devices.'),'device',hostModes()];
 return [t('用你已有的 AI。','Bring your own AI.'),
   t('选择整理会话记忆的模型。','Choose a model to organize memories from your chats.'),'model',modelModes()];
}
function modelView(){
 if(state.model===1)return apiFields();
 const subscription = state.model===0;
 const text = subscription ?
   t('继续将通过 Codex 验证本机 ChatGPT 登录和可用模型。验证不发送个人资料。','Continue to check your ChatGPT sign-in and available models through Codex. No library content is sent.') :
   details.configured ? t('当前模型 · ','Current model · ')+escapeHTML(details.model) :
   t('原文搜索直接可用。语义搜索在这台 Mac 上运行。','Text search works right away. Semantic search runs on this Mac.');
 return '<div class="circuit '+(subscription?'subscription':'')+'">'+makeChip()+'</div><div class="expl" aria-live="polite">'+text+'</div>';
}
function preview(){
 const s=state.step;
 if(s===step.devices&&state.device===1&&details.available&&details.state!=='paired')return pairing();
 if(s===step.devices)return '<div class="gearart" data-mode="'+state.device+'">'+document.getElementById('pos-devices').innerHTML+'</div><div class="expl" aria-live="polite">'+[details.isolated?t('资料与日常安装分开保存。','Your regular library stays separate.'):t('以后可以随时添加设备。','You can add another device at any time.'),t('配对后，可搜索另一台 Mac 上已授权的资料。','Pair to search approved sources on the other Mac.'),t('逐台批准设备访问，决定哪些会话可以同步。','Approve each device and choose which conversations to sync.')][state.device]+'</div>';
 if(s===step.model)return modelView();
 if(s===step.agents)return agentPreview();
 return appPreview();
}
function agentLayer(){
 const dots=[['claude',190,85,10.8,-9],['codex',604,74,11.1,9],['openclaw',114,213,7.8,7],['dsh',674,218,8.4,-7],['hermes',240,267,6.9,-5],['chatgpt',560,273,6.85,8]];
 const trace=dots.map(([,x,y],i)=>path('M'+x+' '+y+'C'+(x+(400-x)*.68)+' '+y+' '+(x+(400-x)*.42)+' 165 400 165',i,i%2)).join('');
 return '<div class="agent-field" aria-hidden="true">'+svg(trace)+dots.map(([k,x,y,w,a],i)=>'<div class="node" style="left:'+x/8+'%;top:'+y/3.3+'%;--r:'+a+'deg;--wait:'+(.1+i*.05)+'s;--float:-'+i*.71+'s">'+tile(k,w)+'</div>').join('')+
 '<div class="layerstack"><div class="layer low"></div><div class="layer mid"></div><div class="layer front">'+brand()+'</div></div></div>';
}
function graph(){
 const nodes=[[98,54,20,'#7562d4'],[32,41,14,'#e68967'],[55,88,12,'#8372c9'],[148,23,12,'#6d9fdf'],[166,77,15,'#53b1a1'],[73,16,8,'#e2b665'],[119,94,8,'#bf94d5'],[184,39,6,'#e69f79'],[13,77,5,'#c9bee5'],[19,13,5,'#9bace9']];
 return '<svg class="viz-piece" viewBox="0 0 198 110"><g stroke="#b7aed9" fill="none" stroke-width="1.4"><path d="M19 13L32 41L98 54L148 23L166 77L98 54L55 88L32 41L73 16L98 54L119 94L166 77L184 39L148 23M13 77L32 41M13 77L55 88"/><path stroke-dasharray="3 3" d="M55 88Q95 108 119 94M73 16Q115 0 148 23"/></g>'+
 nodes.map(([x,y,r,c],i)=>'<g transform="translate('+x+' '+y+')"><circle r="'+(r+3.3)+'" fill="'+c+'" opacity=".13"/><circle r="'+r+'" fill="'+c+'" stroke="white" stroke-width="1.35"/>'+(i<5?'<g transform="scale('+(r/18)+')" fill="#fff"><circle cy="-4" r="4.65"/><path d="M-9 8Q-8 2 0 2Q8 2 9 8Q0 14-9 8"/></g>':'')+'</g>').join('')+'</svg>';
}
function goals(){
 return '<svg class="viz-piece" viewBox="0 0 176 93"><path d="M15 11V78M48 9V82M78 9V82M109 9V82M139 9V82M167 9V82" stroke="#f3f0f7" stroke-width="1.25"/><path d="M15 14H72Q78 14 78 20V34M48 33V51Q48 58 55 58H111Q118 58 118 67V79" fill="none" stroke="#c3b7f3" stroke-width="1.3"/>'+[[15,14,61,'#9478de'],[46,36,90,'#f9895f'],[77,58,41,'#639bda'],[117,79,50,'#62b9b4']].map(([x,y,w,c])=>'<g fill="'+c+'"><rect x="'+x+'" y="'+(y-4.3)+'" width="'+w+'" height="8.6" rx="4.3" opacity=".42"/><circle cx="'+x+'" cy="'+y+'" r="5.8"/><circle cx="'+x+'" cy="'+y+'" r="2" fill="#fff"/></g>').join('')+'</svg>';
}
function instructions(){
 return '<svg class="viz-piece" viewBox="0 0 162 85"><g stroke-linecap="round" fill="none"><path d="M7 10h65" stroke="#9585d9" stroke-width="6"/><path d="M7 25h133m-133 11h82M7 62h105M7 74h90" stroke="#dadae8" stroke-width="4"/><path d="M7 49h45" stroke="#ffac87" stroke-width="4.5"/><path d="m128 57-8 8 8 8m23-16 8 8-8 8m-8-21-7 25" stroke="#6d60bc" stroke-width="3.8"/></g></svg>';
}
function growth(){
 const cards=[['flag',t('项目与目标','Projects & goals'),goals()],['people',t('社交图谱','People graph'),graph()],['doc','AGENTS.md',instructions()]];
 return '<div class="illustration"><div class="skyplot" aria-hidden="true">'+ridges()+'</div><div class="horizon"></div>'+cards.map(([ic,title,pic],index)=>'<div class="paper projection" data-proj="'+(index+1)+'"><div class="paper-head">'+icon(ic)+title+'</div>'+pic+'</div>').join('')+'</div>';
}
Object.assign(g,{
  image:'M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2zM3 16l5-5 5 5 3-3 5 5M16 8a1.3 1.3 0 1 1-2.6 0A1.3 1.3 0 0 1 16 8',
  conversation:'M10 17H8l-5 3 1-5a8 8 0 1 1 13-8M21 17l1 4-4-1a5 5 0 1 1 3-3',
  audio:'M3 10v4m4-9v14m5-17v20m5-15v10m4-7v4',
  video:'M3 5h12v14H3zM15 10l6-4v12l-6-4',
  download:'M12 3v12m-5-5 5 5 5-5M3 15v4a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-4'
});
function story(){
 return [
 [t('你的上下文，跨越每一代 AI。','Your context. Every generation of AI.'),t('PersonOS 让每个人拥有独立于任何应用、模型和 Agent 的个人上下文层。','PersonOS gives you a personal context layer, independent of any app, model or agent.')],
 [t('一个 Agent 的进展，是下一个的起点。','Switch agents. Keep going.'),t('项目进展、关键决策和背后的思考，都能跨 Agent 延续。你决定哪些内容可以共享。','Carry decisions and the thinking behind them from one agent to the next. You choose what each one can see.')],
 [t('让每个 Personal Agent 即刻就绪。','Every personal agent, ready from day one.'),t('PersonOS 持续梳理你的目标、偏好和人际关系。<span class="sentence">经你授权，新 Agent 第一天就能用上你多年的积累。</span>','PersonOS organizes your goals, preferences and relationships over time.<span class="sentence">Each new agent you authorize starts with years of context.</span>')],
 [t('全局检索，为你，也为 Agent。','One search for you and your agents.'),t('在任何应用中搜索你的个人上下文。<span class="sentence">Agent 通过 MCP 检索你授权的资料和记忆。</span>','Search from any app and go straight to the source. Through MCP, agents can search the material and memories you allow.')]
 ][state.step];
}
const chapterNames=()=>state.en?['Welcome','Across agents','Long-term context','Global search','App lock','Devices','Model','Browser','Local agents','Apps']:['欢迎','跨 Agent','长期积累','全局检索','应用锁','多设备','模型','浏览器','本机 Agent','应用'];
