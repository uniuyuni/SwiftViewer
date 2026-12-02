import AppKit

/// グリッドの1セルに描く内容。従来の SwiftUI セル（GridItemView＋GridItemOverlay＋ファイル名）と同じ情報。
struct MediaGridCellState: Equatable {
    var name: String
    var thumbnailSize: CGFloat
    var isSelected: Bool
    var showsOverlay: Bool
    var colorLabel: NSColor?
    var flagStatus: Int
    var rating: Int
    var isFavorite: Bool
}

/// グリッドのセル。SwiftUI のホストを使わず AppKit で直接描き、幅が変わっても位置が動くだけにする。
final class MediaGridCellView: NSView {
    var state: MediaGridCellState? { didSet { if state != oldValue { needsDisplay = true } } }
    var thumbnail: CGImage? { didSet { needsDisplay = true } }
    var isLoading = false { didSet { if isLoading != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    /// クリックやドラッグはコレクションビューで受ける。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { false }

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
        return NSRect(x: (bounds.width - side) / 2, y: 5, width: side, height: side)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        if state.isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let frame = thumbnailRect(in: bounds)
        if let thumbnail, let context = NSGraphicsContext.current?.cgContext {
            let scale = min(frame.width / CGFloat(thumbnail.width), frame.height / CGFloat(thumbnail.height))
            let size = NSSize(width: CGFloat(thumbnail.width) * scale, height: CGFloat(thumbnail.height) * scale)
            let rect = NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height)
            context.saveGState()
            // 上下反転した座標系に合わせて画像を描く。
            context.translateBy(x: 0, y: rect.maxY + rect.minY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(thumbnail, in: rect)
            context.restoreGState()
        } else {
            NSColor.gray.withAlphaComponent(0.1).setFill()
            frame.fill()
            if !isLoading, let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: nil) {
                let tinted = symbol.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? symbol
                let size = NSSize(width: 18, height: 14)
                tinted.draw(in: NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                       width: size.width, height: size.height))
            }
        }
        drawOverlay(state, in: frame)

        let nameRect = NSRect(x: 5, y: frame.maxY + 4, width: bounds.width - 10, height: bounds.height - frame.maxY - 4)
        (state.name as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: Self.nameAttributes)
    }

    private func drawSymbol(_ name: String, color: NSColor, size: CGFloat, at point: NSPoint) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: [color])))
        else { return }
        image.draw(in: NSRect(origin: point, size: image.size))
    }

    /// 選択の印、カラーラベル・フラグ、星・お気に入り（従来の GridItemOverlay と同じ配置）。
    private func drawOverlay(_ state: MediaGridCellState, in frame: NSRect) {
        if state.isSelected, let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white, .systemBlue])) {
            let size = check.size
            check.draw(in: NSRect(x: frame.maxX - size.width - 4, y: frame.maxY - size.height - 4,
                                  width: size.width, height: size.height))
        }
        guard state.showsOverlay else { return }

        var x = frame.minX + 0
        let top = frame.minY - 0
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
        view = MediaGridCellView()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        loadedKey = nil
        cellView.thumbnail = nil
        cellView.isLoading = false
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
