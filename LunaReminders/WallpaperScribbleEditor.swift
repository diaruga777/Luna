import PhotosUI
import UniformTypeIdentifiers
import UIKit

final class WallpaperScribbleEditor: UIViewController, UIColorPickerViewControllerDelegate, PHPickerViewControllerDelegate {
    private let canvas = Canvas(background: nil, ink: .white)
    private var colorRow: WallpaperColorRow?
    private let undo = UIButton(configuration: .gray())
    private var pendingImage: UUID?
    private var backgroundSettings: ReminderWallpaperSettings?

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.accessibilityIdentifier = "wallpaper-scribble-canvas"
        canvas.accessibilityLabel = String(localized: "Drawing Canvas")
        canvas.isAccessibilityElement = true
        canvas.layer.cornerRadius = 24
        canvas.layer.cornerCurve = .continuous
        canvas.clipsToBounds = true
        canvas.artwork = WallpaperScribble.load()?.image
        canvas.onChange = { [weak self] in self?.save() }
        let colors = WallpaperPalette.suggestions(over: updateBackground())
        canvas.ink = colors.first?.0 ?? .white
        let palette = WallpaperColorRow(title: String(localized: "Ink Color"), colors: colors, selected: canvas.ink) {
            [weak self] color in self?.canvas.ink = color
        }
        palette.setCustomAction { [weak self] in self?.pickColor() }
        colorRow = palette

        undo.isEnabled = false
        undo.configuration?.image = UIImage(systemName: "arrow.uturn.backward")
        undo.accessibilityLabel = String(localized: "Undo Stroke")
        undo.addAction(UIAction { [weak self] _ in self?.canvas.undo() }, for: .primaryActionTriggered)
        let photo = UIButton(configuration: .gray(), primaryAction: UIAction(image: UIImage(systemName: "photo")) {
            [weak self] _ in self?.pickImage()
        })
        photo.accessibilityLabel = String(localized: "Pick Image")
        photo.accessibilityIdentifier = "wallpaper-scribble-photo"
        let clear = UIButton(configuration: .gray(), primaryAction: UIAction(image: UIImage(systemName: "trash")) {
            [weak self] _ in self?.confirmClear()
        })
        clear.accessibilityLabel = String(localized: "Clear Drawing")
        let tools = UIStackView(arrangedSubviews: [undo, photo, clear])
        tools.spacing = 16
        for button in [undo, photo, clear] {
            button.configuration?.cornerStyle = .capsule
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        let stack = UIStackView(arrangedSubviews: [canvas, palette, tools])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let width = canvas.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        width.priority = .defaultHigh
        let paletteWidth = palette.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -40)
        paletteWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 8),
            canvas.heightAnchor.constraint(equalTo: canvas.widthAnchor),
            canvas.widthAnchor.constraint(lessThanOrEqualToConstant: 640), width,
            paletteWidth,
            palette.widthAnchor.constraint(lessThanOrEqualToConstant: 440)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard let image = updateBackground() else { return }
        colorRow?.updateColors(WallpaperPalette.suggestions(over: image).map(\.0), selected: canvas.ink)
    }

    private func updateBackground() -> UIImage? {
        let settings = ReminderWallpaperSettings.load() ?? .init()
        guard backgroundSettings != settings else { return nil }
        backgroundSettings = settings
        let pixels = ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen)
        let size = CGSize(width: 640, height: 640 * pixels.height / pixels.width)
        let background = ReminderWallpaper.render(nil, pixels: size, settings: settings,
                                                  photo: settings.background == .photo ? ReminderWallpaperPhoto.load() : nil)
        canvas.background = background?.cgImage.flatMap { image -> UIImage? in
            let frame = ReminderWallpaper.contentFrame(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let side = min(frame.width, frame.height)
            let rect = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
            return image.cropping(to: rect).map { UIImage(cgImage: $0) }
        }
        return background
    }

    private func save() {
        pendingImage = nil
        undo.isEnabled = canvas.canUndo
        do {
            if let drawing = canvas.drawing() {
                guard let data = drawing.pngData() else { throw ReminderProblem.invalidNoteImage }
                try WallpaperScribble.save(data)
            } else {
                try WallpaperScribble.clear()
            }
            ReminderChangeNotifications.wallpaperDidChange()
        } catch { presentReminderError(error) }
    }

    private func confirmClear() {
        let alert = UIAlertController(title: String(localized: "Clear Drawing?"), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Clear"), style: .destructive) { [weak self] _ in
            self?.canvas.artwork = nil
            self?.save()
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func pickImage() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let request = UUID()
        pendingImage = request
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
            let source = url.flatMap(ReminderWallpaperPhoto.downsample)
            let artwork = source.map(WallpaperScribble.init)
            let data = source.flatMap { UIImage(cgImage: $0).pngData() }
            Task { @MainActor [weak self] in
                guard let self, pendingImage == request else { return }
                pendingImage = nil
                do {
                    guard let artwork, let data else { throw ReminderProblem.invalidNoteImage }
                    try WallpaperScribble.save(data)
                    canvas.artwork = artwork.image
                    undo.isEnabled = false
                    ReminderChangeNotifications.wallpaperDidChange()
                } catch { presentReminderError(error) }
            }
        }
    }

    private func pickColor() {
        let picker = UIColorPickerViewController()
        picker.selectedColor = canvas.ink
        picker.supportsAlpha = false
        picker.delegate = self
        picker.sheetPresentationController?.detents = [.medium(), .large()]
        present(picker, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        canvas.ink = color
        colorRow?.select(color)
    }

    private final class Canvas: UIView {
        private struct Stroke {
            let path: UIBezierPath
            let color: UIColor
        }

        private static let side: CGFloat = 512
        var background: UIImage? { didSet { setNeedsDisplay() } }
        var artwork: UIImage? { didSet { strokes.removeAll(); setNeedsDisplay() } }
        var onChange: (() -> Void)?
        var canUndo: Bool { !strokes.isEmpty }

        func undo() {
            guard canUndo else { return }
            strokes.removeLast()
            setNeedsDisplay()
            onChange?()
        }
        private var strokes: [Stroke] = []
        var ink: UIColor

        init(background: UIImage?, ink: UIColor) {
            self.background = background
            self.ink = ink
            super.init(frame: .zero)
            backgroundColor = RemindersStyle.night
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(background:ink:)") }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            let point = location(of: touch)
            let path = UIBezierPath()
            path.lineWidth = 7
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: point)
            path.addLine(to: CGPoint(x: point.x + 0.01, y: point.y))
            strokes.append(Stroke(path: path, color: ink))
            setNeedsDisplay()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first, let stroke = strokes.last else { return }
            for sample in event?.coalescedTouches(for: touch) ?? [touch] {
                stroke.path.addLine(to: location(of: sample))
            }
            setNeedsDisplay()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesMoved(touches, with: event)
            onChange?()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            undo()
        }

        private func location(of touch: UITouch) -> CGPoint {
            let point = touch.location(in: self)
            return CGPoint(x: point.x * Self.side / bounds.width, y: point.y * Self.side / bounds.height)
        }

        override func draw(_ rect: CGRect) {
            background?.draw(in: bounds)
            guard let context = UIGraphicsGetCurrentContext() else { return }
            context.scaleBy(x: bounds.width / Self.side, y: bounds.height / Self.side)
            drawStrokes()
        }

        private func drawStrokes() {
            if let artwork {
                let scale = Self.side / max(artwork.size.width, artwork.size.height)
                let size = CGSize(width: artwork.size.width * scale, height: artwork.size.height * scale)
                artwork.draw(in: CGRect(x: (Self.side - size.width) / 2, y: (Self.side - size.height) / 2,
                                        width: size.width, height: size.height))
            }
            for stroke in strokes {
                stroke.color.setStroke()
                stroke.path.stroke()
            }
        }

        func drawing() -> UIImage? {
            guard !strokes.isEmpty else { return artwork }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return UIGraphicsImageRenderer(size: CGSize(width: Self.side, height: Self.side), format: format).image { _ in
                drawStrokes()
            }
        }
    }
}
