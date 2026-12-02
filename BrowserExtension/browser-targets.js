'use strict';

globalThis.OpenlyBrowserTargets = (() => {
  const { api } = OpenlyExtension;

  const samePrivacy = (window, source) => Boolean(window?.incognito) === Boolean(source.incognito);

  async function privateAllowed() {
    try { return (await api.extension?.isAllowedIncognitoAccess?.()) === true; }
    catch { return false; }
  }

  async function containersFor(source) {
    if (source.incognito || !api.contextualIdentities?.query) return [];
    try {
      if (!await api.permissions.contains({ permissions: ['contextualIdentities', 'cookies'] })) return [];
      return await api.contextualIdentities.query({});
    } catch { return []; }
  }

  async function list(source) {
    const [windows, privateMode, containers] = await Promise.all([
      api.windows?.getAll?.({ populate: true, windowTypes: ['normal'] }).catch(() => []) ?? [],
      privateAllowed(),
      containersFor(source)
    ]);
    const scoped = windows.filter(window => Number.isInteger(window.id) && samePrivacy(window, source));
    const canGroup = typeof api.tabs.group === 'function';
    const groups = canGroup && api.tabGroups?.query
      ? await api.tabGroups.query({}).catch(() => []) : [];
    return {
      newWindow: typeof api.windows?.create === 'function' && (!source.incognito || privateMode),
      privateWindow: typeof api.windows?.create === 'function' && !source.incognito && privateMode,
      newGroup: canGroup,
      windows: scoped.filter(window => window.id !== source.windowId).flatMap(window => {
        const active = window.tabs?.find(tab => tab.active);
        const title = active?.title?.trim() || active?.url;
        return title ? [{ id: window.id, title }] : [];
      }),
      groups: groups.filter(group => scoped.some(window => window.id === group.windowId))
        .map(({ id, windowId, title }) => ({ id, windowId, title: title?.trim() || '未命名标签组' })),
      containers: containers.map(({ cookieStoreId, name }) => ({ id: cookieStoreId, title: name }))
    };
  }

  async function existingWindow(id, source) {
    if (!Number.isInteger(id)) throw Error('目标窗口无效');
    const target = await api.windows.get(id);
    if (!target || !samePrivacy(target, source) || (target.type && target.type !== 'normal')) throw Error('目标窗口不可用');
    return target;
  }

  async function open(request, source) {
    const { mode } = request;
    const address = new URL(request.url);
    if (!['http:', 'https:'].includes(address.protocol) || address.username || address.password) throw Error('链接无效');
    const url = address.href;
    if (mode === 'sameTab') {
      await api.tabs.update(source.id, { url });
      return { ok: true };
    }
    const sourceStore = source.cookieStoreId?.startsWith('firefox-container-') ? source.cookieStoreId : undefined;
    const originalContainer = sourceStore && !source.incognito &&
      await api.permissions?.contains?.({ permissions: ['cookies'] }) ? { cookieStoreId: sourceStore } : {};

    if (mode === 'newWindow' || mode === 'privateWindow') {
      const incognito = source.incognito || mode === 'privateWindow';
      if (!api.windows?.create || (incognito && !await privateAllowed())) throw Error('无法创建目标窗口');
      await api.windows.create({ url, ...(incognito ? { incognito: true } : originalContainer) });
      return { ok: true };
    }

    const tab = { windowId: source.windowId, active: mode !== 'backgroundTab', ...originalContainer };
    if (mode === 'window' || mode === 'group') {
      const target = await existingWindow(request.windowId, source);
      tab.windowId = target.id;
    }
    if (mode === 'container') {
      const containers = await containersFor(source);
      if (!containers.some(container => container.cookieStoreId === request.containerId)) throw Error('容器已不可用');
      tab.cookieStoreId = request.containerId;
    }
    if (mode === 'group' || mode === 'newGroup') {
      if (!api.tabs.group) throw Error('此浏览器不支持标签组');
      let group;
      if (mode === 'group') {
        if (!Number.isInteger(request.groupId)) throw Error('标签组无效');
        group = await api.tabGroups?.get?.(request.groupId);
        if (!group || group.windowId !== tab.windowId) throw Error('标签组已移动，请重新选择');
      }
      const created = await api.tabs.create({ ...tab, active: false });
      try {
        await api.tabs.group(group ? { tabIds: [created.id], groupId: group.id }
          : { tabIds: [created.id], createProperties: { windowId: tab.windowId } });
        await api.tabs.update(created.id, { url, active: true });
      } catch (error) {
        try { await api.tabs.remove(created.id); } catch {}
        throw error;
      }
    } else if (['foregroundTab', 'backgroundTab', 'window', 'container'].includes(mode)) {
      if (mode === 'foregroundTab' && request.noOpener === false) tab.openerTabId = source.id;
      await api.tabs.create({ ...tab, url });
    } else {
      throw Error('不支持的打开方式');
    }
    if (tab.windowId !== source.windowId) {
      try { await api.windows.update(tab.windowId, { focused: true }); } catch {}
    }
    return { ok: true };
  }

  return { list, open };
})();
