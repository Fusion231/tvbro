'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

const source = fs.readFileSync(path.join(__dirname, '../ui/app.js'), 'utf8');
const markup = fs.readFileSync(path.join(__dirname, '../ui/index.html'), 'utf8');
const names = ['showScreen', 'resetMediaMetadata', 'showLanguage', 'renderLanguages', 'saveLanguage', 'showProfiles', 'renderProfiles'];
const declarations = acorn.parse(source, {ecmaVersion:2022}).body[0].expression.callee.body.body;
const handlers = declarations.filter(node => node.type === 'FunctionDeclaration' && names.includes(node.id.name))
  .map(node => source.slice(node.start, node.end)).join('\n');

function harness() {
  const nodes = {}, focused = [], calls = [];
  function element(tag, className, value) {
    const attributes = {}, children = [];
    return {tag, className, textContent:value, hidden:false, children,
      get firstChild() { return children[0] || null; },
      appendChild(child) { children.push(child); },
      insertBefore() {},
      removeChild(child) { children.splice(children.indexOf(child), 1); },
      setAttribute(key, value) { attributes[key] = value; },
      getAttribute(key) { return attributes[key]; },
      querySelector(selector) {
        return children.find(child => selector === 'button' ? child.tag === 'button' :
          selector === '[aria-pressed="true"]' ? child.getAttribute('aria-pressed') === 'true' :
          selector === '[data-nav]' ? child.tag === 'button' : false) || null;
      }};
  }
  const byId = id => nodes[id] || (nodes[id] = element('div'));
  const screens = ['language', 'profiles', 'home'].map(name => {
    const node = byId(name + '-view'); node.setAttribute('data-screen', name); return node;
  });
  const oldLanguage = element('button', '', 'Old language');
  byId('language-list').appendChild(oldLanguage);
  byId('language-view').appendChild(oldLanguage);
  const oldProfile = element('button', '', 'Old profile');
  byId('profile-list').appendChild(oldProfile);
  byId('profiles-view').appendChild(oldProfile);
  const view = {screen:'home', languages:[{code:'en', name:'English'}, {code:'pl', name:'Polski'}],
    languageSaving:false, profiles:[{name:'First', source:'local'}, {name:'Second', source:'cloud'}],
    manageProfiles:false, profile:null, guideRequest:0, mediaRequest:0};
  const env = {view, uiLanguage:'pl', dialogs:[], suspendedDetails:null, detailsStart:null,
    mediaMetadataRequest:null,mediaMetadataSource:null,mediaMetadataProfile:null,mediaMetadata:Object.create(null),
    mediaMetadataOrder:[],mediaEnrichmentQueue:[],mediaEnrichmentBlocked:false,
    searchTimer:null, guideScrollTimer:null, channelNowNextTimer:null, mediaSearchTimer:null,
    window:{clearTimeout() {}}, document:{querySelectorAll:() => screens, querySelector:() => element('header')},
    byId, element, button(label, className, click) { return Object.assign(element('button', className, label), {click}); },
    clear(node) { while (node.firstChild) node.removeChild(node.firstChild); },
    text(node, value) { node.textContent = value; }, t:value => value, cap:() => true,
    core:{appLanguages:() => '[]'}, cancelPlayerZap() {}, cancelPreviewIdleTimer() {}, status() {}, scheduleArtwork() {},
    applyUiLanguage(code) { env.uiLanguage = code; }, array:value => value || [],
    routeAfterLanguage() { calls.push(['startup']); },
    showSettings(key) { calls.push(['settings', key]); },
    query(action, {code}) { calls.push([action, code]); return Promise.resolve({languageSelected:true, languageCode:code}); },
    focus(node) {
      focused.push({node, languageCount:byId('language-list').children.length,
        profileCount:byId('profile-list').children.length});
    }};
  vm.createContext(env); vm.runInContext(handlers, env);
  return {env, view, byId, focused, calls, settle:() => new Promise(resolve => setImmediate(resolve))};
}

test('initial library preparation exposes the four independent statuses and recovery actions', () => {
  const node = declarations.find(row => row.type === 'FunctionDeclaration' && row.id.name === 'renderSetupProgress');
  assert.ok(node, 'the initial source load must render a progress panel');
  assert.match(markup, /id="setup-progress"[^>]*hidden/);
  const kit = harness();
  vm.runInContext(source.slice(node.start, node.end), kit.env);
  kit.view.setupLoad = { message:'Loading library' };
  kit.env.renderSetupProgress({sections:{live:{status:'ready'},movie:{status:'empty'},epg:{status:'pending'}}});
  assert.equal(kit.byId('setup-progress').hidden,false);
  assert.equal(kit.byId('setup-progress-live').textContent,'Ready');
  assert.equal(kit.byId('setup-progress-movie').textContent,'No items');
  assert.equal(kit.byId('setup-progress-epg').textContent,'Waiting');
  assert.equal(kit.byId('setup-load-retry').hidden,true);
  kit.view.setupLoad.error = true;
  kit.env.renderSetupProgress();
  assert.equal(kit.byId('setup-load-retry').hidden,false);
  assert.equal(kit.byId('setup-load-edit').hidden,false);
  assert.equal(kit.byId('setup-progress-stages').hidden,true);
  assert.equal(kit.byId('setup-load-refresh').hidden,true);
  kit.view.profile = {id:'cloud',source:'cloud'};
  kit.view.setupLoad.config = {id:'bad',kind:'m3u'};
  kit.env.renderSetupProgress();
  assert.equal(kit.byId('setup-load-refresh').hidden,false);
});

test('provider URL arrows move the caret while editing, and IME Cancel ends editing', () => {
  const kit = harness();
  const input = {
    value:'https://provider.invalid', readOnly:false, selectionStart:6, selectionEnd:6,
    hasAttribute(name) { return ['data-editable', 'data-provider-url'].includes(name); },
    setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; },
  };
  Object.assign(kit.env, {seekHold:null, endEditing(node) { node.readOnly = true; }});
  kit.env.document.activeElement = input;
  const onKey = declarations.find(row => row.type === 'FunctionDeclaration' && row.id.name === 'onKey');
  vm.runInContext(source.slice(onKey.start, onKey.end), kit.env);
  for (const [keyCode, caret] of [[37,5], [37,4], [39,5]]) {
    kit.env.onKey({keyCode, preventDefault() {}});
    assert.equal(input.selectionStart, caret);
    assert.equal(input.selectionEnd, caret);
    assert.equal(input.readOnly, false);
    assert.equal(kit.env.document.activeElement, input);
  }
  kit.env.onKey({keyCode:65385, preventDefault() {}});
  assert.equal(input.readOnly, true);
});

test('language entry focuses the selected language once after rendering, including reentry', () => {
  const kit = harness();
  for (const fromSettings of [false, true]) {
    kit.focused.length = 0; kit.env.showLanguage(fromSettings);
    assert.equal(kit.focused.length, 1);
    assert.equal(kit.focused[0].node.firstChild.textContent, 'Polski');
    assert.equal(kit.focused[0].languageCount, 2);
    assert.equal(kit.view.languageReturn, fromSettings);
  }
});

test('language entry keeps first-language and empty-list Continue fallbacks', () => {
  const kit = harness(); kit.env.uiLanguage = 'unknown'; kit.env.showLanguage(false);
  assert.equal(kit.focused.length, 1);
  assert.equal(kit.focused[0].node.firstChild.textContent, 'English');
  kit.view.languages = []; kit.focused.length = 0; kit.env.showLanguage(false);
  assert.equal(kit.focused.length, 1);
  assert.equal(kit.focused[0].node, kit.byId('language-continue'));
});

test('one first-run language activation saves the code before advancing', async () => {
  const kit = harness(); kit.env.showLanguage(false);
  const english = kit.byId('language-list').firstChild;
  english.click(); english.click();
  assert.deepEqual(kit.calls, [['language.set', 'en']]);
  assert.equal(kit.byId('language-continue').hidden, true);
  await kit.settle();
  assert.deepEqual(kit.calls, [['language.set', 'en'], ['startup']]);
  assert.equal(kit.view.languageCode, 'en');
  assert.equal(kit.view.languageSelected, true);
});

test('settings language selection previews and focuses Continue without saving', () => {
  const kit = harness(); kit.env.showLanguage(true);
  kit.byId('language-list').firstChild.click();
  assert.equal(kit.env.uiLanguage, 'en');
  assert.equal(kit.byId('language-continue').hidden, false);
  assert.equal(kit.focused.at(-1).node, kit.byId('language-continue'));
  assert.deepEqual(kit.calls, []);
});

test('an unsuccessful first-run save stays on the language list and allows retry', async () => {
  const kit = harness(); kit.env.showLanguage(false);
  const save = kit.env.query;
  kit.env.query = () => Promise.reject(new Error('Write failed'));
  kit.byId('language-list').firstChild.click(); await kit.settle();
  assert.equal(kit.view.screen, 'language');
  assert.equal(kit.focused.at(-1).node, kit.byId('language-list').firstChild);
  assert.ok(kit.byId('language-error').textContent);
  kit.env.query = save;
  kit.byId('language-list').firstChild.click(); await kit.settle();
  assert.deepEqual(kit.calls, [['language.set', 'en'], ['startup']]);
});

test('profile entry focuses the rendered first profile once and keeps Add profile fallback', () => {
  const kit = harness(); kit.env.showProfiles();
  assert.equal(kit.focused.length, 1);
  assert.equal(kit.focused[0].node, kit.byId('profile-list').firstChild);
  assert.equal(kit.focused[0].profileCount, 2);
  kit.view.profiles = []; kit.focused.length = 0; kit.env.showProfiles();
  assert.equal(kit.focused.length, 1);
  assert.equal(kit.focused[0].node, kit.byId('add-profile'));
});

test('ordinary screen transitions retain default and explicit focus targets', () => {
  const kit = harness(), target = {tag:'button'};
  kit.byId('home-view').appendChild(target); kit.env.showScreen('home');
  assert.equal(kit.focused[0].node, target);
  const explicit = {tag:'button'}; kit.env.showScreen('home', explicit);
  assert.equal(kit.focused[1].node, explicit);
});
