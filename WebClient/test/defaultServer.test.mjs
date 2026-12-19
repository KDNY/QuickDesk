import assert from 'node:assert/strict';
import { test } from 'node:test';

const store = new Map();
globalThis.localStorage = {
  getItem: key => store.get(key) ?? null,
  setItem: (key, value) => store.set(key, value),
  removeItem: key => store.delete(key),
};
const { userApi } = await import('../src/api/userApi.js');
const KEY = 'quickdesk_signaling_url';

test('a browser with no saved server uses ours', () => {
  store.clear();
  assert.equal(userApi.getServerUrl(), 'wss://desk.dialpos.com');
});

test('a saved public QuickDesk server moves to ours, any other server is kept', () => {
  for (const saved of ['ws://qdsignaling.quickcoder.cc:8060', 'wss://qdsignaling.quickcoder.cc']) {
    store.set(KEY, saved);
    assert.equal(userApi.getServerUrl(), 'wss://desk.dialpos.com');
    assert.equal(store.get(KEY), 'wss://desk.dialpos.com');
  }
  store.set(KEY, 'wss://support.example.com');
  assert.equal(userApi.getServerUrl(), 'wss://support.example.com');
});
