'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

// Execute the shipped details handlers; only DOM, provider IO and native playback are doubled.
const source = fs.readFileSync(path.join(__dirname, '../ui/app.js'), 'utf8');
const declarations = acorn.parse(source, {ecmaVersion:2022}).body[0].expression.callee.body.body;
const names = ['openEntry','showDetails','detailsDuration','runtimeLabel','detailsCurrent','renderDetailsInformation','loadDetailsSeasons',
  'selectDetailsSeason','selectDetailsEpisode','toggleDetailsSeason','renderEpisodeWindow','updateEpisodeProgress','startDetailsPlayback','discardDetails',
  'restoreDetails','moveDetails','time','updateSeriesProgress','episodeNumberLabel','episodeSummaryLabel',
  'favoriteError','supporterDialog','supporterQr','openSupporterQr','openPremiumPlans','resumeSupporterDialog','chooseResume','dialogButton','showMedia','resetMediaMetadata','pumpMediaEnrichment'];
const handlers = declarations.filter(node => node.type === 'FunctionDeclaration' && names.includes(node.id.name))
  .map(node => source.slice(node.start,node.end)).join('\n');

test('film details show writers, producers and confirmed awards', () => {
  const kit = harness();
  const record = kit.env.showDetails({id:'film',kind:'movie',title:'Film',info:{
    writers:['A Writer'],producers:['A Producer'],awards:['Golden Lion'],
  }},'source');
  assert.match(record.content.textContent, /ScreenplayA Writer/);
  assert.match(record.content.textContent, /ProducersA Producer/);
  assert.match(record.content.textContent, /Awards wonGolden Lion/);
});

test('movie badges and information use the parsed duration and omit an unconfirmed short value', () => {
  const kit = harness();
  const item = {id:'film',kind:'movie',title:'Film',durationSeconds:159,info:{durationSeconds:9540}};
  const verified = kit.env.showDetails(item,'source');
  assert.equal(verified.node.querySelector('.details-badges').textContent, '159 min');
  assert.match(verified.content.textContent, /Duration159 min/);
  const unknown = kit.env.showDetails({...item,info:{durationSeconds:null}},'source');
  assert.equal(unknown.node.querySelector('.details-badges').textContent, '');
  assert.doesNotMatch(unknown.content.textContent, /Duration/);
});

test('a trailer search is labeled separately from a known video', () => {
  const kit = harness({trailer:true});
  const item = {id:'film',kind:'movie',title:'Film',trailerUrl:'https://www.youtube.com/results?search_query=Film'};
  const fallback = kit.env.showDetails({...item,hasTrailer:false},'source');
  assert.match(fallback.node.querySelector('.details-actions').textContent, /Find trailer on YouTube/);
  const direct = kit.env.showDetails({...item,hasTrailer:true,trailerUrl:'https://www.youtube.com/watch?v=abcdefghijk'},'source');
  assert.match(direct.node.querySelector('.details-actions').textContent, /Watch trailer/);
});

test('episode Down moves to the series information and leaves playback on the card', async () => {
  const kit = harness();
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series',info:{
    writers:['A Writer'],producers:['A Producer'],awards:['Golden Lion'],
  }},'source');
  await kit.settle();
  const section = record.seasons[0];
  const card = section.rail.querySelector('.episode-card');
  assert.ok(card);
  assert.equal(record.node.querySelector('.episode-details-button'), null);
  assert.match(record.content.textContent, /ScreenplayA Writer/);
  assert.match(record.content.textContent, /ProducersA Producer/);
  assert.match(record.content.textContent, /Awards wonGolden Lion/);
  kit.env.focus(card);
  assert.equal(kit.env.moveDetails(40,card),true);
  assert.ok(kit.env.document.activeElement === record.content.querySelector('.details-info-row'));
  assert.equal(kit.calls.some(([action]) => action === 'play'),false);
});

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return {promise,resolve};
}
function harness(options = {}) {
  const calls = [], nodes = new Map();
  let env;
  class Node {
    constructor(tag, className, value) {
      this.tagName = tag; this.className = className || ''; this.value = value || '';
      this.children = []; this.attributes = {}; this.events = {}; this.style = {};
      this.hidden = false; this.disabled = false; this.scrollTop = 0; this.scrollLeft = 0;
      this.classList = {
        add:name => { if (!this.className.split(' ').includes(name)) this.className += ' ' + name; },
        remove:name => { this.className = this.className.split(' ').filter(value => value !== name).join(' '); },
        contains:name => this.className.split(' ').includes(name)
      };
    }
    get textContent() { return this.value + this.children.map(child => child.textContent).join(''); }
    set textContent(value) { this.value = String(value); this.children = []; }
    get firstChild() { return this.children[0]; }
    insertBefore(child, reference) { this.children.splice(this.children.indexOf(reference),0,child); child.parentNode = this; }
    appendChild(child) { if (child.parentNode) child.parentNode.removeChild(child); this.children.push(child); child.parentNode = this; return child; }
    removeChild(child) {
      if (child.contains(env.document.activeElement)) env.document.activeElement = null;
      this.children.splice(this.children.indexOf(child),1); child.parentNode = null; return child;
    }
    contains(target) { return this === target || this.children.some(child => child.contains(target)); }
    setAttribute(name,value) { this.attributes[name] = String(value); }
    getAttribute(name) { return this.attributes[name] == null ? null : this.attributes[name]; }
    addEventListener(name,action) { (this.events[name] || (this.events[name] = [])).push(action); }
    querySelectorAll(selector) {
      const matches = [], className = /^\.([^\[]+)/.exec(selector), attribute = /\[([^=\]]+)(?:="([^"]*)")?\]/.exec(selector);
      function walk(parent) { parent.children.forEach(child => {
        if ((!className || child.className.split(' ').includes(className[1])) &&
          (!attribute || (attribute[2] == null ? child.getAttribute(attribute[1]) != null : child.getAttribute(attribute[1]) === attribute[2]))) matches.push(child);
        walk(child);
      }); }
      walk(this); return matches;
    }
    querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
  }
  const season = {id:'season-1',kind:'season',title:'Season 1',year:'2025',description:'Season-specific overview.'};
  const episodes = Array.from({length:options.count || 120},(_,index) =>
    ({id:'episode-'+index,kind:'episode',title:'Episode '+(index+1),episodeNumber:index+1}));
  const modal = new Node('div'); modal.hidden = true; nodes.set('modal-layer',modal);
  const body = new Node('body');
  env = {Promise,Math,Number,String,Object,view:{screen:'media',request:1,mediaRequest:0,source:{id:'source'},profile:{id:'profile'}},
    mediaMetadataRequest:null,mediaMetadataSource:null,mediaMetadataProfile:null,mediaMetadata:Object.create(null),
    mediaMetadataOrder:[],mediaEnrichmentQueue:[],mediaEnrichmentBlocked:false,mediaEnrichmentActive:false,
    renderPremiumPreview(record, initial) { record.initialBenefit = initial; },
    dialogs:[],suspendedDetails:null,detailsStart:null,document:{activeElement:null,body},
    contentArgs:item => ({item,sourceId:'source'}),
    contextFor:() => Promise.resolve(),
    status() {},
    byId:id => nodes.get(id),
    element:(tag,className,value) => new Node(tag,className,value),
    clear(target) { [...target.children].forEach(child => target.removeChild(child)); },
    text(target,value) { target.textContent = String(value); },
    t(value,args) { return value.replace(/\{(\w+)\}/g,(_,key) => args[key]); },
    array:value => Array.isArray(value) ? value : value && value.items || [],
    cap:name => name === 'favorites' && !!options.favorites || name === 'resume' && !!options.resume || name === 'trailer' && !!options.trailer,
    core: {pairingQrDataUri: () => 'data:image/svg+xml,qr'},
    window: {setTimeout},
    message:error => error.message,
    image(url,className,parent) { const image = new Node('img',className); image.url = url; parent.appendChild(image); },
    button(label,className,action) {
      const target = new Node('button',className,label);
      target.setAttribute('data-nav','');
      target.click = () => { if (!target.disabled) return action(); }; return target;
    },
    dialog(title) {
      const node = new Node('section'), content = new Node('div'), error = new Node('p'), actions = new Node('div');
      node.appendChild(new Node('h2','',title)); node.appendChild(content); node.appendChild(error); node.appendChild(actions); modal.appendChild(node); modal.hidden = false;
      const record = {node,body:content,error,actions}; env.dialogs.push(record); body.classList.add('dialog-open'); return record;
    },
    closeDialog(restore,record) {
      record = record || env.dialogs[env.dialogs.length-1]; record.closed = true;
      env.dialogs.splice(env.dialogs.indexOf(record),1); if (record.node.parentNode) record.node.parentNode.removeChild(record.node);
    },
    focus(target) { if (!target) return; env.document.activeElement = target; (target.events.focus || []).forEach(action => action()); },
    afterLoadingPaint:() => Promise.resolve(),
    report(error) { throw error; },
    query(action,args) {
      calls.push([action,args]);
      if (options.query) { const result = options.query(action,args); if (result !== undefined) return result; }
      if (action === 'media.children') return Promise.resolve({items:args.item.kind === 'series' ? [season] : episodes});
      if (action === 'media.progress') return Promise.resolve({positions:{},resumeAllowed:true});
      if (action === 'favorites.list') return Promise.resolve([]);
      return Promise.resolve({configured:false});
    },
    playContent(args) { calls.push(['play',args]); },
  };
  vm.createContext(env); vm.runInContext(handlers,env);
  return {env,calls,modal,season,episodes,
    settle:() => new Promise(resolve => setImmediate(resolve)),
    async series() {
      const record = env.showDetails({id:'series',kind:'series',title:'Series'},'source');
      await this.settle(); return record;
    }};
}

test('movie details open with an available play action while provider metadata loads', async () => {
  const details = deferred();
  const kit = harness({query:action => action === 'media.details' ? details.promise : undefined});
  kit.env.openEntry({id:'m',kind:'movie',title:'Movie'});
  await kit.settle();
  const record = kit.env.dialogs.at(-1), primary = record && record.primary;
  assert.ok(primary && !primary.disabled);
  assert.match(record.content.textContent,/Loading provider details/);
  assert.ok(kit.env.document.activeElement === primary);
  details.resolve({id:'m',kind:'movie',title:'Movie',description:'Provider synopsis',info:{writers:['Writer']}});
  await kit.settle();
  assert.ok(kit.env.dialogs.at(-1) === record);
  assert.ok(kit.env.document.activeElement === primary);
  assert.match(record.node.textContent,/Provider synopsis/);
  assert.match(record.content.textContent,/ScreenplayWriter/);
});

test('a provider details error exposes a retry without closing the eager details sheet', async () => {
  let attempts=0;
  const kit=harness({query(action) {
    if (action === 'media.details') {
      attempts++;
      return attempts === 1 ? Promise.reject(new Error('offline')) : Promise.resolve({id:'m',kind:'movie',title:'Movie',description:'Provider synopsis'});
    }
  }});
  kit.env.openEntry({id:'m',kind:'movie',title:'Movie'});
  await kit.settle();
  const record=kit.env.dialogs.at(-1), retry=record.node.querySelector('.details-metadata-retry');
  assert.ok(retry && !retry.hidden);
  assert.match(record.content.textContent,/offline/);
  retry.click(); await kit.settle();
  assert.equal(kit.env.dialogs.at(-1),record);
  assert.equal(attempts,2);
  assert.match(record.node.textContent,/Provider synopsis/);
  assert.equal(retry.hidden,true);
});
test('updated provider information keeps the focused detail when rows are added', async () => {
  const details = deferred();
  const kit = harness({query:action => action === 'media.details' ? details.promise : undefined});
  kit.env.openEntry({id:'m',kind:'movie',title:'Movie',info:{directors:['Director']}});
  await kit.settle();
  const record=kit.env.dialogs.at(-1);
  kit.env.focus(record.content.querySelector('.details-info-row'));
  details.resolve({id:'m',kind:'movie',title:'Movie',info:{originalTitle:'Original',directors:['Director']}});
  await kit.settle();
  assert.match(kit.env.document.activeElement.textContent,/DirectorDirector/);
});

test('confirming a season moves focus to episode one without starting playback', async () => {
  const kit = harness();
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'}, 'source');
  await kit.settle();
  const season = record.seasons[0];
  kit.env.focus(season.header);
  season.header.click();
  await kit.settle();
  assert.ok(kit.env.document.activeElement === season.rail.querySelector('.episode-card'));
  assert.ok(!kit.calls.some(([action]) => action === 'play'));
  assert.match(season.node.textContent, /2025 · Episodes: 120/);
  assert.match(season.node.textContent, /Season-specific overview/);
});

test('keyless series details identify TVmaze and link its license', async () => {
  const kit=harness();
  const record=kit.env.showDetails({id:'series',kind:'series',title:'Series',extra:{metadata:{tvmaze:{id:42}}}},'source');
  await kit.settle();
  const attribution=record.node.querySelector('.details-attribution');
  assert.ok(attribution);
  assert.match(attribution.textContent,/TVmaze/);
  assert.deepEqual(attribution.children.filter(node=>node.tagName==='a').map(node=>node.getAttribute('href')),
    ['https://www.tvmaze.com/shows/42','https://creativecommons.org/licenses/by-sa/4.0/']);
});

test('public movie details credit the Wikipedia excerpt and displayed Commons images', async () => {
  const kit = harness();
  const licensing = {commons_license:'CC BY 4.0',commons_license_url:'https://creativecommons.org/licenses/by/4.0/'};
  const record = kit.env.showDetails({id:'film',kind:'movie',title:'Film',description:'Public synopsis',
    info:{cast:[{name:'Actor',photoUrl:'https://images.test/provider-actor.jpg',photoFallbackUrls:['https://images.test/actor.jpg']}]},extra:{metadata:{wikimedia:{
      id:'Q42',wikipedia_url:'https://en.wikipedia.org/wiki/Film',commons_url:'https://commons.wikimedia.org/wiki/File:Poster.jpg',
      commons_artist:'Poster creator',...licensing,cast_photos:{
        actor:{photo_url:'https://images.test/actor.jpg',commons_url:'https://commons.wikimedia.org/wiki/File:Actor.jpg',commons_artist:'Portrait creator',...licensing},
        unused:{photo_url:'https://images.test/unused.jpg',commons_url:'https://commons.wikimedia.org/wiki/File:Unused.jpg'},
      },
    }}}},'source');
  await kit.settle();
  const attribution = record.node.querySelector('.details-attribution');
  assert.ok(attribution);
  assert.equal(record.node.querySelectorAll('.details-attribution').length,1);
  assert.deepEqual(attribution.children.filter(node => node.tagName === 'a').map(node => [node.textContent,node.getAttribute('href')]), [
    ['Wikidata','https://www.wikidata.org/wiki/Q42'],
    ['Wikipedia (excerpt)','https://en.wikipedia.org/wiki/Film'],
    ['CC BY-SA 4.0','https://creativecommons.org/licenses/by-sa/4.0/'],
    ['Wikimedia Commons · Poster creator','https://commons.wikimedia.org/wiki/File:Poster.jpg'],
    ['CC BY 4.0','https://creativecommons.org/licenses/by/4.0/'],
    ['Actor · Portrait creator','https://commons.wikimedia.org/wiki/File:Actor.jpg'],
    ['CC BY 4.0','https://creativecommons.org/licenses/by/4.0/'],
  ]);
  assert.equal(record.node.querySelector('.details-metadata-status').textContent, 'Details from your provider and saved metadata.');
});

for (const resumeAllowed of [false, true]) test('a saved movie offers explicit play from start, Supporter='+resumeAllowed, async () => {
  const item = {id:'movie-1',kind:'movie',title:'Movie'};
  const kit = harness({query(action) {
    if (action === 'media.progress') return Promise.resolve({positions:{'movie-1':{position:120,finished:false}},resumeAllowed});
  }});
  const record = kit.env.showDetails(item,'source');
  await kit.settle();
  const actions = record.node.querySelector('.details-actions');
  const start = actions.children.find(node => node.textContent === 'From start' && !node.hidden);
  assert.ok(start);
  assert.equal(record.primary.textContent,'Resume from 2:00');
  start.click();
  assert.equal(kit.calls.find(([method]) => method === 'play')[1].resumeMode,'beginning');
});

test('a saved movie opens its Supporter offer with free playback focused', async () => {
  const item = {id:'movie-1',kind:'movie',title:'Movie'};
  const kit = harness({resume:true,query(action) {
    if (action === 'media.progress') return Promise.resolve({positions:{'movie-1':{position:125,duration:500,finished:false}},resumeAllowed:false});
    if (action === 'resume.get') return Promise.resolve({position:125,duration:500,allowed:false});
  }});
  const details = kit.env.showDetails(item,'source');
  await kit.settle(); details.primary.click(); await kit.settle();
  const gate = kit.env.dialogs.at(-1), focused = kit.env.document.activeElement;
  assert.match(gate.node.textContent,/TVBro Premium/);
  assert.equal(gate.initialBenefit,'resume');
  assert.match(gate.body.textContent,/Continue watching “Movie”/);
  assert.equal(gate.body.querySelector('.resume-supporter-progress').value,125);
  assert.equal(focused.textContent,'Watch from beginning');
  assert.equal(kit.calls.some(([action]) => action === 'play'),false);
  focused.click();
  assert.equal(kit.calls.find(([action]) => action === 'play')[1].resumeMode,'beginning');
});

test('a saved movie resumes directly with assigned Supporter access', async () => {
  const item = {id:'movie-1',kind:'movie',title:'Movie'};
  const kit = harness({resume:true,query(action) {
    if (action === 'resume.get') return Promise.resolve({position:125,duration:500,allowed:true});
  }});
  const details = kit.env.showDetails(item,'source');
  details.primary.click(); await kit.settle();
  assert.equal(kit.calls.find(([action]) => action === 'play')[1].resumeMode,'resume');
  assert.equal(kit.calls.some(([action]) => action === 'settings.get'),false);
});

test('the resume offer shows the panel QR and rechecks access for this device before resuming', async () => {
  const item = {id:'episode-0',kind:'episode',title:'Pilot'};
  let allowed = false;
  const kit = harness({resume:true,query(action,args) {
    if (action === 'resume.get') return Promise.resolve({position:125,duration:500,allowed});
    if (action === 'settings.get') return Promise.resolve({supporterUrl:'https://panel.fixture/?billing=1',autoSyncAllowed:args && args.refreshSupporter === true && allowed});
  }});
  const details = kit.env.showDetails(item,'source');
  kit.env.chooseResume(item,'source',details); await kit.settle();
  const gate = kit.env.dialogs.at(-1);
  gate.actions.children.find(node => node.textContent === 'See offer').click();
  const offer = kit.env.dialogs.at(-1);
  assert.equal(offer.body.querySelector('.supporter-qr').src,'data:image/svg+xml,qr');
  assert.match(offer.body.textContent,/https:\/\/panel\.fixture\/\?billing=1/);
  offer.actions.firstChild.click();
  gate.actions.children.find(node => node.textContent === 'I already have access').click();
  assert.equal(kit.env.document.activeElement.textContent,'Check access');
  const check = kit.env.dialogs.at(-1);
  const checkAccess = check.actions.firstChild;
  checkAccess.click(); await kit.settle();
  assert.match(check.error.textContent,/TVBro Premium is not active on this device yet/);
  assert.equal(kit.calls.some(([action]) => action === 'play'),false);
  allowed = true;
  checkAccess.click(); await kit.settle();
  assert.equal(kit.calls.filter(([action,args]) => action === 'settings.get' && args && args.refreshSupporter).length,2);
  assert.equal(kit.calls.find(([action]) => action === 'play')[1].resumeMode,'resume');
});

test('returning from playback keeps the freshly watched label when an older progress lookup finishes last', async () => {
  const progress = [];
  const kit = harness({query(action) { if (action === 'media.progress') { const request = deferred(); progress.push(request); return request.promise; } }});
  const record = await kit.series(), section = record.seasons[0];
  assert.equal(progress.length,1);
  kit.env.startDetailsPlayback(record,kit.episodes[0],'beginning');
  assert.equal(kit.modal.hidden,true);
  assert.equal(kit.env.restoreDetails(),true);
  assert.equal(progress.length,2);
  progress[1].resolve({positions:{'episode-0':{position:100,duration:100,progress:1,finished:true}}}); await kit.settle();
  const card = section.rail.querySelector('[data-episode-index="0"]');
  assert.equal(card.querySelector('.episode-position').textContent,'Watched');
  progress[0].resolve({positions:{'episode-0':{position:20,duration:100,progress:0.2,finished:false}}}); await kit.settle();
  assert.equal(card.querySelector('.episode-position').textContent,'Watched');
  assert.equal(card.querySelector('.episode-progress-fill').style.width,'100%');
});

test('restoring details removes a still-open player dialog before replacing its stack', async () => {
  const kit = harness(), record = await kit.series();
  kit.env.startDetailsPlayback(record,kit.episodes[0],'beginning');
  const playerDialog = kit.env.dialog('Playback settings');
  assert.equal(kit.env.restoreDetails(),true);
  assert.equal(playerDialog.closed,true);
  assert.equal(playerDialog.node.parentNode,null);
  assert.equal(kit.env.dialogs.length,1);
  assert.equal(kit.env.dialogs[0],record);
});

for (const changed of ['closed','source request','profile']) {
  test('a delayed progress response cannot update details after '+changed+' changes', async () => {
    const pending = deferred(), kit = harness({query:action => action === 'media.progress' ? pending.promise : undefined});
    const record = await kit.series(), card = record.seasons[0].rail.querySelector('.episode-card');
    if (changed === 'closed') kit.env.closeDialog(false,record);
    else if (changed === 'source request') kit.env.view.request++;
    else kit.env.view.profile = {id:'other-profile'};
    pending.resolve({positions:{'episode-0':{position:100,duration:100,finished:true}}}); await kit.settle();
    assert.equal(card.querySelector('.episode-position'),null);
    if (changed === 'closed') assert.equal(kit.modal.children.length,0);
    assert.equal(kit.env.detailsCurrent(record),false);
  });
}

for (const changed of ['source request','profile']) {
  test('returning after a different '+changed+' discards the old details sheet', async () => {
    const kit = harness(), record = await kit.series();
    kit.env.startDetailsPlayback(record,kit.episodes[0],'beginning');
    if (changed === 'source request') { kit.env.view.source = {id:'other-source'}; kit.env.view.request++; }
    else kit.env.view.profile = {id:'other-profile'};
    assert.equal(kit.env.restoreDetails(),false);
    assert.equal(kit.modal.hidden,true);
    assert.equal(kit.modal.children.length,0);
    assert.equal(kit.env.detailsCurrent(record),false);
  });
}

test('playback return restores the selected episode and scroll without fetching its loaded season again', async () => {
  const kit = harness(), record = await kit.series(), section = record.seasons[0];
  kit.env.renderEpisodeWindow(section,25,true); section.rail.scrollLeft = 25*252; record.scroll.scrollTop = 840;
  const childReads = kit.calls.filter(row => row[0] === 'media.children').length;
  section.rail.querySelector('[data-episode-index="25"]').click(); await kit.settle();
  assert.equal(kit.modal.hidden,true);
  assert.equal(kit.calls.at(-1)[0],'play');
  section.rail.scrollLeft = 0; record.scroll.scrollTop = 0;
  assert.equal(kit.env.restoreDetails(),true);
  assert.equal(kit.modal.hidden,false);
  assert.equal(kit.env.document.activeElement.episodeIndex,25);
  assert.equal(section.rail.scrollLeft,25*252);
  assert.equal(record.scroll.scrollTop,840);
  assert.equal(section.header.getAttribute('aria-expanded'),'true');
  assert.equal(section.rail.querySelectorAll('.episode-card').length,12);
  assert.equal(kit.calls.filter(row => row[0] === 'media.children').length,childReads);
  assert.equal(Object.hasOwn(kit.env.view.episodes,'details'),false,'episode navigation must not retain the entire details DOM');
});

test('an initial favorites response arriving after a successful toggle cannot undo the visible favorite state', async () => {
  const list = deferred(), toggle = deferred();
  const kit = harness({favorites:true,query(action) {
    if (action === 'favorites.list') return list.promise;
    if (action === 'favorites.toggle') return toggle.promise;
  }});
  const record = kit.env.showDetails({id:'movie',kind:'movie',title:'Movie'},'source');
  const favorite = record.node.querySelectorAll('.details-actions')[0].children.find(node => node.textContent === '♡ Favorites');
  favorite.click(); favorite.click();
  assert.equal(favorite.disabled,true);
  assert.equal(kit.calls.filter(row => row[0] === 'favorites.toggle').length,1);
  toggle.resolve({favorite:true}); await kit.settle();
  assert.equal(favorite.textContent,'♥ Favorites'); assert.equal(favorite.disabled,false);
  list.resolve([]); await kit.settle();
  assert.equal(favorite.textContent,'♥ Favorites');
});

test('adding a movie without Supporter opens the offer and keeps the star empty', async () => {
  const kit = harness({favorites:true,query(action) {
    if (action === 'favorites.toggle') return Promise.reject(Object.assign(new Error('Supporter required'), {code:'favorite_supporter_required'}));
    if (action === 'settings.get') return Promise.resolve({supporterUrl:'https://panel.fixture.test/?billing=1'});
  }});
  const record = kit.env.showDetails({id:'movie',kind:'movie',title:'Movie'},'source');
  await kit.settle();
  const favorite = record.node.querySelector('.details-actions').children.find(node => node.textContent === '♡ Favorites');
  favorite.click();
  await kit.settle();
  const offer = kit.env.dialogs.at(-1);
  assert.notEqual(offer, record);
  assert.equal(offer.initialBenefit, 'favorites');
  assert.equal(favorite.textContent, '♡ Favorites');
});

test('opening Favorites without Supporter keeps Home visible and opens the offer', async () => {
  const kit = harness({query(action) {
    if (action === 'favorites.list') return Promise.reject(Object.assign(new Error('Supporter required'), {code:'favorite_supporter_required'}));
    if (action === 'settings.get') return Promise.resolve({supporterUrl:'https://panel.fixture.test/?billing=1'});
  }});
  kit.env.view.screen = 'home';
  await kit.env.showMedia('favorites');
  assert.equal(kit.env.view.screen, 'home');
  assert.equal(kit.env.dialogs.length, 1);
  assert.equal(kit.env.dialogs[0].initialBenefit, 'favorites');
});

function seriesSummary(overrides = {}) {
  const latestEpisode = {id:'episode-0',kind:'episode',title:'Pilot',seasonNumber:1,episodeNumber:1,parentId:'season-1'};
  return Object.assign({watchedCount:1,latestEpisode,
    latestPosition:{position:100,duration:100,progress:1,finished:true},
    nextEpisode:{id:'episode-1',kind:'episode',title:'Second episode',seasonNumber:1,episodeNumber:2,parentId:'season-1'},
    complete:false,resumeAllowed:true},overrides);
}

test('a started series selects the next episode and plays it through the existing handoff', async () => {
  const summary = seriesSummary();
  const kit = harness({query:action => action === 'media.seriesProgress' ? Promise.resolve(summary) : undefined});
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source');
  await kit.settle();
  assert.equal(record.node.querySelector('.details-series-progress').hidden,false);
  assert.equal(record.node.querySelector('.details-series-watched').textContent,'Watched episodes: 1');
  assert.equal(record.node.querySelector('.details-series-latest').textContent,'Last watched: S1E1, Pilot');
  assert.equal(record.node.querySelector('.details-series-next').textContent,'Next episode: S1E2, Second episode');
  const section = record.seasons[0];
  assert.equal(section.header.getAttribute('aria-expanded'),'true');
  assert.equal(section.cursor,1);
  assert.equal(kit.calls.filter(row => row[0] === 'media.children').length,2);
  const primary = record.node.querySelector('.details-primary');
  assert.equal(primary.textContent,'Play S1E2');
  assert.ok(kit.env.document.activeElement === primary,'async summary must preserve the initial primary focus');
  kit.env.focus(section.header);
  assert.equal(kit.env.moveDetails(40,section.header),true);
  assert.equal(kit.env.document.activeElement.episodeIndex,1);
  primary.click();
  const play = kit.calls.find(row => row[0] === 'play');
  assert.equal(play[1].item.id,'episode-1');
  assert.equal(play[1].sourceId,'source');
  assert.equal(play[1].resumeMode,'beginning');
});

test('series history selects the matching season without stealing the hero focus', async () => {
  const seasonTwo = {id:'season-2',kind:'season',title:'Season 2',seasonNumber:2};
  const item = {id:'s2e3',kind:'episode',title:'Third episode',seasonNumber:2,episodeNumber:3,parentId:'season-2'};
  const kit = harness({query(action,args) {
    if (action === 'media.children') return Promise.resolve({items:args.item.kind === 'series' ? [kit.season,seasonTwo] : [item]});
    if (action === 'media.seriesProgress') return Promise.resolve(seriesSummary({nextEpisode:item}));
  }});
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source');
  await kit.settle();
  assert.equal(record.seasons[0].header.getAttribute('aria-expanded'),'false');
  assert.equal(record.seasons[1].header.getAttribute('aria-expanded'),'true');
  assert.equal(kit.env.document.activeElement,record.primary);
  assert.deepEqual(kit.calls.filter(([action]) => action === 'media.children').map(([,args]) => args.item.id),['series','season-2']);
});

test('a replaced history request cannot auto-select season one ahead of the newer result', async () => {
  const history=[];
  const kit=harness({query:action => {
    if (action === 'media.seriesProgress') {
      const read=deferred(); history.push(read); return read.promise;
    }
  }});
  const record=kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source');
  await kit.settle();
  kit.env.updateSeriesProgress(record);
  history[0].resolve({}); await kit.settle();
  assert.ok(!record.activeSeason);
  history[1].resolve(seriesSummary()); await kit.settle();
  assert.equal(record.activeSeason.cursor,1);
});

test('cold synced history is associated once the first season has loaded its episodes', async () => {
  let episodesLoaded=false;
  const kit=harness({query(action,args) {
    if (action === 'media.children' && args.item.kind === 'season') episodesLoaded=true;
    if (action === 'media.seriesProgress') return Promise.resolve(episodesLoaded ? seriesSummary() : {});
  }});
  const record=kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source');
  await kit.settle();
  assert.equal(record.primary.textContent,'Play S1E2');
  assert.equal(record.activeSeason.cursor,1);
  assert.ok(kit.env.document.activeElement === record.primary);
});

test('an unfinished series episode uses the existing resume chooser', async () => {
  const summary = seriesSummary();
  summary.watchedCount = 0; summary.latestPosition = {position:30,duration:100,progress:0.3,finished:false};
  summary.nextEpisode = summary.latestEpisode;
  const kit = harness({query:action => action === 'media.seriesProgress' ? Promise.resolve(summary) : undefined});
  const choices = []; kit.env.chooseResume = (...args) => choices.push(args);
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source'); await kit.settle();
  const primary = record.node.querySelector('.details-primary');
  assert.equal(primary.textContent,'Resume S1E1');
  primary.click();
  assert.equal(choices.length,1); assert.equal(choices[0][0].id,'episode-0');
  assert.equal(choices[0][1],'source'); assert.equal(choices[0][2],record);
  assert.equal(kit.calls.some(row => row[0] === 'play'),false,'resume still needs the existing chooser/gate');
});

test('a free user can play the unfinished series episode from the start', async () => {
  const summary = seriesSummary({resumeAllowed:false,latestPosition:{position:30,finished:false}});
  summary.nextEpisode = summary.latestEpisode;
  const kit = harness({resume:true,query(action) {
    if (action === 'media.seriesProgress') return Promise.resolve(summary);
    if (action === 'resume.get') return Promise.resolve({position:30,duration:100,allowed:false});
  }});
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source');
  await kit.settle();
  const primary = record.node.querySelector('.details-primary');
  assert.equal(primary.textContent,'Play S1E1');
  primary.click(); await kit.settle();
  const start = kit.env.document.activeElement;
  assert.equal(start.textContent,'Watch from beginning');
  start.click();
  assert.equal(kit.calls.find(([method]) => method === 'play')[1].resumeMode,'beginning');
});

test('unstarted and complete series retain episode browsing without fabricating a next episode', async () => {
  for (const summary of [{watchedCount:0,latestEpisode:null,nextEpisode:null,complete:false},
    seriesSummary({nextEpisode:null,complete:true})]) {
    const kit = harness({query:action => action === 'media.seriesProgress' ? Promise.resolve(summary) : undefined});
    const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source'); await kit.settle();
    assert.equal(record.node.querySelector('.details-primary').textContent,'View episodes');
    assert.equal(record.node.querySelector('.details-series-progress').hidden,!summary.latestEpisode);
    if (summary.complete) assert.equal(record.node.querySelector('.details-series-next').textContent,'All available episodes watched');
    record.node.querySelector('.details-primary').click();
    assert.equal(kit.env.document.activeElement,record.seasons[0].header);
    assert.equal(kit.calls.some(row => row[0] === 'play'),false);
  }
});

test('the secondary browse action stays available on a started series', async () => {
  const kit = harness({query:action => action === 'media.seriesProgress' ? Promise.resolve(seriesSummary()) : undefined});
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source'); await kit.settle();
  const browse = record.node.querySelector('.details-browse-episodes');
  assert.equal(browse.hidden,false); assert.equal(browse.textContent,'View episodes');
  browse.click(); assert.equal(kit.env.document.activeElement,record.seasons[0].header);
});

test('playback return updates the series summary and rejects the older lookup', async () => {
  const pending = [];
  const kit = harness({query:action => {
    if (action === 'media.seriesProgress') { const read = deferred(); pending.push(read); return read.promise; }
  }});
  const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source'); await kit.settle();
  assert.equal(pending.length,1);
  kit.env.startDetailsPlayback(record,kit.episodes[0],'beginning');
  assert.equal(kit.env.restoreDetails(),true); assert.equal(pending.length,2);
  pending[1].resolve(seriesSummary()); await kit.settle();
  assert.equal(record.node.querySelector('.details-primary').textContent,'Play S1E2');
  const old = seriesSummary({watchedCount:0,latestPosition:{position:30,duration:100,finished:false}});
  old.nextEpisode = old.latestEpisode;
  pending[0].resolve(old); await kit.settle();
  assert.equal(record.node.querySelector('.details-primary').textContent,'Play S1E2');
  assert.equal(record.node.querySelector('.details-series-watched').textContent,'Watched episodes: 1');
});

for (const changed of ['closed','source request','profile']) {
  test('a delayed series summary cannot update details after '+changed+' changes', async () => {
    const pending = deferred();
    const kit = harness({query:action => action === 'media.seriesProgress' ? pending.promise : undefined});
    const record = kit.env.showDetails({id:'series',kind:'series',title:'Series'},'source'); await kit.settle();
    if (changed === 'closed') kit.env.closeDialog(false,record);
    else if (changed === 'source request') kit.env.view.request++;
    else kit.env.view.profile = {id:'other-profile'};
    pending.resolve(seriesSummary()); await kit.settle();
    assert.equal(record.node.querySelector('.details-series-progress').hidden,true);
    assert.equal(record.node.querySelector('.details-primary').textContent,'View episodes');
  });
}
