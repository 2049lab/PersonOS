import { readFileSync } from 'node:fs'

export function GET() {
  const licenses = [
    ['PersonOS and PersonOS Hub (collector descriptions)', '../LICENSE'],
    ['Astro', 'node_modules/astro/LICENSE'],
    ['Starlight', 'node_modules/@astrojs/starlight/LICENSE'],
    ['Starlight Black', 'node_modules/starlight-theme-black/LICENSE.md'],
    ['Lucide', 'node_modules/@lucide/astro/LICENSE'],
    ['Expressive Code', 'node_modules/expressive-code/LICENSE'],
    ['Pagefind', 'node_modules/pagefind/LICENSE/LICENSE'],
  ]
  const text = licenses.map(([name, file]) => name + '\n\n' + readFileSync(file, 'utf8')).join('\n\n')
  return new Response(text, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } })
}
