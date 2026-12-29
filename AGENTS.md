# Agent guide

Pointers only. The linked files are the source of truth.

## Start here

- [README.md](README.md) - what Burin is, the Zig quickstart and package setup
- [examples/README.md](examples/README.md) - every demo with its command
- [blueprints/INDEX.md](blueprints/INDEX.md) - copyable UI components
- [SECURITY.md](SECURITY.md) - reporting a vulnerability
- [build.zig](build.zig) - every build step; `zig build --list-steps` prints them

## Source map

- [src/root.zig](src/root.zig) - public module `burin`
- [src/instance.zig](src/instance.zig) - the 128-byte `Instance` record and its field docs
- [src/kit.zig](src/kit.zig) - `DrawBuilder` and widgets
- [src/cpu_raster.zig](src/cpu_raster.zig) - software rasterizer and damage uploads
- [src/ui_verifier.zig](src/ui_verifier.zig) - contrast, overlap, density and motion checks
- [src/components.zig](src/components.zig) - typed component apps
- [src/etch.zig](src/etch.zig) - Etch compositor
- [src/mesh](src/mesh) - separate `burin_mesh` module
- [src/box_paint/root.zig](src/box_paint/root.zig), [src/font_stack/root.zig](src/font_stack/root.zig), [src/image_codec/root.zig](src/image_codec/root.zig), [src/svg/root.zig](src/svg/root.zig) - standalone painters, fonts and decoders
- [include/burin.h](include/burin.h) - C ABI
- [hosts](hosts) - platform hosts; [hosts/web/README.md](hosts/web/README.md) has the web app export contract
- [shaders](shaders) - generated from [src/shader_gen.zig](src/shader_gen.zig) and [src/mesh/shader.zig](src/mesh/shader.zig)

## Checks

- `zig build test -j2 --summary all` - unit, C ABI and parity tests
- `zig build audit -j2 --summary all` - full audit, including layer boundaries and formatting
- `zig build audit-map` - which test target covers each file
- [.githooks/pre-commit](.githooks/pre-commit) and [.githooks/pre-push](.githooks/pre-push) - local gates
- [.github/workflows/ci.yml](.github/workflows/ci.yml) - what CI runs on each platform

## Rules enforced by the repository

- [non_zig_allow.zon](non_zig_allow.zon) - reviewed list of non-Zig files; new behavior and tests belong in Zig
- [src/repo_audit.zig](src/repo_audit.zig) - layer boundaries and test mapping
- [.gitattributes](.gitattributes) - line endings (LF, except Windows scripts)

## Platform guides

- [tests/apple_live.md](tests/apple_live.md), [tests/ios_runtime.sh](tests/ios_runtime.sh) - macOS and iOS
- [tests/android_live/README.md](tests/android_live/README.md), [tests/android_image_runtime/README.md](tests/android_image_runtime/README.md) - Android
- [tests/gtk_live/README.md](tests/gtk_live/README.md) - Linux GTK
- [tests/windows_live/README.md](tests/windows_live/README.md) - Windows
- [tests/gpu_parity.md](tests/gpu_parity.md) - GPU against CPU pixels
