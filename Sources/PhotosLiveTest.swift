import AppKit
import Photos

/// `--photostest <log file>`: a real test against the Photos library.
/// Makes a "piCull Test" album with 4 labelled test images, culls them in the
/// app window, checks the albums and Favorites, then deletes the reject
/// (Photos asks first). Needs the person at the Mac to allow access and confirm.
@MainActor
enum PhotosLiveTest {
    static func run(log path: String) async {
        var lines: [String] = []
        var failures = 0
        func note(_ s: String) {
            lines.append(s)
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        func check(_ ok: Bool, _ what: String) {
            note((ok ? "  ok    " : "  FAIL  ") + what)
            if !ok { failures += 1 }
        }
        func settle() async { await Library.current?.photosSettled() }

        note("Asking for Photos access…")
        let access = await PhotosLink.requestAccess()
        guard access == .allowed || access == .limited else {
            note("No access to Photos (\(access)). Stopping.\nDONE"); return
        }
        check(true, "access granted (\(access == .limited ? "limited" : "full"))")

        // 1. Test album with 4 labelled images, one minute apart.
        var ids: [String] = []
        var albumID = ""
        let start = Date(timeIntervalSince1970: 1_767_225_600) // 1 Jan 2026
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "piCull Test")
                albumID = album.placeholderForCreatedAssetCollection.localIdentifier
                var placeholders: [PHObjectPlaceholder] = []
                for n in 1...4 {
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    opts.originalFilename = "piCull-test-\(n).jpg"
                    req.addResource(with: .photo, data: testImage(n), options: opts)
                    req.creationDate = start.addingTimeInterval(Double(n) * 60)
                    if let p = req.placeholderForCreatedAsset { placeholders.append(p); ids.append(p.localIdentifier) }
                }
                album.addAssets(placeholders as NSArray)
            }
            check(ids.count == 4, "made the piCull Test album with 4 test images")
        } catch {
            note("Couldn't make the test album: \(error.localizedDescription)\nDONE"); return
        }

        // 2. Open it in the app window.
        guard let lib = Library.current else { note("No app window.\nDONE"); return }
        lib.openPhotos(.album(id: albumID, title: "piCull Test"))
        check(lib.isPhotos && lib.items.map(\.id) == ids, "the album opens in piCull, oldest first")
        var thumbs = 0
        for item in lib.items where await ImageLoader.shared.thumb(item.display) != nil { thumbs += 1 }
        check(thumbs == 4, "thumbnails load from Photos (\(thumbs) of 4)")
        let preview = await ImageLoader.shared.preview(lib.items[0].display)
        let full = await ImageLoader.shared.full(lib.items[0].display)
        check(preview != nil && full?.width == 1200, "the photo and its full size (for 1:1) load")

        // 3. Cull: 4, 3, 2, 1.
        func rate(_ i: Int, _ key: Character) async {
            lib.select(i); lib.handle(.char(key)); await settle()
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        for (i, key) in ["4", "3", "2", "1"].enumerated() { await rate(i, Character(key)) }
        var albums = PhotoKitBackend.shared.memberships()
        check(albums[ids[0]] == .great && albums[ids[1]] == .lightEdit && albums[ids[2]] == .heavyEdit && albums[ids[3]] == .delete,
              "each photo is in its piCull album: Best, Keep, Maybe, Rejects")
        check(PhotosLink.asset(ids[0])?.isFavorite == true, "the Best photo is a Favorite")
        check(PhotosLink.asset(ids[1])?.isFavorite == false, "the others are not Favorites")

        // 4. Change a level: it moves albums, and loses the Favorite piCull gave it.
        await rate(0, "3")
        albums = PhotoKitBackend.shared.memberships()
        check(albums[ids[0]] == .lightEdit && PhotosLink.asset(ids[0])?.isFavorite == false,
              "moving Best to Keep changes album and removes the Favorite")
        var inPicullAlbums = 0
        for title in Array(PhotosLink.albumTitles.values) {
            let o = PHFetchOptions()
            o.predicate = NSPredicate(format: "title == %@", title)
            guard let c = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: o).firstObject else { continue }
            var found = false
            PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in if a.localIdentifier == ids[0] { found = true } }
            if found { inPicullAlbums += 1 }
        }
        check(inPicullAlbums == 1, "it's in only one piCull album")
        await rate(0, "4")
        check(PhotosLink.asset(ids[0])?.isFavorite == true, "back to Best: Favorite again")
        check(PhotosRatingStore().level(ids[0]) == .great, "piCull's database has the exact level")

        // 5. Delete the reject. Photos asks first.
        note("Deleting the reject: Photos will ask you to confirm…")
        lib.finishPhotos(deleteRejects: true)
        await settle()
        let stillThere = PhotosLink.asset(ids[3]) != nil
        check(!stillThere, "the reject is deleted (it should be in Recently Deleted)")
        check(lib.items.count == 3, "the app shows the 3 photos left")

        note(failures == 0 ? "PHOTOS LIVE ALL PASSED" : "PHOTOS LIVE \(failures) FAILED")
        note("DONE")
    }

    /// A 1200x800 test image: a colour per number and that many white bars, so
    /// each is easy to recognise in Photos.
    private static func testImage(_ n: Int) -> Data {
        let w = 1200, h = 800
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.2, 0.7, 0.3), (0.9, 0.8, 0.2), (0.95, 0.55, 0.2), (0.85, 0.25, 0.25)]
        let c = colors[(n - 1) % 4]
        ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        for b in 0..<n { ctx.fill(CGRect(x: 150 + b * 120, y: 200, width: 60, height: 400)) }
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
    }
}
