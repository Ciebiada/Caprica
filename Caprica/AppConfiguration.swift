import UIKit

@MainActor
final class AppConfiguration {
    static let shared = AppConfiguration()
    static let didChange = Notification.Name("CapricaConfigurationDidChange")
    private(set) var current = OrgConfiguration()

    var interfaceStyle: UIUserInterfaceStyle {
        switch current.appearance {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    func apply(_ configuration: OrgConfiguration) {
        guard current != configuration else { return }
        current = configuration
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
