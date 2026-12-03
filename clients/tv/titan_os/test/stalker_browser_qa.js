// Run against ui_browser_server.cjs with TVBRO_QA_MEDIA pointing to a synthetic MP4.
async (page) => {
  const origin = new URL(page.url()).origin;
  if (new URL(origin).hostname !== '127.0.0.1') throw Error('Loopback QA server required');
  const sample = await page.request.get(origin + '/movie/fixture-user/fixture-pass/11.mp4');
  if (!sample.ok()) throw Error('A synthetic MP4 fixture is required');
  const clip = await sample.body();
  const portal = 'http://stalker.audit.invalid';
  const secureMedia = 'https://media.audit.invalid/secure';
  const insecureMedia = 'http://media.audit.invalid/insecure';
  const accounts = 'https://api.tvbro.online';
  const cors = {'Access-Control-Allow-Origin':origin};
  const portalActions = [], directMedia = [], unexpected = [], errors = [];
  page.on('pageerror', error => errors.push(error.message));

  await page.route('**/*', route => {
    const request = route.request(), url = new URL(request.url());
    if (url.origin === origin) return route.continue();
    if (url.origin === accounts) {
      const headers = {...cors, 'Access-Control-Allow-Methods':'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers':'authorization, apikey, content-type, prefer'};
      const reply = json => route.fulfill({headers, json});
      if (request.method() === 'OPTIONS') return route.fulfill({status:204, headers});
      if (url.pathname === '/auth/v1/signup') {
        return reply({access_token:'fixture-session', refresh_token:'fixture-refresh', user:{id:'fixture-user'}});
      }
      if (url.pathname === '/tv/provider-request') {
        const dto = request.postDataJSON();
        const upstream = new URL(dto.url);
        if (request.headers().authorization !== 'Bearer fixture-session' || dto.workload !== 'stalker-json' ||
            upstream.origin !== portal || !/\/(?:portal|load)\.php$/.test(upstream.pathname) ||
            !dto.headers.cookie.includes('mac=00:11:22:33:44:55') || !dto.headers['user-agent'].includes('MAG200')) {
          throw Error('Unexpected Stalker relay request');
        }
        const action = upstream.searchParams.get('action');
        portalActions.push(action);
        const channels = [
          {id:11,name:'Secure Stalker channel',cmd:'ffmpeg http://localhost/ch/11',tv_genre_id:'1'},
          {id:12,name:'HTTP-only Stalker channel',cmd:'ffmpeg http://localhost/ch/12',tv_genre_id:'1'}
        ];
        let js = [];
        if (action === 'handshake') js = {token:'fixture-portal-token'};
        if (action === 'get_profile') js = {timezone:'UTC'};
        if (action === 'get_genres') js = [{id:'1',title:'Fixture'}];
        if (action === 'get_all_channels') js = {data:channels};
        if (action === 'create_link') {
          const second = (upstream.searchParams.get('cmd') || '').endsWith('/12');
          js = {cmd:'ffmpeg ' + (second ? insecureMedia : secureMedia)};
        }
        return reply({status:200, headers:{}, body:JSON.stringify({js}), url:dto.url, decoded:true});
      }
      return reply([]);
    }
    if (url.href === secureMedia) {
      directMedia.push(url.href);
      if ((request.headers()['user-agent'] || '').includes('MAG200')) throw Error('Media request sent a MAG User-Agent');
      return route.fulfill({contentType:'video/mp4', headers:cors, body:clip});
    }
    unexpected.push(url.href);
    return route.abort();
  });

  await page.goto(origin);
  await page.locator('#language-list [aria-pressed="true"]').click();
  await page.locator('#profile-location-local').click();
  const name = page.locator('#modal-layer input[type=text]');
  await name.press('Enter');
  await name.fill('Stalker QA');
  await page.locator('#modal-layer .button-primary').click();
  await page.locator('#setup-source').click();
  await page.locator('#kind-stalker').click({timeout:7000});
  for (const [field, value] of [['portal', portal + '/c/'], ['mac', '00:11:22:33:44:55']]) {
    const input = page.locator('#source-field-' + field);
    await input.press('Enter');
    await input.fill(value);
    await input.press('Enter');
  }
  await page.locator('#connect-source').click({timeout:7000});
  try {
    await page.locator('#home-view').waitFor({state:'visible',timeout:7000});
  } catch (error) {
    const status = await page.locator('#app-status').textContent();
    throw Error(JSON.stringify({status,portalActions,unexpected,errors}));
  }

  const blocked = await page.evaluate(async () => {
    const app = window.TVBroSamsungPlatform;
    const catalog = await app.query('sources.catalog');
    if (catalog.channels.length !== 2) throw Error('Stalker channels did not load through the relay');
    await app.query('playback.play', {channel:catalog.channels[0]});
    if (!app.getState().playing || document.querySelector('video').src !== 'https://media.audit.invalid/secure') {
      throw Error('HTTPS Stalker stream did not play directly');
    }
    await app.query('playback.stop');
    try {
      await app.query('playback.play', {channel:catalog.channels[1]});
    } catch (error) {
      return error.code;
    }
    throw Error('An HTTP-only Stalker stream unexpectedly opened');
  });
  if (blocked !== 'hosted_http_blocked') throw Error('Expected the HTTP media boundary, got ' + blocked);
  for (const action of ['handshake','get_profile','get_all_channels','create_link']) {
    if (!portalActions.includes(action)) throw Error('Missing relay action ' + action);
  }
  if (!directMedia.length || unexpected.length || errors.length) throw Error(JSON.stringify({directMedia, unexpected, errors}));
  return {portalHTTPRelayed:true, directHTTPSVideo:true, HTTPOnlyVideoBlocked:true, portalActions, browserErrors:errors};
}
