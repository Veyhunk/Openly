'use strict';

const { api, settings } = OpenlyExtension;
let writes = Promise.resolve();

function applySettings(message) {
  const operation = writes.then(async () => {
    const current = await settings();
    const { action, list } = message;
    let entryId;
    if (action === 'preferences') {
      if (['allow', 'block'].includes(message.mode)) current.mode = message.mode;
      if (['page', 'native', 'off'].includes(message.chooser)) current.chooser = message.chooser;
      if (typeof message.dismissOnOutsideClick === 'boolean') current.dismissOnOutsideClick = message.dismissOnOutsideClick;
      for (const key of Object.keys(current.triggers)) {
        if (typeof message.triggers?.[key] === 'boolean') current.triggers[key] = message.triggers[key];
      }
    } else if (['allow', 'block'].includes(list) && ['add', 'replace'].includes(action) && Array.isArray(message.rules)) {
      const rules = [...new Set(message.rules.map(rule => typeof rule === 'string' ? OpenlySites.normalize(rule) : null))];
      if (!rules.length || rules.includes(null)) return { error: '地址无效' };
      if (action === 'replace') {
        const entry = current[list].find(entry => entry.id === message.id);
        if (!entry) return { error: '此名单项已移除，请重新打开编辑窗口。' };
        entry.rules = rules;
        entryId = entry.id;
      } else {
        entryId = crypto.randomUUID();
        current[list].push({ id: entryId, rules, ignore: list === 'block' && message.ignore === true });
      }
    } else if (['allow', 'block'].includes(list) && action === 'remove') {
      current[list] = current[list].flatMap(entry => {
        if (message.id === entry.id) return [];
        if (typeof message.exact !== 'string' || !OpenlySites.matched([entry], message.exact).length) return [entry];
        const rules = entry.rules.filter(rule => rule !== message.exact);
        if (!rules.length) return [];
        const excludedHosts = [...(entry.excludedHosts ?? [])];
        if (rules.some(rule => OpenlySites.matches(rule, message.exact))) excludedHosts.push(message.exact);
        return [{ ...entry, rules, excludedHosts }];
      });
    } else if (['allow', 'block'].includes(list) && action === 'restoreSite') {
      current[list] = current[list].map(entry => entry.id === message.id
        ? { ...entry, excludedHosts: (entry.excludedHosts ?? []).filter(host => host !== message.host) } : entry);
    } else {
      return { error: '设置操作无效' };
    }
    await api.storage.local.set({ routing: current });
    return entryId ? { ok: true, entryId } : { ok: true };
  });
  writes = operation.catch(() => {});
  return operation;
}

api.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id && sender.id !== api.runtime.id) return false;
  let operation;
  if (message.kind === 'settings') {
    operation = applySettings(message);
  } else if (sender.tab && message.kind === 'browserTargets') {
    operation = OpenlyBrowserTargets.list(sender.tab);
  } else if (sender.tab && ['continue', 'browserOpen'].includes(message.kind)) {
    const request = message.kind === 'continue' ? { ...message, mode: 'foregroundTab' } : message;
    operation = OpenlyBrowserTargets.open(request, sender.tab).catch(error => ({ error: error.message }));
  } else if (message.kind === 'status' || (sender.tab && ['route', 'decision'].includes(message.kind))) {
    operation = api.runtime.sendNativeMessage('com.openly.bridge', {
      action: { status: 'routeStatus', decision: 'routeDecision', route: 'route' }[message.kind],
      token: message.token,
      url: message.url,
      disposition: message.disposition,
      browser: navigator.userAgent,
      extensionVersion: api.runtime.getManifest().version,
      explicit: message.explicit === true
    });
  } else {
    return false;
  }
  operation.then(respond, () => respond({ error: '无法连接 Openly' }));
  return true;
});
