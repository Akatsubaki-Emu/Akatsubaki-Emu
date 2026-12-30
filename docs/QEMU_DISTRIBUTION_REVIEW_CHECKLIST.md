# QEMU iOS distribution — qualified review checklist

**Purpose:** record the exact technical and licensing evidence required before distributing a QEMU-enabled iOS/tvOS build. This checklist is not a legal opinion and does not approve distribution.

## Project licensing and branding

- Eligible project-authored source, build/test scripts, CI workflows, project configuration and documentation throughout the repository are declared under **GNU GPL-2.0-only**, as inventoried in `.reuse/dep5`; third-party and reserved-brand files retain their separately recorded terms.
- **Contributor-rights provenance (open):** verify the actual author and copyright holder for every project-authored file and surviving external contribution. Git author/committer metadata, repository administration and maintainer authority to set project policy do not establish ownership or grant permission on behalf of other contributors. Preserve attribution and original third-party licence terms; record explicit permission where a contribution's rights are not otherwise established; independently replace uncleared material where legally necessary. Do not claim complete legal clearance until every relevant path and contribution has a documented rights basis.
- Third-party and mixed-provenance files retain their own licence expressions and notices. Do not relicense upstream code by changing a repository-wide declaration.
- The `Akatsubaki Emu` name and project artwork in `Icons/` and `screenshots/` are `LicenseRef-AllRightsReserved`, separate from the software GPL.
- GPL-2.0-only does not prohibit charging for copies or commercial distribution. It requires distributors to preserve recipients' GPL rights and satisfy applicable corresponding-source and notice obligations. Brand restrictions are separate and do not remove GPL rights to redistribute modified software under another name.

## Pinned source and project licensing

- UTM build input: UTM 5.0.9, commit `3d4b8d8cb1ce93a8b1a9610695c12487685f0c15`, repository-level Apache-2.0.
- QEMU source selected by that UTM revision: QEMU 10.0.12-utm, `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz`.
- QEMU's project-level licence is GPL version 2, but its source tree contains file-level exceptions and other licences. The root README is not a substitute for inspecting the exact source files and linked objects used by both JIT and standard-TCI builds.
- `iSteam/QEMUNativeBridge.c` has been replaced with an independently authored adapter and is now declared GPL-2.0-only; its replacement source contains no UTM or Apache-2.0 implementation material. This resolves the previously identified bridge-file provenance issue at source level, subject to review of the replacement diff and test evidence. It does not clear UTM-origin build scripts/patches, linked dependencies or the final QEMU runtime.
- Keep QEMU runtime publication and combined-IPA gates closed until contributor rights, UTM-origin inputs, the exact JIT/TCI linked dependency closure, corresponding-source obligations and the combined distribution model have passed qualified review.

## Dependency and linked-object audit

- Produce a file-level SPDX/licence inventory for every linked object in both JIT and TCI variants, including Meson, Autotools, CMake and prebuilt dependency outputs.
- Resolve every object to its source file and effective licence. Unmapped objects, missing licence metadata and incomplete link maps are blockers, not assumed permissions.
- Reject OpenSSL, `libssl` and `libcrypto` from the QEMU runtime dependency closure unless a separately documented, applicable GPL exception or permission has been verified by qualified review.
- Reject GPL-3-only, GPL-3-or-later, AGPLv3-only, LGPLv3-only and other incompatible terms in the linked closure. Do not infer compatibility from a package name.
- Parse SPDX expressions with the SPDX 2.3 grammar (`WITH`, `AND`, `OR` and parentheses) against an explicit, conservative GPL-2.0-compatible allowlist. Every `AND` operand must be compatible; an `OR` is accepted only when a known compatible alternative can be selected. Unknown identifiers and `LicenseRef`/`DocumentRef` values are never treated as compatible; malformed expressions, `NONE`/`NOASSERTION`, EPL/CDDL/MPL, non-commercial terms and unapproved exceptions fail closed. Add allowlist entries only after source-specific review. References: [SPDX v2.3 expressions](https://spdx.github.io/spdx-spec/v2.3/SPDX-license-expressions/), [GNU licence compatibility](https://www.gnu.org/licenses/license-compatibility.html), [LLVM Developer Policy](https://llvm.org/docs/DeveloperPolicy.html) for the Apache-2.0 LLVM exception.
- GnuTLS may be suitable under the exact applicable LGPL-2.1-or-later terms. mbedTLS is acceptable only when the exact version and every linked file provide a GPL-2.0-compatible licensing option. Verify the actual licence expression and preserve its notices.
- Inventory SPICE, GStreamer, pixman, libslirp, GLib, zlib, libffi, TLS/crypto libraries, every transitive iOS framework, firmware, BIOS, keymaps and other bundled data.
- Preserve all upstream licence texts, copyright notices, modification notices, patent notices and source/build scripts.

## Corresponding source and IPA packaging

Every release that bundles QEMU must include, inside the application bundle:

- The root `LICENSE` containing the GPL-2.0-only notice and complete GPLv2 text.
- `THIRD_PARTY_NOTICES.md` and all applicable third-party licence texts.
- The QEMU audit report, SPDX summary, dependency report, runtime manifests and source provenance.
- The exact patched QEMU corresponding-source archive, including both JIT and TCI source trees and all applicable `scripts/patch_qemu_*.py` patchers, with its SHA-256 manifest.
- The corresponding-source archive also includes the exact pinned UTM source/build-input tree (`utm_build`, build scripts and submodule revisions), UTM patches, upstream notices and copied third-party licence texts. `LGPL-SOURCE-MANIFEST.json` binds every mapped LGPL-linked object to an archived source path and SHA-256 and embeds hashes for the QEMU licence manifest and JIT/TCI link-map inventory. This is source evidence, not a compatibility approval; dynamic-library replaceability and the combined-work boundary remain subject to qualified review.

The in-app **Settings → Legal & Open Source** screen must expose the project licence and third-party notices. On platforms that support sharing, it must also expose the exact corresponding-source archive for export. A README or manifest alone is not a substitute for the archive.

The release workflow must verify the required files in the final IPA after packaging. Missing licence text, source archive, manifest or audit evidence must fail the release job.

## Specific compatibility questions for qualified review

1. Does the exact QEMU JIT/TCI source and linked-object closure permit distribution of the combined application under GPL-2.0-only?
2. Do any UTM-origin build scripts, patches, compiled objects, frameworks or dependencies contribute Apache-2.0 material to the distributed combined work, and if so, is there a compatible permission or distribution architecture?
3. Are every dependency, firmware image and data file covered by a compatible licence and complete notice?
4. Are the exact corresponding sources, local patches, build scripts and installation instructions supplied as required for the distributed binaries?
5. Does the final iOS/tvOS distribution model satisfy all applicable GPL, LGPL, code-signing and platform terms?

## Automated public-release gate

GitHub Actions artifacts in this public repository are downloadable by anyone with repository read access; they are not private. Do not upload the QEMU runtime binary or corresponding-source archive until the exact-commit distribution-review gate is approved. The workflow may still upload the metadata-only license review report and a QEMU-free Core-only diagnostic IPA; neither contains the QEMU runtime binary or corresponding-source archive.

QEMU runtime/source artifact uploads, QEMU-enabled IPA packaging, and the combined public release workflow fail closed unless all three repository-level Actions variables are set:

- `QEMU_DISTRIBUTION_REVIEW_APPROVED=true` — set only after qualified reviewer sign-off.
- `QEMU_DISTRIBUTION_REVIEWED_SHA=<full commit SHA>` — must equal the exact source revision being released.
- `QEMU_DISTRIBUTION_REVIEW_REPORT_URL=https://...` — link to the qualified review report, including reviewer qualifications, source/object closure and corresponding-source findings.

The workflow records the report URL and reviewed SHA in the release notes. These variables gate QEMU runtime and corresponding-source Actions artifact uploads, QEMU-enabled combined IPA packaging, and public release publication; they do not block the QEMU-free Core-only diagnostic IPA or metadata-only license report. This gate is distinct from the owner-confirmed resolution of the earlier UTM/QEMU bridge compatibility issue.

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
