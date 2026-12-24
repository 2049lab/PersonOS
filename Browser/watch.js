// Observe changes only on the AI origins individually enabled in settings.
(() => {
  if (globalThis.personOSWatching || window !== top) return;
  globalThis.personOSWatching = true;
  let timer;
  function schedule() {
    clearTimeout(timer);
    if (document.hidden) return;
    timer = setTimeout(async () => {
      if (document.hidden) return;
      try {
        const result = await chrome.runtime.sendMessage({ op: 'threadChanged' });
        if (result?.value?.inactive) stop();
      } catch { stop(); }
    }, 2400);
  }
  const observer = new MutationObserver(schedule);
  function stop() {
    observer.disconnect();
    document.removeEventListener('visibilitychange', schedule);
    clearTimeout(timer);
    globalThis.personOSWatching = false;
  }
  observer.observe(document.body, {
    subtree: true, childList: true, characterData: true, attributes: true,
    attributeFilter: ['aria-busy', 'aria-label', 'aria-hidden', 'hidden', 'title',
      'data-is-streaming', 'data-streaming', 'data-testid', 'class']
  });
  document.addEventListener('visibilitychange', schedule);
  schedule();
})();
