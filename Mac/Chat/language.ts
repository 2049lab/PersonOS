// Use the containing app’s chosen localization, including its fallback order.
const chinese = {
  locale: 'zh-Hans', title: '会话原文', me: '我', chat: '会话',
  transcript: (source: string) => source + ' 对话',
  zoomImage: (index: number) => `放大图片 ${index}`,
  image: (index: number) => `图片 ${index}`,
  unavailable: (count: number) => count === 1 ? '图片暂不可用' : `${count} 张图片暂不可用`,
  preview: '图片预览', closePreview: '关闭图片预览', zoomed: '放大查看',
  earlier: '查看更早消息', more: '继续阅读', copyCode: '复制代码',
  choose: '选择模型', current: (name: string) => '选择模型，当前为' + name,
  models: '模型和本机 Agent', search: '搜索模型或 Agent', noResults: '没有匹配的结果',
  noModels: '暂无可用模型', selected: '已选中', manage: '管理模型',
}

const english: typeof chinese = {
  locale: 'en', title: 'Transcript', me: 'Me', chat: 'Chat',
  transcript: (source: string) => source + ' conversation',
  zoomImage: (index: number) => `Enlarge image ${index}`,
  image: (index: number) => `Image ${index}`,
  unavailable: (count: number) => count === 1 ? 'Image unavailable' : `${count} images unavailable`,
  preview: 'Image preview', closePreview: 'Close preview', zoomed: 'Enlarged image',
  earlier: 'Show earlier messages', more: 'Continue reading', copyCode: 'Copy code',
  choose: 'Choose a model', current: (name: string) => 'Choose a model. Current model is ' + name,
  models: 'Models and local agents', search: 'Search models or agents', noResults: 'No matches',
  noModels: 'No models available', selected: 'Selected', manage: 'Manage models',
}

const host = window as Window & { personOSLanguage?: string }
export const ui = host.personOSLanguage === 'en' ? english : chinese
document.documentElement.lang = ui.locale
document.title = ui.title
