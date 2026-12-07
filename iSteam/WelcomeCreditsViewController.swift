// SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
// SPDX-License-Identifier: GPL-2.0-only
import UIKit

final class WelcomeCreditsViewController: UIViewController {
    static let acceptanceKey = "hasAcceptedStartupCreditsV1"
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Welcome"
#if os(tvOS)
        view.backgroundColor = .black
#else
        view.backgroundColor = .systemBackground
#endif
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        ])
        let titleLabel = label("Akatsubaki Emu", .title1)
        titleLabel.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title1).pointSize, weight: .bold)
        titleLabel.textAlignment = .center
        stack.addArrangedSubview(titleLabel)
        let copyright = label("Copyright (c) 2026 Akatsubaki-Emu Contributors", .subheadline)
        copyright.textColor = .secondaryLabel
        copyright.textAlignment = .center
        stack.addArrangedSubview(copyright)

        addHeading("Project licence & brand notice")
        stack.addArrangedSubview(label("Project-authored source code is licensed under GNU General Public License version 2 only (GPL-2.0-only), except for files with separately recorded third-party or mixed provenance. The “Akatsubaki Emu” name, custom icons, logos and artwork are All Rights Reserved and are not licensed under the GPL.", .body))
        stack.addArrangedSubview(label("Third-party components retain their own licences. The credits distinguish runtime/build inputs from reference-only projects; listing a project does not imply its source is bundled.", .footnote, secondary: true))

        addHeading("Open-source credits")
        let credits = [
            ("QEMU — GPL-2.0-only*", "Virtualization and emulation runtime; file-level licence notices apply."),
            ("UTM — Apache-2.0", "Pinned QEMU build and packaging inputs; UTM-authored material retains its own licence. The app-side native bridge is independently authored by Akatsubaki."),
            ("FEX-Emu / FEXCore — MIT", "ARM64/x86-64 translation research and build inputs; no engine source bundled."),
            ("Box64 — MIT", "x86-64 compatibility-runtime research; no engine source bundled."),
            ("DroidDeck — GPL-3.0-only", "Interface/library reference only; no upstream source copied."),
            ("StikDebug — AGPL-3.0-only", "Optional external iOS JIT activation reference; not bundled."),
            ("StikJIT — MPL-2.0", "Optional external JIT workflow reference; not bundled."),
            ("MeloNX — upstream terms apply", "Conceptual Apple-platform emulation reference; no code copied.")
        ]
        for (name, detail) in credits {
            let row = UIStackView()
            row.axis = .vertical
            row.spacing = 3
            row.addArrangedSubview(label(name, .headline))
            row.addArrangedSubview(label(detail, .footnote, secondary: true))
            stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(label("*QEMU licensing is file-specific; see the exact matching source manifest and bundled upstream notices.", .caption1, secondary: true))

        let full = button("View Full Licenses & Source Info")
        full.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(LicensesViewController(), animated: true)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(full)
        let proceed = button("Continue")
        proceed.addAction(UIAction { [weak self] _ in
            UserDefaults.standard.set(true, forKey: Self.acceptanceKey)
            self?.dismiss(animated: true)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(proceed)
    }

    private func label(_ text: String, _ style: UIFont.TextStyle, secondary: Bool = false) -> UILabel {
        let result = UILabel()
        result.text = text
        result.font = .preferredFont(forTextStyle: style)
        result.adjustsFontForContentSizeCategory = true
        result.textColor = secondary ? .secondaryLabel : .label
        result.numberOfLines = 0
        return result
    }
    private func addHeading(_ text: String) {
        let heading = label(text, .title3)
        heading.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold)
        stack.addArrangedSubview(heading)
    }
    private func button(_ title: String) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .large
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return button
    }
}
