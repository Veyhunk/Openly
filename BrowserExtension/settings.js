'use strict';

(async () => {
  const { api, settings, update } = OpenlyExtension;
  const get = id => document.getElementById(id);
  const triggers = Object.keys(OpenlySites.defaults.triggers);
  if (!OpenlyExtension.api.runtime.getManifest().content_scripts.some(script => script.world === 'MAIN')) {
    get('scripts').parentElement.hidden = true;
  }
  async function render() {
    const value = await settings();
    for (const key of ['chooser', 'mode']) get(key).value = value[key];
    get('dismissOnOutsideClick').checked = value.dismissOnOutsideClick;
    for (const key of triggers) get(key).checked = value.triggers[key];
    for (const list of ['allow', 'block']) {
      const section = get(list);
      const title = document.createElement('h2');
      title.textContent = list === 'allow' ? '白名单' : '黑名单';
      const add = document.createElement('button');
      add.textContent = '添加名单项…';
      add.onclick = () => OpenlyListDialog(document.body, { host: '', list, onSaved: render });
      section.replaceChildren(title, add);
      for (const entry of value[list]) {
        const row = document.createElement('div');
        const label = document.createElement('span');
        label.textContent = entry.rules.join('、') + (entry.ignore ? ' · 忽略网站' : '');
        const remove = document.createElement('button');
        remove.textContent = '移出';
        remove.onclick = async () => {
          await update({ action: 'remove', list, id: entry.id });
          await render();
        };
        row.className = 'rule-row';
        row.append(label, remove);
        section.append(row);
        for (const host of entry.excludedHosts ?? []) {
          const exception = document.createElement('div');
          exception.className = 'rule-row';
          const description = document.createElement('small');
          description.textContent = '已排除 ' + host;
          const restore = document.createElement('button');
          restore.textContent = '恢复匹配';
          restore.onclick = async () => {
            await update({ action: 'restoreSite', list, id: entry.id, host });
            await render();
          };
          exception.append(description, restore);
          section.append(exception);
        }
      }
    }
  }
  async function save() {
    const result = await update({
      action: 'preferences',
      chooser: get('chooser').value,
      mode: get('mode').value,
      dismissOnOutsideClick: get('dismissOnOutsideClick').checked,
      triggers: Object.fromEntries(triggers.map(key => [key, get(key).checked]))
    });
    get('feedback').textContent = result?.ok ? '' : '保存失败，请重试。';
  }
  for (const key of ['chooser', 'mode', 'dismissOnOutsideClick', ...triggers]) get(key).onchange = save;
  await render();

  if (api.runtime.getManifest().browser_specific_settings?.gecko) {
    const info = await api.runtime.getBrowserInfo?.();
    const features = [
      ['enable-containers', ['contextualIdentities', 'cookies']],
      ...(parseInt(info?.version, 10) >= 139 ? [['enable-groups', ['tabGroups']]] : [])
    ];
    for (const [id, permissions] of features) {
      const button = get(id);
      const request = { permissions };
      button.hidden = await api.permissions.contains(request);
      if (!button.hidden) get('firefox-targets').hidden = false;
      button.onclick = async () => {
        try {
          const granted = await api.permissions.request(request);
          button.hidden = granted;
          if (!features.some(([key]) => !get(key).hidden)) get('firefox-targets').hidden = true;
          get('feedback').textContent = granted ? '权限已启用，下次打开链接时可选择。' : '未授予权限。';
        } catch {
          get('feedback').textContent = '无法启用该权限。';
        }
      };
    }
  }
})();
