import XCTest
@testable import SwiftViewerCore
import ImageIO
import AppKit
import UniformTypeIdentifiers

final class EmbeddedOrientationTests: XCTestCase {
    func testRAFPreviewAppliesEmbeddedOrientationInListAndCatalog() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for orientation in [1, 6, 8] {
            let url = directory.appendingPathComponent("orientation-\(orientation).RAF")
            try writeRAFPreview(to: url, orientation: orientation)

            let size = CGSize(width: 80, height: 80)
            let loaded = await ThumbnailGenerator.shared.generateThumbnail(for: url, size: size)
            let thumbnail = try XCTUnwrap(loaded)
            let catalog = await ThumbnailGenerator.shared.generateCatalogImages(
                for: url, orientation: 1, previewSide: 160, needsPreview: true, needsThumbnail: true)
            let listed = try XCTUnwrap(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let preview = try XCTUnwrap(catalog.preview)

            let offline = await ThumbnailGenerator.shared.generateOfflinePreview(
                for: url, orientation: 1, maxEdge: 160)

            for image in [listed, preview, try XCTUnwrap(catalog.thumbnail), try XCTUnwrap(offline)] {
                XCTAssertEqual(image.height > image.width, orientation != 1)
                let bitmap = NSBitmapImageRep(cgImage: image)
                let color = try XCTUnwrap(bitmap.colorAt(x: image.width / 4, y: image.height / 4)?
                    .usingColorSpace(.deviceRGB))
                if orientation == 8 {
                    XCTAssertGreaterThan(color.blueComponent, color.redComponent)
                } else {
                    XCTAssertGreaterThan(color.redComponent, color.blueComponent)
                }
            }
        }
    }

    private func writeRAFPreview(to url: URL, orientation: Int) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 120, y: 0, width: 120, height: 160))
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        var raf = Data(repeating: 0, count: 92)
        raf.replaceSubrange(0..<16, with: "FUJIFILMCCD-RAW ".utf8)
        raf[87] = 92
        var jpegLength = UInt32(jpeg.length).bigEndian
        withUnsafeBytes(of: &jpegLength) { raf.replaceSubrange(88..<92, with: $0) }
        raf.append(jpeg as Data)
        try raf.write(to: url)
    }
    
    func testDumpEmbeddedOrientation() async throws {
        throw XCTSkip("Skipping manual debug test")
        /*
        let fileManager = FileManager.default
        let currentDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        let testfilesURL = currentDirectory.appendingPathComponent("Testfiles")
        
        guard fileManager.fileExists(atPath: testfilesURL.path) else { return }
        
        let files = try fileManager.contentsOfDirectory(at: testfilesURL, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        
        print("\n=== EMBEDDED PREVIEW ORIENTATION DEBUG ===")
        print(String(format: "%-20s | %-10s | %-10s | %-10s", "Filename", "RAW Orient", "Embed Orient", "NSImage Size"))
        print(String(repeating: "-", count: 65))
        
        for file in files {
            // 1. RAW Orientation (from CGImageSource)
            var rawOrient = "N/A"
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
               let orient = props[kCGImagePropertyOrientation as String] as? Int {
                rawOrient = "\(orient)"
            }
            
            // 2. Extract Embedded Data Orientation via Shell Pipe
            var embedOrient = "N/A"
            let nsImageSize = "N/A"
            
            let pipeCommand = "exiftool -b -PreviewImage \"\(file.path)\" | exiftool -Orientation -n -"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", pipeCommand]
            let pipe = Pipe()
            process.standardOutput = pipe
            try? process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                // Output format: "Orientation : 1" or just "1" if -n used?
                // With -n and -Orientation, it usually prints "Orientation : 1"
                // Let's parse it.
                if let range = output.range(of: ": ") {
                    embedOrient = String(output[range.upperBound...])
                } else {
                    embedOrient = output // Maybe just number if -s -s -n?
                }
            }
            
            // Check JpgFromRaw if PreviewImage failed (empty output)
            if embedOrient.isEmpty || embedOrient == "N/A" {
                 // let pipeCommand2 = "exiftool -b -JpgFromRaw \"\(file.path)\" | exiftool -Orientation -n -"
                 // ... simplify for now, just mark as checked
                 embedOrient = "TryJpg"
            }
            
            print(String(format: "%-20s | %-10s | %-10s | %-10s", file.lastPathComponent, rawOrient, embedOrient, nsImageSize))
        }
        print("==========================================\n")
        */
    }
}
