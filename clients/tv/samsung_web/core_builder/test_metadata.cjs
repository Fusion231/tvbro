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
  if (pendingMetadataResponse && url.pathname === '/v4/search') {
    const pending = pendingMetadataResponse;
    pendingMetadataResponse = null;
    pending.started();
    await pending.response;
  }
  assert.equal(url.hostname, 'api4.thetvdb.com');
  if (url.pathname === '/v4/login') return response(request, {data:{token:'fixture-token'}});
  if (url.pathname === '/v4/search') {
    const title = url.searchParams.get('query');
    return response(request, {data:[{tvdb_id:'101',name:title,year:'2020',
      image_url:'https://images.test/poster.jpg',
      overview:url.searchParams.get('type') === 'series' ? 'Series overview' : undefined}]});
  }
  if (url.pathname === '/v4/movies/101/extended') {
    return response(request, {data:{id:101,name:'Cache Film',year:'2020',overview:'Fixture overview',
      image:'https://images.test/poster.jpg',runtime:98,genres:[{name:'Drama'}],characters:[
        {personName:'Actor',peopleType:'Actor',personImgURL:'https://images.test/actor.jpg'},
        {personName:'Director',peopleType:'Director'},
      ]}});
  }
  if (url.pathname.startsWith('/v4/episodes/')) {
    return response(request, {}, url.pathname === '/v4/episodes/1/extended' ? 404 : 503);
  }
  if (url.pathname === '/v4/series/101/episodes/default') {
    return response(request, {data:{episodes:[]}});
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
  const settings = { provider: 'tmdb', tmdbApiKey: 'fake-tmdb-key', tvdbApiKey: 'fake-tvdb-key', tvdbPin: '', mdblistApiKey: '', autoEnrich: true };
  const order = await invoke(source, 'metadata.configure', { config: {
    provider: 'tvdb', tmdbApiKey: 'fake-tmdb-key', tvdbApiKey: 'fake-tvdb-key', tvdbPin: '',
    mdblistApiKey: 'fake-mdblist-key', autoEnrich: false,
  }, language: 'pl' });
  assert.deepEqual(order.providers, ['tvdb', 'tvmaze', 'wikimedia', 'mdblist']);
  assert.equal(order.language, 'pol');
  assert.equal(order.autoEnrich, false);
  const configured = await invoke(source, 'metadata.configure', { config: settings, language: 'eng' });
  assert.deepEqual(configured.providers, ['tvdb', 'tvmaze', 'wikimedia']);
  const legacyOnly = await invoke(source, 'metadata.configure', {config:{tmdbApiKey:'old-key'}});
  assert.deepEqual(legacyOnly.providers, ['tvmaze', 'wikimedia']);
  assert.equal(legacyOnly.configured, false);
  await invoke(source, 'metadata.configure', {config:settings, language:'eng'});
  assert.equal(configured.autoEnrich, true);

  const input = { id: 'movie-1', title: 'Cache Film', kind: 'movie', year: '2020', providerId: null, extra: {} };
  const base = await invoke(source, 'mediaDetails', { item: input });
  const first = await invoke(source, 'metadata.details', { item: base, sourceDetailsLoaded: true });
  assert.equal(first.poster, 'https://images.test/poster.jpg');
  assert.equal(first.description, 'Fixture overview');
  assert.equal(calls.length, 3, 'TVDB logs in, searches, and loads details once');

  const second = await invoke(source, 'metadata.details', { item: base, sourceDetailsLoaded: true });
  assert.equal(second.poster, first.poster);
  assert.equal(calls.length, 3, 'repeated detail reads use the provider cache');

  const refreshed = await invoke(source, 'metadata.refresh', { item: base, sourceDetailsLoaded: true });
  assert.equal(refreshed.poster, first.poster);
  assert.equal(calls.length, 4, 'explicit metadata refresh re-queries providers');

  const season = { id:'s', kind:'season', title:'Season', seasonNumber:1, extra:{series_tvdb_id:'101'} };
  const episodes = [1,2].map(n => ({id:'ep'+n, kind:'episode', title:'Episode '+n, episodeNumber:n, extra:{tvdb_episode_id:String(n)}}));
  for (let attempt=0;attempt<2;attempt++) {
    const result = await invoke(source, 'metadata.children', {parent:season,items:episodes});
    assert.deepEqual(result.map(item=>item.id),episodes.map(item=>item.id));
  }
  const childCalls = calls.splice(4).map(request=>new URL(request.url).pathname);
  assert.equal(childCalls.filter(path=>path.endsWith('/episodes/1/extended')).length,1,'404 is a cacheable miss');
  assert.equal(childCalls.filter(path=>path.endsWith('/episodes/2/extended')).length,2,'503 remains immediately retryable');

  const key = await invoke(source, 'metadata.cacheKey', { scope: 'profile-source-scope' });
  assert.match(key, /^[a-f0-9]{64}$/);
  const snapshot = await invoke(source, 'metadata.export', { scope: 'profile-source-scope' });
  assert.equal(snapshot.schema, 1);
  assert.ok(snapshot.records.length > 0);
  assert.equal(JSON.stringify(snapshot).includes('fake-tvdb-key'), false, 'cache snapshot must not contain credentials');
  const wikimediaRecord = { ...snapshot.records[0], provider: 'wikimedia', providerKey: 'fixture-image' };
  snapshot.records.push(wikimediaRecord, {...snapshot.records[0], provider:'tmdb'});

  const beforeRestore = calls.length;
  await source.dispose();
  source = createSource();
  await invoke(source, 'metadata.configure', { config: settings, language: 'eng' });
  assert.equal(await invoke(source, 'metadata.import', { scope: 'another-profile', snapshot: JSON.stringify(snapshot) }), false);
  assert.equal(await invoke(source, 'metadata.import', { scope: 'profile-source-scope', snapshot: JSON.stringify(snapshot) }), true);
  const restored = await invoke(source, 'metadata.export', { scope: 'profile-source-scope' });
  assert.deepEqual(restored.records.find(row => row.provider === 'wikimedia'), wikimediaRecord);
  assert.equal(restored.records.some(row => row.provider === 'tmdb'), false);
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
    config: { ...settings, tvdbApiKey: 'rotated-fake-key' }, language: 'eng',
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
    if (url.hostname === 'api4.thetvdb.com') {
      if (url.pathname === '/v4/login') return response(request, {data:{token:'fixture-token'}});
      assert.equal(url.pathname, '/v4/search');
      return response(request, {data:[{tvdb_id:'950',name:'VisionQuest',image_url:'https://images.test/configured.jpg'}]});
    }
    if (url.hostname === 'www.wikidata.org') {
      assert.equal(url.searchParams.get('action'), 'wbsearchentities');
      return response(request, {search:[]});
    }
    assert.equal(url.hostname,'api.tvmaze.com');
    if (url.pathname === '/shows/64950/episodebynumber') {
      assert.equal(url.searchParams.get('season'), '1');
      assert.equal(url.searchParams.get('number'), '2');
      return response(request, {id:700,season:1,number:2,airdate:'2025-02-14'});
    }
    if (url.pathname === '/episodes/700/guestcast') {
      return response(request, [{person:{name:'Guest'},character:{name:'Character'}}]);
    }
    if (url.pathname === '/episodes/700/guestcrew') {
      return response(request, [{person:{name:'Director Name'},type:'Director'}]);
    }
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
  assert.equal(publicCalls.filter(request => new URL(request.url).hostname === 'api.tvmaze.com').length, 2,
    'details reuse the automatically enriched TVmaze metadata');
  assert.ok(publicCalls.some(request => new URL(request.url).hostname === 'www.wikidata.org'),
    'details check Wikimedia for the missing fields');
  const cachedPublicCalls = publicCalls.length;
  await invoke(publicSource,'metadata.details',{item:enriched[0],sourceDetailsLoaded:true});
  assert.equal(publicCalls.length, cachedPublicCalls, 'reopening reuses the result of both lookups');
  assert.ok(publicCalls.every(request=>!Object.keys(request.headers || {}).some(name=>name.toLowerCase()==='authorization')));
  await invoke(publicSource,'metadata.configure',{config:settings,language:'eng'});
  const seriesWithArtwork = await invoke(publicSource,'metadata.details',{
    item:{...publicItem,id:'series-with-artwork',providerId:'950'},
  });
  assert.equal(seriesWithArtwork.description, 'Series synopsis');
  assert.equal(seriesWithArtwork.poster, 'https://images.test/configured.jpg');
  assert.equal(seriesWithArtwork.providerId, '950');
  assert.equal(seriesWithArtwork.extra.metadata.tvmaze.id, 64950);
  const episodeArgs = {series:publicDetails, season:{id:'s1',kind:'season',title:'Season 1',seasonNumber:1},
    item:{id:'e2',kind:'episode',title:'Episode 2',episodeNumber:2}};
  const episode = await invoke(publicSource,'metadata.episodeDetails',episodeArgs);
  assert.equal(episode.info.airDate, '2025-02-14');
  assert.deepEqual(episode.info.guestCast, ['Guest (Character)']);
  assert.deepEqual(episode.info.crew, ['Director Name (Director)']);
  assert.equal(episode.title, 'Episode 2');
  const episodeCalls = publicCalls.length;
  const cachedEpisode = await invoke(publicSource,'metadata.episodeDetails',episodeArgs);
  assert.deepEqual(cachedEpisode.info, episode.info);
  assert.equal(publicCalls.length, episodeCalls);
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
    if (url.pathname === '/v4/login') return response(request, {data:{token:'fixture-token'}});
    if (url.pathname === '/v4/search') {
      return JSON.stringify({status:302, body:'', headers:{location:'https://api.tvmaze.com/search/shows?token=redirect-secret'},
        url:request.url, decoded:true});
    }
    return JSON.stringify({status:200, body:'[]', headers:{}, url:request.url, decoded:true});
  });
  await invoke(redirectSource, 'metadata.configure', {config:settings, language:'en'});
  const redirectBase = await invoke(redirectSource, 'mediaDetails', {item:input});
  await invoke(redirectSource, 'metadata.details', {item:redirectBase, sourceDetailsLoaded:true});
  const redirect = redirects.find(request => new URL(request.url).hostname === 'api.tvmaze.com');
  assert.ok(redirect);
  assert.equal(redirect.method, 'GET');
  assert.equal(redirect.url.includes('redirect-secret'), false, 'cross-host redirects strip credential query parameters');
  assert.equal(Object.keys(redirect.headers || {}).some(name => name.toLowerCase() === 'authorization'), false,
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
      if (url.hostname !== host) return transport(raw);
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
