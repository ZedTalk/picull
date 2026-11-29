import AppKit
import Photos

/// Culling inside the Apple Photos library.
///
/// Photos can't hold star ratings, keywords or sidecars, so each piCull level is
/// shown as an album (and Great as a Favorite too). piCull's exact level is kept
/// in its own small database, keyed by each photo's local identifier.
enum PhotosLink {
    static let scheme = "picull-photos"

    static let albumTitles: [Rating: String] = [
        .great: "piCull - Best",
        .lightEdit: "piCull - Keep",
        .heavyEdit: "piCull - Maybe",
        .delete: "piCull - Rejects",
    ]

    /// Photos items are shown through the same image pipeline as files,
    /// using a URL that carries the photo's local identifier.
    static func url(for id: String) -> URL {
        URL(string: "\(scheme):///\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)")!
    }

    static func assetID(_ url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return String(url.path.dropFirst()).removingPercentEncoding
    }

    static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    // MARK: Access

    enum Access { case allowed, limited, denied, undecided }

    static var access: Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return .allowed
        case .limited: return .limited
        case .notDetermined: return .undecided
        default: return .denied
        }
    }

    static func requestAccess() async -> Access {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return access
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Choosing what to cull

    struct Album: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
    }

    /// The user's albums, plus Favorites. Not the whole library, so big libraries stay fast.
    static func albums() -> [Album] {
        var out: [Album] = []
        let imagesOnly = PHFetchOptions()
        imagesOnly.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        func add(_ c: PHAssetCollection) {
            let n = PHAsset.fetchAssets(in: c, options: imagesOnly).count
            if n > 0 { out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Untitled", count: n)) }
        }
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
            .enumerateObjects { c, _, _ in add(c) }
        let user = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var userAlbums: [Album] = []
        user.enumerateObjects { c, _, _ in
            let n = PHAsset.fetchAssets(in: c, options: imagesOnly).count
            if n > 0 { userAlbums.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Untitled", count: n)) }
        }
        return out + userAlbums.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func countPhotos(from: Date, to: Date) -> Int {
        PHAsset.fetchAssets(with: dateRangeOptions(from: from, to: to)).count
    }

    private static func dateRangeOptions(from: Date, to: Date) -> PHFetchOptions {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "mediaType == %d AND creationDate >= %@ AND creationDate < %@",
                                  PHAssetMediaType.image.rawValue, from as NSDate, to as NSDate)
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return o
    }

    enum Scope {
        case album(id: String, title: String)
        case dates(from: Date, to: Date)

        var title: String {
            switch self {
            case .album(_, let title): return title
            case .dates(let from, let to):
                let f = DateFormatter()
                f.dateStyle = .medium
                f.timeStyle = .none
                let end = Calendar.current.date(byAdding: .second, value: -1, to: to) ?? to
                return "\(f.string(from: from)) – \(f.string(from: end))"
            }
        }
    }

    // MARK: Big sets, in parts

    /// Above this many photos piCull suggests working in parts. A part is a
    /// comfortable session, and keeps the window quick.
    static let partSize = 500

    static func partCount(total: Int, size: Int = partSize) -> Int { max(1, (total + size - 1) / size) }

    static func partRange(_ part: Int, total: Int, size: Int = partSize) -> Range<Int> {
        let start = min(part * size, total)
        return start..<min(total, start + size)
    }

    /// "Part 2 of 7 · photos 501–1,000 of 3,214"
    static func partLabel(_ part: Int, total: Int, size: Int = partSize) -> String {
        let r = partRange(part, total: total, size: size)
        let n = NumberFormatter()
        n.numberStyle = .decimal
        func f(_ x: Int) -> String { n.string(from: NSNumber(value: x)) ?? "\(x)" }
        return "Part \(part + 1) of \(partCount(total: total, size: size)) · photos \(f(r.lowerBound + 1))–\(f(r.upperBound)) of \(f(total))"
    }

    /// For a date range that's too big: an end date that keeps it to about `size`
    /// photos, by stopping before the day the size-th photo was taken.
    static func suggestedEnd(from: Date, to: Date, size: Int = partSize) -> (end: Date, count: Int)? {
        let all = PHAsset.fetchAssets(with: dateRangeOptions(from: from, to: to))
        guard all.count > size, let date = all.object(at: size).creationDate else { return nil }
        let cal = Calendar.current
        var end = cal.startOfDay(for: date)
        if end <= from { end = cal.date(byAdding: .day, value: 1, to: end)! }   // all on one day
        return (end, countPhotos(from: from, to: end))
    }

    private static func fetch(_ scope: Scope) -> PHFetchResult<PHAsset>? {
        switch scope {
        case .album(let id, _):
            guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
            else { return nil }
            let o = PHFetchOptions()
            o.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            return PHAsset.fetchAssets(in: c, options: o)
        case .dates(let from, let to):
            return PHAsset.fetchAssets(with: dateRangeOptions(from: from, to: to))
        }
    }

    /// The photos to cull, oldest first, with any rating piCull already gave them.
    /// `range` picks one part of a big set; nil means all of it.
    static func items(for scope: Scope, range: Range<Int>? = nil, store: PhotosRatingStore) -> (items: [PhotoItem], total: Int) {
        guard let all = fetch(scope) else { return ([], 0) }
        let total = all.count
        let wanted = range.map { $0.clamped(to: 0..<total) } ?? 0..<total
        guard !wanted.isEmpty else { return ([], total) }
        let assets = all.objects(at: IndexSet(integersIn: wanted))
        // If piCull's own database is missing (a new Mac, say), fall back to the albums.
        let fromAlbums = PhotoKitBackend.shared.memberships()
        let nameFormat = DateFormatter()
        nameFormat.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var out: [PhotoItem] = []
        out.reserveCapacity(assets.count)
        for a in assets {
            let id = a.localIdentifier
            let name = a.creationDate.map { nameFormat.string(from: $0) } ?? "Photo"
            out.append(PhotoItem(id: id, name: name, display: url(for: id), files: [],
                                 rating: store.level(id) ?? fromAlbums[id], date: a.creationDate))
        }
        return (out, total)
    }

    // MARK: Images

    /// Asks Photos for the image, downloading from iCloud if needed.
    /// `maxPixel` nil means full size, for 1:1 zoom.
    static func image(_ id: String, maxPixel: Int?) async -> CGImage? {
        await request(id, maxPixel: maxPixel, network: true).image
    }

    struct Result {
        var image: CGImage?
        /// Photos only has this one in iCloud (Optimize Mac Storage).
        var inCloud = false
    }

    /// One image request. With `network` off it only uses what's on this Mac and
    /// reports whether the rest is in iCloud. Leaving the photo cancels the request,
    /// so skipping ahead doesn't queue up downloads.
    static func request(_ id: String, maxPixel: Int?, network: Bool, fast: Bool = false,
                        progress: (@Sendable (Double) -> Void)? = nil) async -> Result {
        guard let asset = asset(id) else { return Result() }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = network
        opts.deliveryMode = fast ? .fastFormat : .highQualityFormat
        opts.resizeMode = maxPixel == nil ? .none : .fast
        if let progress { opts.progressHandler = { p, _, _, _ in progress(p) } }
        let size = maxPixel.map { CGSize(width: $0, height: $0) } ?? PHImageManagerMaximumSize
        let requestID = RequestID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
                let once = Once()
                requestID.value = PHImageManager.default().requestImage(
                    for: asset, targetSize: size, contentMode: .aspectFit, options: opts) { img, info in
                    guard once.first() else { return }
                    let cloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    cont.resume(returning: Result(image: img?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                                  inCloud: img == nil && cloud))
                }
            }
        } onCancel: {
            PHImageManager.default().cancelImageRequest(requestID.value)
        }
    }

    private final class RequestID: @unchecked Sendable { var value: PHImageRequestID = PHInvalidImageRequestID }
    private final class Once: @unchecked Sendable {
        private var done = false
        private let lock = NSLock()
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    static func pixelSize(_ id: String) -> CGSize? {
        asset(id).map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
    }
}

// MARK: - piCull's own record of levels

/// piCull's exact level for each Photos item, since Photos has nowhere to keep it.
/// A small JSON file in Application Support.
final class PhotosRatingStore {
    struct Entry: Codable, Equatable {
        var level: Int
        /// True when piCull made it a Favorite (so piCull may undo that later).
        var favoritedByPicull: Bool
    }

    let url: URL
    private(set) var entries: [String: Entry] = [:]

    static let standardURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("piCull", isDirectory: true)
        return dir.appendingPathComponent("photos-ratings.json")
    }()

    init(url: URL = PhotosRatingStore.standardURL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = e
        }
    }

    func level(_ id: String) -> Rating? { entries[id].flatMap { Rating(rawValue: $0.level) } }
    func entry(_ id: String) -> Entry? { entries[id] }

    func set(_ id: String, _ entry: Entry?) {
        entries[id] = entry
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }
}

// MARK: - Changes in Photos

/// Everything piCull changes in Photos. Replaceable so the self-test can check the
/// logic without touching a real library.
protocol PhotosBackend: AnyObject {
    func isFavorite(_ id: String) -> Bool
    /// Puts the photo in the album for `level` (or none) and out of the other piCull albums,
    /// and sets Favorite when `favorite` isn't nil.
    func apply(_ id: String, level: Rating?, favorite: Bool?) async throws
    /// Photos shows its own confirmation and moves the photos to Recently Deleted.
    /// Returns false if the person cancels.
    func delete(_ ids: [String]) async throws -> Bool
    func memberships() -> [String: Rating]
}

final class PhotoKitBackend: PhotosBackend {
    static let shared = PhotoKitBackend()

    func isFavorite(_ id: String) -> Bool { PhotosLink.asset(id)?.isFavorite ?? false }

    /// The four piCull albums, created the first time they're needed.
    private func albumIDs(create: Bool) async throws -> [Rating: String] {
        var ids: [Rating: String] = [:]
        var missing: [Rating] = []
        for (level, title) in PhotosLink.albumTitles {
            if let c = Self.album(titled: title) { ids[level] = c.localIdentifier } else { missing.append(level) }
        }
        guard create, !missing.isEmpty else { return ids }
        var placeholders: [Rating: String] = [:]
        try await PHPhotoLibrary.shared().performChanges {
            for level in missing {
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: PhotosLink.albumTitles[level]!)
                placeholders[level] = req.placeholderForCreatedAssetCollection.localIdentifier
            }
        }
        return ids.merging(placeholders) { a, _ in a }
    }

    private static func album(titled title: String) -> PHAssetCollection? {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "title == %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: o).firstObject
    }

    func apply(_ id: String, level: Rating?, favorite: Bool?) async throws {
        let albums = try await albumIDs(create: level != nil)
        guard let asset = PhotosLink.asset(id) else { return }
        let containing = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        var inside = Set<String>()
        containing.enumerateObjects { c, _, _ in inside.insert(c.localIdentifier) }
        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
            guard let a = assets.firstObject else { return }
            for (l, albumID) in albums {
                guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject,
                      let req = PHAssetCollectionChangeRequest(for: c) else { continue }
                // Only one piCull album per photo.
                if l == level, !inside.contains(albumID) { req.addAssets(assets) }
                if l != level, inside.contains(albumID) { req.removeAssets(assets) }
            }
            if let favorite, a.isFavorite != favorite { PHAssetChangeRequest(for: a).isFavorite = favorite }
        }
    }

    func delete(_ ids: [String]) async throws -> Bool {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return true }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
            return true
        } catch let e as NSError where e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue {
            return false
        }
    }

    func memberships() -> [String: Rating] {
        guard PhotosLink.access == .allowed || PhotosLink.access == .limited else { return [:] }
        var out: [String: Rating] = [:]
        for (level, title) in PhotosLink.albumTitles {
            guard let c = Self.album(titled: title) else { continue }
            PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in out[a.localIdentifier] = level }
        }
        return out
    }
}
