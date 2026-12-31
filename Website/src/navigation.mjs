// The first page of each section is also its entry point in the top navigation.
export const sections = [
  {
    zh: '使用指南', en: 'Guide',
    groups: [
      ['开始使用', 'Getting started', ['index', 'guide/install', 'guide/notes']],
      ['时间线与记忆', 'Timeline and memory', ['guide/import', 'guide/search', 'guide/memory']],
      ['进阶用法', 'Workflows', ['advanced/review', 'advanced/insights', 'advanced/assistant', 'advanced/code']],
      ['设备与权限', 'Devices and access', ['connect/devices', 'connect/iphone', 'connect/privacy']],
      ['帮助', 'Help', ['guide/backup', 'guide/help']],
    ],
  },
  {
    zh: '采集器', en: 'Collectors',
    groups: [
      ['PersonOS Hub', 'PersonOS Hub', ['connect/catalog', 'connect/hub']],
      ['常用来源', 'Popular sources', [
        'connect/browser', 'connect/notes', 'connect/folders', 'connect/planner', 'connect/weflow',
        'connect/sessions', 'connect/mail', 'connect/activity', 'connect/health',
      ]],
    ],
  },
  {
    zh: '开发者', en: 'Developers',
    groups: [
      ['开发指南', 'Development', ['develop/architecture', 'develop/build', 'develop/collector']],
      ['接入与贡献', 'Integration and contribution', ['develop/access', 'develop/node', 'develop/contribute']],
    ],
  },
]

export const sidebar = sections.flatMap(section =>
  section.groups.map(([label, en, items]) => ({ label, translations: { en }, items }))
)

export function navigation({ locale, siteTitleHref }, pathname) {
  const href = slug => siteTitleHref + (slug === 'index' ? '' : slug + '/')
  return sections.map(({ zh, en, groups }) => ({
    label: locale === 'zh' ? zh : en,
    href: href(groups[0][2][0]),
    groups: groups.map(group => group[locale === 'zh' ? 0 : 1]),
    current: groups.some(([, , items]) => items.some(slug => href(slug) === pathname)),
  }))
}
