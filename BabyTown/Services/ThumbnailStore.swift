import UIKit
import ImageIO

/// On-disk store for moment / prompt-photo thumbnails, fronted by an in-memory `NSCache`.
///
/// Keeps photo bytes out of `moments.json` / `prompt_memories.json` so that:
/// - launch no longer decodes every photo into RAM, and
/// - memory stays bounded (the cache evicts under pressure and off-screen).
///
/// Thread-safe: `NSCache` is thread-safe, disk writes are serialized on a private queue,
/// so the synchronous `image(for:)` accessor can be called from any context (it backs
/// `Moment.thumbnail` / `PromptPhoto.thumbnail`).
final class ThumbnailStore: @unchecked Sendable {

    static let shared = ThumbnailStore()

    private let cache = NSCache<NSString, UIImage>()
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.babytown.thumbnailstore", attributes: .concurrent)

    /// Bumped whenever an id's photo is replaced, so downsampled copies cached under the
    /// old version are never served again (they are keyed by id, size and version).
    private var versions: [UUID: Int] = [:]
    private let versionLock = NSLock()

    private func version(of id: UUID) -> Int {
        versionLock.lock(); defer { versionLock.unlock() }
        return versions[id] ?? 0
    }

    /// The photo for `id` changed on disk: drop stale downsampled copies and tell views
    /// showing it (`MomentThumbnailView`) to load it again. Without this a photo that
    /// arrived from the partner after its card appeared only showed after a relaunch
    /// (QA 2026-11-27, C-3).
    private func photoDidChange(for id: UUID) {
        versionLock.lock()
        versions[id, default: 0] += 1
        versionLock.unlock()
        let post = { NotificationCenter.default.post(name: .thumbnailStoreDidChange, object: id) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    /// Per-account (`CovelaUserData/<scope>/thumbnails`), so a second account on the
    /// same phone never sees the first account's moment thumbnails.
    private var directory: URL {
        CovelaUserScope.scopedItem(named: "thumbnails", isDirectory: true)
    }

    private init() {
        cache.totalCostLimit = 64 * 1024 * 1024 // ~64 MB of decoded thumbnails
    }

    // MARK: - Paths

    func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).jpg")
    }

    func hasFile(for id: UUID) -> Bool {
        fileManager.fileExists(atPath: url(for: id).path)
    }

    private func cost(of image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }

    // MARK: - Writing

    /// Keep an image in memory without touching disk. Called when a `Moment` is constructed,
    /// so its thumbnail is available immediately (the next save persists it to disk).
    func cache(_ image: UIImage, for id: UUID) {
        cache.setObject(image, forKey: id.uuidString as NSString, cost: cost(of: image))
    }

    /// Cache + write to disk immediately.
    func store(_ image: UIImage, for id: UUID) {
        cache(image, for: id)
        writeToDisk(image, for: id)
    }

    /// One-time migration of a legacy inline thumbnail. Caches the decoded image for display
    /// AND writes the original JPEG bytes straight to disk (no re-encode), immediately, so the
    /// photo survives even if the in-memory cache evicts it before the next save. Idempotent.
    func importLegacyData(_ data: Data, for id: UUID) {
        if let image = UIImage(data: data) {
            cache(image, for: id)
        }
        guard !hasFile(for: id) else { return }
        let fileURL = url(for: id)
        ioQueue.async(flags: .barrier) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Write the cached image to disk if there's no file yet. Idempotent and cheap once
    /// the file exists — covers brand-new moments whose bytes only exist in memory.
    func persistIfNeeded(for id: UUID) {
        guard !hasFile(for: id) else { return }
        guard let image = cache.object(forKey: id.uuidString as NSString) else { return }
        writeToDisk(image, for: id)
    }

    private func writeToDisk(_ image: UIImage, for id: UUID) {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return }
        let fileURL = url(for: id)
        ioQueue.async(flags: .barrier) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// The stored JPEG bytes, read in order with pending writes. Couple sync uploads and
    /// fingerprints these exact bytes.
    func fileData(for id: UUID) -> Data? {
        if !hasFile(for: id) { persistIfNeeded(for: id) }
        let fileURL = url(for: id)
        return ioQueue.sync(flags: .barrier) {
            try? Data(contentsOf: fileURL)
        }
    }

    /// Writes downloaded JPEG bytes as-is (no re-encode, so the fingerprint matches the
    /// partner's upload and the photo is not uploaded back) and caches the decoded image.
    func storeDownloadedJPEG(_ data: Data, for id: UUID) {
        let fileURL = url(for: id)
        ioQueue.sync(flags: .barrier) {
            try? data.write(to: fileURL, options: .atomic)
        }
        if let image = UIImage(data: data) {
            cache(image, for: id)
        } else {
            cache.removeObject(forKey: id.uuidString as NSString)
        }
        photoDidChange(for: id)
    }

    /// Deletes every thumbnail of the active account (end of a relationship).
    func removeAll() {
        cache.removeAllObjects()
        let dir = directory
        ioQueue.sync(flags: .barrier) {
            try? fileManager.removeItem(at: dir)
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func remove(for id: UUID) {
        cache.removeObject(forKey: id.uuidString as NSString)
        let fileURL = url(for: id)
        ioQueue.async(flags: .barrier) {
            try? self.fileManager.removeItem(at: fileURL)
        }
    }

    // MARK: - Reading

    /// Full (as-stored) image: memory cache → disk → nil. Backs the synchronous
    /// `thumbnail` accessors used by non-feed call sites (viewer, share, map).
    func image(for id: UUID) -> UIImage? {
        let key = id.uuidString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let data = try? Data(contentsOf: url(for: id)), let image = UIImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: key, cost: cost(of: image))
        return image
    }

    /// Downsampled decode for grids/cards, intended to be called off the main thread.
    /// Cached per size bucket so repeat appearances are instant. Falls back to the cached
    /// full image when there's no file yet (e.g. a brand-new, not-yet-persisted moment).
    func downsampledImage(for id: UUID, maxPixel: CGFloat) -> UIImage? {
        let key = "\(id.uuidString)#\(Int(maxPixel))#v\(version(of: id))" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let source = CGImageSourceCreateWithURL(url(for: id) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return image(for: id)
        }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: cost(of: image))
        return image
    }
}

extension Notification.Name {
    /// A moment photo was replaced on disk (`object`: the moment's `UUID`).
    static let thumbnailStoreDidChange = Notification.Name("thumbnailStoreDidChange")
}
