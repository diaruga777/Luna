//
//  ArchiveTrayController.swift
//  Luna
//

import LunaDesignSystem
import UIKit
import LunaModels

/// Display-ready archive entry shared by the Reader and Downloader trays.
/// The hosts retain domain ownership; this type only describes presentation
/// and forwards user intent through closures.
struct ArchiveTrayItem {
    let id: UUID
    let title: String?
    let footer: String?
    let showsMetadata: Bool
    let isAvailable: Bool
    let loadImage: (@escaping (UIImage?) -> Void) -> Void
    let tap: () -> Void
    let share: (UIView) -> Void
    /// The pressed cell is supplied so a surface can animate the item back to
    /// its destination. Accessibility activation supplies the cell as well.
    let unarchive: (UIView) -> Void
    /// Surface-owned permanent deletion. Both surfaces supply their complete
    /// save-cleanup path.
    let delete: (() -> Void)?
    var additionalMenuActions: (() -> [UIMenuElement])? = nil
}

/// What the arc asks of the deck it is mounted in: the views it shifts left as
/// it opens, whether it may be pulled at all right now, whether the centered
/// card's own content has claimed the drag, and where its open state has got to.
protocol ArchiveTrayDelegate: AnyObject {
    /// The views the arc translates left by exactly the width it takes.
    func archiveTrayShiftedViews(_ tray: ArchiveTrayController) -> [UIView]

    /// Whether a pull is allowed from where the deck currently rests.
    func archiveTrayCanPull(_ tray: ArchiveTrayController) -> Bool

    /// Whether the centered card's own content owns a horizontal drag beginning
    /// at this host-space point (a video card scrubbing its timeline). Such a
    /// drag must not also pull the arc out from under the finger.
    func archiveTray(_ tray: ArchiveTrayController, cardClaimsDragAt point: CGPoint) -> Bool

    /// The arc is open (even partially) or wholly closed.
    func archiveTray(_ tray: ArchiveTrayController, openStateDidChange open: Bool)
}

extension ArchiveTrayDelegate {
    func archiveTray(
        _ tray: ArchiveTrayController, cardClaimsDragAt point: CGPoint
    ) -> Bool { false }
    func archiveTray(_ tray: ArchiveTrayController, openStateDidChange open: Bool) {}
}

/// Lays the archive cells (and the leading "archive" header cell) along a
/// circular arc whose pivot sits far off the screen's right edge, so the
/// column bows left. Scrolling stays ordinary vertical scrolling, but each
/// item's position and tilt derive from its arc-length distance to the
/// viewport's vertical midline — so the whole arc visibly rotates about the
/// offscreen pivot as it scrolls.
final class ArchiveArcLayout: UICollectionViewLayout {
    var itemSize = CGSize(width: 200, height: 128)
    var headerHeight: CGFloat = 40
    var spacing: CGFloat = 10
    var topInset: CGFloat = 18
    var bottomInset: CGFloat = 28
    /// Gap between the container's leading edge and the arc's apex (its
    /// leftmost cell). Kept small so the peeking closed state shows cell, not
    /// margin.
    var leadingInset: CGFloat = 8
    /// Distance from every cell to the offscreen pivot. Larger = flatter arc.
    var radius: CGFloat = 1_000

    private var itemCount = 0
    private var contentHeight: CGFloat = 0
    private var top: CGFloat = 0

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        itemCount = collectionView.numberOfItems(inSection: 0)
        contentHeight = itemCount == 0 ? 0 : topInset + headerHeight
            + CGFloat(itemCount - 1) * (spacing + itemSize.height) + bottomInset
        top = topInset + max(0, (collectionView.bounds.height - contentHeight) / 2)
    }

    private func arcCenter(at index: Int) -> CGFloat {
        if index == 0 { return top + headerHeight / 2 }
        return top + headerHeight + spacing + itemSize.height / 2
            + CGFloat(index - 1) * (itemSize.height + spacing)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: contentHeight)
    }

    /// Every position depends on the scroll offset (the arc's rotation), so
    /// any bounds change must relayout.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(
        in rect: CGRect
    ) -> [UICollectionViewLayoutAttributes]? {
        guard itemCount > 0, let collectionView else { return [] }
        // Only the near half of the circle belongs to this scroll position.
        // More distant rows would wrap around the pivot and overlap visible cells.
        let midpoint = collectionView.bounds.midY
        let halfArc = max(radius, 1) * .pi / 2
        let stride = itemSize.height + spacing
        let first = max(1, 1 + Int(ceil((midpoint - halfArc - arcCenter(at: 1)) / stride)))
        let end = min(itemCount, 2 + Int(floor((midpoint + halfArc - arcCenter(at: 1)) / stride)))
        var attributes: [UICollectionViewLayoutAttributes] = []
        func appendIfVisible(_ index: Int) {
            if let item = layoutAttributesForItem(at: IndexPath(item: index, section: 0)),
               item.frame.intersects(rect) {
                attributes.append(item)
            }
        }
        appendIfVisible(0)
        if first < end {
            for index in first..<end { appendIfVisible(index) }
        }
        return attributes
    }

    override func layoutAttributesForItem(
        at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard let collectionView, (0..<itemCount).contains(indexPath.item) else { return nil }
        let viewportMid = collectionView.bounds.midY
        let angle = (arcCenter(at: indexPath.item) - viewportMid) / max(radius, 1)
        guard abs(angle) <= .pi / 2 else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.size = indexPath.item == 0
            ? CGSize(width: itemSize.width, height: headerHeight)
            : itemSize
        let apexCenterX = leadingInset + itemSize.width / 2
        attributes.center = CGPoint(
            x: apexCenterX + radius * (1 - cos(angle)),
            y: viewportMid + radius * sin(angle))
        // Point each cell's long axis at the pivot, spoke-like. Negated
        // because UIKit's positive rotation is clockwise in its y-down space.
        attributes.transform = CGAffineTransform(rotationAngle: -angle)
        attributes.zIndex = indexPath.item
        return attributes
    }
}

/// A chrome-less drawer of archive cells arranged along a right-edge arc.
/// There is no tray background or pull tab — the cells are the entire
/// surface. Closed, the arc sits offscreen; while the host rests on its
/// rightmost card and the archive has items, the apex cells
/// peek in from the right edge. A leftward pull opens the arc over the right
/// two thirds of the screen while the current card translates left by the same
/// two thirds, ceding that space to the arc.
final class ArchiveTrayController: NSObject {
    private weak var host: UIViewController?
    private weak var delegate: ArchiveTrayDelegate?
    private let shiftContribution = TrayShiftContribution()
    /// Invisible container that carries the arc's horizontal reveal. It still
    /// hit-tests, so an open arc blocks taps from reaching the shifted card.
    private let tray = UIView()
    private let dismissControl = UIControl()
    private let arcLayout = ArchiveArcLayout()
    private let collection: UICollectionView
    private var pan: UIPanGestureRecognizer!
    private var items: [ArchiveTrayItem] = []
    /// Download progress of archived items that are being re-fetched, keyed by
    /// item id. Downloader's archive re-downloads in place, and progress belongs
    /// on the thing that is downloading, so the cell draws its own bar rather
    /// than any floating chrome.
    private var downloadProgress: [UUID: Double] = [:]
    private var progress: CGFloat = 0
    private var panStartProgress: CGFloat = 0
    private var laidOutSize = CGSize.zero
    /// The closed arc is wholly offscreen until its host reaches the rightmost
    /// card. Changing this state slides the apex cells' peek into view.
    private var pullAvailable = false
    /// Mirrors the card chrome: while the reader is immersed the peek fades
    /// out with the side-card peeks (and the pull is disabled), fading back
    /// when the chrome returns.
    private var chromeHidden = false

    /// How far the apex cells poke past the screen edge while closed-but-
    /// available. Wide enough that what peeks through reads as the cells
    /// themselves, not a narrow pull affordance.
    private static let peek: CGFloat = 26

    /// The drawer takes the right two thirds of a phone screen. On a wide one
    /// that fraction runs away with itself (911pt of arc on a 13" iPad), so it
    /// is capped — and the deck cedes exactly the width the drawer takes, never
    /// two thirds of the screen regardless.
    private static func openWidth(forHostWidth width: CGFloat) -> CGFloat {
        LunaLayout.drawerWidth(forContainerWidth: width, fraction: 2.0 / 3.0)
    }

    init(host: UIViewController, delegate: ArchiveTrayDelegate) {
        self.host = host
        self.delegate = delegate
        collection = UICollectionView(frame: .zero, collectionViewLayout: arcLayout)
        super.init()
        configure()
    }

    private func configure() {
        guard let view = host?.view else { return }
        dismissControl.backgroundColor = .clear
        dismissControl.alpha = 0
        dismissControl.isHidden = true
        dismissControl.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)
        view.addSubview(dismissControl)

        tray.backgroundColor = .clear
        view.addSubview(tray)

        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.showsVerticalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(ArchiveTrayCell.self, forCellWithReuseIdentifier: ArchiveTrayCell.reuseID)
        collection.register(
            ArchiveArcHeaderCell.self, forCellWithReuseIdentifier: ArchiveArcHeaderCell.reuseID)

        pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    func setItems(_ items: [ArchiveTrayItem]) {
        self.items = items
        if collection.superview != nil { collection.reloadData() }
        // The closed peek exists only when there are cells to peek, so a
        // change in emptiness repositions the closed arc.
        applyProgress()
    }

    /// Applies live download progress to the cells that have it, without a
    /// reload — progress ticks arrive several times a second and must not tear
    /// down cells (or restart their thumbnail loads) while the arc is open.
    func setDownloadProgress(_ progress: [UUID: Double]) {
        guard progress != downloadProgress else { return }
        downloadProgress = progress
        for case let cell as ArchiveTrayCell in collection.visibleCells {
            cell.applyDownloadProgress(progress)
        }
    }

    /// Re-evaluates the host's right-edge condition. Paging onto the last card
    /// animates the closed arc from fully offscreen to its cell peek; paging
    /// away retracts it and closes an open arc defensively.
    func refreshPullAvailability(animated: Bool) {
        setPullAvailable(delegate?.archiveTrayCanPull(self) ?? false, animated: animated)
    }

    /// Closes an open arc. Surface-owned item transitions use this to keep the
    /// drawer dismissal in lockstep with their own animation.
    func dismiss(animated: Bool) {
        setOpen(false, animated: animated)
    }

    /// Updates availability from an in-flight carousel target. This does not
    /// consult `canPull`, whose current-index answer intentionally lags until
    /// the card transition reaches its swap point.
    func setPullAvailable(_ available: Bool, animated: Bool) {
        guard available != pullAvailable else { return }
        pullAvailable = available
        if !available { progress = 0 }
        let changes = { self.applyProgress() }
        if animated, laidOutSize.width > 0, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.32, delay: 0,
                usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
    }

    /// Fades the arc in lockstep with the card chrome — the same 0.32s
    /// ease-in-out the carousel uses for its side-card peeks and scrub strip.
    /// Hiding an open arc closes it first so the shifted card is never left
    /// stranded behind an invisible drawer.
    func setChromeHidden(_ hidden: Bool, animated: Bool) {
        guard hidden != chromeHidden else { return }
        chromeHidden = hidden
        if hidden, progress > 0.001 { setOpen(false, animated: animated) }
        let changes = { self.tray.alpha = hidden ? 0 : 1 }
        if animated {
            UIView.animate(
                withDuration: 0.32, delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
                animations: changes)
        } else {
            changes()
        }
    }

    func layout(in bounds: CGRect, safeAreaInsets: UIEdgeInsets) {
        guard bounds.size.width > 0 else { return }
        let isFirstLayout = laidOutSize == .zero
        laidOutSize = bounds.size
        if isFirstLayout { pullAvailable = delegate?.archiveTrayCanPull(self) ?? false }
        dismissControl.frame = bounds
        let width = Self.openWidth(forHostWidth: bounds.width)
        let top = safeAreaInsets.top + 8
        let bottom = safeAreaInsets.bottom + 8
        tray.bounds = CGRect(x: 0, y: 0, width: width, height: max(0, bounds.height - top - bottom))
        tray.center.y = top + tray.bounds.height / 2
        collection.frame = tray.bounds
        // The 56pt margin leaves trailing slack, which is what lets
        // off-apex cells drift rightward along the arc without leaving the
        // screen immediately.
        arcLayout.itemSize = CGSize(width: max(0, floor(width) - 56), height: 128)
        arcLayout.radius = max(tray.bounds.height, 400) * 1.4
        arcLayout.invalidateLayout()
        applyProgress()
    }

    @objc private func dismissTapped() { setOpen(false, animated: true) }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard laidOutSize.width > 0 else { return }
        switch gesture.state {
        case .began:
            panStartProgress = progress
        case .changed:
            let travel = max(1, Self.openWidth(forHostWidth: laidOutSize.width) - Self.peek)
            progress = min(max(panStartProgress - gesture.translation(in: host?.view).x / travel, 0), 1)
            applyProgress()
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: host?.view).x
            setOpen(velocity < -220 || (velocity <= 220 && progress >= 0.42), animated: true)
        default:
            break
        }
    }

    private func setOpen(_ open: Bool, animated: Bool) {
        progress = open ? 1 : 0
        let changes = { self.applyProgress() }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.36, delay: 0,
                usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
    }

    private func applyProgress() {
        guard laidOutSize.width > 0 else { return }
        let width = Self.openWidth(forHostWidth: laidOutSize.width)
        // Closed, the arc is wholly offscreen — unless the rightmost card is
        // centered AND the archive has items, when the apex cells peek in
        // at the tray's pull affordance.
        if pullAvailable, !items.isEmpty, collection.superview == nil {
            tray.addSubview(collection)
            collection.reloadData()
        }
        let closedX = pullAvailable && !items.isEmpty
            ? laidOutSize.width - Self.peek
            : laidOutSize.width
        let openX = laidOutSize.width - width
        tray.frame.origin.x = closedX + (openX - closedX) * progress
        // The card clears the arc's full region.
        let shift = -width * progress
        shiftContribution.apply(shift, to: delegate?.archiveTrayShiftedViews(self) ?? [])
        delegate?.archiveTray(self, openStateDidChange: progress > 0.001)
        dismissControl.isHidden = progress < 0.01
        dismissControl.alpha = progress * 0.18
    }

    #if DEBUG
    var isPullAvailableForTesting: Bool { pullAvailable }
    var trayFrameForTesting: CGRect { tray.frame }
    var trayAlphaForTesting: CGFloat { tray.alpha }
    var itemSizeForTesting: CGSize { arcLayout.itemSize }
    var headerTitleForTesting: String { ArchiveArcHeaderCell.title }
    func contextMenuForTesting(itemAt index: Int) -> UIMenu {
        contextMenu(for: items[index], sourceView: collection)
    }
    func setOpenForTesting(_ open: Bool) { setOpen(open, animated: false) }
    /// Item 0 is the arc header, hence the offset on both hooks below.
    func cellForTesting(itemAt index: Int) -> UICollectionViewCell? {
        collection.layoutIfNeeded()
        return collection.cellForItem(at: IndexPath(item: index + 1, section: 0))
    }
    /// The fraction the item's own cell is drawing, or nil when it draws no bar.
    func cellDownloadProgressForTesting(itemAt index: Int) -> Float? {
        (cellForTesting(itemAt: index) as? ArchiveTrayCell)?.downloadProgressForTesting
    }
    #endif
}

extension ArchiveTrayController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan else { return true }
        return ArchiveTrayPullPolicy.shouldBeginPull(
            progress: progress,
            chromeHidden: chromeHidden,
            hasContent: !items.isEmpty,
            canPull: delegate?.archiveTrayCanPull(self) ?? false,
            cardClaimsDrag: delegate?.archiveTray(
                self, cardClaimsDragAt: pan.location(in: host?.view)) ?? false,
            velocity: pan.velocity(in: host?.view))
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }
}

extension ArchiveTrayController: UICollectionViewDataSource, UICollectionViewDelegate {
    /// Item 0 is always the "archive" header cell; archive entries follow.
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count + 1
    }

    func collectionView(
        _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        if indexPath.item == 0 {
            return collectionView.dequeueReusableCell(
                withReuseIdentifier: ArchiveArcHeaderCell.reuseID, for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ArchiveTrayCell.reuseID, for: indexPath) as! ArchiveTrayCell
        let item = items[indexPath.item - 1]
        cell.configure(with: item, downloadProgress: downloadProgress[item.id])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item > 0 else { return }
        items[indexPath.item - 1].tap()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPath.item > 0 else { return nil }
        let item = items[indexPath.item - 1]
        let sourceView = collectionView.cellForItem(at: indexPath) ?? collectionView
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            self?.contextMenu(for: item, sourceView: sourceView)
        })
    }

    private func contextMenu(for item: ArchiveTrayItem, sourceView: UIView) -> UIMenu {
        var actions: [UIMenuElement] = [
            UIAction(
                title: L10n.string("CardDeck_archiveTray_unarchiveAction"),
                image: UIImage(systemName: "tray.and.arrow.up")
            ) { _ in item.unarchive(sourceView) },
            UIAction(
                title: L10n.string("Common_share"), image: UIImage(systemName: "square.and.arrow.up")
            ) { _ in item.share(sourceView) },
        ]
        actions += item.additionalMenuActions?() ?? []
        if let delete = item.delete {
            actions.append(UIAction(
                title: L10n.string("Common_delete"), image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in delete() })
        }
        return UIMenu(children: actions)
    }

}

/// The arc's leading cell: the pane's "archive" title, positioned and tilted
/// by the same arc math as the item cells so it scrolls with them.
private final class ArchiveArcHeaderCell: UICollectionViewCell {
    static let reuseID = "ArchiveArcHeaderCell"
    static let title = L10n.string("CardDeck_archiveTray_header_title")
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .header
        accessibilityLabel = L10n.string("CardDeck_archiveTray_header_accessibilityLabel")
        label.text = Self.title
        label.font = UIFontMetrics(forTextStyle: .title3)
            .scaledFont(for: .systemFont(ofSize: 20, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.textColor = LunaColors.primaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

private final class ArchiveTrayCell: UICollectionViewCell {
    static let reuseID = "ArchiveTrayCell"
    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let footerLabel = UILabel()
    private let unavailableIcon = UIImageView(image: UIImage(systemName: "arrow.down.circle.dotted"))
    /// Shown in place of the dotted glyph while this archived item is being
    /// re-downloaded, so the progress lives on the item itself.
    private let downloadProgressBar = MoonHorizonProgressBar()
    private var imageCompactConstraint: NSLayoutConstraint!
    private var imageFillConstraint: NSLayoutConstraint!
    private var representedID: UUID?
    private var unarchive: ((UIView) -> Void)?
    private var isAvailable = true
    private var isDownloading = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        contentView.backgroundColor = LunaColors.tertiaryBackground
        contentView.layer.cornerRadius = 16
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        titleLabel.font = .preferredFont(forTextStyle: .caption1)
        titleLabel.textColor = LunaColors.primaryText
        titleLabel.numberOfLines = 3
        footerLabel.font = .preferredFont(forTextStyle: .caption2)
        footerLabel.textColor = LunaColors.secondaryText
        unavailableIcon.tintColor = LunaColors.primaryText
        unavailableIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 25)
        downloadProgressBar.isHidden = true
        for child in [imageView, titleLabel, footerLabel, unavailableIcon, downloadProgressBar] {
            child.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(child)
        }
        imageCompactConstraint = imageView.widthAnchor.constraint(
            equalTo: contentView.widthAnchor, multiplier: 0.42)
        imageFillConstraint = imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            imageCompactConstraint,
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            footerLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            footerLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            footerLabel.topAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor, constant: 4),
            footerLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            unavailableIcon.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            unavailableIcon.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
            downloadProgressBar.leadingAnchor.constraint(
                equalTo: imageView.leadingAnchor, constant: 10),
            downloadProgressBar.trailingAnchor.constraint(
                equalTo: imageView.trailingAnchor, constant: -10),
            downloadProgressBar.bottomAnchor.constraint(
                equalTo: imageView.bottomAnchor, constant: -8),
            downloadProgressBar.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        representedID = nil
        unarchive = nil
        accessibilityCustomActions = nil
        imageView.image = nil
        isDownloading = false
        downloadProgressBar.isHidden = true
        super.prepareForReuse()
    }

    func configure(with item: ArchiveTrayItem, downloadProgress: Double?) {
        representedID = item.id
        unarchive = item.unarchive
        titleLabel.text = item.title
        footerLabel.text = item.footer
        imageCompactConstraint.isActive = item.showsMetadata
        imageFillConstraint.isActive = !item.showsMetadata
        titleLabel.isHidden = !item.showsMetadata
        footerLabel.isHidden = !item.showsMetadata
        isAvailable = item.isAvailable
        setDownloadProgress(downloadProgress, animated: false)
        accessibilityLabel = [item.title, item.footer].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = item.isAvailable
            ? L10n.string("CardDeck_archiveTray_item_openHint")
            : L10n.string("CardDeck_archiveTray_item_downloadHint")
        accessibilityCustomActions = [UIAccessibilityCustomAction(
            name: L10n.string("CardDeck_archiveTray_unarchiveAction"), target: self,
            selector: #selector(performAccessibilityUnarchive))]
        item.loadImage { [weak self] image in
            DispatchQueue.main.async {
                guard self?.representedID == item.id else { return }
                self?.imageView.image = image
            }
        }
    }

    /// Follows an in-flight re-download of THIS item, if the map names it.
    func applyDownloadProgress(_ progress: [UUID: Double]) {
        guard let representedID else { return }
        setDownloadProgress(progress[representedID], animated: true)
    }

    /// A downloading cell reads as active work rather than missing media: the
    /// dotted "tap to download" glyph and the unavailable dimming both give way
    /// to the bar until the transfer ends.
    private func setDownloadProgress(_ value: Double?, animated: Bool) {
        isDownloading = value != nil
        downloadProgressBar.isHidden = !isDownloading
        unavailableIcon.isHidden = isAvailable || isDownloading
        contentView.alpha = isAvailable || isDownloading ? 1 : 0.64
        if let value {
            downloadProgressBar.setProgress(Float(value), animated: animated)
        }
    }

    @objc private func performAccessibilityUnarchive() -> Bool {
        guard let unarchive else { return false }
        unarchive(self)
        return true
    }

    #if DEBUG
    var downloadProgressForTesting: Float? {
        downloadProgressBar.isHidden ? nil : downloadProgressBar.progress
    }
    #endif
}
