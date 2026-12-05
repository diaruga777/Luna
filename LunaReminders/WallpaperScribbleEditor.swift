import UIKit

final class WallpaperScribbleEditor: UIViewController, UIColorPickerViewControllerDelegate {
    private let canvas: Canvas
    private let colors: [(UIColor, String)]
    private let onSave: (UIImage) -> Void
    private weak var colorRow: WallpaperColorRow?

    init(background: UIImage?, colors: [(UIColor, String)], onSave: @escaping (UIImage) -> Void) {
        canvas = Canvas(background: background, ink: colors.first?.0 ?? .white)
        self.colors = colors
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(background:colors:onSave:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        view.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        let backdrop = UIControl()
        backdrop.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdrop)

        var closeConfiguration = UIButton.Configuration.gray()
        closeConfiguration.cornerStyle = .capsule
        closeConfiguration.image = UIImage(systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        closeConfiguration.baseForegroundColor = .secondaryLabel
        closeConfiguration.contentInsets = .zero
        let close = UIButton(configuration: closeConfiguration, primaryAction: UIAction { [weak self] _ in self?.close() })
        close.accessibilityLabel = String(localized: "Save Scribble")
        close.accessibilityIdentifier = "wallpaper-scribble-save"
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true
        close.heightAnchor.constraint(equalTo: close.widthAnchor).isActive = true
        let heading = ReminderForm.label(String(localized: "Scribble"))
        heading.accessibilityTraits.insert(.header)
        let header = UIStackView(arrangedSubviews: [heading, close])
        header.alignment = .center
        header.spacing = 12

        let palette = WallpaperColorRow(title: String(localized: "Ink Color"), colors: colors, selected: canvas.ink) {
            [weak self] color in self?.canvas.ink = color
        }
        palette.setCustomAction { [weak self] in self?.pickColor() }
        colorRow = palette

        canvas.accessibilityIdentifier = "wallpaper-scribble-canvas"
        canvas.accessibilityLabel = String(localized: "Drawing Canvas")
        canvas.isAccessibilityElement = true
        canvas.layer.cornerRadius = 16
        canvas.layer.cornerCurve = .continuous
        canvas.clipsToBounds = true

        let card = ReminderForm.panel([header, canvas, palette], spacing: 10)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 28
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let guide = view.safeAreaLayoutGuide
        let preferredWidth = canvas.widthAnchor.constraint(equalToConstant: 440)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            card.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -16),
            card.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 12),
            card.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -12),
            preferredWidth,
            canvas.heightAnchor.constraint(equalTo: canvas.widthAnchor)
        ])
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    private func close() {
        guard !isBeingDismissed else { return }
        let drawing = canvas.drawing()
        dismiss(animated: true) { [onSave] in
            if let drawing { onSave(drawing) }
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
        private let background: UIImage?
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
            for stroke in strokes {
                stroke.color.setStroke()
                stroke.path.stroke()
            }
        }

        func drawing() -> UIImage? {
            guard !strokes.isEmpty else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return UIGraphicsImageRenderer(size: CGSize(width: Self.side, height: Self.side), format: format).image { _ in
                drawStrokes()
            }
        }
    }
}
