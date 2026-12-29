// Loads the app and carries bytes between it and Burin's DOM host. The app is burin_dom.zig.
import { BurinDomHost } from "./burin_host.mjs";

const { instance } = await WebAssembly.instantiateStreaming(fetch("./app.wasm"));
const app = instance.exports;
app.init();
const host = new BurinDomHost({
  root: document.getElementById("main"),
  // Ten thousand rows of nine nodes are more than the host allows by default.
  limits: { maxPatchOps: 4096, maxPatchBytes: 4096 * 128, maxRetainedNodes: 200000 },
  callbacks: {
    onClick(id) {
      app.click(id);
      for (let size = app.drain(); size > 0; size = app.drain()) {
        host.applyPatchBuffer(new Uint8Array(app.memory.buffer, app.patches(), size), { throwOnError: true });
      }
    },
  },
});
