import AppKit

/// グリッドの1セルに描く内容。従来の SwiftUI セル（GridItemView＋GridItemOverlay＋ファイル名）と同じ情報。
struct MediaGridCellState: Equatable {
    var name: String
    var thumbnailSize: CGFloat
    var isSelected: Bool
    /// カレント（詳細ペインの画像・キー操作と範囲選択の基準）。
    var isCurrent: Bool = false
    var showsOverlay: Bool
    var colorLabel: NSColor?
    var flagStatus: Int
    var rating: Int
    var isFavorite: Bool
}

/// グリッドのセル。SwiftUI のホストを使わず AppKit で描き、幅が変わっても位置が動くだけにする。
///
/// サムネイルはレイヤーの contents に置き、拡大縮小と色の変換を Core Animation（GPU）に任せる。
/// セルを描き直しても、サムネイルを CPU で描き直したり色変換したりしない。
final class MediaGridCellView: NSView {
    var state: MediaGridCellState? {
        didSet {
            guard state != oldValue else { return }
            // ファイル名・選択枠が変わるときだけ本体を描き直す（印だけの変化は重ねたビューで描く）。
            if state?.name != oldValue?.name || state?.isSelected != oldValue?.isSelected
                || state?.isCurrent != oldValue?.isCurrent || state?.thumbnailSize != oldValue?.thumbnailSize {
                needsDisplay = true
            }
            overlayView.state = state
            // 何も印がないセルは重ねたビューを隠し、描画用のメモリを確保しない。
            overlayView.isHidden = !(state.map(MediaGridOverlayView.hasMarks) ?? false)
            if state?.thumbnailSize != oldValue?.thumbnailSize { needsLayout = true }
        }
    }
    var thumbnail: CGImage? {
        didSet {
            thumbnailView.image = thumbnail
            updatePlaceholderSymbol()
        }
    }
    var isLoading = false { didSet { updatePlaceholderSymbol() } }

    /// 読み込めなかったときだけ「写真」の記号を出す。出し入れが変わるときだけ描き直す。
    private var showsPlaceholderSymbol = false
    private func updatePlaceholderSymbol() {
        let shows = thumbnail == nil && !isLoading
        if shows != showsPlaceholderSymbol {
            showsPlaceholderSymbol = shows
            needsDisplay = true
        }
    }

    private let thumbnailView = ThumbnailLayerView()
    private let overlayView = MediaGridOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // ファイル名などの描画命令は別スレッドで実行させる。
        layer?.drawsAsynchronously = true
        addSubview(thumbnailView)
        addSubview(overlayView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    /// クリックやドラッグはコレクションビューで受ける。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let nameAttributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        return [.font: NSFont.preferredFont(forTextStyle: .caption1),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph]
    }()

    /// サムネイルの枠（セルの上端から 5pt、中央寄せ）。
    func thumbnailRect(in bounds: NSRect) -> NSRect {
        let side = state?.thumbnailSize ?? 0
        return NSRect(x: ((bounds.width - side) / 2).rounded(), y: 5, width: side, height: side)
    }

    override func layout() {
        super.layout()
        let frame = thumbnailRect(in: bounds)
        thumbnailView.frame = frame
        overlayView.frame = frame
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        if state.isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        if state.isCurrent {
            // 選択の背景とは別に、カレントを枠線で示す（アクセントカラーなのでライト・ダーク両方で見える）。
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            border.lineWidth = 2
            border.stroke()
        }
        let frame = thumbnailRect(in: bounds)
        if showsPlaceholderSymbol {
            if let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: nil) {
                let tinted = symbol.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? symbol
                let size = NSSize(width: 18, height: 14)
                tinted.draw(in: NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                       width: size.width, height: size.height))
            }
        }
        let nameRect = NSRect(x: 5, y: frame.maxY + 4, width: bounds.width - 10, height: bounds.height - frame.maxY - 4)
        (state.name as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: Self.nameAttributes)
    }
}

private class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// サムネイルをレイヤーの contents として表示する（CPU で描かない）。
/// 画像がない間は灰色の下地をレイヤーの背景色で表す。
private final class ThumbnailLayerView: PassThroughView {
    var image: CGImage? {
        didSet { if image !== oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.contentsGravity = .resizeAspect
        layer.minificationFilter = .trilinear
        layer.contents = image
        layer.backgroundColor = image == nil ? NSColor.gray.withAlphaComponent(0.1).cgColor : nil
    }
}

/// サムネイルの上に重ねる印（選択、カラーラベル・フラグ、星・お気に入り）。従来の GridItemOverlay と同じ配置。
private final class MediaGridOverlayView: PassThroughView {
    var state: MediaGridCellState? { didSet { if state != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.drawsAsynchronously = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    static func hasMarks(_ state: MediaGridCellState) -> Bool {
        state.isSelected || (state.showsOverlay
            && (state.colorLabel != nil || state.flagStatus != 0 || state.rating > 0 || state.isFavorite))
    }

    private func drawSymbol(_ name: String, color: NSColor, size: CGFloat, at point: NSPoint) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: [color])))
        else { return }
        image.draw(in: NSRect(origin: point, size: image.size))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        let frame = bounds
        if state.isSelected, let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white, .systemBlue])) {
            let size = check.size
            check.draw(in: NSRect(x: frame.maxX - size.width - 4, y: frame.maxY - size.height - 4,
                                  width: size.width, height: size.height))
        }
        guard state.showsOverlay else { return }

        var x = frame.minX
        let top = frame.minY
        if let color = state.colorLabel {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: top, width: 10, height: 10)).fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: x + 1, y: top + 1, width: 8, height: 8)).fill()
            x += 12
        }
        if state.flagStatus != 0 {
            drawSymbol(state.flagStatus == 1 ? "flag.fill" : "flag.slash.fill",
                       color: state.flagStatus == 1 ? .systemGreen : .systemRed, size: 7, at: NSPoint(x: x, y: top))
        }

        var starX = frame.minX
        let bottom = frame.maxY - 9
        for _ in 0..<max(0, state.rating) {
            drawSymbol("star.fill", color: .systemYellow, size: 7, at: NSPoint(x: starX, y: bottom))
            starX += 9
        }
        if state.isFavorite {
            drawSymbol("heart.fill", color: .systemPink, size: 7, at: NSPoint(x: starX, y: bottom))
        }
    }
}

/// グリッドのセル（コレクションビューの項目）。サムネイルは見えている間だけ読み込む。
final class MediaGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("MediaGridItem")
    private var loadTask: Task<Void, Never>?
    private var loadedKey: String?
    var cellView: MediaGridCellView { view as! MediaGridCellView }

    override func loadView() {
        view = MediaGridCellView(frame: .zero)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        loadedKey = nil
        cellView.isLoading = true
        cellView.thumbnail = nil
    }

    @MainActor
    func configure(item: FileItem, state: MediaGridCellState) {
        cellView.state = state
        cellView.setAccessibilityLabel(item.name)
        let size = ThumbnailGenerator.visibleThumbnailSize(for: state.thumbnailSize)
        let key = "\(item.id)|\(size.width)|\(item.modificationDate?.timeIntervalSince1970 ?? 0)"
        guard key != loadedKey else { return }
        loadedKey = key
        loadTask?.cancel()
        cellView.isLoading = true
        loadTask = Task { @MainActor [weak self] in
            let image = await ThumbnailGenerator.shared.loadVisibleThumbnail(
                for: item.url, id: item.uuid, size: size, orientation: item.orientation,
                revision: item.modificationDate)
            guard let self, !Task.isCancelled, self.loadedKey == key else { return }
            self.cellView.thumbnail = image.flatMap(AsyncThumbnailView.displayImage)
            self.cellView.isLoading = false
        }
    }
}
