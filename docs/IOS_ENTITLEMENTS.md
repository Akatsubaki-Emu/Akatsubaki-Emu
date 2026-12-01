# iOS memory entitlements and executable-memory limits

Akatsubaki Emu declares `com.apple.developer.kernel.increased-memory-limit` and `com.apple.developer.kernel.extended-virtual-addressing` in `iSteam/iSteam.entitlements`. A declaration is only a request: the final code signature and provisioning profile must authorize the entitlement.

## Memory capability provisioning

The in-app Apple Developer account authentication and capability-management screen has been removed. Akatsubaki Emu does not authenticate to Apple Developer Services, create or modify App IDs, or refresh provisioning profiles from inside the app.

If increased memory or extended virtual addressing is required, manage the App ID capability through Apple's official developer account portal and use a signing/provisioning workflow that is authorized to apply the resulting profile. Apple controls eligibility and may reject a request. A capability shown in the developer portal is not proof that the installed application received it.

## Important limits

- The app cannot grant itself a privileged entitlement at runtime, rewrite its own code signature, or replace its installed provisioning profile from inside its sandbox.
- Apple invalidates provisioning profiles when an App ID's capabilities change. Reinstallation/re-provisioning is therefore required; see [Apple's capability guidance](https://developer.apple.com/help/account/identifiers/enable-app-capabilities).
- The account must have permission to modify the App ID, and the App ID must already exist in the selected team. This does not bypass Apple's eligibility rules for free or paid developer accounts.
- `get-task-allow` is a development-signing entitlement and is not granted by the Increased Memory Limit capability.
- Extended Virtual Addressing remains declared in the entitlements file, but no in-app workflow requests it. Do not assume it is active until the signed app's effective entitlements and provisioning profile are inspected.

## Dynamic executable memory on iOS and iPadOS

Do not confuse macOS JIT entitlements with iOS capabilities:

- Apple's `com.apple.security.cs.allow-jit` documentation explicitly lists macOS availability. It is not an entitlement that a normal iOS/iPadOS developer-signed app can add to obtain dynamic executable memory.
- Apple's [iOS, iPadOS and visionOS runtime security guide](https://support.apple.com/en-al/guide/security/sec15bfe098e/web) documents Execute Never (XN) enforcement: writable-and-executable pages are restricted to apps holding Apple's Apple-only dynamic-code-signing entitlement. Ordinary third-party apps must not assume they can obtain it.
- `get-task-allow` is a debugger-attach entitlement. It is not itself permission to create arbitrary executable pages. The optional StikDebug/TXM/SPTM path must independently complete its supported debugger protocol and executable-memory allocation checks.
- The emulator must remain usable when no debugger/JIT session is available. Kenran Butō therefore retains its interpreter fallback; the full-system no-JIT target remains QEMU standard TCI. Never silently treat `MAP_JIT`, `mprotect(PROT_EXEC)`, or a macOS entitlement as a portable iOS solution.

Apple references: [Allow execution of JIT-compiled code entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.allow-jit) (macOS availability) and [Security of runtime process in iOS, iPadOS, and visionOS](https://support.apple.com/en-al/guide/security/sec15bfe098e/web).

## Validation

Inspect the installed app's effective code-signature entitlements and provisioning profile. Test memory headroom on a supported physical device. A source entitlement declaration or successful App ID capability update is not proof that the installed application received the capability.

The JIT `get-task-allow` entitlement is separate and must still be present for supported debugger attachment. AOT falls back to the interpreter when JIT is unavailable.
