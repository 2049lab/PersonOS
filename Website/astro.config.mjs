import { defineConfig } from 'astro/config'
import starlight from '@astrojs/starlight'
import { sidebar } from './src/navigation.mjs'

const repo = 'https://github.com/2049lab/PersonOS'

export default defineConfig({
  site: 'https://2049lab.github.io',
  base: '/PersonOS',
  trailingSlash: 'always',
  // WebKit can abort speculative requests on GitHub Pages as navigation starts.
  prefetch: false,
  redirects: {
    '/zh/guide/shortcuts': '/PersonOS/zh/guide/notes/',
    '/en/guide/shortcuts': '/PersonOS/en/guide/notes/',
  },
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
      sidebar,
      // Keep Starlight's mobile navigation and share the theme controls across layouts.
      customCss: ['starlight-theme-black/styles/layers', 'starlight-theme-black/styles/theme', './src/style.css'],
      components: {
        ThemeSelect: 'starlight-theme-black/overrides/ThemeSelect.astro',
        LanguageSelect: './src/components/LanguageLink.astro',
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
