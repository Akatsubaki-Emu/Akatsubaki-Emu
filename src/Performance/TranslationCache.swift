import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum SHA256Hex {
    private static let digits = Array("0123456789abcdef".utf8)

    static func encode<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 {
        var encoded = [UInt8]()
        encoded.reserveCapacity(digest.underestimatedCount * 2)
        for byte in digest {
            encoded.append(digits[Int(byte >> 4)])
            encoded.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    static func digest(_ data: Data) -> String {
#if canImport(CryptoKit)
        encode(CryptoKit.SHA256.hash(data: data))
#else
        encode(PortableSHA256.hash(data))
#endif
    }
}

#if !canImport(CryptoKit)
/// Dependency-free SHA-256 used by Linux host regression builds. Apple builds
/// continue to use CryptoKit's accelerated implementation.
private enum PortableSHA256 {
    private static let initialHash: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]

    private static let roundConstants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hash(_ data: Data) -> [UInt8] {
        var message = Array(data)
        let bitLength = UInt64(message.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        var hash = initialHash
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var words = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                words[index] = (UInt32(message[offset]) << 24)
                    | (UInt32(message[offset + 1]) << 16)
                    | (UInt32(message[offset + 2]) << 8)
                    | UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let x = words[index - 15]
                let y = words[index - 2]
                let sigma0 = rotateRight(x, by: 7) ^ rotateRight(x, by: 18) ^ (x >> 3)
                let sigma1 = rotateRight(y, by: 17) ^ rotateRight(y, by: 19) ^ (y >> 10)
                words[index] = words[index - 16] &+ sigma0 &+ words[index - 7] &+ sigma1
            }

            var a = hash[0]
            var b = hash[1]
            var c = hash[2]
            var d = hash[3]
            var e = hash[4]
            var f = hash[5]
            var g = hash[6]
            var h = hash[7]

            for index in 0..<64 {
                let sum1 = rotateRight(e, by: 6) ^ rotateRight(e, by: 11) ^ rotateRight(e, by: 25)
                let choose = (e & f) ^ ((~e) & g)
                let temp1 = h &+ sum1 &+ choose &+ roundConstants[index] &+ words[index]
                let sum0 = rotateRight(a, by: 2) ^ rotateRight(a, by: 13) ^ rotateRight(a, by: 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = sum0 &+ majority
                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            hash[0] &+= a
            hash[1] &+= b
            hash[2] &+= c
            hash[3] &+= d
            hash[4] &+= e
            hash[5] &+= f
            hash[6] &+= g
            hash[7] &+= h
        }

        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in hash {
            digest.append(UInt8((word >> 24) & 0xff))
            digest.append(UInt8((word >> 16) & 0xff))
            digest.append(UInt8((word >> 8) & 0xff))
            digest.append(UInt8(word & 0xff))
        }
        return digest
    }

    private static func rotateRight(_ value: UInt32, by amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}
#endif

struct TranslationCacheIdentity: Codable, Equatable {
    let guestCodeSHA256: String
    let guestArchitecture: String
    let translatorIdentifier: String
    let translatorVersion: String
    let hostArchitecture: String
    let cpuFeatures: [String]
    let guestABI: String

    init(guestCodeSHA256: String,
         guestArchitecture: String,
         translatorIdentifier: String,
         translatorVersion: String,
         hostArchitecture: String,
         cpuFeatures: [String],
         guestABI: String) {
        self.guestCodeSHA256 = guestCodeSHA256.lowercased()
        self.guestArchitecture = guestArchitecture
        self.translatorIdentifier = translatorIdentifier
        self.translatorVersion = translatorVersion
        self.hostArchitecture = hostArchitecture
        if cpuFeatures.count < 2 {
            self.cpuFeatures = cpuFeatures
        } else {
            self.cpuFeatures = Array(Set(cpuFeatures)).sorted()
        }
        self.guestABI = guestABI
    }

    var isValid: Bool {
        guestCodeSHA256.count == 64
            && guestCodeSHA256.allSatisfy(\.isHexDigit)
            && Self.validToken(guestArchitecture, maximum: 32)
            && Self.validToken(translatorIdentifier, maximum: 96)
            && Self.validToken(translatorVersion, maximum: 64)
            && Self.validToken(hostArchitecture, maximum: 32)
            && Self.validToken(guestABI, maximum: 96)
            && cpuFeatures.count <= 128
            && cpuFeatures.allSatisfy { Self.validToken($0, maximum: 64) }
    }

    private static func validToken(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum
            && value.unicodeScalars.allSatisfy {
                $0.isASCII && !CharacterSet.whitespacesAndNewlines.contains($0)
            }
    }
}

final class TranslationCache {
    struct Statistics: Equatable {
        let entryCount: Int
        let totalBytes: UInt64
    }

    private struct Entry: Codable {
        let schemaVersion: Int
        let identity: TranslationCacheIdentity
        let codeSHA256: String
        let code: Data
        let createdAt: Date
    }

    enum CacheError: LocalizedError {
        case invalidIdentity
        case emptyTranslation
        case translationTooLarge
        case unavailableDirectory

        var errorDescription: String? {
            switch self {
            case .invalidIdentity: return "The translation cache identity is incomplete or invalid."
            case .emptyTranslation: return "An empty translated-code artifact cannot be cached."
            case .translationTooLarge: return "The translated-code artifact exceeds the cache entry limit."
            case .unavailableDirectory: return "The translation cache directory is unavailable."
            }
        }
    }

    static let shared = TranslationCache()

    private static let schemaVersion = 1
    private static let defaultMaximumCodeBytes = 8 * 1024 * 1024
    private static let defaultMaximumEntryBytes = 12 * 1024 * 1024
    private static let defaultMaximumCacheBytes: UInt64 = 256 * 1024 * 1024
    private static let defaultMaximumEntries = 512

    private let fm: FileManager
    private let lock = NSLock()
    private let rootDirectory: URL?
    private let maximumCodeBytes: Int
    private let maximumEntryBytes: Int
    private let maximumCacheBytes: UInt64
    private let maximumEntries: Int

    private init() {
        let manager = FileManager.default
        fm = manager
        rootDirectory = manager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("iSteam/TranslationCache", isDirectory: true)
        maximumCodeBytes = Self.defaultMaximumCodeBytes
        maximumEntryBytes = Self.defaultMaximumEntryBytes
        maximumCacheBytes = Self.defaultMaximumCacheBytes
        maximumEntries = Self.defaultMaximumEntries
    }

    init(directory: URL, maximumCodeBytes: Int = TranslationCache.defaultMaximumCodeBytes,
         maximumEntryBytes: Int = TranslationCache.defaultMaximumEntryBytes,
         maximumCacheBytes: UInt64 = TranslationCache.defaultMaximumCacheBytes,
         maximumEntries: Int = TranslationCache.defaultMaximumEntries,
         fileManager: FileManager = .default) {
        fm = fileManager
        rootDirectory = directory.standardizedFileURL
        self.maximumCodeBytes = min(max(1, maximumCodeBytes), 64 * 1024 * 1024)
        self.maximumEntryBytes = min(max(self.maximumCodeBytes, maximumEntryBytes), 80 * 1024 * 1024)
        self.maximumCacheBytes = max(1, maximumCacheBytes)
        self.maximumEntries = max(1, maximumEntries)
    }

    var directory: URL {
        rootDirectory ?? fm.temporaryDirectory
            .appendingPathComponent("iSteam-TranslationCache", isDirectory: true)
    }

    func prepare() {
        lock.lock()
        defer { lock.unlock() }
        guard let url = try? ensureCacheDirectory() else {
            EmulationLog.shared.write("Translation cache unavailable")
            return
        }
        EmulationLog.shared.write("Translation cache: \(url.path)")
    }

    func path(for key: String) -> URL {
        let digest = SHA256Hex.digest(Data(key.utf8))
        return directory.appendingPathComponent(digest + ".translation", isDirectory: false)
    }

    func path(for identity: TranslationCacheIdentity) throws -> URL {
        guard identity.isValid else { throw CacheError.invalidIdentity }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let rootDirectory else { throw CacheError.unavailableDirectory }
        return rootDirectory.appendingPathComponent(
            Self.digest(try encoder.encode(identity)) + ".translation",
            isDirectory: false
        )
    }

    func load(_ identity: TranslationCacheIdentity) throws -> Data? {
        guard identity.isValid else { throw CacheError.invalidIdentity }
        lock.lock()
        defer { lock.unlock() }

        let file = try path(for: identity)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= maximumEntryBytes else {
            try? fm.removeItem(at: file)
            return nil
        }

        guard let rootDirectory else { throw CacheError.unavailableDirectory }
        let root = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let resolved = file.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootPrefix) else {
            try? fm.removeItem(at: file)
            return nil
        }

        do {
            let data = try Data(contentsOf: resolved, options: [.mappedIfSafe])
            let entry = try JSONDecoder().decode(Entry.self, from: data)
            guard entry.schemaVersion == Self.schemaVersion,
                  entry.identity == identity,
                  !entry.code.isEmpty,
                  entry.code.count <= maximumCodeBytes,
                  Self.digest(entry.code) == entry.codeSHA256 else {
                try? fm.removeItem(at: file)
                return nil
            }
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return entry.code
        } catch {
            try? fm.removeItem(at: file)
            return nil
        }
    }

    func store(_ translatedCode: Data, for identity: TranslationCacheIdentity) throws {
        guard identity.isValid else { throw CacheError.invalidIdentity }
        guard !translatedCode.isEmpty else { throw CacheError.emptyTranslation }
        guard translatedCode.count <= maximumCodeBytes else {
            throw CacheError.translationTooLarge
        }

        lock.lock()
        defer { lock.unlock() }

        let root = try ensureCacheDirectory()
        let file = try path(for: identity)
        let entry = Entry(
            schemaVersion: Self.schemaVersion,
            identity: identity,
            codeSHA256: Self.digest(translatedCode),
            code: translatedCode,
            createdAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(entry)
        guard encoded.count <= maximumEntryBytes else {
            throw CacheError.translationTooLarge
        }
        guard UInt64(encoded.count) <= maximumCacheBytes else {
            throw CacheError.translationTooLarge
        }
        try encoded.write(to: file, options: .atomic)
        do {
            try pruneCache(keeping: file, in: root)
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
    }

    func invalidate(_ identity: TranslationCacheIdentity) throws {
        lock.lock()
        defer { lock.unlock() }
        let file = try path(for: identity)
        if fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
    }

    func removeAll() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootDirectory else { throw CacheError.unavailableDirectory }
        guard fm.fileExists(atPath: root.path) else { return }
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey])
        guard rootValues.isDirectory == true else { throw CacheError.unavailableDirectory }
        guard let files = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { throw CacheError.unavailableDirectory }
        for case let file as URL in files where file.pathExtension == "translation" {
            try? fm.removeItem(at: file)
        }
    }

    func statistics() throws -> Statistics {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootDirectory else { throw CacheError.unavailableDirectory }
        guard fm.fileExists(atPath: root.path) else {
            return Statistics(entryCount: 0, totalBytes: 0)
        }
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey])
        guard rootValues.isDirectory == true else { throw CacheError.unavailableDirectory }
        guard let files = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { throw CacheError.unavailableDirectory }

        var count = 0
        var total: UInt64 = 0
        for case let file as URL in files where file.pathExtension == "translation" {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size >= 0 else { continue }
            count += 1
            let sum = total.addingReportingOverflow(UInt64(size))
            total = sum.overflow ? UInt64.max : sum.partialValue
        }
        return Statistics(entryCount: count, totalBytes: total)
    }

    private func ensureCacheDirectory() throws -> URL {
        guard let rootDirectory else { throw CacheError.unavailableDirectory }
        do {
            try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            let values = try rootDirectory.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { throw CacheError.unavailableDirectory }
            return rootDirectory
        } catch {
            throw CacheError.unavailableDirectory
        }
    }

    private func pruneCache(keeping newestFile: URL, in root: URL) throws {
        guard let files = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { throw CacheError.unavailableDirectory }

        var entries: [(url: URL, size: UInt64, modified: Date)] = []
        var total: UInt64 = 0
        for case let file as URL in files where file.pathExtension == "translation" {
            guard let values = try? file.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            ), values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
                continue
            }
            let bytes = UInt64(size)
            entries.append((file, bytes, values.contentModificationDate ?? .distantPast))
            let sum = total.addingReportingOverflow(bytes)
            total = sum.overflow ? UInt64.max : sum.partialValue
        }

        entries.sort {
            if $0.url == newestFile { return false }
            if $1.url == newestFile { return true }
            if $0.modified != $1.modified { return $0.modified < $1.modified }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
        while entries.count > maximumEntries || total > maximumCacheBytes {
            guard let oldest = entries.first, oldest.url != newestFile else { break }
            entries.removeFirst()
            try fm.removeItem(at: oldest.url)
            total = total >= oldest.size ? total - oldest.size : 0
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256Hex.digest(data)
    }
}
