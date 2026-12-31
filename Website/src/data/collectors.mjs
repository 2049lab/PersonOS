import catalog from './catalog.json' with { type: 'json' }
import english from './english.json' with { type: 'json' }

// Keep each source in one group. An app may have separate collectors for exports and live access.
export const groups = {
  common: ['browser', 'agent-sessions', 'weflow', 'local-folder', 'apple-planner', 'file-import', 'app-activity', 'apple-health'],
  notes: ['obsidian', 'apple-notes', 'bear', 'notion', 'logseq', 'siyuan', 'joplin', 'memos', 'flomo', 'yuque',
    'googledocs', 'googlesheets', 'googleslides', 'googledrive', 'confluence', 'airtable', 'box-live', 'dropbox-live'],
  messages: ['gmail', 'microsoft-365', 'zoho-office', 'googlechat', 'googlecontacts', 'slack-live', 'discord-live',
    'pushbullet', 'v2ex', 'mastodon'],
  plans: ['feishu', 'dingtalk', 'wecom', 'tencent-meeting', 'googlecalendar', 'googlemeet', 'zoom', 'webex', 'fathom',
    'calcom', 'calendly', 'dida', 'ticktick', 'things', 'todoist', 'googletasks', 'vnote', 'trello', 'asana',
    'clickup', 'monday', 'wrike', 'dart', 'amazingmarvin', 'beeminder', 'habitify', 'habitica'],
  study: ['readwise', 'readwisereader', 'zotero', 'zotero-local', 'calibre', 'koreader', 'audiobookshelf', 'anki',
    'simpread', 'instapaper', 'miniflux', 'linkding', 'linkhut', 'pinboard', 'raindrop', 'karakeep',
    'wanikani', 'googleclassroom', 'zhihu', 'devto', 'wordpress'],
  work: ['git-activity', 'github', 'githubnotifications', 'gitlab', 'bitbucket', 'cursor', 'trae', 'copilot', 'figma',
    'huggingface', 'linear', 'jira', 'sentry', 'pagerduty', 'attio', 'pipedrive', 'capsulecrm',
    'wakatime', 'rescuetime', 'harvest', 'toggl', 'clockify'],
  life: ['exist', 'hevy', 'gadgetbridge', 'home-assistant', 'listenbrainz', 'bangumi', 'lichess', 'eventbrite', 'splitwise'],
  files: ['mail-exports', 'note-exports', 'calendar-exports', 'contact-exports', 'table-exports', 'transcript-exports',
    'chrome', 'safari', 'chatgpt', 'claude', 'telegram', 'whatsapp', 'discord', 'slack', 'strava', 'spotify', 'youtube', 'task-feed'],
}

const chinese = {
  'agent-sessions': 'AI 会话', browser: '浏览器剪藏', 'local-folder': '本地文件夹', 'file-import': '文件导入',
  'apple-planner': 'Apple 日历与提醒事项', 'app-activity': 'Mac 应用使用时长', 'apple-health': 'Apple 健康',
  'apple-notes': 'Apple 备忘录', weflow: '微信 · WeFlow', wecom: '企业微信', 'tencent-meeting': '腾讯会议',
  feishu: '飞书', dingtalk: '钉钉', 'git-activity': 'Git 本地提交', github: 'GitHub 议题与拉取请求',
  githubnotifications: 'GitHub 通知', simpread: '简悦', siyuan: '思源笔记', 'mail-exports': '邮件导出文件',
  'calendar-exports': '日历导出文件', 'note-exports': '笔记导出文件', 'table-exports': '表格导出文件',
  'contact-exports': '通讯录导出文件', 'transcript-exports': '字幕与逐字稿', 'task-feed': '定时任务',
  googledocs: 'Google 文档', googledrive: 'Google 云端硬盘', googlesheets: 'Google 表格',
  googleslides: 'Google 幻灯片', googlecalendar: 'Google 日历', googlecontacts: 'Google 通讯录',
  chrome: 'Chrome 书签', safari: 'Safari 阅读列表',
}
const englishNames = {
  '滴答清单': 'Dida', '语雀': 'Yuque', '知乎': 'Zhihu', WeFlow: 'WeChat via WeFlow',
  GitHub: 'GitHub issues and pull requests', Chrome: 'Chrome bookmarks', Safari: 'Safari Reading List',
}
const hints = {
  'agent-sessions': 'Codex, Claude Code, OpenClaw, Gemini CLI',
  browser: 'Chrome, Dia', 'mail-exports': 'EML, MBOX', 'calendar-exports': 'ICS',
  'contact-exports': 'VCF, VCARD', 'table-exports': 'CSV, TSV', 'note-exports': 'Markdown, ENEX',
  'transcript-exports': 'SRT, WebVTT', 'task-feed': '.posfeed',
}
const guides = {
  browser: '../browser/', 'agent-sessions': '../sessions/', weflow: '../weflow/', 'local-folder': '../folders/',
  'apple-planner': '../planner/', 'file-import': '../../guide/import/', 'app-activity': '../activity/',
  'apple-health': '../health/', obsidian: '../notes/', 'apple-notes': '../notes/', bear: '../notes/',
  gmail: '../mail/', 'mail-exports': '../mail/', 'git-activity': '../../advanced/code/', github: '../../advanced/code/',
  chrome: '../hub/', chatgpt: '../sessions/',
}

export function collector(id, zh) {
  const { name, reads, saves, aliases } = catalog.entries[id]
  const translated = english[id]
  const title = zh ? chinese[id] || name : englishNames[name] || name
  return {
    title,
    search: [id, name, ...aliases].join(' '),
    reads: zh ? reads : translated[0],
    saves: zh ? saves : translated[1],
    hint: hints[id],
    guide: guides[id],
  }
}
