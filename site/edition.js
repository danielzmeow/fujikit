'use strict';
(() => {
  const frames = [
    ['iss022e005258', 'Repeating sand ridges', 1],
    ['iss036e032513', 'Clouds over blue water', 2],
    ['iss037e026714', 'Mountains at dusk', 2],
    ['iss039e012272', 'Turquoise banks', 3],
    ['iss039e012534', 'Snow behind clouds', 4]
  ];
  const names = { source: 'Original', spread: 'Spread', carousel: 'Carousel', story: 'Story' };
  const byId = id => document.getElementById(id);
  const controls = byId('formats');
  const buttons = [...controls.querySelectorAll('button')];
  const proof = byId('proof');
  const page = byId('page');
  const arrows = document.querySelector('.arrows');
  const picks = document.querySelector('.picks');
  const thumbs = [...picks.querySelectorAll('button')];
  let i = 3, mode = 'spread';

  function draw() {
    const [nasa, title, spread] = frames[i];
    const n = String(i + 1).padStart(2, '0');
    const paths = {
      spread: 'spreads/print-' + spread + '.jpg', source: 'photographs/' + nasa + '.jpg',
      carousel: 'Carousel/' + n + '.jpg', story: 'Stories/' + n + '.jpg'
    };
    const book = mode === 'spread';
    const label = book && spread === 2 ? 'Blue water and mountains at dusk' : title;
    const description = names[mode] + ' ' + (book ? spread : i + 1) + ' of ' + (book ? 4 : 5) + ' · ' + label;
    thumbs.forEach((thumb, index) => {
      thumb.setAttribute('aria-pressed', String(index === i));
    });
    proof.alt = description;
    proof.src = page.href = 'demo/' + paths[mode];
    byId('caption').textContent = description;
    for (const button of buttons) button.setAttribute('aria-pressed', String(mode === button.dataset.mode));
  }

  function step(direction) {
    const previous = frames[i][2];
    do { i = (i + direction + frames.length) % frames.length; }
    while (mode === 'spread' && frames[i][2] === previous);
    draw();
  }
  for (const button of buttons) {
    button.addEventListener('click', () => { mode = button.dataset.mode; draw(); });
  }
  thumbs.forEach((thumb, index) => {
    thumb.addEventListener('click', () => {
      i = index;
      draw();
    });
  });
  let touch;
  page.addEventListener('touchstart', event => {
    touch = event.touches.length === 1 ? event.touches[0] : undefined;
  }, { passive: true });
  page.addEventListener('touchend', event => {
    if (!touch || event.touches.length || !event.changedTouches.length) return;
    const end = event.changedTouches[0];
    const dx = end.clientX - touch.clientX;
    const dy = end.clientY - touch.clientY;
    touch = undefined;
    if (Math.abs(dx) < 45 || Math.abs(dx) < Math.abs(dy) * 2) return;
    if (event.cancelable) event.preventDefault();
    step(dx < 0 ? 1 : -1);
  }, { passive: false });
  byId('back').addEventListener('click', () => step(-1));
  byId('next').addEventListener('click', () => step(1));
  document.querySelector('figure').addEventListener('keydown', event => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (['ArrowLeft', 'ArrowRight'].includes(event.key)) {
      event.preventDefault();
      step(event.key === 'ArrowLeft' ? -1 : 1);
    }
  });
  controls.hidden = arrows.hidden = picks.hidden = false;
  draw();
})();
