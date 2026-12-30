// SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
// SPDX-License-Identifier: GPL-2.0-only

import UIKit

class LegalNoticesViewController: UITableViewController {
    private struct Document {
        let title: String
        let path: String
        let url: URL
    }

    private var documents: [Document] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Legal & Open Source"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Replay Startup Credits",
            style: .plain,
            target: self,
            action: #selector(showStartupCredits)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "LegalDocument")
        tableView.tableFooterView = UIView()
        tableView.estimatedRowHeight = 64
        tableView.rowHeight = UITableView.automaticDimension
        tableView.tableHeaderView = makeLegalHeader()
        loadDocuments()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        documents.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "LegalDocument", for: indexPath)
        var configuration = cell.defaultContentConfiguration()
        let document = documents[indexPath.row]
        configuration.text = document.title
        configuration.secondaryText = document.path
        configuration.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = configuration
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let document = documents[indexPath.row]
#if os(iOS) || os(visionOS)
        if document.path.hasSuffix(".tar.gz") {
            let activity = UIActivityViewController(
                activityItems: [document.url],
                applicationActivities: nil
            )
            if let popover = activity.popoverPresentationController {
                popover.sourceView = tableView
                popover.sourceRect = tableView.rectForRow(at: indexPath)
            }
            present(activity, animated: true)
            return
        }
#endif
        do {
            let contents = try String(contentsOf: document.url, encoding: .utf8)
            navigationController?.pushViewController(
                LegalDocumentViewController(title: document.title, contents: contents),
                animated: true
            )
        } catch {
            let alert = UIAlertController(
                title: "Unable to open legal document",
                message: "The bundled document could not be read: \(document.path)",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func makeLegalHeader() -> UIView {
        let label = UILabel()
        label.text = """
        Copyright © 2026 Akatsubaki Emu contributors.

        Project-authored software is licensed under GNU GPL version 2 only, except for separately identified third-party and mixed-provenance files. You may copy, modify and redistribute this work under those terms. This software is provided without warranty.

        The Akatsubaki Emu name and project artwork are reserved and are not licensed under the GPL. Third-party components retain their own licences and notices. Select the project licence below to read the complete terms.
        """
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        let width = max(tableView.bounds.width, 320)
        label.frame = CGRect(x: 20, y: 12, width: width - 40, height: 0)
        label.sizeToFit()
        let header = UIView(frame: CGRect(x: 0, y: 0, width: width, height: label.frame.height + 24))
        header.addSubview(label)
        return header
    }

    private func loadDocuments() {
        let bundle = Bundle.main.bundleURL
        appendDocument("Project licence and warranty", path: "Legal/LICENSE", root: bundle)
        appendDocument(
            "GNU GPL-2.0-only",
            path: "Legal/Licenses/GPL-2.0-only.txt",
            root: bundle
        )
        appendDocument(
            "Reserved project branding and artwork",
            path: "Legal/Licenses/LicenseRef-AllRightsReserved.txt",
            root: bundle
        )
        appendDocument("Apache-2.0", path: "Legal/Licenses/Apache-2.0.txt", root: bundle)
        appendDocument(
            "Corresponding QEMU source archive information",
            path: "QEMU/Legal/Source/README.md",
            root: bundle
        )
        appendDocument(
            "Corresponding QEMU source archive manifest",
            path: "QEMU/Legal/Source/SOURCE-MANIFEST.txt",
            root: bundle
        )
        appendDocument(
            "LGPL linked-source closure manifest",
            path: "QEMU/Legal/Source/LGPL-SOURCE-MANIFEST.json",
            root: bundle
        )
#if os(iOS) || os(visionOS)
        appendDocument(
            "Share exact patched QEMU source archive",
            path: "QEMU/Legal/Source/qemu-10.0.12-utm-patched-source.tar.gz",
            root: bundle
        )
#endif
        appendDocument("Third-party notices", path: "Legal/THIRD_PARTY_NOTICES.md", root: bundle)

        let qemuLegal = bundle.appendingPathComponent("QEMU", isDirectory: true)
            .appendingPathComponent("Legal", isDirectory: true)
        appendDocument(
            "QEMU runtime licence review",
            path: "QEMU/Legal/license-review.md",
            root: bundle
        )
        appendDocument(
            "QEMU runtime licence manifest",
            path: "QEMU/Legal/license-manifest.json",
            root: bundle
        )
        appendDocument(
            "QEMU licence file inventory",
            path: "QEMU/Legal/license-files.txt",
            root: bundle
        )
        appendDocument(
            "QEMU SPDX summary",
            path: "QEMU/Legal/spdx-summary.txt",
            root: bundle
        )
        appendDocument(
            "QEMU GPL-2.0-only dependency policy",
            path: "QEMU/Legal/gpl2-distribution-policy.json",
            root: bundle
        )

        let thirdPartyRoot = qemuLegal.appendingPathComponent("ThirdParty", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: thirdPartyRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        while let url = enumerator.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let relative = String(url.path.dropFirst(thirdPartyRoot.path.count + 1))
            documents.append(
                Document(
                    title: url.lastPathComponent,
                    path: "QEMU/Legal/ThirdParty/\(relative)",
                    url: url
                )
            )
        }
    }

    @objc private func showStartupCredits() {
        let modal = UINavigationController(rootViewController: WelcomeCreditsViewController())
        modal.modalPresentationStyle = .fullScreen
        present(modal, animated: true)
    }

    private func appendDocument(_ title: String, path: String, root: URL) {
        let url = URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        documents.append(Document(title: title, path: path, url: url))
    }
}

private final class LegalDocumentViewController: UIViewController {
    private let contents: String

    init(title: String, contents: String) {
        self.contents = contents
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
#if os(tvOS)
        view.backgroundColor = .black
#else
        view.backgroundColor = .systemBackground
#endif

        let textView = UITextView()
#if !os(tvOS)
        textView.isEditable = false
#endif
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        textView.text = contents
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }
}
