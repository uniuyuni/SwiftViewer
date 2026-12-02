import SwiftUI

struct AsyncThumbnailView: View {
    let url: URL
    let size: CGSize
    var id: UUID? = nil
    var orientation: Int? = nil
    var revision: Date? = nil

    /// 描画のたびに NSImage から CGImage を取り出さないよう、読み込み時に一度だけ変換して持つ。
    @State private var image: CGImage?
    @State private var isLoading = false
    @State private var isVisible = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.gray.opacity(0.1)
                if isLoading {
                    ProgressView().scaleEffect(0.5)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        // 一覧は表示中のセルだけを作るので、現れている間を「見えている」とみなす。
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .task(id: request) {
            guard isVisible else { return }
            isLoading = true
            let result = await ThumbnailGenerator.shared.loadVisibleThumbnail(
                for: url, id: id, size: request.size,
                orientation: orientation, revision: revision)
            guard !Task.isCancelled, isVisible else { return }
            image = result.flatMap(Self.displayImage)
            isLoading = false
        }
    }

    /// 表示用に保持する CGImage。NSImage が持つ元の CGImage をそのまま取り出し、
    /// 色空間（ICC）とビット深度を変えない。
    static func displayImage(from image: NSImage) -> CGImage? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private var request: LoadRequest {
        // 丸めて、サイズスライダーの小さな動きで何度もデコードしない。
        let roundedSize = ThumbnailGenerator.visibleThumbnailSize(for: max(size.width, size.height))
        return LoadRequest(url: url, id: id, orientation: orientation, revision: revision, size: roundedSize, isVisible: isVisible)
    }

    private struct LoadRequest: Equatable {
        let url: URL
        let id: UUID?
        let orientation: Int?
        let revision: Date?
        let size: CGSize
        let isVisible: Bool
    }
}
