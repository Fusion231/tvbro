'use strict';
// Run after the canonical core build: node core_builder/test_metadata.cjs <core-output>
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const output = path.resolve(process.argv[2]);
const sandbox = { console, crypto: crypto.webcrypto, setTimeout, clearTimeout, TextEncoder, TextDecoder };
sandbox.window = sandbox;
sandbox.self = sandbox;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(path.join(output, 'core.js'), 'utf8'), sandbox);
const core = sandbox.TVBroCanonical;
assert.ok(core);

const calls = [];
let pendingMetadataResponse = null;
function response(request, body, status = 200) {
  calls.push(request);
  assert.equal(request.workload, 'metadata-json');
  assert.ok(request.maximumBodyBytes <= 4 * 1024 * 1024);
  assert.ok(request.maximumDecodedBytes <= 8 * 1024 * 1024);
  return JSON.stringify({ status, body: JSON.stringify(body), headers: {}, url: request.url, decoded: true });
}
async function transport(raw) {
  const request = JSON.parse(raw);
  const url = new URL(request.url);
  if (pendingMetadataResponse && url.hostname === 'api.themoviedb.org' && url.pathname === '/3/search/movie') {
    const pending = pendingMetadataResponse;
    pendingMetadataResponse = null;
    pending.started();
    await pending.response;
  }
  if (url.hostname === 'api.themoviedb.org' && url.pathname === '/3/search/movie') {
    return response(request, { results: [{ id: 101, title: 'Cache Film', release_date: '2020-01-02', poster_path: '/poster.jpg' }] });
  }
  if (url.hostname === 'api.themoviedb.org' && url.pathname === '/3/movie/101') {
    return response(request, { id: 101, title: 'Cache Film', release_date: '2020-01-02', overview: 'Fixture overview', poster_path: '/poster.jpg', runtime: 98, genres: [{name:'Drama'}], credits: {
      cast: [{name:'Actor',profile_path:'/actor.jpg'}], crew: [{name:'Director',job:'Director'}],
    } });
  }
  if (url.hostname === 'api.themoviedb.org' && url.pathname.startsWith('/3/tv/101/season/1/episode/')) {
    return response(request, {}, url.pathname.endsWith('/1') ? 404 : 503);
  }
  throw new Error('Unexpected local fixture request: ' + request.url);
}
const sourceConfig = JSON.stringify({ id: 'metadata-fixture', kind: 'demo', fields: {}, settings: {} });
function createSource() { return core.createSource(sourceConfig, transport); }
async function invoke(source, method, args = {}) {
  return JSON.parse(await source.invoke(method, JSON.stringify(args)));
}

async function main() {
  let source = createSource();
  const settings = { provider: 'tmdb', tmdbApiKey: 'fake-tmdb-key', tvdbApiKey: '', tvdbPin: '', mdblistApiKey: '', autoEnrich: true };
  const order = await invoke(source, 'metadata.configure', { config: {
    provider: 'tvdb', tmdbApiKey: 'fake-tmdb-key', tvdbApiKey: 'fake-tvdb-key', tvdbPin: '',
    mdblistApiKey: 'fake-mdblist-key', autoEnrich: false,
  }, language: 'pl' });
  assert.deepEqual(order.providers, ['tvdb', 'tmdb', 'tvmaze', 'wikimedia', 'mdblist']);
  assert.equal(order.language, 'pol');
  assert.equal(order.autoEnrich, false);
  const configured = await invoke(source, 'metadata.configure', { config: settings, language: 'eng' });
  assert.deepEqual(configured.providers, ['tmdb', 'tvmaze', 'wikimedia']);
  assert.equal(configured.autoEnrich, true);

  const input = { id: 'movie-1', title: 'Cache Film', kind: 'movie', year: '2020', providerId: null, extra: {} };
  const base = await invoke(source, 'mediaDetails', { item: input });
  const first = await invoke(source, 'metadata.details', { item: base, sourceDetailsLoaded: true });
  assert.equal(first.poster, 'https://image.tmdb.org/t/p/w500/poster.jpg');
  assert.equal(first.description, 'Fixture overview');
  assert.equal(calls.length, 2, 'TMDB search plus detail lookup occur once');

  const second = await invoke(source, 'metadata.details', { item: base, sourceDetailsLoaded: true });
  assert.equal(second.poster, first.poster);
  assert.equal(calls.length, 2, 'repeated detail reads use the provider cache');

  const refreshed = await invoke(source, 'metadata.refresh', { item: base, sourceDetailsLoaded: true });
  assert.equal(refreshed.poster, first.poster);
  assert.equal(calls.length, 3, 'explicit metadata refresh re-queries providers');

  const season = { id:'s', kind:'season', title:'Season', seasonNumber:1, extra:{tmdb_id:'101'} };
  const episodes = [1,2].map(n => ({id:'ep'+n, kind:'episode', title:'Episode '+n, episodeNumber:n, extra:{}}));
  for (let attempt=0;attempt<2;attempt++) {
    const result = await invoke(source, 'metadata.children', {parent:season,items:episodes});
    assert.deepEqual(result.map(item=>item.id),episodes.map(item=>item.id));
  }
  const childCalls = calls.splice(3).map(request=>new URL(request.url).pathname);
  assert.equal(childCalls.filter(path=>path.endsWith('/episode/1')).length,1,'404 is a cacheable miss');
  assert.equal(childCalls.filter(path=>path.endsWith('/episode/2')).length,2,'503 remains immediately retryable');

  const key = await invoke(source, 'metadata.cacheKey', { scope: 'profile-source-scope' });
  assert.match(key, /^[a-f0-9]{64}$/);
  const snapshot = await invoke(source, 'metadata.export', { scope: 'profile-source-scope' });
  assert.equal(snapshot.schema, 1);
  assert.ok(snapshot.records.length > 0);
  assert.equal(JSON.stringify(snapshot).includes('fake-tmdb-key'), false, 'cache snapshot must not contain credentials');
  const wikimediaRecord = { ...snapshot.records[0], provider: 'wikimedia', providerKey: 'fixture-image' };
  snapshot.records.push(wikimediaRecord);

  const beforeRestore = calls.length;
  await source.dispose();
  source = createSource();
  await invoke(source, 'metadata.configure', { config: settings, language: 'eng' });
  assert.equal(await invoke(source, 'metadata.import', { scope: 'another-profile', snapshot: JSON.stringify(snapshot) }), false);
  assert.equal(await invoke(source, 'metadata.import', { scope: 'profile-source-scope', snapshot: JSON.stringify(snapshot) }), true);
  const restored = await invoke(source, 'metadata.export', { scope: 'profile-source-scope' });
  assert.deepEqual(restored.records.find(row => row.provider === 'wikimedia'), wikimediaRecord);
  const offline = await invoke(source, 'metadata.details', { item: base, sourceDetailsLoaded: true });
  assert.equal(offline.poster, first.poster);
  assert.equal(calls.length, beforeRestore, 'restored cache is reused without provider traffic');
  await source.dispose();

  let signalMetadataRequest;
  let releaseMetadataResponse;
  const metadataRequestStarted = new Promise(resolve => { signalMetadataRequest = resolve; });
  const metadataResponse = new Promise(resolve => { releaseMetadataResponse = resolve; });
  const stale = createSource();
  await invoke(stale, 'metadata.configure', { config: settings, language: 'eng' });
  pendingMetadataResponse = { started: signalMetadataRequest, response: metadataResponse };
  const staleLookup = invoke(stale, 'metadata.details', {
    item: { id: 'late-movie', title: 'Cache Film', kind: 'movie', year: '2020', providerId: null, extra: {} },
    sourceDetailsLoaded: true,
  });
  await metadataRequestStarted;
  await invoke(stale, 'metadata.configure', {
    config: { ...settings, tmdbApiKey: 'rotated-fake-key' }, language: 'eng',
  });
  releaseMetadataResponse();
  await assert.rejects(staleLookup);
  const staleSnapshot = await invoke(stale, 'metadata.export', { scope: 'profile-source-scope' });
  assert.equal(staleSnapshot.records.some(record => record.id === 'late-movie'), false,
    'late metadata from a retired configuration must not enter the cache');
  await stale.dispose();

  const publicCalls = [];
  const publicShow = {id:64950,name:'VisionQuest',summary:'<p>Series synopsis</p>',
    image:{medium:'https://images.test/show-poster.jpg'},genres:['Drama'],averageRuntime:45,
    _embedded:{cast:[{person:{name:'Actor',image:{medium:'https://images.test/actor.jpg'}},character:{name:'Lead'}}]}};
  const publicSource = core.createSource(sourceConfig, async raw => {
    const request=JSON.parse(raw), url=new URL(request.url);publicCalls.push(request);
    if (url.hostname === 'api.themoviedb.org') {
      assert.equal(url.pathname, '/3/tv/950');
      return response(request, {id:950,name:'VisionQuest',poster_path:'/configured.jpg',credits:{cast:[]}});
    }
    assert.equal(url.hostname,'api.tvmaze.com');
    return response(request,url.pathname==='/search/shows'?[{show:publicShow}]:publicShow);
  });
  const defaults=await invoke(publicSource,'metadata.configure',{config:{},language:'pl'});
  assert.deepEqual(defaults.providers,['tvmaze','wikimedia']);
  const publicItem={id:'public-series',kind:'series',title:'PL - VisionQuest',extra:{}};
  const enriched=await invoke(publicSource,'metadata.enrich',{items:[publicItem]});
  assert.equal(enriched[0].poster,'https://images.test/show-poster.jpg');
  assert.equal(enriched[0].description,'Series synopsis');
  const publicDetails=await invoke(publicSource,'metadata.details',{item:enriched[0],sourceDetailsLoaded:true});
  assert.equal(publicDetails.info.cast[0].name,'Actor');
  assert.equal(publicDetails.info.durationSeconds,2700);
  assert.equal(publicCalls.length,2,'details reuse the automatically enriched public metadata');
  assert.ok(publicCalls.every(request=>!Object.keys(request.headers || {}).some(name=>name.toLowerCase()==='authorization')));
  await invoke(publicSource,'metadata.configure',{config:settings,language:'eng'});
  const seriesWithArtwork = await invoke(publicSource,'metadata.details',{
    item:{...publicItem,id:'series-with-artwork',providerId:'950'},
  });
  assert.equal(seriesWithArtwork.description, 'Series synopsis');
  assert.equal(seriesWithArtwork.poster, 'https://image.tmdb.org/t/p/w500/configured.jpg');
  assert.equal(seriesWithArtwork.providerId, '950');
  assert.equal(seriesWithArtwork.extra.metadata.tvmaze.id, 64950);
  await publicSource.dispose();

  const wikiCalls = [];
  const claim = value => ({mainsnak:{datavalue:{value}}});
  const wikiSource = core.createSource(sourceConfig, async raw => {
    const request = JSON.parse(raw), url = new URL(request.url);
    wikiCalls.push(url);
    if (url.searchParams.get('action') === 'wbsearchentities') {
      return response(request, {search:[{id:'Q42'}]});
    }
    if (url.searchParams.get('action') === 'wbgetentities') {
      return response(request, {entities:{Q42:{labels:{en:{value:'Fixture Film'}}, claims:{
        P31:[claim({id:'Q11424'})], P577:[claim({time:'+2020-01-03T00:00:00Z',precision:11})],
        P2047:[claim({amount:'+96',unit:'http://www.wikidata.org/entity/Q7727'})],
      },sitelinks:{enwiki:{title:'Fixture Film'}}}}});
    }
    return response(request, {query:{pages:[{title:'Fixture Film',extract:'Public film synopsis'}]}});
  });
  await invoke(wikiSource, 'metadata.configure', {config:{},language:'en'});
  const wikiItem = {id:'public-movie',kind:'movie',title:'Fixture Film (2020)',poster:'https://images.test/provider.jpg',extra:{}};
  const wikiDetails = await invoke(wikiSource, 'metadata.details', {item:wikiItem});
  assert.equal(wikiDetails.description, 'Public film synopsis');
  assert.equal(wikiDetails.poster, wikiItem.poster);
  assert.equal(wikiDetails.info.durationSeconds, 5760);
  assert.equal(wikiDetails.extra.metadata.wikimedia.wikipedia_url, 'https://en.wikipedia.org/wiki/Fixture_Film');
  assert.deepEqual(wikiCalls.map(url => [url.hostname, url.searchParams.get('origin')]),
    [['www.wikidata.org','*'],['www.wikidata.org','*'],['en.wikipedia.org','*']]);
  const repeatedWikiDetails = await invoke(wikiSource, 'metadata.details', {item:wikiItem});
  assert.equal(repeatedWikiDetails.description, wikiDetails.description);
  const refreshedWikiDetails = await invoke(wikiSource, 'metadata.refresh', {item:wikiItem});
  assert.equal(refreshedWikiDetails.description, wikiDetails.description);
  assert.equal(wikiCalls.length, 3, 'reopening and refreshing details reuse the Wikimedia match');
  await wikiSource.dispose();

  const redirects = [];
  const redirectSource = core.createSource(sourceConfig, async raw => {
    const request = JSON.parse(raw), url = new URL(request.url);
    redirects.push(request);
    if (url.hostname === 'api.themoviedb.org') {
      return JSON.stringify({status:302, body:'', headers:{location:'https://api.tvmaze.com/search/shows?token=redirect-secret'},
        url:request.url, decoded:true});
    }
    return JSON.stringify({status:200, body:'[]', headers:{}, url:request.url, decoded:true});
  });
  await invoke(redirectSource, 'metadata.configure', {config:settings, language:'en'});
  const redirectBase = await invoke(redirectSource, 'mediaDetails', {item:input});
  await invoke(redirectSource, 'metadata.details', {item:redirectBase, sourceDetailsLoaded:true});
  assert.ok(redirects.length >= 2);
  assert.equal(redirects[1].method, 'GET');
  assert.equal(new URL(redirects[1].url).hostname, 'api.tvmaze.com');
  assert.equal(redirects[1].url.includes('redirect-secret'), false, 'cross-host redirects strip credential query parameters');
  assert.equal(Object.keys(redirects[1].headers || {}).some(name => name.toLowerCase() === 'authorization'), false,
    'cross-host redirects strip authorization headers');
  await redirectSource.dispose();
  for (const kind of ['movie', 'series']) {
    const action = kind === 'movie' ? 'get_vod_info' : 'get_series_info';
    const host = `xtream-metadata-${kind}.test`;
    const config = JSON.stringify({id:kind, kind:'xtream',
      fields:{host:`https://${host}`,username:'test',password:'test'}, settings:{}});
    let panelAvailable = false;
    let recoveredDetails = 0;
    const xtream = core.createSource(config, async raw => {
      const request = JSON.parse(raw), url = new URL(request.url);
      if (url.hostname !== host) {
        if (url.pathname === '/3/tv/42') {
          return response(request, {id:42,name:'Cache Series',overview:'Series overview',credits:{cast:[]}});
        }
        return transport(raw);
      }
      assert.equal(url.pathname, '/player_api.php');
      const requestAction = url.searchParams.get('action');
      if (requestAction) assert.equal(requestAction, action);
      if (requestAction && panelAvailable) recoveredDetails++;
      const status = requestAction && !panelAvailable && kind === 'movie' ? 404 : 200;
      const body = !requestAction ? '{"user_info":{"auth":1}}' :
        panelAvailable ? '{"info":{"plot":"Xtream synopsis after recovery"}}' : 'Invalid JSON';
      return JSON.stringify({status,body,headers:{},url:request.url,decoded:true});
    });
    try {
      await invoke(xtream, 'metadata.configure', {config:settings,language:'eng'});
      const item = {id:'42',kind,title:kind === 'movie' ? 'Cache Film' : 'Cache Series',
        year:'2020',providerId:kind === 'series' ? '42' : null,extra:{}};
      const details = await invoke(xtream, 'metadata.details', {item});
      assert.equal(details.description, kind === 'movie' ? 'Fixture overview' : 'Series overview');
      assert.equal(details.extra.details, undefined);
      panelAvailable = true;
      const recovered = await invoke(xtream, 'metadata.details', {item});
      assert.equal(recoveredDetails, 1, 'a failed Xtream detail request stays retryable');
      assert.equal(recovered.extra.details.info.plot, 'Xtream synopsis after recovery');
    } finally {
      await xtream.dispose();
    }
  }

  console.log('metadata configuration, Xtream fallback, and restart cache passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
