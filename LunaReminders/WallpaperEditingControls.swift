import UIKit
import UIKit.UIGestureRecognizerSubclass

final class WallpaperSlider: UISlider {
    enum Track {
        case size, opacity(UIColor)
    }

    private let track: Track
    private let backdrop = CAShapeLayer()
    private let gradient = CAGradientLayer()

    init(track: Track) {
        self.track = track
        super.init(frame: .zero)
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        setMinimumTrackImage(clear, for: .normal)
        setMaximumTrackImage(clear, for: .normal)
        isContinuous = true
        heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        layer.insertSublayer(backdrop, at: 0)
        if case .opacity(let color) = track {
            setOpacityColor(color)
            gradient.cornerRadius = 2.5
            layer.insertSublayer(gradient, above: backdrop)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(track:)") }

    func setOpacityColor(_ color: UIColor) {
        gradient.colors = [color.withAlphaComponent(0).cgColor, color.cgColor]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = trackRect(forBounds: bounds)
        let start = thumbRect(forBounds: bounds, trackRect: rect, value: minimumValue).midX
        let end = thumbRect(forBounds: bounds, trackRect: rect, value: maximumValue).midX
        let center = rect.midY
        let fill = UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.fillColor = fill.cgColor
        switch track {
        case .size:
            let path = UIBezierPath()
            path.move(to: CGPoint(x: start, y: center - 1))
            path.addLine(to: CGPoint(x: end, y: center - 4))
            path.addQuadCurve(to: CGPoint(x: end, y: center + 4), controlPoint: CGPoint(x: end + (end > start ? 6 : -6), y: center))
            path.addLine(to: CGPoint(x: start, y: center + 1))
            path.close()
            backdrop.path = path.cgPath
        case .opacity:
            let bar = CGRect(x: min(start, end), y: center - 2.5, width: abs(end - start), height: 5)
            backdrop.path = UIBezierPath(roundedRect: bar, cornerRadius: 2.5).cgPath
            gradient.frame = bar
            gradient.startPoint = CGPoint(x: start < end ? 0 : 1, y: 0.5)
            gradient.endPoint = CGPoint(x: start < end ? 1 : 0, y: 0.5)
        }
        CATransaction.commit()
    }
}

final class WallpaperColorRow: UIStackView {
    private let swatches: [Swatch]
    private let palette: Swatch
    private let none: Swatch?
    private let matchesAlpha: Bool

    init(title: String, colors: [(UIColor, String)], selected: UIColor?, matchesAlpha: Bool = false, onNone: (() -> Void)? = nil,
         onSelect: @escaping (UIColor) -> Void) {
        self.matchesAlpha = matchesAlpha
        swatches = colors.map { color, name in
            Swatch(color: color, label: String(localized: "\(title), \(name)"))
        }
        palette = Swatch(label: String(localized: "\(title), Custom Color"))
        none = onNone.map { _ in Swatch(label: String(localized: "\(title), None"), isNone: true) }
        super.init(frame: .zero)
        distribution = .fillEqually
        heightAnchor.constraint(equalToConstant: 48).isActive = true
        if let none, let onNone {
            addArrangedSubview(none)
            none.addAction(UIAction { [weak self] _ in
                onNone()
                self?.select(nil)
            }, for: .touchUpInside)
        }
        (swatches + [palette]).forEach(addArrangedSubview)
        for swatch in swatches {
            swatch.addAction(UIAction { [weak self, weak swatch] _ in
                guard let color = swatch?.color else { return }
                onSelect(color)
                self?.select(color)
            }, for: .touchUpInside)
        }
        select(selected)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Use init(title:colors:selected:onNone:onSelect:)") }

    func setCustomAction(_ action: @escaping () -> Void) {
        palette.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    func updateColors(_ colors: [UIColor], selected: UIColor) {
        for (swatch, color) in zip(swatches, colors) { swatch.color = color }
        select(selected)
    }

    func select(_ color: UIColor?) {
        let selected = color.map { ReminderWallpaperSettings.Color($0, preservesAlpha: matchesAlpha) }
        var matched = false
        for swatch in swatches {
            swatch.isSelected = swatch.color.map { ReminderWallpaperSettings.Color($0, preservesAlpha: matchesAlpha) } == selected
            matched = matched || swatch.isSelected
        }
        none?.isSelected = color == nil
        palette.isSelected = color != nil && !matched
        palette.customColor = color
    }

    static func spectrumIcon(side: CGFloat = 21) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            context.addEllipse(in: bounds)
            context.clip()
            context.setShouldAntialias(false)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let slices = 180
            let angle = 2 * CGFloat.pi / CGFloat(slices)
            for slice in 0..<slices {
                let start = angle * CGFloat(slice) - .pi / 2
                context.setFillColor(UIColor(hue: CGFloat(slice) / CGFloat(slices), saturation: 0.87,
                                             brightness: 1, alpha: 1).cgColor)
                context.move(to: center)
                context.addArc(center: center, radius: side, startAngle: start,
                               endAngle: start + angle * 1.2, clockwise: false)
                context.closePath()
                context.fillPath()
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    private final class Swatch: UIButton {
        var color: UIColor? { didSet { setNeedsLayout() } }
        var customColor: UIColor? { didSet { setNeedsLayout() } }
        private let rim = CALayer()
        private let disk = CALayer()
        private let icon = UIImageView()
        private let isNone: Bool
        private static let spectrum = WallpaperColorRow.spectrumIcon(side: 32)

        init(color: UIColor? = nil, label: String, isNone: Bool = false) {
            self.color = color
            self.isNone = isNone
            super.init(frame: .zero)
            accessibilityLabel = label
            layer.addSublayer(rim)
            if isNone {
                icon.image = UIImage(systemName: "circle.slash")
                icon.tintColor = .secondaryLabel
                addSubview(icon)
            } else if color == nil {
                icon.image = Self.spectrum
                addSubview(icon)
            }
            icon.contentMode = .scaleAspectFit
            layer.addSublayer(disk)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(color:label:isNone:)") }

        override var isSelected: Bool {
            didSet { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let diameter = max(0, min(32, bounds.width - 10))
            let circle = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                                width: diameter, height: diameter)
            rim.frame = circle.insetBy(dx: -4, dy: -4)
            rim.cornerRadius = rim.bounds.width / 2
            rim.borderWidth = isSelected ? 2 : 0
            rim.borderColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
            icon.frame = circle
            disk.frame = color == nil ? circle.insetBy(dx: 5, dy: 5) : circle
            disk.cornerRadius = disk.bounds.width / 2
            disk.backgroundColor = (color ?? (isSelected ? customColor : nil))?.cgColor
            disk.borderWidth = color == nil ? 0 : 0.5
            disk.borderColor = UIColor.label.withAlphaComponent(0.22).resolvedColor(with: traitCollection).cgColor
            CATransaction.commit()
        }
    }
}

final class WallpaperGradientGesture: UIGestureRecognizer {
    private var fingers: [UITouch] = []

    var points: (CGPoint, CGPoint)? {
        guard fingers.count == 2 else { return nil }
        return (fingers[0].location(in: view), fingers[1].location(in: view))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.append(contentsOf: touches)
        if fingers.count > 2 { state = state == .possible ? .failed : .cancelled }
        else if fingers.count == 2 { state = .began }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.count == 2 { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }

    override func reset() {
        super.reset()
        fingers.removeAll()
    }
}

@MainActor
enum WallpaperPalette {
    private struct Swatch {
        let hue: CGFloat
        let light: CGFloat
        let dark: CGFloat
        let name: String
    }

    static func suggestions(over background: UIImage?) -> [(UIColor, String)] {
        let samples = background.map(contentLuminance) ?? []
        let swatches: [Swatch] = [
            .init(hue: 0, light: 0, dark: 0, name: String(localized: "Neutral")),
            .init(hue: 0.08, light: 0.28, dark: 0.42, name: String(localized: "Peach")),
            .init(hue: 0.14, light: 0.30, dark: 0.41, name: String(localized: "Gold")),
            .init(hue: 0.42, light: 0.24, dark: 0.37, name: String(localized: "Mint")),
            .init(hue: 0.56, light: 0.28, dark: 0.39, name: String(localized: "Sky")),
            .init(hue: 0.77, light: 0.21, dark: 0.40, name: String(localized: "Lavender"))
        ]
        return swatches.map { swatch in
            let light = UIColor(hue: swatch.hue, saturation: swatch.light, brightness: 0.98, alpha: 1)
            let dark = UIColor(hue: swatch.hue, saturation: swatch.dark, brightness: 0.22, alpha: 1)
            return (score(light, over: samples) >= score(dark, over: samples) ? light : dark, swatch.name)
        }
    }

    static var backgrounds: [(UIColor, String)] {
        [
            (UIColor(white: 0.12, alpha: 1), String(localized: "Charcoal")),
            (UIColor(white: 0.94, alpha: 1), String(localized: "Cloud")),
            (UIColor(hue: 0.06, saturation: 0.49, brightness: 0.68, alpha: 1), String(localized: "Clay")),
            (UIColor(hue: 0.43, saturation: 0.56, brightness: 0.49, alpha: 1), String(localized: "Jade")),
            (UIColor(hue: 0.57, saturation: 0.65, brightness: 0.57, alpha: 1), String(localized: "Ocean")),
            (UIColor(hue: 0.77, saturation: 0.31, brightness: 0.61, alpha: 1), String(localized: "Lilac"))
        ]
    }

    private static func score(_ color: UIColor, over samples: [CGFloat]) -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        let ink = luminance(red, green, blue)
        let contrasts = samples.map { (max(ink, $0) + 0.05) / (min(ink, $0) + 0.05) }.sorted()
        guard !contrasts.isEmpty else { return 0 }
        return contrasts[contrasts.count / 4] // Favor contrast across the area where most text will sit.
    }

    private static func contentLuminance(_ background: UIImage) -> [CGFloat] {
        let frame = CGRect(origin: .zero, size: background.size)
        let body = ReminderWallpaper.contentFrame(in: frame)
        guard let crop = background.cgImage?.cropping(to: body.integral),
              let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return stride(from: 0, to: 256, by: 4).map { index in
            luminance(CGFloat(bytes[index]) / 255, CGFloat(bytes[index + 1]) / 255, CGFloat(bytes[index + 2]) / 255)
        }
    }

    private static func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
