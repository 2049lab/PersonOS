# PersonOS documentation

[中文](https://2049lab.github.io/PersonOS/zh/) · [English](https://2049lab.github.io/PersonOS/en/)

Use Node.js 24 and npm in this directory. The build reads the app wordmarks and fictional examples from the parent repository. No Mac app, submodules, accounts or signing keys are needed.

```sh
npm ci
npm run dev
```

Edit the Markdown or MDX pages under [src/content/docs](src/content/docs). Pair translations by path in `zh/` and `en/`. Use relative directory links with a trailing slash. Register new topics in [astro.config.mjs](astro.config.mjs) and add an icon in [Sidebar.astro](src/components/Sidebar.astro). Verify menu names against the released app and identify steps that require a source build.

## Check a change

```sh
npm run build
npm run preview
```

Open the preview URL with the `/PersonOS/` prefix. Search is built during the production build. Check both languages, including a Chinese query such as `剪藏网页` and a technical term such as `context_read`. The build checks links, section IDs, images, locale parity and search counts.

[Documentation CI](../.github/workflows/docs.yml) builds changes on pull requests. It publishes only the contents of `Website/dist` from the main branch to GitHub Pages.

## Components

The site uses [Astro Starlight](https://github.com/withastro/starlight), the palette and pagination from [Starlight Black](https://github.com/adrian-ub/starlight-theme-black), [Lucide icons](https://github.com/lucide-icons/lucide) and [Pagefind](https://github.com/CloudCannon/pagefind). The build ships [license notices](https://2049lab.github.io/PersonOS/notices.txt) with the site.
