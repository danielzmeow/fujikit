'use strict';

(() => {
  const exchange = RecipeExchangeV1;
  const byID = id => document.getElementById(id);
  const form = byID('builder');
  const preset = byID('preset');
  const pasted = byID('pasted');
  const preview = byID('preview');
  const status = byID('status');
  const feedback = byID('feedback');
  const controls = {};
  const steppers = {};
  const drafts = [];
  const groups = [
    ['Film', [['name', 'Recipe name'], ['film_sim', 'Film simulation'], ['dynamic_range', 'Dynamic range']]],
    ['White balance', [['white_balance', 'Mode'], ['kelvin', 'Kelvin'], ['wb_shift_r', 'Red shift'], ['wb_shift_b', 'Blue shift']]],
    ['Tone & color', [['highlight', 'Highlight'], ['shadow', 'Shadow'], ['color', 'Color'], ['grain', 'Grain'],
      ['color_chrome', 'Color Chrome'], ['color_chrome_fx_blue', 'FX Blue']]],
    ['Detail', [['sharpness', 'Sharpness'], ['noise_reduction', 'Noise reduction'], ['clarity', 'Clarity']]],
    ['Notes', [['why', 'When to use this look (optional)']]]
  ];

  function element(tag, text, style) {
    const node = document.createElement(tag);
    if (text !== undefined) node.textContent = text;
    if (style) node.className = style;
    return node;
  }
  function button(text, action, style) {
    const node = element('button', text, style);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  }
  function field(key, title) {
    const spec = exchange.rule(key);
    const wrap = element('div', undefined, 'field');
    const label = element('label', title);
    label.htmlFor = key;
    let control;
    let stepper;
    if (key === 'name' || key === 'why') {
      control = element(key === 'name' ? 'input' : 'textarea');
      control.maxLength = key === 'name' ? 100 : 500;
      control.required = key === 'name';
      wrap.classList.add('wide');
    } else if (key === 'kelvin') {
      control = element('input');
      Object.assign(control, { type: 'number', min: '2500', max: '10000', step: '10', required: true });
      control.inputMode = 'numeric';
      control.setAttribute('aria-describedby', 'kelvin-help');
      const help = element('span', '2,500–10,000 K in steps of 10');
      help.id = 'kelvin-help';
      label.append(help);
    } else {
      control = element('select');
      if (spec.enum) spec.enum.forEach(item => control.add(new Option(item, item)));
      else {
        for (let n = spec.minimum; n <= spec.maximum; n += (spec.multipleOf ?? 1)) {
          control.add(new Option(n > 0 ? '+' + n : String(n), String(n)));
        }
        stepper = element('div', undefined, 'stepper');
        const change = delta => {
          control.selectedIndex += delta;
          control.dispatchEvent(new Event('input', {bubbles: true}));
        };
        const less = button('−', () => change(-1));
        const more = button('+', () => change(1));
        less.setAttribute('aria-label', 'Decrease ' + title);
        more.setAttribute('aria-label', 'Increase ' + title);
        stepper.append(less, control, more);
        steppers[key] = () => {
          less.disabled = control.selectedIndex <= 0;
          more.disabled = control.selectedIndex >= control.length - 1;
        };
      }
    }
    control.name = control.id = key;
    wrap.append(label, stepper || control);
    controls[key] = control;
    return wrap;
  }

  groups.forEach(([title, items], i) => {
    const fieldset = element('fieldset');
    const legend = element('legend');
    legend.append(element('span', '0' + (i + 1), 'number'), title);
    const grid = element('div', undefined, 'grid');
    for (const [key, title] of items) grid.append(field(key, title));
    fieldset.append(legend, grid);
    byID('fields').append(fieldset);
  });

  // A fixed set of published reference images. File and recipe contents never enter URLs.
  const films = exchange.rule('film_sim').enum;
  const pictures = new Map();
  const stage = byID('stage');
  const original = byID('original');
  let comparing = false;
  let photo;
  function pictureState() {
    const camera = pictures.get('camera');
    if (!photo || !camera) return;
    const ready = photo.complete && photo.naturalWidth > 0;
    const failed = photo.complete && !ready;
    original.disabled = !ready || !camera.complete || !camera.naturalWidth;
    const split = comparing && !original.disabled;
    stage.setAttribute('aria-busy', String(!photo.complete));
    stage.classList.toggle('unavailable', failed);
    stage.classList.toggle('comparing', split);
    photo.hidden = failed;
    camera.hidden = byID('split').hidden = !split;
    original.setAttribute('aria-pressed', String(split));
    original.querySelector('span').textContent = split ? 'Done' : 'Compare';
    byID('disclaimer').textContent = split ?
      'Slide to compare. Camera Provia on the left, approximate base film on the right.' :
      'Approximate base film only. Adjustments won’t change this photo.';
  }
  function showPhoto() {
    const selection = controls.film_sim.value;
    if (photo !== pictures.get(selection)) {
      if (photo) photo.hidden = true;
      photo = pictures.get(selection);
    }
    pictureState();
    byID('film').textContent = selection;
    byID('index').textContent = String(films.indexOf(selection) + 1).padStart(2, '0') + ' / ' + films.length;
  }
  for (const name of ['camera', ...films]) {
    const image = element('img');
    image.alt = 'Stone church façade photographed on an X100VI, ' +
      (name === 'camera' ? 'camera Provia' : name + ' approximation');
    image.hidden = true;
    image.decoding = 'async';
    image.addEventListener('load', pictureState);
    image.addEventListener('error', pictureState);
    if (name === 'camera') image.className = 'camera';
    image.src = '../looks/' + name.toLowerCase().replace(/[ +]/g, '-') + '.jpg';
    pictures.set(name, image);
    stage.append(image);
  }
  stage.append(element('p', 'Reference photo unavailable. You can still edit and export this recipe.', 'offline'));
  const wipe = byID('wipe');
  function position() {
    stage.style.setProperty('--split', wipe.value + '%');
  }
  wipe.addEventListener('input', position);
  original.addEventListener('click', () => {
    comparing = !comparing;
    if (comparing) { wipe.value = '50'; position(); }
    showPhoto();
    if (comparing) wipe.focus({preventScroll:true});
  });
  wipe.addEventListener('keydown', event => {
    if (event.key !== 'Escape') return;
    comparing = false;
    showPhoto();
    original.focus({preventScroll:true});
  });

  function browse(delta) {
    const control = controls.film_sim;
    control.selectedIndex = (control.selectedIndex + delta + films.length) % films.length;
    control.dispatchEvent(new Event('input', {bubbles:true}));
  }
  byID('prev').addEventListener('click', () => browse(-1));
  byID('next').addEventListener('click', () => browse(1));
  byID('browse').addEventListener('keydown', e => {
    if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
    e.preventDefault();
    browse(e.key === 'ArrowLeft' ? -1 : 1);
  });

  function jsonView(show) {
    byID('reference').hidden = show;
    byID('text-view').hidden = !show;
    byID('photo-tab').setAttribute('aria-pressed', String(!show));
    byID('json-tab').setAttribute('aria-pressed', String(show));
    byID('browse').hidden = show;
  }
  byID('photo-tab').addEventListener('click', () => jsonView(false));
  byID('json-tab').addEventListener('click', () => jsonView(true));

  function startingValues(look) {
    return Object.fromEntries(Object.keys(controls).map(key =>
      [key, String(key === 'kelvin' ? look.kelvin || 5500 : look[key] ?? '').replace(/\r\n?/g, '\n')]));
  }
  function addDraft(look, label) {
    const initial = startingValues(look);
    preset.add(new Option(label, String(drafts.length)));
    drafts.push({initial, values: {...initial}, original: look});
  }
  exchange.presets.forEach(look => addDraft(look, look.name));

  function selectDraft(reset) {
    const draft = drafts[preset.selectedIndex];
    if (reset) draft.values = {...draft.initial};
    for (const [key, control] of Object.entries(controls)) control.value = draft.values[key];
    comparing = false;
    update();
  }

  function importLook(look) {
    if (look.name.length > 100 || (look.why || '').length > 500 || /[\n\r]/.test(look.name)) {
      feedback.textContent = 'Shorten the name to one line of 100 characters and notes to 500 to edit a copy.';
      return;
    }
    addDraft(look, 'Imported · ' + (look.name || 'Untitled'));
    preset.selectedIndex = drafts.length - 1;
    jsonView(false);
    selectDraft(false);
    mode(false);
    byID('create').focus({preventScroll:true});
    byID('main').scrollIntoView();
  }

  function showArchive(doc) {
    const { recipe, extras } = doc;
    const contents = byID('contents');
    byID('summary').textContent = 'Recipe Archive v2 · Download keeps the complete archive.';
    contents.append(element('h3', recipe.name || 'Untitled'),
      element('p', [recipe.film_sim, extras.white_balance ?? recipe.white_balance,
        extras.dynamic_range ?? recipe.dynamic_range].join(' · '), 'note'));
    const edit = button('Edit a v1 copy', () => importLook(recipe), 'link');
    const changes = Object.entries(extras);
    if (changes.length) {
      const names = {
        white_balance: 'White balance', dynamic_range: 'Dynamic range',
        smooth_skin: 'Smooth Skin', d_range_priority: 'D-Range Priority',
        mono_wc: 'Monochrome warm / cool', mono_mg: 'Monochrome magenta / green',
      };
      const list = element('ul');
      for (const [key, value] of changes) {
        const fallback = Object.hasOwn(recipe, key) ? recipe[key] : 'omitted';
        list.append(element('li', names[key] + ' · ' + value + ' → ' + fallback));
      }
      const label = element('label');
      const consent = element('input');
      consent.type = 'checkbox';
      label.append(consent, ' Make a v1 copy with these changes');
      edit.disabled = true;
      consent.addEventListener('change', () => { edit.disabled = !consent.checked; });
      contents.append(element('p', 'The v1 copy would change or drop these settings.'), list, label);
    }
    contents.append(edit);
  }

  function listContents({kind, doc}) {
    if (kind === 'archive') return showArchive(doc);
    const looks = kind === 'recipe' ? [doc] : kind === 'list' ? doc : doc.looks;
    const labels = {recipe:'Recipe', list:'Recipe list', day_plan:'Day plan', moment_plan:'Moment plan'};
    byID('summary').textContent = labels[kind] + ' · ' + looks.length + (looks.length === 1 ? ' look' : ' looks');
    const contents = byID('contents');
    for (const [i, look] of looks.entries()) {
      const row = element('div', undefined, 'entry');
      const title = element('div');
      const name = look.name.length > 100 ? look.name.slice(0,100) + '…' : look.name || 'Untitled';
      title.append(element('h3', name), element('p', look.film_sim + ' · ' + look.dynamic_range, 'note'));
      const edit = button('Edit a copy', () => importLook(look), 'link');
      edit.setAttribute('aria-label', 'Edit a copy of look ' + (i+1) + ', ' + look.name.slice(0,100));
      row.append(title, edit);
      contents.append(row);
    }
    byID('extract-help').hidden = false;
  }

  function update() {
    feedback.textContent = '';
    controls.kelvin.disabled = controls.white_balance.value !== 'Kelvin';
    controls.kelvin.parentNode.hidden = controls.kelvin.disabled;
    const checking = form.hidden;
    const empty = checking && !pasted.value.trim();
    if (checking) {
      byID('contents').replaceChildren();
      byID('extract-help').hidden = true;
      byID('summary').textContent = empty ? 'Open a file or try the sample pack to inspect its settings.' :
        'Fix the JSON to inspect the looks inside.';
    } else {
      const {initial, values} = drafts[preset.selectedIndex];
      let dirty = false;
      for (const [key, control] of Object.entries(controls)) {
        values[key] = control.value;
        const changed = values[key] !== initial[key];
        dirty ||= changed;
        control.closest('.field').classList.toggle('changed', changed && !control.disabled);
      }
      byID('reset').disabled = !dirty;
      Object.values(steppers).forEach(fn => fn());
      showPhoto();
    }
    try {
      if (checking && fileIssue) throw Error(fileIssue);
      const text = checking ? (openedText ?? pasted.value) :
        exchange.build(Object.fromEntries(new FormData(form)), drafts[preset.selectedIndex].original);
      const review = exchange.inspect(text);
      if (checking) listContents(review);
      const archive = review.kind === 'archive';
      status.textContent = archive ? 'Valid Recipe Archive v2' :
        'Valid v1 JSON · ' + review.count + (review.count === 1 ? ' look' : ' looks');
      status.className = 'valid';
      preview.textContent = checking ? '' : text;
      preview.hidden = checking;
      byID('invalid').hidden = true;
      byID('download').disabled = byID('copy').disabled = false;
      return { text, archive };
    } catch (e) {
      if (checking && fileIssue) {
        byID('summary').textContent = pasted.value ?
          'The previous text is unchanged. Edit it to check again or open another file.' :
          'Open another file or paste JSON to check it.';
      }
      status.textContent = empty && !fileIssue ? 'Waiting for JSON' : e.message;
      status.className = empty && !fileIssue ? '' : 'error';
      preview.textContent = '';
      preview.hidden = true;
      byID('invalid').hidden = false;
      byID('download').disabled = byID('copy').disabled = true;
      return null;
    }
  }

  function mode(checking) {
    revision++;
    form.hidden = checking;
    byID('checker').hidden = !checking;
    byID('switcher').hidden = checking;
    byID('inspector').hidden = !checking;
    byID('reference').hidden = checking || byID('photo-tab').getAttribute('aria-pressed') === 'false';
    byID('text-view').hidden = checking || byID('json-tab').getAttribute('aria-pressed') === 'false';
    byID('create').setAttribute('aria-pressed', String(!checking));
    byID('check').setAttribute('aria-pressed', String(checking));
    update();
  }

  // A textarea normalizes CRLF. Keep the original bytes for unedited exports.
  let openedText;
  let revision = 0;
  let fileIssue = '';
  async function readFile(file) {
    if (!file) return;
    const current = ++revision;
    // Keep the previous file disabled even if switching modes cancels this read.
    fileIssue = 'File loading was interrupted. Open the file again.';
    byID('download').disabled = byID('copy').disabled = true;
    byID('contents').replaceChildren();
    byID('extract-help').hidden = true;
    byID('summary').textContent = 'Reading file…';
    status.className = '';
    status.textContent = '';
    feedback.textContent = '';
    try {
      if (file.size > 1048576) throw Error('Keep the file at or below 1 MiB.');
      const bytes = await file.arrayBuffer();
      if (current !== revision || !form.hidden) return;
      openedText = new TextDecoder('utf-8', {fatal:true, ignoreBOM:true}).decode(bytes);
      pasted.value = openedText;
      fileIssue = '';
      update();
      pasted.focus({preventScroll:true});
      pasted.setSelectionRange(0,0);
      pasted.scrollTop = 0;
    } catch (e) {
      if (current !== revision || !form.hidden) return;
      fileIssue = e instanceof TypeError ?
        'Choose a UTF-8 JSON file.' : 'Cannot open this file. ' + e.message;
      update();
    }
  }
  byID('create').addEventListener('click', () => mode(false));
  byID('check').addEventListener('click', () => mode(true));
  byID('open').addEventListener('click', () => byID('file').click());
  byID('file').addEventListener('change', event => {
    readFile(event.target.files[0]);
    event.target.value = '';
  });
  pasted.addEventListener('dragover', e => {
    if (!e.dataTransfer.types.includes('Files')) return;
    e.preventDefault();
    pasted.classList.add('drag');
  });
  pasted.addEventListener('dragleave', () => pasted.classList.remove('drag'));
  pasted.addEventListener('drop', e => {
    if (!e.dataTransfer.files.length) return;
    e.preventDefault();
    pasted.classList.remove('drag');
    readFile(e.dataTransfer.files[0]);
  });
  byID('example').addEventListener('click', () => {
    revision++;
    fileIssue = '';
    openedText = undefined;
    pasted.value = JSON.stringify(exchange.presets, null, 2);
    update();
    pasted.focus({preventScroll:true});
    pasted.setSelectionRange(0,0);
    pasted.scrollTop = 0;
  });
  form.addEventListener('submit', event => event.preventDefault());
  form.addEventListener('input', event => {
    if (event.target === preset) return;
    update();
  });
  pasted.addEventListener('input', () => { revision++; openedText = undefined; fileIssue = ''; update(); });
  preset.addEventListener('change', () => selectDraft(false));
  byID('reset').addEventListener('click', () => selectDraft(true));
  byID('copy').addEventListener('click', async () => {
    const file = update();
    if (!file) return;
    try {
      await navigator.clipboard.writeText(file.text);
      feedback.textContent = 'Copied to the clipboard.';
    } catch {
      if (form.hidden) {
        pasted.select();
      } else {
        jsonView(true);
        const selection = window.getSelection();
        const range = document.createRange();
        range.selectNodeContents(preview);
        selection.removeAllRanges();
        selection.addRange(range);
      }
      feedback.textContent = 'Text selected. Use your device’s Copy command.';
    }
  });
  byID('download').addEventListener('click', () => {
    const file = update();
    if (!file) return;
    const url = URL.createObjectURL(exchange.download(file.text, {archive: file.archive}));
    const link = document.createElement('a');
    link.href = url;
    link.download = file.archive ? 'fujikit-archive-v2.json' : 'fujikit-recipe.json';
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 30000);
    feedback.textContent = 'Download requested · ' + link.download;
  });
  selectDraft(false);
  byID('tool').hidden = false;
})();
