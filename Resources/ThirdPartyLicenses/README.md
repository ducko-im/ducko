# Third-party licenses

These upstream license and notice texts accompany the components linked into Ducko and its embedded CLI, and the color values Ducko takes from Tailwind CSS. Sparkle also contains its own distribution notices. System frameworks are supplied by macOS. Ducko's GPLv3 text is in the repository LICENSE and the app's Resources/LICENSE.txt.

| Package | Version | Revision |
|---|---|---|
| sparkle | 2.11.1 | 7653e0fd5fedeac1951de8059ca891396f8b808c |
| swift-argument-parser | 1.8.2 | 6a52f3251125d74daf04fcbd5e6f08a75d074382 |
| swift-atomics | 1.3.1 | 0442cb5a3f98ab802acb777929fdb446bda11a34 |
| swift-collections | 1.7.8 | c423e344e9d88520855da70b8e51c38624895e8b |
| swift-log | 1.18.0 | a8e21d20ba39cdcbd148faf0ea78c7c28206449c |
| swift-nio | 2.106.1 | ba59188d8fe2b3ae302e70d8836c62a0d50fc38d |
| swift-nio-ssl | 2.39.1 | 9a4d939cb1e6870fcf16a0d447e243b0aaf9aa60 |
| swift-system | 1.9.1 | 97add3185a407c9c2a8b5a09578c49bda2706dba |

SwiftNIO SSL vendors BoringSSL revision `f4fa657fc07c4a3741fc0bfd03905d7c84d147af`. Its aggregate license is reproduced in `BoringSSL-LICENSE.txt`, taken from https://github.com/google/boringssl/tree/f4fa657fc07c4a3741fc0bfd03905d7c84d147af.

The Ducko source repository records each Swift package's source URL and exact revision in `Package.resolved`: https://github.com/ducko-im/ducko.

SwiftNIO's CNIOAtomics target includes uSHET's `cpp_magic.h` from revision `c09e0acafd86720efe42dc15c63e0cc228244c32`. Its upstream aggregate license is reproduced in `uSHET-LICENSE.txt`: https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/LICENSE.

The colors of avatars without a photo come from Tailwind CSS v4.3.5, `packages/tailwindcss/theme.css` at revision `9b2c925c19aae46ff4f9cf54a2fa6d2dbac7fa19`. Its license is reproduced in `tailwindcss-LICENSE.txt`: https://github.com/tailwindlabs/tailwindcss/blob/9b2c925c19aae46ff4f9cf54a2fa6d2dbac7fa19/LICENSE.

## WebRTC

DuckoApp embeds Google's WebRTC as the binary framework of https://github.com/ducko-im/webrtc-build, which builds Google's unmodified source for arm64.

| Release | Source revision | Branch |
|---|---|---|
| 159.0.0 (M159) | e4a7ca72d35873b589b3b5cb85bb016c60b2534d | branch-heads/8154 |

`WebRTC/WebRTC-LICENSE.txt` is the only license text in the release. It and `WebRTC/WebRTC-PATENTS.txt` also cover `RTCAudioDevice.h` in Ducko's `CWebRTCAudio` target, which is WebRTC's header with its macros expanded.

The framework also contains the components below. They were read from the release's debug symbols. compiler-rt leaves none and is included because `tools_webrtc/libs/generate_licenses.py`, WebRTC's own list of licenses, names it. Their texts, also in `WebRTC/`, come from the revisions that WebRTC revision builds with.

| Component | Source | Revision |
|---|---|---|
| g711, g722, ooura, spl_sqrt_floor | https://webrtc.googlesource.com/src | e4a7ca72d35873b589b3b5cb85bb016c60b2534d |
| abseil-cpp, cxx, opus, pffft, protobuf, rnnoise, utf8_range | https://chromium.googlesource.com/chromium/src/third_party | 63d42f6e6a54c9463fcb599001ca81ff2fd3dc8e |
| boringssl, fiat | https://boringssl.googlesource.com/boringssl | 0131ae9d78e42fcc2c1811315e62410ad96d8230 |
| compiler-rt | https://chromium.googlesource.com/external/github.com/llvm/llvm-project/compiler-rt | 2ac313c59c881f3dd14d57dafd7aced6f1727051 |
| dav1d | https://chromium.googlesource.com/external/github.com/videolan/dav1d | 4e3ab21fbbf84a4bd283ea27f96287fcd7c228c1 |
| libaom | https://aomedia.googlesource.com/aom | c29c09a4055894d5d73fedd09475bce19d3519b3 |
| libcxx | https://chromium.googlesource.com/external/github.com/llvm/llvm-project/libcxx | def01bd012f56d2fd8f5e2dc75dc28a846ab9cdb |
| libcxxabi | https://chromium.googlesource.com/external/github.com/llvm/llvm-project/libcxxabi | de3f73284c8614bb9408e45d70649f8e7933172e |
| libsrtp | https://chromium.googlesource.com/chromium/deps/libsrtp | cd5d177bf1fde755ddb4c7f0d9ff7693f8b49e5e |
| libvpx | https://chromium.googlesource.com/webm/libvpx | fb0a26ad923b58c3663aaa9523992cf779b1563b |
| libyuv | https://chromium.googlesource.com/libyuv/libyuv | 1e2e3a35993609da1d89ac170b907719d555f4b3 |
| llvm-libc | https://chromium.googlesource.com/external/github.com/llvm/llvm-project/libc | 885e2a900ba002ef0ba7b4757da90b0f3aa309e8 |
| perfetto | https://chromium.googlesource.com/external/github.com/google/perfetto | 904c607d152006168988b680f5ec6b45fe6a0f3e |
| rust | https://github.com/rust-lang/rust | 96a18bf5ffa2b24f9cf3d1c731a9eb121c1acad9 |
| sframe | https://chromium.googlesource.com/external/github.com/cisco/sframe | 6a37f061f4eda0c6594c91ecf99b5ff498c8c124 |

## Updates

When updating dependencies, refresh this inventory and the unmodified upstream texts from the resolved revisions. Ducko maintainers monitor SwiftNIO SSL and its bundled BoringSSL security updates; macOS updates do not replace this statically linked TLS implementation. Rebuild and run Ducko's focused transport integration tests after upgrades.

They also watch for WebRTC security releases, on https://chromereleases.googleblog.com and in the `branch-heads` of WebRTC's repository, because macOS updates do not replace the embedded framework and calls feed it data from other people's devices. `Package.swift` pins the release by URL and checksum, so no dependency update moves it.

To pin a new release:

1. Publish it in https://github.com/ducko-im/webrtc-build, as that repository's README describes.
2. In `Package.swift`, set the release's URL and the checksum that its `checksums.txt` gives for `WebRTC.xcframework.zip`.
3. Compare `RTCAudioDevice.h` with WebRTC's header at the new revision.
4. Refresh the tables and texts above.
5. Run `swift test --filter DuckoMediaTests`, then the call and camera suites in the VM with `zsh Skills/lume-vm/scripts/vm.sh itest --filter 'UICall|UICamera'`.
