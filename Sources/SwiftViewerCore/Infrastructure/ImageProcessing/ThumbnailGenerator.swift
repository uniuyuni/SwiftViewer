import Foundation
import AppKit
import ImageIO
import QuickLookThumbnailing

class ThumbnailGenerator {
    static let shared = ThumbnailGenerator()
    private init() {}
    
    private let concurrencyManager = ImageWorkLimiter()
    private let detailCache: NSCache<NSString, DetailImage> = {
        let cache = NSCache<NSString, DetailImage>()
        cache.countLimit = 3
        // RAW を16ビット浮動小数点で現像した画像（1画素8バイト）も持てる大きさ。
        cache.totalCostLimit = 384 * 1024 * 1024
        return cache
    }()

    final class DetailImage: Sendable {
        let pixels: CGImage
        /// 表示上の大きさ（元画像の画素数）。縮めた版でも元の大きさを持ち、
        /// 全画素版と入れ替えても倍率や表示位置が変わらないようにする。
        let size: CGSize
        /// 元画像の全画素か（false なら表示の大きさに縮めた版）。
        let isComplete: Bool

        init(pixels: CGImage, size: CGSize? = nil, isComplete: Bool = true) {
            self.pixels = pixels
            self.size = size ?? CGSize(width: pixels.width, height: pixels.height)
            self.isComplete = isComplete
        }
    }

    struct SendableImage: @unchecked Sendable {
        let image: NSImage?
    }

    func loadVisibleThumbnail(
        for url: URL, id: UUID?, size: CGSize, orientation: Int?, revision: Date?
    ) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if FileManager.default.isReadableFile(atPath: url.path),
           let image = await generateThumbnail(for: url, size: size, orientation: orientation, revision: revision) {
            return image
        }
        guard !Task.isCancelled, let id, let store = ThumbnailCacheService.shared.offlinePreviews(),
              await concurrencyManager.acquire(.visible) else { return nil }
        defer { Task { await concurrencyManager.release(.visible) } }
        guard !Task.isCancelled else { return nil }
        let edge = max(1, Int(max(size.width, size.height)))
        return store.thumbnail(for: id, maxEdge: edge)
    }

    /// 一覧で作るサムネイルの画素数（ポイント × 画面の倍率を 64 単位に切り上げ）。
    /// セルと先行作成で同じ大きさになるよう、接続中の画面の最大の倍率を使う。
    @MainActor
    static func visibleThumbnailSize(for side: CGFloat, scale: CGFloat? = nil) -> CGSize {
        let scale = scale ?? NSScreen.screens.map(\.backingScaleFactor).max() ?? 1
        let pixels = (side * scale / 64).rounded(.up) * 64
        return CGSize(width: pixels, height: pixels)
    }

    func resolveDetailImage(for item: FileItem, previewSide: CGFloat) async -> (image: DetailImage?, offline: Bool) {
        guard !Task.isCancelled else { return (nil, false) }
        let offline = !FileManager.default.fileExists(atPath: item.url.path)
        if !offline, let image = await loadDetailImage(for: item, previewSide: previewSide) {
            return (image, false)
        }
        guard !Task.isCancelled, let id = item.uuid else { return (nil, offline) }
        // カタログの保存画像は、元ファイルから表示できない場合にだけ使う。
        return (prepare(ThumbnailCacheService.shared.offlinePreviews()?.image(for: id)), offline)
    }

    /// 画面に収めた表示で、表示の大きさに縮めた画像を使える画像なら、その表示上の大きさ
    /// （元画像の画素数、向き適用後）を返す。RAW（埋め込みプレビューを使う）や読めないファイルは nil。
    func fittableDetailSize(for item: FileItem) async -> CGSize? {
        guard !Task.isCancelled,
              !FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(
                item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        // 全画素版と同じく向きを適用した後の大きさ（5〜8 は縦横が入れ替わる）。
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// 長辺 `maxPixelEdge` に Image I/O で縮めた画像。全画素版を GPU で大きく縮めて描くと、
    /// 細かい明るい部分にジャギーが出るため、画面に収めた表示ではこちらを使う。
    /// 全画素の展開（4,000 万画素の JPEG で 0.3〜0.5 秒）より速く、メモリも表示の大きさ分で済む。
    /// `size` は表示上の大きさ（`fittableDetailSize`）で、全画素版に替えても倍率や位置は変わらない。
    func loadFittedDetailImage(for item: FileItem, size: CGSize, maxPixelEdge: Int) async -> DetailImage? {
        guard !Task.isCancelled, maxPixelEdge > 0 else { return nil }
        guard await concurrencyManager.acquire(.selected) else { return nil }
        defer { Task { await concurrencyManager.release(.selected) } }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(
            item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        // JPEG は 1/2・1/4・1/8 の大きさで速く展開できるが、Image I/O は 1/8 以下の小ささを頼むと
        // かえって遅い（4,000 万画素で 1/4 なら約 60 ms、それより小さいと約 120 ms）。
        // 小さい表示では 1/4 の大きさで展開してから、ビット深度と色空間を保ったまま縮める。
        let quarter = Int((max(size.width, size.height) / 4).rounded(.up))
        let pixels: CGImage? = autoreleasepool {
            guard let decoded = Self.imageThumbnail(
                from: source, maxEdge: max(maxPixelEdge, quarter), useEmbedded: false, hdr: true) else { return nil }
            return Self.scaled(decoded, to: maxPixelEdge)
        }
        guard let pixels, !Task.isCancelled else { return nil }
        return DetailImage(pixels: pixels, size: size, isComplete: false)
    }

    private func detailKey(for item: FileItem) -> NSString {
        "\(item.url.path)_\(item.modificationDate?.timeIntervalSinceReferenceDate ?? 0)_\(Self.fileStamp(item.url))" as NSString
    }

    private func loadDetailImage(for item: FileItem, previewSide: CGFloat) async -> DetailImage? {
        guard !Task.isCancelled else { return nil }
        let isRaw = FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
        let size = CGSize(width: previewSide, height: previewSide)
        if isRaw, let preview = await generateThumbnail(
            for: item.url, size: size, orientation: item.orientation,
            priority: .selected, revision: item.modificationDate
        ), let prepared = prepare(preview) {
            return prepared
        }
        if let original = await loadDetailOriginal(for: item, isRaw: isRaw) { return original }
        guard !isRaw, !Task.isCancelled,
              let fallback = await generateThumbnail(for: item.url, size: size, priority: .selected,
                                                     revision: item.modificationDate) else { return nil }
        return prepare(fallback)
    }

    private func loadDetailOriginal(for item: FileItem, isRaw: Bool) async -> DetailImage? {
        let key = detailKey(for: item)
        if let image = detailCache.object(forKey: key) { return image }
        guard await concurrencyManager.acquire(.selected) else { return nil }
        defer { Task { await concurrencyManager.release(.selected) } }
        guard !Task.isCancelled else { return nil }
        if let image = detailCache.object(forKey: key) { return image }
        let image: DetailImage? = autoreleasepool {
            if !isRaw, let source = CGImageSourceCreateWithURL(
                item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
            ), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int,
               let pixels = Self.imageThumbnail(from: source, maxEdge: max(width, height), useEmbedded: false, hdr: true) {
                return DetailImage(pixels: pixels)
            }
            return prepare(NSImage(contentsOf: item.url) ?? RawImageLoader.loadRaw(url: item.url))
        }
        guard !Task.isCancelled, let image else { return nil }
        let cost = image.pixels.bytesPerRow * image.pixels.height
        if cost <= detailCache.totalCostLimit {
            detailCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    private func prepare(_ image: NSImage?) -> DetailImage? {
        guard let pixels = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return DetailImage(pixels: pixels)
    }

    func generateThumbnail(
        for url: URL, size: CGSize, orientation: Int? = nil,
        priority: ImageWorkLimiter.Priority = .visible, revision: Date? = nil
    ) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let cacheKey = thumbnailKey(for: url, size: size, revision: revision)
        if let cached = ImageCacheService.shared.image(forKey: cacheKey) { return cached }
        // 詳細表示（.selected）は、非可逆の HEIC で保存するディスクキャッシュを使わず、毎回元ファイルから作る。
        let usesDisk = priority != .selected
        // 先に作っておいた（または前回作った）サムネイルはディスクから読む。
        if usesDisk, let stored = diskCache.image(forKey: cacheKey) {
            let thumbnail = Self.wrap(stored)
            if priority != .background { ImageCacheService.shared.setImage(thumbnail, forKey: cacheKey) }
            return thumbnail
        }
        guard await concurrencyManager.acquire(priority) else { return nil }
        defer { Task { await concurrencyManager.release(priority) } }
        guard !Task.isCancelled else { return nil }
        // 見えているセルが作っている間は、先行作成が同じ項目を二重に作らないようにする。
        if priority != .background { markInFlight(cacheKey, true) }
        defer { if priority != .background { markInFlight(cacheKey, false) } }

        if let image = await makeImage(
            for: url, maxEdge: max(Int(max(size.width, size.height)), 1), orientation: orientation) {
            // 取り消されても、作り終えた画像は次に使えるよう保存する（画面には返さない）。
            if usesDisk { diskCache.store(image, forKey: cacheKey) }
            guard !Task.isCancelled else { return nil }
            let thumbnail = Self.wrap(image)
            // 先行作成分はメモリに置かず、ディスクだけに残す。
            if priority != .background { ImageCacheService.shared.setImage(thumbnail, forKey: cacheKey) }
            return thumbnail
        }
        // 先行作成では、メモリにしか置けない旧経路は使わない。
        guard priority != .background else { return nil }
        return await legacyThumbnail(for: url, size: size, orientation: orientation, revision: revision)
    }

    private let inFlightLock = NSLock()
    private var inFlightKeys = Set<String>()

    private func markInFlight(_ key: String, _ active: Bool) {
        inFlightLock.withLock {
            if active { inFlightKeys.insert(key) } else { inFlightKeys.remove(key) }
        }
    }

    private func isInFlight(_ key: String) -> Bool {
        inFlightLock.withLock { inFlightKeys.contains(key) }
    }

    /// ディスクのサムネイルキャッシュ（テストで差し替えられるよう変数にしている）。
    var diskCache = ThumbnailDiskCache.shared

    /// 見えていない項目のサムネイルを低い優先度で作ってディスクに置く。作成済みなら何もしない。
    /// 戻り値は、作成済みまたは作成できたかどうか。
    func prefetchThumbnail(for url: URL, size: CGSize, orientation: Int?, revision: Date?) async -> Bool {
        let cacheKey = thumbnailKey(for: url, size: size, revision: revision)
        if ImageCacheService.shared.image(forKey: cacheKey) != nil || diskCache.contains(cacheKey)
            || isInFlight(cacheKey) { return true }
        guard FileManager.default.isReadableFile(atPath: url.path) else { return false }
        return await generateThumbnail(for: url, size: size, orientation: orientation,
                                       priority: .background, revision: revision) != nil
    }

    private func thumbnailKey(for url: URL, size: CGSize, revision: Date?) -> String {
        // 渡される更新日時（カタログの値）だけでは外部で編集されたことに気づけないので、実ファイルの状態も含める。
        // 「パス\0」で始める形は、キャッシュがファイル単位で消すために使う。
        "\(url.path)\0\(Int(size.width))x\(Int(size.height))_"
            + "\(revision?.timeIntervalSinceReferenceDate ?? 0)_\(Self.fileStamp(url))_v18"
    }

    /// 実ファイルの更新日時と大きさ（読めなければ 0）。URL のリソース値は古い値が残るので stat を使う。
    private static func fileStamp(_ url: URL) -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return "0" }
        return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)_\(info.st_size)"
    }

    /// 指定したファイルのサムネイル・プレビューのキャッシュ（ディスクとメモリ）を捨てる。
    /// 「サムネイルを再生成」などで使う。ディスクの削除を終えてから戻る。
    func removeCachedImages(for urls: [URL]) {
        diskCache.removeEntries(for: urls)
        ImageCacheService.shared.removeImages(for: urls)
        detailCache.removeAllObjects()
    }

    /// 画像は埋め込みプレビューなどから、動画は先頭のフレームから作る。
    private func makeImage(for url: URL, maxEdge: Int, orientation: Int?) async -> CGImage? {
        if FileConstants.allowedVideoExtensions.contains(url.pathExtension.lowercased()) {
            return await VideoThumbnailGenerator.shared.generateThumbnail(for: url, maxEdge: maxEdge)
        }
        return autoreleasepool { makePreview(for: url, maxEdge: maxEdge, orientation: orientation) }
    }

    private func legacyThumbnail(for url: URL, size: CGSize, orientation: Int?, revision: Date? = nil) async -> NSImage? {
        let key = thumbnailKey(for: url, size: size, revision: revision)
        
        // Check cache (Fast, no await if ImageCacheService is fast)
        if let cached = ImageCacheService.shared.image(forKey: key) {
            return cached
        }
        
        let ext = url.pathExtension.lowercased()
        let isRaw = FileConstants.rawExtensions.contains(ext)
        // 動画はここまでの先頭フレーム取得だけで扱う（ファイル全体を読む下の経路には回さない）。
        // RAW 動画（braw・r3d・crm）は、AVFoundation が開けなければ下の RAW の経路を試す。
        if !isRaw && FileConstants.allowedVideoExtensions.contains(ext) { return nil }
        
        // For RAW files, prioritize CGImageSource to use embedded preview with Manual Rotation
        // Skip RAF because ImageIO incorrectly rotates the already-upright embedded thumbnail
        if isRaw && ext != "raf" {
            if Task.isCancelled { return nil }
            // Run synchronous downsample in detached task to avoid blocking calling thread
            let thumbWrapper = await Task.detached(priority: .userInitiated) {
                // Use applyTransform: true to get correct orientation
                let img = self.downsample(imageAt: url, to: size, applyTransform: true)
                return SendableImage(image: img)
            }.value
            
            if let thumb = thumbWrapper.image {
                // Check if the generated image is smaller than requested
                // Use longest edge comparison to handle aspect ratios correctly
                let thumbLongEdge = max(thumb.size.width, thumb.size.height)
                let targetLongEdge = max(size.width, size.height)
                
                // If generated image is significantly smaller (e.g. < 90% of target), try fallback
                // This handles cases where CGImageSource returns a small embedded thumbnail (e.g. 640px) instead of full preview
                let isTooSmall = thumbLongEdge < targetLongEdge * 0.9
                
                if isTooSmall {
                    print("DEBUG: Generated thumbnail for \(url.lastPathComponent) is too small (\(thumb.size) vs \(size)). LongEdge: \(thumbLongEdge) vs \(targetLongEdge). Trying EmbeddedPreviewExtractor.")
                    let largePreviewWrapper = await Task.detached(priority: .userInitiated) {
                        // Use skipRotation: true to avoid rotating full-res image
                        let (img, orient) = EmbeddedPreviewExtractor.shared.extractPreview(from: url, skipRotation: true)
                        return (SendableImage(image: img), orient)
                    }.value
                    
                    if let largePreview = largePreviewWrapper.0.image {
                        let orientation = largePreviewWrapper.1
                        print("DEBUG: EmbeddedPreviewExtractor returned image size: \(largePreview.size) for \(url.lastPathComponent), orientation: \(String(describing: orientation))")
                        
                        // Resize FIRST (on unrotated image)
                        if let resized = self.resize(image: largePreview, to: size) {
                             print("DEBUG: Resized embedded preview to \(resized.size) for \(url.lastPathComponent)")
                             
                             // Rotate AFTER resizing
                             var finalImage = resized
                             if let orient = orientation {
                                 if let rotated = self.rotate(image: resized, orientation: orient) {
                                     finalImage = rotated
                                 }
                             }
                             
                             ImageCacheService.shared.setImage(finalImage, forKey: key)
                             return finalImage
                        } else {
                            print("DEBUG: Failed to resize embedded preview for \(url.lastPathComponent)")
                        }
                        
                        // Fallback if resize failed (unlikely)
                        var finalImage = largePreview
                        if let orient = orientation {
                             if let rotated = self.rotate(image: largePreview, orientation: orient) {
                                 finalImage = rotated
                             }
                        }
                        
                        ImageCacheService.shared.setImage(finalImage, forKey: key)
                        return finalImage
                    } else {
                        print("DEBUG: EmbeddedPreviewExtractor returned NIL for \(url.lastPathComponent)")
                    }
                } else {
                     print("DEBUG: Generated thumbnail size \(thumb.size) is acceptable for target \(size).")
                }
                
                // If fallback failed, check if original thumb is usable
                if thumb.size.width > 0 && thumb.size.height > 0 {
                    ImageCacheService.shared.setImage(thumb, forKey: key)
                    return thumb
                } else {
                    print("DEBUG: Generated thumbnail is 0x0 and fallback failed for \(url.lastPathComponent)")
                    return nil
                }
            }
        }
        
        // Use CGImageSource (downsample) primarily for consistency
        if Task.isCancelled { return nil }
        
        // Primary: CGImageSource
        // Use applyTransform: true for RGB files (JPG, HEIC, etc) as system handles them correctly
        // Skip RAF
        if ext != "raf", let downsampled = downsample(imageAt: url, to: size, applyTransform: true) {
            ImageCacheService.shared.setImage(downsampled, forKey: key)
            return downsampled
        }
        
        // Fallback: NSImage
        if let image = NSImage(contentsOf: url) {
             if image.size.width > 0 && image.size.height > 0 {
                 ImageCacheService.shared.setImage(image, forKey: key)
                 return image
             }
        }
        
        // Final Fallback: Embedded Thumbnail Extraction
        Logger.shared.log("DEBUG: ThumbnailGenerator falling back to EmbeddedPreviewExtractor for \(url.lastPathComponent)")
        let thumbWrapper = await Task.detached(priority: .utility) {
            // Use extractPreview to get higher quality thumbnail (ThumbnailImage is often too small)
            // Use skipRotation: true
            let (img, orient) = EmbeddedPreviewExtractor.shared.extractPreview(from: url, skipRotation: true)
            return (SendableImage(image: img), orient)
        }.value
        
        if let thumb = thumbWrapper.0.image {
            let orientation = thumbWrapper.1
            
            // Resize first
            var finalImage = thumb
            if let resized = self.resize(image: thumb, to: size) {
                finalImage = resized
            }
            
            // Rotate after
            if let orient = orientation {
                if ext == "raf" {
                    finalImage = EmbeddedPreviewExtractor.shared.fixOrientation(of: finalImage, orientation: orient)
                } else if let rotated = self.rotate(image: finalImage, orientation: orient) {
                    finalImage = rotated
                }
            }
            
            ImageCacheService.shared.setImage(finalImage, forKey: key)
            return finalImage
        }
        
        return nil
    }
    


    func generateOfflinePreview(for url: URL, orientation: Int?, maxEdge: Int) async -> CGImage? {
        if FileConstants.allowedVideoExtensions.contains(url.pathExtension.lowercased()) {
            return await generateCatalogImages(
                for: url, orientation: orientation, previewSide: maxEdge, needsPreview: true, needsThumbnail: false
            ).preview
        }
        guard await concurrencyManager.acquire(.background) else { return nil }
        defer { Task { await concurrencyManager.release(.background) } }
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { OfflinePreviewImage.make(from: url, orientation: orientation, maxEdge: maxEdge) }
    }

    func generateCatalogImages(
        for url: URL, orientation: Int?, previewSide: Int, needsPreview: Bool, needsThumbnail: Bool
    ) async -> (thumbnail: CGImage?, preview: CGImage?) {
        guard needsPreview || needsThumbnail,
              await concurrencyManager.acquire(.background) else { return (nil, nil) }
        defer { Task { await concurrencyManager.release(.background) } }
        guard !Task.isCancelled else { return (nil, nil) }

        let side = needsPreview ? max(previewSide, needsThumbnail ? 600 : 1) : 600
        let generated = await makeImage(for: url, maxEdge: side, orientation: orientation)
        let decoded: CGImage?
        if let generated {
            decoded = generated
        } else {
            let size = CGSize(width: side, height: side)
            decoded = await legacyThumbnail(for: url, size: size, orientation: orientation)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        guard let decoded, !Task.isCancelled else { return (nil, nil) }
        return (
            needsThumbnail ? Self.scaled(decoded, to: 600) : nil,
            needsPreview ? Self.scaled(decoded, to: previewSide) : nil
        )
    }

    private func makePreview(for url: URL, maxEdge: Int, orientation: Int?) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "raf" {
            let extractor = EmbeddedPreviewExtractor.shared
            guard let source = extractor.fujifilmPreviewSource(from: url),
                  let image = Self.imageThumbnail(from: source, maxEdge: maxEdge,
                                                  useEmbedded: false, transform: false) else { return nil }
            let orientation = extractor.fujifilmPreviewOrientation(from: source, url: url, orientation: orientation)
            guard orientation != 1 else { return image }
            return extractor.fixOrientation(of: Self.wrap(image), orientation: orientation)
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        if let source = RawEmbeddedJPEG.source(for: url, orientation: orientation),
           let preview = Self.imageThumbnail(from: source, maxEdge: maxEdge, useEmbedded: false),
           max(preview.width, preview.height) >= maxEdge {
            return preview
        }

        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        if FileConstants.rawExtensions.contains(ext),
           let embedded = Self.imageThumbnail(from: source, maxEdge: maxEdge, useEmbedded: true),
           max(embedded.width, embedded.height) >= maxEdge {
            return embedded
        }
        return Self.imageThumbnail(from: source, maxEdge: maxEdge, useEmbedded: false)
    }

    private static func imageThumbnail(
        from source: CGImageSource, maxEdge: Int, useEmbedded: Bool, transform: Bool = true, hdr: Bool = false
    ) -> CGImage? {
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: !useEmbedded,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: transform,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge
        ]
        // 詳細表示では HDR（PQ/HLG、ゲインマップ付き HEIC・JPEG）を HDR のまま取り出す。
        if hdr { options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func scaled(_ image: CGImage, to maxEdge: Int) -> CGImage? {
        let largest = max(image.width, image.height)
        guard largest > maxEdge else { return image }
        let factor = Double(maxEdge) / Double(largest)
        let width = max(1, Int((Double(image.width) * factor).rounded()))
        let height = max(1, Int((Double(image.height) * factor).rounded()))
        guard let context = ColorPreservingContext.make(like: image, width: width, height: height) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func wrap(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func downsample(imageAt imageURL: URL, to pointSize: CGSize, scale: CGFloat = 1.0, applyTransform: Bool = true) -> NSImage? {
        let imageSourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithURL(imageURL as CFURL, imageSourceOptions) else { return nil }
        
        let maxDimensionInPixels = max(pointSize.width, pointSize.height) * scale
        
        let downsampleOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: applyTransform,
            kCGImageSourceThumbnailMaxPixelSize: maxDimensionInPixels
        ] as CFDictionary
        
        if let downsampledImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, downsampleOptions) {
            return NSImage(cgImage: downsampledImage, size: NSSize(width: CGFloat(downsampledImage.width), height: CGFloat(downsampledImage.height)))
        }
        
        return nil
    }
    
    func resize(image: NSImage, to targetSize: CGSize) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print("DEBUG: Resize failed - could not get CGImage from NSImage")
            return nil
        }
        
        let widthRatio = targetSize.width / CGFloat(cgImage.width)
        let heightRatio = targetSize.height / CGFloat(cgImage.height)
        let scale = min(widthRatio, heightRatio)
        
        let newWidth = Int(CGFloat(cgImage.width) * scale)
        let newHeight = Int(CGFloat(cgImage.height) * scale)
        
        guard let context = ColorPreservingContext.make(like: cgImage, width: newWidth, height: newHeight) else {
            print("DEBUG: Resize failed - could not create CGContext")
            return nil
        }
        
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        
        guard let newCGImage = context.makeImage() else {
            print("DEBUG: Resize failed - could not create image from context")
            return nil
        }
        
        return NSImage(cgImage: newCGImage, size: NSSize(width: newWidth, height: newHeight))
    }
    
    func rotate(image: NSImage, orientation: Int) -> NSImage? {
        guard (2...8).contains(orientation) else { return image }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let rotated = ColorPreservingContext.applyOrientation(cgImage, orientation: orientation)
        else { return nil }
        // 表示上の大きさ（ポイント）は、元の大きさの縦横を向きに合わせて入れ替える。
        let size = (5...8).contains(orientation)
            ? CGSize(width: image.size.height, height: image.size.width) : image.size
        return NSImage(cgImage: rotated, size: size)
    }
}
