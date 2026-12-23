import Foundation
import AVFoundation
import CoreGraphics

class VideoThumbnailGenerator {
    static let shared = VideoThumbnailGenerator()
    
    /// 先頭のフレームを長辺 `maxEdge` 画素以内で取り出す。色空間はフレームのまま。
    func generateThumbnail(for url: URL, maxEdge: Int) async -> CGImage? {
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
        
        do {
            return try await generator.image(at: .zero).image
        } catch {
            print("Failed to generate thumbnail for \(url): \(error)")
            return nil
        }
    }
}
