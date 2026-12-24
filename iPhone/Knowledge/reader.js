'use strict';
window.openKnowledge = function (json, pane) {
  const { cards, byId, $, article, main, lookup, lesson, fitMath, paint, esc, markdown } =
    knowledgeReader(json);
  const stage = $('#stage'),
    reduce = matchMedia('(prefers-reduced-motion:reduce)');
  let origin = null,
    busy = false,
    touch = null,
    neighbor = null,
    activeTicket = null,
    preparing = false;
  const native = window.webkit?.messageHandlers?.reader;
  const send = (action, body = {}) => native?.postMessage({ action, ...body });
  const isDetail = pane === 'detail';
  if (isDetail) document.documentElement.classList.add('native-detail');
  const mode = matchMedia('(prefers-color-scheme:dark)');
  function theme() {
    document.body.classList.toggle('day', !mode.matches);
  }
  mode.onchange = theme;
  theme();
  const shelf = $('#shelf'),
    tiles = $('#tiles'),
    search = $('input'),
    group = $('#group'),
    sheet = $('.page'),
    dialog = $('dialog');
  const groups = new Map(),
    palette = ['#4084e8', '#8d69d6', '#16a690', '#e69a31', '#ce697f', '#6487b8'];
  cards.forEach((c) => {
    c.group = c.group || '其他';
    groups.set(c.group, 1 + (groups.get(c.group) || 0));
  });
  const colors = new Map([...groups.keys()].map((k, j) => [k, palette[j % palette.length]]));
  group.add(new Option('全部主题', ''));
  for (const [name, count] of [...groups.entries()].sort((a, b) => b[1] - a[1]))
    group.add(new Option(name + '　' + count, name));
  let pool = cards,
    deck = cards,
    current,
    idx = 0;
  const positions = new Map();
  const meta = (c) => '<span class="meta">' + esc(c.group) + '</span>';
  const icon = (n) => '<svg aria-hidden="true" class="ic"><use href="#' + n + '"/></svg>';
  const thumbObserver = new IntersectionObserver(
    (entries) => {
      for (const entry of entries)
        if (entry.isIntersecting) {
          const el = entry.target,
            c = byId.get(el.dataset.key);
          thumbObserver.unobserve(el);
          if (!c) continue;
          if (c.chart) {
            const t = document.createElement('div');
            t.innerHTML = paint(c, true);
            const chart = t.querySelector('svg');
            if (chart) {
              chart.setAttribute('aria-hidden', 'true');
              chart.setAttribute('preserveAspectRatio', 'xMidYMid meet');
              el.append(chart);
            }
          } else {
            const tex = c.content.match(/\$\$\s*([^$]+?)\s*\$\$/)?.[1];
            if (tex) {
              const eq = document.createElement('span');
              eq.innerHTML = katex.renderToString(tex, {
                throwOnError: false,
                trust: false,
                displayMode: false,
                maxExpand: 1000,
                maxSize: 40,
              });
              el.append(eq);
              const scale = Math.min(1, el.clientWidth / eq.scrollWidth, el.clientHeight / eq.scrollHeight);
              if (scale < 0.63) {
                el.parentElement.classList.remove('visual');
                el.remove();
              } else eq.style.fontSize = scale * 0.97 + 'em';
            }
          }
        }
    },
    { rootMargin: '320px 0px' },
  );
  // Keep the whole deck available for search and random walks while painting the visible rows first.
  const batchSize = 40;
  let rendered = 0,
    nextBatch = 0;
  function library() {
    cancelAnimationFrame(nextBatch);
    const matches = search.value.trim() ? lookup(search.value) : cards;
    pool = matches.filter((c) => !group.value || group.value === c.group);
    $('.topic span').textContent = group.value || '全部主题';
    $('#walk').disabled = !pool.length;
    $('#empty').hidden = pool.length !== 0;
    $('#empty').textContent = '没有匹配的卡片';
    thumbObserver.disconnect();
    tiles.replaceChildren();
    rendered = 0;
    renderBatch();
  }
  function renderBatch(until = 0) {
    cancelAnimationFrame(nextBatch);
    const end = Math.min(pool.length, Math.max(until, rendered + batchSize));
    const frag = document.createDocumentFragment();
    for (; rendered < end; rendered++) {
      const c = pool[rendered];
      const b = document.createElement('button'),
        visual = c.chart || c.content.includes('$$');
      b.className = 'tile' + (visual ? ' visual' : '') + (c.title.length > 8 ? ' long' : '');
      b.style.setProperty('--accent', colors.get(c.group));
      b.dataset.id = c.id;
      b.setAttribute('aria-label', c.title);
      const first = c.content.split('\n')[0],
        excerpt = c.term && first.startsWith(c.term) ? first.slice(c.term.length).trim() : first;
      b.innerHTML =
        meta(c) +
        '<b>' +
        esc(c.title) +
        '</b><span class="excerpt">' +
        markdown.renderInline(excerpt) +
        '</span>';
      if (visual) {
        const holder = document.createElement('span');
        holder.className = 'thumb';
        holder.dataset.key = c.id;
        b.append(holder);
        thumbObserver.observe(holder);
      }
      frag.append(b);
    }
    tiles.append(frag);
    const more = rendered < pool.length;
    $('#total').textContent = more ? rendered + ' / ' + pool.length : pool.length + ' 张';
    if (more) nextBatch = requestAnimationFrame(() => renderBatch());
  }
  function filter() {
    library();
    shelf.scrollTop = 0;
  }
  let searchTimer;
  search.oninput = () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(filter, 120);
  };
  group.onchange = filter;
  let walking = false,
    press = null,
    sequence = 0;
  function plan(b, random) {
    const queue = random ? shuffled(pool, current) : pool;
    return {
      target: b,
      scope: pool,
      deck: queue,
      card: random ? queue[0] : byId.get(b.dataset.id),
      ticket: ++sequence,
    };
  }
  function payload(p) {
    return {
      id: p.card.id,
      ticket: p.ticket,
      walk: p.target === walk,
      ids: p.deck.map((c) => c.id),
      query: search.value,
    };
  }
  if (pane === 'shelf') {
    shelf.addEventListener(
      'pointerdown',
      (e) => {
        const target = e.target.closest('.tile,#walk');
        if (!target || !pool.length || !e.isPrimary) return;
        const p = (press = plan(target, target === walk));
        setTimeout(() => {
          if (press === p && p.scope === pool) send('warm', payload(p));
        }, 18);
      },
      { passive: true },
    );
    shelf.addEventListener('pointercancel', () => (press = null), { passive: true });
  }
  const walk = $('#walk');
  function shuffled(items, exclude) {
    const list = items.slice();
    for (let n = list.length - 1; n > 0; n--) {
      const pick = Math.floor(Math.random() * (n + 1));
      [list[n], list[pick]] = [list[pick], list[n]];
    }
    if (list.length > 1 && list[0] === exclude) [list[0], list[1]] = [list[1], list[0]];
    return list;
  }
  function startWalk() {
    if (!pool.length || busy || touch) return;
    if (current) {
      walking = true;
      deck = shuffled(pool, current);
      show(deck[0]);
      return;
    }
    selectTile(walk, true);
  }
  walk.onclick = startWalk;
  // Convert layout coordinates to the visible viewport, including keyboard and pinch offsets.
  function tileRect(tile) {
    const rect = tile.getBoundingClientRect();
    const v = window.visualViewport;
    const left = v?.offsetLeft || 0,
      top = v?.offsetTop || 0;
    const occluded =
      tile === walk
        ? 0
        : Math.max(0, shelf.querySelector('header').getBoundingClientRect().bottom - rect.top);
    return {
      x: rect.left - left,
      y: rect.top - top,
      width: rect.width,
      height: rect.height,
      occluded,
      viewport: v?.width || innerWidth,
    };
  }

  function selectTile(b, random = false) {
    if (current || busy || !pool.length) return;
    search.blur();
    origin = b;
    walking = random;
    // Reuse the exact shuffled order that was prepared on touch-down.
    const p = press?.target === b && press.scope === pool ? press : plan(b, random);
    press = null;
    send('open', { ...tileRect(b), ...payload(p) });
  }
  tiles.onclick = (e) => {
    const b = e.target.closest('.tile');
    if (b) selectTile(b);
  };
  search.onkeydown = (e) => {
    if (e.key === 'Enter') {
      clearTimeout(searchTimer);
      filter();
      search.blur();
      if (tiles.firstChild) selectTile(tiles.firstChild);
    }
  };
  function remember() {
    if (current)
      positions.set(current.id, {
        y: article.scrollTop,
        folds: [...article.querySelectorAll('details')].map((d) => d.open),
      });
  }
  // Hold a handful of previously rendered fragments, never the entire card library.
  const parts = new Map();
  function contentFor(c) {
    const key = JSON.stringify([c.id, innerWidth < 560, search.value]);
    if (!parts.has(key)) {
      const fragment = lesson(c, search.value, innerWidth < 560);
      if (parts.size >= 6) parts.delete(parts.keys().next().value);
      parts.set(key, fragment);
    }
    return parts.get(key);
  }
  let preloadTimer;
  function preload() {
    clearTimeout(preloadTimer);
    const anchor = current;
    const more = [deck[idx + 1], deck[idx - 1]].filter(Boolean);
    function warm() {
      if (!more.length || current !== anchor || touch || busy) return;
      contentFor(more.shift());
      if (more.length) preloadTimer = setTimeout(warm, 85);
    }
    preloadTimer = setTimeout(warm, 530);
  }
  function renderCard(article, c) {
    article.style.setProperty('--accent', colors.get(c.group));
    article.replaceChildren(contentFor(c).cloneNode(true));
    article.insertAdjacentHTML('afterbegin', meta(c));
    for (const a of article.querySelectorAll('a')) {
      const u = a.getAttribute('href') || '';
      if (/^https?:/i.test(u)) {
        a.target = '_blank';
        a.rel = 'noopener noreferrer';
      } else if (u.startsWith('personos-source:')) {
        const info = document.createElement('span');
        info.textContent = a.textContent.replace(/ ↗$/, '');
        a.replaceWith(info);
      }
    }
    const pos = positions.get(c.id);
    article.querySelectorAll('details').forEach((d, j) => {
      if (pos?.folds[j] !== undefined) d.open = pos.folds[j];
      d.addEventListener('toggle', () => {
        if (d.open) fitMath();
      });
    });
    article.scrollTop = pos?.y || 0;
  }
  function show(c, ready = null) {
    if (!c || busy) return;
    remember();
    current = c;
    if (!deck.includes(c)) {
      deck = cards;
      walking = false;
    }
    idx = deck.indexOf(c);
    $('#counter').innerHTML = (walking ? icon('shuffle') : '') + (idx + 1) + ' / ' + deck.length;
    $('#counter').setAttribute(
      'aria-label',
      (walking ? '随机漫步，' : '') + '第 ' + (idx + 1) + ' 张，共 ' + deck.length + ' 张',
    );
    const again = walking && idx === deck.length - 1;
    const next = $('#next');
    next.classList.toggle('again', again);
    next.setAttribute('aria-label', again ? '再来一轮' : '下一张');
    next.innerHTML = again ? icon('shuffle') + '再来一轮' : icon('chev');
    $('#prev').disabled = idx <= 0;
    next.disabled = !walking && idx + 1 >= deck.length;
    if (ready) {
      article.replaceChildren(...ready.childNodes);
      article.style.setProperty('--accent', colors.get(c.group));
    } else renderCard(article, c);
    fitMath();
    article.scrollTop = positions.get(c.id)?.y || 0;
    document.fonts.ready.then(() => {
      if (current === c) fitMath();
    });
    if (!preparing && !ready) send('position', { ticket: activeTicket, id: current.id, walk: walking });
    preload();
  }
  function back() {
    if (!dialog.open) send('close', { ticket: activeTicket });
  }
  $('#all').onclick = back;
  $('#prev').onclick = () => turn(-1);
  $('#next').onclick = () => (walking && idx === deck.length - 1 ? startWalk() : turn(1));
  article.addEventListener('click', (e) => {
    const link = e.target.closest('a[href^="#"]');
    if (!link) return;
    e.preventDefault();
    show(byId.get(link.getAttribute('href').slice(1)));
  });
  function choose(title, items) {
    $('dialog h2').textContent = title;
    const options = $('#options');
    options.replaceChildren();
    for (const [text, fn, active] of items) {
      const b = document.createElement('button');
      b.innerHTML = '<span>' + esc(text) + '</span>' + (active ? '<b>✓</b>' : icon('chev'));
      b.onclick = () => {
        dialog.close();
        fn();
      };
      options.append(b);
    }
    dialog.showModal();
    dialog.scrollTop = 0;
  }
  $('#dismiss').onclick = () => dialog.close();
  dialog.onclick = (e) => {
    if (e.target === dialog) {
      const r = dialog.getBoundingClientRect();
      if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom)
        dialog.close();
    }
  };
  $('#index').onclick = () => {
    const rows = [['从头阅读', () => (article.scrollTop = 0)]];
    const seen = new Set();
    for (const el of article.querySelectorAll(
      '.prose > :is(h2,details,.frame,figure),.prose > .math-block,.prose > blockquote h3,footer nav,.prose > .labelled',
    )) {
      const name = el.matches('.math-block')
        ? '计算公式'
        : el.matches('details')
          ? el.firstElementChild.textContent
          : el.matches('.frame,figure')
            ? el.querySelector('b')?.textContent
            : el.matches('nav')
              ? '对照阅读'
              : el.matches('.labelled')
                ? el.firstElementChild.textContent
                : el.textContent;
      if (!name || seen.has(name)) continue;
      seen.add(name);
      rows.push([
        name,
        () => {
          if (el.matches('details')) el.open = true;
          fitMath();
          article.scrollTop += el.getBoundingClientRect().top - article.getBoundingClientRect().top - 16;
        },
      ]);
    }
    choose(current.title, rows);
  };
  $('#type').onclick = () => {
    let px = parseInt(getComputedStyle(article).fontSize);
    choose(
      '正文字号',
      [15, 16, 17, 18, 20, 22].map((n) => [
        n + ' 磅',
        () => {
          const before = article.scrollTop / Math.max(1, article.scrollHeight - article.clientHeight);
          article.style.setProperty('--size', n + 'px');
          fitMath();
          article.scrollTop = before * (article.scrollHeight - article.clientHeight);
        },
        n === px,
      ]),
    );
  };
  document.addEventListener('keydown', (e) => {
    if (dialog.open || /INPUT|SELECT/.test(e.target.tagName) || !current) return;
    if (e.key === 'ArrowLeft') turn(-1);
    if (e.key === 'ArrowRight') turn(1);
    if (e.key === 'Escape') back();
  });
  function pageAt(dir) {
    const c = deck[idx + dir];
    if (neighbor?.c === c) return;
    neighbor?.box.remove();
    neighbor = null;
    if (!c) return;
    const box = document.createElement('section');
    box.className = 'page neighbor';
    box.inert = true;
    const body = document.createElement('article');
    body.style.setProperty('--size', article.style.getPropertyValue('--size'));
    box.append(body);
    main.append(box);
    renderCard(body, c);
    neighbor = { c, box, body };
  }
  function pageOffset(dx, dir, w) {
    sheet.style.transform = 'translate3d(' + dx + 'px,0,0)';
    if (neighbor) neighbor.box.style.transform = 'translate3d(' + (dx + dir * w) + 'px,0,0)';
  }
  let finishPage = null;
  function settlePage(dir, dx, w, commit) {
    // Publish the committed page before the slide ends, so an immediate edge swipe lands there.
    if (commit && neighbor) send('position', { ticket: activeTicket, id: neighbor.c.id, walk: walking });
    const target = commit ? -dir * w : 0;
    const duration = 210 + (100 * Math.abs(target - dx)) / w;
    const slide = (box, offset) =>
      box.animate(
        [dx, target].map((x) => ({ transform: 'translate3d(' + (x + offset) + 'px,0,0)' })),
        { duration, easing: 'cubic-bezier(.2,.8,.22,1)', fill: 'both' },
      );
    busy = true;
    const list = [slide(sheet, 0)];
    if (neighbor) list.push(slide(neighbor.box, dir * w));
    const finish = () => {
      if (finishPage !== finish) return;
      finishPage = null;
      busy = false;
      if (commit && neighbor) show(neighbor.c, neighbor.body);
      list.forEach((a) => a.cancel());
      neighbor?.box.remove();
      neighbor = null;
      sheet.style.removeProperty('transform');
    };
    finishPage = finish;
    list[0].finished.then(finish, finish);
  }
  function turn(dir) {
    finishPage?.();
    if (!current || touch || !deck[idx + dir]) return;
    if (reduce.matches) {
      show(deck[idx + dir]);
      return;
    }
    pageAt(dir);
    settlePage(dir, 0, main.clientWidth, true);
  }
  function startTouch(e) {
    if (touch || e.touches.length > 1) {
      endTouch(e, true);
      return;
    }
    if (dialog.open || !current || e.touches.length !== 1 || visualViewport?.scale > 1.01) return;
    // UIKit owns both edge gestures. Let tables and equations scroll horizontally.
    const { clientX: x, clientY: y } = e.touches[0],
      w = stage.offsetWidth;
    if (
      x <= 26 ||
      x >= w - 26 ||
      !sheet.contains(e.target) ||
      e.target.closest('a,.equation,summary,pre,table,button')
    )
      return;
    finishPage?.();
    touch = { x, y, w, kind: 'pending', dx: 0, dy: 0, v: 0, last: performance.now() };
  }
  function moveTouch(e) {
    const t = touch;
    if (!t || e.touches.length !== 1) return;
    const dx = e.touches[0].clientX - t.x,
      dy = e.touches[0].clientY - t.y;
    if (t.kind === 'pending') {
      if (Math.abs(dx) < 5 && Math.abs(dy) < 5) return;
      if (!e.cancelable || Math.abs(dx) < 1.2 * Math.abs(dy) || window.getSelection()?.toString()) {
        touch = null;
        return;
      }
      t.kind = 'page';
    }
    if (e.cancelable) e.preventDefault();
    const now = performance.now();
    t.v = (0.55 * (dx - t.dx)) / Math.max(5, now - t.last) + 0.45 * t.v;
    t.last = now;
    t.dx = dx;
    t.dy = dy;
    t.dir = dx <= 0 ? 1 : -1;
    if (!reduce.matches) {
      pageAt(t.dir);
      t.travel = neighbor ? dx : dx * 0.17;
      pageOffset(t.travel, t.dir, t.w);
    }
  }
  function endTouch(e, cancel = false) {
    const t = touch;
    touch = null;
    if (!t || t.kind === 'pending') return;
    if (e.cancelable) e.preventDefault();
    const v = performance.now() - t.last < 100 ? t.v : 0;
    const w = main.clientWidth;
    const accept =
      !cancel && Math.abs(t.dx) > 14 && -(t.dx + v * 150) * t.dir > w * 0.22 && !!deck[idx + t.dir];
    if (reduce.matches) {
      if (accept) show(deck[idx + t.dir]);
      return;
    }
    settlePage(t.dir, t.travel, w, accept);
  }
  stage.addEventListener('touchstart', startTouch, { passive: true });
  stage.addEventListener('touchmove', moveTouch, { passive: false });
  stage.addEventListener('touchend', (e) => endTouch(e), { passive: false });
  stage.addEventListener('touchcancel', (e) => endTouch(e, true), { passive: true });
  window.addEventListener('resize', () => {
    if (touch) endTouch({}, true);
    if (current && !preparing) fitMath();
  });

  if (isDetail) {
    stage.hidden = false;
    window.prepareReading = (payload) => {
      preparing = true;
      finishPage?.();
      touch = null;
      neighbor?.box.remove();
      neighbor = null;
      sheet.style.removeProperty('transform');
      if (dialog.open) dialog.close();
      activeTicket = payload.ticket;
      remember();
      current = null;
      deck = payload.ids.map((id) => byId.get(id)).filter(Boolean);
      pool = deck;
      search.value = payload.query;
      walking = payload.walk;
      show(byId.get(payload.id));
      preparing = false;
      return current?.id;
    };
    send('ready');
  } else {
    library();
    requestAnimationFrame(() => send('ready'));
    window.shelfPosition = (id, random, reveal = false) => {
      if (reveal && !random && rendered < pool.length) {
        const index = pool.indexOf(byId.get(id));
        if (index >= rendered) renderBatch(index + 1);
      }
      const tile = random ? walk : tiles.querySelector('[data-id="' + CSS.escape(id) + '"]') || origin;
      if (!tile) return null;
      if (reveal && !random) {
        const b = tile.getBoundingClientRect(),
          top = shelf.querySelector('header').getBoundingClientRect().bottom + 8;
        if (b.top < top || b.bottom > shelf.clientHeight - 8)
          shelf.scrollTop += (b.top + b.bottom - top - shelf.clientHeight) / 2;
      }
      return tileRect(tile);
    };
    window.closedReading = () => {
      origin = null;
      walking = false;
    };
  }
};
