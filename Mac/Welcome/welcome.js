'use strict';

let details = {}, busy = false, browserFallback = false;
let flashTimer, timer, epoch = 0;
const browserInfo = (i = state.browser) => details[webkeys[i]] || {};
const call = (act, params = {}) =>
  window.webkit.messageHandlers.welcome.postMessage({act, step: state.step, ...params});
const escapeHTML = value => {
  const node = document.createElement('span');
  node.textContent = value ?? '';
  return node.innerHTML;
};
const selectedHere = () => state.selected.filter(id => state.step === step.agents ?
  agent(id)?.present && agent(id).selectable && !agent(id).connected && !details.paused :
  state.step === step.apps && allApps.includes(id) && app(id));
const skip = () => btn('omit', icon('skip'), t('暂不设置，继续','Skip this step'), 'omit');
g.skip = 'M5 5l9 7-9 7zM18 5v14';
g.folder = 'M3 6a2 2 0 0 1 2-2h5l3 3h6a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z';
g.copy = 'M8 8h12v13H8zM4 16V3h11';

function notice(text, error = false) {
  const el = $('.notice');
  clearTimeout(flashTimer);
  el.textContent = text;
  el.hidden = !text;
  el.classList.toggle('error', error);
  if (text) flashTimer = setTimeout(() => { el.hidden = true; }, error ? 6200 : 3100);
}
function failure(error) {
  if (error?.message === 'Cancelled') return;
  notice(error?.message || t('操作未完成，请重试','Please try again.'), true);
}
async function perform(task) {
  if (busy) return;
  busy = true;
  notice('');
  $('.win').setAttribute('aria-busy', 'true');
  try { await task(); }
  catch (e) { failure(e); }
  finally {
    busy = false;
    $('.win').removeAttribute('aria-busy');
  }
}

function apiFields() {
  return '<div class="paper form-card"><div class="paper-head">'+icon('key')+
    t('兼容 OpenAI 的服务','OpenAI-compatible service')+'</div>'+
    input('base', t('服务地址','Base URL'), 'https://api.openai.com/v1', 'url')+
    input('modelID', t('模型 ID','Model ID'), t('填写服务商返回的完整型号','Exact model identifier'))+
    input('secret', 'API Key', '••••••••••••', 'password')+
    '<p>'+t('继续会向此地址发送密钥和一条测试请求，可能产生费用。验证通过后存入钥匙串。','Continuing sends your key and a test request to this address. Charges may apply. Verified keys go to Keychain.')+'</p></div>';
}
function input(id, label, hint, type = 'text') {
  return '<label>'+label+'<input id="'+id+'" type="'+type+'" maxlength="2048" placeholder="'+hint+
    '" autocomplete="off" autocorrect="off" spellcheck="false"></label>';
}
function pairing() {
  const wait = details.state === 'waiting';
  return '<div class="paper form-card"><div class="paper-head">'+icon('link')+
    t('连接另一台 Mac','Connect to another Mac')+'</div>'+
    (wait ? '<p>'+t('在另一台 Mac 的「个人主机」中粘贴配对请求并批准。','Paste your request in Personal Host on the other Mac and approve it.')+'</p>'+
     '<div class="request">'+btn('copy',icon('copy'),t('复制配对请求','Copy request'))+
     '<span>'+t('复制配对请求','Copy request')+' · '+details.expiresIn+' s</span></div>'
    :input('address',t('个人主机地址','Host address'),t('主机名或局域网 IP','Hostname or local IP address'))+
      '<p>'+t('先在另一台 Mac 上开启托管。继续后会生成一次性配对请求。','Enable hosting on the other Mac. Continue to create a one-time pairing request.')+'</p>')+'</div>';
}
function agent(id) { return details.agents?.find(x => x.id === id); }
function app(id) { return details.items?.find(x => x.id === id); }
function option([id, name, ic, desc], kind) {
  const multi = kind === 'selected';
  let checked = multi ? state.selected.includes(id) : state[kind] === id;
  let disabled = false;
  if (state.step === step.devices) {
    disabled = id !== details.mode && (!details.available || ['paired','hosting'].includes(details.state));
  } else if (state.step === step.model) {
    disabled = id===0 && !details.services?.codex;
  } else if (state.step === step.agents) {
    const item = agent(id);
    checked ||= !!item?.connected;
    disabled = !item?.selectable || item.connected || details.paused;
    desc = '';
  } else if (state.step === step.apps) {
    const status = app(id)?.state;
    checked ||= status === 'connected' || status === 'queued';
    disabled = !status || ['connected','unavailable','denied','queued'].includes(status);
    desc = ({connected:t('已连接','Connected'),queued:t('待授权','Sign in later'),denied:t('需系统授权','Permission off'),
      pending:t('等待授权','Awaiting approval'),failed:t('连接失败，可重试','Try again'),
      unavailable:t('暂不可用','Unavailable')})[status];
  }
  const display = escapeHTML(name).replaceAll('"','&quot;');
  const value = escapeHTML(String(id)).replaceAll('"','&quot;');
  return '<label class="option">' +(ic?'<span class="mini">'+icon(ic)+'</span>':tile(id,3.9))+
    '<span class="labeltext">'+display+(desc?'<small>'+desc+'</small>':'')+'</span><input type="'+
    (multi?'checkbox':'radio')+'" name="'+kind+'" value="'+value+'" aria-label="'+display+'" '+
    (checked?'checked ':'')+(disabled?'disabled':'')+'>'+icon('check')+'</label>';
}
function split() {
  const [heading, copy, kind, choices] = group();
  return '<div class="split"><div class="choose roomy"><h2>'+heading+'</h2><p>'+copy+'</p>'+
    '<div class="options">'+choices.map(row=>option(row,kind)).join('')+
    '</div></div><div class="demonstration">'+preview()+'</div></div>';
}
function browserLabel() {
  const b = browserInfo();
  if (b.connected) return t('本机已连接','Connected');
  if (b.paused) return t('已暂停','Paused');
  if (b.needsReload) return t('请重新加载扩展','Reload the extension');
  return t('等待连接','Waiting for connection');
}
function browserStatus() {
  const b = browserInfo();
  if (b.conflict) return t('已有其他连接器，未覆盖','Existing registration left unchanged.');
  if (!b.installed) return t('没有找到这个浏览器','Browser not found.');
  return byName(webkeys[state.browser])+' · '+(b.connected || b.verified ? browserLabel() :
     b.prepared ? t('加载后，点击网页工具栏中的 PersonOS 验证连接','After loading, click PersonOS on a webpage to verify') : t('尚未准备','Not prepared'));
}
let semantic = {}, semanticTimer, semanticRequest = 0;
const installing = () => ['downloading','checking'].includes(semantic.state);
function paintSemantic() {
  const panel = $('.semantic');
  const active = installing(), stateName = semantic.state;
  const ready = ['installed','ready'].includes(stateName);
  let status = t('本机语义搜索','On-device semantic search');
  if (active) {
    const count = semantic.bytes ? ' · '+Math.ceil(semantic.bytes/1e6)+' MB' : '';
    status = stateName === 'checking' ? t('正在验证模型','Checking model') :
      (semantic.artifact === 'llama.tar.gz' ? t('下载运行组件','Downloading runtime') : t('下载搜索模型','Downloading search model'))+count;
  } else if (stateName==='missing' || stateName==='incomplete') {
    status += ' · 657 MB';
  } else if (ready) {
    status += stateName === 'ready' ? t(' · 已就绪',' · Ready') : t(' · 已安装',' · Installed');
  } else if (stateName === 'failed') {
    status = ({network:t('下载中断','Download interrupted'), busy:t('安装程序正忙','Installer busy'),
      invalid:t('文件校验失败','Verification failed'), unavailable:t('本机模型检测失败','Model check failed')})[semantic.reason] ||
      t('本机语义搜索安装失败','Installation failed');
  }
  if (panel) {
    panel.hidden = !stateName || stateName === 'unsupported';
    const help = t('下载 Qwen3 与 llama.cpp，在这台 Mac 上按含义搜索','Download Qwen3 and llama.cpp for on-device semantic search');
    panel.classList.toggle('available',!active && !ready);
    panel.innerHTML = (ready ? icon('check') : btn(active?'cancelSemantic':'downloadSemantic',
      icon(active?'close':'download'), active?t('取消下载','Cancel download'):help))+
      '<span>'+status+'</span>';
    panel.title = ready || active ? status : help;
  }
  const indicator = $('.semantic-indicator');
  if (indicator) {
    indicator.hidden = !active || state.step<step.devices || state.step===step.model;
    indicator.title = status;
    indicator.setAttribute('aria-label',status);
  }
}
async function semanticAction(op) {
  clearTimeout(semanticTimer);
  const request = ++semanticRequest, page = state.step;
  try {
    const info = await call('semantic',{op});
    if (request !== semanticRequest || state.step !== page) return;
    semantic = info;
    paintSemantic();
    if (op==='status' && page!==step.model && !installing()) {
      notice(info.state==='ready'?t('本机语义搜索已就绪','Semantic search is ready'):t('语义模型未安装，可在模型页重试','Model not installed. Retry on the model page.'), info.state!=='ready');
    }
  } catch (error) {
    if (request !== semanticRequest || page !== state.step || error.message === 'Cancelled') return;
    failure(error);
  } finally {
    if (request===semanticRequest && installing() && state.step>=step.devices)
      semanticTimer = setTimeout(()=>semanticAction('status'),850);
  }
}

function vaultPage() {
  const phase = details.verified ? 'open' : 'waiting';
  const action = details.requiresSetup ? t('开启应用锁','Enable App Lock') : t('解锁','Unlock');
  const title = t('你的数据，由你控制。','Your data. Your control.');
  return '<div class="art" data-vault="'+phase+'">'+vaultArt()+
    '<div class="vault-message"><h2>'+title+'</h2><p role="status"></p></div>'+
    btn('unlock',action,action,'vault-action')+'</div>';
}
function vaultFooter(words,next) {
  const art = $('.art'), phase = art.dataset.vault;
  const open = phase === 'open', checking = phase === 'verifying';
  const action = $('.vault-action');
  const hint = open ? (details.requiresSetup ? t('应用锁已开启。','App Lock is on.') : t('PersonOS 已解锁。','PersonOS is unlocked.')) :
    !details.available ? t('请先在 Mac 的系统设置中启用身份验证。','Set up authentication in System Settings on your Mac.') :
    t('应用锁定后，只有通过这台 Mac 的身份验证，才能在 PersonOS 中查看资料。',
      'When PersonOS is locked, you need to authenticate on this Mac to view your data.');
  words.textContent = '';
  $('.vault-message p').textContent = hint;
  action.disabled = checking || open;
  action.setAttribute('aria-busy', String(checking));
  next.disabled = !open;
}
async function openVault() {
  const art = $('.art');
  if (!art || art.dataset.vault==='verifying') return;
  const phase = name => { art.dataset.vault = name; footer(); };
  const wasOpen = details.verified;
  if (!wasOpen) phase('verifying');
  try {
    if (!details.available && !wasOpen) {
      const fresh = await call('status');
      if (!art.isConnected) return;
      details = fresh;
      if (!details.available) { phase('retry'); return; }
    }
    const response = await call('verify',{method:details.method});
    if (!art.isConnected || state.step!==step.vault) return;
    if (!response.verified) { phase('retry'); return; }
    details.verified = true;
    phase('open');
    positionVault(art,!wasOpen);
    await perform(async () => {
      if (!wasOpen && !matchMedia('(prefers-reduced-motion:reduce)').matches)
        await new Promise(resolve => setTimeout(resolve,1350));
      if (art.isConnected) await move(step.devices);
    });
  } catch {
    if (!art.isConnected || state.step!==step.vault) return;
    phase('retry');
    $('.vault-action').focus({preventScroll:true});
  }
}

function footer() {
  const s = state.step, words = $('.words'), next = $('.next');
  if (s === step.browser) { clipperFooter(words); return; }
  if (s === step.vault) { vaultFooter(words,next); return; }
  if (s < step.vault) {
    const [heading, subtitle] = story();
    words.innerHTML = '<h2>'+heading+'</h2><p>'+subtitle+'</p>';
    return;
  }
  let text, extra = '', action, symbol = 'keep';
  const pending = selectedHere();
  if (s === step.devices) {
    symbol = 'link';
    text = ['paired','hosting','waiting'].includes(details.state) ? details.message : '';
  } else if (s === step.model) {
    const api = state.model === 1;
    action = api ? t('验证并保存','Verify and save') : state.model === 0 ? t('验证 ChatGPT 订阅','Verify ChatGPT subscription') : '';
    text = details.configured && !action ? t('已配置 · ','Configured · ')+details.model : '';
    if (api) extra = skip();
  } else if (s === step.agents) {
    text = '';
    if (pending.length) action = t('确认并连接所选 Agent','Confirm and connect selected agents');
  } else if (pending.length) {
    action = t('确认选择并完成','Confirm choices and finish');
  }
  words.innerHTML = (text ? icon(symbol) : '')+'<span>'+escapeHTML(text)+'</span>'+extra;
  if (s===step.model) {
    words.insertAdjacentHTML('afterbegin','<div class="semantic" role="status" hidden></div>');
    paintSemantic();
  }
  const label = action || (s===step.apps?t('完成','Finish'):t('下一步','Next'));
  next.title = label;
  next.setAttribute('aria-label',label);
}
function render() {
  searchScene?.stop();
  const s = state.step, win = $('.win');
  win.dataset.step = s;
  document.documentElement.lang = win.lang = state.en ? 'en' : 'zh-Hans';
  win.classList.toggle('arrange', s>step.vault && s!==step.browser);
  win.classList.remove('is-done');
  $('.dots').innerHTML = chapterNames().map((title,i)=>i===step.agents&&state.noAgents?'':btn('jump'+i,'',title,'',s===i?'aria-current="step"':'')).join('');
  $('.aux').innerHTML = btn('jump'+step.model,icon('download'),t('查看下载进度','Download progress'),'semantic-indicator','hidden')+
    btn('lang',icon('globe')+t('English','中文'),t('切换到英文','Switch to Chinese'),'text-action','lang="'+t('en','zh-Hans')+'"')+
    (s<step.vault ? '<span class="separator" aria-hidden="true"></span>'+btn('skip',t('跳过介绍','Skip intro'),t('跳过介绍','Skip intro'),'text-action') :
      btn('end',icon('close'),t('关闭引导','Close setup')));
  $('.arrows').innerHTML = (s?btn('prev',icon('prev'),t('上一步','Back'),'prev'):'')+
    btn('next',icon(s===step.apps || (s===step.agents && selectedHere().length)?'yes':'next'),s===step.apps?t('完成','Finish'):t('下一步','Next'),'next');
  if (showPageLoading(s)) return;
  const art = s===step.vault ? vaultPage() : s===step.agents ? agentPicker() : s===step.apps ? appPicker() :
    s===step.browser ? installPage() : s<step.vault ? '<div class="art">'+[orbit,agentLayer,growth,searchView][s]()+'</div>' : split();
  $('.scene').innerHTML = art+(s===step.apps?'<div class="finish-mark">'+tile('pos',16.6)+'</div>':'');
  searchScene = s === step.search ? bindSearch() : null;
  if (s === step.vault) positionVault($('.art'));
  paintSemantic();
  if (s === step.browser) {
    $('.install').classList.toggle('verified', !!browserInfo().connected);
  }
  footer();
}

function watch(startSemantic = true) {
  clearTimeout(timer);
  timer = null;
  if (startSemantic && (state.step===step.model || (state.step>=step.devices && installing()))) semanticAction('status');
  const rev = epoch;
  if (state.step !== step.browser && !(state.step === step.devices && details.state === 'waiting') &&
      !(state.step === step.agents && details.pluginPending?.length)) return;
  const current = () => rev === epoch && timer === poll;
  const poll = timer = setTimeout(async () => {
    if (!current()) return;
    if (busy || document.hidden) { watch(false); return; }
    try {
      const value = await call('status');
      if (!current() || busy) return;
      if (state.step === step.browser) {
        const was = browserInfo();
        const optionsChanged = webkeys.some(id => !!details[id]?.installed !== !!value[id]?.installed);
        details = value;
        if (!browserInfo().installed) {
          const available = webkeys.findIndex(id => details[id]?.installed);
          if (available >= 0) {
            state.browser = available;
            browserFallback = false;
            state.part = browserInfo().connected ? 2 : 0;
            render();
            return;
          }
        }
        const now = browserInfo();
        if (now.connected && !was.connected) {
          browserFallback = false;
          state.part = 2;
          render();
          notice('');
        } else if (now.connected !== was.connected || now.verified !== was.verified ||
                   optionsChanged || now.needsReload !== was.needsReload || now.prepared !== was.prepared ||
                   now.conflict !== was.conflict || now.paused !== was.paused) {
          if (!now.connected && state.part===2) state.part = 0;
          render();
        }
      } else {
        details = value;
        if (state.step === step.devices && details.state === 'waiting') {
          const tag = $('.request span');
          if (tag) tag.textContent = t('复制配对请求','Copy request')+' · '+details.expiresIn+' s';
        } else {
          render();
          if (state.step===step.agents && !details.pluginPending?.length) {
            notice(details.pluginFailed?.length ? t('插件安装失败。仍可从目录采集。','Plugin installation failed. Folder import is still available.') :
              t('插件已安装','Plugins installed'), !!details.pluginFailed?.length);
          }
        }
      }
    } catch (error) {
      if (current() && !busy && state.step === step.browser) {
        notice(t('未能确认连接','Could not check the connection'), true);
      }
    } finally { if (current()) watch(false); }
  },1800);
}

// Do not render a missing account or empty source list until the Mac has answered.
function showPageLoading(s) {
  const scene = $('.scene');
  scene.classList.toggle('resolved', scene.querySelector('.page-query')?.dataset.page === String(s));
  if (s <= step.vault || !(details.loading || details.loadFailed)) return false;
  const heading = s===step.agents ? t('接入你的 Agent。','Connect your agents.') :
    s===step.apps ? t('选择常用应用。','Choose your apps.') :
    s===step.browser ? t('浏览器剪藏','Web Clipper') : group()[0];
  const retry = t('重新检查','Try again');
  const message = details.loadFailed ?
    t('暂时无法读取设置。','Could not check settings. ')+btn('jump'+s,retry,retry,'page-retry') :
    t('正在检查本机设置…','Checking this Mac…');
  $('.next').disabled = true;
  $('.words').textContent = '';
  searchScene = null;
  scene.innerHTML = '<div class="split page-query" data-page="'+s+'"><div class="choose"><h2>'+heading+'</h2>'+
    '<p role="status">'+message+'</p></div><div class="demonstration">'+
    (s===step.browser ? tile('pos',12) : preview())+'</div></div>';
  paintSemantic();
  return true;
}

async function loadPage(next, previous, rev) {
  const value = await call('status');
  if (rev !== epoch) return;
  if (next === step.agents) {
    if (!Array.isArray(value.agents)) throw new Error('Missing agent status');
    state.noAgents = !value.agents.some(item => item.present);
    if (state.noAgents) return move(previous===step.apps ? step.browser : step.apps);
  }
  details = value;
  if (next === step.devices) state.device = details.mode || 0;
  if (next === step.browser) {
    const ready = webkeys.findIndex(id => details[id]?.connected);
    const found = webkeys.findIndex(id => details[id]?.installed);
    state.browser = ready >= 0 ? ready : Math.max(found,0);
    browserFallback = false;
    state.part = ready >= 0 ? 2 : 0;
  }
  render();
  watch(false);
}

async function move(target) {
  let next = Math.max(0,Math.min(step.apps,target));
  if (next === state.step && !details.loadFailed) return;
  const previous = next === state.step ? details.from : state.step;
  const rev = ++epoch;
  clearTimeout(timer);
  clearTimeout(semanticTimer);
  semanticRequest++;
  if (state.step === step.devices && details.state === 'waiting') await call('save',{mode:0});
  const page = await call('page',{step:next});
  if (rev !== epoch) return;
  next = page.step;
  if (next === step.search) state.shortcut = page.shortcut ?? state.shortcut;
  searchScene?.stop();
  state.step = next;
  state.selected = [];
  details = {};
  if (next <= step.vault) {
    let statusError;
    if (next === step.vault) {
      try { details = await call('status'); }
      catch (error) { statusError = error; }
    }
    if (rev !== epoch) return;
    render();
    if (statusError) failure(statusError);
    return;
  }

  if (next === step.model) state.model = 2;
  if (next === step.devices) state.device = 0;
  $('.next').disabled = true;
  details = {loading:true, isolated:state.isolated};
  const ready = loadPage(next, previous, rev).catch(() => {
    if (rev !== epoch) return;
    details = {loadFailed:true, from:previous};
    render();
  });
  if (next === step.model || installing()) semanticAction('status');
  // Fast checks paint once. Slow checks release navigation while the new page loads.
  await Promise.race([ready, new Promise(resolve => setTimeout(resolve, 90))]);
  if (rev === epoch && details.loading) render();
}
async function browserAction(act) {
  const id = webkeys[state.browser];
  if (!browserInfo().installed) return;
  if (act === 'copyBrowserURL') {
    await call(act,{id});
    if (browserFallback) {
      browserFallback = false;
      state.part = 1;
      render();
    }
    notice(t('已复制扩展页地址','Extensions address copied'));
    return;
  }
  try {
    // Choosing a browser only changes the preview. Each explicit action opens one destination.
    if (!browserInfo().prepared && !browserInfo().conflict) details = await call('prepare',{id});
    if (!browserInfo().prepared && act === 'reveal') {
      notice(browserStatus(),true);
      return;
    }
    details = await call(act,{id});
    browserFallback = act === 'open' && !!details.fallback;
    const info = browserInfo();
    state.part = info.connected ? 2 : browserFallback || info.conflict || info.paused || info.needsReload ? 0 : 1;
    state.revealed = act==='reveal' ? id : null;
  } finally {
    render();
    watch();
  }
}
async function finish() {
  if (installing()) {
    notice(t('搜索模型仍在安装。点上方下载图标查看或取消。','Search model installation in progress. Use the download icon to check or cancel.'));
    return;
  }
  $('.win').classList.add('is-done');
  if (!matchMedia('(prefers-reduced-motion:reduce)').matches) await new Promise(r=>setTimeout(r,700));
  await call('finish');
}
async function advance() {
  const s = state.step;
  if (s === step.devices) {
    if (details.state === 'waiting' && state.device === 1) {
      details = await call('status');
      render();
      if (details.state !== 'paired') { watch(); return; }
    } else if (!['paired','hosting','unavailable'].includes(details.state)) {
      const address = $('#address')?.value.trim();
      if (state.device === 1 && !address) { $('#address')?.focus(); return; }
      details = await call('save',{mode:state.device,address:address||''});
      if (details.state === 'waiting') { render(); watch(); return; }
    }
  }
  if (s === step.model && state.model !== 2) {
    const api = state.model === 1;
    const params = api ? {mode:'api',base:$('#base').value.trim(),model:$('#modelID').value.trim(),
      apiKey:$('#secret').value.trim()} : {mode:'subscription',service:'codex'};
    if (api && (!params.base || !params.model || !params.apiKey)) {
      ['base','modelID','secret'].map(id=>$('#'+id)).find(x=>!x.value.trim())?.focus();
      notice(t('请填写服务地址、模型 ID 和 API Key','Enter the base URL, model ID and API key.'),true);
      return;
    }
    $('.words > span').textContent = t('正在验证模型…','Verifying model…');
    try { details = await call('save',params); }
    finally { footer(); }
    if (!details.saved) return;
    if (api) $('#secret').value = '';
    await move(step.browser);
    notice(t('模型已验证。开始整理前需确认范围。','Model verified. Approve a scope before processing.'));
    return;
  }
  if (s === step.agents && selectedHere().length) {
    const ids = selectedHere();
    details = await call('save',{ids});
    state.selected = details.failed || [];
    if (details.failed?.length || details.pluginFailed?.length) {
      render();
      watch();
      notice(t('部分来源或插件未接入，已保留成功项。','Some connections failed. Successful connections were kept.'),true);
      return;
    }
    if (details.pluginPending?.length) {
      notice(t('来源已连接，插件正在安装','Sources connected. Installing plugins…'));
    }
  }
  if (s === step.apps) {
    const ids = selectedHere();
    if (!ids.length) return finish();
    if (installing()) return finish();
    details = await call('save',{ids});
    state.selected = [];
    if (ids.includes('calendar') && app('calendar')?.state !== 'connected') {
      render();
      notice(t('日历未授权。可在系统设置中允许访问。','Calendar access is off. You can allow it in System Settings.'),true);
      return;
    }
    return finish();
  }
  await move(s+1);
}

host.addEventListener('click', event => {
  const el = event.target.closest('[data-act]') || event.target.closest('.semantic.available')?.querySelector('button');
  if (!el || el.disabled || busy) return;
  const a = el.dataset.act;
  if (state.step===step.vault && (a==='unlock' || a==='next')) {
    if (a==='unlock' || details.verified) openVault();
    return;
  }
  perform(async () => {
    if (a==='downloadSemantic' || a==='cancelSemantic') {
      await semanticAction(a==='downloadSemantic'?'download':'cancel');
    } else if (a==='lang') {
      await call('language',{en:!state.en});
      state.en = !state.en;
      const fields = [...host.querySelectorAll('.form-card input')].map(field=>[field.id,field.value]);
      render();
      fields.forEach(([id,value])=>{ const field=$('#'+id); if(field)field.value=value; });
    } else if (a==='prev') await move(state.step-1);
    else if (a==='next') await advance();
    else if (a==='skip') await move(step.vault);
    else if (a==='end') await call('close');
    else if (a==='omit') state.step===step.apps ? await finish() : await move(state.step+1);
    else if (a.startsWith('jump')) await move(Number(a.slice(4)));
    else if (a==='copy') {
      details = await call('save',{mode:1,copy:true});
      notice(t('配对请求已复制','Pairing request copied'));
    } else if (a==='open' || a==='reveal' || a==='copyBrowserURL') await browserAction(a);
  });
});
host.addEventListener('change', event => {
  const el = event.target, k = el.name;
  if (!k || busy) return;
  perform(async () => {
    if (k === 'browser') {
      state.revealed = null;
      state.browser = +el.value;
      browserFallback = false;
      state.part = browserInfo().connected ? 2 : 0;
      render();
      $('.b-tabs input:checked')?.focus({preventScroll:true});
      return;
    }
    if (k === 'selected') {
      state.selected = el.checked ? [...new Set([...state.selected, el.value])] :
        state.selected.filter(id=>id!==el.value);
    } else if (k === 'model') {
      state.model = +el.value;
    } else if (k === 'device') {
      if (details.state === 'waiting' && +el.value !== 1) details = await call('save',{mode:0});
      state.device = +el.value;
    } else return;
    $('.demonstration').innerHTML = preview();
    $('.next').innerHTML = icon(state.step===step.apps || (state.step===step.agents && selectedHere().length)?'yes':'next');
    footer();
    if (k === 'model' && state.model === 1) $('#base').focus();
  });
});
document.addEventListener('keydown', e=>{
  if (e.key==='Escape' && state.step===step.vault && $('.art')?.dataset.vault==='verifying') {
    e.preventDefault();
    call('cancelVerification').catch(failure);
    return;
  }
  if (searchScene?.keydown(e)) { e.preventDefault(); return; }
  if (e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey || e.isComposing ||
      e.target.closest('input,textarea') || busy || e.repeat) return;
  if (e.key === 'ArrowLeft' || e.key === 'ArrowRight' || (e.key === 'Enter' && !e.target.closest('button'))) {
    e.preventDefault();
    if (e.key === 'ArrowLeft') $('.prev')?.click();
    else if (state.step < step.vault) $('.next')?.click();
    else if (state.step===step.vault && !details.verified) $('.vault-action')?.focus();
    else if (e.key === 'ArrowRight') $('.next')?.focus();
    else $('.next')?.click();
  }
});

call('start').then(async boot => {
  Object.assign(state,boot);
  if (state.step>=step.vault) details = await call('status');
  render();
  watch();
}).catch(failure);
