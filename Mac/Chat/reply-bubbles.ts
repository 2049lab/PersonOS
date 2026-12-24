import type { Element, Root } from 'hast'

// Work on the parsed blocks, so code, tables, lists and quotes stay intact.
// Only completed blocks affect the next boundary as a reply streams in.
export function replyBubbles() {
  return (tree: Root) => {
    const bubbles: Element[] = []
    let blocks: Element['children'] = []
    let length = 0
    let body = false
    function finish() {
      if (!blocks.length) return
      bubbles.push({ type: 'element', tagName: 'div', properties: { className: ['reply-bubble'] }, children: blocks })
      blocks = []
      length = 0
      body = false
    }
    for (const node of tree.children) {
      if (node.type === 'doctype' || (node.type === 'text' && !node.value.trim())) continue
      const tag = node.type === 'element' ? node.tagName : ''
      if (tag === 'hr') {
        finish()
        continue
      }
      const heading = /^h[1-6]$/.test(tag)
      if (body && (heading || (tag === 'p' && length >= 320))) finish()
      blocks.push(node)
      if (!heading) body = true
      if (node.position) length += (node.position.end.offset ?? 0) - (node.position.start.offset ?? 0)
    }
    finish()
    tree.children = bubbles
  }
}
