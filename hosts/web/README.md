# Web app host contract

[`src/web_app.zig`](../../src/web_app.zig) defines the records, flags and outcomes, and its `renderHtml` and `renderCss` write the page. [`burin_app.mjs`](burin_app.mjs) runs a WebGL2 app and [`burin_dom_effects.mjs`](burin_dom_effects.mjs) runs an app made of ordinary HTML. Both share [`burin_effects.mjs`](burin_effects.mjs). The app module decides everything. The host only moves bytes and performs the browser effects that the app queues as `EffectCommand` records.

Serve the page with `script-src 'self' 'wasm-unsafe-eval'` and `style-src 'self'`. Browsers need `'wasm-unsafe-eval'` to compile any Wasm. The page has no inline script or style.

The host calls the exports below when they exist. Only `memory` is required. Pointers and lengths are `u32`, and every record table is little-endian.

Input and output buffers are valid only during the call that announces them. The host zeroes them afterwards.

## App exports shared with `wasm_api.zig`

```text
burin_wasm_init(w, h) i32                            0 on success
burin_wasm_etch_island_step(w: f32, h: f32, dt_ns: u64) u32   instance count
burin_wasm_etch_island_instances_ptr() ptr
burin_wasm_etch_drain_dom_patches() u32, burin_wasm_dom_patch_buf_ptr() ptr
burin_wasm_etch_invoke_node(id), burin_wasm_etch_focus_node(id)
burin_wasm_etch_set_value(id, ptr, len), burin_wasm_etch_navigate(ptr, len)
burin_wasm_pointer_down(x, y), burin_wasm_pointer_move(x, y), burin_wasm_pointer_up()
burin_wasm_wheel(dy), burin_wasm_key_char(byte), burin_wasm_key_enter()
burin_wasm_key_backspace(), burin_wasm_cursor_kind() u32
```

## App exports

```text
burin_app_resize(w: f32, h: f32, scale: f32)
burin_app_key(key_code, down, modifiers) u32         nonzero when handled
burin_app_glyph_atlas_ptr() ptr, burin_app_image_atlas_ptr() ptr
                                                     wasm_bridge.AtlasTextureDescriptor
burin_app_overlay_ptr() ptr, burin_app_overlay_count() u32         OverlayRect table
burin_app_effects_ptr() ptr, burin_app_effects_count() u32         EffectCommand table
burin_app_effects_ack(count)                         the host has copied count commands
burin_app_input_ptr() ptr, burin_app_input_cap() u32 buffer that the host fills
burin_app_effect_done(request_id, EffectOutcome, value, len)
burin_app_field_input(slot_index, len)
burin_app_lock(LockReason)
```

## Companion exports

The companion shares no memory with the app.

```text
burin_companion_input_ptr() ptr, burin_companion_input_cap() u32
burin_companion_output_ptr() ptr, burin_companion_output_cap() u32
burin_companion_receive(EffectOp, slot_index, len)   .none marks a field edit
burin_companion_call_*(len) i32                      output length, or a negative error
burin_companion_wipe()
```

## HTML apps

`burin_dom_effects.mjs` calls `burin_wasm_init`, the `burin_app_effects_*` and `burin_app_input_*` exports, `burin_app_effect_done`, and this one:

```text
burin_app_dom_event(DomEvent, trusted, action_len, value_len) u32
                                                     nonzero cancels the default action
```

The input buffer holds the element's `data-burin-action` and then its value. A checkbox has the value 1 or 0 as one byte.

`trusted` is 1 only during a click that the user made on a button or link while the page was not in a frame. Decide consent inside that call, because no later call repeats it.

The page loads the host as a module script with `data-burin-dom-wasm`, and with `data-burin-fetch-timeout-ms` to bound every request, including the one for the app module.

No form on that page submits natively from the moment the host script runs. This also holds after a failed start, a trap or `dispose`, until the page calls `allowNativeSubmit`. Nothing covers the time before the script runs, so let the app render its forms or serve them disabled.
