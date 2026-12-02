const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const code = fs.readFileSync('BrowserExtension/bridge.js', 'utf8');
const version = JSON.parse(fs.readFileSync('BrowserExtension/manifest.json')).version;
async function run(request, overrides = {}, token = '12345678-1234-1234-1234-123456789abc') {
  const sent = [], created = [], closed = [];
  const chrome = {
    runtime: { getManifest: () => ({ version }), sendNativeMessage: async (_, m) => { sent.push(m); return m.action === 'claim' ? request : {ok: true}; } },
    tabs: { getCurrent: async () => ({id: 99}), create: async x => {created.push(x); return {id: created.length};}, remove: async id => closed.push(id), group: async () => {} },
    windows: { getAll: async () => [{id: 1, incognito: false, tabs: [{id: 2, title:'Work',active:false},{id:99,title:'Openly',active:true}]},{id:3,incognito:false,tabs:[{id:99}]}], get: async id => ({id}), update: async () => {} },
    tabGroups: {query: async () => [{id:4,windowId:1,title:'Group',color:'blue'}],get: async () => ({windowId:1})}
  };
  for (const [key, value] of Object.entries(overrides)) Object.assign(chrome[key], value);
  await vm.runInNewContext(code, {chrome,location:{hash:'#'+token},document:{getElementById:()=>({textContent:''})}});
  return {sent,created,closed,result:sent.find(m=>m.action==='complete')?.result};
}
(async () => {
  const list = await run({action:'list'});
  assert.equal(list.result.extensionVersion, version);
  assert.equal(list.result.windows.length,1); assert.equal(list.result.windows[0].title,'Work'); assert.equal(list.result.windows[0].count,1); assert.equal(list.closed[0],99);
  const open = await run({action:'open',windowId:1,groupId:4,urls:['https://example.com']});
  assert.equal(open.result.ok,true); assert.equal(open.created[0].windowId,1);
  const local = await run({action:'open',windowId:1,groupId:4,urls:['file:///tmp/report%20draft.html']});
  assert.equal(local.result.ok,true); assert.equal(local.created[0].url,'file:///tmp/report%20draft.html');
  assert.equal(local.created[0].windowId,1);
  const stale = await run({action:'open',windowId:1,groupId:4,urls:['https://example.com']},{tabGroups:{get:async()=>({windowId:2})}});
  assert.equal(stale.created.length,0); assert.match(stale.result.error,/已移动/);
  const partial = await run({action:'open',windowId:1,urls:['https://example.com','file://remote.example/tmp/test']});
  assert.equal(partial.result.opened,1); assert.match(partial.result.error,/已提交 1/);
  const invalid = await run({action:'list'},{},'bad'); assert.equal(invalid.sent.length,0);
  console.log('PASS: 6 extension scenarios (list, group routing, local file, stale target, partial failure, invalid token)');
})().catch(e=>{console.error(e);process.exit(1)});

// Site entries intentionally group independent exact and wildcard rules.
require('../BrowserExtension/site-rules.js');
const sites = globalThis.OpenlySites;
{
  const check = require('node:assert/strict');
  const rules = ['https://docs.example.com/help', '*.example.org'].map(sites.normalize);
  check.deepEqual(rules, ['docs.example.com', '*.example.org']);
  const allow = [{ id: 'entry', rules }];
  const settings = { ...sites.defaults, allow };
  check.equal(sites.enabled(settings, 'docs.example.com'), true);
  check.equal(sites.enabled(settings, 'news.example.org'), true);
  check.equal(sites.enabled(settings, 'example.org'), false);
  check.equal(sites.enabled(settings, 'badexample.org'), false);
  check.equal(sites.enabled({ ...settings, block: [{ rules, ignore: true }] }, 'news.example.org'), false);
  check.equal(sites.enabled({ ...settings, mode: 'block', block: allow }, 'news.example.org'), false);
  for (const { rule, examples } of sites.suggestions('www.example.com')) {
    check.ok(examples.every(host => sites.matches(rule, host)));
  }
  check.ok(sites.suggestions('news.example.com').some(item => item.rule === '*.example.com'));
  check.ok(!sites.suggestions('example.co.uk').some(item => item.rule === '*.co.uk'));
  check.equal(sites.normalize('https://*.example.com/path'), '*.example.com');
  check.equal(sites.enabled({ ...settings, allow: [{ rules, excludedHosts: ['news.example.org'] }] }, 'news.example.org'), false);
  check.equal(sites.normalize('file:///tmp/image.png'), null);
  check.equal(sites.normalize('https://name:secret@example.com'), null);
  console.log('PASS: website rule normalization, grouped matching, wildcard examples and ignore overrides');
}

async function testBrowserTargets() {
  const code = fs.readFileSync('BrowserExtension/browser-targets.js', 'utf8');
  const source = { id: 8, windowId: 1, incognito: false };
  const calls = [];
  const windows = [
    { id: 1, type: 'normal', incognito: false },
    { id: 2, type: 'normal', incognito: false, tabs: [{ active: true, title: 'Work' }] },
    { id: 3, type: 'normal', incognito: true, tabs: [{ active: true, title: 'Private' }] }
  ];
  const context = { URL, OpenlyExtension: { api: {
    windows: {
      getAll: async () => windows,
      get: async id => windows.find(window => window.id === id),
      create: async data => { calls.push(['window', data]); },
      update: async () => {}
    },
    tabs: {
      create: async data => { calls.push(['tab', data]); return { id: 12 }; },
      update: async (id, data) => { calls.push(['update', data]); },
      group: async data => { calls.push(['group', data]); },
      remove: async id => { calls.push(['remove', id]); }
    },
    tabGroups: {
      query: async () => [{ id: 15, windowId: 2, title: 'Project' }, { id: 16, windowId: 3, title: 'Private' }],
      get: async id => ({ id, windowId: 2 })
    },
    extension: { isAllowedIncognitoAccess: async () => true },
    permissions: { contains: async () => true },
    contextualIdentities: { query: async () => [{ cookieStoreId: 'firefox-container-1', name: 'Work' }] }
  } } };
  vm.runInNewContext(code, context);
  const { list, open } = context.OpenlyBrowserTargets;
  const url = 'https://example.com/';
  const available = await list(source);
  assert.equal(available.newWindow, true);
  assert.equal(available.privateWindow, true);
  assert.equal(JSON.stringify(available.windows), JSON.stringify([{ id: 2, title: 'Work' }]));
  assert.equal(available.groups.length, 1);
  assert.equal(available.containers.length, 1);
  await open({ mode: 'backgroundTab', url }, source);
  assert.equal(calls.pop()[1].active, false);
  await open({ mode: 'window', windowId: 2, url }, source);
  assert.equal(calls.pop()[1].windowId, 2);
  await assert.rejects(open({ mode: 'window', windowId: 3, url }, source));
  await open({ mode: 'privateWindow', url }, source);
  assert.equal(calls.pop()[1].incognito, true);
  await open({ mode: 'newWindow', url }, { ...source, incognito: true });
  assert.equal(calls.pop()[1].incognito, true);
  await open({ mode: 'container', url, containerId: 'firefox-container-1' }, source);
  assert.equal(calls.pop()[1].cookieStoreId, 'firefox-container-1');
  await open({ mode: 'group', url, windowId: 2, groupId: 15 }, source);
  assert.equal(calls.pop()[1].url, url);
  assert.equal(calls.pop()[1].groupId, 15);
  assert.equal(calls.pop()[1].url, undefined);
  await open({ mode: 'newGroup', url }, source);
  assert.equal(calls.pop()[1].url, url);
  assert.equal(calls.pop()[1].createProperties.windowId, source.windowId);
  calls.pop();
  context.OpenlyExtension.api.tabs.group = async () => { throw Error('removed'); };
  await assert.rejects(open({ mode: 'newGroup', url }, source), /removed/);
  assert.equal(calls.pop()[0], 'remove');
  delete context.OpenlyExtension.api.tabs.group;
  delete context.OpenlyExtension.api.extension;
  delete context.OpenlyExtension.api.contextualIdentities;
  const limited = await list(source);
  assert.equal(limited.newGroup, false);
  assert.equal(limited.privateWindow, false);
  assert.equal(limited.containers.length, 0);
  console.log('PASS: browser target capabilities, window privacy, groups and Firefox containers');
}
testBrowserTargets().catch(error => { console.error(error); process.exitCode = 1; });
