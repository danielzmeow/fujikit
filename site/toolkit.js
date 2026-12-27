'use strict';
(() => {
  const ports = document.getElementById('ports');
  const note = document.getElementById('port-note');
  const descriptions = {
    'USB': note.textContent,
    'Wi-Fi': 'Browse the camera’s gallery and resume a photo transfer after an interruption.',
    'Bluetooth': 'Back up camera settings. Pairing steps vary with the firmware version.'
  };
  const buttons = ports.querySelectorAll('button');
  for (const button of buttons) {
    button.addEventListener('click', () => {
      for (const port of buttons) port.setAttribute('aria-pressed', String(port === button));
      note.textContent = descriptions[button.dataset.port];
    });
  }
  ports.hidden = false;

  if (!navigator.clipboard?.writeText) return;
  for (const example of document.querySelectorAll('pre')) {
    const copy = document.createElement('button');
    const code = example.querySelector('code');
    copy.type = 'button';
    copy.textContent = 'Copy';
    copy.setAttribute('aria-live', 'polite');
    let timer;
    copy.addEventListener('click', async () => {
      clearTimeout(timer);
      try {
        await navigator.clipboard.writeText(code.textContent);
        copy.textContent = 'Copied';
      } catch {
        const range = document.createRange();
        range.selectNodeContents(code);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        copy.textContent = 'Selected';
      }
      timer = setTimeout(() => { copy.textContent = 'Copy'; }, 2000);
    });
    example.appendChild(copy);
  }
})();
