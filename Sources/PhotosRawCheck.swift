import AppKit
import Photos

/// `--photosraw <log file>`: read-only timing check on the album whose name
/// contains "RAW". Finds out whether slow photos are waiting on iCloud or on
/// Photos rendering RAW files. Downloads at most one photo; changes nothing.
@MainActor
enum PhotosRawCheck {
    static func run(log path: String) async {
        var lines: [String] = []
        func note(_ s: String) {
            lines.append(s)
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        let access = await PhotosLink.requestAccess()
        guard access == .allowed || access == .limited else { note("No access.\nDONE"); return }

        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "title CONTAINS[c] %@", "raw")
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: o)
        var names: [String] = []
        albums.enumerateObjects { c, _, _ in names.append("\(c.localizedTitle ?? "?") (\(PHAsset.fetchAssets(in: c, options: nil).count))") }
        note("albums with RAW in the name: \(names.joined(separator: ", "))")
        guard let album = albums.firstObject else { note("DONE"); return }
        let assets = PHAsset.fetchAssets(in: album, options: nil)
        note("checking the first 10 of \(assets.count) in \(album.localizedTitle ?? "?")")

        var firstInCloud: String?
        for i in 0..<min(10, assets.count) {
            let a = assets.object(at: i)
            let res = PHAssetResource.assetResources(for: a)
            let kinds = res.map { "\($0.originalFilename) [\($0.uniformTypeIdentifier)]" }.joined(separator: " + ")
            func time(_ px: Int?, fast: Bool = false) async -> (Double, PhotosLink.Result) {
                let t = Date()
                let r = await PhotosLink.request(a.localIdentifier, maxPixel: px, network: false, fast: fast)
                return (Date().timeIntervalSince(t), r)
            }
            let thumb = await time(240, fast: true)
            let p2560 = await time(2560)
            let p3456 = await time(3456)
            func d(_ x: (Double, PhotosLink.Result)) -> String {
                x.1.image != nil ? String(format: "%.2fs (%dpx)", x.0, max(x.1.image!.width, x.1.image!.height))
                                 : (x.1.inCloud ? "in iCloud" : "none")
            }
            note("  \(i + 1). \(kinds)\n      thumb \(d(thumb)), 2560px \(d(p2560)), 3456px \(d(p3456))")
            if p2560.1.inCloud, firstInCloud == nil { firstInCloud = a.localIdentifier }
        }
        if let id = firstInCloud {
            note("downloading one from iCloud to time it (up to 2 minutes)…")
            let t = Date()
            let r = await PhotosLink.request(id, maxPixel: 2560, network: true)
            note(String(format: "  download took %.1fs, got image: %@", Date().timeIntervalSince(t), r.image != nil ? "yes" : "no"))
        }
        note("DONE")
    }
}
