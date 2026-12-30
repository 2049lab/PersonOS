'use strict';

function unpackLabel(key) {
  return key==='dia' ? 'Load unpacked' : t('加载已解压的扩展程序','Load unpacked');
}

function clipperFooter(words) {
  const info = browserInfo(), key = webkeys[state.browser], name = byName(key);
  const heading = t('浏览器剪藏','Web Clipper')+'<span class="b-tag">Beta</span>';
  const load = unpackLabel(key);
  let line;
  if (!info.installed) line = t('未找到 Chrome 或 Dia。安装后可在「连接器」中添加剪藏扩展。',
    'Chrome and Dia weren’t found. Install either browser, then add Web Clipper in Connectors.');
  else if (info.connected) line = t('点击 '+name+' 工具栏中的 PersonOS，就能保存网页和 AI 对话。',
    'Click PersonOS in the '+name+' toolbar to save pages and AI chats.');
  else if (info.conflict) line = t('另一份 PersonOS 正在管理 '+name+' 的剪藏扩展。','Another copy of PersonOS manages Web Clipper in '+name+'.');
  else if (info.paused) line = t('请在「连接器」中恢复浏览器剪藏。','Resume Web Clipper in Connectors.');
  else if (info.needsReload) line = t('在扩展页重新加载 PersonOS。','Reload PersonOS on the extensions page.');
  else if (browserFallback) line = t('复制扩展页地址，粘贴到 '+name+' 地址栏并回车。','Copy the address, paste it into '+name+' and press Return.');
  else if (state.part===1) {
    line = t('开启「开发者模式」后，点「'+load+'」，选择扩展文件夹。','In Developer mode, click “Load unpacked” and select the extension folder.');
    if (state.revealed===key) line = t('点「'+load+'」，选择此文件夹。再打开网页，点击工具栏中的 PersonOS 验证连接。',
      'Click “Load unpacked” and select this folder. On any web page, click PersonOS in the toolbar to verify the connection.');
  } else line = t('在 '+name+' 扩展页开启「开发者模式」，加载扩展后即可保存网页和 AI 对话。',
    'To save web pages and AI chats, open '+name+' extensions and turn on Developer mode.');
  words.innerHTML = '<h2>'+heading+'</h2><p>'+escapeHTML(line)+'</p>';
}

function browserWindow(key, info, stage) {
  const developer = key==='dia' ? 'Developer mode' : t('开发者模式','Developer mode');
  const label = info.connected ? 'PersonOS<span class="b-ready">'+icon('yes')+browserLabel()+'</span>' :
    info.needsReload || info.paused || info.conflict ? 'PersonOS'+icon('arrow') :
    stage===1 ? '<span class="b-unpack">'+unpackLabel(key)+'</span>' : developer+'<i></i>';
  return '<span class="b-window" aria-hidden="true">'+
    '<span class="b-toolbar"><i></i><i></i><i></i><span>'+key+'://extensions/</span></span>'+
    '<span class="b-control">'+label+'</span>'+
    '<img class="b-logo" src="'+assets[key]+'" draggable="false" alt=""></span>';
}

function extensionFolder() {
  return '<span class="b-folder" aria-hidden="true"><span class="b-paper"></span>'+
    '<img class="b-file" src="'+assets.pos+'" draggable="false" alt="">'+
    '<span class="b-lip"></span></span>';
}

function installPage(){
  const active = state.browser, info = browserInfo(), key = webkeys[active], name = byName(key);
  if (!info.installed) return '<div class="install">'+tile('pos',14)+'</div>';
  const stage = info.connected ? 2 : state.part === 1 ? 1 : 0;
  const tabs = webkeys.map((id,i) => !browserInfo(i).installed ? '' :
    '<label class="cursor-interaction"><input type="radio" name="browser" value="'+i+'" aria-label="'+byName(id)+'" '+
    (active===i?'checked':'')+'>'+tile(id,3.1)+'<b>'+byName(id)+'</b></label>').join('');
  const showFolder = !(info.conflict || info.connected || info.needsReload || info.paused);
  const action = (act, art, label, description, glyph='arrow') => btn(act,
    '<span class="b-object">'+art+'</span><span class="b-label">'+label+icon(glyph)+'</span>',description,'b-action');
  const windowArt = browserWindow(key,info,stage);
  const open = browserFallback ?
    action('copyBrowserURL',windowArt,t('复制扩展页地址','Copy address'),t('复制扩展页地址','Copy extensions URL'),'copy') :
    action('open',windowArt,info.connected ? t('管理扩展','Manage extensions') : t('打开扩展页','Open extensions'),
    (info.connected ? browserLabel()+' · ' : '')+t('打开 '+name+' 扩展页','Open '+name+' extensions'));
  const reveal = action('reveal',extensionFolder(),t('显示扩展文件夹','Show in Finder'),
    t('在访达中显示扩展文件夹','Show the extension folder in Finder'));
  return '<div class="install b-demo" data-part="'+stage+'">'+
    '<div class="b-tabs" role="radiogroup" aria-label="'+t('选择浏览器','Choose browser')+'">'+tabs+'</div>'+
    '<div class="b-actions'+(browserFallback?' b-fallback':'')+'">'+open+(showFolder?reveal:'')+'</div></div>';
}
