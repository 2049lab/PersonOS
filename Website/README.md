# PersonOS documentation

[中文](https://2049lab.github.io/PersonOS/zh/) · [English](https://2049lab.github.io/PersonOS/en/)

Use Node.js 24 and npm in this directory. The build reads the app wordmarks and fictional examples from the parent repository. No Mac app, submodules, accounts or signing keys are needed.

```sh
npm ci
npm run dev
```

Edit the Markdown or MDX pages under [src/content/docs](src/content/docs). Pair translations by path in `zh/` and `en/`. Use relative directory links with a trailing slash. Register new topics in the [shared navigation](src/navigation.mjs). Verify menu names against the released app and identify steps that require a source build.

## Check a change

```sh
npm run build
npm run preview
```

Open the preview URL with the `/PersonOS/` prefix. Search is built during the production build. Check both languages, including a Chinese query such as `剪藏网页` and a technical term such as `context_read`. The build checks links, section IDs, images, locale parity and search counts.

[Documentation CI](../.github/workflows/docs.yml) builds changes on pull requests. It publishes only the contents of `Website/dist` from the main branch to GitHub Pages.

## Refresh the collector directory

The directory uses a snapshot of the public [Hub index](https://github.com/2049lab/personos-hub/blob/main/index.json). To refresh it from the Hub commit pinned in PersonOS, run this command from the Website directory.

```sh
node import-hub.mjs "$(git -C .. rev-parse HEAD:Hub)"
```

The importer fetches only the public index for that revision. It keeps the collector names, source aliases and disclosures from `connectors` and `scoped`. Support tools are excluded. Review the [snapshot diff](src/data/catalog.json) against the [English descriptions](src/data/english.json). For new or removed IDs, update the English entries and [groups and links](src/data/collectors.mjs), rerun the importer and build. Check both directories for an app name, a source such as WeChat, and a file format such as EML.

The [CSV examples](public/examples/) are both the downloads and the source of the tables on the import and review pages. Use fictional, unquoted fields without commas.

## Components

The site uses [Astro Starlight](https://github.com/withastro/starlight), the palette, theme switch and pagination from [Starlight Black](https://github.com/adrian-ub/starlight-theme-black), [Lucide icons](https://github.com/lucide-icons/lucide) and [Pagefind](https://github.com/CloudCannon/pagefind). The build ships [license notices](https://2049lab.github.io/PersonOS/notices.txt) with the site.
