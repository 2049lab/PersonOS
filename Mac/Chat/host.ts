export type TranscriptLine = {
  role: 'user' | 'assistant' | 'unknown'
  text: string
  at?: number
  cited?: boolean
  imageCount?: number
  images?: string[]
}

type Update = { query: string; source: string; history: TranscriptLine[] }
type Action = 'ready' | 'failed'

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
