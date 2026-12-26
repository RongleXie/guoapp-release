// Run the actual Stage implementation with mock system events, without an SDK.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import * as nodeModule from 'node:module';
import { test } from 'node:test';

if (!nodeModule.stripTypeScriptTypes) process.exit(77);
const source = readFileSync(new URL('./app/VideoWindow.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace('export class VideoWindow', 'class VideoWindow');
const load = new Function('PiPWindow', 'MethodChannel',
  nodeModule.stripTypeScriptTypes(source) + '\nreturn VideoWindow;');
const PiPState = { ABOUT_TO_START: 1, STARTED: 2, STOPPED: 4, ERROR: 6 };

function setup() {
  const events = [];
  const calls = [];
  const controllers = [];
  const VideoWindow = load({
    PiPState, isPiPEnabled: () => true, PiPTemplateType: {}, VideoPlayControlGroup: {},
    PiPControlType: {}, PiPControlStatus: {},
    async create() {
      const controller = {
        on(event, callback) { this[event] = callback; },
        off(event) { delete this[event]; },
        updateContentSize() {}, updatePiPControlStatus() {}, setPiPControlEnabled() {},
        setAutoStartEnabled() {},
        async startPiP() { calls.push('start'); },
        async stopPiP() { calls.push('stop'); },
      };
      controllers.push(controller);
      return controller;
    },
  }, class MethodChannel {
    setMethodCallHandler() {}
    invokeMethod(name, value) { events.push({ name, value }); }
  });
  const pip = new VideoWindow({ async moveAbilityToBackground() { calls.push('background'); } },
    { getDartExecutor: () => ({ getBinaryMessenger() {} }) });
  const invoke = (method, args = {}) => new Promise((resolve, reject) => {
    pip.onMethodCall({ method, args, argument: key => args[key] }, { success: resolve, error: reject });
  });
  const attach = id => {
    const surface = { getXComponentSurfaceId: () => id };
    VideoWindow.attach(surface);
    return surface;
  };
  const surface = attach('200');
  return { pip, invoke, events, calls, controllers, surface, attach, detach: VideoWindow.detach,
    status: () => invoke('pictureInPictureStatus'),
    changes: () => events.filter(e => e.name === 'pictureInPictureChanged').map(e => e.value.get('active')) };
}

test('automatic start survives detach until an actual surface is ready', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture', { autoEnter: true });
  const controller = h.controllers[0];
  controller.stateChange(PiPState.ABOUT_TO_START);
  h.detach(h.surface);
  assert.deepEqual(h.calls, []);
  assert.equal((await h.status()).get('starting'), true);
  assert.equal((await h.status()).get('surfaceDetached'), true);
  controller.stateChange(PiPState.STARTED);
  assert.equal((await h.status()).get('active'), true);
  assert.equal((await h.status()).get('starting'), false);
  assert.equal((await h.status()).has('surface'), false);
  h.attach('0');
  assert.equal((await h.status()).has('surface'), false);
  assert.deepEqual(h.changes(), []);
  const surface = h.attach('300');
  assert.equal(h.events.at(-1).name, 'refresh');
  assert.equal((await h.status()).get('surface'), '300');
  h.detach(surface);
  assert.equal((await h.status()).get('active'), true);
  h.attach('400');
  assert.equal((await h.status()).get('surface'), '400');
  controller.stateChange(PiPState.STOPPED);
  assert.deepEqual(h.changes(), [false]);
  assert.deepEqual(h.calls, ['stop']);
});

test('armed automatic start survives detach before ABOUT_TO_START', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture', { autoEnter: true });
  const controller = h.controllers[0];
  h.detach(h.surface);
  assert.deepEqual(h.calls, []);
  assert.equal((await h.status()).get('active'), false);
  assert.equal((await h.status()).get('starting'), false);

  controller.stateChange(PiPState.ABOUT_TO_START);
  assert.equal((await h.status()).get('starting'), true);
  h.attach('300');
  controller.stateChange(PiPState.STARTED);
  assert.equal((await h.status()).get('active'), true);
  controller.stateChange(PiPState.STOPPED);
  assert.deepEqual(h.calls, ['stop']);
});

test('a late stop and stale callbacks cannot reset the replacement controller', async () => {
  const h = setup();
  await h.invoke('enterPictureInPicture');
  assert.deepEqual(h.calls, ['start', 'background']);
  const old = h.controllers[0];
  const finish = Promise.withResolvers();
  old.stopPiP = () => finish.promise;
  const stale = old.stateChange;
  stale(PiPState.ABOUT_TO_START);
  h.detach(h.surface);
  h.attach('300');
  stale(PiPState.STARTED);
  assert.equal(h.events.at(-1).value.get('surface'), '300');
  stale(PiPState.STOPPED);
  await h.invoke('enterPictureInPicture');
  h.controllers[1].stateChange(PiPState.STARTED);
  stale(PiPState.ERROR);
  finish.resolve();
  await finish.promise;
  assert.equal((await h.status()).get('active'), true);
  assert.deepEqual(h.changes(), [true, false, true]);
  h.controllers[1].stateChange(PiPState.ERROR);
  assert.deepEqual(h.changes(), [true, false, true, false]);
});

test('manual failure retries after backgrounding and explicit stop clears pending', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const controller = h.controllers[0];
  const retry = controller.startPiP;
  controller.startPiP = async () => {
    h.calls.push('failed');
    controller.startPiP = retry;
    throw new Error('start rejected');
  };
  await h.invoke('enterPictureInPicture');
  assert.deepEqual(h.calls, ['failed', 'background', 'start']);
  controller.stateChange(PiPState.ABOUT_TO_START);
  await h.invoke('stopPictureInPicture');
  assert.equal((await h.status()).get('starting'), false);
  assert.deepEqual(h.changes(), [false]);
});

test('disposing while starting prevents a late background request', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const started = Promise.withResolvers();
  const finish = Promise.withResolvers();
  h.controllers[0].startPiP = () => { started.resolve(); return finish.promise; };
  const request = h.invoke('enterPictureInPicture');
  await started.promise;
  h.pip.dispose();
  finish.resolve();
  await assert.rejects(request);
  assert.deepEqual(h.calls, ['stop']);
  assert.deepEqual(h.changes(), []);
});

test('an error while detached releases listeners even if the OS already closed the window', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture', { autoEnter: true });
  const controller = h.controllers[0];
  controller.stateChange(PiPState.ABOUT_TO_START);
  h.detach(h.surface);
  controller.setAutoStartEnabled = controller.stopPiP = () => { throw new Error('closed'); };
  controller.stateChange(PiPState.ERROR);
  assert.deepEqual(h.changes(), [false]);
  assert.equal(controller.stateChange, undefined);
  assert.equal(controller.controlEvent, undefined);
  h.attach('300');
  await h.invoke('enterPictureInPicture');
  assert.equal(h.controllers.length, 2);
});
