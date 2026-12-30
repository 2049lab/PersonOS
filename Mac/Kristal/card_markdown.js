'use strict';

// One offline Markdown dialect for all subjects. Neither imported HTML nor remote embeds run here.
function knowledgeMarkdown() {
  const md = window.markdownit({html: false, linkify: false, breaks: true});
  const escape = md.utils.escapeHtml;
  const normalize = md.normalizeLink;
  md.normalizeLink = url => {
    const local = url.match(/^(?:[一二三四五六七八九十]+领域)?知识卡\.html#([A-Za-z0-9_-]+)(?:~[^#]*)?$/);
    return local ? '#' + local[1] : normalize(url);
  };
  const imagePath = /^(?:\.\.\/)?[^:?#\\]+\.(?:png|jpg|webp|svg)$/i;
  md.validateLink = url => /^(https?:\/\/|personos-source:\/\/(?:local|qpp)\/|#|attachment:(?:grid|chart)$)/i.test(url) || imagePath.test(url);
  const open = md.renderer.rules.link_open;
  md.renderer.rules.link_open = (tokens, i, opts, env, self) => {
    const href = tokens[i].attrGet('href') || '';
    if (imagePath.test(href) || (href.startsWith('#') && env.byId && !env.byId.has(href.slice(1)))) {
      tokens[i].attrs = tokens[i].attrs.filter(([key]) => key !== 'href');
    }
    return open ? open(tokens,i,opts,env,self) : self.renderToken(tokens,i,opts);
  };
  md.inline.ruler.before('escape', 'math', (state, silent) => {
    const start = state.pos;
    if (state.src[start] !== '$') return false;
    const delimiter = state.src.startsWith('$$', start) ? '$$' : '$';
    const begin = start + delimiter.length;
    let end = state.src.indexOf(delimiter, begin);
    while (end > begin && state.src[end-1] === '\\') end = state.src.indexOf(delimiter, end+1);
    if (end <= begin || end + delimiter.length > state.posMax) return false;
    const body = state.src.slice(begin, end);
    // A dollar sign before a price starts a new amount, e.g. "$50 to $100".
    if (delimiter === '$' && (body.includes('\n') || /^\s|\s$/.test(body) || /\d/.test(state.src[end+1]))) return false;
    if (!silent) {
      const token = state.push('math', '', 0);
      token.content = body.trim();
      token.block = delimiter.length === 2;
    }
    state.pos = end + delimiter.length;
    return true;
  });
  md.renderer.rules.math = (tokens, i) => {
    const t = tokens[i];
    const html = katex.renderToString(t.content, {displayMode:t.block, throwOnError:false, trust:false,
        maxSize:40, maxExpand:1000, strict:'error', output:'htmlAndMathml'});
    return t.block ? '<span class="formula"><span class="display"><span class="equation">'+html+'</span></span></span>' : html;
  };
  md.renderer.rules.image = (tokens, i, opts, env) => {
    const alt = escape(tokens[i].content);
    const url = tokens[i].attrGet('src') || '';
    if (/^attachment:(chart|grid)$/.test(url)) return '<span data-figure="'+url.slice(11)+'">'+alt+'</span>';
    if (imagePath.test(url) && env.figures) {
      const source = env.figures[url];
      if (typeof source === 'string' && /^data:image\/(?:png|jpeg|webp|svg\+xml);base64,[a-z0-9+/=]+$/i.test(source)) {
        return '<img class="card-figure" alt="'+alt+'" src="'+source+'">';
      }
    }
    return /^https?:\/\//i.test(url) ? '<a href="'+escape(url)+'">'+alt+'</a>' : alt;
  };
  return md;
}

// Folds are a reading preference. Removing the presentation hints leaves ordinary Markdown.
function formatLesson(root, view, query, arrow) {
  const first = root.firstElementChild;
  if (first?.tagName === 'P') first.classList.add('lead');
  for (const p of root.querySelectorAll('p')) {
    const lead = p.firstElementChild;
    // Consecutive display equations read as one derivation, with one shared background.
    if (lead?.classList.contains('formula') && lead === p.firstChild && lead === p.lastChild) {
      const previous = p.previousElementSibling;
      if (previous?.classList.contains('math-block')) {
        previous.append(lead);
        p.remove();
      } else {
        p.classList.add('math-block');
      }
      continue;
    }
    if (lead?.tagName === 'STRONG') {
      if (lead === p.firstChild && lead === p.lastChild) p.classList.add('takeaway');
      else p.classList.add('labelled');
    }
    if (p.querySelector('a')) p.classList.add('source-line');
  }
  for (const el of root.querySelectorAll('blockquote')) el.classList.add('eg');
  if (!view) return;
  const topics = new Map((view.chartLessons || []).map(t=>[t.url,t]));
  for (const link of root.querySelectorAll('a')) {
    if (!link.textContent.endsWith('↗')) link.append(' ↗');
    const note = topics.get(link.getAttribute('href'));
    if (note && link.textContent === note.name+' ↗') {
      let head = link.parentElement;
      while (head && head.tagName !== 'H3') head = head.previousElementSibling;
      if (head) head.dataset.page = note.n;
    }
  }
  function fold(h, expanded=false) {
    const details = document.createElement('details'), inner = document.createElement('div');
    inner.className = 'inner';
    const title = document.createElement('summary');
    title.innerHTML = arrow;
    title.append(...h.childNodes);
    details.append(title,inner);
    while (h.nextElementSibling && !/^H[12]$/.test(h.nextElementSibling.tagName)) {
      if (h.tagName === 'H3' && h.nextElementSibling.tagName === 'H3') break;
      inner.append(h.nextElementSibling);
    }
    details.open = expanded || !!inner.querySelector('details[open]');
    h.replaceWith(details);
  }
  for (const h of root.querySelectorAll(':scope > h4')) {
    const p = h.nextElementSibling;
    if (!p || p.tagName !== 'P') continue;
    const d = document.createElement('details'), label = document.createElement('summary');
    label.innerHTML = arrow;
    label.append(...h.childNodes);
    p.classList.add('inner');
    d.append(label,p);
    h.replaceWith(d);
  }
  const names = new Set([...(view.implementations||[]).map(v=>v.name),...(view.variants||[]).map(v=>v.title)]);
  for (const h of root.querySelectorAll(':scope > h3')) {
    if (names.has(h.textContent)) fold(h,query===h.textContent.normalize('NFKC').toLowerCase());
  }
  const groups = new Set(['本地实现','参考资料','配置版本','官方条目与读图细节','相关变体',view.derivation]);
  for (const h of root.querySelectorAll(':scope > h2')) {
    if (!groups.has(h.textContent)) continue;
    const open = h.textContent==='官方条目与读图细节' && (topics.size<=2 || !!query);
    fold(h,open);
  }
}
