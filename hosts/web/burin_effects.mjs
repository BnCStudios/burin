// Effect records and the browser effects that keep no state, shared by burin_app.mjs and
// burin_dom_effects.mjs. src/web_app.zig documents every record, flag and outcome.

export const EFFECT_COMMAND_SIZE = 48;
export const MAX_URL_LEN = 2048;
export const MAX_EFFECTS = 16;
export const MAX_RANDOM_BYTES = 65536;
export const MAX_TIMEOUT_MS = 0x7fffffff;

export const EFFECT_CROSS_ORIGIN = 1 << 0;
export const EFFECT_TO_COMPANION = 1 << 1;
export const EFFECT_WIPE_BODY = 1 << 2;
export const EFFECT_LOCK_ON_BLUR = 1 << 3;
export const EFFECT_NO_STORE = 1 << 4;
export const EFFECT_NO_REFERRER = 1 << 5;
export const EFFECT_MANUAL_REDIRECT = 1 << 6;
export const EFFECT_READ_ALLOW_ORIGIN = 1 << 7;

/** The status of an `ok` fetch that stopped at a redirect. No real response has it. */
export const HTTP_STATUS_REDIRECT_BLOCKED = 0;

export const EffectOp = Object.freeze({
  none: 0,
  http_fetch: 1,
  random_bytes: 2,
  sha256_digest: 3,
  file_download: 4,
  open_file_picker: 5,
  clipboard_write: 6,
  idle_timer_config: 7,
  companion_call: 8,
  patch_region: 9,
  open_dialog: 10,
  close_dialog: 11,
  focus: 12,
  set_value: 13,
  set_disabled: 14,
});
export const HttpMethod = Object.freeze({ get: 0, post: 1, put: 2, patch: 3, delete: 4, head: 5 });
export const EffectOutcome = Object.freeze({ ok: 0, rejected: 1, failed: 2, too_large: 3, cancelled: 4 });

const METHOD_NAMES = Object.keys(HttpMethod).map((name) => name.toUpperCase());
const MAX_META_LEN = 16384;
const MAX_HEADERS = 64;
const DOWNLOAD_URL_MS = 10000;

const encoder = new TextEncoder();
const strictDecoder = new TextDecoder("utf-8", { fatal: true });

export class EffectError extends Error {
  constructor(outcome, message) {
    super(message);
    this.outcome = outcome;
  }
}
export const reject = (message) => { throw new EffectError(EffectOutcome.rejected, message); };
export const tooLarge = (message) => { throw new EffectError(EffectOutcome.too_large, message); };
export const outcomeOf = (error) => (error instanceof EffectError ? error.outcome : EffectOutcome.failed);

/** Decodes a command body, and rejects the command when it is not UTF-8. */
export function decodeText(bytes, what) {
  try {
    return strictDecoder.decode(bytes);
  } catch {
    return reject(`${what} is not UTF-8`);
  }
}

/** Resolves an http(s) URL, on the origin of `base` unless `crossOrigin` is set. */
export function resolveUrl(raw, base, crossOrigin = false) {
  if (typeof raw !== "string" || raw.length === 0 || raw.length > MAX_URL_LEN || /[^!-~]|["'<>\\`]/.test(raw)) {
    throw new TypeError("Unsafe URL");
  }
  const url = new URL(raw, base);
  if ((url.protocol !== "https:" && url.protocol !== "http:") || url.username || url.password) throw new TypeError("Unsafe URL");
  if (!crossOrigin && url.origin !== new URL(base).origin) throw new TypeError("Cross-origin URL");
  return url.href;
}

// --- Wasm memory -------------------------------------------------------------------------------

/** A view of Wasm memory. Growth detaches it. */
export function requireBytes(wasm, ptr, len) {
  const size = wasm.memory.buffer.byteLength;
  if (len > size || ptr > size - len) throw new RangeError("Wasm range is outside its memory");
  return new Uint8Array(wasm.memory.buffer, ptr, len);
}

/** The fixed buffer behind `<name>_ptr` and `<name>_cap`, or null unless the module exports both. */
export function bufferOf(wasm, name) {
  const ptrFn = wasm[`${name}_ptr`];
  const capFn = wasm[`${name}_cap`];
  if (typeof ptrFn !== "function" || typeof capFn !== "function") return null;
  return requireBytes(wasm, ptrFn() >>> 0, capFn() >>> 0);
}

export function decodeEffectCommand(view, offset) {
  const slice = (at) => ({ ptr: view.getUint32(offset + at, true), len: view.getUint32(offset + at + 4, true) });
  return {
    op: view.getUint8(offset),
    flags: view.getUint8(offset + 1),
    method: view.getUint8(offset + 2),
    requestId: view.getUint32(offset + 4, true),
    slotIndex: view.getUint16(offset + 8, true),
    value: view.getUint32(offset + 12, true),
    target: slice(16),
    meta: slice(24),
    body: slice(32),
  };
}

// Undecodable text or a bad range rejects that command, never the whole queue.
function copyCommand(app, raw) {
  const command = { ...raw, target: "", meta: "", body: new Uint8Array(0), error: null };
  let source = null;
  try {
    const { target, meta, body } = raw;
    // The body comes first, so a command with bad text still has its body wiped.
    source = requireBytes(app, body.ptr, body.len);
    if (target.len > MAX_URL_LEN || meta.len > MAX_META_LEN) tooLarge("Command text exceeds its limit");
    command.target = strictDecoder.decode(requireBytes(app, target.ptr, target.len));
    command.meta = strictDecoder.decode(requireBytes(app, meta.ptr, meta.len));
    command.body = source.slice();
  } catch (error) {
    command.error = error instanceof EffectError ? error : new EffectError(EffectOutcome.rejected, String(error));
  }
  return { command, source, wipe: (raw.flags & EFFECT_WIPE_BODY) !== 0 };
}

/** Copies and acknowledges every queued `EffectCommand`. */
export function takeCommands(app) {
  const count = app.burin_app_effects_count?.() >>> 0;
  if (count === 0) return [];
  if (count > MAX_EFFECTS) throw new RangeError("Too many effects");
  const table = requireBytes(app, app.burin_app_effects_ptr() >>> 0, count * EFFECT_COMMAND_SIZE);
  const view = new DataView(table.buffer, table.byteOffset, table.byteLength);
  const copies = Array.from({ length: count }, (_, i) => copyCommand(app, decodeEffectCommand(view, i * EFFECT_COMMAND_SIZE)));
  for (const { source, wipe } of copies) if (wipe) source?.fill(0);
  app.burin_app_effects_ack?.(count);
  return copies.map(({ command }) => command);
}

/** Rejects when the module has not arrived in full after `timeoutMs`, unless that is 0. */
export async function instantiateWasm(url, timeoutMs = 0) {
  const signal = timeoutMs > 0 ? AbortSignal.timeout(timeoutMs) : undefined;
  const response = await fetch(url, { mode: "same-origin", credentials: "same-origin", signal });
  if (!response.ok) throw new Error(`Wasm request failed with status ${response.status}`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
  if (!(instance.exports.memory instanceof WebAssembly.Memory)) throw new TypeError("The Wasm module exports no memory");
  return instance.exports;
}

// --- Effects -----------------------------------------------------------------------------------

export function parseHeaders(text) {
  const headers = new Headers();
  const lines = text.split("\n").filter((line) => line.length > 0);
  if (lines.length > MAX_HEADERS) reject("Too many headers");
  for (const line of lines) {
    const colon = line.indexOf(":");
    if (colon <= 0) reject("Malformed header");
    try {
      headers.append(line.slice(0, colon), line.slice(colon + 1).trim());
    } catch {
      reject("Malformed header");
    }
  }
  return headers;
}

/** Reads at most `limit` bytes and cancels a longer response. */
export async function readBounded(response, limit) {
  if (!response.body) return new Uint8Array(0);
  const reader = response.body.getReader();
  const out = new Uint8Array(limit);
  let length = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return out.subarray(0, length);
      if (value.length > limit - length) tooLarge("Response exceeds its limit");
      out.set(value, length);
      length += value.length;
      value.fill(0);
    }
  } catch (error) {
    out.fill(0);
    reader.cancel().catch(() => {});
    throw error;
  }
}

async function httpFetch(command, { capacity, signal, timeoutMs = 0 }) {
  const has = (flag) => (command.flags & flag) !== 0;
  const crossOrigin = has(EFFECT_CROSS_ORIGIN);
  const method = METHOD_NAMES[command.method] ?? reject("Unknown method");
  let url;
  try {
    url = resolveUrl(command.target, location.href, crossOrigin);
  } catch (error) {
    reject(error.message);
  }
  const hasBody = method !== "GET" && method !== "HEAD";
  if (!hasBody && command.body.length > 0) reject("This method has no body");
  const room = capacity();
  const response = await fetch(url, {
    method,
    headers: parseHeaders(command.meta),
    body: hasBody ? command.body : undefined,
    // `same-origin` also refuses a redirect to another origin.
    mode: crossOrigin ? "cors" : "same-origin",
    credentials: crossOrigin ? "omit" : "same-origin",
    // The timeout also bounds reading the body.
    signal: timeoutMs > 0 ? AbortSignal.any([signal, AbortSignal.timeout(timeoutMs)]) : signal,
    ...(has(EFFECT_NO_STORE) && { cache: "no-store" }),
    ...(has(EFFECT_NO_REFERRER) && { referrerPolicy: "no-referrer" }),
    ...(has(EFFECT_MANUAL_REDIRECT) && { redirect: "manual" }),
  });
  if (response.type === "opaqueredirect") return { value: HTTP_STATUS_REDIRECT_BLOCKED };
  const allowed = has(EFFECT_READ_ALLOW_ORIGIN)
    ? encoder.encode(`${response.headers.get("access-control-allow-origin") ?? ""}\n`)
    : new Uint8Array(0);
  if (allowed.length > room) {
    response.body?.cancel().catch(() => {});
    tooLarge("Response header exceeds the input buffer");
  }
  const left = room - allowed.length;
  const body = await readBounded(response, Math.min(command.value || left, left));
  if (allowed.length === 0) return { value: response.status, bytes: body };
  const bytes = new Uint8Array(allowed.length + body.length);
  bytes.set(allowed);
  bytes.set(body, allowed.length);
  body.fill(0);
  return { value: response.status, bytes };
}

function randomBytes(command, { capacity }) {
  if (command.value === 0 || command.value > MAX_RANDOM_BYTES) reject("Random byte count is out of range");
  if (command.value > capacity()) tooLarge("Random bytes exceed the input buffer");
  return { value: command.value, bytes: crypto.getRandomValues(new Uint8Array(command.value)) };
}

async function sha256Digest(command) {
  return { value: 32, bytes: new Uint8Array(await crypto.subtle.digest("SHA-256", command.body)) };
}

function fileDownload(command, { downloads }) {
  if (command.target.length === 0 || /[\u0000-\u001f\u007f/\\]/.test(command.target)) reject("Unsafe file name");
  const url = URL.createObjectURL(new Blob([command.body], { type: command.meta || "application/octet-stream" }));
  downloads.set(url, setTimeout(() => {
    downloads.delete(url);
    URL.revokeObjectURL(url);
  }, DOWNLOAD_URL_MS));
  const link = document.createElement("a");
  link.href = url;
  link.download = command.target;
  link.click();
}

/** Revokes every URL that `file_download` still holds in the host's `downloads` map. */
export function releaseDownloads(downloads) {
  for (const [url, timer] of downloads) {
    clearTimeout(timer);
    URL.revokeObjectURL(url);
  }
  downloads.clear();
}

async function clipboardWrite(command) {
  await navigator.clipboard.writeText(decodeText(command.body, "Clipboard text"));
}

/**
 * Performs an effect that needs nothing from its host except `context`, and rejects every other one.
 * `capacity` returns the size of the receiving buffer, `signal` ends requests, `timeoutMs` bounds
 * each request unless it is 0, and `downloads` maps live object URLs to their timers.
 */
export function runEffect(command, context) {
  switch (command.op) {
    case EffectOp.http_fetch: return httpFetch(command, context);
    case EffectOp.random_bytes: return randomBytes(command, context);
    case EffectOp.sha256_digest: return sha256Digest(command);
    case EffectOp.file_download: return fileDownload(command, context);
    case EffectOp.clipboard_write: return clipboardWrite(command);
    default: return reject("Unknown effect");
  }
}
