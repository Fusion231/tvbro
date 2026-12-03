'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

// Execute the actual UI handlers with DOM/rendering and platform IO boundaries.
const source = fs.readFileSync(path.join(__dirname, '../ui/app.js'), 'utf8');
const declarations = acorn.parse(source, {ecmaVersion:2022}).body[0].expression.callee.body.body;
const handlers = declarations.filter(node => node.type === 'FunctionDeclaration' &&
  ['chooseCloudProfile', 'pairingAction', 'renderPairing', 'confirmAction', 'reloadSetupProfile'].includes(node.id.name)).map(node => source.slice(node.start, node.end)).join('\n');

function harness({sources = [], paired = false, onboarding = false, profiles = [], render = false} = {}) {
  const calls = [], dialogs = [], nodes = {}, applied = [];
  let completed = 0, download, focused;
  function node(label) {
    return {textContent:label, children:[], appendChild(child) { this.children.push(child); },
      querySelector() { return this.firstChild; }, querySelectorAll() { return this.children; },
      get firstChild() { return this.children[0]; },
      setAttribute() {}, getAttribute() {}, removeAttribute() {}};
  }
  const view = {screen:'pairing', sources, pairingPaired:paired, pairingOnboarding:onboarding, pairingRequest:0, pairingState:{}, pairingBusy:false};
  const environment = {
    view, Promise, array:value => Array.isArray(value) ? value : [], t:(value,args={}) => value.replace(/\{(\w+)\}/g,(_,key) => args[key]),
    byId:id => nodes[id] || (nodes[id] = node()), text:(node,value) => { node.textContent = value; },
    afterLoadingPaint:() => Promise.resolve(), stopPairingWatch() {}, schedulePairingWatch() {}, status() {}, focus(target) { focused = target; },
    cancelled:() => new Error('cancelled'), message:error => error.message,
    report:error => { throw error; },
    core: {pairingQrDataUri: () => 'data:image/svg+xml,qr'},
    applyBootstrap:data => applied.push(data), continuePairing:() => { completed++; },
    refreshBootstrap:() => Promise.resolve(), renderSources() {},
    closeDialog() { const record = dialogs.pop(); if (record) record.closed = true; },
    dialogButton(record,label,action) { const result = {...node(label),click:action}; record.actions.appendChild(result); return result; },
    dialog(title) { const record = {title,body:node(),actions:node(),error:node()}; dialogs.push(record); return record; },
    element:(tag,className,label) => node(label), button:(label,className,action) => ({...node(label),click:action}),
    query(action,args) {
      calls.push({action,args});
      if (action === 'pairing.get') return Promise.resolve({paired});
      if (action === 'pairing.start') return Promise.resolve({code:'ABCD2345',paired:false});
      if (action === 'pairing.profiles') return Promise.resolve(profiles);
      if (action === 'pairing.pull' || action === 'pairing.push') return Promise.resolve({paired:true});
      if (action === 'pairing.download') return new Promise(resolve => { download = resolve; });
      throw new Error('Unexpected UI action: ' + action);
    }
  };
  vm.createContext(environment); vm.runInContext(handlers, environment);
  if (!render) environment.renderPairing = data => { view.pairingState = data; if (typeof data.paired === 'boolean') view.pairingPaired = data.paired; if (data.code) view.pairingCode = data.code; };
  return {environment,view,calls,dialogs,applied,nodes,get focused() {return focused;},get completed() {return completed;},finishDownload:data => download(data)};
}

test('first pairing from an empty account screen starts full onboarding automatically', async () => {
  const kit = harness();
  await kit.environment.pairingAction('get');
  assert.equal(kit.view.pairingOnboarding, true);
  assert.deepEqual(kit.calls.map(call => call.action), ['pairing.get','pairing.start']);
});

test('pairing with local playlists generates a code but leaves the device in manual transfer mode', async () => {
  const kit = harness({sources:[{id:'local'}]});
  await kit.environment.pairingAction('get');
  assert.equal(kit.view.pairingOnboarding, false);
  assert.deepEqual(kit.calls.map(call => call.action), ['pairing.get','pairing.start']);
});

test('an already paired account retains manual transfer management', async () => {
  const kit = harness({paired:true});
  await kit.environment.pairingAction('get');
  assert.equal(kit.view.pairingOnboarding, false);
  assert.deepEqual(kit.calls.map(call => call.action), ['pairing.get']);
});

test('a sole onboarding profile waits for its complete download before continuing', async () => {
  const kit = harness({paired:true,onboarding:true,profiles:[{id:'cloud',name:'Cloud',pinSet:true}]});
  let started;
  const observed = new Promise(resolve => {started = resolve;});
  const query = kit.environment.query;
  kit.environment.query = (action,args) => { const result = query(action,args); if (action === 'pairing.download') started(); return result; };
  const pending = kit.environment.pairingAction('get');
  await observed;
  assert.equal(kit.completed, 0); assert.equal(kit.applied.length, 0); assert.equal(kit.dialogs.length, 0);
  assert.deepEqual(JSON.parse(JSON.stringify(kit.calls.at(-1))), {action:'pairing.download',args:{profileId:'cloud'}});
  const snapshot = {paired:true,onboardingReady:true,favorites:[{sourceId:'source',item:{id:'500'}}],sources:[{id:'source',settings:{streamExtension:'m3u8'}}]};
  kit.finishDownload(snapshot); await pending;
  assert.equal(kit.completed, 1); assert.deepEqual(kit.applied, [snapshot]);
});

test('multiple onboarding profiles still wait for an explicit choice', async () => {
  const kit = harness({paired:true,onboarding:true,profiles:[{id:'first'},{id:'second'}]});
  await kit.environment.pairingAction('get');
  assert.equal(kit.dialogs.length, 1); assert.equal(kit.completed, 0);
  assert.deepEqual(kit.calls.map(call => call.action), ['pairing.get','pairing.profiles']);
});

test('the account presents pairing QR before connection and transfer actions after connecting', () => {
  const kit = harness({render:true});
  kit.environment.renderPairing({paired:false,code:'ABCD2345',panelUrl:'https://panel.fixture/'});
  assert.equal(kit.nodes['pairing-account-intro'].hidden,false);
  assert.equal(kit.nodes['pairing-qr'].src,'data:image/svg+xml,qr');
  assert.equal(kit.nodes['pairing-transfers'].hidden,true);
  assert.equal(kit.focused,kit.nodes['pairing-check']);
  kit.environment.renderPairing({paired:true});
  assert.equal(kit.nodes['pairing-account-intro'].hidden,true);
  assert.equal(kit.nodes['pairing-transfers'].hidden,false);
  assert.equal(kit.nodes['pairing-qr'].hidden,true);
  assert.equal(kit.nodes['pairing-push'].hidden,false);
  assert.equal(kit.nodes['pairing-choose-profile'].hidden,true);
  assert.equal(kit.focused,kit.nodes['pairing-pull']);
});

for (const direction of ['pull','push']) test('manual '+direction+' confirms before transferring the chosen profile', async () => {
  const kit = harness({paired:true,profiles:[{id:'cloud',name:'My cloud profile',pinSet:true}]});
  await kit.environment.pairingAction(direction);
  assert.deepEqual(kit.calls.map(call => call.action),['pairing.profiles']);
  kit.dialogs.at(-1).body.firstChild.firstChild.click();
  const confirmation = kit.dialogs.at(-1);
  assert.equal(kit.focused.textContent,'Cancel');
  assert.match(confirmation.body.firstChild.textContent,/My cloud profile/);
  assert.deepEqual(kit.calls.map(call => call.action),['pairing.profiles']);
  confirmation.actions.firstChild.click();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(JSON.parse(JSON.stringify(kit.calls.at(-1))),{action:'pairing.'+direction,args:{profileId:'cloud'}});
  assert.equal(kit.calls.some(call => call.action === 'pairing.selectProfile'),false);
});

test('onboarding recovery downloads the same cloud profile and loads the returned source', async () => {
  const kit = harness();
  const bad = {id:'bad',kind:'m3u'}, corrected = {id:'corrected',kind:'m3u'};
  Object.assign(kit.view, {screen:'sources', request:0, profile:{id:'cloud',source:'cloud'}, setupLoad:{error:true,config:bad}});
  const loads = [];
  Object.assign(kit.environment, {
    busy(value) { kit.view.busy = value; },
    status(value, error) { kit.view.setupLoad.error = !!error; },
    report() { kit.view.setupLoad.error = true; },
    focusSetupRecovery() {},
    applyBootstrap(data) { kit.view.sources = data.sources; kit.view.activeSourceId = data.activeSourceId; },
    loadSource(config) { loads.push(config); },
  });
  const query = kit.environment.query;
  kit.environment.query = (action, args) => {
    if (action === 'pairing.download' && kit.calls.length === 0) {
      kit.calls.push({action,args});
      return Promise.reject(new Error('offline'));
    }
    return query(action, args);
  };
  await kit.environment.reloadSetupProfile();
  assert.equal(kit.view.setupLoad.config, bad);
  assert.equal(kit.view.setupLoad.error, true);
  assert.equal(kit.view.busy, false);
  assert.deepEqual(loads, []);

  const pending = kit.environment.reloadSetupProfile();
  await Promise.resolve();
  await kit.environment.reloadSetupProfile();
  assert.deepEqual(JSON.parse(JSON.stringify(kit.calls)), [
    {action:'pairing.download',args:{profileId:'cloud'}},
    {action:'pairing.download',args:{profileId:'cloud'}},
  ]);
  kit.finishDownload({onboardingReady:true, sources:[corrected], activeSourceId:'corrected'});
  await pending;
  assert.deepEqual(loads, [corrected]);
});
