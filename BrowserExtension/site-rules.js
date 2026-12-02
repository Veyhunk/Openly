'use strict';

globalThis.OpenlySites = (() => {
  const defaults = {
    mode: 'allow',
    chooser: 'page',
    dismissOnOutsideClick: true,
    triggers: { links: true, newTabs: true, sameSite: false, other: false, scripts: false },
    allow: [],
    block: []
  };

  function normalize(value) {
    const input = value.trim().toLowerCase().replace(/^https?:\/\//, '');
    const wildcard = input.startsWith('*.');
    const address = wildcard ? input.slice(2) : input;
    try {
      const url = new URL(address.includes('://') ? address : 'https://' + address);
      if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.hostname.includes('*')) return null;
      const host = url.hostname.replace(/\.$/, '');
      if (!host || (wildcard && (!host.includes('.') || /^\d+(\.\d+){3}$/.test(host)))) return null;
      return (wildcard ? '*.' : '') + host;
    } catch {
      return null;
    }
  }

  function matches(rule, host) {
    return rule.startsWith('*.') ? host.endsWith(rule.slice(1)) : rule === host;
  }

  function matched(entries, host) {
    return entries.filter(entry => !entry.excludedHosts?.includes(host) &&
      entry.rules.some(rule => matches(rule, host)));
  }

  function enabled(settings, host) {
    if (matched(settings.block, host).some(entry => entry.ignore)) return false;
    return settings.mode === 'allow'
      ? matched(settings.allow, host).length > 0
      : matched(settings.block, host).length === 0;
  }

  function examples(rule) {
    return rule.startsWith('*.') ? ['news.' + rule.slice(2), 'docs.' + rule.slice(2)] : [rule];
  }

  function suggestions(host) {
    if (!host) return [];
    const rules = [host];
    const base = host.startsWith('www.') ? host.slice(4) : host;
    if (base !== host) rules.push(base);
    const wildcard = normalize('*.' + base);
    if (wildcard) rules.push(wildcard);
    const labels = host.split('.');
    const parent = labels.slice(1).join('.');
    const countryNamespace = labels.length === 3 && labels.at(-1).length === 2 &&
      ['ac', 'co', 'com', 'edu', 'gov', 'net', 'org'].includes(labels.at(-2));
    if (labels.length >= 3 && !countryNamespace) {
      const family = normalize('*.' + parent);
      if (family && !rules.includes(family)) rules.push(family);
    }
    return rules.map(rule => ({
      rule,
      examples: matches(rule, host) ? [...new Set([host, ...examples(rule)])] : examples(rule)
    }));
  }

  return { defaults, normalize, matches, matched, enabled, suggestions, examples };
})();
