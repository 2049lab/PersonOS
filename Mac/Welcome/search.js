'use strict';

// Only the illustrated context types appear in this shortcut demonstration.
function contextTypes() {
  const wave = Array.from({length:17}, (_,i) =>
    '<i style="--h:'+Math.round(14+74*Math.abs(Math.sin(i*.59)*Math.sin(i*.22)))+'%;--beat:'+(-i*.13)+'s"></i>').join('');
  const types = [
    ['doc',t('文档','Documents'),'<div class="sheet"><b>Aa</b><i></i><i></i><i></i></div>'],
    ['photo',t('图片','Photos'),'<div class="print"></div><div class="print foreground"></div>'],
    ['conversation',t('对话','Chats'),'<div class="message"></div><div class="message reply"><i></i></div>'],
    ['video',t('视频','Videos'),'<div class="film"><i></i></div>'],
    ['audio',t('录音','Audio'),'<div class="wave">'+wave+'</div>'],
    ['web',t('网页','Pages'),'<div class="page-window">'+icon('globe')+'</div>'],
    ['memory',t('记忆','Memories'),
      '<svg viewBox="0 0 100 100"><path d="M15 35 52 51 33 81 15 35 53 15 86 32 52 51 53 15M52 51 80 75 86 32M33 81 80 75" stroke="#bab6ef" fill="none" stroke-width="1.5"/>'+
      [[15,35,8,'#ffa073'],[33,81,7,'#9d90ee'],[53,15,6,'#bca3ef'],[86,32,8,'#71b4fa'],[80,75,9,'#4db6a8'],[52,51,14,'#7665db']].map(([x,y,r,c])=>'<circle cx="'+x+'" cy="'+y+'" r="'+r+'" fill="'+c+'" stroke="white" stroke-width="2"/>').join('')+'</svg>']
  ];
  return types.map(([kind,label,art],i)=>{
    const position = i - (types.length-1)/2;
    return '<div class="filepiece '+kind+'" style="--n:'+position+';--distance:'+Math.abs(position)+'">'+
      '<div class="miniature">'+art+'</div><span>'+label+'</span></div>';
  }).join('');
}

function universal(){
 return '<div class="finder-art" aria-hidden="true">'+contextTypes()+
 '<div class="lens"><svg viewBox="0 0 320 320" width="100%" height="100%"><defs>'+
 '<linearGradient id="pfsteel" x1="0" y1="0" x2="1" y2="1"><stop stop-color="#b1b1ca"/><stop offset=".14" stop-color="#fff"/><stop offset=".29" stop-color="#dfdfed"/><stop offset=".51" stop-color="#b4b1cb"/><stop offset=".7" stop-color="#fff"/><stop offset=".89" stop-color="#a9a6c7"/><stop offset="1" stop-color="#fff"/></linearGradient>'+
 '<linearGradient id="pfglass" x1="0" y1="0" x2=".66" y2="1"><stop stop-color="#fff"/><stop offset=".31" stop-color="#f6f5fe" stop-opacity=".92"/><stop offset=".72" stop-color="#ddd7ff" stop-opacity=".92"/><stop offset="1" stop-color="#fff"/></linearGradient>'+
 '<linearGradient id="pfknob"><stop stop-color="#be3817"/><stop offset=".21" stop-color="#ff562b"/><stop offset=".56" stop-color="#ff7045"/><stop offset=".8" stop-color="#ff9167"/><stop offset="1" stop-color="#ee4e21"/></linearGradient></defs>'+
 '<g transform="translate(126 124) rotate(-45)"><rect x="-14" y="102" width="28" height="57" rx="6" fill="url(#pfsteel)"/><rect x="-22" y="136" width="44" height="103" rx="21" fill="url(#pfknob)"/><rect x="-20" y="137" width="40" height="100" rx="20" fill="none" stroke="#fff" opacity=".22" stroke-width="1.6"/></g>'+
 '<circle cx="126" cy="127" r="113" fill="#8583aa"/><circle cx="126" cy="124" r="114" fill="url(#pfsteel)" stroke="#fff" stroke-width="1.2"/><circle cx="126" cy="124" r="99" fill="#9995b4"/><circle cx="126" cy="126" r="97.5" fill="url(#pfglass)" stroke="#fff" stroke-width="2"/><path d="M49 95Q74 37 137 45" fill="none" stroke="#fff" opacity=".78" stroke-linecap="round" stroke-width="7"/>'+
 '<image href="'+assets.mark+'" x="77" y="74" width="98" height="98"/></svg></div></div>';
}
function hotkey() {
  const space = t('空格','Space');
  const layouts = [['⌥',space],['⌃','⌥',space],['⌥','⇧',space],['⌃','⇧','N'],[]];
  return layouts[state.shortcut] || layouts[0];
}
function searchView() {
  const keys = hotkey();
  const symbols = {'⌥':'option','⇧':'shift','⌃':'control'};
  const label = t('全局搜索','Global search');
  const modifiers = keys.slice(0,-1);
  const shortcut = keys.map(key => symbols[key] || key).join(' + ');
  const spoken = label + (shortcut ? ' · '+shortcut : '');
  const names = {'⌥':'Alt','⇧':'Shift','⌃':'Control','N':'N'};
  const ariaKeys = keys.length ? ' aria-keyshortcuts="'+keys.map(key => names[key] || 'Space').join('+')+'"' : '';
  const caps = modifiers.map(key =>
    '<button type="button" class="keycap modifier" aria-label="'+symbols[key]+' · '+label+'">'+
    '<span class="key-face"><strong>'+key+'</strong><span>'+symbols[key]+'</span></span></button>').join('');
  const cut = '<span aria-hidden="true" class="key-separator">+</span>';
  const primary = '<button type="button" class="keycap primary-key" aria-label="'+spoken+'"'+ariaKeys+'>'+
    '<span class="key-face">'+(keys.at(-1) || icon('magnify'))+'</span></button>';
  return universal()+'<div class="key-prompt">'+(keys.length?t('试着按下','Try pressing'):label)+'</div>'+
    '<div class="keyboard '+(modifiers.length>1?'wide':modifiers.length?'hardware':'')+'">'+caps+(modifiers.length>1?cut:'')+primary+'</div>'+
    '<div class="lookup" aria-hidden="true"><div class="lookup-bar">'+icon('magnify')+
    '<div class="search-text"><span class="typewriter"></span></div></div></div>';
}

// The native window owns the displayed combination only while this page is frontmost.
let searchScene;
window.welcomeShortcut = () => searchScene?.start();
window.welcomeShortcutChanged = index => {
  if (state.step!==step.search || state.shortcut===index) return;
  state.shortcut = index;
  if ($('.art')?.dataset.phase==='keys') render();
};

function bindSearch() {
  const art = $('.art'), keyboard = $('.keyboard'), typed = $('.typewriter');
  const motion = matchMedia('(prefers-reduced-motion:reduce)');
  const hint = t('输入想查找的关键词或问题','Enter a keyword or question');
  const phase = () => art.dataset.phase;
  const ready = () => phase()==='keys' || phase()==='settled';
  let timer;
  function change(name) { art.dataset.phase = name; }
  function stop() {
    clearTimeout(timer);
    keyboard.onclick = null;
  }
  function settle() {
    clearTimeout(timer);
    typed.textContent = hint;
    change('settled');
  }
  function preview() {
    typed.textContent = hint;
    change('preview');
    timer = setTimeout(() => {
      change('gathering');
      timer = setTimeout(settle, motion.matches ? 0 : 440);
    }, 2200);
  }
  function start() {
    if (busy || !ready() || !art.isConnected) return;
    typed.textContent = '';
    change('opening');
    if (motion.matches) { preview(); return; }
    // Keep both languages on the same timeline even when WebKit delays a tick.
    const begins = performance.now() + 630, interval = 940 / hint.length;
    function type() {
      change('typing');
      const elapsed = Math.max(0, performance.now() - begins);
      const count = Math.floor(elapsed / interval) + 1;
      typed.textContent = hint.slice(0,count);
      timer = count >= hint.length ? setTimeout(preview,160) : setTimeout(type,count * interval - elapsed);
    }
    timer = setTimeout(type,630);
  }
  function keydown(e) {
    if (e.defaultPrevented || e.isComposing || e.metaKey || busy) return false;
    if (e.key==='Escape' && !ready()) { settle(); return true; }
    const keys = hotkey();
    if (!keys.length || e.code!==(keys.at(-1)==='N'?'KeyN':'Space') ||
        e.altKey!==keys.includes('⌥') || e.ctrlKey!==keys.includes('⌃') || e.shiftKey!==keys.includes('⇧')) return false;
    if (!e.repeat) start();
    return true;
  }
  keyboard.onclick = e => { if (e.target.closest('.keycap')) start(); };
  change('keys');
  return {start, keydown, stop};
}
