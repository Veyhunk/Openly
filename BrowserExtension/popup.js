'use strict';

(async () => {
  const { api, settings, update } = OpenlyExtension;
  api.runtime.sendMessage({ kind: 'status' }).catch(() => {});
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const host = OpenlySites.normalize(tab?.url ?? '');
  const status = document.getElementById('status');
  const actions = document.getElementById('actions');
  const button = (title, run) => {
    const element = document.createElement('button');
    element.textContent = title;
    element.onclick = run;
    actions.append(element);
  };
  async function render() {
    const value = await settings();
    actions.replaceChildren();
    if (host) {
      const enabled = value.chooser !== 'off' && OpenlySites.enabled(value, host);
      const access = await api.tabs.sendMessage(tab.id, { kind: 'siteAccess' }, { frameId: 0 }).catch(() => null);
      const result = !enabled ? '不接管' : !access?.ok ? '需要网站访问权限或重新加载页面' :
        access.enabled ? '已启用接管' : '接管已关闭';
      status.textContent = host + ' · ' + result +
        (value.mode === 'allow' ? ' · 白名单模式' : ' · 黑名单模式');
      for (const [list, name] of [['allow', '白名单'], ['block', '黑名单']]) {
        const matching = OpenlySites.matched(value[list], host);
        if (matching.length) {
          button('移出' + name, async () => {
            await update({ action: 'remove', list, exact: host });
            await render();
          });
        } else {
          button('加入' + name + '…', () => OpenlyListDialog(document.body, { host, list, onSaved: render }));
        }
        const wildcards = [...new Set(matching.flatMap(entry => entry.rules.filter(rule => rule !== host && OpenlySites.matches(rule, host))))];
        if (wildcards.length) {
          const hint = document.createElement('small');
          hint.textContent = '由 ' + wildcards.join('、') + ' 匹配';
          actions.append(hint);
          button('管理匹配规则…', () => api.runtime.openOptionsPage());
        }
      }
    } else {
      status.textContent = '当前页面不支持网页接管。';
    }
    button('扩展设置…', () => api.runtime.openOptionsPage());
  }
  await render();
})();
