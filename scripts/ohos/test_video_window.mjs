// Run the actual Stage implementation with mock system events, without an SDK.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import * as nodeModule from 'node:module';
import { test } from 'node:test';

if (!nodeModule.stripTypeScriptTypes) process.exit(77);
const source = readFileSync(new URL('./app/VideoWindow.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace('export class VideoWindow', 'class VideoWindow');
const load = new Function('PiPWindow', 'MethodChannel', 'hilog',
  nodeModule.stripTypeScriptTypes(source) + '\nreturn VideoWindow;');
const PiPState = { ABOUT_TO_START: 1, STARTED: 2, ABOUT_TO_STOP: 3, STOPPED: 4, ABOUT_TO_RESTORE: 5, ERROR: 6 };

function setup({ failLog = false, creating, created } = {}) {
  const events = [];
  const calls = [];
  const traces = [];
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
      creating?.resolve();
      if (created) await created.promise;
      return controller;
    },
  }, class MethodChannel {
    setMethodCallHandler() {}
    invokeMethod(name, value) { events.push({ name, value }); }
  }, { info(...args) {
    if (failLog) throw new Error('logger unavailable');
    traces.push(args);
  } });
  const context = { async moveAbilityToBackground() { calls.push('background'); } };
  const pip = new VideoWindow(context,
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
  return { pip, invoke, events, calls, traces, context, controllers, surface, attach, detach: VideoWindow.detach,
    replace: () => new VideoWindow(context, { getDartExecutor: () => ({ getBinaryMessenger() {} }) }),
    status: () => invoke('pictureInPictureStatus'),
    changes: () => events.filter(e => e.name === 'pictureInPictureChanged').map(e => e.value.get('active')) };
}

test('window sequences survive replacement of the ability host', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const old = h.controllers[0].stateChange;
  old(PiPState.ABOUT_TO_START);
  old(PiPState.STOPPED);
  const next = h.replace();
  await new Promise((resolve, reject) => next.onMethodCall(
    { method: 'updatePictureInPicture', args: {}, argument: () => undefined },
    { success: resolve, error: reject },
  ));
  old(PiPState.ABOUT_TO_START);
  h.controllers[1].stateChange(PiPState.ABOUT_TO_START);
  const pending = h.events.at(-1);
  assert.equal(pending.name, 'pictureInPicturePending');
  assert.equal(pending.value.get('windowSequence'), 2);
});

test('only an accepted current start exposes a prebind Surface', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const controller = h.controllers[0];
  const requested = await h.invoke('enterPictureInPicture');
  assert.equal(requested.get('requested'), true);
  const before = await h.status();
  assert.equal(before.get('starting'), true);
  assert.equal(before.get('nativeStarting'), false);
  assert.equal(before.has('surface'), false);
  controller.stateChange(PiPState.ABOUT_TO_START);
  const pending = h.events.at(-1);
  assert.equal(pending.name, 'pictureInPicturePending');
  assert.equal(pending.value.get('surface'), '200');
  assert.equal(pending.value.get('windowSequence'), 1);
  const accepted = await h.status();
  assert.equal(accepted.get('nativeStarting'), true);
  assert.equal(accepted.get('active'), false);
  assert.equal(accepted.get('surface'), '200');
  assert.equal(accepted.get('windowSequence'), 1);
  h.detach(h.surface);
  assert.equal((await h.status()).has('surface'), false);
  h.attach('300');
  assert.equal((await h.status()).get('surface'), '300');
  controller.stateChange(PiPState.STARTED);
  assert.equal((await h.status()).get('active'), true);
  assert.equal((await h.status()).get('nativeStarting'), false);
});

for (const advisory of [PiPState.ABOUT_TO_STOP, PiPState.ABOUT_TO_RESTORE]) {
  test('a pre-start exit cancels preparation and rejects a late STARTED, state ' + advisory, async () => {
    const h = setup();
    await h.invoke('updatePictureInPicture', { autoEnter: true });
    const controller = h.controllers[0];
    const stale = controller.stateChange;
    stale(PiPState.ABOUT_TO_START);
    stale(advisory);
    const cancelled = h.events.at(-1);
    assert.equal(cancelled.name, 'pictureInPicturePending');
    assert.equal(cancelled.value.get('cancelled'), true);
    assert.equal(cancelled.value.get('windowSequence'), 1);
    assert.equal((await h.status()).get('nativeStarting'), false);
    stale(PiPState.STARTED);
    assert.equal((await h.status()).get('active'), false);
    assert.deepEqual(h.changes(), []);
    assert.deepEqual(h.calls, ['stop']);
    await h.invoke('enterPictureInPicture');
    stale(PiPState.ABOUT_TO_START);
    h.controllers[1].stateChange(PiPState.ABOUT_TO_START);
    const current = h.events.at(-1);
    assert.equal(current.value.get('windowSequence'), 2);
  });
}

for (const first of ['foreground', 'restore']) {
  test('only an actual foreground return plus restore requests early routing, first ' + first, async () => {
    const h = setup();
    await h.invoke('updatePictureInPicture', { autoEnter: true });
    const controller = h.controllers[0];
    controller.stateChange(PiPState.ABOUT_TO_START);
    controller.stateChange(PiPState.STARTED);
    h.pip.background();
    const foreground = () => h.pip.foreground();
    const restore = () => controller.stateChange(PiPState.ABOUT_TO_RESTORE);
    (first === 'foreground' ? foreground : restore)();
    assert.notEqual((await h.status()).get('returning'), true);
    const count = h.events.length;
    (first === 'foreground' ? restore : foreground)();
    restore();
    foreground();
    assert.equal(h.events.length, count + 1);
    assert.equal(h.events.at(-1).name, 'refresh');
    assert.equal((await h.status()).get('returning'), true);
    assert.equal((await h.status()).get('active'), true);
    assert.deepEqual(h.changes(), [true]);
    await assert.rejects(h.invoke('enterPictureInPicture'));
    controller.stateChange(PiPState.ABOUT_TO_STOP);
    assert.equal((await h.status()).get('returning'), true);
    controller.stateChange(PiPState.STOPPED);
    assert.deepEqual(h.changes(), [true, false]);
    assert.notEqual((await h.status()).get('returning'), true);
    assert.deepEqual(h.calls, []);
  });
}

test('cold foreground, close and cancelled restore keep the live output', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const controller = h.controllers[0];
  controller.stateChange(PiPState.STARTED);
  controller.stateChange(PiPState.ABOUT_TO_RESTORE);
  h.pip.foreground();
  assert.notEqual((await h.status()).get('returning'), true);
  h.pip.background();
  h.pip.foreground();
  controller.stateChange(PiPState.ABOUT_TO_STOP);
  assert.notEqual((await h.status()).get('returning'), true);
  controller.stateChange(PiPState.ABOUT_TO_RESTORE);
  assert.equal((await h.status()).get('returning'), true);
  const count = h.events.length;
  h.pip.background();
  assert.equal(h.events.length, count + 1);
  assert.equal(h.events.at(-1).name, 'refresh');
  assert.notEqual((await h.status()).get('returning'), true);
  assert.equal((await h.status()).get('surface'), '200');
  assert.deepEqual(h.changes(), [true]);
});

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
  assert.deepEqual(h.calls, []); // STOPPED has already closed the window.
  assert.equal(controller.stateChange, undefined);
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
  assert.deepEqual(h.calls, []);
});

test('timing logs require opt-in and cannot interrupt native callbacks', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture', { autoEnter: true });
  const controller = h.controllers[0];
  controller.stateChange(PiPState.ABOUT_TO_START);
  assert.equal(h.traces.length, 0);
  await h.invoke('updatePictureInPicture', { traceEnabled: true });
  controller.stateChange(PiPState.STARTED);
  assert.equal(h.traces.length, 1);
  await h.invoke('updatePictureInPicture', { traceEnabled: false });
  controller.stateChange(PiPState.STOPPED);
  assert.equal(h.traces.length, 1);
  assert.deepEqual(h.changes(), [true, false]);

  const broken = setup({ failLog: true });
  await broken.invoke('enterPictureInPicture', { traceEnabled: true });
  broken.controllers[0].stateChange(PiPState.STARTED);
  broken.controllers[0].stateChange(PiPState.STOPPED);
  assert.deepEqual(broken.calls, ['start', 'background']);
  assert.deepEqual(broken.changes(), [true, false]);
});

for (const [reason, state] of [['restore', PiPState.ABOUT_TO_RESTORE], ['close', PiPState.ABOUT_TO_STOP]]) {
  for (const rejects of [false, true]) {
    test(`late ${rejects ? 'rejected' : 'accepted'} start cannot background the page after ${reason}`, async () => {
      const h = setup();
      await h.invoke('updatePictureInPicture');
      const controller = h.controllers[0];
      const started = Promise.withResolvers();
      const finish = Promise.withResolvers();
      const original = controller.startPiP;
      controller.startPiP = () => { started.resolve(); return finish.promise; };
      const request = h.invoke('enterPictureInPicture', { traceEnabled: true });
      await started.promise;
      const stale = controller.stateChange;
      stale(PiPState.STARTED);
      stale(state);
      stale(state);
      controller.startPiP = original;
      if (rejects) finish.reject(new Error('interrupted'));
      else finish.resolve();
      const response = await request;
      assert.deepEqual(h.calls, []);
      assert.equal(response.get('backgroundRequested'), false);
      assert.deepEqual(h.changes(), [true]);
      // An advisory state on its own must not hide or freeze the live window.
      h.detach(h.surface);
      h.attach('350');
      assert.equal((await h.status()).get('surface'), '350');
      stale(PiPState.STOPPED);
      assert.deepEqual(h.changes(), [true, false]);
      assert.deepEqual(h.calls, []);
      assert.equal(h.traces.some(args => args.includes(state)), true);
      await h.invoke('enterPictureInPicture');
      stale(PiPState.ABOUT_TO_RESTORE);
      h.controllers[1].stateChange(PiPState.STARTED);
      assert.deepEqual(h.calls, ['start', 'background']);
      assert.deepEqual(h.changes(), [true, false, true]);
    });
  }
}

for (const method of ['stopPictureInPicture', 'updatePictureInPicture']) {
  test(`an immediate ${method} clear cancels only earlier queued starts`, async () => {
    const h = setup();
    const first = h.invoke('enterPictureInPicture');
    const stop = h.invoke(method, null);
    const next = h.invoke('enterPictureInPicture');
    await assert.rejects(first);
    await stop;
    await next;
    assert.deepEqual(h.calls, ['start', 'background']);
    assert.equal(h.controllers.length, 1);
  });

  test(`a pending start cannot background after ${method} clear`, async () => {
    const h = setup();
    await h.invoke('updatePictureInPicture');
    const original = h.controllers[0];
    const started = Promise.withResolvers();
    const finish = Promise.withResolvers();
    original.startPiP = () => { started.resolve(); return finish.promise; };
    const first = h.invoke('enterPictureInPicture');
    await started.promise;
    const stop = h.invoke(method, null);
    const next = h.invoke('enterPictureInPicture');
    original.stateChange(PiPState.ABOUT_TO_STOP);
    finish.resolve();
    await first;
    await stop;
    await next;
    assert.deepEqual(h.calls, ['stop', 'start', 'background']);
    assert.equal(h.controllers.length, 2);
  });
}

test('a clear during controller creation disposes the unused controller before the next start', async () => {
  const creating = Promise.withResolvers();
  const created = Promise.withResolvers();
  const h = setup({ creating, created });
  const first = h.invoke('enterPictureInPicture');
  await creating.promise;
  const stop = h.invoke('updatePictureInPicture', null);
  const next = h.invoke('enterPictureInPicture');
  created.resolve();
  await assert.rejects(first);
  await stop;
  await next;
  assert.equal(h.controllers[0].stateChange, undefined);
  assert.deepEqual(h.calls, ['stop', 'start', 'background']);
});

test('clearing an in-flight manual start cancels background even without a native stop event', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const started = Promise.withResolvers();
  const finish = Promise.withResolvers();
  h.controllers[0].startPiP = () => { started.resolve(); return finish.promise; };
  const first = h.invoke('enterPictureInPicture');
  await started.promise;
  const stop = h.invoke('stopPictureInPicture', null);
  finish.resolve();
  await first;
  await stop;
  assert.deepEqual(h.calls, ['stop']);
});

test('a late manual request joins an automatic start already in progress', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture', { autoEnter: true });
  const controller = h.controllers[0];
  controller.stateChange(PiPState.ABOUT_TO_START);
  const status = await h.invoke('enterPictureInPicture');
  assert.equal(status.get('requested'), true);
  assert.equal(status.get('backgroundRequested'), false);
  controller.stateChange(PiPState.STARTED);
  assert.deepEqual(h.calls, []);
  assert.deepEqual(h.changes(), [true]);
});

test('fallback waits for the native auto-start already in progress', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const controller = h.controllers[0];
  const original = controller.startPiP;
  controller.startPiP = async () => { controller.startPiP = original; throw new Error('rejected'); };
  h.context.moveAbilityToBackground = async () => {
    h.calls.push('background');
    controller.stateChange(PiPState.ABOUT_TO_START);
  };
  await h.invoke('enterPictureInPicture');
  assert.deepEqual(h.calls, ['background']);
  assert.equal((await h.status()).get('starting'), true);
  controller.stateChange(PiPState.STARTED);
  assert.deepEqual(h.changes(), [true]);
});

test('a restore during fallback backgrounding cancels only the late retry', async () => {
  const h = setup();
  await h.invoke('updatePictureInPicture');
  const controller = h.controllers[0];
  const background = Promise.withResolvers();
  const finish = Promise.withResolvers();
  h.context.moveAbilityToBackground = () => { background.resolve(); return finish.promise; };
  const original = controller.startPiP;
  controller.startPiP = async () => { controller.startPiP = original; throw new Error('rejected'); };
  const request = h.invoke('enterPictureInPicture');
  await background.promise;
  controller.stateChange(PiPState.ABOUT_TO_START);
  controller.stateChange(PiPState.ABOUT_TO_RESTORE);
  finish.resolve();
  await request;
  assert.deepEqual(h.calls, []);
  controller.stateChange(PiPState.STOPPED);
  assert.deepEqual(h.changes(), [false]);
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
  stale(PiPState.ERROR); // ERROR still requires a best-effort native stop.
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
