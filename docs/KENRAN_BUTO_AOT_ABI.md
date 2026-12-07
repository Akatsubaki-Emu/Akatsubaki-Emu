# Kenran Butō AOT execution ABI v1

## Scope

ABI v1 is a deliberately small x86-64-to-AArch64 execution path. It is not a general x86-64 JIT, a Linux ABI implementation, or proof that arbitrary Linux software can run.

The current translator emits only operations whose semantics are fully modelled:

- NOP, including multi-byte 0F 1F /0 forms with complete ModRM/SIB/displacement decoding and no memory access
- PAUSE (`F3 90`) as a flag-neutral AArch64 NOP; other F3-prefixed instructions remain interpreter fallbacks
- MOV r8, imm8 (B0–B7), including AH/CH/DH/BH without REX and REX.B-extended low-byte registers
- Register-only MOV r/m8,imm8 (C6 /0), including legacy high-byte destinations without REX and REX.B-extended low-byte registers
- Register-only MOV r/m16,r16 and MOV r16,r/m16 (89/8B with 66), plus MOV r16,imm16 (B8–BF) and C7 /0; upper 48 destination bits are preserved
- Register-only MOV r/m8,r8 and MOV r8,r/m8 (88/8A), including AH/CH/DH/BH selection without REX, REX.R/REX.B extensions, and preservation of untouched destination bits
- MOV r32/r64, imm32/imm64
- register-only MOV r/m32/r/m64, r32/r64 and the reverse direction
- C7 /0 register-only MOV r/m32, imm32 and MOV r/m64, sign-extended imm32
- LEA r32/r64 with base/index/SIB addressing, scales 1/2/4/8 and the full signed disp32 range; offsets outside the AArch64 ADD-immediate range are materialized in reserved x16 and combined with flag-neutral ADD
- LEA r32/r64 with no base and no index using a sign-extended disp32 constant
- RIP-relative LEA r32/r64 using the next guest instruction address plus signed disp32
- accumulator/register XCHG forms (0x90–0x97), 32/64-bit including REX.B register extension
- Register-only MOVZX/MOVSX r16, r/m8 (66 0F B6/BE), plus r32/r64, r/m8/r/m16 (0F B6/B7/BE/BF with ModRM mod=3), including legacy high-byte selection without REX
- Register-only MOVSXD r16/r32/r64, r/m16/r/m32 (0x63 with ModRM mod=3); 66 selects 16-bit, the default form selects 32-bit, and REX.W selects 64-bit; memory operands side-exit
- CBW (AL→AX), CWD (AX→DX), CWDE (AX→EAX), CDQ (EAX→EDX), CDQE (EAX→RAX) and CQO (RAX→RDX), preserving upper register bits for 16-bit destinations
- Register-only XCHG r/m8,r8 (86 with ModRM mod=3), including legacy high-byte registers without REX
- Register-only XCHG r/m16,r16 (0x87 with 66 and ModRM mod=3), preserving upper 48 bits of both registers
- Register-only XCHG r/m32,r/m64 (0x87 with ModRM mod=3), including REX.R/REX.B extensions
- Register-only NOT r/m8/r/m16/r/m32/r/m64 (F6/F7 /2 with ModRM mod=3), including legacy high-byte selection and upper-bit preservation; emitted as flag-neutral AArch64 MVN/UBFM/BFI
- BSWAP r32/r64 (0F C8–CF), including REX.B-extended registers; emitted as AArch64 REV W/X
- Register-only CMOVcc r16/r32/r64, r/m16/r/m32/r/m64 (0F 40–4F with ModRM mod=3), covering all sixteen condition codes; guest CF/PF/ZF/SF/OF are read from the ABI state and memory-source forms side-exit; in 64-bit mode the default 32-bit form zero-extends the destination even when the condition is false
- ENDBR64 (`F3 0F 1E FA`) as AArch64 NOP when the guest CPUID profile does not advertise CET; other F3-prefixed instructions remain interpreter fallbacks

The translator stops before the first unsupported instruction and reports the exact guest-byte offset. Version 28 adds register-only CMOVcc (0F 40–4F) for all sixteen conditions using flag-neutral TBZ/TBNZ/B sequences over guest RFLAGS; 16-bit writes preserve upper 48 bits, 32-bit writes zero-extend regardless of the condition; when the condition is false, the previous low 32 bits are preserved and the upper 32 bits are cleared, 64-bit writes copy the full register, and memory operands remain interpreter side exits. Version 29 corrects CWD by extracting AX bit 15 into the reserved x16 scratch register, then merging only the low 16 bits into DX so the upper 48 bits of RDX are preserved. Version 17 adds register-only F6/F7 /2 NOT for byte, word, dword and qword registers; MVN plus bounded UBFM/BFI preserves x86 width and leaves flags unchanged. Version 11 added MOV r8, imm8 (B0-B7), including AH/CH/DH/BH selection without REX and REX.B-extended low-byte registers; the ARM64 BFI sequence preserves all bits outside the selected byte. Version 20 adds register-only byte XCHG (86 with ModRM mod=3), using x16 as the sole translator scratch register while preserving all non-byte register bits. Version 21 adds ENDBR64 (`F3 0F 1E FA`) as a NOP, matching the interpreter because guest CPUID does not advertise CET. Version 22 adds PAUSE (`F3 90`) as a flag-neutral NOP; other F3-prefixed forms remain unsupported. Version 24 adds CBW and CWD with sign-extension through the reserved x16 scratch register and BFI, preserving the upper 48 bits of RAX/RDX. Version 25 extends base/index/SIB LEA to full signed disp32 offsets, materializing values outside the AArch64 ADD-immediate range in x16 before a flag-neutral ADD. Version 26 admits the already-implemented 16-bit-prefixed CBW/CWD forms (66 98/99) through the AOT prefix gate; their existing sign-extension sequences are unchanged. Version 27 adds register-only MOVSXD r16/r32/r64 (0x63): 66 selects 16-bit with upper-bit preservation, the default form selects 32-bit, and REX.W selects 64-bit with sign extension; memory forms remain interpreter side exits. Version 18 adds register-only 16-bit MOVZX/MOVSX from r/m8 (66 0F B6/BE), preserving upper 48 destination bits with a UBFM/SBFM-to-BFI sequence. Version 16 adds register-only 16-bit XCHG (66-prefixed 87 and 90–97), preserving both upper 48-bit register halves using the reserved x16 scratch register. Version 15 adds register-only byte-immediate MOV (C6 /0). Version 14 adds register-only 16-bit MOV (66-prefixed 89/8B, B8–BF and C7 /0), preserving upper 48 destination bits with BFI; unsupported 16-bit opcodes and memory operands still side-exit. Version 13 adds register-only byte MOV (88/8A), using UBFM to select the source byte and BFI to preserve all destination bits outside the written byte. Memory forms continue to side-exit. Version 12 adds BSWAP (0F C8–CF), mapped to AArch64 REV W/X with REX.B register extension. Version 10 added CWDE/CDQE and CDQ/CQO; version 24 completes the 16-bit CBW/CWD forms. It does not currently emit guest memory accesses, arithmetic, guest control-flow branches, syscalls, privileged instructions, or SIMD. CMOVcc's local AArch64 test branches do not change guest control flow or guest flags. RIP-relative LEA uses the guest block RIP and signed disp32; address-size/segment overrides, memory-form XCHG still side-exit to the interpreter. Arithmetic flags therefore remain unchanged by translated blocks. ENDBR64 is translated as an AArch64 NOP to match the interpreter's legacy behavior; guest CPUID does not advertise CET, and all other F3-prefixed forms remain interpreter side-exits.

## ABI layout

All fields use the host's native little-endian layout. The C provider contains compile-time assertions for the structure sizes and the guest-register pointer offset.

### Guest state — 96 bytes on arm64

| Offset | Type | Field |
|---:|---|---|
| 0 | u32 | abi_version (must be 1) |
| 4 | u32 | struct_size (at least 96) |
| 8 | u64 pointer | gpr (16 guest registers) |
| 16 | u64 | rip |
| 24 | u64 | rflags |
| 32 | u64 | fs_base |
| 40 | u64 | gs_base |
| 48 | pointer | memory callback table |
| 56 | u64 | instruction_budget |
| 64 | u64 | instructions_executed |
| 72 | u64 | exit_rip |
| 80 | u64 | exit_address |
| 88 | u32 | exit_reason |
| 92 | u32 | reserved |

### Memory callbacks — 32 bytes on arm64

| Offset | Type | Field |
|---:|---|---|
| 0 | u32 | abi_version |
| 4 | u32 | struct_size |
| 8 | pointer | opaque guest-memory context |
| 16 | function pointer | bounded read callback |
| 24 | function pointer | bounded write callback |

The callbacks are part of the stable ABI, but the current translator does not emit guest memory operations. A callback must validate its complete range and return failure rather than exposing host pointers to guest code.

### Exit reasons

| Value | Meaning |
|---:|---|
| 0 | no exit recorded by generated code |
| 1 | unsupported guest instruction |
| 2 | truncated guest instruction |
| 3 | guest input window limit |
| 4 | instruction budget exhausted |
| 5 | translated output budget exhausted |
| 6 | end of supplied guest bytes |
| 7 | guest memory read fault |
| 8 | guest memory write fault |
| 9 | invalid ABI state |

The Swift adapter converts a normal generated-code return into the translator's stop reason, verifies exact RIP accounting, checks register/state pointers and restores the original guest registers if native invocation or validation fails.

## ARM64 block entry

The generated block is an ARM64 function receiving a pointer to KenranButoAOTGuestState in x0. Its prologue emits a BTI C landing instruction, saves the state pointer, loads the guest-register array, and maps guest registers 0–15 to host x0–x15. The epilogue stores all 16 guest registers back and returns. The translator is constrained not to use x16/x17 as guest registers.

The generated block may not call host functions or retain pointers into the Swift runtime. Memory callbacks are retained only for the synchronous invocation.

## Executable memory and JIT policy

iSteamAOTExecutableMemoryCreate accepts non-empty, four-byte-aligned code no larger than 1 MiB. It rounds the allocation to the system page size and reports the mapped size so the Swift cache accounts for real page-rounded allocations.

- Standard iOS JIT mode uses separate writable and executable aliases. The executable alias is sealed read/execute after code is copied.
- StikDebug/TXM mode obtains the executable region through the existing JIT breakpoint allocator and creates a separate writable alias.
- The provider rejects unknown protocols and unsupported platforms.
- iSteamAOTExecutableMemoryInvoke rechecks live JIT readiness immediately before every native block invocation. A failed check returns to the interpreter.
- Non-ARM64 and simulator builds report executable memory unavailable.

No writable-and-executable mapping is intentionally retained. Cache eviction and reset destroy the region through the matching VM or mmap release path.

## Interpreter cooperation

The interpreter probes the first instruction using its architectural 15-byte fetch window before it reads a larger block. A translated block is limited to the current guest page and the remaining run budget. After a normal side exit, the interpreter resumes at the exact reported RIP. Unsupported instructions are decoded by the interpreter; they are not skipped.

AOT is injected only at the Linux ELF launch boundary. Other guest-machine users keep the interpreter unless they explicitly provide an executor. When JIT is absent, the interpreter does not build or copy the AOT window.

## Cache and resource limits

The translation identity includes guest-code SHA-256, guest ABI, guest block RIP, translator version (currently 29), host architecture, CPU features, ABI version, and the instruction/input/output budgets. Cached artifacts are structurally validated and compared with a canonical translation before reuse. Cache I/O failure is an optimization miss, not an execution failure.

The executor is capped at 64 executable blocks and 16 MiB of page-rounded executable mappings. Translation is capped at 4,096 instructions, 65,536 guest bytes, and 1 MiB of emitted code. The interpreter currently supplies at most one 4 KiB guest page to a block.

## Verification

The ARM64 validation workflow compiles the C provider with warnings as errors, executes the ABI and register-preservation tests, verifies exact-RIP side exits, checks cache limits, and runs a static ELF through the hybrid interpreter/AOT path. These hosted tests are necessary but do not replace a signed physical-iPad build and a real guest boot.

Until physical-device evidence exists, the AOT path is classified as a validated implementation subset, not a complete operational emulator backend.
