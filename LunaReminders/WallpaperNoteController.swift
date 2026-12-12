import UIKit

final class WallpaperNoteController: UIViewController, UITextViewDelegate {
    private typealias Settings = ReminderWallpaperSettings
    private let kinds = UISegmentedControl(items: Settings.NoteKind.allCases.map(\.label))
    private let note = UITextView()
    private let placeholder = UILabel()
    private var drawing: WallpaperScribbleEditor?
    private var changed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        kinds.accessibilityIdentifier = "wallpaper-note-kind"
        kinds.accessibilityLabel = String(localized: "Note Type")
        kinds.addAction(UIAction { [weak self] _ in self?.selectKind() }, for: .valueChanged)
        navigationItem.titleView = kinds
        let settings = Settings.load() ?? Settings()
        kinds.selectedSegmentIndex = Settings.NoteKind.allCases.firstIndex(of: settings.resolvedNoteKind) ?? 0

        note.text = settings.noteText
        note.font = .preferredFont(forTextStyle: .title3)
        note.adjustsFontForContentSizeCategory = true
        note.backgroundColor = .secondarySystemGroupedBackground
        note.layer.cornerRadius = 24
        note.layer.cornerCurve = .continuous
        note.textContainerInset = UIEdgeInsets(top: 20, left: 15, bottom: 20, right: 15)
        note.keyboardDismissMode = .interactive
        note.accessibilityLabel = String(localized: "Note Text")
        note.accessibilityIdentifier = "wallpaper-note-text"
        note.delegate = self
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)
        placeholder.text = String(localized: "Write a note…")
        placeholder.textColor = .placeholderText
        placeholder.font = note.font
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.isHidden = !note.text.isEmpty
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        note.addSubview(placeholder)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
            note.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            note.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            note.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            placeholder.topAnchor.constraint(equalTo: note.contentLayoutGuide.topAnchor, constant: 20),
            placeholder.leadingAnchor.constraint(equalTo: note.contentLayoutGuide.leadingAnchor, constant: 20)
        ])
        showKind(settings.resolvedNoteKind)
        NotificationCenter.default.addObserver(self, selector: #selector(finishEditing),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
        finishEditing()
    }

    private func selectKind() {
        view.endEditing(true)
        let kind = Settings.NoteKind.allCases[kinds.selectedSegmentIndex]
        var settings = Settings.load() ?? Settings()
        settings.contentMode = .note
        settings.noteKind = kind
        do {
            try Settings.save(settings)
            showKind(kind)
            ReminderChangeNotifications.wallpaperDidChange()
        } catch { presentReminderError(error) }
    }

    private func showKind(_ kind: Settings.NoteKind) {
        note.isHidden = kind != .text
        if kind == .scribble && drawing == nil {
            let editor = WallpaperScribbleEditor()
            addChild(editor)
            editor.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(editor.view)
            let guide = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                editor.view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                editor.view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                editor.view.topAnchor.constraint(equalTo: guide.topAnchor),
                editor.view.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
            ])
            editor.didMove(toParent: self)
            drawing = editor
        }
        drawing?.view.isHidden = kind == .text
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.note.resignFirstResponder()
        })
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !note.text.isEmpty
        var settings = Settings.load() ?? Settings()
        settings.noteText = textView.text
        do {
            try Settings.save(settings)
            changed = true
        } catch { presentReminderError(error) }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        navigationItem.rightBarButtonItem = nil
        finishEditing()
    }

    @objc private func finishEditing() {
        guard changed else { return }
        changed = false
        ReminderChangeNotifications.wallpaperDidChange()
    }
}
