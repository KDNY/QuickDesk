import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

const store = new Map();
globalThis.localStorage = {
  getItem: key => store.get(key) ?? null,
  setItem: (key, value) => store.set(key, String(value)),
  removeItem: key => store.delete(key),
};
const KEY = 'quickdesk_signaling_url';
const { userApi } = await import('../js/api/user-api.js');
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
const signIn = () => {
  store.set('quickdesk_user_access_token', 'old');
  store.set('quickdesk_user_refresh_token', 'refresh');
};
beforeEach(() => { store.clear(); delete globalThis.location; userApi.onSessionEnded(null); });

test('a saved server is ignored, so a link cannot move sign-ins elsewhere', () => {
  store.set(KEY, 'wss://evil.example.com');
  assert.equal(userApi.getServerUrl(), 'wss://desk.dialpos.com');
  globalThis.location = { hostname: 'connect.dialpos.com' };
  assert.equal(userApi.getServerUrl(), 'wss://desk.dialpos.com');
  assert.equal(userApi.getHttpUrl(), 'https://desk.dialpos.com');
});

test('a page on this computer may name its own server', () => {
  globalThis.location = { hostname: '127.0.0.1' };
  assert.equal(userApi.getServerUrl(), 'wss://desk.dialpos.com');
  store.set(KEY, 'ws://127.0.0.1:8000');
  assert.equal(userApi.getServerUrl(), 'ws://127.0.0.1:8000');
});

test('a refused business ends the session and says why', async () => {
  signIn();
  let ended;
  userApi.onSessionEnded(code => { ended = code; });
  globalThis.fetch = async () => json(403, { code: 'FORBIDDEN', reason: 'WEB_ACCESS_OFF' });
  const r = await userApi.fetchMyDevices();
  assert.equal(r.code, 'WEB_ACCESS_OFF');
  assert.equal(ended, 'WEB_ACCESS_OFF');
  assert.equal(userApi.isLoggedIn(), false);
});

test('checking an access code renews an expired sign-in first', async () => {
  signIn();
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push([new URL(url).pathname, init.headers.Authorization]);
    if (url.endsWith('tokens:refresh')) return json(200, { access_token: 'new', refresh_token: 'refresh2' });
    return init.headers.Authorization === 'Bearer new' ? json(200, { signal_token: 'st' }) : json(401, { code: 'TOKEN_EXPIRED' });
  };
  const r = await userApi.verifyAccessCode('123456789', 'code');
  userApi.stopProactiveRefresh();
  assert.equal(r.data.signal_token, 'st');
  assert.deepEqual(calls.map(c => c[0]), [
    '/v1/devices/123456789/access-code:verify', '/v1/auth/tokens:refresh', '/v1/devices/123456789/access-code:verify']);
});

test('saving a device never takes it from another account', async () => {
  signIn();
  const answers = { 'POST devices': 409, 'POST favorites': 409, 'PATCH 123456789': 200 };
  const calls = [];
  globalThis.fetch = async (url, init) => {
    const key = `${init.method} ${url.split('/').pop()}`;
    calls.push([key, JSON.parse(init.body)]);
    return json(answers[key], {});
  };
  assert.equal((await userApi.saveDevice('123456789', 'code')).ok, true);
  assert.deepEqual(calls, [
    ['POST devices', { device_id: '123456789', access_code: 'code', keep_owner: true }],
    ['POST favorites', { device_id: '123456789', access_password: 'code' }],
    ['PATCH 123456789', { access_password: 'code' }]]);

  calls.length = 0;
  answers['POST devices'] = 403;
  assert.equal((await userApi.saveDevice('123456789', 'code')).ok, false);
  assert.equal(calls.length, 1);
});

test('a saved device gets the names that were typed, and only those', async () => {
  signIn();
  const calls = [];
  globalThis.fetch = async (url, init) => { calls.push([init.method, JSON.parse(init.body)]); return json(200, {}); };
  await userApi.saveDevice('123456789', 'code', { business: 'Sample Cafe', station: '' });
  assert.deepEqual(calls[1], ['PATCH', { restaurant_name: 'Sample Cafe' }]);
  calls.length = 0;
  await userApi.saveDevice('123456789', 'code', { business: '', station: '' });
  assert.equal(calls.length, 1);
});
