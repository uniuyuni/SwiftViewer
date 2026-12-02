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
        cache.totalCostLimit = 160 * 1024 * 1024
        return cache
    }()

    final class DetailImage: Sendable {
        let pixels: CGImage

        init(pixels: CGImage) { self.pixels = pixels }

        var size: CGSize { CGSize(width: pixels.width, height: pixels.height) }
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

    static func visibleThumbnailSize(for side: CGFloat) -> CGSize {
        let pixels = (side / 64).rounded(.up) * 64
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
        let key = "\(item.url.path)_\(item.modificationDate?.timeIntervalSinceReferenceDate ?? 0)" as NSString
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
               let pixels = Self.imageThumbnail(from: source, maxEdge: max(width, height), useEmbedded: false) {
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
        // 先に作っておいた（または前回作った）サムネイルはディスクから読む。
        if let stored = diskCache.image(forKey: cacheKey) {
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

        if let image = autoreleasepool(invoking: {
            makePreview(for: url, maxEdge: max(Int(max(size.width, size.height)), 1), orientation: orientation)
        }) {
            guard !Task.isCancelled else { return nil }
            let thumbnail = Self.wrap(image)
            diskCache.store(image, forKey: cacheKey)
            // 先行作成分はメモリに置かず、ディスクだけに残す。
            if priority != .background { ImageCacheService.shared.setImage(thumbnail, forKey: cacheKey) }
            return thumbnail
        }
        // 先行作成では、メモリにしか置けない旧経路（動画など）は使わない。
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
        // 更新日時が渡されなければファイルから読む。0 に固定すると、ファイルを差し替えても古いサムネイルが出続ける。
        let date = revision
            ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(url.path)_\(Int(size.width))x\(Int(size.height))_\(date?.timeIntervalSinceReferenceDate ?? 0)_v17"
    }

    private func legacyThumbnail(for url: URL, size: CGSize, orientation: Int?, revision: Date? = nil) async -> NSImage? {
        let key = thumbnailKey(for: url, size: size, revision: revision)
        
        // Check cache (Fast, no await if ImageCacheService is fast)
        if let cached = ImageCacheService.shared.image(forKey: key) {
            return cached
        }
        
        let ext = url.pathExtension.lowercased()
        let isRaw = FileConstants.rawExtensions.contains(ext)
        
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
    
    func generateThumbnailAndMetadataAsync(for url: URL, size: CGSize) async -> (NSImage?, ExifMetadata?) {
        guard await concurrencyManager.acquire(.background) else { return (nil, nil) }
        defer { Task { await concurrencyManager.release(.background) } }
        guard !Task.isCancelled else { return (nil, nil) }

        let key = "\(url.path)_\(Int(size.width))x\(Int(size.height))_v5"
        
        // Check cache for image
        let cachedImage = ImageCacheService.shared.image(forKey: key)
        
        // If image is cached, we still might need metadata if it's not in DB.
        // But ThumbnailGenerationService only calls this if it needs to generate thumbnail OR check metadata?
        // Actually, if image is cached, we return it. Metadata might be skipped.
        // But we want to ensure metadata is extracted.
        // If we return (cachedImage, nil), the service won't update metadata.
        // So we should probably extract metadata even if image is cached?
        // Reading metadata is fast.
        // But if we have thousands of files, reading all is slow.
        // The service should only call this if it needs to.
        
        var image: NSImage? = cachedImage
        var metadata: ExifMetadata? = nil
        
        let ext = url.pathExtension.lowercased()
        let isRaw = FileConstants.rawExtensions.contains(ext)
        
        // Create Source
        let imageSourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, imageSourceOptions) else {
             return (image, nil)
        }
        
        // Extract Metadata
        metadata = ExifReader.extractMetadata(from: imageSource)
        
        // RAW: Use ExifTool for reliable metadata (especially Orientation)
        // Always try ExifTool for RAWs, even if image is cached, because CoreGraphics metadata is often incomplete for RAWs.
        if isRaw {
            if let exifToolMeta = ExifReader.shared.readExifUsingExifTool(from: url) {
                metadata = exifToolMeta
            }
        }
        
        // Generate Thumbnail if needed
        if image == nil {
            if isRaw {
                // Try with applyTransform: true first to get correct orientation
                // Skip RAF
                if ext != "raf", let img = downsample(imageAt: url, to: size, applyTransform: true) {
                    image = img
                    ImageCacheService.shared.setImage(img, forKey: key)
                }
            } else {
                // RGB
                if let img = downsample(imageAt: url, to: size, applyTransform: true) {
                    image = img
                    ImageCacheService.shared.setImage(img, forKey: key)
                } else if let img = NSImage(contentsOf: url) {
                    image = img
                    ImageCacheService.shared.setImage(img, forKey: key)
                }
            }
        }
        
        // Check if generated image is too small for RAWs OR if generation failed (Fallback Logic)
        if isRaw {
            var shouldFallback = false
            
            if let img = image {
                let thumbLongEdge = max(img.size.width, img.size.height)
                let targetLongEdge = max(size.width, size.height)
                
                // If generated image is significantly smaller (e.g. < 90% of target), try fallback
                if thumbLongEdge < targetLongEdge * 0.9 {
                    shouldFallback = true
                }
            } else {
                shouldFallback = true
            }
            
            if shouldFallback {
                if let largePreview = EmbeddedPreviewExtractor.shared.extractPreview(from: url) {
                    if let resized = resize(image: largePreview, to: size) {
                        image = resized
                        ImageCacheService.shared.setImage(resized, forKey: key)
                    } else {
                        // Use full size if resize fails
                        // Use full size if resize fails
                        image = largePreview
                        
                        // Rotate if needed (we don't have orientation passed here? We do have metadata!)
                        // But wait, generateThumbnailAndMetadataSync doesn't take orientation arg.
                        // It extracts metadata.
                        // So we should use the extracted metadata orientation!
                        // EmbeddedPreviewExtractor already handles rotation. Do not rotate again.
                        // if let meta = metadata, let orientation = meta.orientation { ... }
                        
                        ImageCacheService.shared.setImage(image!, forKey: key)
                    }
                }
            }
        }
        
        return (image, metadata)
    }

    func generateThumbnailAsync(for url: URL, size: CGSize) async -> NSImage? {
        return await generateThumbnailAndMetadataAsync(for: url, size: size).0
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
        let generated = autoreleasepool {
            makePreview(for: url, maxEdge: side, orientation: orientation)
        }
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
        from source: CGImageSource, maxEdge: Int, useEmbedded: Bool, transform: Bool = true
    ) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: !useEmbedded,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: transform,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge
        ] as CFDictionary)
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
        var degrees: CGFloat = 0
        switch orientation {
        case 3, 4: degrees = 180
        case 6, 5: degrees = -90 // Right -> Rotate Clockwise 90? No, CG coords are different.
            // EXIF 6 (Right Top) means the 0th row is visual right side. We need to rotate 90 CW?
            // Let's stick to standard mapping.
            // 6: 90 CW (or -90 CCW?)
            // In AsyncThumbnailView we used: 6 -> 90 degrees.
            // Here we rotate the IMAGE.
            degrees = -90 // 90 CW
        case 8, 7: degrees = 90 // 90 CCW
        default: return image
        }
        
        // If 0, return
        if degrees == 0 { return image }
        
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        
        let radians = degrees * .pi / 180
        
        // 回転後の外接矩形を浮動小数点で求めると180°で1px広がるため、縦横は入れ替えだけで決める。
        let newSize = abs(degrees) == 90
            ? CGSize(width: image.size.height, height: image.size.width)
            : image.size
        
        guard let context = ColorPreservingContext.make(
            like: cgImage, width: Int(newSize.width), height: Int(newSize.height)) else { return nil }
        
        context.translateBy(x: newSize.width / 2, y: newSize.height / 2)
        context.rotate(by: radians)
        context.translateBy(x: -image.size.width / 2, y: -image.size.height / 2)
        
        context.draw(cgImage, in: CGRect(origin: .zero, size: image.size))
        
        guard let newCGImage = context.makeImage() else { return nil }
        return NSImage(cgImage: newCGImage, size: newSize)
    }
}
