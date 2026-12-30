import { memo, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import {
  AssistantRuntimeProvider,
  MessagePrimitive,
  ThreadPrimitive,
  useAuiState,
  useExternalStoreRuntime,
  type ThreadMessageLike,
} from '@assistant-ui/react'
import { ImageOff } from 'lucide-react'
import './assistant-ui/theme.css'
import { MarkdownText } from './assistant-ui/markdown-text'
import { post, type TranscriptLine } from './host'
import './style.css'

function AnswerBody({ plain }: { plain?: string }) {
  if (plain !== undefined) return plain ? <div className="plain reply-bubble">{plain}</div> : null
  return <MessagePrimitive.Parts components={{ Text: MarkdownText }} />
}

type ReadingLine = TranscriptLine & { stamp?: string; speaker: string; match?: string }
function TranscriptImages({ line }: { line: TranscriptLine }) {
  const dialog = useRef<HTMLDialogElement>(null)
  const [selected, setSelected] = useState('')
  const previews = (line.images ?? []).filter((value) => value.startsWith('data:image/jpeg;base64,'))
  const unavailable = (line.imageCount ?? 0) - previews.length
  return (
    <div className="transcript-images">
      {previews.map((src, i) => (
        <button
          key={i}
          aria-label={`放大图片 ${i + 1}`}
          onClick={() => {
            setSelected(src)
            dialog.current?.showModal()
          }}
        >
          <img src={src} alt={`图片 ${i + 1}`} loading="lazy" />
        </button>
      ))}
      {unavailable > 0 && (
        <span><ImageOff size={14} />{unavailable === 1 ? '图片暂不可用' : `${unavailable} 张图片暂不可用`}</span>
      )}
      <dialog ref={dialog} aria-label="图片预览" onClose={() => setSelected('')}>
        <button aria-label="关闭图片预览" onClick={() => dialog.current?.close()}>
          {selected && <img src={selected} alt="放大查看" />}
        </button>
      </dialog>
    </div>
  )
}

function revealMatch(row: HTMLElement, term: string) {
  const viewport = row.closest('.viewport')
  if (!viewport) return
  // Markdown may split a match across nodes. In that case reveal the row itself.
  row.scrollIntoView({ block: 'center' })
  if (!term) return
  const walker = document.createTreeWalker(row, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const text = node.textContent ?? ''
    const offset = text.toLowerCase().indexOf(term)
    if (offset < 0 || offset + term.length > text.length) continue
    const range = new Range()
    range.setStart(node, offset)
    range.setEnd(node, offset + term.length)
    CSS.highlights.set('match', new Highlight(range))
    viewport.scrollTop += range.getBoundingClientRect().top - viewport.getBoundingClientRect().top - viewport.clientHeight / 3
    break
  }
}

const TranscriptMessage = memo(function TranscriptMessage() {
  const line = useAuiState((s) => s.message.metadata.custom.line) as ReadingLine
  const element = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (line.match === undefined || !element.current) return
    revealMatch(element.current, line.match)
    return () => { CSS.highlights.delete('match') }
  }, [line.match])
  const user = line.role === 'user'
  return (
    <MessagePrimitive.Root ref={element} className={user ? 'question' : 'answer'} aria-label={line.speaker}>
      {line.stamp && <time>{line.stamp}</time>}
      {user ? (
        <div className="question-bubble">
          {!!line.imageCount && <TranscriptImages line={line} />}
          {line.text}
        </div>
      ) : (
        <AnswerBody plain={line.role === 'unknown' ? line.text : undefined} />
      )}
    </MessagePrimitive.Root>
  )
})

function readingRows(lines: TranscriptLine[], source: string, match: number, term: string): ThreadMessageLike[] {
  let previous: Date | undefined
  const day = new Intl.DateTimeFormat('zh-CN', { dateStyle: 'long' })
  const time = new Intl.DateTimeFormat('zh-CN', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
  return lines.map((message, i) => {
    const user = message.role === 'user'
    const speaker = user ? '我' : message.role === 'unknown' ? '会话' : source
    let stamp: string | undefined
    if (message.at != null) {
      const date = new Date(message.at * 1000)
      if (previous && previous.toDateString() !== date.toDateString()) stamp = day.format(date) + ' ' + time.format(date)
      else if (previous && date.getTime() - previous.getTime() > 20 * 60 * 1000) stamp = time.format(date)
      previous = date
    }
    return {
      id: 'line-' + i,
      role: user ? 'user' : 'assistant',
      content: message.text || [],
      metadata: { custom: { line: { ...message, speaker, stamp, match: i === match ? term : undefined } } },
    }
  })
}

// Keep the initial page bounded even if the first match is thousands of turns in.
const pageSize = 40
function Transcript({ lines, source, query }: { lines: TranscriptLine[]; source: string; query: string }) {
  const term = query.trim().toLowerCase()
  const match = useMemo(() => {
    const cited = lines.findIndex(line => line.cited)
    if (cited >= 0) return cited
    return term ? lines.findIndex(line => line.text.toLowerCase().includes(term)) : -1
  }, [lines, term])
  const [start, setStart] = useState(() => Math.max(0, match - 8))
  const [limit, setLimit] = useState(() => start + pageSize)
  const rows = useMemo(() => readingRows(lines, source, match, term), [lines, source, match, term])
  const messages = useMemo(() => rows.slice(start, limit), [rows, start, limit])
  const runtime = useExternalStoreRuntime<ThreadMessageLike>({
    messages,
    convertMessage: (row) => row,
    isDisabled: true,
    onNew: async () => {},
  })
  const next = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (!next.current) return
    const observer = new IntersectionObserver(([entry]) => {
      if (entry.isIntersecting) setLimit(limit + pageSize)
    }, { root: next.current.closest('.viewport'), rootMargin: '600px' })
    observer.observe(next.current)
    return () => observer.disconnect()
  }, [limit])
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <ThreadPrimitive.Root className="thread transcript">
        <div className="viewport" tabIndex={0} aria-label={source + ' 对话'}>
          <div className="messages">
            {start > 0 && (
              <button className="earlier" onClick={() => setStart(Math.max(0, start - pageSize))}>查看更早消息</button>
            )}
            <ThreadPrimitive.Messages>{() => <TranscriptMessage />}</ThreadPrimitive.Messages>
            {limit < lines.length && (
              <button className="earlier" ref={next} onClick={() => setLimit(limit + pageSize)}>继续阅读</button>
            )}
          </div>
        </div>
      </ThreadPrimitive.Root>
    </AssistantRuntimeProvider>
  )
}

const root = createRoot(document.getElementById('root')!, { onUncaughtError: () => post('failed') })
window.updatePico = (data) => {
  root.render(<Transcript key={data.query} lines={data.history} source={data.source} query={data.query} />)
}
post('ready')
