import UIKit
import Observation

@MainActor
@Observable
final class AppConfiguration {
    static let shared = AppConfiguration()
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
    }
}
