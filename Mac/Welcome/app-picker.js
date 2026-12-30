'use strict';

function appPicker() {
  const heading = t('选择常用应用。', 'Choose your apps.');
  const options = (details.items || []).filter(item => allApps.includes(item.id))
    .map(({id}) => option([id, byName(id)], 'selected')).join('');
  return '<div class="split app-picker"><div class="choose"><h2 id="app-heading">'+heading+'</h2>'+
    (options ? '<div class="options app-list" role="group" aria-labelledby="app-heading">'+options+'</div>' :
      '<p>'+t('暂时无法获取应用列表。', 'The app list is unavailable.')+'</p>')+
    '</div><div class="demonstration" aria-live="polite" aria-atomic="true">'+appPreview()+'</div></div>';
}

function appPreview() {
  const selected = selectedHere();
  const n = selected.length;
  const previous = details.items?.some(item => ['connected', 'queued'].includes(item.state));
  const title = !n ? t('授权方式', 'App permissions') :
    previous ? t('本次选择 '+n+' 个应用', n+(n === 1 ? ' new selection' : ' new selections')) :
    t('已选 '+n+' 个应用', n+(n === 1 ? ' app' : ' apps')+' selected');
  const calendar = !n || selected.includes('calendar') ? app('calendar') : null;
  const rows = [];
  if (calendar?.state === 'denied') {
    rows.push(['mac', t('请在系统设置中允许访问日历', 'Allow Calendar access in System Settings')]);
  } else if (calendar?.state === 'idle') {
    rows.push(['mac', n ?
      t('完成时，macOS 会请求完整日历访问权限', 'When you finish, macOS asks for full Calendar access') :
      t('选中 Apple 日历后，需授予完整访问权限', 'Apple Calendar requires full access through macOS')]);
  }
  const cloud = !n ? details.items?.some(item => item.id !== 'calendar' &&
    !['connected', 'unavailable'].includes(item.state)) : selected.some(id => id !== 'calendar');
  if (cloud) {
    rows.push(['bookmark', t('这里只记下你选的云端应用', 'Only your cloud app choices are saved')],
      ['link', t('引导结束后，在「连接器」逐个登录授权', 'After setup, sign in to each app in Connectors')]);
  } else if (rows.length) {
    rows.push(['keep', t('此步骤不读取或同步日程', 'No events are read or synced during setup')]);
  } else {
    rows.push(['app', t('稍后可在「连接器」管理应用', 'Manage apps in Connectors after setup')]);
  }
  const logos = selected.slice(0, 3).map(id => tile(id, 6.2)).join('');
  const more = n > 3 ? '<span class="orb app-more">+'+(n-3)+'</span>' : '';
  return '<div class="preview-sources app-preview"><div class="paper">'+
    '<div class="paper-head">'+brand()+t('接入预览', 'Connection preview')+'</div><h3>'+title+'</h3>'+
    rows.map(([symbol, copy]) => '<div class="proofline">'+icon(symbol)+'<b>'+copy+'</b></div>').join('')+
    '</div><div class="source-logos" aria-hidden="true">'+(logos || tile('pos', 7.3))+more+'</div></div>';
}
