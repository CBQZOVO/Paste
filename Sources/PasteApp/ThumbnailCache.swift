import AppKit
import Foundation
import ImageIO
import PasteAgent
import PasteCore

/// Off-main-thread thumbnail, pixel-size and app-icon cache backed by ImageIO.
///
/// Hot SwiftUI render paths only read from in-memory `NSCache` (zero disk I/O
/// or `fileExists` syscalls per frame). Cache misses decode asynchronously on
/// a background task, deduplicated per key, and missing paths are negatively
/// cached so broken files are never re-stat'd on every selection change.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private final class PixelSize: NSObject {
        let width: Int
        let height: Int
        init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    private let cache = NSCache<NSString, NSImage>()
    private let iconCache = NSCache<NSString, NSImage>()
    private let fileIconCache = NSCache<NSString, NSImage>()
    private let sizeCache = NSCache<NSString, PixelSize>()

    private var missingPaths = Set<String>()
    private var inFlightThumbnails: [String: Task<NSImage?, Never>] = [:]
    private var inFlightSizes: [String: Task<(width: Int, height: Int)?, Never>] = [:]
    private var inFlightIcons: [String: Task<NSImage?, Never>] = [:]

    nonisolated private static let maxFileBytes: UInt64 = 20 * 1024 * 1024
    private static let maxMissingEntries = 256

    private init() {
        cache.countLimit = 240
        // Decoded bitmaps are large; bill them so memory stays bounded even
        // with fewer than countLimit entries.
        cache.totalCostLimit = 64 * 1024 * 1024
        iconCache.countLimit = 120
        fileIconCache.countLimit = 120
        sizeCache.countLimit = 500
    }

    // MARK: - Synchronous in-memory lookups (zero disk I/O)

    func cachedThumbnail(for path: String, maxPixel: Int = 480) -> NSImage? {
        cache.object(forKey: Self.thumbKey(path, maxPixel: maxPixel))
    }

    func cachedPixelSize(at path: String) -> (width: Int, height: Int)? {
        guard let hit = sizeCache.object(forKey: path as NSString) else { return nil }
        return (hit.width, hit.height)
    }

    func cachedAppIcon(for path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        return iconCache.object(forKey: path as NSString)
    }

    /// Cached macOS Finder icon for a file path (keyed by extension for regular
    /// files so repeated file cards never hit LaunchServices on scroll).
    func fileIcon(for path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        let key: NSString
        if ext.isEmpty || ext == "app" || ext == "bundle" {
            key = ("path:" + path) as NSString
        } else {
            key = ("ext:" + ext) as NSString
        }
        if let hit = fileIconCache.object(forKey: key) {
            return hit
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 24, height: 24)
        fileIconCache.setObject(icon, forKey: key)
        return icon
    }

    func isKnownMissing(_ path: String) -> Bool {
        missingPaths.contains(path)
    }

    // MARK: - Asynchronous background loaders (deduplicated)

    func loadThumbnail(for path: String, maxPixel: Int = 480) async -> NSImage? {
        let keyString = "\(path)#\(maxPixel)"
        if let hit = cache.object(forKey: keyString as NSString) { return hit }
        if missingPaths.contains(path) { return nil }
        if let existing = inFlightThumbnails[keyString] {
            return await existing.value
        }

        let task = Task<NSImage?, Never> { [weak self] in
            let cgImage = await Task.detached(priority: .userInitiated) {
                Self.decodeThumbnailCGImage(at: path, maxPixel: maxPixel)
            }.value
            guard let self else { return nil }
            self.inFlightThumbnails.removeValue(forKey: keyString)
            guard let cgImage else {
                self.recordMissing(path)
                return nil
            }
            let image = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
            self.cache.setObject(
                image,
                forKey: keyString as NSString,
                cost: cgImage.bytesPerRow * cgImage.height
            )
            return image
        }
        inFlightThumbnails[keyString] = task
        return await task.value
    }

    /// Original pixel dimensions from image metadata — no pixel decode, and
    /// run off the main thread on cache miss so scrolling stays hitch-free.
    func loadPixelSize(at path: String) async -> (width: Int, height: Int)? {
        if let hit = sizeCache.object(forKey: path as NSString) {
            return (hit.width, hit.height)
        }
        if missingPaths.contains(path) { return nil }
        if let existing = inFlightSizes[path] {
            return await existing.value
        }

        let task = Task<(width: Int, height: Int)?, Never> { [weak self] in
            let dims = await Task.detached(priority: .userInitiated) {
                Self.readPixelSize(at: path)
            }.value
            guard let self else { return nil }
            self.inFlightSizes.removeValue(forKey: path)
            guard let dims else {
                self.recordMissing(path)
                return nil
            }
            self.sizeCache.setObject(
                PixelSize(width: dims.width, height: dims.height),
                forKey: path as NSString
            )
            return dims
        }
        inFlightSizes[path] = task
        return await task.value
    }

    /// Icon of the app a clip was copied from, downsampled off-thread to 72px.
    func loadAppIcon(for path: String) async -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let hit = iconCache.object(forKey: path as NSString) { return hit }
        if missingPaths.contains(path) { return nil }
        if let existing = inFlightIcons[path] {
            return await existing.value
        }

        let task = Task<NSImage?, Never> { [weak self] in
            let cgImage = await Task.detached(priority: .userInitiated) {
                Self.decodeIconCGImage(at: path, maxPixel: 72)
            }.value
            guard let self else { return nil }
            self.inFlightIcons.removeValue(forKey: path)
            guard let cgImage else {
                self.recordMissing(path)
                return nil
            }
            let image = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
            self.iconCache.setObject(image, forKey: path as NSString)
            return image
        }
        inFlightIcons[path] = task
        return await task.value
    }

    /// Pre-warm thumbnails, pixel sizes and app icons for the first visible
    /// cards so they appear instantaneously when the panel opens or refreshes.
    func prewarm(clips: ArraySlice<Clip>) {
        for clip in clips {
            if !clip.sourceIcon.isEmpty, cachedAppIcon(for: clip.sourceIcon) == nil {
                Task { _ = await self.loadAppIcon(for: clip.sourceIcon) }
            }
            if clip.kind == .image, let path = clip.imagePath {
                if cachedThumbnail(for: path, maxPixel: 360) == nil {
                    Task { _ = await self.loadThumbnail(for: path, maxPixel: 360) }
                }
                if cachedPixelSize(at: path) == nil {
                    Task { _ = await self.loadPixelSize(at: path) }
                }
            } else if clip.kind == .file, let files = clip.files {
                let images = ClipMedia.imagePaths(in: ClipMedia.paths(from: files), limit: 2)
                for path in images where cachedThumbnail(for: path, maxPixel: 220) == nil {
                    Task { _ = await self.loadThumbnail(for: path, maxPixel: 220) }
                }
            }
        }
    }

    // MARK: - Invalidation

    /// Drop everything cached for a deleted file so cards stop showing a
    /// stale image after the PNG is removed.
    func invalidate(path: String) {
        for pixel in [220, 360, 480, 1200] {
            let key = "\(path)#\(pixel)"
            cache.removeObject(forKey: key as NSString)
            inFlightThumbnails.removeValue(forKey: key)?.cancel()
        }
        sizeCache.removeObject(forKey: path as NSString)
        inFlightSizes.removeValue(forKey: path)?.cancel()
        iconCache.removeObject(forKey: path as NSString)
        inFlightIcons.removeValue(forKey: path)?.cancel()
        missingPaths.remove(path)
    }

    func removeAll() {
        cache.removeAllObjects()
        iconCache.removeAllObjects()
        fileIconCache.removeAllObjects()
        sizeCache.removeAllObjects()
        missingPaths.removeAll()
        for task in inFlightThumbnails.values { task.cancel() }
        for task in inFlightSizes.values { task.cancel() }
        for task in inFlightIcons.values { task.cancel() }
        inFlightThumbnails.removeAll()
        inFlightSizes.removeAll()
        inFlightIcons.removeAll()
    }

    // MARK: - Helpers

    private func recordMissing(_ path: String) {
        if missingPaths.count >= Self.maxMissingEntries {
            missingPaths.removeAll(keepingCapacity: true)
        }
        missingPaths.insert(path)
    }

    private static func thumbKey(_ path: String, maxPixel: Int) -> NSString {
        "\(path)#\(maxPixel)" as NSString
    }

    nonisolated private static func decodeThumbnailCGImage(at path: String, maxPixel: Int) -> CGImage? {
        guard ClipMedia.isImagePath(path),
              fileSize(at: path) <= maxFileBytes,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
        else { return nil }

        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    nonisolated private static func decodeIconCGImage(at path: String, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
        else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    nonisolated private static func readPixelSize(at path: String) -> (width: Int, height: Int)? {
        guard ClipMedia.isImagePath(path),
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    /// A missing file reports size 0 and is filtered out by the whitelist
    /// check above; an oversized file is skipped rather than decoded.
    nonisolated private static func fileSize(at path: String) -> UInt64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.uint64Value
    }
}
