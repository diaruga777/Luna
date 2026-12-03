import UIKit

final class ReminderWallpaperPreview: UIViewController {
    private let file: URL
    private let image: UIImage

    init(data: Data) throws {
        guard let image = UIImage(data: data) else { throw ReminderProblem.wallpaperFailed }
        self.image = image
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        file = folder.appendingPathComponent("Luna Reminders.png")
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(data:)") }

    deinit { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Reminder Wallpaper")
        view.backgroundColor = RemindersStyle.paper

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: "Reminder wallpaper preview")
        view.addSubview(imageView)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 18),
            imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -18),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 18),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -18)
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            self?.share()
        })
    }

    private func share() {
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(activity, animated: true)
    }
}
