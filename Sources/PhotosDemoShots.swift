import AppKit
import Photos

/// `--photosdemo <log> <jpeg folder> <shots folder>`: guide screenshots for Photos mode.
/// Imports the JPEGs into a temporary "piCull Demo" album, culls a few, saves pictures
/// of the window and the picker, then deletes the demo photos and album (Photos asks first).
@MainActor
enum PhotosDemoShots {
    static func run(log path: String, source: String, shots: String) async {
        var lines: [String] = []
        func note(_ s: String) {
            lines.append(s)
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        func snapshot(_ name: String, sheet: Bool) {
            let window = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil && $0.title.hasPrefix("Picull") }
            guard let view = (sheet ? window?.attachedSheet : window)?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { note("no \(name) to capture"); return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shots + "/\(name).png"))
            note("saved \(name)")
        }

        let access = await PhotosLink.requestAccess()
        guard access == .allowed || access == .limited, let lib = Library.current else { note("No access.\nDONE"); return }

        let files = ((try? FileManager.default.contentsOfDirectory(atPath: source)) ?? []).filter { $0.lowercased().hasSuffix(".jpg") }.sorted()
        var ids: [String] = []
        var albumID = ""
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "piCull Demo")
                albumID = album.placeholderForCreatedAssetCollection.localIdentifier
                var placeholders: [PHObjectPlaceholder] = []
                for f in files {
                    let url = URL(fileURLWithPath: source + "/" + f)
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    opts.originalFilename = f
                    req.addResource(with: .photo, fileURL: url, options: opts)
                    if let d = ImageLoader.captureDate(url) { req.creationDate = d }
                    if let p = req.placeholderForCreatedAsset { placeholders.append(p); ids.append(p.localIdentifier) }
                }
                album.addAssets(placeholders as NSArray)
            }
            note("imported \(ids.count) photos into piCull Demo")
        } catch { note("import failed: \(error.localizedDescription)\nDONE"); return }

        lib.openPhotos(.album(id: albumID, title: "piCull Demo"))
        for item in lib.items { _ = await ImageLoader.shared.thumb(item.display) }
        for (n, key) in ["4", "3", "4", "1"].enumerated() {
            lib.select(n); lib.handle(.char(Character(key)))
        }
        await lib.photosSettled()
        lib.select(0)
        _ = await ImageLoader.shared.preview(lib.items[0].display)
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        snapshot("photos-window", sheet: false)

        PhotosPickerSheet.startByDate = true
        PhotosPickerSheet.startFrom = Date(timeIntervalSince1970: 86_400 * 365)
        lib.showPhotosPicker = true
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        snapshot("photos-picker", sheet: true)
        lib.showPhotosPicker = false
        PhotosPickerSheet.startByDate = false
        PhotosPickerSheet.startFrom = nil
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        note("deleting the demo photos and album: Photos will ask you to confirm…")
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
                PHAssetCollectionChangeRequest.deleteAssetCollections(
                    PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil))
            }
            let store = PhotosRatingStore()
            for id in ids { store.set(id, nil) }
            note("demo photos and album deleted")
        } catch { note("delete not done: \(error.localizedDescription)") }
        note("DONE")
    }
}
