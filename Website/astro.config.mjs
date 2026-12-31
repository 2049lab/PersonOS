import { defineConfig } from 'astro/config'
import starlight from '@astrojs/starlight'

const group = (label, en, items) => ({ label, translations: { en }, items })
const repo = 'https://github.com/2049lab/PersonOS'

export default defineConfig({
  site: 'https://2049lab.github.io',
  base: '/PersonOS',
  trailingSlash: 'always',
  // WebKit can abort speculative requests on GitHub Pages as navigation starts.
  prefetch: false,
  devToolbar: { enabled: false },
  integrations: [
    starlight({
      title: { 'zh-CN': 'PersonOS 文档', en: 'PersonOS Docs' },
      defaultLocale: 'zh',
      locales: {
        zh: { label: '简体中文', lang: 'zh-CN' },
        en: { label: 'English' },
      },
      logo: {
        light: '../docs/images/personos-light.svg',
        dark: '../docs/images/personos-dark.svg',
        replacesTitle: true,
      },
      social: [{ icon: 'github', label: 'GitHub', href: repo }],
      editLink: { baseUrl: repo + '/edit/main/Website/' },
      credits: false,
      disable404Route: true,
      pagefind: { index: { excludeSelectors: ['footer'] } },
      sidebar: [
        group('开始使用', 'Getting started', ['index', 'guide/install', 'guide/notes']),
        group('时间线与记忆', 'Timeline and memory', ['guide/import', 'guide/search', 'guide/memory']),
        group('连接器与权限', 'Connections and access', [
          'connect/browser', 'connect/hub', 'connect/sessions', 'connect/devices', 'connect/iphone', 'connect/privacy',
        ]),
        group('开发者', 'Developers', [
          'develop/architecture', 'develop/build', 'develop/collector', 'develop/access',
          'develop/node', 'develop/contribute',
        ]),
        group('参考', 'Reference', ['guide/shortcuts', 'guide/backup']),
      ],
      // Keep Starlight's accessible mobile navigation and use the theme's palette and pagination.
      customCss: ['starlight-theme-black/styles/layers', 'starlight-theme-black/styles/theme', './src/style.css'],
      components: {
        SiteTitle: './src/components/Brand.astro',
        Sidebar: './src/components/Sidebar.astro',
        TableOfContents: './src/components/Outline.astro',
        MarkdownContent: './src/components/Article.astro',
        Pagination: 'starlight-theme-black/overrides/Pagination.astro',
      },
      expressiveCode: {
        themes: ['github-dark', 'github-light'],
        styleOverrides: {
          borderRadius: '0.75rem',
          borderColor: 'var(--line)',
          codeBackground: 'var(--surface)',
          codeFontSize: '0.875rem',
          frames: {
            shadowColor: 'transparent',
            terminalBackground: 'var(--surface)',
            terminalTitlebarBackground: 'var(--surface)',
            terminalTitlebarBorderBottomColor: 'var(--line)',
          },
        },
      },
    }),
  ],
})
