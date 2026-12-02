import Foundation
import UIKit
import UniformTypeIdentifiers

struct PluginPackageRecord: Codable {
    let id: UUID
    let identifier: String?
    let name: String
    let version: String?
    let fileName: String
    let importedAt: Date
    let validationStatus: String
    let detail: String
}

enum PluginPackageError: LocalizedError {
    case notAkatsubakiPackage
    case fileTooLarge
    case malformedArchive
    case unsupportedArchive
    case unsafeArchivePath(String)
    case archiveLimitsExceeded
    case missingManifest
    case invalidManifest(String)

    var errorDescription: String? {
        switch self {
        case .notAkatsubakiPackage: return "The selected file is not a ZIP-based .akatsubakiPI package."
        case .fileTooLarge: return "The package exceeds the 256 MiB import limit."
        case .malformedArchive: return "The ZIP central directory is missing or malformed."
        case .unsupportedArchive: return "The package uses an unsupported ZIP feature, encryption, or compression method."
        case .unsafeArchivePath(let path): return "The archive contains an unsafe or ambiguous path: \(path)"
        case .archiveLimitsExceeded: return "The archive exceeds the supported entry, size, or compression-ratio limits."
        case .missingManifest: return "The package must contain exactly one manifest.json at its root."
        case .invalidManifest(let reason): return "The package manifest is invalid: \(reason)"
        }
    }
}

/// Validates the ZIP container and its central-directory paths without extracting or executing payloads.
/// Packages remain quarantined until a full payload extractor and capability registry are available.
enum AkatsubakiPackageContainer {
    static let maximumArchiveBytes = 256 * 1024 * 1024
    private static let maximumEntries = 4096
    private static let maximumExpandedBytes: UInt64 = 512 * 1024 * 1024
    private static let maximumEntryBytes: UInt64 = 128 * 1024 * 1024
    private static let maximumCompressionRatio: UInt64 = 200

    struct Inspection {
        let manifest: [String: Any]?
        let manifestNeedsExtraction: Bool
    }

    static func inspect(_ data: Data) throws -> Inspection {
        guard data.count >= 22,
              data.count <= maximumArchiveBytes,
              data[0] == 0x50, data[1] == 0x4b else {
            throw PluginPackageError.notAkatsubakiPackage
        }

        let lowerBound = max(0, data.count - 65_557)
        var endRecord: Int?
        if data.count >= 22 {
            for offset in stride(from: data.count - 22, through: lowerBound, by: -1) {
                if read32(data, offset) == 0x06054b50 {
                    endRecord = offset
                    break
                }
            }
        }
        guard let end = endRecord,
              read16(data, end + 4) == 0,
              read16(data, end + 6) == 0,
              read16(data, end + 8) == read16(data, end + 10),
              read16(data, end + 10) != 0xffff else {
            throw PluginPackageError.malformedArchive
        }

        let entryCount = Int(read16(data, end + 10))
        let centralSize = UInt64(read32(data, end + 12))
        let centralOffset = UInt64(read32(data, end + 16))
        let commentLength = Int(read16(data, end + 20))
        guard entryCount > 0, entryCount <= maximumEntries,
              end + 22 + commentLength == data.count,
              centralOffset + centralSize <= UInt64(end),
              centralOffset + centralSize <= UInt64(data.count) else {
            throw PluginPackageError.archiveLimitsExceeded
        }

        var cursor = Int(centralOffset)
        let centralEnd = cursor + Int(centralSize)
        var paths = Set<String>()
        var expandedTotal: UInt64 = 0
        var manifest: [String: Any]?
        var manifestNeedsExtraction = false

        for _ in 0..<entryCount {
            guard cursor + 46 <= centralEnd, read32(data, cursor) == 0x02014b50 else {
                throw PluginPackageError.malformedArchive
            }
            let madeBy = read16(data, cursor + 4)
            let flags = read16(data, cursor + 8)
            let method = read16(data, cursor + 10)
            let compressed = UInt64(read32(data, cursor + 20))
            let expanded = UInt64(read32(data, cursor + 24))
            let nameLength = Int(read16(data, cursor + 28))
            let extraLength = Int(read16(data, cursor + 30))
            let commentSize = Int(read16(data, cursor + 32))
            let externalAttributes = read32(data, cursor + 38)
            let recordLength = 46 + nameLength + extraLength + commentSize
            guard cursor + recordLength <= centralEnd,
                  flags & 0x0001 == 0,
                  flags & 0x0040 == 0,
                  method == 0 || method == 8,
                  expanded <= maximumEntryBytes,
                  compressed <= UInt64(maximumArchiveBytes),
                  expandedTotal <= maximumExpandedBytes - min(expanded, maximumExpandedBytes),
                  expanded == 0 || (compressed > 0 && expanded <= compressed * maximumCompressionRatio) else {
                throw PluginPackageError.unsupportedArchive
            }
            guard let name = String(data: data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength)), encoding: .utf8),
                  !name.isEmpty,
                  !name.hasPrefix("/"),
                  !name.contains("\\"),
                  !name.contains("\0"),
                  !name.contains(":") else {
                throw PluginPackageError.unsafeArchivePath("invalid filename")
            }

            let isDirectory = name.hasSuffix("/")
            var components = name.split(separator: "/", omittingEmptySubsequences: false)
            if isDirectory { components.removeLast() }
            guard !components.isEmpty,
                  components.allSatisfy({ !$0.isEmpty }),
                  !components.contains(where: { $0 == "." || $0 == ".." }) else {
                throw PluginPackageError.unsafeArchivePath(name)
            }
            let normalized = name.lowercased()
            guard paths.insert(normalized).inserted else {
                throw PluginPackageError.unsafeArchivePath(name)
            }

            let hostOS = (madeBy >> 8) & 0xff
            let unixMode = (externalAttributes >> 16) & 0xffff
            if hostOS == 3 && (unixMode & 0xf000) == 0xa000 {
                throw PluginPackageError.unsafeArchivePath(name)
            }

            if name == "manifest.json" {
                guard !isDirectory else { throw PluginPackageError.missingManifest }
                if method == 8 {
                    manifestNeedsExtraction = true
                }
            }
            expandedTotal += expanded
            cursor += recordLength
        }

        guard cursor == centralEnd,
              paths.contains("manifest.json") else {
            throw PluginPackageError.missingManifest
        }

        // A compressed manifest requires a real ZIP inflater. Do not guess at its contents:
        // retain it in quarantine and make the UI state that activation is unavailable.
        if !manifestNeedsExtraction {
            guard let bytes = storedManifestBytes(data, centralOffset: Int(centralOffset), count: entryCount),
                  let object = try? JSONSerialization.jsonObject(with: bytes),
                  let dictionary = object as? [String: Any] else {
                throw PluginPackageError.invalidManifest("the stored root manifest could not be read as a JSON object")
            }
            guard let formatVersion = dictionary["formatVersion"] as? Int, formatVersion == 1,
                  let identifier = dictionary["identifier"] as? String, !identifier.isEmpty,
                  let name = dictionary["name"] as? String, !name.isEmpty,
                  let version = dictionary["version"] as? String, !version.isEmpty,
                  let minimumHostVersion = dictionary["minimumHostVersion"] as? String, !minimumHostVersion.isEmpty,
                  let entryKind = dictionary["entryKind"] as? String, !entryKind.isEmpty,
                  dictionary["capabilities"] is [String] else {
                throw PluginPackageError.invalidManifest("required version 1 fields are missing or invalid")
            }
            _ = (identifier, name, version, minimumHostVersion, entryKind)
            manifest = dictionary
        }

        return Inspection(manifest: manifest, manifestNeedsExtraction: manifestNeedsExtraction)
    }

    private static func storedManifestBytes(_ data: Data, centralOffset: Int, count: Int) -> Data? {
        var cursor = centralOffset
        for _ in 0..<count {
            guard cursor + 46 <= data.count, read32(data, cursor) == 0x02014b50 else { return nil }
            let method = read16(data, cursor + 10)
            let compressed = Int(read32(data, cursor + 20))
            let nameLength = Int(read16(data, cursor + 28))
            let extraLength = Int(read16(data, cursor + 30))
            let commentLength = Int(read16(data, cursor + 32))
            let localOffset = Int(read32(data, cursor + 42))
            guard cursor + 46 + nameLength + extraLength + commentLength <= data.count,
                  let name = String(data: data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength)), encoding: .utf8) else { return nil }
            if name == "manifest.json" {
                guard method == 0, localOffset >= 0, localOffset + 30 <= centralOffset,
                      read32(data, localOffset) == 0x04034b50,
                      read16(data, localOffset + 8) == method else { return nil }
                let localNameLength = Int(read16(data, localOffset + 26))
                let localExtraLength = Int(read16(data, localOffset + 28))
                let localNameStart = localOffset + 30
                let localNameEnd = localNameStart + localNameLength
                let start = localNameEnd + localExtraLength
                guard localNameEnd <= centralOffset,
                      start >= localNameEnd, start <= centralOffset,
                      let localName = String(data: data.subdata(in: localNameStart..<localNameEnd), encoding: .utf8),
                      localName == name,
                      compressed <= centralOffset - start else { return nil }
                return data.subdata(in: start..<(start + compressed))
            }
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return nil
    }

    private static func read16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func read32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) |
            (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) |
            (UInt32(data[offset + 3]) << 24)
    }
}

final class PluginPackageStore {
    static let shared = PluginPackageStore()
    private let fileManager = FileManager.default
    private let recordsFileName = "plugins.json"

    private var root: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Plugins", isDirectory: true)
    }

    private init() {}

    func allPackages() -> [PluginPackageRecord] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(recordsFileName)),
              let records = try? JSONDecoder().decode([PluginPackageRecord].self, from: data) else { return [] }
        return records.sorted { $0.importedAt > $1.importedAt }
    }

    @discardableResult
    func importPackage(at source: URL) throws -> PluginPackageRecord {
        guard source.pathExtension.caseInsensitiveCompare("akatsubakiPI") == .orderedSame else {
            throw PluginPackageError.notAkatsubakiPackage
        }
        return try ExternalDriveStore.shared.withAccess(to: source) { readableSource in
            let values = try readableSource.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= AkatsubakiPackageContainer.maximumArchiveBytes else {
                throw PluginPackageError.fileTooLarge
            }
            let data = try Data(contentsOf: readableSource, options: [.mappedIfSafe])
            let inspection = try AkatsubakiPackageContainer.inspect(data)
            let manifest = inspection.manifest
            let identifier = manifest?["identifier"] as? String
            let displayName = manifest?["name"] as? String ?? source.deletingPathExtension().lastPathComponent
            let version = manifest?["version"] as? String
            let detail = inspection.manifestNeedsExtraction
                ? "ZIP container checked. Manifest extraction and full package validation are pending; this package is quarantined."
                : "Manifest checked. Payload extraction, capability compatibility and licence review are pending; this package is quarantined."
            let record = PluginPackageRecord(
                id: UUID(),
                identifier: identifier,
                name: displayName,
                version: version,
                fileName: source.lastPathComponent,
                importedAt: Date(),
                validationStatus: "Quarantined — not activated",
                detail: detail
            )
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let packageDirectory = root.appendingPathComponent(record.id.uuidString, isDirectory: true)
            try fileManager.createDirectory(at: packageDirectory, withIntermediateDirectories: false)
            do {
                try data.write(to: packageDirectory.appendingPathComponent(source.lastPathComponent), options: .atomic)
                var records = allPackages()
                records.append(record)
                let encoded = try JSONEncoder().encode(records)
                try encoded.write(to: root.appendingPathComponent(recordsFileName), options: .atomic)
            } catch {
                try? fileManager.removeItem(at: packageDirectory)
                throw error
            }
            return record
        }
    }

    func remove(_ record: PluginPackageRecord) throws {
        let packageDirectory = root.appendingPathComponent(record.id.uuidString, isDirectory: true)
        if fileManager.fileExists(atPath: packageDirectory.path) {
            try fileManager.removeItem(at: packageDirectory)
        }
        let records = allPackages().filter { $0.id != record.id }
        try JSONEncoder().encode(records).write(to: root.appendingPathComponent(recordsFileName), options: .atomic)
    }
}

final class PluginLibraryViewController: UITableViewController, UIDocumentPickerDelegate {
    private var packages: [PluginPackageRecord] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Plugins"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 100
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(importPackage)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PluginPackage")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        packages = PluginPackageStore.shared.allPackages()
        tableView.reloadData()
        if packages.isEmpty {
            let empty = UILabel()
            empty.text = "No plugins imported. Tap + to choose a .akatsubakiPI package from Files."
            empty.textAlignment = .center
            empty.numberOfLines = 0
            empty.textColor = .secondaryLabel
            empty.layoutMargins = UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
            tableView.backgroundView = empty
        } else {
            tableView.backgroundView = nil
        }
    }

    @objc private func importPackage() {
        let packageType = UTType("com.akatsubaki-emu.plugin-package") ?? .zip
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [packageType, .zip], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var imported: [String] = []
        var failures: [String] = []
        for url in urls {
            do {
                let record = try PluginPackageStore.shared.importPackage(at: url)
                imported.append(record.name)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        packages = PluginPackageStore.shared.allPackages()
        tableView.reloadData()
        var message = imported.isEmpty ? "No packages were imported." : "Imported and quarantined: " + imported.joined(separator: ", ")
        if !failures.isEmpty { message += "\n\nRejected:\n" + failures.joined(separator: "\n") }
        let alert = UIAlertController(title: "Plugin package import", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        packages.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PluginPackage", for: indexPath)
        let package = packages[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = package.name + (package.version.map { " · \($0)" } ?? "")
        content.secondaryText = package.validationStatus + "\n" + package.detail
        content.secondaryTextProperties.numberOfLines = 0
        content.image = UIImage(systemName: "puzzlepiece.extension")
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let package = packages[indexPath.row]
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, completion in
            do {
                try PluginPackageStore.shared.remove(package)
                self?.packages = PluginPackageStore.shared.allPackages()
                self?.tableView.reloadData()
                completion(true)
            } catch {
                completion(false)
                let alert = UIAlertController(title: "Could not remove package", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self?.present(alert, animated: true)
            }
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }
}
