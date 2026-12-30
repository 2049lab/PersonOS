// Injected into the isolated world only after a toolbar click or site-specific consent.
(() => {
  const omit = 'script, style, noscript, iframe, object, embed, canvas, svg, template, nav, aside, footer, header, input, textarea, select, button, [hidden], [inert], [aria-hidden="true"], [role="navigation"], [role="dialog"], [contenteditable]:not([contenteditable="false"])';
  const visible = el => {
    const style = getComputedStyle(el);
    return style.visibility === 'visible' && style.display !== 'none' &&
      style.opacity !== '0' && !!el.getClientRects().length;
  };

  // Read rendered text nodes, never form values, scripts, browser storage or HTML attributes.
  function renderedText(el) {
    const chunks = [];
    function walk(node) {
      if (node.nodeType === Node.TEXT_NODE) {
        chunks.push(node.data);
        return;
      }
      if (!(node instanceof HTMLElement) || node.matches(omit)) return;
      const display = getComputedStyle(node).display;
      if (display !== 'contents' && !visible(node)) return;
      const block = node.tagName === 'BR' || !['inline', 'contents', 'inline-block'].includes(display);
      if (block) chunks.push('\n');
      for (const child of node.childNodes) walk(child);
      if (block) chunks.push('\n');
    }
    walk(el);
    return chunks.join('').replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
  }

  // A quiet DOM is not enough. Paused network streams and tool calls can
  // leave the stop button or a busy message visible for many seconds.
  function generating() {
    const markers = [
      '[aria-busy="true"]', '[data-is-streaming="true"]', '[data-streaming="true"]',
      '[data-testid="stop-button"]', '[data-testid="stop-generating"]', '.result-streaming'
    ];
    if ([...document.querySelectorAll(markers.join(','))].some(visible)) return true;
    for (const button of document.querySelectorAll('button,[role="button"]')) {
      if (!visible(button)) continue;
      const label = button.getAttribute('aria-label') || button.title || button.textContent;
      if (/^(stop( generating| responding| response| streaming| model)?|停止(生成|回答|回复|响应|输出)?)([ .…]|$)/i.test(label.trim()))
        return true;
    }
    return false;
  }

  function transcript(source) {
    const pairs = {
      ChatGPT: ['[data-message-author-role="user"]', '[data-message-author-role="assistant"]'],
      Claude: ['[data-testid="user-message"]', '[data-testid="assistant-message"], .font-claude-response'],
      Gemini: ['user-query', 'model-response']
    };
    if (!Object.hasOwn(pairs, source)) return [];
    const [user, assistant] = pairs[source];
    const selector = user + ',' + assistant;
    const messages = [];
    for (const el of document.querySelectorAll(selector)) {
      if (el.closest(omit) || el.parentElement?.closest(selector) || !visible(el)) continue;
      const text = renderedText(el);
      if (text) messages.push({ role: el.matches(user) ? '我' : source, text });
    }
    return messages;
  }

  function quote() {
    const selection = getSelection();
    if (!selection?.rangeCount || selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    if ([range.startContainer, range.endContainer].some(node =>
      (node.parentElement || node).closest?.(omit))) return null;
    const text = selection.toString().trim();
    if (!text) return null;
    const prefix = range.startContainer.textContent.slice(Math.max(0, range.startOffset - 32), range.startOffset);
    const suffix = range.endContainer.textContent.slice(range.endOffset, range.endOffset + 32);
    return { text, anchor: JSON.stringify({ type: 'TextQuoteSelector', exact: text, prefix, suffix }) };
  }

  function readVideoMoment() {
    const candidates = [];
    for (const video of document.querySelectorAll('video')) {
      if (!video.readyState || !Number.isFinite(video.currentTime) ||
          !video.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) continue;
      const r = video.getBoundingClientRect();
      const w = Math.min(innerWidth, r.right) - Math.max(0, r.left);
      const h = Math.min(innerHeight, r.bottom) - Math.max(0, r.top);
      if (w > 0 && h > 0) candidates.push({ video, area: w * h });
    }
    candidates.sort((a, b) => Number(a.video.paused) - Number(b.video.paused) || b.area - a.area);
    const video = candidates[0]?.video;
    if (!video || video.currentTime < 1 || video.loop || candidates[0].area < 40000) return null;
    const seconds = Math.floor(Math.max(0, video.currentTime));
    const lines = new Set();
    for (const track of video.textTracks) {
      if (track.mode !== 'showing' || !['subtitles', 'captions'].includes(track.kind)) continue;
      for (const cue of track.activeCues || []) {
        const line = cue.getCueAsHTML?.().textContent.trim();
        if (line) lines.add(line);
      }
    }
    return { seconds, caption: [...lines].join('\n') };
  }

  globalThis.personOSRead = ({ source, thread, onlyTranscript = false }) => {
    const messages = thread ? transcript(source) : [];
    const page = { url: location.href, title: document.title.trim(), messages };
    if (onlyTranscript) page.generating = document.hidden || generating();
    if (messages.length) {
      page.text = messages.map(m => m.role + '\n' + m.text).join('\n\n');
    } else if (!onlyTranscript) {
      const main = [...document.querySelectorAll('article, main, [role="main"]')].find(visible);
      const article = globalThis.personOSArticle?.();
      if (article) Object.assign(page, article);
      else {
        page.text = renderedText(main || document.body);
        page.degraded = !!page.text;
      }
      page.video = readVideoMoment();
    }
    if (!onlyTranscript) page.quote = quote();
    return page;
  };
})();
