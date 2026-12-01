import Foundation

final class KenranButoAOTExecutor: KenranButoAOTExecuting {
    private struct BlockKey: Hashable { let code:Data; let rip:UInt64; let budget:Int; let guestByteBudget:Int; let outputByteBudget:Int; let translatorVersion:String; let abiVersion:UInt32 }
    private let compiler:KenranButoAOTCompiler
    private let lock=NSLock()
    private var blocks:[BlockKey:KenranButoAOTExecutableBlock]=[:]
    private var order:[BlockKey]=[]
    private var executionCount=0
    private var cachedExecutableBytesStorage:UInt64=0
    private let maximumCachedBlocks=64
    private let maximumCachedExecutableBytes:UInt64=16*1024*1024
    private let guestABI="sysv-linux-x86_64"
    init(compiler:KenranButoAOTCompiler=KenranButoAOTCompiler()){self.compiler=compiler}
    var blocksExecuted:Int{lock.lock();defer{lock.unlock()};return executionCount}
    var cachedBlockCount:Int{lock.lock();defer{lock.unlock()};return blocks.count}
    var cachedExecutableBytes:UInt64{lock.lock();defer{lock.unlock()};return cachedExecutableBytesStorage}
    func refreshAvailability() -> Bool {
        if isAvailable { return true }
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let coordinator=JITCoordinator.shared
        if iSteamJITGetProtocolMode() == ISTEAM_JIT_PROTOCOL_STIKDEBUG,
           coordinator.hasGetTaskAllow,
           coordinator.isStikDebugJITSessionReady,
           iSteamAOTExecutableMemoryPrepare(),
           iSteamAOTExecutableMemoryIsPrepared() {
            return true
        }
        #endif
        invalidateAll()
        return false
    }
    var isAvailable: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let coordinator=JITCoordinator.shared
        let mode=iSteamJITGetProtocolMode()
        guard mode == ISTEAM_JIT_PROTOCOL_STANDARD || mode == ISTEAM_JIT_PROTOCOL_STIKDEBUG,
              coordinator.hasGetTaskAllow else { return false }
        if mode == ISTEAM_JIT_PROTOCOL_STIKDEBUG {
            return iSteamAOTExecutableMemoryIsPrepared()
        }
        return coordinator.isJITReady && iSteamAOTExecutableMemoryIsAvailable()
        #else
        return iSteamAOTExecutableMemoryIsAvailable()
        #endif
    }
    /// Reports whether the active host/JIT mode can activate AOT without
    /// allocating or preparing the TXM executable arena.
    var canActivate: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let coordinator=JITCoordinator.shared
        let mode=iSteamJITGetProtocolMode()
        guard coordinator.hasGetTaskAllow else { return false }
        if mode == ISTEAM_JIT_PROTOCOL_STIKDEBUG {
            return iSteamAOTExecutableMemoryIsPrepared()
                || coordinator.isStikDebugJITSessionReady
        }
        return mode == ISTEAM_JIT_PROTOCOL_STANDARD
            && coordinator.isJITReady
            && iSteamAOTExecutableMemoryIsAvailable()
        #else
        return iSteamAOTExecutableMemoryIsAvailable()
        #endif
    }
    func invalidateAll(){lock.lock();blocks.removeAll(keepingCapacity:true);order.removeAll(keepingCapacity:true);cachedExecutableBytesStorage=0;lock.unlock()}
    static func makeMemoryCallbacks(for memory:GuestMemory)->KenranButoAOTMemoryCallbacks{
        var c=KenranButoAOTMemoryCallbacks();c.abi_version=KenranButoAOTCompiler.executionABIVersion;c.struct_size=UInt32(MemoryLayout<KenranButoAOTMemoryCallbacks>.size)
        c.context=Unmanaged.passUnretained(memory).toOpaque();c.read_memory=readCallback;c.write_memory=writeCallback;return c
    }
    private typealias ReadCallback=@convention(c)(UnsafeMutableRawPointer?,UInt64,UnsafeMutableRawPointer?,Int)->Bool
    private typealias WriteCallback=@convention(c)(UnsafeMutableRawPointer?,UInt64,UnsafeRawPointer?,Int)->Bool
    private static let readCallback:ReadCallback={context,address,destination,length in
        guard let context,length>=0 else{return false};if length==0{return true};guard let destination else{return false}
        let memory=Unmanaged<GuestMemory>.fromOpaque(context).takeUnretainedValue()
        guard let data=memory.read(offset:address,length:length) else{return false}
        data.copyBytes(to:destination.assumingMemoryBound(to:UInt8.self),count:length);return true
    }
    private static let writeCallback:WriteCallback={context,address,source,length in
        guard let context,length>=0 else{return false};if length==0{return true};guard let source else{return false}
        let memory=Unmanaged<GuestMemory>.fromOpaque(context).takeUnretainedValue()
        return memory.write(Data(bytes:source,count:length),offset:address)
    }
    func execute(guestCode:Data,registers:inout [UInt64],rip:UInt64,rflags:UInt64,fsBase:UInt64,gsBase:UInt64,memory:GuestMemory,maximumInstructions:Int)->KenranButoAOTExecutionResult?{
        guard registers.count==16,!guestCode.isEmpty,maximumInstructions>0 else{return nil}
        guard isAvailable else{invalidateAll();return nil}
        let budget=min(maximumInstructions,4096)
        let key=BlockKey(code:guestCode,rip:rip,budget:budget,guestByteBudget:4096,outputByteBudget:1_048_576,translatorVersion:X86_64AOTTranslator.translatorVersion,abiVersion:KenranButoAOTCompiler.executionABIVersion)
        guard let block=executableBlock(for:key) else{return nil}
        let t=block.translation
        guard t.isValid(for:guestCode,maximumOutputBytes:key.outputByteBudget),t.guestBytesConsumed>0,t.instructionCount>0,t.instructionCount<=budget else{return nil}
        return registers.withUnsafeMutableBufferPointer{rb in
            let originalRegisters=Array(rb)
            guard let gpr=rb.baseAddress else{return nil};var callbacks=Self.makeMemoryCallbacks(for:memory)
            return withUnsafePointer(to:&callbacks){cb in
                var state=KenranButoAOTGuestState()
                guard iSteamAOTGuestStateInitialize(&state,gpr,rip,rflags,fsBase,gsBase,cb,UInt64(budget)) else{return nil}
                guard block.invoke(&state) else {
                    // The C invoke gate returns false only before calling the
                    // generated entry point (for example, JIT revocation).
                    // No guest instruction ran, so the interpreter may safely retry.
                    for index in rb.indices { rb[index]=originalRegisters[index] }
                    return nil
                }
                guard iSteamAOTGuestStateIsValid(&state),
                      state.abi_version==KENRAN_BUTO_AOT_ABI_VERSION,
                      state.struct_size>=UInt32(MemoryLayout<KenranButoAOTGuestState>.size),
                      state.gpr==gpr,state.memory==cb,
                      state.instruction_budget==UInt64(budget),
                      state.rip==rip,state.rflags==rflags,
                      state.fs_base==fsBase,state.gs_base==gsBase,
                      state.instructions_executed<=UInt64(budget),
                      state.instructions_executed<=UInt64(t.instructionCount),
                      state.exit_rip>=rip,
                      state.exit_rip-rip<=UInt64(t.guestBytesConsumed) else {
                    for index in rb.indices { rb[index]=originalRegisters[index] }
                    return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                }
                if state.exit_reason==0{
                    let (next,overflow)=rip.addingReportingOverflow(UInt64(t.guestBytesConsumed));guard !overflow else {
                        for index in rb.indices { rb[index]=originalRegisters[index] }
                        return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                    }
                    state.rip=next;state.exit_rip=next;state.instructions_executed=UInt64(t.instructionCount)
                    state.exit_reason=Self.exitCode(t.stopReason)
                }
                guard let reason=KenranButoAOTExitReason(rawValue:state.exit_reason) else {
                    for index in rb.indices { rb[index]=originalRegisters[index] }
                    return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                }
                if reason == .invalidState {
                    for index in rb.indices { rb[index]=originalRegisters[index] }
                    return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                }
                let count=Int(state.instructions_executed)
                guard count>=0&&count<=budget&&count<=t.instructionCount else {
                    for index in rb.indices { rb[index]=originalRegisters[index] }
                    return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                }
                let consumed:Int
                if reason == .memoryReadFault || reason == .memoryWriteFault {
                    let delta=state.exit_rip-rip
                    guard delta<=UInt64(t.guestBytesConsumed),delta<=UInt64(Int.max) else {
                        for index in rb.indices { rb[index]=originalRegisters[index] }
                        return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                    }
                    consumed=Int(delta)
                } else {
                    let (expected,overflow)=rip.addingReportingOverflow(UInt64(t.guestBytesConsumed))
                    guard !overflow,state.exit_rip==expected,state.exit_address==0,
                          state.instructions_executed==UInt64(t.instructionCount) else {
                        for index in rb.indices { rb[index]=originalRegisters[index] }
                        return KenranButoAOTExecutionResult(guestBytesConsumed: 0, instructionCount: 0, exitReason: .invalidState, exitRip: rip, exitAddress: 0)
                    }
                    consumed=t.guestBytesConsumed
                }
                lock.lock();executionCount+=1;lock.unlock()
                return KenranButoAOTExecutionResult(guestBytesConsumed:consumed,instructionCount:count,exitReason:reason,exitRip:state.exit_rip,exitAddress:state.exit_address)
            }
        }
    }
    private func executableBlock(for key:BlockKey)->KenranButoAOTExecutableBlock?{
        lock.lock();if let hit=blocks[key]{lock.unlock();return hit};lock.unlock()
        guard let result=try? compiler.compile(key.code,guestABI:guestABI,guestRIP:key.rip,maximumInstructions:key.budget,
                                               maximumGuestBytes:key.guestByteBudget,
                                               maximumOutputBytes:key.outputByteBudget),
              result.translation.isCacheable,
              result.translation.isValid(for:key.code,maximumOutputBytes:key.outputByteBudget),
              let candidate=try? KenranButoAOTExecutableBlock(translation:result.translation),
              candidate.allocatedBytes<=maximumCachedExecutableBytes else{return nil}
        lock.lock();if let hit=blocks[key]{lock.unlock();return hit}
        blocks[key]=candidate;order.append(key);cachedExecutableBytesStorage+=candidate.allocatedBytes
        while order.count>maximumCachedBlocks || cachedExecutableBytesStorage>maximumCachedExecutableBytes {
            let evicted=order.removeFirst()
            if let removed=blocks.removeValue(forKey:evicted){cachedExecutableBytesStorage=cachedExecutableBytesStorage>=removed.allocatedBytes ? cachedExecutableBytesStorage-removed.allocatedBytes:0}
        }
        lock.unlock();return candidate
    }
    private static func exitCode(_ reason:X86_64AOTTranslation.StopReason)->UInt32{
        switch reason{case .unsupportedInstruction:return 1;case .truncatedInstruction:return 2;case .inputLimit:return 3;case .instructionLimit:return 4;case .outputLimit:return 5;case .endOfInput:return 6;case .invalidBudget:return 9}
    }
}
private final class KenranButoAOTExecutableBlock{
    let translation:X86_64AOTTranslation
    let allocatedBytes:UInt64
    private let region:OpaquePointer
    init(translation:X86_64AOTTranslation)throws{
        guard !translation.machineCode.isEmpty,translation.machineCode.count.isMultiple(of:4),
              let code=Self.makeCode(translation),code.count<=1_048_576 else{
            throw NSError(domain:"KenranButoAOT",code:1,userInfo:[NSLocalizedDescriptionKey:"Invalid or oversized translated block."])
        }
        var error=[CChar](repeating:0,count:256)
        let created=code.withUnsafeBytes{bytes in error.withUnsafeMutableBufferPointer{message in
            iSteamAOTExecutableMemoryCreate(bytes.baseAddress,bytes.count,message.baseAddress,message.count)
        }}
        guard let created else{
            let detail=error.withUnsafeBufferPointer{$0.baseAddress.map{String(cString:$0)} ?? "AOT executable allocation failed."}
            throw NSError(domain:"KenranButoAOT",code:2,userInfo:[NSLocalizedDescriptionKey:detail])
        }
        let mappedBytes=iSteamAOTExecutableMemoryMappedSize(created)
        guard mappedBytes>0 else {
            iSteamAOTExecutableMemoryDestroy(created)
            throw NSError(domain:"KenranButoAOT",code:3,userInfo:[NSLocalizedDescriptionKey:"Unable to verify mapped executable memory size."])
        }
        region=created;self.translation=translation;allocatedBytes=UInt64(mappedBytes)
    }
    deinit{iSteamAOTExecutableMemoryDestroy(region)}
    func invoke(_ state:inout KenranButoAOTGuestState)->Bool{iSteamAOTExecutableMemoryInvoke(region,&state)}
    private static func load64(_ rt:Int,_ rn:Int,_ offset:Int)->UInt32{0xF9400000|(UInt32(offset/8)<<10)|(UInt32(rn)<<5)|UInt32(rt)}
    private static func store64(_ rt:Int,_ rn:Int,_ offset:Int)->UInt32{0xF9000000|(UInt32(offset/8)<<10)|(UInt32(rn)<<5)|UInt32(rt)}
    private static func append(_ words:[UInt32],to data:inout Data){for word in words{var le=word.littleEndian;withUnsafeBytes(of:&le){data.append(contentsOf:$0)}}}
    private static func makeCode(_ t:X86_64AOTTranslation)->Data?{
        var prologue:[UInt32]=[0xD503245F,0xAA0003F1,load64(16,17,8)] // BTI C; mov x17,x0; ldr x16,[x17,#8]
        for r in 0..<16{prologue.append(load64(r,16,r*8))}
        var epilogue:[UInt32]=[load64(16,17,8)];for r in 0..<16{epilogue.append(store64(r,16,r*8))};epilogue.append(0xD65F03C0)
        var data=Data();append(prologue,to:&data);data.append(t.machineCode);append(epilogue,to:&data);return data
    }
}
