import UIKit
import SwiftUI

final class SettingsViewController: UITableViewController {
    private let jitMethods = JITMethod.allCases
    private let vmModes = VMExecutionMode.allCases
    private let accelerators = VMAccelerationBackend.allCases
    private let resolutions = DisplayResolution.allCases
    private let frameRates = DisplayFrameRate.allCases
    private let vrModes = VRDisplayMode.allCases

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Legal",
            style: .plain,
            target: self,
            action: #selector(showLicenses)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Setting")
        tableView.tableFooterView = UIView()
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
#if os(iOS)
        return 14
#else
        return 11
#endif
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return vmModes.count
        case 1: return accelerators.count
        case 2: return resolutions.count
        case 3: return frameRates.count
        case 4: return vrModes.count + 2
        case 5: return jitMethods.count + 1
        case 6, 7, 8, 9, 10, 11, 13: return 1
#if os(iOS)
        case 12: return AkatsubakiAppIcon.allCases.count
#endif
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let sections = ["Windows Runtime", "VM / Hypervisor", "Resolution", "Display / FPS", "VR / Input", "JIT", "Diagnostics", "Performance", "Android Experiment", "Device Compatibility", "DroidDeck Port", "Experiments", "App Icon", "About & Licenses"]
        return sections.indices.contains(section) ? sections[section] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Setting", for: indexPath)
        var c = cell.defaultContentConfiguration()
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.isUserInteractionEnabled = true
        cell.textLabel?.textColor = .label

        switch indexPath.section {
        case 0:
            let mode = vmModes[indexPath.row]
            c.text = mode.rawValue; c.secondaryText = mode.detail
            cell.accessoryType = RuntimeSettings.shared.vmMode == mode ? .checkmark : .none
        case 1:
            let mode = accelerators[indexPath.row]
            c.text = mode.rawValue
            c.secondaryText = mode.detail
            if mode.isAvailable {
                cell.accessoryType = RuntimeSettings.shared.acceleration == mode ? .checkmark : .none
            } else {
                c.textProperties.color = .secondaryLabel
                c.secondaryTextProperties.color = .tertiaryLabel
                cell.isUserInteractionEnabled = false
            }
        case 2:
            let mode = resolutions[indexPath.row]
            c.text = mode == .custom ? "Custom (\(RuntimeSettings.shared.customWidth) × \(RuntimeSettings.shared.customHeight))" : mode.rawValue
            c.secondaryText = mode.detail
            cell.accessoryType = RuntimeSettings.shared.resolution == mode ? .checkmark : .none
        case 3:
            let rate = frameRates[indexPath.row]
            c.text = rate.rawValue; c.secondaryText = rate.detail
            cell.accessoryType = RuntimeSettings.shared.frameRate == rate ? .checkmark : .none
        case 4:
            if indexPath.row < vrModes.count {
                let mode = vrModes[indexPath.row]
                c.text = mode.rawValue; c.secondaryText = mode.detail
                cell.accessoryType = VRSettings.shared.mode == mode ? .checkmark : .none
            } else if indexPath.row == vrModes.count {
                c.text = "Pointer lock / relative look"
                c.secondaryText = "Allow relative look input"
                cell.accessoryView = makeSwitch(isOn: VRSettings.shared.pointerLockEnabled, action: #selector(togglePointerLock(_:)))
            } else {
                c.text = "Virtual touchscreen gamepad"
                c.secondaryText = "Show on the display"
                cell.accessoryView = makeSwitch(isOn: VRSettings.shared.touchGamepadEnabled, action: #selector(toggleTouchGamepad(_:)))
            }
        case 5:
            if indexPath.row < jitMethods.count {
                let method = jitMethods[indexPath.row]
                c.text = method.rawValue
                c.secondaryText = method == .stikDebug
                    ? "Automatically start LocalDevVPN, then request JIT for this process with StikDebug."
                    : "Wait for a compatible debugger to attach."
                cell.accessoryType = JITCoordinator.shared.selectedMethod == method ? .checkmark : .none
            } else {
                c.text = "Request JIT"
                c.secondaryText = "Open the selected JIT helper for this app."
                cell.accessoryType = .disclosureIndicator
            }
        case 6:
            c.text = "Crash Log"; c.secondaryText = "View saved crash information"
            cell.accessoryType = .disclosureIndicator
        case 7:
            c.text = "Performance Diagnostics"; c.secondaryText = PerformanceManager.shared.summary
            cell.accessoryType = .disclosureIndicator
        case 8:
            c.text = "Enable Android guest experiment"
            c.secondaryText = "Experimental UI flag only. Android boot/runtime support is not integrated."
            cell.accessoryView = makeSwitch(isOn: UserDefaults.standard.bool(forKey: "iSteam.androidExperiment"), action: #selector(toggleAndroidExperiment(_:)))
        case 9:
            c.text = "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)"
            c.secondaryText = "Hypervisor.framework is unavailable to ordinary iOS apps. QEMU uses JIT when ready and falls back to the bundled standard TCI bytecode interpreter when JIT is unavailable. Standard TCI is slower than JIT and does not require executable-memory entitlements; physical-device guest boot remains unverified. macOS guest boot is disabled on iOS."
            c.secondaryTextProperties.numberOfLines = 0
        case 10:
            c.text = "DroidDeck feature status"
            c.secondaryText = "See which library, controller, storage, XR and guest-runtime features are implemented, partial or unavailable."
            cell.accessoryType = .disclosureIndicator
        case 11:
            c.text = "Add Anything"
            c.secondaryText = "Request a custom capability for this app's App ID"
            cell.accessoryType = .disclosureIndicator
#if os(iOS)
        case 12:
            let icon = AkatsubakiAppIcon.allCases[indexPath.row]
            c.text = icon.title
            c.secondaryText = icon.detail
            cell.accessoryType = currentAppIconName == icon.rawValue ? .checkmark : .none
#endif
        case 13:
            c.text = "Credits & Open-Source Licenses"
            c.secondaryText = "Project licence, third-party notices and source availability"
            cell.accessoryType = .disclosureIndicator
        default:
            break
        }
        cell.contentConfiguration = c
        return cell
    }

    @objc private func showLicenses() {
        let controller = LicensesViewController()
        if let navigationController {
            navigationController.pushViewController(controller, animated: true)
        } else {
            present(UINavigationController(rootViewController: controller), animated: true)
        }
    }

    private func makeSwitch(isOn: Bool, action: Selector) -> UISwitch {
        let control = UISwitch()
        control.isOn = isOn
        control.addTarget(self, action: action, for: .valueChanged)
        return control
    }

    @objc private func togglePointerLock(_ sender: UISwitch) {
        VRSettings.shared.pointerLockEnabled = sender.isOn
    }

    @objc private func toggleTouchGamepad(_ sender: UISwitch) {
        VRSettings.shared.touchGamepadEnabled = sender.isOn
    }

    @objc private func toggleAndroidExperiment(_ sender: UISwitch) {
        UserDefaults.standard.set(sender.isOn, forKey: "iSteam.androidExperiment")
        let alert = UIAlertController(title: sender.isOn ? "Android experiment enabled" : "Android experiment disabled",
                                      message: sender.isOn ? "This enables the experimental Android setting only. It does not add an Android emulator or make Android images bootable yet." : "Android experimental UI is disabled.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            RuntimeSettings.shared.vmMode = vmModes[indexPath.row]
            UserDefaults.standard.set(vmModes[indexPath.row].rawValue, forKey: "iSteam.lastVMMode")
            tableView.reloadSections(IndexSet(integer: 0), with: .automatic)
        case 1:
            let mode = accelerators[indexPath.row]
            guard mode.isAvailable else { return }
            RuntimeSettings.shared.acceleration = mode
            tableView.reloadSections(IndexSet(integer: 1), with: .automatic)
        case 2:
            let mode = resolutions[indexPath.row]
            if mode == .custom { showCustomResolutionEditor() }
            else { RuntimeSettings.shared.resolution = mode; tableView.reloadSections(IndexSet(integer: 2), with: .automatic) }
        case 3:
            let mode = frameRates[indexPath.row]
            if mode == .custom { showCustomFPSEditor() }
            else { RuntimeSettings.shared.frameRate = mode; tableView.reloadSections(IndexSet(integer: 3), with: .automatic) }
        case 4:
            guard indexPath.row < vrModes.count else { return }
            VRSettings.shared.mode = vrModes[indexPath.row]
            tableView.reloadSections(IndexSet(integer: 4), with: .automatic)
        case 5:
            if indexPath.row < jitMethods.count {
                JITCoordinator.shared.selectedMethod = jitMethods[indexPath.row]
                tableView.reloadSections(IndexSet(integer: 5), with: .automatic)
            } else {
                JITCoordinator.shared.requestJIT(from: self)
            }
        case 6:
            navigationController?.pushViewController(CrashLogViewController(), animated: true)
        case 7:
            let alert = UIAlertController(title: "Performance", message: PerformanceManager.shared.detailedSummary, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        case 10:
            navigationController?.pushViewController(DroidDeckPortStatusViewController(), animated: true)
        case 13:
            navigationController?.pushViewController(LicensesViewController(), animated: true)
        case 11:
#if os(iOS)
            navigationController?.pushViewController(UIHostingController(rootView: ExperimentsView()), animated: true)
#endif
#if os(iOS)
        case 12:
            applyAppIcon(AkatsubakiAppIcon.allCases[indexPath.row])
#endif
        default:
            break
        }
    }

#if os(iOS)
    private var currentAppIconName: String {
        UIApplication.shared.alternateIconName
            ?? (Bundle.main.object(forInfoDictionaryKey: "AkatsubakiPrimaryIconName") as? String
                ?? AkatsubakiAppIcon.defaultIcon.rawValue)
    }

    private func applyAppIcon(_ icon: AkatsubakiAppIcon) {
        guard UIApplication.shared.supportsAlternateIcons else {
            let alert = UIAlertController(title: "Alternate icons unavailable", message: "This installation does not support changing its app icon.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let primaryName = Bundle.main.object(forInfoDictionaryKey: "AkatsubakiPrimaryIconName") as? String
            ?? AkatsubakiAppIcon.defaultIcon.rawValue
        let alternateName = icon.rawValue == primaryName ? nil : icon.rawValue
        UIApplication.shared.setAlternateIconName(alternateName) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let alert = UIAlertController(title: "Couldn't change app icon", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
                self.tableView.reloadSections(IndexSet(integer: 12), with: .automatic)
            }
        }
    }
#endif

    private func showCustomFPSEditor() {
        let alert = UIAlertController(title: "Custom FPS", message: "Choose a target between 24 and 120 FPS.", preferredStyle: .alert)
        alert.addTextField { field in field.placeholder = "FPS (24–120)"; field.keyboardType = .numberPad; field.text = "\(RuntimeSettings.shared.customFPS)" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert] _ in
            guard let text = alert?.textFields?.first?.text, let value = Int(text), (24...120).contains(value) else {
                let error = UIAlertController(title: "Invalid FPS", message: "Enter a number from 24 to 120.", preferredStyle: .alert)
                error.addAction(UIAlertAction(title: "OK", style: .default)); self?.present(error, animated: true); return
            }
            RuntimeSettings.shared.customFPS = value
            RuntimeSettings.shared.frameRate = .custom
            self?.tableView.reloadSections(IndexSet(integer: 3), with: .automatic)
        })
        present(alert, animated: true)
    }

    private func showCustomResolutionEditor() {
        let framebufferLimit = 64 * 1024 * 1024
        let alert = UIAlertController(
            title: "Custom Resolution",
            message: "Width 320–8192; height 240–8192; framebuffer up to 64 MiB.",
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = "Width"; $0.keyboardType = .numberPad; $0.text = "\(RuntimeSettings.shared.customWidth)" }
        alert.addTextField { $0.placeholder = "Height"; $0.keyboardType = .numberPad; $0.text = "\(RuntimeSettings.shared.customHeight)" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert] _ in
            guard let self, let alert,
                  let w = Int(alert.textFields?[0].text ?? ""), let h = Int(alert.textFields?[1].text ?? ""),
                  (320...8192).contains(w), (240...8192).contains(h),
                  UInt64(w) * UInt64(h) * 4 <= UInt64(framebufferLimit) else {
                self?.showInvalidResolutionAlert(); return
            }
            RuntimeSettings.shared.customWidth = w
            RuntimeSettings.shared.customHeight = h
            RuntimeSettings.shared.resolution = .custom
            self.tableView.reloadSections(IndexSet(integer: 2), with: .automatic)
        })
        present(alert, animated: true)
    }

    private func showInvalidResolutionAlert() {
        let alert = UIAlertController(title: "Invalid Resolution", message: "Use width 320–8192 and height 240–8192, with a framebuffer no larger than 64 MiB.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

#if os(iOS)
private enum AkatsubakiAppIcon: String, CaseIterable {
    case defaultIcon = "AkatsubakiDefault"
    case haloPetals = "AkatsubakiHaloPetals"
    case petals = "AkatsubakiPetals"
    case simple = "AkatsubakiSimple"

    var title: String {
        switch self {
        case .defaultIcon: return "Default"
        case .haloPetals: return "Halo Petals"
        case .petals: return "Petals"
        case .simple: return "Simple"
        }
    }

    var detail: String {
        switch self {
        case .defaultIcon: return "Original Akatsubaki Emu icon"
        case .haloPetals: return "Halo and layered petals design"
        case .petals: return "Petal-accented design"
        case .simple: return "Minimal Akatsubaki Emu icon"
        }
    }
}
#endif
