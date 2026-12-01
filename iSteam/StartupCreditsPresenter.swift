// SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
// SPDX-License-Identifier: GPL-2.0-only
import UIKit

enum StartupCreditsPresenter {
    static func shouldPresent(defaults: UserDefaults = .standard,
                              arguments: [String] = ProcessInfo.processInfo.arguments,
                              environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let automated = environment["XCTestConfigurationFilePath"] != nil
            || environment["AKATSUBAKI_UI_TESTING"] == "1"
            || arguments.contains("-ui-testing")
            || arguments.contains("--ui-testing")
        return !automated && !defaults.bool(forKey: WelcomeCreditsViewController.acceptanceKey)
    }
    static func presentIfNeeded(from navigation: UINavigationController) {
        guard shouldPresent() else { return }
        DispatchQueue.main.async {
            guard navigation.presentedViewController == nil else { return }
            let modal = UINavigationController(rootViewController: WelcomeCreditsViewController())
            modal.modalPresentationStyle = .fullScreen
            navigation.present(modal, animated: false)
        }
    }
}
