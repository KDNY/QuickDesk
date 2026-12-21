import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DataChannelHandler } from '../js/protocol/datachannel-handler.js';
import { clientRows, deviceNames, deviceTitle } from '../src/utils/deviceNames.js';

function connected(allowed) {
  const handler = new DataChannelHandler();
  const sent = [];
  const channel = { send: data => sent.push(data) };
  Object.assign(handler, {
    eventChannel: channel, controlChannel: channel, actionsChannel: channel,
    _eventReady: true, _controlReady: true, _actionsReady: true, _nextActionRequestId: 1,
    supportsFileTransfer: true, _pc: { connectionState: 'connected', createDataChannel: () => channel },
  });
  handler.allowed = { ...handler.allowed, ...allowed };
  return { handler, sent };
}
const input = handler => {
  handler.sendMouseEvent({ x: 1, y: 1 });
  handler.sendKeyEvent({ pressed: true, usbKeycode: 0x070004 });
  handler.sendTextEvent('a');
  handler.sendAction('lockWorkstation');
  handler.sendExtensionMessage('qd-virtual-display', '{}');
};

test('a view-only session sends no input', () => {
  const open = connected();
  input(open.handler);
  assert.equal(open.sent.length, 5);
  const viewOnly = connected({ control: false });
  input(viewOnly.handler);
  assert.equal(viewOnly.sent.length, 0);
  assert.equal(viewOnly.handler.sendClipboardEvent({ mimeType: 'text/plain', data: new Uint8Array(1) }), true);
});

test('without files there is no upload, download or file manager', () => {
  const { handler, sent } = connected({ files: false });
  assert.equal(handler.startFileUpload(new File(['x'], 'a.txt')), null);
  assert.equal(handler.startFileDownload(), null);
  handler.sendExtensionMessage('qd-skill-bridge', '{}');
  assert.equal(sent.length, 0);
});

test('without clipboard nothing is copied either way', () => {
  const { handler, sent } = connected({ clipboard: false });
  let received = 0;
  handler.addEventListener('clipboardEvent', () => received++);
  assert.equal(handler.sendClipboardEvent({ mimeType: 'text/plain', data: new Uint8Array(1) }), false);
  handler._handleControlMessage({ clipboardEvent: { mimeType: 'text/plain', data: new Uint8Array(1) } });
  assert.equal(sent.length + received, 0);
});

test('devices show as business and station', () => {
  assert.equal(deviceTitle({ device_id: '1', restaurant_name: 'Sample Cafe', station_name: 'Till 2' }), 'Sample Cafe · Till 2');
  assert.equal(deviceTitle({ device_id: '1', restaurant_name: 'Sample Cafe', device_name: 'PC-1' }), 'Sample Cafe · PC-1');
  assert.equal(deviceTitle({ device_id: '1', device_name: 'PC-1' }), 'PC-1');
  assert.equal(deviceTitle({ device_id: '1' }), '1');
  assert.deepEqual(deviceNames({ device_id: '1' }), { business: '', station: '' });
});

test('online devices come first and a saved device is not listed twice', () => {
  const rows = clientRows(
    [{ device_id: '1', device_name: 'B' }, { device_id: '2', device_name: 'C', online: true }, { device_id: '3', device_name: 'A' }],
    [{ device_id: '2', device_name: 'C' }, { device_id: '4', device_name: 'D', access_password: 'x' }]);
  assert.deepEqual(rows.map(r => r.device_id), ['2', '3', '1', '4']);
  assert.equal(rows[3].access_code, 'x');
});
