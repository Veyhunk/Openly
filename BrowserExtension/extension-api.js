'use strict';

globalThis.OpenlyExtension = (() => {
  const api = globalThis.browser ?? chrome;
  async function settings() {
    const stored = (await api.storage.local.get('routing')).routing ?? {};
    return { ...OpenlySites.defaults, ...stored,
      triggers: { ...OpenlySites.defaults.triggers, ...stored.triggers } };
  }
  async function update(request) {
    return api.runtime.sendMessage({ kind: 'settings', ...request });
  }
  return { api, settings, update };
})();
