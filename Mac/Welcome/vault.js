'use strict';

// A single camera and left hinge are baked into the transparent frames.
// Keep only the start of the swing ready while the user reads the page.
const lastVaultFrame = 36;
const vaultFrame = n => 'images/vault/'+String(n).padStart(2,'0')+'.webp';
function vaultArt() {
  const frame = details.verified ? lastVaultFrame : 0;
  return '<div class="vault-art" aria-hidden="true"><img alt="" draggable="false" '+
    (frame ? 'class="vault-open" ' : '')+'src="'+vaultFrame(frame)+'"></div>';
}
function bufferVault(viewport, frame) {
  const frames = viewport.frames;
  for (let i = frame + 1; i <= Math.min(frame + 6, lastVaultFrame); i++) {
    if (frames.has(i)) continue;
    const image = new Image();
    image.alt = '';
    image.draggable = false;
    image.src = vaultFrame(i);
    frames.set(i,image);
  }
  for (const i of frames.keys()) if (i <= frame) frames.delete(i);
}
function positionVault(art, animate=false) {
  const viewport = art.querySelector('.vault-art');
  const reduced = matchMedia('(prefers-reduced-motion:reduce)').matches;
  if (art.dataset.vault!=='open') {
    if (!reduced) {
      viewport.frames = new Map();
      bufferVault(viewport,0);
    }
    return;
  }
  function finish() {
    const image = viewport.frames?.get(lastVaultFrame) || viewport.querySelector('img');
    image.src = vaultFrame(lastVaultFrame);
    image.className = 'vault-open';
    viewport.replaceChildren(image);
    delete viewport.frames;
  }
  if (!animate || reduced || !viewport.frames) { finish(); return; }
  const start = performance.now();
  let previous = 0;
  function draw(now) {
    if (!art.isConnected) return;
    const frame = Math.floor((now-start)*lastVaultFrame/910);
    if (frame >= lastVaultFrame) { finish(); return; }
    if (frame > previous) {
      const image = viewport.frames.get(frame);
      if (image?.complete && image.naturalWidth) viewport.replaceChildren(image);
      bufferVault(viewport,frame);
      previous = frame;
    }
    requestAnimationFrame(draw);
  }
  requestAnimationFrame(draw);
}
