# QEMU license workflow test-contract correction

**Date:** 2026-11-30 13:11 UTC  
**Canonical repository:** Akatsubaki-Emu/Akatsubaki-Emu  
**Branch:** main  
**Commit:** 50a6387545e6ee335d86dbf100300fbd46a8de4b  
**Title:** test(qemu): isolate metadata upload licensing contract

## Finding

Repository validation failed two QEMU license-workflow contract tests after the JIT/TCI completeness gate was added. The metadata-upload test included the separate completeness-enforcement step in its inspected text, incorrectly treating the deliberate approval-variable binding as part of the metadata upload. The stale-run test still expected the older upload condition and omitted the new JIT/TCI completeness requirement.

## Change

Updated only `scripts/tests/test_qemu_license_audit_workflow.py`:
- Scoped the metadata-only assertion to the metadata upload step, excluding the separate completeness-enforcement step.
- Kept explicit licensing approval out of the metadata artifact upload.
- Updated the stale-run contract to require build freshness, complete JIT and TCI inventories, and explicit approval.
- Preserved tests requiring both JIT and TCI counts and the manifest completeness flag.

No workflow behavior, licensing gate, approval variable, or runtime source was weakened or changed.

## Verification

- Inspected the complete test file and relevant workflow section.
- Confirmed the failing assertions in GitHub Actions logs for runs `46425481657` and `46425570442`.
- Committed directly to existing GitHub `main`: `50a6387545e6ee335d86dbf100300fbd46a8de4b`.
- GitHub-to-GitLab synchronization for this commit was observed in progress at run `46425768223`.
- The following commit `b56a5286` changed only `scripts/patch_utm_qemu_ios.py`; comparison confirms this test-contract commit remains its parent.
- The validation run triggered by this correction has not yet been confirmed green.

## Remaining work

- Verify repository validation on the latest main head.
- Continue Kenran Butō AOT/interpreter correctness and physical iOS execution work.
- Complete the actual QEMU DerivedData source/object/link-closure audit and qualified licence review before any QEMU runtime distribution.
- Build a current IPA, install it on a physical iPad, and verify guest execution, display/input, repeat launches and cleanup.

**Status:** PARTIALLY VERIFIED. Source-level regression-contract correction committed; CI and physical-device acceptance remain unverified.
