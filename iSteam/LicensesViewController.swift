// SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
// SPDX-License-Identifier: GPL-2.0-only
import UIKit

/// Settings-facing name for the shared legal documents and credits screen.
final class LicensesViewController: LegalNoticesViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "About & Licenses"
    }
}
