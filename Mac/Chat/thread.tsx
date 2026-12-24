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
import { ArrowUpRight, Bookmark, ImageOff } from 'lucide-react'
import './assistant-ui/theme.css'
import { MarkdownText } from './assistant-ui/markdown-text'
import { post, type ChatState, type TranscriptLine, type Turn } from './host'
import './style.css'

function messages(turn: Turn): ThreadMessageLike[] {
  const metadata = { custom: { turn } }
  return [
    { role: 'user', id: turn.id + '-user', content: turn.question, metadata },
    {
      role: 'assistant',
      id: turn.id,
      content: turn.reply || [],
      metadata,
      status: turn.status ? { type: 'running' } : { type: 'complete', reason: 'stop' },
    },
  ]
}

function Evidence({ turn }: { turn: Turn }) {
  const busy = useAuiState((s) => s.thread.isRunning)
  return (
    <>
      {turn.memories?.map((entry) => (
        <div className="memory" key={entry.id}>
          <button disabled={busy} onClick={() => post('edit', entry.id)}>
            <Bookmark size={14} />
            {entry.name}
          </button>
          {entry.todo && entry.todo !== entry.name && <span>{entry.todo}</span>}
          {entry.todo ? (
            <button disabled={busy} onClick={() => post('finish', entry.id)}>
              办完了
            </button>
          ) : (
            entry.undo && (
              <button disabled={busy} onClick={() => post('undo', entry.id)}>
                撤销完成
              </button>
            )
          )}
        </div>
      ))}
      {turn.citations?.map((link, i) => turn.reply.includes('[' + (i + 1) + ']') && (
        <button className="source" disabled={busy} key={link.id} onClick={() => post('source', link.id)}>
          [{i + 1}] <span className="truncate">{link.title}</span>
          <ArrowUpRight size={14} />
        </button>
      ))}
    </>
  )
}

function AnswerBody({ plain }: { plain?: string }) {
  if (plain !== undefined) return plain ? <div className="plain reply-bubble">{plain}</div> : null
  return <MessagePrimitive.Parts components={{ Text: MarkdownText }} />
}

const Message = memo(function Message() {
  const turn = useAuiState((s) => s.message.metadata.custom.turn) as Turn
  const user = useAuiState((s) => s.message.role === 'user')
  if (user)
    return (
      <MessagePrimitive.Root id={'turn-' + turn.id} className="question" aria-label="我">
        <div className="question-bubble">{turn.question}</div>
      </MessagePrimitive.Root>
    )
  return (
    <MessagePrimitive.Root className="answer" aria-label="回答">
      {turn.status && !turn.reply && <span className="live" role="status">{turn.status}</span>}
      <AnswerBody plain={turn.plain ? turn.reply : undefined} />
      {!turn.status && <Evidence turn={turn} />}
    </MessagePrimitive.Root>
  )
})

type ReadingLine = TranscriptLine & { stamp?: string; speaker: string }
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

const TranscriptMessage = memo(function TranscriptMessage() {
  const line = useAuiState((s) => s.message.metadata.custom.line) as ReadingLine
  const user = line.role === 'user'
  return (
    <MessagePrimitive.Root className={user ? 'question' : 'answer'} aria-label={line.speaker}>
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

function readingRows(lines: TranscriptLine[], source: string): ThreadMessageLike[] {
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
      metadata: { custom: { line: { ...message, speaker, stamp } } },
    }
  })
}

// Start at the first message and append pages near the bottom without a live chat's auto-scroll.
const pageSize = 40
function Transcript({ lines, source }: { lines: TranscriptLine[]; source: string }) {
  const [limit, setLimit] = useState(pageSize)
  const rows = useMemo(() => readingRows(lines, source), [lines, source])
  const messages = useMemo(() => rows.slice(0, limit), [rows, limit])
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

function Chat({ state }: { state: ChatState }) {
  const body = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const escape = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && !e.defaultPrevented && !e.isComposing) post('collapse')
    }
    window.addEventListener('keydown', escape)
    const observer = new ResizeObserver(([entry]) => {
      post('height', String(Math.ceil(entry.target.getBoundingClientRect().height)))
    })
    if (body.current) observer.observe(body.current)
    return () => {
      observer.disconnect()
      window.removeEventListener('keydown', escape)
    }
  }, [])
  const history = useMemo(() => state.history.flatMap(messages), [state.history])
  const { pending, partial, status } = state
  const rows = useMemo(
    () => pending
      ? [...history, ...messages({ id: 'active', question: pending, reply: partial, status })]
      : history,
    [history, pending, partial, status],
  )
  const runtime = useExternalStoreRuntime<ThreadMessageLike>({
    messages: rows,
    convertMessage: (row) => row,
    isRunning: !!pending,
    onNew: async () => {},
  })
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <ThreadPrimitive.Root className="thread replies">
        <ThreadPrimitive.Viewport className="viewport">
          <div className="messages" ref={body}>
            <ThreadPrimitive.Messages>{() => <Message />}</ThreadPrimitive.Messages>
          </div>
        </ThreadPrimitive.Viewport>
      </ThreadPrimitive.Root>
    </AssistantRuntimeProvider>
  )
}

const root = createRoot(document.getElementById('root')!, { onUncaughtError: () => post('failed') })
let history: Turn[] = []
window.updatePico = (data) => {
  if (data.mode === 'transcript') {
    if (data.history) root.render(<Transcript lines={data.history} source={data.source} />)
    return
  }
  if (data.history) history = data.history
  root.render(<Chat state={{ ...data, history }} />)
}
post('ready')
