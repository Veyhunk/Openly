'use strict';

globalThis.OpenlyListDialog = function (root, { host, list, ignore = false, onSaved }) {
  const dialog = document.createElement('dialog');
  const form = document.createElement('form');
  form.method = 'dialog';
  const heading = document.createElement('h2');
  heading.textContent = list === 'allow' ? '加入白名单' : '加入黑名单';
  const note = document.createElement('p');
  note.textContent = ignore ? '所选地址将直接使用浏览器原本的打开方式。' : '勾选要匹配的地址。选中的规则会保存为同一个名单项。';
  form.append(heading, note);
  const choices = document.createElement('div');
  function addChoice(rule, examples, checked) {
    if ([...choices.querySelectorAll('input')].some(input => input.value === rule)) return;
    const label = document.createElement('label');
    const input = document.createElement('input');
    input.type = 'checkbox';
    input.value = rule;
    input.checked = checked;
    const description = document.createElement('small');
    description.textContent = '匹配示例：' + examples.join('、');
    label.append(input, document.createTextNode(rule), description);
    choices.append(label);
  }
  for (const [index, item] of OpenlySites.suggestions(host).entries()) {
    addChoice(item.rule, item.examples, index === 0);
  }
  form.append(choices);
  const manual = document.createElement('textarea');
  manual.placeholder = '额外地址，每行一个，例如 docs.example.com 或 *.example.org';
  manual.setAttribute('aria-label', '额外匹配地址');
  const error = document.createElement('p');
  error.setAttribute('role', 'alert');
  const buttons = document.createElement('div');
  buttons.className = 'actions';
  const cancel = document.createElement('button');
  cancel.type = 'button';
  cancel.textContent = '取消';
  cancel.onclick = () => dialog.close();
  const save = document.createElement('button');
  save.textContent = '保存';
  buttons.append(cancel, save);
  const add = document.createElement('button');
  add.type = 'button';
  add.textContent = '加入候选地址';
  function addManualRules() {
    const inputs = manual.value.split(/[\n,，]+/).map(value => value.trim()).filter(Boolean);
    const rules = inputs.map(OpenlySites.normalize);
    const invalid = inputs.filter((_, index) => !rules[index]);
    if (invalid.length) {
      error.textContent = '无法识别：' + invalid.join('、');
      return false;
    }
    for (const rule of rules) addChoice(rule, OpenlySites.examples(rule), true);
    error.textContent = '';
    manual.value = '';
    return true;
  }
  add.onclick = addManualRules;
  form.append(manual, add, error, buttons);
  form.onsubmit = async event => {
    event.preventDefault();
    if (!addManualRules()) return;
    const rules = [...choices.querySelectorAll('input:checked')].map(input => input.value);
    if (!rules.length) {
      error.textContent = '请至少选中或添加一个地址。';
      return;
    }
    save.disabled = true;
    try {
      const reply = await OpenlyExtension.update({ action: 'add', list, rules, ignore });
      if (!reply?.ok) throw Error(reply?.error);
      dialog.close();
      onSaved?.();
    } catch {
      error.textContent = '无法保存，请重试。';
      save.disabled = false;
    }
  };
  dialog.addEventListener('close', () => dialog.remove(), { once: true });
  dialog.append(form);
  root.append(dialog);
  dialog.showModal();
};
