import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let navigation = UINavigationController(rootViewController: TVHomeViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
        StartupCreditsPresenter.presentIfNeeded(from: navigation)
        return true
    }
}

private final class TVHomeViewController: UIViewController {
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Akatsubaki Emu"
        view.backgroundColor = .black

        stack.axis = .vertical
        stack.alignment = .fill
        stack.distribution = .fillEqually
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let titleLabel = UILabel()
        titleLabel.text = "Akatsubaki Emu for Apple TV"
        titleLabel.font = .systemFont(ofSize: 48, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.textColor = .white
        stack.addArrangedSubview(titleLabel)

        let subtitle = UILabel()
        subtitle.text = "tvOS interface preview"
        subtitle.font = .systemFont(ofSize: 24)
        subtitle.textAlignment = .center
        subtitle.textColor = .lightGray
        stack.addArrangedSubview(subtitle)

        stack.addArrangedSubview(makeButton("Launch session") { [weak self] in
            self?.showNotice(
                title: "Runtime not connected",
                message: "The tvOS interface is building separately. The virtual-machine engine is not yet connected to this Apple TV target."
            )
        })
        stack.addArrangedSubview(makeButton("Steam Store") { [weak self] in
            self?.showNotice(
                title: "Steam Store",
                message: "The embedded store browser is available in the iOS app. A tvOS-compatible store experience has not been implemented yet."
            )
        })
        stack.addArrangedSubview(makeButton("Settings") { [weak self] in
            self?.navigationController?.pushViewController(TVSettingsViewController(), animated: true)
        })
        stack.addArrangedSubview(makeButton("Legal & Open Source") { [weak self] in
            self?.navigationController?.pushViewController(LegalNoticesViewController(), animated: true)
        })

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 220),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -220),
            stack.heightAnchor.constraint(equalToConstant: 440)
        ])
    }

    private func makeButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .large
        config.buttonSize = .large
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private func showNotice(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

private final class TVSettingsViewController: UIViewController {
    private let stack = UIStackView()
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        view.backgroundColor = .black
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 180),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -180),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        let heading = UILabel()
        heading.text = "About & Licenses"
        heading.font = .systemFont(ofSize: 34, weight: .bold)
        heading.textColor = .white
        stack.addArrangedSubview(heading)
        addButton("Credits & Open-Source Licenses") { [weak self] in
            self?.navigationController?.pushViewController(LicensesViewController(), animated: true)
        }
        addButton("Replay Startup Credits") { [weak self] in
            let modal = UINavigationController(rootViewController: WelcomeCreditsViewController())
            modal.modalPresentationStyle = .fullScreen
            self?.present(modal, animated: true)
        }
        addButton("Back") { [weak self] in self?.navigationController?.popViewController(animated: true) }
    }
    private func addButton(_ title: String, action: @escaping () -> Void) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.buttonSize = .large
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        stack.addArrangedSubview(button)
    }
}
