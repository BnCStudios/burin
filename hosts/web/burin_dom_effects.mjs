// Browser runtime for Wasm apps made of ordinary HTML, without a canvas. README.md documents the
// exports and src/web_app.zig the records. Decisions stay in Wasm, and so does the escaping of every fragment.

import {
  EFFECT_TO_COMPANION, EffectError, EffectOp, EffectOutcome, MAX_TIMEOUT_MS, bufferOf, decodeText,
  instantiateWasm, outcomeOf, reject, releaseDownloads, resolveUrl, runEffect, takeCommands,
} from "./burin_effects.mjs";

export const DomEvent = Object.freeze({ click: 0, submit: 1, change: 2, input: 3 });

const encoder = new TextEncoder();
const { apply } = Reflect;

// Browsers define `isTrusted` on each event and Node defines it on the prototype. The native getter
// checks what it is called on, so a forged object cannot pass. Without a getter nothing is trusted.
const nativeIsTrustedGet = (Object.getOwnPropertyDescriptor(Event.prototype, "isTrusted")
  ?? Object.getOwnPropertyDescriptor(new Event("click"), "isTrusted"))?.get;

// A form exposes its controls by name, so `form.matches` can be an input called "matches".
const { closest, getAttribute, hasAttribute, matches } = Element.prototype;
const { focus: focusHtml } = HTMLElement.prototype;

function focusElement(el) {
  // SVG elements have a `focus` of their own.
  if (el instanceof HTMLElement) apply(focusHtml, el, []);
  else el.focus();
}

// A native submit would put the fields of an app's form into a URL. This one listener covers the
// time when no host is running, and adding it again has no effect.
const blockSubmit = (ev) => ev.preventDefault();
const holdForms = () => document.addEventListener("submit", blockSubmit, { capture: true });

/**
 * Lets the page's forms submit natively again after a failed boot, a trap or `dispose`. A running
 * host still prevents it.
 */
export function allowNativeSubmit() {
  document.removeEventListener("submit", blockSubmit, { capture: true });
}

function requireTimeout(ms) {
  if (!Number.isInteger(ms) || ms < 0 || ms > MAX_TIMEOUT_MS) throw new RangeError("Fetch timeout is out of range");
  return ms;
}

// A page inside a frame can be covered or moved under the pointer, so its clicks prove nothing.
const isFramed = window.top !== window.self;

function isConsentClick(ev) {
  if (isFramed || !nativeIsTrustedGet) return false;
  try {
    return apply(nativeIsTrustedGet, ev, []) === true;
  } catch {
    return false;
  }
}

const inputOf = (app) => bufferOf(app, "burin_app_input") ?? new Uint8Array(0);
const byId = (id) => document.getElementById(id) ?? reject("No such element");

function bySelector(selector) {
  try {
    return document.querySelector(selector);
  } catch {
    return null;
  }
}

function setFragment(el, html) {
  // A template parses into an inert document, and scripts parsed this way never run.
  const template = document.createElement("template");
  template.innerHTML = html;
  el.replaceChildren(template.content);
}

/** The element whose action an event carries. A click inside a form is not a click on the form. */
function actionElement(ev, kind) {
  const { target } = ev;
  if (!(target instanceof Element)) return null;
  if (kind === DomEvent.click) return apply(closest, target, ["button[data-burin-action],a[data-burin-action]"]);
  return apply(hasAttribute, target, ["data-burin-action"]) && target.type !== "file" ? target : null;
}

function valueOf(ev, el, kind) {
  if (kind === DomEvent.submit) return ev.submitter?.value ?? "";
  if (el.type === "checkbox") return el.checked ? "\u0001" : "\u0000";
  return typeof el.value === "string" ? el.value : "";
}

export class BurinDomEffectsHost {
  // Private, so no other script on the page can reach the module's exports through the host.
  #app;
  #onError;
  #timeoutMs;
  #abort = new AbortController();
  #downloads = new Map();
  #queue = [];
  #isRunning = false;
  #isDisposed = false;
  /** Open dialogs, each with the request id of its `open_dialog` command and the function that settles it. */
  #dialogs = new Map();

  constructor({ app, fetchTimeoutMs = 0, onError = (error) => console.error(error) }) {
    this.#timeoutMs = requireTimeout(fetchTimeoutMs);
    this.#app = app;
    this.#onError = onError;
  }

  get disposed() { return this.#isDisposed; }

  /** Throws after a complete `dispose` when the app module refuses to start. */
  start() {
    const { signal } = this.#abort;
    for (const [type, kind] of Object.entries(DomEvent)) {
      document.addEventListener(type, (ev) => {
        if (kind === DomEvent.submit) ev.preventDefault();
        this.#guard(() => this.#forward(ev, kind));
      }, { signal, capture: true });
    }
    try {
      if ((this.#app.burin_wasm_init?.(Math.round(window.innerWidth), Math.round(window.innerHeight)) ?? 0) !== 0) {
        throw new Error("The app module refused to start");
      }
      this.#pump();
    } catch (error) {
      this.dispose();
      throw error;
    }
  }

  /** The page's forms stay blocked until `allowNativeSubmit`. */
  dispose() {
    if (this.#isDisposed) return;
    this.#isDisposed = true;
    holdForms();
    this.#abort.abort();
    this.#queue.length = 0;
    for (const el of [...this.#dialogs.keys()]) this.#settleDialog(el, EffectOutcome.cancelled);
    releaseDownloads(this.#downloads);
    this.#app = null;
  }

  // A trap leaves the app's state unknown, so the host stops and does not call the app again.
  #guard(run) {
    if (this.#isDisposed) return;
    try {
      run();
    } catch (error) {
      this.dispose();
      this.#onError(error);
    }
  }

  #forward(ev, kind) {
    const el = actionElement(ev, kind);
    if (!el || apply(matches, el, [":disabled"])) return;
    const app = this.#app;
    const trusted = kind === DomEvent.click && isConsentClick(ev) ? 1 : 0;
    const action = apply(getAttribute, el, ["data-burin-action"]);
    const value = valueOf(ev, el, kind);
    const buffer = inputOf(app);
    const head = encoder.encodeInto(action, buffer);
    const tail = encoder.encodeInto(value, buffer.subarray(head.written));
    try {
      if (head.read !== action.length || tail.read !== value.length) {
        this.#onError(new RangeError("Event text exceeds the input buffer"));
        return;
      }
      if (app.burin_app_dom_event?.(kind, trusted, head.written, tail.written)) ev.preventDefault();
    } finally {
      inputOf(app).fill(0, 0, head.written + tail.written);
    }
    this.#pump();
  }

  // An effect can raise an event that queues more effects. Those wait for the ones before them.
  #pump() {
    this.#queue.push(...takeCommands(this.#app));
    if (this.#isRunning) return;
    this.#isRunning = true;
    try {
      while (this.#queue.length > 0) this.#perform(this.#queue.shift());
    } finally {
      this.#isRunning = false;
    }
  }

  // Runs up to its first `await` at once, so an effect can still use the gesture of its event.
  async #perform(command) {
    let outcome = EffectOutcome.ok;
    let result = {};
    try {
      if (command.error) throw command.error;
      if ((command.flags & EFFECT_TO_COMPANION) !== 0) reject("This host has no companion");
      result = (await this.#run(command)) ?? {};
    } catch (error) {
      outcome = outcomeOf(error);
    } finally {
      command.body.fill(0);
    }
    this.#guard(() => this.#complete(command, outcome, result));
    result.bytes?.fill(0);
  }

  #complete(command, outcome, { value = 0, bytes = null }) {
    const app = this.#app;
    let length = 0;
    if (outcome === EffectOutcome.ok && bytes) {
      const buffer = inputOf(app);
      if (bytes.length > buffer.length) outcome = EffectOutcome.too_large;
      else {
        buffer.set(bytes);
        length = bytes.length;
      }
    }
    try {
      app.burin_app_effect_done?.(command.requestId, outcome, outcome === EffectOutcome.ok ? value : 0, length);
    } finally {
      inputOf(app).fill(0, 0, length);
    }
    this.#pump();
  }

  #run(command) {
    switch (command.op) {
      case EffectOp.patch_region: return this.#patchRegion(command);
      case EffectOp.open_dialog: return this.#openDialog(command);
      case EffectOp.close_dialog: return this.#closeDialog(command);
      case EffectOp.focus: return focusElement(document.getElementById(command.target) ?? bySelector(command.target) ?? reject("No such element"));
      case EffectOp.set_value: return this.#setValue(command);
      case EffectOp.set_disabled: return this.#setDisabled(command);
      default: return runEffect(command, {
        capacity: () => inputOf(this.#app).length,
        signal: this.#abort.signal,
        timeoutMs: this.#timeoutMs,
        downloads: this.#downloads,
      });
    }
  }

  #patchRegion(command) {
    const el = byId(command.target);
    if (el.localName !== "section" || !el.hasAttribute("data-burin-region")) reject("Not a region");
    this.#replaceContents(el, decodeText(command.body, "Fragment"));
  }

  #replaceContents(el, html) {
    setFragment(el, html);
    // A dialog that leaves the page closes without an event.
    for (const dialog of [...this.#dialogs.keys()]) if (!dialog.isConnected) this.#settleDialog(dialog, EffectOutcome.cancelled);
  }

  #openDialog(command) {
    const el = byId(command.target);
    if (el.localName !== "dialog") reject("Not a dialog");
    const html = decodeText(command.body, "Fragment");
    // New contents need a new answer.
    this.#settleDialog(el, EffectOutcome.cancelled);
    if (el.open) reject("Something else opened this dialog");
    this.#replaceContents(el, html);
    // Page listeners run inside these calls and can dispose the host.
    if (this.#isDisposed) throw new EffectError(EffectOutcome.cancelled, "The host was disposed");
    return new Promise((resolve, fail) => {
      const listeners = new AbortController();
      const settle = (outcome) => {
        listeners.abort();
        if (outcome === EffectOutcome.ok) resolve();
        else fail(new EffectError(outcome, "The dialog was dismissed"));
      };
      this.#dialogs.set(el, { requestId: command.requestId, settle });
      const { signal } = listeners;
      // A file field inside the dialog raises its own `cancel`, which bubbles.
      el.addEventListener("cancel", (ev) => { if (ev.target === el) this.#settleDialog(el, EffectOutcome.cancelled); }, { signal });
      // Browsers may close without `cancel`. This event is late, so it can belong to an earlier opening.
      el.addEventListener("close", () => { if (!el.open) this.#settleDialog(el, EffectOutcome.cancelled); }, { signal });
      try {
        el.showModal();
      } catch (error) {
        fail(error);
        this.#settleDialog(el, EffectOutcome.cancelled);
        return;
      }
      // `beforetoggle` runs before the dialog opens, so a `dispose` in it finds nothing to close.
      if (this.#isDisposed && el.open) el.close();
      // A page listener can also cancel the opening or close the dialog, and then no event follows.
      if (!el.open) this.#settleDialog(el, EffectOutcome.cancelled);
    });
  }

  #closeDialog(command) {
    const el = byId(command.target);
    if (el.localName !== "dialog") reject("Not a dialog");
    const opening = this.#dialogs.get(el);
    if (opening?.requestId !== command.value) reject("Not the current opening of this dialog");
    // The browser closes a dialog before it sends `close`, so the user may already have dismissed it.
    if (!el.open) {
      this.#settleDialog(el, EffectOutcome.cancelled);
      reject("The dialog was already dismissed");
    }
    this.#settleDialog(el, EffectOutcome.ok);
  }

  #settleDialog(el, outcome) {
    const opening = this.#dialogs.get(el);
    if (!opening) return;
    this.#dialogs.delete(el);
    opening.settle(outcome);
    if (el.open) el.close();
  }

  #setValue(command) {
    const el = byId(command.target);
    if (typeof el.value !== "string" || el.type === "file") reject("This element takes no value");
    if (el.type === "checkbox") {
      if (command.body.length !== 1 || command.body[0] > 1) reject("Not a checkbox state");
      el.checked = command.body[0] === 1;
    } else el.value = decodeText(command.body, "Value");
  }

  #setDisabled(command) {
    const el = byId(command.target);
    if (typeof el.disabled !== "boolean" || command.value > 1) reject("Not a disabled state");
    el.disabled = command.value === 1;
  }
}

/**
 * Loads the app module and starts it. Only the returned host holds the module's exports. The page's
 * forms are blocked from the call on, and stay so after a failure until `allowNativeSubmit`.
 */
export async function bootBurinDomEffects({ wasmUrl, fetchTimeoutMs = 0, onError }) {
  holdForms();
  const app = await instantiateWasm(resolveUrl(wasmUrl, location.href), requireTimeout(fetchTimeoutMs));
  const host = new BurinDomEffectsHost({ app, fetchTimeoutMs, onError });
  host.start();
  return host;
}

export function readDomBootConfig(script) {
  return {
    wasmUrl: script.getAttribute("data-burin-dom-wasm"),
    fetchTimeoutMs: Number(script.getAttribute("data-burin-fetch-timeout-ms") ?? 0),
  };
}

if (typeof document !== "undefined") {
  const script = document.querySelector("script[type=module][data-burin-dom-wasm]");
  if (script) bootBurinDomEffects(readDomBootConfig(script)).catch((error) => console.error(error));
}
