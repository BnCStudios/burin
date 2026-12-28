import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { getEventListeners } from "node:events";
import { readFileSync } from "node:fs";
import * as host from "../hosts/web/burin_app.mjs";

const { BurinAppHost, EffectOp, EffectOutcome, HttpMethod, LockReason, resolveUrl } = host;
const ok = EffectOutcome.ok;
const zig = readFileSync(new URL("../src/web_app.zig", import.meta.url), "utf8");
const [shim, effectsShim, domEffectsShim] = ["burin_app", "burin_effects", "burin_dom_effects"].map((name) =>
  readFileSync(new URL(`../hosts/web/${name}.mjs`, import.meta.url), "utf8"));
/** Digests and file reads finish on other threads, so wait for the result and never for a tick. */
async function until(check) {
  const deadline = performance.now() + 10000;
  while (!check()) {
    assert(performance.now() < deadline, `timed out: ${check}`);
    await new Promise((resolve) => setImmediate(resolve));
  }
}
const doneCount = (app) => app.log.filter(([kind]) => kind === "done").length;

// --- Browser fakes -----------------------------------------------------------------------------

const fakeGl = new Proxy({}, {
  get: (_, name) => {
    if (name === "isContextLost") return () => false;
    if (name === "clientWaitSync") return () => 1;
    if (name === "ALREADY_SIGNALED") return 1;
    if (typeof name === "string" && /^[A-Z0-9_]+$/.test(name)) return name.length;
    return () => ({});
  },
});

class FakeElement extends EventTarget {
  constructor(attributes = {}, type = "") {
    super();
    Object.assign(this, { attributes, type, tagName: "INPUT", style: {}, hidden: true, disabled: false, checked: false, value: "" });
    Object.assign(this, { focused: 0, clicked: 0, clientWidth: 800, clientHeight: 600, width: 0, height: 0, children: [], pickers: [] });
  }
  getAttribute(name) { return this.attributes[name] ?? null; }
  hasAttribute(name) { return name in this.attributes; }
  querySelectorAll(selector) { return selector === "[data-burin-slot]" ? this.children : []; }
  querySelector() { return null; }
  contains(other) { return other === this || this.children.includes(other); }
  getContext() { return fakeGl; }
  focus() { this.focused += 1; }
  click() { this.clicked += 1; }
  /** The host puts one input after a file slot for every picker request. */
  after(input) {
    if (this.showPicker) input.showPicker = this.showPicker;
    input.connected = true;
    this.pickers.push(input);
  }
  remove() { this.connected = false; }
}

const slotSpecs = [["text"], ["password", true], ["file"], ["checkbox"], ["file", true]];
const APP_SLICES = 4096;
const INPUT = 1024;
const INPUT_CAP = 512;
const OUTPUT = 2048;
const EFFECTS = 8192;
const OVERLAYS = 12288;

function fakeModule() {
  return { memory: new WebAssembly.Memory({ initial: 1 }), log: [] };
}
const at = (wasm, ptr, len) => new Uint8Array(wasm.memory.buffer, ptr, len);
const text = (bytes) => new TextDecoder().decode(bytes);
const isZero = (bytes) => bytes.every((byte) => byte === 0);

const live = new Set();

function makeHost({ companion: hasCompanion = true, app: extra = {}, companionExtra = {} } = {}) {
  const app = fakeModule();
  const received = (kind, args, len) => app.log.push([kind, ...args, text(at(app, INPUT, len))]);
  Object.assign(app, {
    queue: 0,
    overlays: 0,
    burin_app_input_ptr: () => INPUT,
    burin_app_input_cap: () => INPUT_CAP,
    burin_app_effects_ptr: () => EFFECTS,
    burin_app_effects_count: () => app.queue,
    burin_app_effects_ack: (count) => { app.queue -= count; },
    burin_app_effect_done: (id, outcome, value, len) => {
      app.last = { id, outcome, value, bytes: at(app, INPUT, len).slice() };
      app.log.push(["done", id, outcome, value, len]);
    },
    burin_app_field_input: (slot, len) => received("field", [slot], len),
    burin_app_lock: (reason) => app.log.push(["lock", reason]),
    burin_app_overlay_ptr: () => OVERLAYS,
    burin_app_overlay_count: () => app.overlays,
  }, extra);
  const companion = hasCompanion ? fakeModule() : null;
  if (companion) {
    Object.assign(companion, {
      burin_companion_input_ptr: () => INPUT,
      burin_companion_input_cap: () => INPUT_CAP,
      burin_companion_output_ptr: () => OUTPUT,
      burin_companion_output_cap: () => 256,
      burin_companion_receive: (op, slot, len) => companion.log.push(["receive", op, slot, text(at(companion, INPUT, len))]),
      burin_companion_wipe: () => companion.log.push(["wipe"]),
      burin_companion_call_upper: (len) => {
        const upper = new TextEncoder().encode(text(at(companion, INPUT, len)).toUpperCase());
        at(companion, OUTPUT, upper.length).set(upper);
        return upper.length;
      },
      burin_companion_call_refuse: () => -7,
      burin_companion_call_trap: () => { throw new WebAssembly.RuntimeError("unreachable"); },
      burin_companion_call_long: () => 257,
    }, companionExtra);
  }
  const canvas = new FakeElement();
  const fields = new FakeElement();
  fields.children = slotSpecs.filter(([, secret]) => hasCompanion || !secret).map(([type, secret], i) =>
    new FakeElement({ "data-burin-slot": String(i), ...(secret ? { "data-burin-companion": "" } : {}) }, type));
  const errors = [];
  const page = new BurinAppHost({ app, companion, dom, canvas, mirror: new FakeElement(), fields, onError: (error) => errors.push(error) });
  live.add(page);
  return { page, app, companion, canvas, fields, slots: page.slots, errors };
}

/** Queues commands the way a Zig app does. */
function queueCommands(app, commands) {
  const view = new DataView(app.memory.buffer);
  let free = APP_SLICES;
  commands.forEach((command, i) => {
    const base = EFFECTS + i * host.EFFECT_COMMAND_SIZE;
    at(app, base, host.EFFECT_COMMAND_SIZE).fill(0);
    view.setUint8(base, command.op);
    view.setUint8(base + 1, command.flags ?? 0);
    view.setUint8(base + 2, command.method ?? 0);
    view.setUint32(base + 4, command.id ?? i + 1, true);
    view.setUint16(base + 8, command.slot ?? 0, true);
    view.setUint32(base + 12, command.value ?? 0, true);
    for (const [offset, name] of [[16, "target"], [24, "meta"], [32, "body"]]) {
      const bytes = typeof command[name] === "string" ? new TextEncoder().encode(command[name]) : command[name] ?? new Uint8Array(0);
      at(app, free, bytes.length).set(bytes);
      view.setUint32(base + offset, command[`${name}Ptr`] ?? free, true);
      view.setUint32(base + offset + 4, command[`${name}Len`] ?? bytes.length, true);
      free += bytes.length;
    }
  });
  app.queue = commands.length;
}

/** Queues and pumps commands, then waits for all but the `pending` ones. */
async function effects(rig, ...commands) {
  const { app, page } = rig;
  const expected = doneCount(app) + commands.filter(({ pending }) => !pending).length;
  queueCommands(app, commands);
  page.pumpEffects();
  assert.equal(app.queue, 0, "every command is acknowledged");
  await until(() => doneCount(app) >= expected);
  return app.last;
}

/** Writes overlay record `i` the way a Zig app does. */
function putOverlay(app, i, slot, visible, flags, rect) {
  const view = new DataView(app.memory.buffer);
  const offset = OVERLAYS + i * host.OVERLAY_RECT_SIZE;
  view.setUint16(offset, slot, true);
  view.setUint8(offset + 2, visible);
  view.setUint8(offset + 3, flags);
  rect.forEach((n, k) => view.setFloat32(offset + 4 + k * 4, n, true));
}

const fire = (target, type, props = {}) => target.dispatchEvent(Object.assign(new Event(type, { cancelable: true }), props));

/** Node cannot construct a trusted event, so this calls the listeners with a plain object. */
const fireTrusted = (target, type, props = {}) => {
  for (const run of getEventListeners(target, type)) run({ type, target, isTrusted: true, preventDefault() {}, ...props });
};

/** Chooses a file in a slot, or in the input of a picker request. */
const chooseFile = (input, file) => {
  input.files = [file];
  fire(input, "change");
};
const lastPicker = (slot) => slot.pickers.at(-1);
const pickerClicks = (slot) => slot.pickers.reduce((sum, { clicked }) => sum + clicked, 0);

const windowFake = new EventTarget();
globalThis.window = windowFake;
const dom = await import("../hosts/web/burin_dom.mjs");
globalThis.location = { href: "https://app.example/notes", pathname: "/notes", search: "", hash: "" };
windowFake.location = globalThis.location;
const documentFake = { createElement: () => new FakeElement() };
globalThis.document = documentFake;
let frames = [];
globalThis.requestAnimationFrame = (run) => frames.push(run);
globalThis.cancelAnimationFrame = () => { frames = []; };
let observers = 0;
globalThis.ResizeObserver = class { observe() { observers += 1; } disconnect() { observers -= 1; } };

const originalFetch = globalThis.fetch;
const requests = [];
let respond = () => new Response("");
globalThis.fetch = async (url, options) => {
  // `fetch` copies the body before it returns.
  requests.push({ url, ...options, body: options.body?.slice() });
  return respond(url, options);
};

// --- Contract with src/web_app.zig -------------------------------------------------------------

function zigEnum(name) {
  const body = zig.match(new RegExp(`pub const ${name} = enum\\(u8\\) \\{([\\s\\S]*?)\\n\\};`))[1];
  return Object.fromEntries([...body.matchAll(/^\s+(\w+) = (\d+),/gm)].map(([, key, value]) => [key, Number(value)]));
}
for (const name of ["EffectOp", "HttpMethod", "EffectOutcome", "LockReason"]) {
  assert.deepEqual({ ...host[name] }, zigEnum(name), `${name} matches Zig`);
}
assert.deepEqual(Object.values(EffectOp), Array.from({ length: 15 }, (_, i) => i), "ops 0 to 14 exist and 15 does not");
const zigNumber = (name) => {
  const [, value, shift] = zig.match(new RegExp(`pub const ${name}: \\w+ = (\\d+)(?: << (\\d+))?;`));
  return Number(value) << Number(shift ?? 0);
};
for (const name of ["max_field_slots", "max_url_len", "max_effects", "max_random_bytes", "overlay_focus", "overlay_disabled",
  "overlay_clear", "effect_cross_origin", "effect_to_companion", "effect_wipe_body", "effect_lock_on_blur",
  "effect_no_store", "effect_no_referrer", "effect_manual_redirect", "effect_read_allow_origin", "http_status_redirect_blocked"]) {
  assert.equal(host[name.toUpperCase()], zigNumber(name), `${name} matches Zig`);
}
assert.equal(host.COMPANION_CALL_PREFIX, zig.match(/companion_call_prefix = "(\w+)"/)[1]);

function zigLayout(name) {
  const offsets = Object.fromEntries([...zig.matchAll(new RegExp(`@offsetOf\\(${name}, "(\\w+)"\\) == (\\d+)`, "g"))].map(([, key, value]) => [key, Number(value)]));
  return { size: Number(zig.match(new RegExp(`@sizeOf\\(${name}\\) == (\\d+)`))[1]), offsets };
}
{
  const { size, offsets } = zigLayout("OverlayRect");
  assert.equal(size, host.OVERLAY_RECT_SIZE);
  const view = new DataView(new ArrayBuffer(size + 4));
  view.setUint16(4 + offsets.slot_index, 0x0102, true);
  view.setUint8(4 + offsets.visible, 1);
  view.setUint8(4 + offsets.flags, 5);
  ["x", "y", "w", "h", "font_size"].forEach((key, i) => view.setFloat32(4 + offsets[key], i + 0.5, true));
  assert.deepEqual(host.decodeOverlayRect(view, 4), { slotIndex: 0x0102, visible: true, flags: 5, x: 0.5, y: 1.5, w: 2.5, h: 3.5, fontSize: 4.5 });
}
{
  const { size, offsets } = zigLayout("EffectCommand");
  assert.equal(size, host.EFFECT_COMMAND_SIZE);
  const view = new DataView(new ArrayBuffer(size + 4));
  view.setUint8(4 + offsets.op, 3);
  view.setUint8(4 + offsets.flags, 4);
  view.setUint8(4 + offsets.method, 5);
  view.setUint32(4 + offsets.request_id, 0xfffffffe, true);
  view.setUint16(4 + offsets.slot_index, 7, true);
  view.setUint32(4 + offsets.value, 8, true);
  ["target", "meta", "body"].forEach((key, i) => {
    view.setUint32(4 + offsets[key], 100 + i, true);
    view.setUint32(8 + offsets[key], 200 + i, true);
  });
  assert.deepEqual(host.decodeEffectCommand(view, 4), {
    op: 3, flags: 4, method: 5, requestId: 0xfffffffe, slotIndex: 7, value: 8,
    target: { ptr: 100, len: 200 }, meta: { ptr: 101, len: 201 }, body: { ptr: 102, len: 202 },
  });
}

// --- Source rules ------------------------------------------------------------------------------

for (const source of [shim, effectsShim, domEffectsShim]) {
  assert.doesNotMatch(source, /JSON\s*\.\s*parse|\.json\s*\(|\beval\s*\(|new Function|setAttribute\s*\(\s*["']style/);
}
for (const source of [shim, effectsShim]) assert.doesNotMatch(source, /innerHTML/);
assert.deepEqual(domEffectsShim.match(/\S+\.innerHTML/g), ["template.innerHTML"], "fragments are parsed only in an inert template");
const imports = (source) => [...source.matchAll(/\bfrom\s+"([^"]+)"|\bimport\s*\(/g)].map(([, name]) => name);
assert.deepEqual(imports(domEffectsShim), ["./burin_effects.mjs"]);
assert.deepEqual(imports(effectsShim), []);
assert.doesNotMatch(domEffectsShim, /(?:window|globalThis|self)\s*(?:\.\s*\w+|\[[^\]]*\])\s*=[^=]/, "nothing is attached to the page");

// --- URLs --------------------------------------------------------------------------------------

const base = "https://app.example/notes";
assert.equal(resolveUrl("/api?q=1&r=2", base), "https://app.example/api?q=1&r=2");
assert.equal(resolveUrl("https://app.example/x", base), "https://app.example/x");
assert.equal(resolveUrl("https://other.example/x", base, true), "https://other.example/x");
for (const url of ["", "javascript:alert(1)", "data:text/plain,x", "blob:https://app.example/1", "file:///etc", "/a b", "/a\"", "/a'", "/<a>",
  "/a\\b", "/a`", "/a\n", "/a\u0000", "/é", "https://user:pass@app.example/", "/" + "a".repeat(2048), null]) {
  assert.throws(() => resolveUrl(url, base), TypeError, String(url));
  assert.throws(() => resolveUrl(url, base, true), TypeError, String(url));
}
for (const url of ["//other.example/x", "https://other.example/x", "http://app.example/x", "https://app.example:8443/x"]) {
  assert.throws(() => resolveUrl(url, base), TypeError, url);
}

// --- Overlays ----------------------------------------------------------------------------------

{
  const rig = makeHost();
  const { page, app, slots } = rig;
  const put = (...record) => putOverlay(app, ...record);
  slots[0].value = "draft";
  put(0, 0, 1, host.OVERLAY_FOCUS | host.OVERLAY_CLEAR, [10, 20, 200, 30, 16]);
  put(1, 5, 1, 0, [0, 0, 10, 10, 16]);
  put(2, 65535, 1, 0, [0, 0, 10, 10, 16]);
  put(3, 1, 1, 0, [NaN, 0, 10, 10, 16]);
  put(4, 2, 1, 0, [0, 0, -1, 10, 16]);
  put(5, 3, 1, 0, [0, Infinity, 10, 10, 16]);
  app.overlays = 6;
  page.placeOverlays();
  assert.deepEqual(slots.map((el) => el.hidden), [false, true, true, true, true], "only the valid record shows a field");
  assert.deepEqual(slots[0].style, { transform: "translate(10px,20px)", width: "200px", height: "30px", fontSize: "16px" });
  assert.equal(slots[0].value, "");
  slots[0].value = "kept";
  page.placeOverlays();
  assert.equal(slots[0].focused, 1, "focus and clear act once per rising edge");
  assert.equal(slots[0].value, "kept");
  put(0, 0, 1, host.OVERLAY_DISABLED, [10, 20, 200, 30, 16]);
  page.placeOverlays();
  assert.equal(slots[0].disabled, true);
  app.overlays = 0;
  page.placeOverlays();
  assert.equal(slots[0].hidden, true, "a slot without a record is hidden");
  app.overlays = 0xffffffff;
  page.placeOverlays();
  app.burin_app_overlay_ptr = () => 65536 - 4;
  assert.throws(() => page.placeOverlays(), RangeError);

  const fields = new FakeElement();
  const build = () => new BurinAppHost({ app, dom, canvas: new FakeElement(), mirror: new FakeElement(), fields });
  fields.children = Array.from({ length: 33 }, (_, i) => new FakeElement({ "data-burin-slot": String(i) }, "text"));
  assert.throws(build, /Too many field slots/);
  fields.children = [new FakeElement({ "data-burin-slot": "1" }, "text")];
  assert.throws(build, /out of order/);
}
{
  const { page, app, slots } = makeHost();
  app.overlays = 1;
  putOverlay(app, 0, 0, 0, 0, [10, 20, 200, 30, 16]);
  page.placeOverlays();
  assert.deepEqual([slots[0].hidden, slots[0].style], [true, {}]);
  putOverlay(app, 0, 0, 1, 0, [10, 20, 200, 30, 16]);
  page.placeOverlays();
  assert.equal(slots[0].hidden, false);
  assert.deepEqual(slots[0].style, { transform: "translate(10px,20px)", width: "200px", height: "30px", fontSize: "16px" },
    "showing a hidden record applies its unchanged geometry");
}

// --- Fields and secrets ------------------------------------------------------------------------

{
  const { app, companion, slots, errors, page } = makeHost();
  slots[0].value = "héllo";
  fire(slots[0], "input");
  assert.deepEqual(app.log, [["field", 0, "héllo"]]);
  assert(isZero(at(app, INPUT, INPUT_CAP)));

  slots[1].value = "hunter2";
  fire(slots[1], "input");
  assert.deepEqual(companion.log, [["receive", EffectOp.none, 1, "hunter2"]]);
  assert(isZero(at(companion, INPUT, INPUT_CAP)), "the companion input is wiped after delivery");
  assert.equal(app.log.length, 1);
  assert(!text(at(app, 0, 65536)).includes("hunter2"), "a secret never enters app memory");

  slots[3].checked = true;
  fire(slots[3], "input");
  assert.deepEqual(app.log.at(-1), ["field", 3, "\u0001"]);

  slots[1].value = "x".repeat(INPUT_CAP + 1);
  fire(slots[1], "input");
  assert.equal(companion.log.length, 1, "text that does not fit is not delivered in part");
  assert(isZero(at(companion, INPUT, INPUT_CAP)));
  assert.equal(errors.length, 1);

  slots[4].files = [new Blob(["key file"])];
  fire(slots[4], "change");
  await until(() => companion.log.length === 2);
  assert.deepEqual(companion.log.at(-1), ["receive", EffectOp.none, 4, "key file"]);
  assert.equal(page.disposed, false);
}
{
  const { app, slots, fields } = makeHost({ app: { burin_app_key: (code, down, mods) => { app.keys.push([code, down, mods]); return 1; }, keys: [] } });
  const key = (target, props) => windowFake.dispatchEvent(Object.defineProperty(Object.assign(new Event("keydown", { cancelable: true }), props), "target", { value: target }));
  key(windowFake, { key: "a", keyCode: 65, ctrlKey: true });
  key(slots[0], { key: "b", keyCode: 66 });
  key(slots[0], { key: "Enter", keyCode: 13 });
  assert.deepEqual(app.keys, [[65, 1, 2], [13, 1, 0]], "a field keeps what is typed into it");
  assert(fields.contains(slots[0]));
}
{
  // A companion that cannot receive bytes must not swallow them.
  const deaf = () => makeHost({ companionExtra: { burin_companion_receive: undefined } });
  const typed = deaf();
  typed.slots[1].value = "hunter2";
  fire(typed.slots[1], "input");
  assert.match(String(typed.errors), /needs a companion that receives it/);
  const chosen = deaf();
  chosen.slots[4].files = [new Blob(["key file"])];
  fire(chosen.slots[4], "change");
  await until(() => chosen.errors.length === 1);
  assert.match(String(chosen.errors), /needs a companion that receives it/);
}
for (const page of live) page.dispose();
live.clear();

// --- Locks and zeroization ---------------------------------------------------------------------

const dirty = ({ app, companion, slots }) => {
  at(app, INPUT, INPUT_CAP).fill(0xaa);
  at(companion, INPUT, INPUT_CAP).fill(0xaa);
  at(companion, OUTPUT, 256).fill(0xaa);
  slots[1].value = "hunter2";
  slots[0].value = "draft";
};
const assertWiped = ({ app, companion, slots }, reason, why) => {
  assert(isZero(at(app, INPUT, INPUT_CAP)), why);
  assert(isZero(at(companion, INPUT, INPUT_CAP)), why);
  assert(isZero(at(companion, OUTPUT, 256)), why);
  assert.equal(slots[1].value, "", why);
  assert.equal(slots[0].value, "draft", why);
  assert.deepEqual(companion.log.at(-1), ["wipe"], why);
  assert.deepEqual(app.log.at(-1), ["lock", reason], why);
};
{
  const rig = makeHost();
  dirty(rig);
  rig.page.lock();
  assertWiped(rig, LockReason.explicit, "lock()");

  dirty(rig);
  fire(windowFake, "blur");
  assert.equal(rig.slots[1].value, "hunter2", "blur locks only when configured");
  fire(windowFake, "pagehide");
  assertWiped(rig, LockReason.pagehide, "pagehide");

  assert.equal((await effects(rig, { op: EffectOp.idle_timer_config, value: 60000, flags: host.EFFECT_LOCK_ON_BLUR })).outcome, ok);
  dirty(rig);
  fire(windowFake, "blur");
  assertWiped(rig, LockReason.blur, "blur");
  await effects(rig, { op: EffectOp.idle_timer_config, value: 0 });

  // Idle expiry, driven by a fake clock.
  const realNow = Date.now;
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  let now = 1000;
  const timers = new Map();
  Date.now = () => now;
  globalThis.setTimeout = (run, delay) => { const id = {}; timers.set(id, { run, due: now + delay }); return id; };
  globalThis.clearTimeout = (id) => timers.delete(id);
  const advance = (ms) => {
    now += ms;
    for (const [id, { run, due }] of [...timers]) if (due <= now) { timers.delete(id); run(); }
  };
  await effects(rig, { op: EffectOp.idle_timer_config, value: 500 });
  const locks = () => rig.app.log.filter(([kind]) => kind === "lock").length;
  const before = locks();
  dirty(rig);
  advance(400);
  fire(windowFake, "pointermove");
  advance(400);
  assert.equal(locks(), before, "input restarts the timer");
  advance(100);
  assertWiped(rig, LockReason.idle, "idle expiry");
  assert.equal(timers.size, 0);
  fire(windowFake, "keydown", { key: "a", keyCode: 65 });
  assert.equal(timers.size, 1, "the next input arms the timer again");
  dirty(rig);
  now += 10000;
  fire(windowFake, "pointermove");
  assertWiped(rig, LockReason.idle, "a late timer cannot outlive a sleeping computer");
  await effects(rig, { op: EffectOp.idle_timer_config, value: 0 });
  assert.equal(timers.size, 0);
  assert.equal((await effects(rig, { op: EffectOp.idle_timer_config, value: 0x80000000 })).outcome, EffectOutcome.rejected);
  Date.now = realNow;
  globalThis.setTimeout = realSetTimeout;
  globalThis.clearTimeout = realClearTimeout;

  dirty(rig);
  at(rig.companion, 40000, 4).fill(0xaa);
  rig.page.dispose();
  assertWiped(rig, LockReason.dispose, "dispose()");
  assert(isZero(at(rig.companion, 0, 65536)), "dispose clears all companion memory");
  const { length } = rig.app.log;
  rig.page.dispose();
  rig.page.lock();
  fire(windowFake, "pagehide");
  fire(rig.slots[0], "input");
  assert.equal(rig.app.log.length, length, "a disposed host hears nothing");
  for (const type of ["pointerdown", "pointermove", "wheel", "keydown", "keyup", "input", "pagehide", "blur", "focus", "popstate"]) {
    assert.equal(getEventListeners(windowFake, type).length, 0, `dispose removes ${type}`);
    assert.equal(getEventListeners(rig.canvas, type).length, 0, `dispose removes ${type}`);
  }
}
{
  // Bytes requested before a lock must not reach the companion after it.
  const rig = makeHost();
  let release;
  respond = () => new Promise((resolve) => { release = () => resolve(new Response("late secret")); });
  await effects(rig, { op: EffectOp.http_fetch, target: "/key", flags: host.EFFECT_TO_COMPANION, pending: true });
  rig.page.lock();
  await until(() => release);
  release();
  await until(() => doneCount(rig.app) === 1);
  assert.equal(rig.app.last.outcome, EffectOutcome.cancelled);
  assert.equal(rig.companion.log.some(([kind]) => kind === "receive"), false);
  // Nor may bytes that the companion returned before a lock reach the app after it.
  for (const name of ["upper", "refuse"]) {
    const seen = [];
    const late = makeHost({ app: {
      burin_app_effect_done: (id, outcome, value, len) => seen.push([outcome, value, len, isZero(at(late.app, INPUT, INPUT_CAP))]),
    } });
    const pumped = effects(late, { op: EffectOp.companion_call, target: `burin_companion_call_${name}`, body: "seal", pending: true });
    late.page.lock();
    await pumped;
    await until(() => seen.length === 1);
    assert.deepEqual(seen, [[EffectOutcome.cancelled, 0, 0, true]], name);
    late.page.dispose();
  }
  // A companion that traps while it wipes still loses its buffers.
  rig.companion.burin_companion_wipe = () => { throw new WebAssembly.RuntimeError("unreachable"); };
  dirty(rig);
  fire(windowFake, "pagehide");
  assert(isZero(at(rig.companion, 0, 65536)));
  assert.equal(rig.page.disposed, true);
}

{
  const { page, companion, slots } = makeHost();
  slots[3].checked = true;
  slots[3].attributes["data-burin-companion"] = "";
  page.lock();
  assert.equal(slots[3].checked, false, "a lock clears a secret checkbox");
  assert.deepEqual(companion.log, [["wipe"]]);
  page.dispose();
}
{
  // A capacity without its pointer is no buffer, and never the bytes at address 0.
  const rig = makeHost({
    app: { burin_app_input_ptr: undefined, burin_app_input_cap: () => 32 },
    companionExtra: { burin_companion_output_ptr: undefined, burin_companion_output_cap: () => 32 },
  });
  at(rig.app, 0, 32).fill(0x5a);
  at(rig.companion, 0, 32).fill(0x5a);
  rig.page.lock();
  assert.equal((await effects(rig, { op: EffectOp.random_bytes, value: 16 })).outcome, EffectOutcome.too_large);
  assert.equal((await effects(rig, { op: EffectOp.companion_call, target: "burin_companion_call_upper", body: "seal" })).outcome, EffectOutcome.too_large);
  for (const wasm of [rig.app, rig.companion]) assert(at(wasm, 0, 32).every((byte) => byte === 0x5a));
  rig.page.dispose();
}

// --- Effects -----------------------------------------------------------------------------------

{
  const rig = makeHost();
  const { app, companion, slots } = rig;
  requests.length = 0;
  respond = () => new Response("{\"raw\": tru", { status: 418 });
  let last = await effects(rig, { op: EffectOp.http_fetch, id: 77, target: "/api", method: HttpMethod.post, meta: "Content-Type: text/plain\nX-A: b:c\n", body: "hi" });
  assert.deepEqual([last.id, last.outcome, last.value, text(last.bytes)], [77, ok, 418, "{\"raw\": tru"], "status and body arrive raw");
  assert(isZero(at(app, INPUT, INPUT_CAP)));
  assert.equal(requests[0].url, "https://app.example/api");
  assert.equal(requests[0].method, "POST");
  assert.equal(requests[0].mode, "same-origin");
  assert.equal(requests[0].credentials, "same-origin");
  assert.equal(text(requests[0].body), "hi");
  assert.equal(requests[0].headers.get("x-a"), "b:c");

  for (const command of [
    { target: "https://other.example/" }, { target: "//other.example/" }, { target: "javascript:alert(1)" }, { target: "" },
    { target: "/a", method: 6 }, { target: "/a", body: "no body on GET" }, { target: "/a", meta: "no colon" }, { target: "/a", meta: "bad name: x" },
    { target: new Uint8Array([0x2f, 0xff]) }, { targetPtr: 65535, targetLen: 2 }, { target: "/a", bodyPtr: 0xffffffff, bodyLen: 0xffffffff },
  ]) {
    last = await effects(rig, { op: EffectOp.http_fetch, ...command });
    assert.equal(last.outcome, EffectOutcome.rejected, JSON.stringify(command));
  }
  assert.equal(requests.length, 1, "refused commands never reach the network");

  await effects(rig, { op: EffectOp.http_fetch, target: "https://other.example/x", flags: host.EFFECT_CROSS_ORIGIN });
  assert.equal(requests[1].mode, "cors");
  assert.equal(requests[1].credentials, "omit");

  respond = () => new Response("x".repeat(INPUT_CAP + 1));
  assert.equal((await effects(rig, { op: EffectOp.http_fetch, target: "/big" })).outcome, EffectOutcome.too_large);
  respond = () => new Response("12345");
  assert.equal((await effects(rig, { op: EffectOp.http_fetch, target: "/big", value: 4 })).outcome, EffectOutcome.too_large);
  assert.equal((await effects(rig, { op: EffectOp.http_fetch, target: "/big", value: 5 })).outcome, ok);
  respond = () => { throw new TypeError("offline"); };
  assert.equal((await effects(rig, { op: EffectOp.http_fetch, target: "/x" })).outcome, EffectOutcome.failed);

  // Without the newer flags a request keeps the options that it always had.
  assert.deepEqual(Object.keys(requests[0]).sort(), ["body", "credentials", "headers", "method", "mode", "signal", "url"]);
  const redirect = () => Object.defineProperty(new Response(null), "type", { value: "opaqueredirect" });
  respond = (_, options) => {
    assert.deepEqual([options.cache, options.referrerPolicy, options.redirect], ["no-store", "no-referrer", "manual"]);
    return Object.defineProperty(redirect(), "status", { value: 0 });
  };
  const strict = host.EFFECT_NO_STORE | host.EFFECT_NO_REFERRER | host.EFFECT_MANUAL_REDIRECT | host.EFFECT_READ_ALLOW_ORIGIN;
  last = await effects(rig, { op: EffectOp.http_fetch, target: "/moved", flags: strict });
  assert.deepEqual([last.outcome, last.value, last.bytes.length], [ok, host.HTTP_STATUS_REDIRECT_BLOCKED, 0], "a blocked redirect is not a failure");
  for (const [headers, limit, expected] of [
    [{ "Access-Control-Allow-Origin": "*" }, 4, "*\nbody"], [{}, 0, "\nbody"], [{ "Access-Control-Allow-Origin": "https://a.example" }, 0, "https://a.example\nbody"],
  ]) {
    respond = () => new Response("body", { headers });
    last = await effects(rig, { op: EffectOp.http_fetch, target: "/cors", value: limit, flags: host.EFFECT_READ_ALLOW_ORIGIN });
    assert.deepEqual([last.outcome, last.value, text(last.bytes)], [ok, 200, expected]);
  }
  for (const [headers, body] of [[{ "Access-Control-Allow-Origin": "a".repeat(INPUT_CAP) }, ""], [{}, "x".repeat(INPUT_CAP)]]) {
    respond = () => new Response(body, { headers });
    assert.equal((await effects(rig, { op: EffectOp.http_fetch, target: "/cors", flags: host.EFFECT_READ_ALLOW_ORIGIN })).outcome, EffectOutcome.too_large);
  }

  last = await effects(rig, { op: EffectOp.random_bytes, value: 32 });
  assert.equal(last.bytes.length, 32);
  assert(!isZero(last.bytes));
  await effects(rig, { op: EffectOp.random_bytes, value: 16, flags: host.EFFECT_TO_COMPANION, slot: 9 });
  assert.deepEqual([app.last.outcome, app.last.value, app.last.bytes.length], [ok, 16, 0]);
  assert.deepEqual(companion.log.at(-1).slice(0, 3), ["receive", EffectOp.random_bytes, 9]);
  assert(isZero(at(companion, INPUT, INPUT_CAP)));
  for (const [value, outcome] of [[0, EffectOutcome.rejected], [65537, EffectOutcome.rejected], [INPUT_CAP + 1, EffectOutcome.too_large]]) {
    assert.equal((await effects(rig, { op: EffectOp.random_bytes, value })).outcome, outcome);
  }

  last = await effects(rig, { op: EffectOp.sha256_digest, body: "abc", flags: host.EFFECT_WIPE_BODY });
  assert.deepEqual(Buffer.from(last.bytes), createHash("sha256").update("abc").digest());
  assert(isZero(at(app, APP_SLICES, 3)), "the source is wiped on request");
  await effects(rig, { op: EffectOp.sha256_digest, body: "abc" });
  assert.equal(text(at(app, APP_SLICES, 3)), "abc");
  for (const [bad, outcome] of [
    [{ meta: new Uint8Array([0xff]) }, EffectOutcome.rejected], [{ target: new Uint8Array([0xff]) }, EffectOutcome.rejected],
    [{ metaPtr: 65535, metaLen: 2 }, EffectOutcome.rejected], [{ targetLen: host.MAX_URL_LEN + 1 }, EffectOutcome.too_large],
  ]) {
    const start = APP_SLICES + (bad.meta ?? bad.target ?? []).length;
    at(app, start, 6).fill(0);
    last = await effects(rig, { op: EffectOp.sha256_digest, body: "secret", flags: host.EFFECT_WIPE_BODY, ...bad });
    assert.equal(last.outcome, outcome);
    assert(isZero(at(app, start, 6)), "bad text does not keep the body from being wiped");
  }

  const revoked = [];
  const links = [];
  let blob;
  URL.createObjectURL = (value) => { blob = value; return "blob:1"; };
  URL.revokeObjectURL = (url) => revoked.push(url);
  globalThis.document = { createElement: () => { const link = new FakeElement(); links.push(link); return link; } };
  last = await effects(rig, { op: EffectOp.file_download, target: "notes.txt", meta: "text/plain", body: "saved" });
  assert.equal(last.outcome, ok);
  assert.deepEqual([links[0].download, links[0].href, links[0].clicked, blob.type, await blob.text()], ["notes.txt", "blob:1", 1, "text/plain", "saved"]);
  assert.equal((await effects(rig, { op: EffectOp.file_download, target: "../x", body: "x" })).outcome, EffectOutcome.rejected);

  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { userActivation: { isActive: true } } });
  let picked = doneCount(app);
  const pickDone = () => { picked += 1; return until(() => doneCount(app) === picked); };
  slots[2].accept = ".json";
  await effects(rig, { op: EffectOp.open_file_picker, slot: 2, id: 5, pending: true });
  const input = lastPicker(slots[2]);
  assert.deepEqual([input.clicked, input.type, input.accept, input.hidden, input.connected], [1, "file", ".json", true, true]);
  chooseFile(input, new Blob(["contents"]));
  await pickDone();
  assert.equal(input.connected, false, "a finished request removes its input");
  assert.deepEqual([app.last.id, app.last.outcome, app.last.value, text(app.last.bytes)], [5, ok, 8, "contents"]);
  await effects(rig, { op: EffectOp.open_file_picker, slot: 2, pending: true });
  fire(lastPicker(slots[2]), "cancel");
  await pickDone();
  assert.equal(app.last.outcome, EffectOutcome.cancelled);
  await effects(rig, { op: EffectOp.open_file_picker, slot: 4, pending: true });
  chooseFile(lastPicker(slots[4]), new Blob(["key"]));
  await pickDone();
  assert.deepEqual([app.last.outcome, app.last.value, app.last.bytes.length], [ok, 3, 0], "a secret slot keeps its file from the app");
  assert.deepEqual(companion.log.at(-1), ["receive", EffectOp.open_file_picker, 4, "key"]);
  for (const slot of [0, 5, 65535]) assert.equal((await effects(rig, { op: EffectOp.open_file_picker, slot })).outcome, EffectOutcome.rejected);

  let clipboard = null;
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard: { writeText: async (value) => { clipboard = value; } } } });
  assert.equal((await effects(rig, { op: EffectOp.clipboard_write, body: "cöpy" })).outcome, ok);
  assert.equal(clipboard, "cöpy");
  assert.equal((await effects(rig, { op: EffectOp.clipboard_write, body: new Uint8Array([0xff]) })).outcome, EffectOutcome.rejected);

  const call = (name, extra = {}) => effects(rig, { op: EffectOp.companion_call, target: name, body: "seal", ...extra });
  last = await call("burin_companion_call_upper", { flags: host.EFFECT_WIPE_BODY });
  assert.deepEqual([last.outcome, last.value, text(last.bytes)], [ok, 4, "SEAL"]);
  assert(isZero(at(companion, INPUT, INPUT_CAP)) && isZero(at(companion, OUTPUT, 256)), "scratch buffers are wiped");
  assert(!text(at(app, 0, 65536)).toLowerCase().includes("seal"), "nothing of the call remains in the app");
  assert.deepEqual([(await call("burin_companion_call_refuse")).value, app.last.outcome], [-7, ok]);
  assert.equal((await call("burin_companion_call_trap")).outcome, EffectOutcome.failed);
  assert(isZero(at(companion, INPUT, INPUT_CAP)));
  assert.equal((await call("burin_companion_call_long")).outcome, EffectOutcome.too_large);
  assert.equal((await call("burin_companion_call_upper", { value: 3 })).outcome, EffectOutcome.too_large);
  assert.equal((await call("burin_companion_call_upper", { body: "x".repeat(INPUT_CAP + 1) })).outcome, EffectOutcome.too_large);
  for (const name of ["burin_companion_wipe", "burin_companion_call_missing", "memory", "constructor", ""]) {
    assert.equal((await call(name)).outcome, EffectOutcome.rejected, name);
  }
  for (const command of [{ op: EffectOp.none }, ...[9, 10, 11, 12, 13, 14, 15, 255].map((op) => ({ op, target: "region", body: "x" })), { op: EffectOp.clipboard_write, flags: host.EFFECT_TO_COMPANION }]) {
    assert.equal((await effects(rig, command)).outcome, EffectOutcome.rejected);
  }

  app.queue = host.MAX_EFFECTS + 1;
  assert.throws(() => rig.page.pumpEffects(), RangeError);
  app.queue = 0;
  rig.page.dispose();
  assert.deepEqual(revoked, ["blob:1"], "dispose releases downloads");
  globalThis.document = documentFake;
}
{
  // A picker that cannot open answers at once and leaves nothing pending.
  const rig = makeHost();
  const { app, page, slots } = rig;
  const el = slots[2];
  const pick = (extra) => effects(rig, { op: EffectOp.open_file_picker, slot: 2, ...extra });
  app.overlays = 1;
  putOverlay(app, 0, 2, 1, host.OVERLAY_DISABLED, [0, 0, 10, 10, 16]);
  page.placeOverlays();
  assert.equal((await pick()).outcome, EffectOutcome.rejected);
  assert.equal(pickerClicks(el), 0);
  putOverlay(app, 0, 2, 1, 0, [0, 0, 10, 10, 16]);
  page.placeOverlays();

  const realNavigator = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  const userActivation = { isActive: false };
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { userActivation } });
  assert.equal((await pick()).outcome, EffectOutcome.rejected);
  assert.equal(pickerClicks(el), 0);
  userActivation.isActive = true;
  await pick({ pending: true });
  assert.equal(pickerClicks(el), 1);
  let done = doneCount(app);
  fire(lastPicker(el), "cancel");
  await until(() => doneCount(app) === done + 1);
  Object.defineProperty(globalThis, "navigator", realNavigator);

  el.showPicker = () => { throw new DOMException("No user gesture", "NotAllowedError"); };
  assert.equal((await pick()).outcome, EffectOutcome.rejected);
  assert.equal(lastPicker(el).connected, false, "a refused request removes its input");
  chooseFile(el, new Blob(["later"]));
  await until(() => app.log.at(-1)[0] === "field");
  assert.deepEqual(app.log.at(-1), ["field", 2, "later"], "a refused picker does not claim the next file");
  let shown = 0;
  el.showPicker = () => { shown += 1; };
  await pick({ pending: true });
  done = doneCount(app);
  chooseFile(lastPicker(el), new Blob(["later"]));
  await until(() => doneCount(app) === done + 1);
  assert.deepEqual([shown, pickerClicks(el), app.last.outcome, text(app.last.bytes)], [1, 1, ok, "later"]);
  page.dispose();
}
{
  // Without `showPicker` and `userActivation`, only a trusted gesture shows that a click can work.
  const rig = makeHost();
  const { app, page, canvas, slots } = rig;
  const el = slots[2];
  assert.equal(el.showPicker, undefined);
  assert.equal(globalThis.navigator?.userActivation, undefined);
  assert.equal((await effects(rig, { op: EffectOp.open_file_picker, slot: 2 })).outcome, EffectOutcome.rejected);
  assert.equal(pickerClicks(el), 0);
  el.files = [new Blob(["ordinary"])];
  fire(el, "change");
  await until(() => app.log.at(-1)[0] === "field");
  assert.deepEqual(app.log.at(-1), ["field", 2, "ordinary"], "a refused picker does not claim the next file");

  // The command is still in the table, so raising the count queues it again.
  const pickDuring = (run, count = 1) => { app.queue = count; run(); };
  for (const run of [
    () => fire(canvas, "pointerup"),
    () => fireTrusted(canvas, "pointerup", { pointerType: "mouse" }),
    () => fireTrusted(canvas, "pointerdown", { pointerType: "touch" }),
    () => fireTrusted(windowFake, "keydown", { key: "Escape" }),
    () => fireTrusted(windowFake, "keyup", { key: "a" }),
  ]) {
    const done = doneCount(app);
    pickDuring(run);
    await until(() => doneCount(app) === done + 1);
    assert.deepEqual([app.last.outcome, pickerClicks(el)], [EffectOutcome.rejected, 0], String(run));
    app.log.length = 0;
    fire(el, "change");
    await until(() => app.log.length === 1);
    assert.deepEqual(app.log, [["field", 2, "ordinary"]], "the next ordinary file reaches the field");
  }
  let clicks = 0;
  for (const run of [
    () => fireTrusted(canvas, "pointerdown", { pointerType: "mouse" }),
    () => fireTrusted(canvas, "pointerup", { pointerType: "touch" }),
    () => fireTrusted(windowFake, "keydown", { key: "a" }),
  ]) {
    const done = doneCount(app);
    pickDuring(run);
    assert.equal(pickerClicks(el), clicks += 1, String(run));
    fire(lastPicker(el), "cancel");
    await until(() => doneCount(app) === done + 1);
    assert.equal(app.last.outcome, EffectOutcome.cancelled);
  }
  // The gesture ends with its event.
  assert.equal((await effects(rig, { op: EffectOp.open_file_picker, slot: 2 })).outcome, EffectOutcome.rejected);
  // One gesture opens one picker. The refused second command leaves the first one pending.
  const second = at(app, EFFECTS + host.EFFECT_COMMAND_SIZE, host.EFFECT_COMMAND_SIZE);
  second.set(at(app, EFFECTS, host.EFFECT_COMMAND_SIZE));
  second[4] = 2;
  const done = doneCount(app);
  pickDuring(() => fireTrusted(canvas, "pointerup"), 2);
  await until(() => doneCount(app) === done + 1);
  assert.deepEqual([app.last.id, app.last.outcome, pickerClicks(el)], [2, EffectOutcome.rejected, clicks + 1]);
  chooseFile(lastPicker(el), new Blob(["ordinary"]));
  await until(() => doneCount(app) === done + 2);
  assert.deepEqual([app.last.id, app.last.outcome, text(app.last.bytes)], [1, ok, "ordinary"]);

  // The browser may still ignore a click after a gesture. Such a pick ends and claims no later file.
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  const timers = new Map();
  globalThis.setTimeout = (run) => { const id = {}; timers.set(id, run); return id; };
  globalThis.clearTimeout = (id) => timers.delete(id);
  const expire = () => { for (const [id, run] of [...timers]) { timers.delete(id); run(); } };
  for (const end of [
    expire,
    () => fireTrusted(el, "click"),
    () => {
      fire(windowFake, "blur");
      assert.equal(timers.size, 0, "an open dialog has no time limit");
      fire(windowFake, "focus");
      assert.equal(timers.size, 1);
      expire();
    },
  ]) {
    app.log.length = 0;
    pickDuring(() => fireTrusted(windowFake, "keydown", { key: "a" }));
    assert.deepEqual([timers.size, doneCount(app)], [1, 0], "the pick is pending");
    end();
    await until(() => doneCount(app) === 1);
    assert.deepEqual([app.last.outcome, timers.size], [EffectOutcome.cancelled, 0], String(end));
    app.log.length = 0;
    fire(el, "change");
    await until(() => app.log.length === 1);
    assert.deepEqual(app.log, [["field", 2, "ordinary"]], "the next ordinary file reaches the field");
  }

  // A cancelled pick may have an open dialog or an ignored click. Its late file reaches nobody, and
  // it takes nothing from the next selection.
  const flags = at(app, EFFECTS + 1, 1);
  const { companion } = rig;
  let reads = 0;
  const secret = { size: 6, arrayBuffer: async () => { reads += 1; return new TextEncoder().encode("secret").buffer; } };
  const settle = async () => { for (let i = 0; i < 5; i++) await new Promise((resolve) => setImmediate(resolve)); };
  const pickFor = (bits) => {
    flags[0] = bits;
    pickDuring(() => fireTrusted(windowFake, "keydown", { key: "a" }));
    return lastPicker(el);
  };
  const cancelledPick = async (bits) => {
    app.log.length = companion.log.length = reads = 0;
    const input = pickFor(bits);
    expire();
    await until(() => doneCount(app) === 1);
    assert.deepEqual([app.last.outcome, input.connected], [EffectOutcome.cancelled, false]);
    app.log.length = 0;
    return input;
  };
  const assertDropped = async (input, message) => {
    chooseFile(input, secret);
    await settle();
    assert.deepEqual([reads, companion.log, app.log], [0, [], []], message);
    assert(!text(at(app, 0, 65536)).includes("secret"), message);
  };
  for (const bits of [host.EFFECT_TO_COMPANION, 0]) {
    await assertDropped(await cancelledPick(bits), "a late file is dropped");

    const ignored = await cancelledPick(bits);
    chooseFile(el, new Blob(["ordinary"]));
    await until(() => app.log.length === 1);
    assert.deepEqual(app.log, [["field", 2, "ordinary"]], "the next ordinary file reaches the field");
    app.log.length = 0;

    const next = pickFor(0);
    await assertDropped(ignored, "a later pick does not claim a late file");
    fire(ignored, "cancel");
    await settle();
    assert.deepEqual(app.log, [], "a late cancel does not end a later pick");
    chooseFile(next, new Blob(["chosen"]));
    await until(() => doneCount(app) === 1);
    assert.deepEqual([app.last.outcome, text(app.last.bytes)], [ok, "chosen"], "a later app pick gets its own file");

    await cancelledPick(bits);
    chooseFile(pickFor(host.EFFECT_TO_COMPANION), secret);
    await until(() => doneCount(app) === 1);
    assert.deepEqual([app.last.outcome, app.last.bytes.length], [ok, 0]);
    assert.deepEqual(companion.log, [["receive", EffectOp.open_file_picker, 2, "secret"]]);
  }
  // A newer pick cancels a pending one just as the timer does.
  app.log.length = companion.log.length = reads = 0;
  const replaced = pickFor(host.EFFECT_TO_COMPANION);
  const newer = pickFor(0);
  await until(() => doneCount(app) === 1);
  assert.equal(app.last.outcome, EffectOutcome.cancelled);
  app.log.length = 0;
  await assertDropped(replaced, "a replaced companion pick keeps its file from the app");
  chooseFile(newer, new Blob(["chosen"]));
  await until(() => doneCount(app) === 1);
  assert.deepEqual([app.last.outcome, text(app.last.bytes)], [ok, "chosen"]);

  pickFor(0);
  page.dispose();
  assert.equal(timers.size, 0, "dispose releases the pick's timer");
  globalThis.setTimeout = realSetTimeout;
  globalThis.clearTimeout = realClearTimeout;
}
{
  // A slow read of an older file never replaces a newer choice in the same slot.
  const rig = makeHost();
  const { app, companion, page, slots, errors } = rig;
  const slowFile = () => {
    const file = { size: 3, buffer: new TextEncoder().encode("old").buffer };
    file.arrayBuffer = () => new Promise((resolve, reject) => Object.assign(file, { finish: () => resolve(file.buffer), fail: reject }));
    return file;
  };
  const choose = (slot, file) => {
    slots[slot].files = [file];
    fire(slots[slot], "change");
  };
  for (const [slot, log, entry] of [[2, app.log, ["field", 2]], [4, companion.log, ["receive", EffectOp.none, 4]]]) {
    log.length = 0;
    const older = slowFile();
    choose(slot, older);
    choose(slot, new Blob(["new"]));
    await until(() => log.length === 1);
    older.finish();
    await until(() => isZero(new Uint8Array(older.buffer)));
    assert.deepEqual(log, [[...entry, "new"]], "only the newest file is announced");

    log.length = 0;
    const failing = slowFile();
    choose(slot, failing);
    choose(slot, new Blob(["new"]));
    await until(() => log.length === 1);
    failing.fail(new Error("superseded"));
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual([log, errors], [[[...entry, "new"]], []], "an older file's error is not reported");
    const newest = slowFile();
    choose(slot, newest);
    newest.fail(new Error("newest"));
    await until(() => errors.length === 1);
    assert.equal(errors.pop().message, "newest");
  }
  // Slots are independent.
  app.log.length = 0;
  companion.log.length = 0;
  const other = slowFile();
  choose(2, other);
  choose(4, new Blob(["key"]));
  await until(() => companion.log.length === 1);
  other.finish();
  await until(() => app.log.length === 1);
  assert.deepEqual(app.log, [["field", 2, "old"]]);
  assert.deepEqual(errors, []);
  const unread = [slowFile(), slowFile()];
  choose(2, unread[0]);
  choose(4, unread[1]);
  page.dispose();
  for (const file of unread) file.fail(new Error("disposed"));
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(errors, [], "a disposed host reports no read error");
}
{
  const rig = makeHost({ companionExtra: { burin_companion_receive: undefined } });
  const last = await effects(rig, { op: EffectOp.random_bytes, value: 8, flags: host.EFFECT_TO_COMPANION });
  assert.deepEqual([last.outcome, last.value, last.bytes.length], [EffectOutcome.rejected, 0, 0]);
  rig.page.dispose();
}
{
  const rig = makeHost({ companion: false });
  assert.equal((await effects(rig, { op: EffectOp.companion_call, target: "burin_companion_call_upper" })).outcome, EffectOutcome.rejected);
  assert.equal((await effects(rig, { op: EffectOp.random_bytes, value: 8, flags: host.EFFECT_TO_COMPANION })).outcome, EffectOutcome.rejected);
  rig.page.lock();
  rig.page.dispose();
}

// --- Frames and boot ---------------------------------------------------------------------------

{
  const steps = [];
  const rig = makeHost({ app: {
    burin_wasm_etch_island_step: (w, h, dt) => { steps.push([w, h, dt]); return 2; },
    burin_wasm_etch_island_instances_ptr: () => 0,
    burin_app_resize: (...args) => steps.push(args),
  } });
  windowFake.devicePixelRatio = 2;
  globalThis.devicePixelRatio = 2;
  rig.page.start();
  assert.deepEqual([rig.canvas.width, rig.canvas.height], [1600, 1200]);
  frames.shift()(100);
  frames.shift()(116);
  frames.shift()(9999);
  assert.deepEqual(steps, [[800, 600, 2], [800, 600, 0n], [800, 600, 16000000n], [800, 600, 250000000n]]);
  rig.app.burin_wasm_etch_island_step = () => { throw new WebAssembly.RuntimeError("unreachable"); };
  frames.shift()(10015);
  assert.equal(rig.page.disposed, true, "a trap stops the page");
  assert.deepEqual([frames.length, observers, rig.errors.length], [0, 0, 1]);

  const refusing = makeHost({ app: { burin_wasm_init: () => -1 } });
  assert.throws(() => refusing.page.start(), /refused to start/);
  assert.equal(refusing.page.disposed, true);
  const app = fakeModule();
  assert.throws(() => new BurinAppHost({ app, companion: { memory: app.memory } }), /own memory/);
}
{
  // (module (memory (export "memory") 1))
  const wasm = Uint8Array.from([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, 5, 3, 1, 0, 1, 7, 10, 1, 6, ...new TextEncoder().encode("memory"), 2, 0]);
  const parts = { "[data-burin-canvas]": new FakeElement(), "[data-burin-mirror]": new FakeElement(), "[data-burin-fields]": new FakeElement() };
  globalThis.document = { querySelector: (selector) => parts[selector] ?? null };
  respond = () => new Response(wasm);
  requests.length = 0;
  const script = new FakeElement({ "data-burin-app-wasm": "/app.wasm", "data-burin-companion-wasm": "/vault.wasm" });
  const config = host.readBootConfig(script);
  assert.deepEqual(config, { appWasmUrl: "/app.wasm", companionWasmUrl: "/vault.wasm", domHostUrl: null });
  const page = await host.bootBurinApp(config);
  assert.deepEqual(requests.map(({ url, mode }) => [url, mode]), [["https://app.example/app.wasm", "same-origin"], ["https://app.example/vault.wasm", "same-origin"]]);
  assert.notEqual(page.app.memory.buffer, page.companion.memory.buffer);
  page.dispose();
  for (const bad of ["https://other.example/a", "javascript:1", null]) {
    await assert.rejects(host.bootBurinApp({ ...config, appWasmUrl: bad }), TypeError);
    if (bad) await assert.rejects(host.bootBurinApp({ ...config, companionWasmUrl: bad }), TypeError);
    if (bad) await assert.rejects(host.bootBurinApp({ ...config, domHostUrl: bad }), TypeError);
  }
  respond = () => new Response("", { status: 404 });
  await assert.rejects(host.bootBurinApp(config), /404/);
}

// --- HTML apps ---------------------------------------------------------------------------------

/**
 * Node holds the abort handlers of a target weakly and keeps only the newest alive, so a garbage
 * collection can leave listeners behind that a browser would remove. This holds them all.
 */
function addEventListener(type, run, { signal, ...options } = {}) {
  EventTarget.prototype.addEventListener.call(this, type, run, options);
  signal?.addEventListener("abort", () => this.removeEventListener(type, run, options), { once: true });
}

/** Implements the parts of the DOM that burin_dom_effects.mjs uses. */
class FakeNode extends FakeElement {
  constructor(localName, attributes = {}, parent = null) {
    super(attributes, attributes.type ?? "");
    Object.assign(this, { localName, parent, open: false, isConnected: true, html: null, value: attributes.value ?? "" });
    if (localName === "section" || localName === "dialog") this.value = this.disabled = undefined;
  }
  addEventListener(...args) { addEventListener.apply(this, args); }
  // Like the native ones, these never look up a method on the element itself.
  matches(selector) {
    if (selector === ":disabled") return this.disabled === true;
    return selector.split(",").some((part) => {
      const [, name, attribute] = part.match(/^(\w+)\[([\w-]+)\]$/);
      return this.localName === name && attribute in this.attributes;
    });
  }
  closest(selector) {
    for (let el = this; el; el = el.parent) if (FakeNode.prototype.matches.call(el, selector)) return el;
    return null;
  }
  get content() { return { parsed: this.innerHTML }; }
  replaceChildren({ parsed }) { this.html = parsed; this.onReplace?.(); }
  showModal() {
    if (this.beforeOpen?.() === false) return;
    this.open = true;
    this.shown = (this.shown ?? 0) + 1;
    this.onFocusStep?.();
  }
  close() { this.open = false; }
}
const nodes = {
  region: new FakeNode("section", { "data-burin-region": "" }),
  plain: new FakeNode("section"),
  ask: new FakeNode("dialog"),
  inner: new FakeNode("dialog"),
  approve: new FakeNode("button", { "data-burin-action": "approve", value: "42" }),
  form: new FakeNode("form", { "data-burin-action": "save" }),
  name: new FakeNode("input", { "data-burin-action": "name", type: "text" }),
  keep: new FakeNode("input", { "data-burin-action": "keep", type: "checkbox" }),
  upload: new FakeNode("input", { "data-burin-action": "upload", type: "file" }),
};
const label = new FakeNode("span", {}, nodes.approve);
const page = Object.assign(new EventTarget(), {
  addEventListener,
  getElementById: (id) => (Object.hasOwn(nodes, id) ? nodes[id] : null),
  querySelector: (selector) => {
    if (selector === "!") throw new DOMException("Bad selector", "SyntaxError");
    return selector === "[data-first]" ? nodes.name : null;
  },
  createElement: (name) => new FakeNode(name),
});
globalThis.document = page;
globalThis.Element = globalThis.HTMLElement = FakeNode;
Object.assign(windowFake, { top: windowFake, self: windowFake, innerWidth: 640.4, innerHeight: 480 });
const domHost = await import("../hosts/web/burin_dom_effects.mjs");
windowFake.top = new EventTarget();
const framedHost = await import("../hosts/web/burin_dom_effects.mjs?framed");
windowFake.top = windowFake;
const { DomEvent } = domHost;
assert.deepEqual({ ...DomEvent }, zigEnum("DomEvent"));

/** Dispatches on the document as if the event had come up from `target`. */
const send = (target, type, props = {}) => {
  const ev = new Event(type, { cancelable: true });
  for (const [key, value] of Object.entries({ target, ...props })) Object.defineProperty(ev, key, { value });
  page.dispatchEvent(ev);
  return ev;
};
/** Only the platform makes trusted events, so this turns a real `abort` event into a click. */
const sendTrusted = (target, type = "click") => {
  const source = new AbortController();
  let ev;
  source.signal.addEventListener("abort", (real) => { ev = real; });
  source.abort();
  for (const [key, value] of Object.entries({ type, target })) Object.defineProperty(ev, key, { value });
  assert.equal(ev.isTrusted, true);
  for (const run of getEventListeners(page, type)) run(ev);
};

function makeDomHost({ module = domHost, app: extra = {}, ...options } = {}) {
  const app = fakeModule();
  Object.assign(app, {
    queue: 0,
    next: [],
    burin_app_input_ptr: () => INPUT,
    burin_app_input_cap: () => INPUT_CAP,
    burin_app_effects_ptr: () => EFFECTS,
    burin_app_effects_count: () => app.queue,
    burin_app_effects_ack: (count) => { app.queue -= count; },
    burin_app_effect_done: (id, outcome, value, len) => {
      app.last = { id, outcome, value, bytes: at(app, INPUT, len).slice() };
      app.log.push(["done", id, outcome, value, len]);
      queueCommands(app, app.next.splice(0));
    },
    burin_app_dom_event: (kind, trusted, action, value) => {
      const bytes = at(app, INPUT, action + value);
      app.log.push(["event", kind, trusted, text(bytes.slice(0, action)), text(bytes.slice(action))]);
      queueCommands(app, app.next.splice(0));
      return app.handled ?? 0;
    },
  }, extra);
  const errors = [];
  const instance = new module.BurinDomEffectsHost({ app, onError: (error) => errors.push(error), ...options });
  return { app, errors, host: instance };
}
/** Runs commands from inside a click, as an app would. */
async function domEffects({ app }, ...commands) {
  const expected = doneCount(app) + commands.filter(({ pending }) => !pending).length;
  app.next = commands;
  send(nodes.approve, "click");
  assert.equal(app.queue, 0, "effects are drained inside the event");
  await until(() => doneCount(app) >= expected);
  return app.last;
}

{
  const globals = Reflect.ownKeys(globalThis).length + Reflect.ownKeys(windowFake).length;
  const rig = makeDomHost({ app: { burin_wasm_init: (...size) => {
    rig.app.log.push(["init", ...size]);
    queueCommands(rig.app, [{ op: EffectOp.patch_region, target: "region", body: "<p>first</p>" }]);
    return 0;
  } } });
  const { app } = rig;
  rig.host.start();
  assert.equal(nodes.region.html, "<p>first</p>", "effects of the start run at once");
  await until(() => doneCount(app) === 1);
  assert.deepEqual(app.log, [["init", 640, 480], ["done", 1, ok, 0, 0]]);
  assert.equal(Reflect.ownKeys(globalThis).length + Reflect.ownKeys(windowFake).length, globals);
  assert.deepEqual([Reflect.ownKeys(rig.host), Reflect.ownKeys(domHost.BurinDomEffectsHost.prototype)],
    [[], ["constructor", "disposed", "start", "dispose"]], "the host does not expose the module");

  // Events and consent.
  const events = (run) => { app.log.length = 0; run(); return app.log.slice(); };
  assert.deepEqual(events(() => send(nodes.approve, "click")), [["event", DomEvent.click, 0, "approve", "42"]], "a synthetic click is not consent");
  assert.deepEqual(events(() => sendTrusted(label)), [["event", DomEvent.click, 1, "approve", "42"]], "a click inside the button counts");
  assert.deepEqual(events(() => send(nodes.approve, "click")), [["event", DomEvent.click, 0, "approve", "42"]], "trust ends with its event");
  const [onClick] = getEventListeners(page, "click");
  const preventDefault = () => {};
  for (const forged of [
    { isTrusted: true, target: nodes.approve, preventDefault },
    Object.create(new Event("click"), { target: { value: nodes.approve }, isTrusted: { value: true } }),
    Object.defineProperties(new Event("click"), { target: { value: nodes.approve }, isTrusted: { value: true } }),
  ]) assert.equal(events(() => onClick(forged))[0][2], 0, "a forged event is not consent");
  assert.deepEqual(events(() => { for (const el of [nodes.form, nodes.name, nodes.region, null]) sendTrusted(el); }), [], "only buttons and links take clicks");
  nodes.approve.disabled = true;
  assert.deepEqual(events(() => sendTrusted(label)), []);
  nodes.approve.disabled = false;
  nodes.name.value = "Zoë";
  assert.deepEqual(events(() => {
    sendTrusted(nodes.form, "submit");
    sendTrusted(nodes.name, "change");
    sendTrusted(nodes.name, "input");
  }), [["event", DomEvent.submit, 0, "save", ""], ["event", DomEvent.change, 0, "name", "Zoë"], ["event", DomEvent.input, 0, "name", "Zoë"]],
  "only a click can be consent");
  assert(isZero(at(app, INPUT, INPUT_CAP)));
  nodes.keep.checked = true;
  assert.deepEqual(events(() => { send(nodes.keep, "change"); send(nodes.upload, "change"); }), [["event", DomEvent.change, 0, "keep", "\u0001"]]);
  assert.deepEqual(events(() => assert.equal(send(nodes.form, "submit", { submitter: { value: "draft" } }).defaultPrevented, true)),
    [["event", DomEvent.submit, 0, "save", "draft"]]);
  assert.equal(send(nodes.plain, "submit").defaultPrevented, true, "no form submits natively");
  assert.equal(send(nodes.approve, "click").defaultPrevented, false);
  app.handled = 1;
  assert.equal(send(nodes.approve, "click").defaultPrevented, true);
  app.handled = 0;
  nodes.name.value = "x".repeat(INPUT_CAP);
  assert.deepEqual(events(() => send(nodes.name, "input")), [], "text that does not fit is not delivered in part");
  assert(isZero(at(app, INPUT, INPUT_CAP)));
  assert.match(String(rig.errors.splice(0)), /exceeds the input buffer/);

  // DOM effects.
  for (const [command, outcome, check] of [
    [{ op: EffectOp.patch_region, target: "region", body: "<b>é</b>" }, ok, () => nodes.region.html === "<b>é</b>"],
    [{ op: EffectOp.patch_region, target: "plain", body: "x" }, EffectOutcome.rejected, () => nodes.plain.html === null],
    [{ op: EffectOp.patch_region, target: "ask", body: "x" }, EffectOutcome.rejected, () => nodes.ask.html === null],
    [{ op: EffectOp.patch_region, target: "region", body: new Uint8Array([0xff]) }, EffectOutcome.rejected, () => nodes.region.html === "<b>é</b>"],
    [{ op: EffectOp.focus, target: "name" }, ok, () => nodes.name.focused === 1],
    [{ op: EffectOp.focus, target: "[data-first]" }, ok, () => nodes.name.focused === 2],
    [{ op: EffectOp.focus, target: "!" }, EffectOutcome.rejected],
    [{ op: EffectOp.set_value, target: "name", body: "Ada" }, ok, () => nodes.name.value === "Ada"],
    [{ op: EffectOp.set_value, target: "keep", body: new Uint8Array([0]) }, ok, () => nodes.keep.checked === false],
    [{ op: EffectOp.set_value, target: "keep", body: new Uint8Array([1]) }, ok, () => nodes.keep.checked === true],
    ...[[], [2], [0x31], [0, 0], [1, 0]].map((body) =>
      [{ op: EffectOp.set_value, target: "keep", body: new Uint8Array(body) }, EffectOutcome.rejected, () => nodes.keep.checked === true]),
    [{ op: EffectOp.set_value, target: "region", body: "x" }, EffectOutcome.rejected],
    [{ op: EffectOp.set_value, target: "upload", body: "x" }, EffectOutcome.rejected],
    [{ op: EffectOp.set_disabled, target: "name", value: 1 }, ok, () => nodes.name.disabled],
    [{ op: EffectOp.set_disabled, target: "name", value: 2 }, EffectOutcome.rejected, () => nodes.name.disabled],
    [{ op: EffectOp.set_disabled, target: "name", value: 0 }, ok, () => !nodes.name.disabled],
    [{ op: EffectOp.set_disabled, target: "region", value: 1 }, EffectOutcome.rejected],
    [{ op: EffectOp.open_dialog, target: "region", body: "x" }, EffectOutcome.rejected],
    [{ op: EffectOp.close_dialog, target: "region" }, EffectOutcome.rejected],
    ...[9, 10, 11, 12, 13, 14].map((op) => [{ op, target: "missing" }, EffectOutcome.rejected]),
    ...[0, 5, 7, 8, 15, 255].map((op) => [{ op, target: "region" }, EffectOutcome.rejected]),
    [{ op: EffectOp.random_bytes, value: 8, flags: host.EFFECT_TO_COMPANION }, EffectOutcome.rejected],
  ]) {
    const last = await domEffects(rig, command);
    assert.equal(last.outcome, outcome, JSON.stringify(command));
    if (check) assert(check(), JSON.stringify(command));
  }

  // Dialogs. The command stays pending until the dialog closes.
  const { ask } = nodes;
  const open = (id, body = "<p>Allow?</p>") => domEffects(rig, { op: EffectOp.open_dialog, target: "ask", id, body, pending: true });
  await open(50);
  assert.deepEqual([ask.open, ask.shown, ask.html], [true, 1, "<p>Allow?</p>"]);
  app.log.length = 0;
  await domEffects(rig, { op: EffectOp.close_dialog, target: "ask", id: 51, value: 50 }, { op: EffectOp.focus, target: "name", id: 52 });
  await until(() => doneCount(app) === 3);
  assert.deepEqual(app.log.filter(([kind, id]) => kind === "done" && id === 50), [["done", 50, ok, 0, 0]]);
  assert.equal(ask.open, false);
  for (const [why, dismiss] of [
    ["cancel", () => fire(ask, "cancel")],
    ["close without cancel", () => { ask.close(); fire(ask, "close"); }],
    ["removal", () => { ask.isConnected = false; app.next = [{ op: EffectOp.patch_region, target: "region", id: 61 }]; send(nodes.approve, "click"); }],
  ]) {
    await open(60);
    app.log.length = 0;
    fire(ask, "close");
    ask.dispatchEvent(Object.defineProperty(new Event("cancel"), "target", { value: nodes.upload }));
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual([ask.open, app.log], [true, []], "a late close and a file field's cancel dismiss nothing");
    dismiss();
    await until(() => app.log.some(([kind, id]) => kind === "done" && id === 60));
    assert.deepEqual(app.log.find(([, id]) => id === 60), ["done", 60, EffectOutcome.cancelled, 0, 0], why);
    assert.equal(ask.open, false, why);
    assert.equal(getEventListeners(ask, "cancel").length + getEventListeners(ask, "close").length, 0, why);
    ask.isConnected = true;
  }
  await open(70);
  app.log.length = 0;
  await open(71, "<p>Other?</p>");
  await until(() => doneCount(app) === 1);
  assert.deepEqual([app.last.id, app.last.outcome, ask.open, ask.html], [70, EffectOutcome.cancelled, true, "<p>Other?</p>"], "new contents need a new answer");
  assert.equal((await domEffects(rig, { op: EffectOp.close_dialog, target: "ask", id: 72, value: 70 })).outcome, EffectOutcome.rejected);
  assert.equal(ask.open, true, "an answer to an earlier opening does not settle this one");
  ask.close();
  app.log.length = 0;
  await domEffects(rig, { op: EffectOp.close_dialog, target: "ask", id: 73, value: 71 });
  await until(() => doneCount(app) === 2);
  fire(ask, "close");
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(app.log.filter(([kind]) => kind === "done").map(([, id, outcome]) => [id, outcome]).sort(),
    [[71, EffectOutcome.cancelled], [73, EffectOutcome.rejected]], "a dismissal wins over a later close_dialog");
  assert.equal((await domEffects(rig, { op: EffectOp.close_dialog, target: "ask", value: 71 })).outcome, EffectOutcome.rejected);

  // New contents of a dialog can remove another open one.
  const { inner } = nodes;
  await open(74);
  await domEffects(rig, { op: EffectOp.open_dialog, target: "inner", id: 75, pending: true });
  ask.onReplace = () => { inner.isConnected = false; };
  app.log.length = 0;
  await open(76);
  await until(() => doneCount(app) === 2);
  assert.deepEqual(app.log.filter(([kind]) => kind === "done").map(([, id, outcome]) => [id, outcome]).sort(),
    [[74, EffectOutcome.cancelled], [75, EffectOutcome.cancelled]], "both earlier openings end once");
  assert.deepEqual([ask.open, inner.open], [true, false]);
  ask.onReplace = undefined;
  inner.isConnected = true;
  assert.equal((await domEffects(rig, { op: EffectOp.close_dialog, target: "ask", id: 77, value: 76 })).id, 77);
  await until(() => app.log.some(([, id]) => id === 76));

  // A dialog that never opened, or whose opening throws, does not stay pending.
  for (const [beforeOpen, outcome] of [
    [() => false, EffectOutcome.cancelled],
    [() => { throw new DOMException("Not connected", "InvalidStateError"); }, EffectOutcome.failed],
  ]) {
    ask.beforeOpen = beforeOpen;
    assert.equal((await domEffects(rig, { op: EffectOp.open_dialog, target: "ask" })).outcome, outcome);
    assert.equal(getEventListeners(ask, "cancel").length + getEventListeners(ask, "close").length, 0);
  }
  ask.beforeOpen = undefined;
  ask.open = true;
  assert.equal((await domEffects(rig, { op: EffectOp.open_dialog, target: "ask" })).outcome, EffectOutcome.rejected);
  ask.open = false;

  // An event raised by an effect queues its commands behind the ones already waiting.
  const order = [];
  nodes.region.onReplace = () => {
    order.push(nodes.region.html);
    if (order.length > 1) return;
    app.next = [{ op: EffectOp.patch_region, target: "region", id: 3, body: "c" }];
    send(nodes.name, "change");
  };
  await domEffects(rig, { op: EffectOp.patch_region, target: "region", id: 1, body: "a" }, { op: EffectOp.patch_region, target: "region", id: 2, body: "b" });
  assert.deepEqual(order, ["a", "b", "c"]);
  nodes.region.onReplace = undefined;
  await until(() => app.last.id === 3);

  // Stateless effects. A completion may queue the next effect.
  assert.deepEqual((await domEffects(rig, { op: EffectOp.random_bytes, value: 16 })).bytes.length, 16);
  app.log.length = 0;
  respond = () => { app.next = [{ op: EffectOp.sha256_digest, id: 81, body: "abc" }]; return new Response("page", { status: 201 }); };
  await domEffects(rig, { op: EffectOp.http_fetch, id: 80, target: "/api" });
  await until(() => doneCount(app) === 2);
  assert.deepEqual(app.log.slice(1), [["done", 80, ok, 201, 4], ["done", 81, ok, 32, 32]]);
  assert.deepEqual(Buffer.from(app.last.bytes), createHash("sha256").update("abc").digest());
  assert(isZero(at(app, INPUT, INPUT_CAP)));
  let copied = null;
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard: { writeText: async (value) => { copied = value; } } } });
  assert.equal((await domEffects(rig, { op: EffectOp.clipboard_write, body: "copy" })).outcome, ok);
  assert.equal(copied, "copy");
  const released = [];
  URL.createObjectURL = () => "blob:2";
  URL.revokeObjectURL = (url) => released.push(url);
  assert.equal((await domEffects(rig, { op: EffectOp.file_download, target: "a.txt", body: "x" })).outcome, ok);

  await open(90);
  app.log.length = 0;
  rig.host.dispose();
  assert.deepEqual([ask.open, released, rig.host.disposed], [false, ["blob:2"], true]);
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(app.log, [], "a disposed host calls nothing");
  assert.equal(send(nodes.form, "submit").defaultPrevented, true, "forms stay blocked after dispose");
  domHost.allowNativeSubmit();
  for (const type of Object.keys(DomEvent)) assert.equal(getEventListeners(page, type).length, 0, type);
}
for (const hook of ["onReplace", "beforeOpen", "onFocusStep"]) {
  // Page code that runs inside an opening can dispose the host.
  const { ask } = nodes;
  const rig = makeDomHost();
  rig.host.start();
  ask[hook] = () => rig.host.dispose();
  const { shown } = ask;
  rig.app.next = [{ op: EffectOp.open_dialog, target: "ask" }];
  send(nodes.approve, "click");
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual([rig.host.disposed, ask.open, doneCount(rig.app), rig.errors], [true, false, 0, []], hook);
  assert.equal(getEventListeners(ask, "cancel").length + getEventListeners(ask, "close").length, 0, hook);
  if (hook === "onReplace") assert.equal(ask.shown, shown, "a disposed host shows nothing");
  ask[hook] = undefined;
}
{
  // Controls can have the names of the methods that the host calls on their form.
  const rig = makeDomHost();
  const clobbered = new FakeNode("form", { "data-burin-action": "save" });
  for (const name of ["hasAttribute", "getAttribute", "matches", "closest", "focus"]) clobbered[name] = nodes.name;
  nodes.clobbered = clobbered;
  rig.host.start();
  send(clobbered, "submit");
  send(clobbered, "click");
  send(page, "change");
  assert.deepEqual([rig.app.log, rig.errors, rig.host.disposed], [[["event", DomEvent.submit, 0, "save", ""]], [], false]);
  assert.equal((await domEffects(rig, { op: EffectOp.focus, target: "clobbered" })).outcome, ok);
  assert.equal(clobbered.focused, 1);
  delete nodes.clobbered;
  rig.host.dispose();
}
{
  // Inside a frame the same click still arrives, but never as consent.
  const { app, host: framed } = makeDomHost({ module: framedHost });
  framed.start();
  sendTrusted(nodes.approve);
  assert.deepEqual(app.log, [["event", DomEvent.click, 0, "approve", "42"]]);
  framed.dispose();
}
{
  // A timeout ends a request, whether it is waiting for the response or for the rest of the body.
  const rig = makeDomHost({ fetchTimeoutMs: 20 });
  rig.host.start();
  for (const answer of [
    (_, { signal }) => new Promise((_resolve, fail) => signal.addEventListener("abort", () => fail(signal.reason))),
    (_, { signal }) => new Response(new ReadableStream({ start: (stream) => signal.addEventListener("abort", () => stream.error(signal.reason)) })),
  ]) {
    respond = answer;
    assert.equal((await domEffects(rig, { op: EffectOp.http_fetch, target: "/slow" })).outcome, EffectOutcome.failed);
    assert.equal(requests.at(-1).signal.reason.name, "TimeoutError");
  }
  rig.host.dispose();
  for (const fetchTimeoutMs of [-1, 0.5, NaN, 0x80000000]) assert.throws(() => makeDomHost({ fetchTimeoutMs }), RangeError);
}
{
  const rig = makeDomHost({ app: { burin_app_dom_event: () => { throw new WebAssembly.RuntimeError("unreachable"); } } });
  rig.host.start();
  sendTrusted(nodes.approve);
  assert.deepEqual([rig.host.disposed, rig.errors.length], [true, 1], "a trap stops the host");
  assert.equal(send(nodes.form, "submit").defaultPrevented, true, "a dead page still submits no form");
  const refusing = makeDomHost({ app: { burin_wasm_init: () => -1 } });
  assert.throws(() => refusing.host.start(), /refused to start/);
  assert.equal(refusing.host.disposed, true);
  assert.equal(send(nodes.form, "submit").defaultPrevented, true);
  for (const module of [domHost, framedHost]) module.allowNativeSubmit();
  assert.equal(send(nodes.form, "submit").defaultPrevented, false, "one call releases what every dead host left");
}
{
  const wasm = Uint8Array.from([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, 5, 3, 1, 0, 1, 7, 10, 1, 6, ...new TextEncoder().encode("memory"), 2, 0]);
  respond = () => new Response(wasm);
  requests.length = 0;
  const config = domHost.readDomBootConfig(new FakeElement({ "data-burin-dom-wasm": "/app.wasm", "data-burin-fetch-timeout-ms": "5000" }));
  assert.deepEqual(config, { wasmUrl: "/app.wasm", fetchTimeoutMs: 5000 });
  assert.equal(domHost.readDomBootConfig(new FakeElement({ "data-burin-dom-wasm": "/app.wasm" })).fetchTimeoutMs, 0);
  const booted = await domHost.bootBurinDomEffects(config);
  assert.deepEqual([requests[0].url, requests[0].mode, Reflect.ownKeys(booted)], ["https://app.example/app.wasm", "same-origin", []]);
  domHost.allowNativeSubmit();
  assert.equal(send(nodes.plain, "submit").defaultPrevented, true, "a running host still blocks forms");
  booted.dispose();
  await assert.rejects(domHost.bootBurinDomEffects({ wasmUrl: "https://other.example/a" }), TypeError);

  // Forms are blocked while the module loads and after it fails to.
  domHost.allowNativeSubmit();
  let answer;
  respond = () => new Promise((resolve) => { answer = resolve; });
  const loading = domHost.bootBurinDomEffects(config);
  assert.equal(send(nodes.plain, "submit").defaultPrevented, true, "blocked while loading");
  answer(new Response("", { status: 503 }));
  await assert.rejects(loading, /503/);
  assert.equal(send(nodes.plain, "submit").defaultPrevented, true, "blocked after a failed boot");
  domHost.allowNativeSubmit();
  assert.equal(send(nodes.plain, "submit").defaultPrevented, false);

  // The timeout also covers the module, and a bad one is refused before any request.
  for (const slow of [
    (_, { signal }) => new Promise((_resolve, fail) => signal.addEventListener("abort", () => fail(signal.reason))),
    (_, { signal }) => new Response(new ReadableStream({ start: (stream) => signal.addEventListener("abort", () => stream.error(signal.reason)) })),
  ]) {
    respond = slow;
    let failure = null;
    domHost.bootBurinDomEffects({ ...config, fetchTimeoutMs: 20 }).catch((error) => { failure = error; });
    // The timer of a timeout does not keep Node running, and this does.
    await until(() => failure);
    assert.equal(failure.name, "TimeoutError");
  }
  requests.length = 0;
  await assert.rejects(domHost.bootBurinDomEffects({ ...config, fetchTimeoutMs: NaN }), RangeError);
  assert.equal(requests.length, 0);
  domHost.allowNativeSubmit();
}

globalThis.fetch = originalFetch;
console.log("web_app: PASS (layouts, URLs, overlays, secrets, locks, effects, boot and HTML apps)");
