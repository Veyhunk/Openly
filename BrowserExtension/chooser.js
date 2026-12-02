'use strict';

globalThis.OpenlyChooser = (() => {
  const css = `
    :host {
      all: initial;
      color-scheme: light dark;
      --surface: #fff;
      --inset: #f4f7fb;
      --text: #16233a;
      --muted: #47566c;
      --border: #d8e0eb;
      --accent: #174ab5;
      --selected: #edf4ff;
      --selected-border: #a9c4f4;
      --focus: #2563eb;
      --shadow: 0 18px 46px #17253d33, 0 4px 12px #17253d1a;
      position: fixed;
      inset: 0;
      z-index: 2147483647;
      pointer-events: none;
      font: 14px/1.5 system-ui, sans-serif;
      color: var(--text);
    }
    @media (prefers-color-scheme: dark) {
      :host {
        --surface: #172131;
        --inset: #202d40;
        --text: #edf3fc;
        --muted: #b4c2d6;
        --border: #40516a;
        --accent: #bdd5ff;
        --selected: #213954;
        --selected-border: #5779a8;
        --focus: #94baff;
        --shadow: 0 18px 46px #0008, 0 4px 12px #0005;
      }
    }
    *, *::before, *::after { box-sizing: border-box; }
    .panel, dialog {
      pointer-events: auto;
      background: var(--surface);
      border: 1px solid var(--border);
      color: var(--text);
      border-radius: 14px;
    }
    .panel {
      position: absolute;
      width: min(396px, calc(100vw - 16px));
      max-height: calc(100dvh - 16px);
      overflow: auto;
      padding: 12px;
      container-type: inline-size;
      box-shadow: var(--shadow);
    }
    header, .destination-heading, footer, .actions {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
    }
    h2 { font-size: 16px; line-height: 1.25; margin: 0; letter-spacing: -.015em; }
    button, textarea { font: inherit; }
    button {
      min-height: 44px;
      border: 1px solid transparent;
      border-radius: 10px;
      background: transparent;
      color: inherit;
      cursor: pointer;
      padding: 5px 10px;
      transition: background-color .15s ease;
    }
    button:hover { background: var(--inset); }
    button:focus-visible, textarea:focus-visible, input:focus-visible {
      outline: 2px solid var(--focus);
      outline-offset: 2px;
    }
    button:disabled { cursor: default; opacity: .55; }
    .close { width: 44px; font-size: 22px; color: var(--muted); margin: -8px -6px -8px 0; }
    .destination {
      margin: 10px 0;
      border: 1px solid var(--border);
      border-radius: 12px;
      background: var(--inset);
      padding: 0 8px 5px;
      min-width: 0;
    }
    .destination label {
      color: var(--muted);
      font-size: 12px;
      font-weight: 700;
      overflow-wrap: anywhere;
    }
    .copy { flex: none; min-height: 34px; color: var(--accent); font-size: 12px; font-weight: 700; }
    .copy:hover { background: var(--surface); }
    .address {
      display: block;
      width: 100%;
      border: 0;
      resize: none;
      padding: 0;
      background: transparent;
      color: var(--text);
      font: 12px/1.5 ui-monospace, monospace;
      overflow-wrap: anywhere;
    }
    .options { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; }
    @container (max-width: 290px) { .options { grid-template-columns: 1fr; } }
    details { margin-top: 4px; }
    summary {
      min-height: 44px;
      padding: 11px 6px;
      color: var(--muted);
      cursor: pointer;
    }
    summary:focus-visible { outline: 2px solid var(--focus); outline-offset: 2px; }
    .targets { display: grid; gap: 6px; }
    .target-label { margin: 8px 0 0; color: var(--muted); font-size: 12px; }
    .target-button { width: 100%; border-color: var(--border); text-align: start; overflow-wrap: anywhere; }
    .choice {
      display: grid;
      grid-template-columns: 16px minmax(0, 1fr);
      align-items: center;
      gap: 6px;
      width: 100%;
      border-color: var(--border);
      font-weight: 600;
      font-size: 13px;
      padding: 6px 8px;
      text-align: start;
    }
    .current {
      grid-template-columns: 16px minmax(0, 1fr) auto;
      background: var(--selected);
      border-color: var(--selected-border);
      color: var(--accent);
    }
    .current:hover { background: color-mix(in srgb, var(--selected) 86%, var(--focus)); }
    .badge {
      flex: none;
      padding: 1px 5px;
      border: 1px solid var(--selected-border);
      border-radius: 999px;
      background: var(--surface);
      font-size: 12px;
      font-weight: 650;
    }
    .choice svg { width: 16px; height: 16px; }
    footer { border-top: 1px solid var(--border); margin-top: 4px; flex-wrap: wrap; }
    footer button { color: var(--muted); padding-inline: 6px; }
    .status { margin: 5px 0 0; color: var(--accent); font-size: 12px; }
    .status:empty { display: none; }
    dialog { width: min(430px, calc(100vw - 24px)); max-height: calc(100dvh - 24px); padding: 16px; }
    dialog::backdrop { background: #10192766; }
    dialog p, dialog small { color: var(--muted); }
    dialog label { display: block; padding: 8px; margin-block: 6px; border: 1px solid var(--border); border-radius: 8px; }
    dialog input { margin-right: 8px; }
    dialog small { display: block; margin-inline-start: 24px; }
    dialog textarea { display: block; width: 100%; min-height: 72px; padding: 8px; resize: vertical;
      border: 1px solid var(--border); border-radius: 8px; background: var(--inset); color: var(--text); }
    dialog .actions { justify-content: flex-end; }
    dialog button[type=submit], dialog button:not([type]) { background: var(--selected); color: var(--accent); }
    @media (prefers-reduced-motion: reduce) { button { transition: none; } }
  `;

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text) node.textContent = text;
    return node;
  }

  function button(className, label, action) {
    const node = element('button', className, label);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  }

  function choiceIcon(disposition) {
    const namespace = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(namespace, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('aria-hidden', 'true');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', 'currentColor');
    svg.setAttribute('stroke-width', '1.7');
    svg.setAttribute('stroke-linecap', 'round');
    svg.setAttribute('stroke-linejoin', 'round');
    const outline = document.createElementNS(namespace, 'path');
    const paths = {
      sameTab: 'M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1Zm-1 5h18',
      newTab: 'M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1Zm-1 5h18m-9 2v5m-2.5-2.5h5',
      backgroundTab: 'M8 4h13v12M4 8h13v12H4zm0 4h13m-8 5h4',
      newWindow: 'M4 5h16v14H4zm0 4h16m-8 2v6m-3-3h6',
      frame: 'M4 4h16v16H4zm4 4h8v8H8z'
    };
    outline.setAttribute('d', paths[disposition]);
    svg.append(outline);
    return svg;
  }

  function applyStyles(root) {
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(css);
      root.adoptedStyleSheets = [sheet];
    } catch {
      root.append(element('style', '', css));
    }
  }

  function show(request, { onClose, shouldDismiss, openTarget, loadTargets, forward }) {
    const previous = document.activeElement;
    const host = element('div');
    const root = host.attachShadow({ mode: 'closed' });
    applyStyles(root);
    const panel = element('section', 'panel');
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-labelledby', 'openly-title');
    const heading = element('h2', '', '打开链接');
    heading.id = 'openly-title';

    const scope = new AbortController();
    const close = (restoreFocus = false) => {
      scope.abort();
      host.remove();
      if (restoreFocus && previous instanceof HTMLElement) previous.focus({ preventScroll: true });
      onClose();
    };
    const dismiss = button('close', '×', () => close(true));
    dismiss.setAttribute('aria-label', '关闭打开链接弹窗');
    const header = element('header');
    header.append(heading, dismiss);

    const address = element('textarea', 'address');
    address.id = 'openly-url';
    address.setAttribute('aria-label', '目标链接');
    address.readOnly = true;
    address.spellcheck = false;
    address.wrap = 'soft';
    address.rows = 2;
    address.value = request.url.href;

    const status = element('p', 'status');
    status.setAttribute('role', 'status');
    status.setAttribute('aria-atomic', 'true');
    const copy = button('copy', '复制链接', async () => {
      try {
        await navigator.clipboard.writeText(request.url.href);
        if (host.isConnected) status.textContent = '已复制链接';
      } catch {
        if (!host.isConnected) return;
        address.focus({ preventScroll: true });
        address.select();
        let copied = false;
        try { copied = document.execCommand('copy'); } catch {}
        status.textContent = copied ? '已复制链接' : '已选中链接，请按复制快捷键';
      }
      if (host.isConnected) position();
    });
    const destination = element('div', 'destination');
    const destinationHeading = element('div', 'destination-heading');
    const label = element('label', '', request.url.host);
    label.htmlFor = address.id;
    destinationHeading.append(label, copy);
    destination.append(destinationHeading, address, status);

    const options = element('div', 'options');
    const labels = { newTab: '前台新标签页', frame: '本页面框架', sameTab: '本标签页' };
    let opening = false;
    const openingControls = () => root.querySelectorAll('.choice, .target-button');
    async function submit(button, target) {
      if (opening || !host.isConnected) return;
      opening = true;
      for (const control of openingControls()) control.disabled = true;
      status.textContent = '';
      try {
        const result = await openTarget(target);
        if (!result?.ok) throw Error(result?.error || '无法打开到所选位置');
        close();
      } catch (error) {
        if (!host.isConnected) return;
        status.textContent = error.message || '无法打开到所选位置';
        opening = false;
        for (const control of openingControls()) control.disabled = false;
        button.focus({ preventScroll: true });
        position();
      }
    }

    function targetButton(container, label, target, icon) {
      const item = button(icon ? 'choice' : 'target-button', icon ? '' : label,
        () => submit(item, target));
      item.disabled = opening;
      if (icon) item.append(choiceIcon(icon), element('span', '', label));
      container.append(item);
    }

    const current = button('choice current', '', () => { close(); request.open(); });
    current.append(choiceIcon(request.disposition), element('span', '', labels[request.disposition]),
      element('span', 'badge', '默认'));
    options.append(current);
    if (request.disposition !== 'sameTab') {
      targetButton(options, labels.sameTab, { mode: 'sameTab' }, 'sameTab');
    }
    if (request.disposition !== 'newTab') {
      targetButton(options, labels.newTab, { mode: 'foregroundTab' }, 'newTab');
    }
    targetButton(options, '后台新标签页', { mode: 'backgroundTab' }, 'backgroundTab');

    const more = element('details');
    more.hidden = true;
    const targets = element('div', 'targets');
    more.append(element('summary', '', '其他浏览器目标'), targets);
    more.addEventListener('toggle', () => { if (host.isConnected) position(); });

    loadTargets().then(available => {
      if (!host.isConnected || !available) return;
      if (available.newWindow) targetButton(options, '新窗口', { mode: 'newWindow' }, 'newWindow');
      function appendSection(title, entries, mode, target) {
        if (!entries?.length) return;
        targets.append(element('p', 'target-label', title));
        for (const entry of entries) targetButton(targets, entry.title, { mode, ...target(entry) });
      }
      appendSection('已有窗口', available.windows, 'window', entry => ({ windowId: entry.id }));
      appendSection('标签组', available.groups, 'group', entry => ({ groupId: entry.id, windowId: entry.windowId }));
      if (available.newGroup) targetButton(targets, '新建标签组', { mode: 'newGroup' });
      if (available.privateWindow) targetButton(targets, '新建隐私窗口', { mode: 'privateWindow' });
      appendSection('Firefox 容器', available.containers, 'container', entry => ({ containerId: entry.id }));
      more.hidden = !targets.childElementCount;
      position();
    }).catch(() => {});

    const footer = element('footer');
    footer.append(button('', '更多打开方式…', () => { close(); forward(); }),
      button('', '忽略此网站', () => OpenlyListDialog(root, {
        host: location.hostname, list: 'block', ignore: true,
        onSaved: () => { close(); request.open(); }
      })));

    panel.append(header, destination, options, more, footer);
    root.append(panel);
    document.documentElement.append(host);

    function position() {
      const viewport = window.visualViewport;
      const left = viewport?.offsetLeft ?? 0;
      const top = viewport?.offsetTop ?? 0;
      const width = viewport?.width ?? innerWidth;
      const height = viewport?.height ?? innerHeight;
      panel.style.maxWidth = Math.max(0, width - 16) + 'px';
      panel.style.maxHeight = Math.max(0, height - 16) + 'px';
      const x = Math.max(left + 8, Math.min(request.x + 8, left + width - panel.offsetWidth - 8));
      const below = request.y + 12;
      const preferredY = below + panel.offsetHeight <= top + height - 8
        ? below : request.y - panel.offsetHeight - 8;
      const y = Math.max(top + 8, Math.min(preferredY, top + height - panel.offsetHeight - 8));
      panel.style.left = x + 'px';
      panel.style.top = y + 'px';
    }

    const listener = { capture: true, signal: scope.signal };
    window.addEventListener('pointerdown', event => {
      if (shouldDismiss() && !event.composedPath().includes(host) &&
          !root.querySelector('dialog[open]')) close();
    }, listener);
    window.addEventListener('keydown', event => {
      if (event.key !== 'Escape' || root.querySelector('dialog[open]')) return;
      event.preventDefault();
      event.stopPropagation();
      close(true);
    }, listener);
    window.addEventListener('resize', position, { signal: scope.signal });
    window.visualViewport?.addEventListener('resize', position, { signal: scope.signal });
    position();
    current.focus({ preventScroll: true });
    return { host, close };
  }

  return { show };
})();
