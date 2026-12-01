// SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
// SPDX-License-Identifier: GPL-2.0-only
import UIKit

final class LicensesViewController: UIViewController {
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "About & Licenses"
        view.backgroundColor = .systemBackground
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        let brand = UILabel()
        brand.text = "Copyright (c) 2026 Akatsubaki-Emu Contributors. Project-authored source is GPL-2.0-only, subject to separately identified third-party/mixed-provenance files. The Akatsubaki Emu name and custom artwork are All Rights Reserved."
        brand.font = .preferredFont(forTextStyle: .body)
        brand.numberOfLines = 0
        stack.addArrangedSubview(brand)
        addDocument("Project License & Brand Notice", name: "LICENSE")
        addDocument("Third-Party Notices & Attributions", name: "THIRD_PARTY_NOTICES.md")

        let heading = UILabel()
        heading.text = "Patched QEMU Source Code"
        heading.font = .preferredFont(forTextStyle: .title2)
        stack.addArrangedSubview(heading)
        let source = UIButton(type: .system)
        source.setTitle("Open Akatsubaki Emu source repository", for: .normal)
        source.titleLabel?.numberOfLines = 0
        source.contentHorizontalAlignment = .leading
        source.addAction(UIAction { _ in
            UIApplication.shared.open(URL(string: "https://github.com/Akatsubaki-Emu/Akatsubaki-Emu")!)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(source)
        let detail = UILabel()
        detail.text = "For a patched QEMU binary, use the exact matching source archive and manifest attached to its release. A repository link alone does not satisfy every GPLv2 Section 3 distribution obligation."
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        stack.addArrangedSubview(detail)
        let replay = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Replay Startup Credits"
        config.cornerStyle = .large
        replay.configuration = config
        replay.addAction(UIAction { [weak self] _ in
            let modal = UINavigationController(rootViewController: WelcomeCreditsViewController())
            modal.modalPresentationStyle = .fullScreen
            self?.present(modal, animated: true)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(replay)
    }

    private func addDocument(_ title: String, name: String) {
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .title2)
        stack.addArrangedSubview(heading)
        let text = UITextView()
        text.isEditable = false
        text.isSelectable = true
        text.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        text.backgroundColor = .secondarySystemBackground
        text.layer.cornerRadius = 10
        text.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        text.heightAnchor.constraint(equalToConstant: 340).isActive = true
        let url = name.hasSuffix(".md")
            ? Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
            : Bundle.main.url(forResource: "LICENSE", withExtension: nil)
        if let url {
            text.text = (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to read \(name)"
        } else {
            text.text = "Missing bundled resource: \(name)"
            text.textColor = .systemRed
        }
        stack.addArrangedSubview(text)
    }
}
