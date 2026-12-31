import { readFileSync } from 'node:fs'

export function GET() {
  return new Response(readFileSync('../docs/brand/ac-polish/C5-1/mark.svg'), {
    headers: { 'Content-Type': 'image/svg+xml' },
  })
}
