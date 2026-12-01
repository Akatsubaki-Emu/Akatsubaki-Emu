import UIKit

final class ConsoleViewController: UIViewController {
    private let game: GameEntry
    private let textView = UITextView()
    private let inputField = UITextField()
    private let fpsLabel = UILabel()

    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var frameCount = 0
    private var logObserver: NSObjectProtocol?

    init(game: GameEntry) {
        self.game = game
        super.init(nibName: nil, bundle: nil)
        title = game.name
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        fpsLabel.translatesAutoresizingMaskIntoConstraints = false
        fpsLabel.textColor = .white
        fpsLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        fpsLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        fpsLabel.textAlignment = .center
        fpsLabel.text = "UI FPS: --"
        fpsLabel.layer.cornerRadius = 8
        fpsLabel.clipsToBounds = true

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.textColor = .white
        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)

        if #available(iOS 17.0, *) {
            view.keyboardLayoutGuide.usesBottomSafeArea = true
        }
        view.keyboardLayoutGuide.followsUndockedKeyboard = true
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputField.borderStyle = .roundedRect
        inputField.textColor = .white
        inputField.backgroundColor = UIColor(white: 0.12, alpha: 1)
        inputField.attributedPlaceholder = NSAttributedString(
            string: "Type guest input and press Send",
            attributes: [.foregroundColor: UIColor.lightGray]
        )
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.returnKeyType = .send
        inputField.addTarget(self, action: #selector(submitGuestInput), for: .editingDidEndOnExit)

        view.addSubview(textView)
        view.addSubview(inputField)
        view.addSubview(fpsLabel)

        NSLayoutConstraint.activate([
            fpsLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            fpsLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            fpsLabel.widthAnchor.constraint(equalToConstant: 90),
            fpsLabel.heightAnchor.constraint(equalToConstant: 30),

            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            textView.bottomAnchor.constraint(equalTo: inputField.topAnchor, constant: -8),

            inputField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            inputField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            inputField.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            inputField.heightAnchor.constraint(equalToConstant: 42)
        ])

        startFrameMonitor()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Stop",
            style: .plain,
            target: self,
            action: #selector(stopGuest)
        )

        textView.text = """
        Akatsubaki Emu
        ======

        Game:
        \(game.name)

        Executable:
        \(game.executablePath)

        Working directory:
        \(game.workingDirectory)

        Backend:
        Runtime router

        Display:
        Guest stdout/stderr text console; graphical rendering is not connected.

        Scope:
        Linux static ELF bring-up is supported by the diagnostic interpreter.
        Windows PE still requires a verified compatibility backend.
        """

        logObserver = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let message = notification.userInfo?["message"] as? String else { return }
            let stdoutPrefix = "[guest stdout] "
            let stderrPrefix = "[guest stderr] "
            if message.hasPrefix(stdoutPrefix) {
                self?.appendGuestOutput(String(message.dropFirst(stdoutPrefix.count)))
            } else if message.hasPrefix(stderrPrefix) {
                self?.appendGuestOutput("[stderr] " + String(message.dropFirst(stderrPrefix.count)))
            }
        }

        let executable = URL(fileURLWithPath: game.executablePath)
        let workingDirectory = URL(fileURLWithPath: game.workingDirectory)
        let accepted = GameLauncher.shared.launch(
            executable: executable,
            workingDirectory: workingDirectory,
            arguments: game.launchArguments
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.exited(let status)):
                self.appendStatus("\n\nGuest process exited with status \(status).")
            case .success(.halted):
                self.appendStatus("\n\nGuest process halted.")
            case .success(.interrupted):
                self.appendStatus("\n\nGuest process stopped.")
            case .success(let exit):
                self.appendStatus("\n\nGuest process stopped: \(exit)")
            case .failure(let error):
                self.appendStatus("\n\nGuest launch failed: \(error.localizedDescription)")
            }
        }
        if accepted {
            GameStore.shared.recordLaunchAccepted(id: game.id)
            appendStatus("\n\nGuest launch accepted.")
        } else {
            appendStatus("\n\nNo verified runtime accepted this executable. See the emulation log.")
        }
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
    }

    private func appendGuestOutput(_ output: String) {
        guard !output.isEmpty else { return }
        textView.text.append(output)
        let maximumConsoleCharacters = 128 * 1024
        if textView.text.utf16.count > maximumConsoleCharacters {
            textView.text = String(textView.text.suffix(maximumConsoleCharacters))
        }
        textView.scrollRangeToVisible(NSRange(location: textView.text.utf16.count, length: 0))
    }

    private func appendStatus(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.textView.text.append(message)
        }
    }

    @objc private func submitGuestInput() {
        guard let text = inputField.text, !text.isEmpty else { return }
        let line = text.hasSuffix("\n") ? text : text + "\n"
        let bytes = Data(line.utf8)
        let accepted = LinuxELFRuntime.shared.sendStandardInput(bytes)
        if accepted == bytes.count {
            inputField.text = ""
        } else {
            appendStatus("\n[console] Guest input is unavailable or the input queue is full.")
        }
        inputField.becomeFirstResponder()
    }

    @objc private func stopGuest() {
        LinuxELFRuntime.shared.stop()
    }

    private func startFrameMonitor() {
        displayLink = CADisplayLink(
            target: self,
            selector: #selector(displayLinkTick(_:))
        )

        if #available(iOS 15.0, *) {
            displayLink?.preferredFrameRateRange = CAFrameRateRange(
                minimum: 24,
                maximum: 60,
                preferred: 60
            )
        } else {
            displayLink?.preferredFramesPerSecond = 60
        }

        displayLink?.add(to: .main, forMode: .common)
    }

    @objc private func displayLinkTick(_ link: CADisplayLink) {
        frameCount += 1

        if lastFrameTime == 0 {
            lastFrameTime = link.timestamp
            return
        }

        let elapsed = link.timestamp - lastFrameTime

        if elapsed >= 0.5 {
            let fps = Double(frameCount) / elapsed
            fpsLabel.text = String(format: "UI FPS: %.0f", fps)
            frameCount = 0
            lastFrameTime = link.timestamp
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        displayLink?.invalidate()
        displayLink = nil
        if isMovingFromParent || isBeingDismissed {
            LinuxELFRuntime.shared.stop()
        }
    }
}


/// Interactive console for the bounded static Linux ELF bring-up path.
/// This remains separate from the Full VM and Windows EXE-library launch flows.
final class LinuxELFConsoleViewController: UIViewController {
    private let executableURL: URL
    private let workingDirectoryURL: URL
    private let textView = UITextView()
    private let inputField = UITextField()
    private var pauseButton: UIBarButtonItem?
    private var logObserver: NSObjectProtocol?
    private var isPaused = false
    private var hasStopped = false

    init(executableURL: URL, workingDirectoryURL: URL) {
        self.executableURL = executableURL
        self.workingDirectoryURL = workingDirectoryURL
        super.init(nibName: nil, bundle: nil)
        title = executableURL.deletingPathExtension().lastPathComponent
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.textColor = .white
        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)

        if #available(iOS 17.0, *) {
            view.keyboardLayoutGuide.usesBottomSafeArea = true
        }
        view.keyboardLayoutGuide.followsUndockedKeyboard = true
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputField.borderStyle = .roundedRect
        inputField.textColor = .white
        inputField.backgroundColor = UIColor(white: 0.12, alpha: 1)
        inputField.attributedPlaceholder = NSAttributedString(
            string: "Type guest input and press Send",
            attributes: [.foregroundColor: UIColor.lightGray]
        )
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.returnKeyType = .send
        inputField.addTarget(self, action: #selector(submitGuestInput), for: .editingDidEndOnExit)

        view.addSubview(textView)
        view.addSubview(inputField)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            textView.bottomAnchor.constraint(equalTo: inputField.topAnchor, constant: -8),
            inputField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            inputField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            inputField.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            inputField.heightAnchor.constraint(equalToConstant: 42)
        ])

        pauseButton = UIBarButtonItem(title: "Pause", style: .plain, target: self, action: #selector(togglePause))
        pauseButton?.isEnabled = false
        navigationItem.leftBarButtonItem = pauseButton
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Stop",
            style: .plain,
            target: self,
            action: #selector(stopGuest)
        )
        navigationItem.rightBarButtonItem?.isEnabled = false

        textView.text = """
        Akatsubaki Emu — Linux x86-64 ELF
        ==================================

        Executable:
        \(executableURL.lastPathComponent)

        Guest root:
        \(workingDirectoryURL.lastPathComponent)

        Backend:
        Kenran Butō AOT when available, otherwise the diagnostic x86-64 interpreter.

        Scope:
        Static ELF64 x86-64 user-mode bring-up only. Dynamic linking, full Linux OS boot,
        Windows, graphics and audio are not supported by this path.
        """

        logObserver = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let message = notification.userInfo?["message"] as? String else { return }
            let stdoutPrefix = "[guest stdout] "
            let stderrPrefix = "[guest stderr] "
            if message.hasPrefix(stdoutPrefix) {
                self?.appendGuestOutput(String(message.dropFirst(stdoutPrefix.count)))
            } else if message.hasPrefix(stderrPrefix) {
                self?.appendGuestOutput("[stderr] " + String(message.dropFirst(stderrPrefix.count)))
            }
        }

        let accepted = GameLauncher.shared.launch(
            executable: executableURL,
            workingDirectory: workingDirectoryURL,
            arguments: []
        ) { [weak self] result in
            guard let self else { return }
            self.hasStopped = true
            self.isPaused = false
            self.pauseButton?.isEnabled = false
            self.navigationItem.rightBarButtonItem?.isEnabled = false
            switch result {
            case .success(.exited(let status)):
                self.appendStatus("\n\nGuest process exited with status \(status).")
            case .success(.halted):
                self.appendStatus("\n\nGuest process halted.")
            case .success(.interrupted):
                self.appendStatus("\n\nGuest process stopped.")
            case .success(let exit):
                self.appendStatus("\n\nGuest process stopped: \(exit)")
            case .failure(let error):
                self.appendStatus("\n\nGuest launch failed: \(error.localizedDescription)")
            }
        }
        if accepted {
            pauseButton?.isEnabled = true
            navigationItem.rightBarButtonItem?.isEnabled = true
            appendStatus("\n\nGuest launch accepted. Waiting for the static ELF loader and interpreter.")
        } else {
            hasStopped = true
            appendStatus("\n\nGuest launch rejected. Another guest may already be active, or the executable is not a supported static ELF.")
        }
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
    }

    private func appendGuestOutput(_ output: String) {
        guard !output.isEmpty else { return }
        textView.text.append(output)
        let maximumConsoleCharacters = 128 * 1024
        if textView.text.utf16.count > maximumConsoleCharacters {
            textView.text = String(textView.text.suffix(maximumConsoleCharacters))
        }
        textView.scrollRangeToVisible(NSRange(location: textView.text.utf16.count, length: 0))
    }

    private func appendStatus(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.textView.text.append(message)
            if let self {
                self.textView.scrollRangeToVisible(NSRange(location: self.textView.text.utf16.count, length: 0))
            }
        }
    }

    @objc private func submitGuestInput() {
        guard let text = inputField.text, !text.isEmpty else { return }
        let line = text.hasSuffix("\n") ? text : text + "\n"
        let bytes = Data(line.utf8)
        let accepted = LinuxELFRuntime.shared.sendStandardInput(bytes)
        if accepted == bytes.count {
            inputField.text = ""
        } else {
            appendStatus("\n[console] Guest input is unavailable or the input queue is full.")
        }
        inputField.becomeFirstResponder()
    }

    @objc private func togglePause() {
        guard !hasStopped else { return }
        pauseButton?.isEnabled = false
        if isPaused {
            let accepted = LinuxELFRuntime.shared.resume { [weak self] resumed in
                guard let self else { return }
                self.isPaused = !resumed
                self.pauseButton?.title = self.isPaused ? "Resume" : "Pause"
                self.pauseButton?.isEnabled = !self.hasStopped
                self.appendStatus(resumed ? "\n[console] Guest resumed." : "\n[console] The guest could not be resumed.")
            }
            if !accepted {
                pauseButton?.isEnabled = true
                appendStatus("\n[console] The guest is not paused.")
            }
        } else {
            let accepted = LinuxELFRuntime.shared.pause { [weak self] paused in
                guard let self else { return }
                self.isPaused = paused
                self.pauseButton?.title = paused ? "Resume" : "Pause"
                self.pauseButton?.isEnabled = !self.hasStopped
                self.appendStatus(paused ? "\n[console] Guest paused." : "\n[console] The guest could not be paused.")
            }
            if !accepted {
                pauseButton?.isEnabled = true
                appendStatus("\n[console] The guest is not currently running.")
            }
        }
    }

    @objc private func stopGuest() {
        guard !hasStopped else { return }
        hasStopped = true
        pauseButton?.isEnabled = false
        navigationItem.rightBarButtonItem?.isEnabled = false
        LinuxELFRuntime.shared.stop()
        appendStatus("\n[console] Stop requested.")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if (isMovingFromParent || isBeingDismissed) && !hasStopped {
            hasStopped = true
            LinuxELFRuntime.shared.stop()
        }
    }
}
