'use strict';

(() => {
  const { api, settings } = OpenlyExtension;
  let preferences;
  let overlay;
  let nativeStatus;
  let refreshGeneration = 0;
  let userClick;

  window.addEventListener('click', event => {
    if (!event.isTrusted || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    userClick = event;
    setTimeout(() => { if (userClick === event) userClick = undefined; }, 0);
  }, true);

  api.runtime.onMessage.addListener((message, sender, respond) => {
    if ((sender.id && sender.id !== api.runtime.id) || message.kind !== 'siteAccess') return false;
    respond({ ok: true, enabled: canIntercept() });
    return false;
  });

  async function refresh() {
    const generation = ++refreshGeneration;
    const next = await settings();
    if (generation !== refreshGeneration) return;
    preferences = next;
    nativeStatus = undefined;
    if (preferences.chooser !== 'off' && OpenlySites.enabled(preferences, location.hostname)) {
      const response = await api.runtime.sendMessage({ kind: 'status' }).catch(() => null);
      if (generation === refreshGeneration) nativeStatus = response?.enabled;
    }
  }

  function showChooser(request) {
    overlay?.remove();
    const host = document.createElement('div');
    const root = host.attachShadow({ mode: 'closed' });
    const style = document.createElement('style');
    style.textContent = `
      :host { all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;
              color-scheme: light dark; font: 14px system-ui; color: CanvasText; }
      section, dialog { pointer-events: auto; background: Canvas; color: CanvasText;
        border: 1px solid GrayText; border-radius: 10px; padding: 12px; box-sizing: border-box; }
      section { position: absolute; width: min(280px, 90vw); box-shadow: 0 6px 28px #0004; }
      button, textarea { font: inherit; box-sizing: border-box; margin: 3px 0; }
      section button, label, small { display: block; }
      button { padding: 4px 8px; }
      small { opacity: .8; }
      dialog { width: min(420px, 90vw); }
      dialog textarea { width: 100%; min-height: 65px; }
      dialog h2 { font-size: 17px; margin-top: 0; }
      .actions { display: flex; justify-content: flex-end; gap: 6px; }
    `;
    const panel = document.createElement('section');
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-label', '选择打开方式');
    const badge = document.createElement('small');
    badge.textContent = '[当前]';
    const button = (label, run) => {
      const target = document.createElement('button');
      target.textContent = label;
      target.onclick = run;
      panel.append(target);
      return target;
    };
    const close = () => { host.remove(); if (overlay === host) overlay = undefined; };
    panel.append(badge);
    const original = button(request.disposition === 'newTab' ? '在新标签页打开' :
      request.disposition === 'frame' ? '在当前框架打开' : '在当前标签页打开',
      () => { close(); request.open(); });
    if (request.disposition === 'newTab') {
      button('在当前标签页打开', () => { close(); location.assign(request.url.href); });
    } else {
      button('在新标签页打开', () => {
        close();
        api.runtime.sendMessage({ kind: 'continue', url: request.url.href, noOpener: true });
      });
    }
    button('更多打开方式…', async () => {
      close();
      await forward(request, true);
    });
    button('忽略此网站', () => OpenlyListDialog(root, {
      host: location.hostname, list: 'block', ignore: true,
      onSaved: () => { close(); request.open(); }
    }));
    button('取消', close);
    root.addEventListener('keydown', event => {
      if (event.key === 'Escape' && !root.querySelector('dialog[open]')) close();
    });
    root.append(style, panel);
    document.documentElement.append(host);
    overlay = host;
    panel.style.left = Math.max(4, Math.min(request.x, innerWidth - panel.offsetWidth - 4)) + 'px';
    panel.style.top = Math.max(4, Math.min(request.y, innerHeight - panel.offsetHeight - 4)) + 'px';
    original.focus();
  }

  async function forward(request, explicit = false) {
    const result = await api.runtime.sendMessage({
      kind: 'route', url: request.url.href, disposition: request.disposition, explicit
    }).catch(() => null);
    if (!result?.ok) {
      request.open();
      return;
    }
    if (!result.token) return;
    const expires = Date.now() + 120_000;
    async function waitForChoice() {
      if (Date.now() >= expires) return;
      const choice = await api.runtime.sendMessage({ kind: 'decision', token: result.token }).catch(() => null);
      if (choice?.open) request.open();
      else if (choice?.ok && !choice.done) setTimeout(waitForChoice, 2200);
    }
    setTimeout(waitForChoice, 2200);
  }

  function canIntercept() {
    return preferences && preferences.chooser !== 'off' && nativeStatus !== false &&
      OpenlySites.enabled(preferences, location.hostname);
  }

  function handle(request) {
    if (preferences.chooser === 'page') showChooser(request);
    else forward(request);
  }

  document.addEventListener('openly-open-link', event => {
    if (!userClick || !canIntercept() || !preferences.triggers.scripts || !navigator.userActivation?.isActive ||
        !(event instanceof CustomEvent) || typeof event.detail !== 'string') return;
    let details;
    let url;
    try {
      details = JSON.parse(event.detail);
      url = new URL(details.address, document.baseURI);
    } catch { return; }
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return;
    event.preventDefault();
    handle({
      url, x: Number(details.x) || 0, y: Number(details.y) || 0, disposition: 'newTab',
      open: () => api.runtime.sendMessage({ kind: 'continue', url: url.href, noOpener: true })
    });
  });

  window.addEventListener('click', event => {
    if (!event.isTrusted || event.defaultPrevented || event.button !== 0 || event.metaKey ||
        event.ctrlKey || event.altKey || event.shiftKey || !canIntercept()) return;
    const link = event.composedPath().find(node => node instanceof Element &&
      (node.localName === 'a' || node.localName === 'area') && (node.hasAttribute('href') || node.hasAttribute('xlink:href')));
    if (!link || link.hasAttribute('download') || link.hasAttribute('onclick')) return;
    if (!(link instanceof HTMLAnchorElement) && !preferences.triggers.other) return;
    let url;
    try { url = new URL(link.getAttribute('href') ?? link.getAttribute('xlink:href'), document.baseURI); } catch { return; }
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password ||
        (url.hash && url.origin === location.origin && url.pathname === location.pathname && url.search === location.search)) return;
    const target = (link.getAttribute('target') || document.querySelector('base[target]')?.target || '_self').toLowerCase();
    if (!['_self', '_blank'].includes(target)) return;
    const newTab = target === '_blank';
    const crossSite = url.hostname !== location.hostname;
    const triggers = preferences.triggers;
    if (newTab ? !triggers.newTabs : !triggers.links || (!crossSite && !triggers.sameSite)) return;

    event.preventDefault();
    const request = {
      url, x: event.clientX, y: event.clientY,
      disposition: newTab ? 'newTab' : window === window.top ? 'sameTab' : 'frame',
      open: () => {
        if (!newTab) location.assign(url.href);
        else api.runtime.sendMessage({ kind: 'continue', url: url.href,
          noOpener: !link.relList?.contains('opener') });
      }
    };
    handle(request);
  });

  api.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.routing) refresh();
  });
  window.addEventListener('focus', refresh);
  refresh();
})();
