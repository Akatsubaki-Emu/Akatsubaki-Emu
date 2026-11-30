import Foundation
import UIKit

enum JITMethod: String, CaseIterable {
    case waitForDebugger = "Wait for Debugger"
    case stikDebug = "StikDebug"
}

final class JITCoordinator {
    static let shared = JITCoordinator()
    private init() {}

    private weak var presentationController: UIViewController?
    private weak var activeAlert: UIAlertController?
    private var alertPresentationGeneration: UInt64 = 0
    private var onJITReady: (() -> Void)?
    private var onJITFailure: ((String) -> Void)?
    private var waitingForStikDebugReturn = false
    private var waitingForLocalDevVPN = false
    private var isRequestInProgress = false
    private var requestGeneration: UInt64 = 0
    private let localDevVPNCallbackTimeout: TimeInterval = 300
    private var readinessChecksRemaining = 0
    private var readinessCheckScheduled = false

    var selectedMethod: JITMethod {
        get {
            JITMethod(rawValue: UserDefaults.standard.string(forKey: "iSteam.jitMethod") ?? "") ?? .stikDebug
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "iSteam.jitMethod")
        }
    }

    var isRunningInLiveContainer: Bool {
        getenv("LC_HOME_PATH") != nil
    }

    var hasGetTaskAllow: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        return iSteamJITHasGetTaskAllow()
        #else
        return false
        #endif
    }

    var isStikDebugAvailable: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 17.4, *) {
            return true
        }
        #endif
        return false
    }

    private var stikDebugPairingInstructions: String {
        if #available(iOS 27.0, *) {
            return "StikDebug 3.2.2 or newer is required. In StikDebug, open Settings > Pair a Device > Pair iPhone or iPad to pair this device."
        }
        if #available(iOS 26.0, *) {
            return "Use StikDebug 3.2.2 or newer and import a current RPPairing file for this device."
        }
        return "Import a valid pairing file for this device into StikDebug."
    }

    var isJITProtocolSupported: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return iSteamJITIsSupported()
        }
        #endif
        return false
    }

    var isJITProtocolKnown: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return iSteamJITGetProtocolMode() >= 0
        }
        #endif
        return true
    }

    var isQEMUProtocolAvailable: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return isJITProtocolKnown
        }
        #endif
        return false
    }

    /// Explains why QEMU's JIT protocol cannot be used so the caller can report a useful TCI fallback reason.
    var unavailableReason: String {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return isJITProtocolKnown
                ? "The iOS 26 JIT protocol is unavailable on this device."
                : "Akatsubaki Emu cannot identify this device's iOS 26 JIT protocol."
        }
        return "The QEMU JIT protocol requires iOS 26 or later; the no-JIT TCI fallback may be used."
        #else
        return "QEMU JIT is only available on a physical iOS device; use the no-JIT TCI fallback."
        #endif
    }

    var isJITReady: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 17.4, *) {
            return iSteamJITIsReady()
        }
        #endif
        return false
    }

    /// Initial Kenran Butō arena preparation requires a live StikDebug attachment.
    /// Once prepared, the arena remains usable after the detach breakpoint returns.
    var isStikDebugJITSessionReady: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return isStikDebugAvailable
                && hasGetTaskAllow
                && isJITProtocolKnown
                && iSteamJITGetProtocolMode() == ISTEAM_JIT_PROTOCOL_STIKDEBUG
                && isJITReady
        }
        #endif
        return false
    }

    /// QEMU TCG requires the supported physical-device executable-memory handshake.
    var isQEMUJITReady: Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        return isStikDebugAvailable && hasGetTaskAllow && isQEMUProtocolAvailable && isJITReady
        #else
        return false
        #endif
    }

    func requestJIT(from controller: UIViewController?, onFailure: ((String) -> Void)? = nil, onReady: (() -> Void)? = nil) {
        guard !isRequestInProgress else {
            let message = "A JIT request is already in progress. Wait for it to finish before starting another."
            if let onFailure {
                onFailure(message)
            } else {
                if presentationController?.viewIfLoaded?.window == nil {
                    presentationController = controller
                }
                show(message, title: "JIT request in progress")
            }
            return
        }
        isRequestInProgress = true
        requestGeneration &+= 1
        presentationController = controller
        onJITReady = onReady
        onJITFailure = onFailure
        guard isStikDebugAvailable else {
            failRequest("StikDebug JIT requires iOS 17.4 or later on a physical iOS device.", title: "JIT unavailable")
            return
        }
        guard hasGetTaskAllow else {
            failRequest("This installation does not have the get-task-allow entitlement. Reinstall Akatsubaki Emu with a signing method that preserves this entitlement, then try again.", title: "JIT signing required")
            return
        }
        guard isJITProtocolKnown else {
            failRequest("Akatsubaki Emu cannot identify this device's iOS 26 JIT protocol. Update the app before starting a VM.", title: "JIT compatibility unknown")
            return
        }
        guard !isJITReady else {
            completeJITRequest()
            return
        }

        switch selectedMethod {
        case .waitForDebugger:
            waitingForStikDebugReturn = true
            readinessChecksRemaining = 30
            show("Waiting for a compatible debugger to attach. Return to Akatsubaki Emu after enabling JIT.", title: "Waiting for debugger")
            checkReadiness()
        case .stikDebug:
            enableLocalDevVPN()
        }
    }

    @discardableResult
    func handleCallback(_ url: URL) -> Bool {
        guard url.scheme == Bundle.main.bundleIdentifier, waitingForLocalDevVPN, isRequestInProgress else { return false }
        guard LocalDevVPNCallback.didConnect(url) else {
            failRequest(
                "LocalDevVPN reported that the tunnel did not connect. Check the VPN app's connection and permission, then retry.",
                title: "LocalDevVPN failed"
            )
            return true
        }
        waitingForLocalDevVPN = false
        let generation = requestGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.isRequestInProgress, self.requestGeneration == generation else { return }
            self.openStikDebug()
        }
        return true
    }

    func applicationDidBecomeActive() {
        guard isRequestInProgress, waitingForStikDebugReturn else { return }
        readinessChecksRemaining = max(readinessChecksRemaining, 30)
        checkReadiness()
    }

    private func enableLocalDevVPN() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            failRequest("Could not determine Akatsubaki Emu's bundle identifier.", title: "JIT request failed")
            return
        }
        guard let probeURL = URL(string: "localdevvpn://"),
              UIApplication.shared.canOpenURL(probeURL) else {
            failRequest("Install LocalDevVPN and open it once to configure its VPN profile. Akatsubaki Emu will then start the tunnel automatically when JIT is requested.", title: "LocalDevVPN required")
            return
        }

        var components = URLComponents()
        components.scheme = "localdevvpn"
        components.host = "enable"
        components.queryItems = [URLQueryItem(name: "scheme", value: bundleID)]
        guard let vpnURL = components.url else {
            failRequest("Could not create the LocalDevVPN activation URL.", title: "JIT request failed")
            return
        }

        waitingForLocalDevVPN = true
        let generation = requestGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + localDevVPNCallbackTimeout) { [weak self] in
            guard let self, self.isRequestInProgress, self.waitingForLocalDevVPN,
                  self.requestGeneration == generation else { return }
            self.failRequest(
                "LocalDevVPN did not return its activation callback within 5 minutes. Confirm its VPN profile is approved, then try again.",
                title: "LocalDevVPN timed out"
            )
        }
        UIApplication.shared.open(vpnURL, options: [:]) { [weak self] opened in
            guard let self, self.isRequestInProgress, self.waitingForLocalDevVPN,
                  self.requestGeneration == generation, !opened else { return }
            self.failRequest("LocalDevVPN could not be opened. Install it and approve its VPN configuration before requesting JIT.", title: "VPN unavailable")
        }
    }

    private func openStikDebug() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            failRequest("Could not determine Akatsubaki Emu's bundle identifier.", title: "JIT request failed")
            return
        }

        var components = URLComponents()
        components.scheme = "stikdebug"
        components.host = "enable-jit"
        var queryItems = [
            URLQueryItem(name: "bundle-id", value: bundleID),
            URLQueryItem(name: "pid", value: String(getpid()))
        ]
        if #available(iOS 26.0, *), isJITProtocolSupported {
            queryItems.append(URLQueryItem(name: "script-name", value: "universal.js"))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            failRequest("Could not create the StikDebug request URL.", title: "JIT request failed")
            return
        }

        waitingForStikDebugReturn = true
        readinessChecksRemaining = 30
        let generation = requestGeneration
        UIApplication.shared.open(url, options: [:]) { [weak self] opened in
            guard let self, self.isRequestInProgress, self.waitingForStikDebugReturn,
                  self.requestGeneration == generation, !opened else { return }
            self.failRequest("StikDebug could not be opened. Install StikDebug. \(self.stikDebugPairingInstructions)", title: "StikDebug unavailable")
        }
    }

    private func checkReadiness() {
        guard isRequestInProgress, waitingForStikDebugReturn, !readinessCheckScheduled else { return }
        if isJITReady {
            completeJITRequest()
            return
        }
        guard readinessChecksRemaining > 0 else {
            failRequest("JIT was not confirmed. Check that LocalDevVPN has started, \(stikDebugPairingInstructions) Developer Mode is enabled, and this app was signed with get-task-allow. If using LiveContainer, enable Use LiveContainer's Bundle ID. No emulation workload was started.", title: "JIT not confirmed")
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }

        readinessChecksRemaining -= 1
        readinessCheckScheduled = true
        let generation = requestGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isRequestInProgress, self.requestGeneration == generation else { return }
            self.readinessCheckScheduled = false
            self.checkReadiness()
        }
    }

    private func completeJITRequest() {
        isRequestInProgress = false
        requestGeneration &+= 1
        waitingForStikDebugReturn = false
        waitingForLocalDevVPN = false
        readinessChecksRemaining = 0
        readinessCheckScheduled = false
        let completion = onJITReady
        onJITReady = nil
        onJITFailure = nil
        alertPresentationGeneration &+= 1
        dismissActiveAlert { [weak self] in
            if let completion {
                completion()
            } else {
                self?.show("JIT is enabled for this process. You can now launch your emulation session.", title: "JIT ready")
            }
        }
    }

    private func failRequest(_ message: String, title: String) {
        isRequestInProgress = false
        requestGeneration &+= 1
        waitingForStikDebugReturn = false
        waitingForLocalDevVPN = false
        readinessChecksRemaining = 0
        readinessCheckScheduled = false
        let failure = onJITFailure
        onJITFailure = nil
        onJITReady = nil
        alertPresentationGeneration &+= 1
        dismissActiveAlert { [weak self] in
            if let failure {
                failure(message)
            } else {
                self?.show(message, title: title)
            }
        }
    }

    private func dismissActiveAlert(completion: (() -> Void)? = nil) {
        guard let alert = activeAlert else {
            completion?()
            return
        }
        activeAlert = nil
        guard alert.presentingViewController != nil else {
            completion?()
            return
        }
        alert.dismiss(animated: false, completion: completion)
    }

    private func show(_ message: String, title: String) {
        guard let controller = presentationController,
              controller.viewIfLoaded?.window != nil else { return }
        alertPresentationGeneration &+= 1
        let generation = alertPresentationGeneration
        dismissActiveAlert { [weak self, weak controller] in
            guard let self, self.alertPresentationGeneration == generation,
                  let controller, controller.viewIfLoaded?.window != nil else { return }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.activeAlert = alert
            controller.present(alert, animated: true)
        }
    }
}
