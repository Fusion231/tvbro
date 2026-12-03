'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

// Execute the shipped startup and selection handlers. Only the UI and query
// boundaries are doubled; PIN authorization stays behind profiles.select.
const source = fs.readFileSync(path.join(__dirname, '../ui/app.js'), 'utf8');
const names = ['routeAfterLanguage', 'selectExistingProfile', 'refreshProfileListing'];
const declarations = acorn.parse(source, {ecmaVersion:2022}).body[0].expression.callee.body.body;
const handlers = declarations.filter(node => node.type === 'FunctionDeclaration' && names.includes(node.id.name))
  .map(node => source.slice(node.start,node.end)).join('\n');

function deferred() {
  let resolve, reject;
  const promise = new Promise((done,failed) => { resolve = done; reject = failed; });
  return {promise,resolve,reject};
}
function harness(options = {}) {
  const selection = deferred(), calls = [];
  const profile = options.profile === null ? null : Object.assign({id:'remembered',source:'cloud',locked:false},options.profile);
  const view = {profile,profiles:options.profiles || (profile ? [profile] : []),settings:{profilePickerStartup:options.mode || 'off'},
    showProfilePicker:options.picker === undefined ? !!(profile && profile.locked) : options.picker,
    screen:'sources',request:0,busy:false,profileSelecting:false};
  const env = {Promise,view,
    showProfileLocation() { calls.push(['location']); view.screen = 'profile-location'; },
    showProfiles() { calls.push(['picker']); view.screen = 'profiles'; },
    openProfileContent() { calls.push(['open',view.profile.id]); view.screen = 'home'; },
    refreshParental() { calls.push(['parental']); return Promise.resolve(); },
    report(error) { calls.push(['error',error.code]); },
    t:value => value,status() {},
    profileSelectionBusy(value) { view.busy = value; view.profileSelecting = value; },
    afterLoadingPaint:() => Promise.resolve(),
    cancelled() { const error = Error('Cancelled'); error.code = 'cancelled'; return error; },
    query(action,args) { calls.push([action,args.id,args.source]); return selection.promise; },
    afterProfile(data) { calls.push(['authorized',data.profile.id]); view.profile = data.profile; view.screen = 'home'; }
  };
  vm.createContext(env); vm.runInContext(handlers,env);
  return {env,view,calls,selection,settle:() => new Promise(resolve => setImmediate(resolve))};
}

test('startup off opens the remembered unlocked profile without opening the chooser', () => {
  const kit = harness(); kit.env.routeAfterLanguage();
  assert.deepEqual(kit.calls,[['open','remembered'],['parental']]);
  assert.equal(kit.view.screen,'home');
});

for (const [mode,source] of [['auto','local'],['auto','cloud'],['off','local']]) {
  test(mode+' startup selects only the remembered locked '+source+' profile through the normal authorization path', async () => {
    const kit = harness({mode,profile:{id:'saved-'+source,source,locked:true},picker:true});
    kit.env.routeAfterLanguage(); await kit.settle();
    assert.deepEqual(kit.calls,[['picker'],['profiles.select','saved-'+source,source]]);
    assert.equal(kit.view.screen,'profiles'); assert.equal(kit.view.profileSelecting,true);
    kit.selection.resolve({profile:{id:'saved-'+source,source,locked:false}}); await kit.settle();
    assert.deepEqual(kit.calls[2],['authorized','saved-'+source]);
    assert.equal(kit.view.screen,'home'); assert.equal(kit.view.profileSelecting,false);
  });
}

test('always startup preserves the requested chooser for a locked profile', async () => {
  const kit = harness({mode:'always',profile:{locked:true},picker:true}); kit.env.routeAfterLanguage(); await kit.settle();
  assert.deepEqual(kit.calls,[['picker']]); assert.equal(kit.view.profileSelecting,false);
});

test('startup without an active profile keeps the picker for existing profiles', async () => {
  const kit = harness({profile:null,picker:false,profiles:[{id:'existing'}]}); kit.env.routeAfterLanguage(); await kit.settle();
  assert.deepEqual(kit.calls,[['picker']]); assert.equal(kit.view.profile,null);
});

test('startup with an empty profile store asks where to set up a profile', async () => {
  const kit = harness({profile:null,picker:false}); kit.env.routeAfterLanguage(); await kit.settle();
  assert.deepEqual(kit.calls,[['location']]); assert.equal(kit.view.profile,null);
});

test('cancelling automatic PIN authorization leaves the chooser usable and never retries itself', async () => {
  const kit = harness({profile:{locked:true},picker:true});
  kit.env.routeAfterLanguage(); await kit.settle();
  const cancelled = Error('Cancelled PIN'); cancelled.code = 'cancelled'; kit.selection.reject(cancelled);
  await kit.settle(); await kit.settle();
  assert.equal(kit.calls.filter(call => call[0] === 'profiles.select').length,1);
  assert.equal(kit.calls.filter(call => call[0] === 'picker').length,1);
  assert.equal(kit.calls.some(call => call[0] === 'authorized'),false);
  assert.equal(kit.view.screen,'profiles'); assert.equal(kit.view.profile.locked,true);
  assert.equal(kit.view.busy,false); assert.equal(kit.view.profileSelecting,false);
});

test('a changed startup screen cannot receive a late automatic profile authorization', async () => {
  const kit = harness({profile:{locked:true},picker:true}); kit.env.routeAfterLanguage(); await kit.settle();
  kit.view.request++; kit.view.screen = 'language';
  kit.selection.resolve({profile:{id:'remembered',locked:false}}); await kit.settle();
  assert.equal(kit.calls.some(call => call[0] === 'authorized'),false);
  assert.equal(kit.view.screen,'language');
});

test('resuming refreshes profile choices without changing playback or the selected source', async () => {
  const kit=harness();
  kit.env.dialogs=[];
  kit.view.languageSelected=true;
  kit.view.source={id:'playing-source'};
  kit.view.player=true;
  kit.env.array=value=>value || [];
  kit.env.query=action=>{kit.calls.push([action]);return kit.selection.promise;};
  const pending=kit.env.refreshProfileListing();
  kit.selection.resolve({profiles:[{id:'new-cloud-profile'}],profile:null});
  await pending;
  assert.equal(kit.view.profiles[0].id,'new-cloud-profile');
  assert.equal(kit.view.profile.id,'remembered');
  assert.equal(kit.view.source.id,'playing-source');
  assert.equal(kit.view.player,true);
  assert.deepEqual(kit.calls,[['profiles.list']]);
});

test('a late profile list refresh cannot replace a newer profile selection', async () => {
  const kit=harness();kit.env.dialogs=[];kit.env.array=value=>value || [];kit.view.languageSelected=true;
  kit.env.query=()=>kit.selection.promise;
  const pending=kit.env.refreshProfileListing();
  kit.view.request++;kit.view.profiles=[{id:'newer'}];
  kit.selection.resolve({profiles:[{id:'obsolete'}]});await pending;
  assert.equal(kit.view.profiles[0].id,'newer');
});
