async (page) => {
  const origin = new URL(page.url()).origin;
  if (new URL(origin).hostname !== '127.0.0.1') throw Error('Loopback QA server required');
  const errors = [], failures = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.route('**/*', route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'languages', {get: () => ['en-US']});
    window.__titanExits = 0;
    window.SmartTvA_API = {exit() { window.__titanExits++; }};
  });

  const show = selector => page.locator(selector).waitFor({state:'visible', timeout:7000});
  const active = () => page.evaluate(() => document.activeElement.id);
  const named = name => page.getByRole('button', {name, exact:true});
  const modal = page.locator('#modal-layer [role=dialog]:not([hidden])');
  const back = (keyCode, repeat = false) => page.evaluate(({keyCode, repeat}) => {
    const event = new KeyboardEvent('keydown', {key:'Backspace', keyCode, which:keyCode, repeat, cancelable:true, bubbles:true});
    document.activeElement.dispatchEvent(event);
    return event.defaultPrevented;
  }, {keyCode, repeat});
  function check(condition, message) { if (!condition) failures.push(message); }

  await page.goto(origin);
  await page.locator('#language-list [aria-pressed="true"]').click();
  await show('#profile-location-view');
  await page.keyboard.press('Enter');
  const name = modal.locator('input[type=text]');
  const pin = modal.locator('input[type=password]');
  await name.press('Enter');
  await name.pressSequentially('Titan Remote QAX');
  await name.press('Backspace');
  check(await name.inputValue() === 'Titan Remote QA', 'Backspace did not delete a character from the profile name');
  await pin.click();
  await pin.pressSequentially('1234');
  await named('Save').click();
  await show('#setup-view');
  await page.locator('#setup-demo').click();
  await show('#home-view');

  await page.keyboard.press('ArrowRight');
  check(await active() === 'home-movie', 'Right did not focus Movies');
  await page.keyboard.press('Enter');
  await show('#media-view');
  await back(8);
  await show('#home-view');
  check(await active() === 'home-movie', 'Back from Movies did not restore the Movies tile');
  check(await back(8, true), 'Repeated Back was not consumed');
  check(await modal.isHidden(), 'Repeating Back opened an exit dialog');
  if (await modal.isVisible()) await named('Cancel').click();

  await page.locator('#home-movie').click();
  await show('#media-view');
  const search = page.locator('#media-search');
  await search.press('Enter');
  await search.pressSequentially('filmX');
  await search.press('Backspace');
  check(await search.inputValue() === 'film', 'Backspace did not delete a character from movie search');
  await back(461);
  check(await search.evaluate(node => node.readOnly), 'JVC Back did not end text editing');
  await back(461);
  check(await search.inputValue() === '', 'JVC Back did not clear the search');
  await back(461);
  await show('#home-view');

  await page.evaluate(() => window.TVBroSamsungPlatform.query('settings.set', {settings:{profilePickerStartup:'always'}}));
  await page.reload();
  await show('#profiles-view');
  const profile = page.locator('#profile-list').getByRole('button', {name:/Titan Remote QA/});
  await profile.click();
  await pin.waitFor({timeout:7000});
  check(await pin.evaluate(node => node === document.activeElement && !node.readOnly), 'PIN was not focused for typing');
  await pin.press('Enter');
  check((await modal.locator('.dialog-error').textContent()).includes('4'), 'Blank PIN did not show validation');
  await pin.pressSequentially('1');
  await pin.press('Backspace');
  check(await pin.inputValue() === '', 'Backspace did not delete a PIN digit');
  await back(8);
  check(await pin.evaluate(node => node.readOnly), 'Philips Back did not end editing an empty PIN');
  await back(8);
  check(await modal.isHidden(), 'Philips Back did not close the PIN dialog');
  if (await modal.isVisible()) await named('Cancel').click();

  await profile.click();
  await pin.waitFor({timeout:7000});
  await back(461);
  check(await pin.evaluate(node => node.readOnly), 'JVC Back did not end PIN editing');
  await back(461);
  check(await modal.isHidden(), 'JVC Back did not close the PIN dialog');
  await profile.click();
  await pin.pressSequentially('1234');
  await pin.press('Enter');
  await show('#home-view');
  check(await page.evaluate(() => window.__titanExits === 0), 'The remote unexpectedly exited the app');

  if (failures.length || errors.length) throw Error([...failures, ...errors].join('\n'));
  return {profileDeletion:true, searchDeletion:true, pinDeletion:true, pinBack:true,
    focusRestored:true, repeatedBackIgnored:true, pinKeyboardUnlock:true};
}
