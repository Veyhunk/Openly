const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const code = fs.readFileSync('BrowserExtension/bridge.js', 'utf8');
async function run(request, overrides = {}, token = '12345678-1234-1234-1234-123456789abc') {
  const sent = [], created = [], closed = [];
  const chrome = {
    runtime: { getManifest: () => ({ version: '1.1.0' }), sendNativeMessage: async (_, m) => { sent.push(m); return m.action === 'claim' ? request : {ok: true}; } },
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
  assert.equal(list.result.extensionVersion, '1.1.0');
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
