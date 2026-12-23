import SwiftUI
import CoreData

struct DetailView: View {
    @ObservedObject var viewModel: MainViewModel
    
    // Helper to find the MediaItem corresponding to the selected FileItem
    private var selectedMediaItem: MediaItem? {
        guard let currentFile = viewModel.currentFile, viewModel.appMode == .catalog else { return nil }
        let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "originalPath == %@", currentFile.url.path)
        request.fetchLimit = 1
        return try? PersistenceController.shared.container.viewContext.fetch(request).first
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // Main Content (Image/Video)
            ZStack {
                Color(nsColor: .windowBackgroundColor) // Background
                
                if viewModel.selectedFiles.count > 1 {
                    // Multi-selection state
                    VStack {
                        Image(systemName: "square.stack.3d.down.right")
                            .font(.system(size: 64))
                            .foregroundStyle(.secondary)
                        Text("\(viewModel.selectedFiles.count) items selected")
                            .font(.title2)
                            .padding()
                    }
                } else if let item = viewModel.currentFile {
                    if FileConstants.allowedVideoExtensions.contains(item.url.pathExtension.lowercased()) {
                        VideoPlayerView(url: item.url)
                    } else {
                        ZoomableImageView(item: item, viewModel: viewModel)
                    }
                } else {
                    if #available(macOS 14.0, *) {
                        ContentUnavailableView {
                            Label("No Selection", systemImage: "photo.badge.plus")
                        } description: {
                            Text("Select an item from the grid to view details.")
                        }
                    } else {
                        VStack {
                            Image(systemName: "photo")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("Select an item from the grid to view details.")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 100)
        // Hidden button for Space key shortcut
        .background {
            Button("") {
                let urls: [URL]
                if !viewModel.selectedFiles.isEmpty {
                    urls = viewModel.selectedFiles.map { $0.url }
                } else if let item = viewModel.currentFile {
                    urls = [item.url]
                } else {
                    urls = []
                }
                
                if !urls.isEmpty {
                    QuickLookService.shared.toggleQuickLook(for: urls)
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            .opacity(0)
        }
    }

    private func colorFromString(_ name: String) -> Color {
        switch name {
        case "Red": return .red
        case "Yellow": return .yellow
        case "Green": return .green
        case "Blue": return .blue
        case "Purple": return .purple
        default: return .gray
        }
    }
}

/// 画面に収めて見ている画像の全画素版を、拡大に備えて裏で読み始めるまでの時間（設定）。
enum FullImageLoadDelay {
    static let key = "fullImageLoadDelay"
    /// 既定は 0.6 秒。負の値は「拡大したときだけ読む」。
    static let defaultValue: Double = 0.6
    static let never: Double = -1
    static let choices: [Double] = [0, 0.3, 0.6, 1, 2, never]

    /// 待つ秒数。nil なら見続けても読まない（拡大したときだけ読む）。
    static func seconds(_ value: Double) -> TimeInterval? { value < 0 ? nil : value }

    static var current: TimeInterval? {
        seconds(UserDefaults.standard.object(forKey: key) as? Double ?? defaultValue)
    }

    static func label(_ value: Double) -> String {
        switch value {
        case ..<0: return "拡大したときだけ"
        case 0: return "すぐ"
        default: return "\(value.formatted()) 秒"
        }
    }
}

@MainActor
final class PreviewZoomReadout: ObservableObject {
    @Published private(set) var percent: Int?

    func update(scale: CGFloat?) {
        let value = scale.map { Int(($0 * 100).rounded()) }
        if percent != value { percent = value }
    }
}

@MainActor
final class PreviewZoomInteraction: ObservableObject {
    struct Transform: Equatable {
        var scale: CGFloat?
        var offset: CGSize = .zero
    }

    @Published private(set) var transform = Transform()
    private var dragTranslation: CGSize = .zero

    func update(_ next: Transform, imageSize: CGSize, viewport: CGSize) {
        let offset = next.scale.map { scale in
            let x = max(0, (imageSize.width * scale - viewport.width) / 2)
            let y = max(0, (imageSize.height * scale - viewport.height) / 2)
            return CGSize(width: min(x, max(-x, next.offset.width)), height: min(y, max(-y, next.offset.height)))
        } ?? .zero
        let clamped = Transform(scale: next.scale, offset: offset)
        if transform != clamped { transform = clamped }
    }

    func drag(to translation: CGSize, imageSize: CGSize, viewport: CGSize) {
        let offset = CGSize(width: transform.offset.width + translation.width - dragTranslation.width,
                            height: transform.offset.height + translation.height - dragTranslation.height)
        dragTranslation = translation
        update(Transform(scale: transform.scale, offset: offset), imageSize: imageSize, viewport: viewport)
    }

    func endDrag() {
        dragTranslation = .zero
    }

    func scroll(by delta: CGFloat, at location: CGPoint, imageSize: CGSize, viewport: CGSize) {
        let scale = transform.scale ?? min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let next = min(50, max(0.01, scale * exp(delta)))
        let ratio = next / scale
        let offset = CGSize(
            width: transform.offset.width * ratio - (location.x - viewport.width / 2) * (ratio - 1),
            height: transform.offset.height * ratio - (location.y - viewport.height / 2) * (ratio - 1))
        update(Transform(scale: next, offset: offset), imageSize: imageSize, viewport: viewport)
    }
}

@MainActor
final class PreviewCursorReadout: ObservableObject {
    struct Sample: Equatable {
        let point: CGPoint
        let rgb: PixelRGB?
    }

    @Published private(set) var sample: Sample?

    func update(_ value: Sample?) {
        if sample != value { sample = value }
    }
}

/// 詳細ペインが隠れているか（「ファイル一覧のみ」やプレビュー非表示）。隠れている間は画像を読まない。
private struct PreviewPaneHiddenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isPreviewPaneHidden: Bool {
        get { self[PreviewPaneHiddenKey.self] }
        set { self[PreviewPaneHiddenKey.self] = newValue }
    }
}

struct ZoomableImageView: View {
    let item: FileItem
    let viewModel: MainViewModel
    var isSecondary = false

    /// 全画素版（RAW は埋め込みプレビュー、元ファイルが無ければカタログの保存画像）。
    @State private var full: ThumbnailGenerator.DetailImage?
    /// 画面に収めた表示用に、表示の大きさへ Image I/O で縮めた版。
    @State private var fitted: ThumbnailGenerator.DetailImage?
    /// 表示中の画像がどの要求のものか（縮めた版と全画素版の入れ替えを見分ける）。
    @State private var shownRequest: ImageRequest?
    /// 縮めた版を使える画像の表示上の大きさと、その要求。
    @State private var fittableSize: CGSize?
    @State private var fittableRequest: ImageRequest?
    @StateObject private var zoom = PreviewZoomInteraction()
    @GestureState private var isDragging = false
    @State private var viewport: CGSize = .zero
    @State private var offline = false
    @State private var finishedLoading = false
    @State private var isLoading = true
    @State private var scrollMonitor: Any?
    @State private var pointer = Pointer()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isPreviewPaneHidden) private var paneHidden

    private var transform: PreviewZoomInteraction.Transform { zoom.transform }

    /// 倍率や位置の基準にする画像（表示上の大きさは全画素版も縮めた版も同じ）。
    private var image: ThumbnailGenerator.DetailImage? { full ?? fitted }

    /// 画面に収めた表示の近くでは縮めた版を、拡大したら全画素版を描く。
    private func displayed(fit: CGFloat, scale: CGFloat) -> ThumbnailGenerator.DetailImage? {
        if let fitted, full == nil || scale <= fit * 1.01 { return fitted }
        return full
    }

    /// 縮めた版を作る長辺の画素数（64 単位に切り上げ）。全画素とあまり変わらないなら nil（全画素版を描く）。
    private var fittedEdge: Int? {
        guard fittableRequest == request, let size = fittableSize,
              viewport.width > 0, viewport.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let edge = longest * min(viewport.width / size.width, viewport.height / size.height) * displayScale
        guard edge * 1.25 < longest else { return nil }
        return Int((edge / 64).rounded(.up)) * 64
    }

    private struct LoadRequest: Equatable {
        let request: ImageRequest
        let hidden: Bool
    }

    private struct FittedRequest: Equatable {
        let request: ImageRequest
        let edge: Int?
    }

    /// 画面に収めた大きさより拡大しているか。
    private var isZoomedIn: Bool {
        guard let size = fittableSize, let scale = transform.scale,
              viewport.width > 0, viewport.height > 0 else { return false }
        return scale > min(viewport.width / size.width, viewport.height / size.height) * 1.01
    }

    private final class Pointer {
        var location: CGPoint?
        var bitmap: NSBitmapImageRep?
        var bitmapSource: CGImage?
    }

    private struct ImageRequest: Equatable {
        let id: String
        let url: URL
        let revision: Date?
    }

    private var request: ImageRequest {
        ImageRequest(id: item.id, url: item.url, revision: item.modificationDate)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image, geometry.size.width > 0, geometry.size.height > 0 {
                    let fit = fitScale(for: image, in: geometry.size)
                    let scale = transform.scale ?? fit

                    let shown = displayed(fit: fit, scale: scale) ?? image

                    Image(decorative: shown.pixels, scale: 1)
                        // 全画素版を 100% を超えて拡大したときだけ、画素を角のまま見せる。
                        .interpolation(!isSecondary && scale > 1 && shown.isComplete ? .none : .high)
                        .resizable()
                        // HDR の画像は、対応ディスプレイでは 1.0 を超える明るさのまま表示する。
                        .allowedDynamicRange(.high)
                        .frame(width: image.size.width * fit, height: image.size.height * fit)
                        .scaleEffect(scale / fit)
                        .offset(x: transform.offset.width, y: transform.offset.height)

                    if offline {
                        VStack {
                            Spacer()
                            Text("File Offline (Preview)")
                                .font(.caption)
                                .padding(8)
                                .background(.ultraThinMaterial)
                                .cornerRadius(8)
                                .padding(.bottom, 20)
                        }
                    }
                } else if offline {
                    ContentUnavailableView(
                        "File Offline", systemImage: "externaldrive.badge.xmark",
                        description: Text("Original file not found."))
                } else if finishedLoading {
                    ContentUnavailableView(
                        "No Preview Available", systemImage: "eye.slash",
                        description: Text("This file has no preview image."))
                } else {
                    PreviewLoadingIndicator()
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .clipped()
            .gesture(SpatialTapGesture().onEnded { zoomOnClick(at: $0.location) })
            .simultaneousGesture(DragGesture()
                .updating($isDragging) { _, dragging, _ in dragging = true }
                .onChanged { value in
                    guard !isLoading, let image, transform.scale != nil else { return }
                    zoom.drag(to: value.translation, imageSize: image.size, viewport: viewport)
                    persistZoom(image: image)
                }
                .onEnded { _ in zoom.endDrag() })
            .onChange(of: isDragging) { _, dragging in
                if !dragging { zoom.endDrag() }
            }
            .onChange(of: geometry.size, initial: true) { _, size in
                viewport = size
                if let image {
                    zoom.update(transform, imageSize: image.size, viewport: size)
                    updateZoomReadout()
                }
            }
            .onContinuousHover { phase in
                guard !isSecondary else { return }
                switch phase {
                case .active(let location):
                    pointer.location = location
                    if viewModel.isInspectorVisible { updateCursor(at: location) }
                case .ended:
                    pointer.location = nil
                    viewModel.previewCursor.update(nil)
                }
            }
        }
        .task(id: LoadRequest(request: request, hidden: paneHidden)) { await loadImage() }
        .task(id: FittedRequest(request: request, edge: paneHidden ? nil : fittedEdge)) { await loadFitted() }
        .onAppear {
            guard !isSecondary, scrollMonitor == nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                guard !isLoading, let location = pointer.location, let image, viewport.width > 0, viewport.height > 0,
                      event.window === NSApp.keyWindow, NSApp.keyWindow != viewModel.subWindow else { return event }
                let step = event.deltaY * 0.05
                guard abs(step) >= 0.001 else { return event }
                // イベント間で確定済みの位置を使い、前の入力に対するアニメーションを作らない。
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    zoom.scroll(by: step, at: location, imageSize: image.size, viewport: viewport)
                    persistZoom(image: image)
                }
                return nil
            }
        }
        .onDisappear {
            if let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
                scrollMonitor = nil
            }
            if !isSecondary {
                viewModel.previewZoom.update(scale: nil)
                viewModel.previewCursor.update(nil)
            }
        }
    }

    private func loadImage() async {
        if paneHidden {
            // 隠れている間は読まない。選択が変わったら前の画像を捨て、表示したときに前の画像が出ないようにする。
            if shownRequest != request {
                withTransaction(Self.immediate) {
                    full = nil
                    fitted = nil
                    shownRequest = nil
                    pointer.bitmap = nil
                    finishedLoading = false
                    offline = false
                }
            }
            return
        }
        isLoading = true
        zoom.endDrag()
        if image == nil {
            finishedLoading = false
            offline = false
        }
        if !isSecondary { viewModel.previewCursor.update(nil) }
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
        let generator = ThumbnailGenerator.shared

        // 縮めた版を使える画像なら（作るのは loadFitted）、全画素版は拡大したとき、
        // または同じ画像を少し見続けたときに読む。次々送っている間は全画素を展開しない。
        let size = await generator.fittableDetailSize(for: item)
        guard !Task.isCancelled else { return }
        fittableSize = size
        fittableRequest = request
        if size != nil {
            // 待ち時間は設定で変えられる。「拡大したときだけ」なら見続けても読まない。
            let delay = FullImageLoadDelay.current
            let deadline = delay.map { Date().addingTimeInterval($0) } ?? .distantFuture
            while Date() < deadline, fittedEdge != nil, !isZoomedIn {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
            }
        }

        let result = await generator.resolveDetailImage(
            // 画面の大きさはポイントなので、Retina では倍率を掛けて画素数にする。
            for: item, previewSide: max(screen.width, screen.height) * displayScale)
        guard !Task.isCancelled else { return }

        // 選択が変わっても、次の画像が用意できるまで現在の描画を保持する。
        withTransaction(Self.immediate) {
            offline = result.offline
            finishedLoading = true
            isLoading = false
            if let resolved = result.image {
                present(resolved)
            } else if shownRequest == request, fitted != nil {
                // 全画素を読めなかったときは、縮めた版を残す。
            } else {
                full = nil
                fitted = nil
                shownRequest = nil
                pointer.bitmap = nil
            }
            updateZoomReadout()
        }
    }

    private static var immediate: Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        return transaction
    }

    /// 表示の大きさに縮めた版を作る。表示の大きさが変わったら作り直す。
    private func loadFitted() async {
        guard let edge = fittedEdge, let size = fittableSize else { return }
        if image == nil {
            // 何も表示していないとき（隠れていたペインを表示した直後など）は、ペインが広がり終わるのを
            // 少しだけ待ってから 1 回だけ作る。広がる途中の大きさごとに展開し直さない。
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
        } else if fitted != nil, shownRequest == request {
            // ペインの大きさを変えている間は作り直しを待つ。
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
        }
        guard let image = await ThumbnailGenerator.shared.loadFittedDetailImage(
            for: item, size: size, maxPixelEdge: edge), !Task.isCancelled else { return }
        withTransaction(Self.immediate) {
            offline = false
            finishedLoading = true
            isLoading = false
            present(image)
            updateZoomReadout()
        }
    }

    private func present(_ newImage: ThumbnailGenerator.DetailImage) {
        let sameRequest = shownRequest == request
        // 同じ画像の縮めた版と全画素版を入れ替えるときは、倍率・位置をそのまま保つ。
        let keepsTransform = sameRequest && image?.size == newImage.size
        if !sameRequest {
            full = nil
            fitted = nil
        }
        if newImage.isComplete { full = newImage } else { fitted = newImage }
        shownRequest = request
        pointer.bitmap = nil
        guard !keepsTransform else { return }
        if let scale = viewModel.persistedZoomScale {
            let center = viewModel.persistedZoomCenterNormalized ?? CGPoint(x: 0.5, y: 0.5)
            let offset = CGSize(width: (0.5 - center.x) * newImage.size.width * scale,
                                height: (0.5 - center.y) * newImage.size.height * scale)
            zoom.update(.init(scale: scale, offset: offset), imageSize: newImage.size, viewport: viewport)
        } else {
            zoom.update(.init(), imageSize: newImage.size, viewport: viewport)
        }
    }

    private func zoomOnClick(at location: CGPoint) {
        guard !isLoading, let image, viewport.width > 0, viewport.height > 0 else { return }
        let fit = fitScale(for: image, in: viewport)
        let scale = transform.scale ?? fit
        if transform.scale == nil || abs(scale - fit) < 0.01 {
            let offset = CGSize(width: (viewport.width / 2 + transform.offset.width - location.x) / scale,
                                height: (viewport.height / 2 + transform.offset.height - location.y) / scale)
            zoom.update(.init(scale: 1, offset: offset), imageSize: image.size, viewport: viewport)
        } else {
            zoom.update(.init(), imageSize: image.size, viewport: viewport)
        }
        persistZoom(image: image)
    }

    private func persistZoom(image: ThumbnailGenerator.DetailImage) {
        viewModel.persistedZoomScale = transform.scale
        viewModel.persistedZoomCenterNormalized = transform.scale.map {
            CGPoint(x: 0.5 - transform.offset.width / (image.size.width * $0),
                    y: 0.5 - transform.offset.height / (image.size.height * $0))
        }
        updateZoomReadout()
    }

    private func fitScale(for image: ThumbnailGenerator.DetailImage, in size: CGSize) -> CGFloat {
        min(size.width / image.size.width, size.height / image.size.height)
    }

    private func updateZoomReadout() {
        guard !isSecondary else { return }
        let zoom = image.flatMap { image in
            finishedLoading && viewport.width > 0 && viewport.height > 0
                ? transform.scale ?? fitScale(for: image, in: viewport)
                : nil
        }
        viewModel.previewZoom.update(scale: zoom)
    }

    private func updateCursor(at location: CGPoint) {
        guard !isLoading, let image, viewport.width > 0, viewport.height > 0 else { return }
        let scale = transform.scale ?? fitScale(for: image, in: viewport)
        let left = (viewport.width - image.size.width * scale) / 2 + transform.offset.width
        let top = (viewport.height - image.size.height * scale) / 2 + transform.offset.height
        let x = Int(floor((location.x - left) / scale))
        let y = Int(floor((location.y - top) / scale))
        guard (0..<Int(image.size.width)).contains(x), (0..<Int(image.size.height)).contains(y) else {
            viewModel.previewCursor.update(nil)
            return
        }
        let point = CGPoint(x: x, y: y)
        guard point != viewModel.previewCursor.sample?.point else { return }
        // 位置は元画像の座標で示し、色は描いている画像（縮めた版なら対応する画素）から読む。
        let shown = displayed(fit: fitScale(for: image, in: viewport), scale: scale) ?? image
        if pointer.bitmap == nil || pointer.bitmapSource !== shown.pixels {
            pointer.bitmap = NSBitmapImageRep(cgImage: shown.pixels)
            pointer.bitmapSource = shown.pixels
        }
        let px = min(shown.pixels.width - 1, x * shown.pixels.width / Int(image.size.width))
        let py = min(shown.pixels.height - 1, y * shown.pixels.height / Int(image.size.height))
        let color = pointer.bitmap?.colorAt(x: px, y: py)?.usingColorSpace(.sRGB)
        viewModel.previewCursor.update(.init(point: point, rgb: color?.mapRGB))
    }
}

private struct PreviewLoadingIndicator: View {
    @State private var visible = false

    var body: some View {
        Color.clear
            .overlay { if visible { ProgressView() } }
            .task {
                do {
                    try await Task.sleep(for: .milliseconds(150))
                    visible = true
                } catch {
                    return
                }
            }
    }
}

private extension NSColor {
    var mapRGB: PixelRGB {
        func component(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(255, value * 255))) }
        return PixelRGB(r: component(redComponent), g: component(greenComponent), b: component(blueComponent))
    }
}
