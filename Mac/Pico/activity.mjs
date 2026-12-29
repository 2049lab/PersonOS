// Bounded, stateless classification on the same provider. No MCP, tools, files,
// persistent model thread, or provider fallback is available for this request.
export async function activityText({ model, instructions, prompt, studio = false }, signal, transport = fetch) {
  const { id, api, base, headers } = model
  const limit = Math.min(studio ? 2048 : 768, model.limit)
  let path, body
  const messages = [{ role: 'system', content: instructions }, { role: 'user', content: prompt }]
  switch (api) {
    case 'openai-completions':
      path = '/chat/completions'
      body = { model: id, messages, [model.maxField]: limit, stream: false }
      break
    case 'openai-responses':
      path = '/responses'
      body = { model: id, instructions, input: prompt, max_output_tokens: limit, store: false }
      break
    case 'anthropic-messages':
      path = '/v1/messages'
      body = { model: id, system: instructions, messages: messages.slice(1), max_tokens: limit }
      break
    case 'google-generative-ai':
      path = '/models/' + encodeURIComponent(id) + ':generateContent'
      body = { systemInstruction: { parts: [{ text: instructions }] },
        contents: [{ role: 'user', parts: [{ text: prompt }] }], generationConfig: { maxOutputTokens: limit } }
      break
    default: throw Error('Unsupported model')
  }
  const response = await transport(base + path, {
    method: 'POST', headers, body: JSON.stringify(body), redirect: 'error',
    signal: AbortSignal.any([signal, AbortSignal.timeout(studio ? 65000 : 12000)]),
  })
  if (!response.ok) throw Error('Activity model unavailable')
  const data = await response.json()
  const text = data.choices?.[0]?.message?.content ??
    data.output?.find(item => item.type === 'message')?.content?.find(p => p.type === 'output_text')?.text ??
    data.content?.find(p => p.type === 'text')?.text ??
    data.candidates?.[0]?.content?.parts?.find(p => !p.thought && p.text)?.text
  if (typeof text !== 'string' || text.length > (studio ? 16000 : 4096)) throw Error('Invalid activity output')
  return text.trim().replace(/^```(?:json)?\s*([\s\S]+?)\s*```$/i, '$1')
}
