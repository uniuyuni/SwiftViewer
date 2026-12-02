import Foundation

/// ExifTool でメタデータ（評価・ラベル・お気に入り・フラグ・レンズ）をファイルへ書き込む。
///
/// 以前は ExifTool の探し方が読み取りと書き込みで違い、書き込みだけ失敗したり、終了コードを見ずに
/// 成功扱いにしたり、色ラベル以外の Finder タグを消したりしていた。ここに 1 か所にまとめる。
enum ExifToolWriter {
    /// 読み取り（ExifReader）と同じ規則で ExifTool を探す。
    static func toolPath() -> String? {
        let standard = [
            "/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool", "/opt/local/bin/exiftool",
        ]
        let searchPaths = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("exiftool").path
        } ?? []
        return (standard + searchPaths).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let finderColorTags = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]

    /// 書き込む値から ExifTool の引数を作る。nil の項目は変えない。
    static func arguments(rating: Int?, label: String?, isFavorite: Bool?, flagStatus: Int?) -> [String] {
        var args: [String] = []
        if let rating {
            args += rating > 0 ? ["-Rating=\(rating)", "-XMP:Rating=\(rating)"] : ["-Rating=", "-XMP:Rating="]
        }
        if let label {
            if !label.isEmpty {
                args += ["-Label=\(label)", "-XMP:Label=\(label)", "-XMP-xmp:Label=\(label)"]
                if let index = finderColorTags.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) {
                    args.append("-Photoshop:Urgency=\(index + 1)")
                }
            } else {
                args += ["-Label=", "-XMP:Label=", "-XMP-xmp:Label=", "-Photoshop:Urgency="]
            }
        }
        if let isFavorite {
            args += isFavorite ? ["-Subject+=Favorite", "-Keywords+=Favorite"] : ["-Subject-=Favorite", "-Keywords-=Favorite"]
        }
        if let flagStatus {
            args += ["-Subject-=Pick", "-Keywords-=Pick", "-Subject-=Reject", "-Keywords-=Reject"]
            if flagStatus == 1 { args += ["-Subject+=Pick", "-Keywords+=Pick"] }
            if flagStatus == -1 { args += ["-Subject+=Reject", "-Keywords+=Reject"] }
        }
        return args
    }

    enum WriteError: LocalizedError {
        case toolNotFound
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .toolNotFound: return "ExifTool が見つからないため、ファイルに書き込めませんでした。"
            case .failed(let detail): return "ファイルへの書き込みに失敗しました: \(detail)"
            }
        }
    }

    /// `args` を `urls` に書き込む。引数が長くなりすぎないよう分けて実行し、終了コードを確かめる。
    static func write(_ args: [String], to urls: [URL]) throws {
        guard !urls.isEmpty, !args.isEmpty else { return }
        guard let tool = toolPath() else { throw WriteError.toolNotFound }
        var problems: [String] = []
        for chunk in chunked(urls) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            // in_place は元のファイルに上書きするので、Finder タグなどの拡張属性・作成日が残る
            // （-overwrite_original は別ファイルに置き換えるため、拡張属性が消えることがある）。
            process.arguments = ["-overwrite_original_in_place"] + args + chunk.map(\.path)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                throw WriteError.failed(error.localizedDescription)
            }
            // パイプが一杯になって止まらないよう、終了を待つ前に出力を読み切る。
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            chunk.forEach { ExifReader.shared.invalidateCache(for: $0) }
            if process.terminationStatus != 0 {
                let detail = output.split(separator: "\n").filter { $0.contains("Error") }.prefix(3).joined(separator: " / ")
                problems.append(detail.isEmpty ? "ExifTool exit \(process.terminationStatus)" : detail)
                Logger.shared.log("ExifTool write failed (\(process.terminationStatus)): \(output)")
            }
        }
        if !problems.isEmpty { throw WriteError.failed(problems.joined(separator: " / ")) }
    }

    /// Finder タグの色ラベルだけを差し替える（「仕事」など色以外のタグは残す）。
    static func syncFinderColorTag(label: String?, for urls: [URL]) {
        guard let label else { return }
        let newTag = finderColorTags.first { $0.caseInsensitiveCompare(label) == .orderedSame }
        for url in urls {
            do {
                var tags = try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
                tags.removeAll { finderColorTags.contains($0) }
                if let newTag { tags.append(newTag) }
                try (url as NSURL).setResourceValue(tags.isEmpty ? nil : tags, forKey: .tagNamesKey)
            } catch {
                Logger.shared.log("Failed to sync Finder tags for \(url.path): \(error)")
            }
        }
    }

    /// 引数の合計が ARG_MAX を超えないよう、パスを約 96KB ずつに分ける。
    static func chunked(_ urls: [URL], limit: Int = 96 * 1024) -> [[URL]] {
        var result: [[URL]] = []
        var current: [URL] = []
        var size = 0
        for url in urls {
            let length = url.path.utf8.count + 1
            if !current.isEmpty, size + length > limit {
                result.append(current)
                current = []
                size = 0
            }
            current.append(url)
            size += length
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
