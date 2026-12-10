# Third-party licences

These upstream licence and notice texts accompany the components linked into Ducko and its embedded CLI. Sparkle also contains its own distribution notices. System frameworks are supplied by macOS. Ducko's GPLv3 text is in the repository LICENSE and the app's Resources/LICENSE.txt.

| Package | Version | Revision |
|---|---|---|
| sparkle | 2.10.1 | ab7d71291238df6e0492143b120c9b696a35f603 |
| swift-argument-parser | 1.8.2 | 6a52f3251125d74daf04fcbd5e6f08a75d074382 |
| swift-atomics | 1.3.1 | 0442cb5a3f98ab802acb777929fdb446bda11a34 |
| swift-collections | 1.7.7 | 1fafba0208bc3daf47ecd707fc41d2f40c4337e7 |
| swift-log | 1.18.0 | a8e21d20ba39cdcbd148faf0ea78c7c28206449c |
| swift-nio | 2.105.1 | ae78c343cde1fad5aad88f0bf59cc7a91dfec0e5 |
| swift-nio-ssl | 2.38.1 | ed3f2e75492a4a9349119cfab0a9d3d8121b18f2 |
| swift-system | 1.9.0 | 640e5755b5826f4437eaeedd366fd776737db62c |

SwiftNIO SSL vendors BoringSSL revision `f4fa657fc07c4a3741fc0bfd03905d7c84d147af`. Its aggregate licence is reproduced in `BoringSSL-LICENSE.txt`, taken from https://github.com/google/boringssl/tree/f4fa657fc07c4a3741fc0bfd03905d7c84d147af.

The Ducko source repository records each Swift package's source URL and exact revision in `Package.resolved`: https://github.com/ducko-im/ducko.

SwiftNIO's CNIOAtomics target includes uSHET's `cpp_magic.h` from revision `c09e0acafd86720efe42dc15c63e0cc228244c32`. Its upstream aggregate licence is reproduced in `uSHET-LICENSE.txt`: https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/LICENSE.

When updating dependencies, refresh this inventory and the unmodified upstream texts from the resolved revisions. Ducko maintainers monitor SwiftNIO SSL and its bundled BoringSSL security updates; macOS updates do not replace this statically linked TLS implementation. Rebuild and run Ducko's focused transport integration tests after upgrades.
