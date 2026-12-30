// Manual article clips only. Parse an inert, filtered copy, never the live page or its scripts.
(() => {
  const drop = 'script,style,link,base,meta,template,noscript,iframe,object,embed,canvas,svg,video,audio,source,input,select,textarea,button,nav,footer,[inert],[hidden],[aria-hidden="true"],[role="dialog"],[role="navigation"],[contenteditable]:not([contenteditable="false"])';
  const raster = /^data:image\/(png|jpe?g|webp|gif|avif);base64,[a-z\d+/]+=*$/i;
  const placeholder = 'https://images.invalid/pos-';
  const clean = (value, limit = 240) => String(value || '').replace(/[\u200b\ufeff]/g, '').replace(/\s+/g, ' ').trim().slice(0, limit);
  const meta = name => document.querySelector(`meta[property="${name}"],meta[name="${name}"]`)?.content;
  function link(raw, image = false) {
    if (!raw || raw.length > 8192 || !raw.trim()) return '';
    try {
      const url = new URL(raw, document.baseURI);
      if (!/^https?:$/.test(url.protocol) || url.username || url.password) return '';
      url.hash = '';
      for (const key of [...url.searchParams.keys()]) {
        if (!/^(id|p|v|page|article|story|post|item|doc|index|lang)$/i.test(key) &&
            !(image && /^(width|height|w|h|q|quality|format|fit|size|fm|dpr)$/i.test(key))) url.searchParams.delete(key);
      }
      return url.href;
    } catch { return ''; }
  }

  function picture(el) {
    const set = el.dataset.srcset || el.dataset.lazySrcset || el.srcset;
    const candidates = set && !set.startsWith('data:') ? set.split(',').map(item => item.trim().split(/\s+/))
      .sort((a,b) => (parseFloat(b[1]) || 1) - (parseFloat(a[1]) || 1)).map(pair => pair[0]) : [];
    for (const raw of [el.dataset.original, el.dataset.src, el.dataset.lazySrc, el.dataset.actualsrc,
      ...candidates, el.currentSrc, el.getAttribute('src')]) {
      if (!raw) continue;
      if (raster.test(raw)) return { data: raw, url: '' };
      const url = link(raw, true);
      if (url) return { url };
    }
  }

  function snapshot() {
    const doc = document.implementation.createHTMLDocument(document.title);
    const pictures = [];
    for (const tag of document.head.querySelectorAll('meta[name],meta[property]')) {
      if (/^(og:|article:|twitter:|author$|description$|date$|publishdate$)/i.test(tag.name || tag.getAttribute('property')))
        doc.head.append(doc.importNode(tag, false));
    }
    function copy(node, parent) {
      if (node.nodeType === Node.TEXT_NODE) { parent.append(node.data); return; }
      if (!(node instanceof HTMLElement) || node.matches(drop)) return;
      const css = getComputedStyle(node);
      if (css.display === 'none' || css.visibility === 'hidden' || css.opacity === '0' && node.tagName !== 'IMG') return;
      const out = doc.createElement(node.localName);
      for (const key of ['class','id','role','itemprop','colspan','rowspan','start','lang','datetime']) {
        if (node.hasAttribute(key)) out.setAttribute(key, node.getAttribute(key));
      }
      if (node.tagName === 'A') {
        const href = link(node.getAttribute('href'));
        if (href) out.setAttribute('href',href);
      }
      if (node.tagName === 'IMG') {
        if (node.naturalWidth === 1 && node.naturalHeight === 1 && !node.alt && !node.dataset.src && !node.src.startsWith('data:')) return;
        const image = picture(node);
        if (!image) return;
        pictures.push(image);
        out.src = placeholder + pictures.length;
        out.alt = clean(node.alt || node.title).replace(/^\d+$/, '').replace(/[\[\]\\]/g, '');
      }
      parent.append(out);
      for (const child of node.childNodes) copy(child, out);
    }
    for (const child of document.body.childNodes) copy(child, doc.body);
    return {doc, pictures};
  }

  // Read only named public article fields from structured metadata.
  function schema() {
    for (const el of document.querySelectorAll('script[type="application/ld+json"]')) {
      if (el.textContent.length > 500_000) continue;
      try {
        const nodes = [JSON.parse(el.textContent)].flatMap(value => value?.['@graph'] || value);
        const item = nodes.find(node => /Article|BlogPosting|DiscussionForumPosting|Report/i.test(node?.['@type']));
        if (item) return item;
      } catch { /* Malformed site metadata should not cost the article. */ }
    }
    return {};
  }

  function extract() {
    const { doc, pictures } = snapshot();
    const root = doc.querySelector('[itemprop="articleBody"], .post-body, .post-content, .article-content, .markdown-body')
      || doc.querySelector('article') || doc.querySelector('main,[role="main"]') || doc.body;
    let parsed = {};
    try {
      parsed = new Defuddle(doc, {url: location.href, useAsync:false, includeReplies:false, removeSmallImages:false}).parse();
    } catch { /* A site-specific extractor can fail. Use the filtered semantic root below. */ }
    const data = schema();
    const site = clean(meta('og:site_name') || parsed.site || location.hostname);
    let title = clean(meta('og:title') || data.headline || parsed.title || document.title, 512);
    for (const separator of [' - ', ' | ', ' — ', ' · ', '｜']) {
      if (site && title.endsWith(separator + site)) title = title.slice(0, -site.length-separator.length);
    }
    const template = doc.createElement('template');
    template.innerHTML = parsed.content || '';
    let content = template.content;
    // Aggressive scoring can discard short posts, figures, and code-only articles.
    if (!content.textContent.trim() || (root !== doc.body &&
        ['img','pre','table'].some(tag => root.querySelectorAll(tag).length > content.querySelectorAll(tag).length))) {
      content = root.cloneNode(true);
      content.querySelectorAll('aside, [role="complementary"], .comments, .replies').forEach(el => el.remove());
    }
    const first = content.querySelector('h1,h2');
    if (first && clean(first.textContent) === title) first.remove();
    for (const a of content.querySelectorAll('a')) {
      const href = link(a.getAttribute('href'));
      if (href) a.setAttribute('href', href);
      else a.replaceWith(...a.childNodes);
    }
    const images = [];
    for (const img of content.querySelectorAll('img')) {
      const src = img.getAttribute('src') || '';
      const picture = src.startsWith(placeholder) && pictures[Number(src.slice(placeholder.length)) - 1];
      if (!picture) { img.remove(); continue; }
      images.push(picture);
      img.removeAttribute('title');
      img.setAttribute('src', placeholder + images.length);
    }
    const wrapper = doc.createElement('div');
    wrapper.append(content);
    const markdown = Defuddle.createMarkdownContent(wrapper.innerHTML, location.href)
      .replace(/!\[([^\]\n]*)\]\(https:\/\/images\.invalid\/pos-(\d+)\)/g, '![$1][pos-$2]')
      .replace(/[\u200b\ufeff]/g, '').trim();
    if (!markdown || markdown.startsWith('Partial conversion completed with errors')) return null;
    const byline = [data.author].flat().map(a => typeof a === 'string' ? a : a?.name).filter(Boolean).join(', ');
    const authorNode = doc.querySelector('[itemprop="author"],.byline,.author');
    const author = clean(byline || meta('author') || parsed.author || authorNode?.textContent);
    const published = clean(data.datePublished || meta('article:published_time') || parsed.published ||
      root.querySelector('time[datetime]')?.getAttribute('datetime'), 64);
    const description = clean((meta('description') || data.description || parsed.description || '').toString().replace(/<[^>]*>/g, ' '), 500);
    const intro = [...wrapper.querySelectorAll('p')].find(p => p.textContent.trim());
    const summary = clean(intro?.textContent || description || wrapper.textContent, 360);
    const characters = wrapper.textContent.replace(/\s/g, '').length;
    return {title, text: markdown, summary, characters, article: { author, published, description, site, images }};
  }

  globalThis.personOSArticle = () => {
    try { return extract(); }
    catch { return null; }
  };
})();
