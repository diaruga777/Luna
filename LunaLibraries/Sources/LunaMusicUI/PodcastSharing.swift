import UIKit
import LunaMusicCore
import LunaPodcastCore

@MainActor
struct PodcastSharing {
    let share: UIAction
    let feed: UIAction
    var menu: UIMenu { UIMenu(children: [share, feed]) }
    var button: UIBarButtonItem { UIBarButtonItem(systemItem: .action, primaryAction: share) }

    init?(show: PodcastShow, episode: PodcastEpisode? = nil, from controller: UIViewController) {
        guard PodcastIdentity.webURL(show.feedURL.absoluteString) != nil else { return nil }
        share = Self.action(episode == nil ? "Share Show" : "Share Episode", from: controller) {
            try await PodcastDirectory().appleURL(show: show, episode: episode, country: PodcastLibraryController.shared.state.settings.countryCode)
        }
        feed = Self.action("Share RSS Feed", icon: "dot.radiowaves.left.and.right", from: controller) { show.feedURL }
    }

    init(result: PodcastDirectoryResult, from controller: UIViewController) {
        share = Self.action(result.id == result.collectionID ? "Share Show" : "Share Episode", from: controller) {
            guard let url = result.appleURL else { throw PodcastError("This Apple Podcasts link is unavailable.") }
            return url
        }
        feed = Self.action("Share RSS Feed", icon: "dot.radiowaves.left.and.right", from: controller) {
            try await result.requireFeedURL(country: PodcastLibraryController.shared.state.settings.countryCode)
        }
    }

    private static func action(_ title: String, icon: String = "square.and.arrow.up", from controller: UIViewController,
                               url: @escaping @MainActor () async throws -> URL) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: icon)) { [weak controller] _ in
            guard let controller else { return }
            PodcastUI.run(controller) {
                let link = try await url()
                guard controller.viewIfLoaded?.window != nil, controller.presentedViewController == nil else { return }
                let sheet = UIActivityViewController(activityItems: [link], applicationActivities: nil)
                if let popover = sheet.popoverPresentationController {
                    if let item = controller.navigationItem.rightBarButtonItems?.first(where: { $0.primaryAction?.title == title }) {
                        popover.sourceItem = item
                    } else {
                        popover.sourceView = controller.view
                        popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1)
                    }
                }
                controller.present(sheet, animated: true)
            }
        }
    }
}
