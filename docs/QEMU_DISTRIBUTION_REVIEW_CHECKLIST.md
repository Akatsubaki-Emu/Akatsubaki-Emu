# QEMU iOS distribution — qualified review checklist

**Purpose:** record the exact technical and licensing evidence required before distributing a QEMU-enabled iOS/tvOS build. This checklist is not a legal opinion and does not approve distribution.

## Project licensing and branding

- Eligible Akatsubaki-authored source files in `iSteam/`, `src/`, `tvOSApp/`, `scripts/` and `docs/` are declared under **GNU GPL-2.0-only**, as inventoried in `.reuse/dep5`.
- **Contributor-rights clearance (not yet verified):** earlier project records described original project code as GPL-3.0-or-later. Changing contributor grants to GPL-2.0-only requires documented copyright ownership or permission from every relevant rights holder. Repository administration or ownership alone does not transfer contributor copyright. Do not describe the downgrade as legally cleared until the permission record exists.
- Third-party and mixed-provenance files retain their own licence expressions and notices. Do not relicense upstream code by changing a repository-wide declaration.
- The `Akatsubaki Emu` name and project artwork in `Icons/` and `screenshots/` are `LicenseRef-AllRightsReserved`, separate from the software GPL.
- GPL-2.0-only does not prohibit charging for copies or commercial distribution. It requires distributors to preserve recipients' GPL rights and satisfy applicable corresponding-source and notice obligations. Brand restrictions are separate and do not remove GPL rights to redistribute modified software under another name.

## Pinned source and project licensing

- UTM build input: UTM 5.0.9, commit `3d4b8d8cb1ce93a8b1a9610695c12487685f0c15`, repository-level Apache-2.0.
- QEMU source selected by that UTM revision: QEMU 10.0.12-utm, `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz`.
- QEMU's project-level licence is GPL version 2, but its source tree contains file-level exceptions and other licences. The root README is not a substitute for inspecting the exact source files and linked objects used by both JIT and standard-TCI builds.
- `iSteam/QEMUNativeBridge.c` currently records UTM-derived lifecycle/launcher material and is declared `Apache-2.0 AND GPL-2.0-only` in `.reuse/dep5`. Apache-2.0 is incompatible with GPL-2.0-only for a combined derivative work. This bridge remains a **distribution blocker** until independently reimplemented without copied UTM expression or the relevant rights holders grant suitable permission. A dynamic framework boundary does not resolve this issue.
- The QEMU runtime publication and combined-IPA gates must remain closed while this bridge or any other incompatible dependency remains in the distribution.

## Dependency and linked-object audit

- Produce a file-level SPDX/licence inventory for every linked object in both JIT and TCI variants, including Meson, Autotools, CMake and prebuilt dependency outputs.
- Resolve every object to its source file and effective licence. Unmapped objects, missing licence metadata and incomplete link maps are blockers, not assumed permissions.
- Reject OpenSSL, `libssl` and `libcrypto` from the QEMU runtime dependency closure unless a separately documented, applicable GPL exception or permission has been verified by qualified review.
- Reject GPL-3-only, GPL-3-or-later, AGPLv3-only, LGPLv3-only and other incompatible terms in the linked closure. Do not infer compatibility from a package name.
- GnuTLS may be suitable under the exact applicable LGPL-2.1-or-later terms. mbedTLS is acceptable only when the exact version and every linked file provide a GPL-2.0-compatible licensing option. Verify the actual licence expression and preserve its notices.
- Inventory SPICE, GStreamer, pixman, libslirp, GLib, zlib, libffi, TLS/crypto libraries, every transitive iOS framework, firmware, BIOS, keymaps and other bundled data.
- Preserve all upstream licence texts, copyright notices, modification notices, patent notices and source/build scripts.

## Corresponding source and IPA packaging

Every release that bundles QEMU must include, inside the application bundle:

- The root `LICENSE` containing the GPL-2.0-only notice and complete GPLv2 text.
- `THIRD_PARTY_NOTICES.md` and all applicable third-party licence texts.
- The QEMU audit report, SPDX summary, dependency report, runtime manifests and source provenance.
- The exact patched QEMU corresponding-source archive, including both JIT and TCI source trees and all applicable `scripts/patch_qemu_*.py` patchers, with its SHA-256 manifest.

The in-app **Settings → Legal & Open Source** screen must expose the project licence and third-party notices. On platforms that support sharing, it must also expose the exact corresponding-source archive for export. A README or manifest alone is not a substitute for the archive.

The release workflow must verify the required files in the final IPA after packaging. Missing licence text, source archive, manifest or audit evidence must fail the release job.

## Specific compatibility questions for qualified review

1. Does the exact QEMU JIT/TCI source and linked-object closure permit distribution of the combined application under GPL-2.0-only?
2. Has all UTM-derived Apache-2.0 code been removed from the combined GPL-2.0-only work, or has explicit compatible permission been obtained?
3. Are every dependency, firmware image and data file covered by a compatible licence and complete notice?
4. Are the exact corresponding sources, local patches, build scripts and installation instructions supplied as required for the distributed binaries?
5. Does the final iOS/tvOS distribution model satisfy all applicable GPL, LGPL, code-signing and platform terms?

## Reviewer sign-off

| Field | Required record |
|---|---|
| Reviewer / organisation | Name and qualifications |
| Reviewed revision | Exact Git commit and source archive hashes |
| Embedded binary manifest | SHA-256 for every framework, dylib, firmware and data file |
| File-level licence report | SPDX identifiers and exception/notice list |
| Combined-work conclusion | Written conclusion and permitted distribution licence |
| Source/notice obligations | Exact source archive, offer, notices and delivery process |
| Conditions / exclusions | Components or distribution channels not approved |
| Gate decision | Explicit approve / reject / needs remediation |

**Current decision: NOT APPROVED.** The app-side bridge has been replaced and classified GPL-2.0-only, but contributor-rights verification, UTM-origin build/patch inputs, exact linked-dependency closure, corresponding-source evidence and qualified combined-work review remain outstanding. This is the conservative engineering gate state, not a legal conclusion about compatibility.
