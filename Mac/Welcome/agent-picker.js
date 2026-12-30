'use strict';

function agentPicker() {
  const found = (details.agents || []).filter(item => item.present);
  const heading = t('接入你的 Agent。', 'Connect your agents.');
  const empty = details.paused ? t('会话同步已暂停。', 'Chat sync is paused.') :
    t('这台 Mac 上未发现可接入的 Agent。', 'No supported agents found on this Mac.');
  const count = found.length > 5 ? '<span class="agent-count">'+
    t('发现 '+found.length+' 个', found.length+' detected')+'</span>' : '';
  const options = found.map(({id, name}) => option([id, name], 'selected')).join('');
  return '<div class="split agent-picker"><div class="choose">'+
    '<div class="agent-heading"><h2 id="agent-heading">'+heading+'</h2>'+count+'</div>'+
    (options ? '<div class="options agent-list" role="group" aria-labelledby="agent-heading">'+options+'</div>' :
      '<p>'+empty+'</p>')+
    '</div><div class="demonstration" aria-live="polite" aria-atomic="true">'+agentPreview()+'</div></div>';
}

function agentPreview() {
  const selected = selectedHere().map(agent).filter(item =>
    item?.present && item.selectable && !item.connected && !details.paused);
  const n = selected.length;
  const separate = details.separate || state.isolated;
  const plugins = separate ? 0 : selected.filter(item => item.plugin).length;
  const title = n ? t('已选 '+n+' 个 Agent', n+' '+(n === 1 ? 'agent' : 'agents')+' selected') :
    t('Agent 会话', 'Agent conversations');
  const sync = n && selected.every(item => item.files === 0) ?
    t('暂无历史记录，将同步新增会话', 'No history found. Sync new chats.') :
    t('同步可读取的历史与新增会话', 'Sync available past and future chats');
  let install;
  if (separate) {
    install = t('仅存入独立资料库，不安装插件', 'Separate library only. No plugins.');
  } else if (plugins) {
    install = t('同时为 '+plugins+' 个 Agent 安装插件',
      'Install '+(plugins === 1 ? 'a plugin for 1 agent' : 'plugins for '+plugins+' agents'));
  } else if (n) {
    install = t('从本机记录同步，不安装插件', 'Use local logs without plugins');
  } else {
    install = t('可跨会话搜索', 'Search across chats');
  }
  const rows = [
    ['clock', sync],
    [separate ? 'mac' : n ? 'app' : 'magnify', install],
    ['keep', t('生成记忆和 Agent 读取需另行授权', 'Memory and agent access need approval')]
  ];
  const logos = selected.slice(0, 3).map(item => tile(item.id, 6.7)).join('');
  const more = n > 3 ? '<span class="orb agent-more">+'+(n-3)+'</span>' : '';
  return '<div class="preview-sources agent-preview"><div class="paper">'+
    '<div class="paper-head">'+brand()+t('接入预览', 'Connection preview')+'</div><h3>'+title+'</h3>'+
    rows.map(([symbol, copy]) => '<div class="proofline">'+icon(symbol)+'<b>'+copy+'</b></div>').join('')+
    '</div><div class="source-logos" aria-hidden="true">'+(logos || tile('pos', 7.3))+more+'</div></div>';
}
