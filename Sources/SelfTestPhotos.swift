import Foundation

/// Checks the Photos culling logic against a stand-in for Photos, so the
/// self-test never touches a real library.
@MainActor
enum PhotosSelfTest {
    final class FakePhotos: PhotosBackend {
        var favorites: Set<String> = []
        var albums: [String: Rating] = [:]
        var deleted: [String] = []
        var cancelNextDelete = false
        var albumChanges = 0

        func isFavorite(_ id: String) -> Bool { favorites.contains(id) }
        func apply(_ id: String, level: Rating?, favorite: Bool?) async throws {
            if albums[id] != level { albumChanges += 1 }
            albums[id] = level
            if let favorite { if favorite { favorites.insert(id) } else { favorites.remove(id) } }
        }
        func delete(_ ids: [String]) async throws -> Bool {
            if cancelNextDelete { cancelNextDelete = false; return false }
            deleted += ids
            for id in ids { albums[id] = nil }
            return true
        }
        func memberships() -> [String: Rating] { albums }
    }

    static func run(in root: URL) -> Bool {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "  ok    " : "  FAIL  ", what)
            if !ok { failures += 1 }
        }
        func settle(_ lib: Library) {
            var done = false
            Task { await lib.photosSettled(); done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }

        print("PHOTOS")
        let storeURL = root.appendingPathComponent("photos-ratings.json")
        try? FileManager.default.removeItem(at: storeURL)

        let id = "6F1A-22/L0/001"
        check(PhotosLink.assetID(PhotosLink.url(for: id)) == id, "a Photos identifier survives the trip through the image pipeline")

        let fake = FakePhotos()
        fake.favorites = ["B"]          // already a Favorite before piCull
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let made = ["A", "B", "C", "D"].enumerated().map { n, id in
            PhotoItem(id: id, name: id, display: PhotosLink.url(for: id), files: [], rating: nil,
                      date: start.addingTimeInterval(Double(n) * 60))
        }
        let lib = Library()
        lib.photosBackend = fake
        lib.photosStore = PhotosRatingStore(url: storeURL)
        lib.openPhotos(.album(id: "test", title: "Test"), items: made)
        func rate(_ i: Int, _ key: Character) { lib.select(i); lib.handle(.char(key)); settle(lib) }

        check(lib.isPhotos && lib.sourceTitle == "Test" && lib.items.count == 4, "an album opens as a Photos source")

        rate(0, "4")
        check(fake.albums["A"] == .great && fake.favorites.contains("A"), "Great: into piCull - Best and marked Favorite")
        check(lib.photosStore.entry("A") == .init(level: 4, favoritedByPicull: true), "piCull's database keeps the exact level")
        rate(0, "3")
        check(fake.albums["A"] == .lightEdit, "moving a level moves it to the new album only (Keep)")
        check(!fake.favorites.contains("A"), "the Favorite piCull added is taken away again")

        rate(1, "4")
        rate(1, "2")
        check(fake.albums["B"] == .heavyEdit && fake.favorites.contains("B"),
              "a photo that was already a Favorite stays one (Maybe album)")

        rate(2, "1")
        check(fake.albums["C"] == .delete, "Reject goes to piCull - Rejects")
        rate(2, "0")
        check(fake.albums["C"] == nil && lib.photosStore.entry("C") == nil, "clearing takes it out of every piCull album")
        lib.undo(); settle(lib)
        check(fake.albums["C"] == .delete && lib.items[2].rating == .delete, "undo puts it back in Rejects")

        let before = lib.items.count
        lib.select(3); lib.handle(.delete); settle(lib)
        check(lib.items.count == before && fake.deleted.isEmpty, "the Delete key never deletes from Photos")

        // Reopening reads levels from piCull's database.
        let reopened = PhotosRatingStore(url: storeURL)
        check(reopened.level("A") == .lightEdit && reopened.level("B") == .heavyEdit && reopened.level("C") == .delete
              && reopened.level("D") == nil, "levels are still there after reopening")

        fake.cancelNextDelete = true
        lib.finishPhotos(deleteRejects: true); settle(lib)
        check(lib.items.count == 4 && fake.deleted.isEmpty, "cancelling Photos' confirmation deletes nothing")
        lib.finishPhotos(deleteRejects: true); settle(lib)
        check(fake.deleted == ["C"] && lib.items.map(\.id) == ["A", "B", "D"] && lib.photosStore.entry("C") == nil,
              "Finish deletes only the rejects, after confirmation")
        lib.finishPhotos(deleteRejects: false); settle(lib)
        check(fake.deleted == ["C"], "Finish without the delete option deletes nothing")

        // Big sets open in parts of 500.
        check(PhotosLink.partCount(total: 1234) == 3 && PhotosLink.partRange(2, total: 1234) == 1000..<1234
              && PhotosLink.partCount(total: 500) == 1 && PhotosLink.partCount(total: 0) == 1, "part sizes add up")
        check(PhotosLink.partLabel(1, total: 1234) == "Part 2 of 3 · photos 501–1,000 of 1,234", "part label reads clearly")
        let big = (0..<1234).map { n in
            PhotoItem(id: "big\(n)", name: "big\(n)", display: PhotosLink.url(for: "big\(n)"), files: [], rating: nil,
                      date: start.addingTimeInterval(Double(n) * 60))
        }
        let lib3 = Library()
        lib3.photosBackend = FakePhotos()
        lib3.photosStore = PhotosRatingStore(url: storeURL)
        lib3.photosLoader = { _, range in (range.map { Array(big[$0.clamped(to: 0..<big.count)]) } ?? big, big.count) }
        let bigScope = PhotosLink.Scope.dates(from: start, to: start.addingTimeInterval(1e6))
        lib3.openPhotos(bigScope)
        check(lib3.items.count == 500 && lib3.photosPart == 0 && lib3.items.first?.id == "big0", "a big set opens at part 1 of 3, 500 photos")
        lib3.nextPart(); lib3.nextPart()
        check(lib3.photosPart == 2 && lib3.items.count == 234 && lib3.items.first?.id == "big1000" && !lib3.hasNextPart,
              "next part, twice: the last 234 photos")
        lib3.nextPart()
        check(lib3.photosPart == 2, "there's no part after the last")
        lib3.previousPart()
        check(lib3.photosPart == 1 && lib3.items.first?.id == "big500", "previous part goes back")
        lib3.select(499); lib3.handle(.char("3")); settle(lib3)
        check(lib3.toast?.contains("Next part") == true, "rating the last photo of a part points to the next part")
        lib3.openPhotos(bigScope, inParts: false)
        check(lib3.photosPart == nil && lib3.items.count == 1234, "or the whole set at once, if you choose")
        let small = Library()
        small.photosBackend = FakePhotos()
        small.photosLoader = { _, _ in (Array(big.prefix(40)), 40) }
        small.openPhotos(bigScope)
        check(small.photosPart == nil && small.items.count == 40, "a small set opens whole, with no parts")

        try? FileManager.default.removeItem(at: storeURL)
        print(failures == 0 ? "PHOTOS ALL PASSED" : "PHOTOS \(failures) FAILED")
        return failures == 0
    }
}
