'use strict';

(() => {
  const { api, settings } = OpenlyExtension;
  let preferences;
  let overlay;
  let nativeStatus;
  let refreshGeneration = 0;
  let userClick;
  let rootListeners;
  let contextInvalidated = false;
  let observedRoots = new WeakSet();
  const capturedClicks = new WeakSet();
  const observer = new MutationObserver(records => {
    const added = new Set();
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node instanceof Element && node.isConnected) added.add(node);
      }
    }
    for (const node of added) {
      if (!added.has(node.parentElement)) discoverRoots(node);
    }
  });

  function discoverRoots(node) {
    const scan = element => {
      const root = element.shadowRoot;
      if (!root || observedRoots.has(root)) return;
      observedRoots.add(root);
      const { signal } = rootListeners;
      root.addEventListener('click', captureClick, { capture: true, signal });
      root.addEventListener('click', event => {
        if (!event.composed) interceptLink(event);
      }, { signal });
      observer.observe(root, { childList: true, subtree: true });
      discoverRoots(root);
    };
    if (node instanceof Element) scan(node);
    for (const element of node.querySelectorAll('*')) scan(element);
  }

  function updateLinkObservers() {
    if (canIntercept() === Boolean(rootListeners)) return;
    if (canIntercept()) {
      rootListeners = new AbortController();
      observer.observe(document, { childList: true, subtree: true });
      discoverRoots(document);
    } else {
      observer.disconnect();
      rootListeners.abort();
      rootListeners = undefined;
      observedRoots = new WeakSet();
    }
  }

  function ordinaryClick(event) {
    return event.isTrusted && event.button === 0 && !event.metaKey &&
      !event.ctrlKey && !event.altKey && !event.shiftKey;
  }

  function clickedLink(event) {
    return event.composedPath().find(node => node instanceof Element &&
      (node.localName === 'a' || node.localName === 'area') &&
      (node.hasAttribute('href') || node.hasAttribute('xlink:href')));
  }

  function captureClick(event) {
    if (!ordinaryClick(event) || capturedClicks.has(event)) return;
    capturedClicks.add(event);
    userClick = event;
    setTimeout(() => { if (userClick === event) userClick = undefined; }, 0);
    if (!canIntercept() || !clickedLink(event)) return;

    // Listen after existing handlers on the live path, even for newly inserted links.
    // If a page only stops bubbling, the default link navigation can still be handled.
    const scope = new AbortController();
    const fallback = click => {
      if (click === event && click.cancelBubble) {
        interceptLink(click);
        scope.abort();
      }
    };
    for (const node of event.composedPath()) {
      if (node === window) break;
      node.addEventListener('click', fallback, { signal: scope.signal });
    }
    setTimeout(() => scope.abort(), 0);
  }

  window.addEventListener('click', captureClick, true);

  api.runtime.onMessage.addListener((message, sender, respond) => {
    if ((sender.id && sender.id !== api.runtime.id) || message.kind !== 'siteAccess') return false;
    respond({ ok: true, enabled: canIntercept() });
    return false;
  });

  async function refresh() {
    if (contextInvalidated) return;
    const generation = ++refreshGeneration;
    let next;
    try {
      next = await settings();
    } catch (error) {
      if (invalidateContext(error)) return;
      console.error('Openly could not read routing settings', error);
      return;
    }
    if (generation !== refreshGeneration) return;
    preferences = next;
    updateLinkObservers();
    if (preferences.chooser !== 'off' && OpenlySites.enabled(preferences, location.hostname)) {
      const response = await sendMessage({ kind: 'status' });
      if (generation !== refreshGeneration) return;
      nativeStatus = response?.enabled;
    }
    updateLinkObservers();
  }

  function invalidateContext(error) {
    if (!api.runtime?.id || /extension context invalidated/i.test(error?.message ?? '')) {
      contextInvalidated = true;
      refreshGeneration++;
      overlay?.close();
      updateLinkObservers();
    }
    return contextInvalidated;
  }

  async function sendMessage(message) {
    if (contextInvalidated) return null;
    try {
      return await api.runtime.sendMessage(message);
    } catch (error) {
      invalidateContext(error);
      return null;
    }
  }

  function showChooser(request) {
    overlay?.close();
    overlay = OpenlyChooser.show(request, {
      onClose: () => { overlay = undefined; },
      shouldDismiss: () => preferences.dismissOnOutsideClick,
      openTarget: target => sendMessage({ kind: 'browserOpen', ...target, url: request.url.href }),
      loadTargets: () => sendMessage({ kind: 'browserTargets' }),
      forward: () => forward(request, true)
    });
  }

  async function forward(request, explicit = false) {
    const result = await sendMessage({
      kind: 'route', url: request.url.href, disposition: request.disposition, explicit
    });
    if (!result?.ok) {
      request.open();
      return;
    }
    if (!result.token) return;
    const expires = Date.now() + 120_000;
    async function waitForChoice() {
      if (Date.now() >= expires) return;
      const choice = await sendMessage({ kind: 'decision', token: result.token });
      if (choice?.open) request.open();
      else if (choice?.ok && !choice.done) setTimeout(waitForChoice, 2200);
    }
    setTimeout(waitForChoice, 2200);
  }

  function canIntercept() {
    return Boolean(!contextInvalidated && api.runtime?.id && preferences && preferences.chooser !== 'off' && nativeStatus !== false &&
      OpenlySites.enabled(preferences, location.hostname));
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
      open: () => sendMessage({ kind: 'continue', url: url.href, noOpener: true })
    });
  });

  function interceptLink(event) {
    if (!ordinaryClick(event) || event.defaultPrevented || !canIntercept()) return;
    const link = clickedLink(event);
    if (!link || link.hasAttribute('download')) return;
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
    const anchor = event.detail === 0 ? link.getBoundingClientRect() : null;
    const request = {
      url, x: anchor?.left ?? event.clientX, y: anchor?.bottom ?? event.clientY,
      disposition: newTab ? 'newTab' : window === window.top ? 'sameTab' : 'frame',
      open: () => {
        if (!newTab) location.assign(url.href);
        else sendMessage({ kind: 'continue', url: url.href,
          noOpener: !link.relList?.contains('opener') });
      }
    };
    handle(request);
  }
  window.addEventListener('click', interceptLink);

  api.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.routing) refresh();
  });
  window.addEventListener('focus', refresh);
  refresh();
})();
