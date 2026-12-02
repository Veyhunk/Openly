'use strict';

(async () => {
  const { settings, update } = OpenlyExtension;
  const get = id => document.getElementById(id);
  const triggers = Object.keys(OpenlySites.defaults.triggers);
  if (!OpenlyExtension.api.runtime.getManifest().content_scripts.some(script => script.world === 'MAIN')) {
    get('scripts').parentElement.hidden = true;
  }
  async function render() {
    const value = await settings();
    for (const key of ['chooser', 'mode']) get(key).value = value[key];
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
      triggers: Object.fromEntries(triggers.map(key => [key, get(key).checked]))
    });
    get('feedback').textContent = result?.ok ? '' : '保存失败，请重试。';
  }
  for (const key of ['chooser', 'mode', ...triggers]) get(key).onchange = save;
  await render();
})();
