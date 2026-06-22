import Foundation
import AVFoundation
import OSLog

actor ManifestMediaDownloader {
    static let shared = ManifestMediaDownloader()
    nonisolated private static let logger = Logger(subsystem: "yonsankim.Mdbd", category: "ManifestDownloader")

    private let maximumConcurrentPosts = 3
    private var activeFolders = Set<String>()
    private var attemptedSourceSignatures: [String: String] = [:]

    func downloadMissingMedia(in rootURL: URL) async {
        let folders = Self.manifestOnlyFolders(in: rootURL)
        Self.logger.info("Discovered \(folders.count) manifest-only folders in \(rootURL.path, privacy: .public)")
        await download(folders)
    }

    func downloadMissingMedia(affectedBy changedURLs: [URL], rootURL: URL) async {
        let root = rootURL.standardizedFileURL
        var folders = Set<URL>()

        for changedURL in changedURLs {
            let changed = changedURL.standardizedFileURL
            guard changed.path == root.path || changed.path.hasPrefix(root.path + "/") else { continue }
            let relative = changed.path == root.path
                ? ""
                : String(changed.path.dropFirst(root.path.count + 1))
            let components = relative.split(separator: "/", omittingEmptySubsequences: true)
            guard components.count >= 2 else {
                await downloadMissingMedia(in: root)
                return
            }
            folders.insert(
                root
                    .appendingPathComponent(String(components[0]), isDirectory: true)
                    .appendingPathComponent(String(components[1]), isDirectory: true)
            )
        }

        await download(folders.filter(Self.needsDownload))
    }

    private func download<S: Sequence>(_ folders: S) async where S.Element == URL {
        let pending = folders.filter { folder in
            let path = folder.standardizedFileURL.path
            guard !activeFolders.contains(path),
                  let signature = Self.sourceSignature(for: folder),
                  attemptedSourceSignatures[path] != signature else { return false }
            activeFolders.insert(path)
            attemptedSourceSignatures[path] = signature
            return true
        }
        guard !pending.isEmpty else { return }

        var iterator = pending.makeIterator()
        await withTaskGroup(of: URL.self) { group in
            for _ in 0..<maximumConcurrentPosts {
                guard let folder = iterator.next() else { break }
                group.addTask {
                    await Self.downloadFolder(folder)
                    return folder
                }
            }

            while let completed = await group.next() {
                activeFolders.remove(completed.standardizedFileURL.path)
                if let folder = iterator.next() {
                    group.addTask {
                        await Self.downloadFolder(folder)
                        return folder
                    }
                }
            }
        }
    }

    nonisolated private static func manifestOnlyFolders(in rootURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var folders: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "post.json" {
            let folder = fileURL.deletingLastPathComponent()
            if needsDownload(folder) {
                folders.append(folder)
            }
        }
        return folders
    }

    nonisolated private static func needsDownload(_ folderURL: URL) -> Bool {
        let manifestURL = folderURL.appendingPathComponent("post.json")
        guard let manifest = loadManifest(manifestURL),
              let expectedMedia = mediaEntries(from: manifest),
              !expectedMedia.isEmpty,
              let files = try? FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else { return false }

        return expectedMedia.indices.contains { index in
            let expectedKind = (expectedMedia[index]["type"] as? String) == "image" ? "image" : "video"
            let stem = String(format: "%02d", index + 1)
            return !files.contains { file in
                guard file.deletingPathExtension().lastPathComponent == stem else { return false }
                let extensionValue = file.pathExtension.lowercased()
                let actualKind = ["avif", "gif", "heic", "jpeg", "jpg", "png", "webp"]
                    .contains(extensionValue) ? "image" : ["m4v", "mov", "mp4"].contains(extensionValue) ? "video" : ""
                return actualKind == expectedKind
            }
        }
    }

    nonisolated private static func sourceSignature(for folderURL: URL) -> String? {
        guard let manifest = loadManifest(folderURL.appendingPathComponent("post.json")),
              let media = mediaEntries(from: manifest),
              !media.isEmpty else { return nil }
        return media.enumerated().map { index, item in
            let type = item["type"] as? String ?? ""
            let primary = (item["url"] as? String) ?? (item["contentUrl"] as? String) ??
                (item["contentURL"] as? String) ?? (item["src"] as? String) ?? ""
            let alternatives = ((item["alternatives"] as? [String]) ?? (item["candidates"] as? [String]) ?? [])
                .joined(separator: "\u{1f}")
            return "\(index)\u{1e}\(type)\u{1e}\(primary)\u{1e}\(alternatives)"
        }.joined(separator: "\u{1d}")
    }

    nonisolated private static func isLocalMediaFile(_ url: URL) -> Bool {
        let extensions = ["avif", "gif", "heic", "jpeg", "jpg", "m4v", "mov", "mp4", "png", "webp"]
        return extensions.contains(url.pathExtension.lowercased())
    }

    nonisolated private static func downloadFolder(_ folderURL: URL) async {
        let manifestURL = folderURL.appendingPathComponent("post.json")
        guard var manifest = loadManifest(manifestURL),
              var media = mediaEntries(from: manifest),
              !media.isEmpty else {
            logger.error("Could not read media entries from \(manifestURL.path, privacy: .public)")
            return
        }

        logger.info("Downloading \(media.count) items for \(folderURL.lastPathComponent, privacy: .public)")

        manifest["downloadStatus"] = "downloading"
        try? writeManifest(manifest, to: manifestURL)

        var savedCount = 0
        var errors: [String] = []

        for index in media.indices {
            do {
                let result = try await downloadItem(media[index], index: index, into: folderURL)
                media[index]["type"] = result.kind
                media[index]["url"] = result.source.absoluteString
                media[index]["filename"] = result.filename
                savedCount += 1
            } catch {
                errors.append("Item \(index + 1): \(error.localizedDescription)")
            }
        }

        manifest["media"] = media
        manifest["downloadStatus"] = savedCount == media.count ? "complete" : savedCount > 0 ? "partial" : "failed"
        manifest["downloadedMediaCount"] = savedCount
        manifest["downloadErrors"] = errors
        manifest["downloadedAt"] = ISO8601DateFormatter().string(from: Date())
        do {
            try writeManifest(manifest, to: manifestURL)
            logger.info("Finished \(folderURL.lastPathComponent, privacy: .public): \(savedCount)/\(media.count)")
        } catch {
            logger.error("Could not update \(manifestURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static func loadManifest(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let manifest = object as? [String: Any] else { return nil }
        return manifest
    }

    nonisolated private static func mediaEntries(from manifest: [String: Any]) -> [[String: Any]]? {
        for key in ["media", "contentUrls", "contentURLs", "content_urls", "urls"] {
            if let entries = manifest[key] as? [[String: Any]], !entries.isEmpty {
                return entries
            }
            if let urls = manifest[key] as? [String], !urls.isEmpty {
                return urls.map {
                    ["type": inferredKind(for: $0), "url": $0]
                }
            }
        }
        return nil
    }

    nonisolated private static func inferredKind(for value: String) -> String {
        guard let url = URL(string: value) else { return "video" }
        return ["avif", "gif", "heic", "jpeg", "jpg", "png", "webp"]
            .contains(url.pathExtension.lowercased()) ? "image" : "video"
    }

    nonisolated private static func writeManifest(_ manifest: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    nonisolated private static func downloadItem(
        _ item: [String: Any],
        index: Int,
        into folderURL: URL
    ) async throws -> DownloadResult {
        let expectedKind = (item["type"] as? String) == "image" ? "image" : "video"
        let alternatives = (item["alternatives"] as? [String]) ?? (item["candidates"] as? [String]) ?? []
        let primary = (item["url"] as? String) ?? (item["contentUrl"] as? String) ??
            (item["contentURL"] as? String) ?? (item["src"] as? String)
        let rawCandidates = [primary].compactMap { $0 } + alternatives
        let candidates = rawCandidates
            .compactMap(trustedMediaURL)
            .uniqued()
            .sorted { candidateScore($0, expectedKind: expectedKind) > candidateScore($1, expectedKind: expectedKind) }
        guard !candidates.isEmpty else { throw DownloadError.noTrustedSource }

        var lastError: Error = DownloadError.noUsableMedia
        for (candidateIndex, source) in candidates.enumerated() {
            do {
                var request = URLRequest(url: source)
                request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                request.timeoutInterval = 45
                let (temporaryURL, response) = try await URLSession.shared.download(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else {
                    throw DownloadError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
                }

                let mimeType = (response.mimeType ?? "").lowercased()
                guard let actualKind = mediaKind(mimeType: mimeType, source: source) else {
                    throw DownloadError.unexpectedContentType(mimeType)
                }

                if expectedKind == "video", actualKind == "image",
                   candidates[(candidateIndex + 1)...].contains(where: looksLikeVideoURL) {
                    continue
                }

                let fileExtension = extensionFor(mimeType: mimeType, kind: actualKind, source: source)
                if actualKind == "video" {
                    guard await isPlayableVideo(
                        at: temporaryURL,
                        fileExtension: fileExtension
                    ) else {
                        throw DownloadError.unplayableVideo
                    }
                }

                let filename = "\(String(format: "%02d", index + 1)).\(fileExtension)"
                try installDownloadedFile(temporaryURL, as: filename, in: folderURL)
                return DownloadResult(kind: actualKind, filename: filename, source: source)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    nonisolated private static func isPlayableVideo(
        at temporaryURL: URL,
        fileExtension: String
    ) async -> Bool {
        let typedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdbd-validation-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        do {
            try FileManager.default.copyItem(at: temporaryURL, to: typedURL)
            defer { try? FileManager.default.removeItem(at: typedURL) }
            let asset = AVURLAsset(url: typedURL)
            guard try await asset.load(.isPlayable) else { return false }
            return !((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty
        } catch {
            return false
        }
    }

    nonisolated private static func trustedMediaURL(_ value: String) -> URL? {
        guard var components = URLComponents(string: value), components.scheme == "https",
              components.user == nil, components.password == nil,
              let host = components.host?.lowercased(),
              ["instagram.com", "cdninstagram.com", "fbcdn.net"].contains(where: {
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        components.queryItems = components.queryItems?.filter { !["bytestart", "byteend"].contains($0.name) }
        return components.url
    }

    nonisolated private static func candidateScore(_ url: URL, expectedKind: String) -> Int {
        let value = url.absoluteString.lowercased()
        let tag = encodingTag(url)
        var score = 0
        if tag.contains("h264") || tag.contains("avc") || tag.contains("dash_baseline") { score += 300 }
        if tag.contains("progressive") { score += 200 }
        if tag.contains("vp9") || tag.contains("av1") { score -= 300 }
        if looksLikeVideoURL(url) { score += expectedKind == "video" ? 120 : 20 }
        if ["jpg", "jpeg", "png", "webp", "avif"].contains(url.pathExtension.lowercased()) {
            score += expectedKind == "image" ? 120 : -40
        }
        if value.contains("/rsrc.php/") || ["css", "js"].contains(url.pathExtension.lowercased()) { score -= 1000 }
        return score
    }

    nonisolated private static func encodingTag(_ url: URL) -> String {
        guard let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "efg" })?.value,
              let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return String(describing: object["vencode_tag"] ?? object["encode_tag"] ?? "").lowercased()
    }

    nonisolated private static func looksLikeVideoURL(_ url: URL) -> Bool {
        let value = url.absoluteString.lowercased()
        return ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) ||
            value.contains("/v/t16/") || value.contains("/o1/v/")
    }

    nonisolated private static func mediaKind(mimeType: String, source: URL) -> String? {
        if mimeType.hasPrefix("image/") { return "image" }
        if mimeType.hasPrefix("video/") { return "video" }
        if ["application/octet-stream", "binary/octet-stream", ""].contains(mimeType), looksLikeVideoURL(source) {
            return "video"
        }
        return nil
    }

    nonisolated private static func extensionFor(mimeType: String, kind: String, source: URL) -> String {
        let extensions = [
            "image/avif": "avif", "image/gif": "gif", "image/heic": "heic",
            "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp",
            "video/mp4": "mp4", "video/quicktime": "mov", "video/x-m4v": "m4v"
        ]
        if let fileExtension = extensions[mimeType] { return fileExtension }
        let sourceExtension = source.pathExtension.lowercased()
        if !sourceExtension.isEmpty { return sourceExtension }
        return kind == "video" ? "mp4" : "jpg"
    }

    nonisolated private static func installDownloadedFile(
        _ temporaryURL: URL,
        as filename: String,
        in folderURL: URL
    ) throws {
        let fileManager = FileManager.default
        let stagingURL = folderURL.appendingPathComponent(".\(filename).\(UUID().uuidString).download")
        let destinationURL = folderURL.appendingPathComponent(filename)
        try fileManager.copyItem(at: temporaryURL, to: stagingURL)
        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
    }
}

private struct DownloadResult: Sendable {
    let kind: String
    let filename: String
    let source: URL
}

private enum DownloadError: LocalizedError {
    case noTrustedSource
    case noUsableMedia
    case httpStatus(Int)
    case unexpectedContentType(String)
    case unplayableVideo

    var errorDescription: String? {
        switch self {
        case .noTrustedSource: "No trusted Instagram media URL was found."
        case .noUsableMedia: "No downloadable image or video was found."
        case .httpStatus(let status): "The media server returned HTTP \(status)."
        case .unexpectedContentType(let type): "Unexpected response type: \(type.isEmpty ? "unknown" : type)."
        case .unplayableVideo: "The downloaded video is not playable by AVFoundation."
        }
    }
}

private extension Sequence where Element: Hashable {
    nonisolated func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
