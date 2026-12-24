// OpenCode 1.19 uses compaction.reserved only when limit.input is explicit.
// Account for the reply once, then leave headroom for the final tool response.
export function contextPolicy({ context = 65536, limit = 4096, input }) {
  const available = Math.min(context - limit, input ?? context)
  if (![context, limit, available].every(n => Number.isSafeInteger(n) && n > 0))
    throw Error('Invalid model token limits')
  return {
    limit: { context, input: available, output: limit },
    compaction: { auto: true, prune: true, reserved: Math.ceil(available / 10) },
  }
}
