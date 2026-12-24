type Link = { id: string; title: string }
export type Turn = {
  id: string
  question: string
  reply: string
  plain?: boolean
  status?: string
  citations?: Link[]
  memories?: { id: string; name: string; todo: string; undo: boolean }[]
}

export type ChatState = {
  history: Turn[]
  pending: string
  partial: string
  status: string
}

export type TranscriptLine = {
  role: 'user' | 'assistant' | 'unknown'
  text: string
  at?: number
  imageCount?: number
  images?: string[]
}

type Update =
  | { mode: 'transcript'; source: string; history?: TranscriptLine[] }
  | (Omit<ChatState, 'history'> & { mode?: 'chat'; history?: Turn[] })

type Action =
  | 'height'
  | 'collapse'
  | 'ready'
  | 'source'
  | 'finish'
  | 'undo'
  | 'edit'
  | 'failed'

declare global {
  interface Window {
    webkit: {
      messageHandlers: { pico: { postMessage: (message: { type: Action; value: string }) => void } }
    }
    updatePico: (payload: Update) => void
  }
}

export function post(type: Action, value = '') {
  window.webkit.messageHandlers.pico.postMessage({ type, value })
}
