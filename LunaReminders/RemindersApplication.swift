import UIKit

@main
final class RemindersAppDelegate: UIResponder, UIApplicationDelegate {}

final class RemindersSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = RemindersStyle.accent
        window.rootViewController = UINavigationController(rootViewController: RemindersViewController())
        window.makeKeyAndVisible()
        self.window = window
    }
}
