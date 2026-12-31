const group = (label, en, items) => ({ label, translations: { en }, items })

// One reading order for the sidebar and the previous/next links in both languages.
export const sidebar = [
  group('开始使用', 'Getting started', ['index', 'guide/install', 'guide/notes']),
  group('时间线与记忆', 'Timeline and memory', ['guide/import', 'guide/search', 'guide/memory']),
  group('采集器', 'Collectors', ['connect/catalog', 'connect/hub']),
  group('常用来源', 'Popular sources', [
    'connect/browser', 'connect/notes', 'connect/folders', 'connect/planner', 'connect/weflow',
    'connect/sessions', 'connect/mail', 'connect/activity', 'connect/health',
  ]),
  group('进阶用法', 'Workflows', ['advanced/review', 'advanced/insights', 'advanced/assistant', 'advanced/code']),
  group('设备与权限', 'Devices and access', ['connect/devices', 'connect/iphone', 'connect/privacy']),
  group('开发者', 'Developers', [
    'develop/architecture', 'develop/build', 'develop/collector',
    'develop/access', 'develop/node', 'develop/contribute',
  ]),
  group('帮助', 'Help', ['guide/backup', 'guide/help']),
]
