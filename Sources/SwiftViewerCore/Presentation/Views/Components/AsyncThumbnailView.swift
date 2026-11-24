import SwiftUI

struct AsyncThumbnailView: View {
    static let viewportName = "CatalogThumbnailViewport"

    let url: URL
    let size: CGSize
    var id: UUID? = nil
    var orientation: Int? = nil
    var revision: Date? = nil
    var viewport: CGSize? = nil

    @State private var image: NSImage?
    @State private var isLoading = false
    @State private var isVisible = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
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
        .onAppear { if viewport == nil { isVisible = true } }
        .onDisappear { isVisible = false }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport else { return true }
            let cell = proxy.frame(in: .named(Self.viewportName))
            return cell.intersects(CGRect(origin: .zero, size: viewport))
        } action: { visible in
            isVisible = visible
        }
        .task(id: request) {
            guard isVisible else { return }
            isLoading = true
            let result = await ThumbnailGenerator.shared.loadVisibleThumbnail(
                for: url, id: id, size: request.size,
                orientation: orientation, revision: revision)
            guard !Task.isCancelled, isVisible else { return }
            image = result
            isLoading = false
        }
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
