// One renderer for the isolated panel and the Mac's non-persistent WebView.
// Never feed captured HTML to either view. Remote images in saved clips require a click.
(() => {
  function remote(raw) {
    try {
      const url = new URL(raw);
      return /^https?:$/.test(url.protocol) && !url.username && !url.password ? url.href : '';
    } catch { return ''; }
  }

  function zoom(img) {
    const dialog = document.createElement('dialog');
    dialog.className = 'photo-zoom';
    const full = new Image();
    full.referrerPolicy = 'no-referrer';
    full.src = img.src;
    full.alt = img.alt;
    const close = document.createElement('button');
    close.type = 'button';
    close.textContent = '关闭';
    close.onclick = () => dialog.close();
    dialog.onclick = e => {
      if (e.target === full) full.classList.toggle('actual');
      else dialog.close();
    };
    dialog.onclose = () => dialog.remove();
    dialog.append(full, close);
    document.body.append(dialog);
    dialog.showModal();
  }

  function figure(source, alt, preview) {
    const wrap = document.createElement('span');
    wrap.className = 'clip-image';
    const img = new Image();
    img.alt = alt || '文章配图';
    img.loading = 'lazy';
    img.referrerPolicy = 'no-referrer';
    const url = remote(source);
    const raster = /^data:image\/(png|jpe?g|webp|gif|avif);base64,/i.test(source);
    function fallback() {
      if (url) {
        const link = document.createElement('a');
        link.href = url;
        link.textContent = alt ? '查看原图 · ' + alt : '查看原图';
        link.target = '_blank';
        link.rel = 'noreferrer noopener';
        wrap.replaceChildren(link);
      } else wrap.textContent = alt || '图片不可用';
    }
    if (raster || preview && url.startsWith('https://')) {
      const open = document.createElement('button');
      open.type = 'button';
      open.setAttribute('aria-label', '放大' + img.alt);
      open.onclick = () => zoom(img);
      img.onerror = fallback;
      img.src = source;
      open.append(img);
      wrap.append(open);
    } else fallback();
    return wrap;
  }

  function render(root, body, previewImages) {
    const images = previewImages ? previewImages.map(pic => pic.data || pic.url) : [];
    // Strip large data URLs before tokenisation. Only walk the definitions
    // appended by the bridge, never similar-looking lines in a code example.
    if (!previewImages) {
      const tail = body.lastIndexOf('\n\n[pos-1]: ');
      if (tail >= 0) {
        const lines = body.slice(tail).trim().split('\n');
        if (lines.every((line,i) => line.startsWith(`[pos-${i+1}]: `))) {
          for (const line of lines) images.push(line.slice(line.indexOf(' ') + 1).replace(/^<|>$/g, ''));
          body = body.slice(0, tail);
        }
      }
    }
    const refs = images.map((_,i) => `[pos-${i+1}]: #pos-${i+1}`).join('\n');
    const md = markdownit({html:false, linkify:false});
    const alts = [];
    md.renderer.rules.image = (tokens, i) => {
      const token = tokens[i];
      const id = /^#pos-(\d+)$/.exec(token.attrGet('src'))?.[1];
      alts.push({alt:token.content, source:images[Number(id) - 1] || ''});
      return '<span data-picture></span>';
    };
    root.classList.add('clip-body');
    root.innerHTML = md.render(body + '\n\n' + refs);
    root.querySelectorAll('[data-picture]').forEach((node, i) => {
      node.replaceWith(figure(alts[i].source, alts[i].alt, !!previewImages));
    });
    for (const a of root.querySelectorAll('a')) {
      if (!remote(a.getAttribute('href'))) { a.replaceWith(...a.childNodes); continue; }
      a.rel = 'noreferrer noopener';
      if (typeof chrome !== 'undefined' && chrome.runtime?.id) a.target = '_blank';
      else a.removeAttribute('target');
    }
    for (const table of root.querySelectorAll('table')) {
      const wrap = document.createElement('div');
      wrap.className = 'clip-table';
      table.replaceWith(wrap);
      wrap.append(table);
    }
  }
  globalThis.clipReader = {render, figure};
})();
