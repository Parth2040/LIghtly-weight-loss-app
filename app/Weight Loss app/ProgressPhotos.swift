//
//  ProgressPhotos.swift
//  Light: Weight Loss Tracker
//
//  Reading the progress photos the user has taken.
//
//  These were only ever surfaced two ways: one full-size image on the day
//  detail screen, and a first-vs-latest pair inside the *cancellation* sheet.
//  That second one is the app's most emotionally powerful screen and it was
//  reachable only by trying to unsubscribe — so it's being promoted to Home and
//  Analytics, which means enumerating photos properly for the first time.
//
//  The loader that existed (`RetentionSheet.loadProgressPhotos`) decoded every
//  file at full resolution into an array of `UIImage`. Fine for two photos on a
//  sheet the user sees once; a memory problem for a timeline of ninety. Every
//  read here goes through ImageIO thumbnailing instead, which decodes at the
//  size actually needed and never materialises the full bitmap.
//
//  Storage layout is unchanged: `Documents/progress-<yyyy-MM-dd>.jpg`, one per
//  local calendar day, written by the log sheet and re-downloaded from GridFS
//  by `SyncManager.downloadMissingPhotos`.
//

import UIKit
import ImageIO

enum ProgressPhotos {

    private static let prefix = "progress-"
    private static let ext    = "jpg"

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func url(forDateKey key: String) -> URL {
        documentsURL.appendingPathComponent("\(prefix)\(key).\(ext)")
    }

    // MARK: - Enumeration

    /// Every date key that has a photo, oldest first.
    ///
    /// Filenames only — nothing is decoded. The ISO date in the name means a
    /// lexical sort is already chronological.
    static func allDateKeys() -> [String] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: documentsURL, includingPropertiesForKeys: nil
        ) else { return [] }

        return files
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == ext }
            .map { $0.lastPathComponent }
            .sorted()
            .compactMap { name in
                let key = name
                    .replacingOccurrences(of: prefix, with: "")
                    .replacingOccurrences(of: ".\(ext)", with: "")
                // Guard against anything that isn't actually a date key.
                return WeightHistory.date(fromKey: key) == nil ? nil : key
            }
    }

    static var count: Int { allDateKeys().count }

    static func exists(dateKey: String) -> Bool {
        FileManager.default.fileExists(atPath: url(forDateKey: dateKey).path)
    }

    // MARK: - Loading

    /// A downsampled image, decoded straight to `maxPixel` on its longest edge.
    ///
    /// `CGImageSourceCreateThumbnailAtIndex` with `shouldCacheImmediately`
    /// decodes once at the target size; loading the full JPEG and resizing
    /// afterwards would allocate the full bitmap first, which is the thing we're
    /// avoiding.
    static func thumbnail(dateKey: String, maxPixel: CGFloat) -> UIImage? {
        let url = url(forDateKey: dateKey) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel * UIScreen.main.scale
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else { return nil }

        return UIImage(cgImage: cgImage)
    }

    /// The full-resolution image. Only for full-screen viewing and share cards —
    /// never inside a list or a scroller.
    static func full(dateKey: String) -> UIImage? {
        guard let data = try? Data(contentsOf: url(forDateKey: dateKey)) else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Before / after

    /// The pair that drives every transformation view: the first photo the user
    /// ever took and the most recent one.
    ///
    /// `nil` with fewer than two photos, which is the signal for the numbers
    /// fallback. Note the two keys must differ — a single photo is not a
    /// comparison, however much we'd like one.
    struct Pair {
        let firstKey: String
        let latestKey: String

        var firstDate: Date? { WeightHistory.date(fromKey: firstKey) }
        var latestDate: Date? { WeightHistory.date(fromKey: latestKey) }

        /// Days between the two photos — the "N days of work" anchor.
        var daysBetween: Int {
            guard let a = firstDate, let b = latestDate else { return 0 }
            return Calendar.current.dateComponents([.day], from: a, to: b).day ?? 0
        }
    }

    static var pair: Pair? {
        let keys = allDateKeys()
        guard let first = keys.first, let last = keys.last, first != last else { return nil }
        return Pair(firstKey: first, latestKey: last)
    }

    // MARK: - Writing

    /// Save a photo for a day. Used by the log sheet.
    @discardableResult
    static func save(_ image: UIImage, forDateKey key: String, quality: CGFloat = 0.8) -> Bool {
        guard let data = image.jpegData(compressionQuality: quality) else { return false }
        do {
            try data.write(to: url(forDateKey: key))
            return true
        } catch {
            NSLog("Light: failed to write progress photo for \(key): \(error.localizedDescription)")
            return false
        }
    }
}
