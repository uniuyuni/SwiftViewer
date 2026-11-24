import SwiftUI

struct SubPreviewView: View {
    @ObservedObject var viewModel: MainViewModel
    
    var body: some View {
        ZStack {
            Color.black.edgesIgnoringSafeArea(.all) // Use black for immersive preview
            
            if let item = viewModel.currentFile {
                if FileConstants.allowedVideoExtensions.contains(item.url.pathExtension.lowercased()) {
                    VideoPlayerView(url: item.url)
                } else {
                    ZoomableImageView(item: item, viewModel: viewModel, isSecondary: true)
                }
            } else {
                ContentUnavailableView {
                    Label("No Selection", systemImage: "photo.badge.plus")
                } description: {
                    Text("Select an item to view.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
