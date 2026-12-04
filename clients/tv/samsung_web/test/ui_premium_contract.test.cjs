'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

const source = fs.readFileSync(path.join(__dirname, '../ui/app.js'), 'utf8');
const names = ['dialog', 'closeDialog', 'readTrialOffer', 'refreshHomeTrial', 'showTrialDialog', 'stylePremiumDialog', 'renderPremiumPreview', 'trialTerms', 'openTrialCheckout', 'onKey'];
const declarations = acorn.parse(source, {ecmaVersion:2022}).body[0].expression.callee.body.body;
const handlers = declarations.filter(node => node.type === 'FunctionDeclaration' && names.includes(node.id.name))
  .map(node => source.slice(node.start, node.end)).join('\n');

function harness(reducedMotion = false) {
  const dialogs = [], timers = new Map(), qrLinks = [], requests = [];
  const trial = {url:'https://panel.invalid/?billing=1&trial=1'};
  let now = 0, nextTimer = 0;
  function element(tag, className = '', textContent = '') {
    const attributes = new Map(), children = [];
    return {tag, className, textContent, children,
      classList:{add() {}, remove() {}},
      get firstChild() { return children[0] || null; },
      setAttribute(key, value) { attributes.set(key, value); },
      getAttribute(key) { return attributes.get(key); },
      appendChild(child) { children.push(child); child.parentNode = this; },
      insertBefore(child, reference) { children.splice(children.indexOf(reference), 0, child); child.parentNode = this; },
      removeChild(child) { children.splice(children.indexOf(child), 1); },
      querySelector() { return element('span'); }, querySelectorAll() { return []; },
      addEventListener(event, callback) { this[event] = callback; },
      cloneNode() { return element(tag, className, textContent); },
    };
  }
  const previewTemplates = element('div');
  previewTemplates.querySelector = selector => element('div', '', /"([a-z]+)"/.exec(selector)[1]);
  const layer = element('div'), entry = element('button'), body = element('body'), tile = element('button');
  const document = {activeElement:entry, body, hidden:false};
  const media = {matches:reducedMotion, addListener() {}, removeListener() {}};
  function advance(ms) {
    const end = now + ms;
    while (true) {
      const step = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
      if (!step || step[1].at > end) break;
      const [id, timer] = step;
      timers.delete(id); now = timer.at; timer.callback();
    }
    now = end;
  }
  function button(label, className, callback) {
    return Object.assign(element('button', className, label), {click:callback});
  }
  const env = {dialogs, document, element, button, uiLanguage:'en', view:{screen:'home', trialRequest:0},
    hideTimer:null, seekHold:null, stopSeekHold() {}, cancelPlayerZap() {}, syncPreviewIdleTimer() {},
    window:{matchMedia:() => media, clearTimeout:id => timers.delete(id), setTimeout(callback, ms) {
      const id = ++nextTimer; timers.set(id, {at:now + ms, callback}); return id;
    }},
    cap:() => true, t:value => value, clear(node) { while (node.firstChild) node.removeChild(node.firstChild); },
    text(node, value) { node.textContent = value; },
    byId:id => ({'premium-preview-templates':previewTemplates, 'home-trial':tile, 'home-live':entry}[id] || layer),
    query(action) { requests.push(action); return Promise.resolve(action === 'supporter.trial' ? trial : {}); },
    focus(node) { document.activeElement = node; }, visible:Boolean, resetPreviewIdleTimer() {},
    dialogButton(record, label, action) { const result = button(label, '', action); record.actions.appendChild(result); return result; },
    core:{pairingQrDataUri(url) { qrLinks.push(url); return 'data:image/png;base64,QQ=='; }},
  };
  vm.createContext(env); vm.runInContext(handlers, env);
  function open(benefit) {
    env.showTrialDialog(trial, benefit);
    return dialogs.at(-1);
  }
  function choices(record) { return record.body.firstChild.children[1]?.children || []; }
  function selected(record) { return choices(record).find(node => node.getAttribute('aria-pressed') === 'true')?.firstChild?.textContent; }
  return {advance, choices, selected, document, entry, env, open, qrLinks, requests, tile, timers};
}

test('opening an eligible Premium offer focuses Start free trial and waits for activation to display the QR', () => {
  const kit = harness(); kit.open();
  assert.equal(kit.document.activeElement.textContent, 'Start free trial');
  assert.deepEqual(kit.qrLinks, []);
  kit.document.activeElement.click();
  assert.deepEqual(kit.qrLinks, ['https://panel.invalid/?billing=1&trial=1']);
  assert.equal(kit.timers.size, 0, 'rotation pauses while checkout is open');
});

test('checkout keeps the QR visible and only launches the browser after explicit activation', async () => {
  const kit = harness(); kit.open();
  kit.document.activeElement.click();
  const checkout = kit.env.dialogs.at(-1), browser = kit.document.activeElement;
  assert.equal(checkout.node.firstChild.textContent, 'TVBro Premium');
  assert.equal(browser.textContent, 'Open in browser');
  assert.equal(kit.requests.length, 0);
  assert.deepEqual(kit.qrLinks, ['https://panel.invalid/?billing=1&trial=1']);
  kit.env.query = (action, args) => {
    assert.equal(action, 'supporter.trialOpen');
    assert.equal(args.language, 'en');
    assert.equal(args.url, undefined);
    return Promise.reject(Error('No browser handler'));
  };
  browser.click();
  await new Promise(resolve => setImmediate(resolve));
  assert.match(checkout.error.textContent, /Scan the code or enter the address/);
  assert.equal(kit.env.dialogs.at(-1), checkout);
  const back = checkout.actions.children.find(node => node.textContent === 'Back to the offer');
  back.click();
  assert.equal(kit.document.activeElement.textContent, 'Start free trial');
});

test('checkout keeps QR and access refresh when the browser is unavailable', () => {
  const kit = harness();
  kit.env.cap = key => key !== 'supporterTrialBrowser';
  kit.open();
  kit.document.activeElement.click();
  assert.equal(kit.document.activeElement.textContent, 'Refresh access');
  assert.deepEqual(kit.qrLinks, ['https://panel.invalid/?billing=1&trial=1']);
  assert.equal(kit.requests.length, 0);
});

test('holding remote OK after Start free trial does not open the browser', () => {
  const kit = harness(); kit.open();
  kit.env.onKey({keyCode:13, preventDefault() {}});
  assert.equal(kit.document.activeElement.textContent, 'Open in browser');
  kit.env.onKey({keyCode:13, repeat:true, preventDefault() {}});
  assert.deepEqual(kit.requests, []);
});

test('auto rotation keeps focus and manual selection resets the five-second timer', () => {
  const kit = harness(), offer = kit.open(), cta = kit.document.activeElement;
  assert.equal(kit.selected(offer), 'cloud');
  kit.advance(5000);
  assert.equal(kit.selected(offer), 'resume');
  assert.equal(kit.document.activeElement, cta);
  kit.advance(4000);
  const favorites = kit.choices(offer)[2]; kit.env.focus(favorites); favorites.click();
  kit.advance(4999);
  assert.equal(kit.selected(offer), 'favorites');
  kit.advance(1);
  assert.equal(kit.selected(offer), 'support');
  assert.equal(kit.document.activeElement, favorites);
});

test('reduced motion keeps the contextual example selected until manual input', () => {
  const kit = harness(true), offer = kit.open('resume');
  kit.advance(20000);
  assert.equal(kit.selected(offer), 'resume');
  kit.choices(offer)[0].click();
  assert.equal(kit.selected(offer), 'cloud');
});

test('Back closes the offer, cancels rotation and restores the previous focus', () => {
  const kit = harness(), offer = kit.open();
  assert.equal(kit.timers.size, 1);
  kit.env.closeDialog(true, offer);
  assert.equal(kit.timers.size, 0);
  assert.equal(kit.document.activeElement, kit.entry);
});

test('eligible Home intro opens once while its tile can always reopen the offer', async () => {
  const kit = harness();
  await kit.env.refreshHomeTrial(false);
  assert.equal(kit.env.dialogs.length, 1);
  assert.equal(kit.tile.hidden, false);
  kit.env.closeDialog(true);
  await kit.env.refreshHomeTrial(false);
  assert.equal(kit.env.dialogs.length, 0);
  kit.env.focus(kit.tile);
  await kit.env.refreshHomeTrial(true);
  assert.equal(kit.env.dialogs.length, 1);
  assert.equal(kit.requests.filter(action => action === 'supporter.trialSeen').length, 1);
  kit.env.closeDialog(true);
  assert.equal(kit.document.activeElement, kit.tile);
});
