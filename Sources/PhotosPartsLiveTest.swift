import AppKit
import Photos

/// `--photosparts <log file> <snapshot folder>`: a read-only check on the real
/// Photos library. Counts everything, times loading all vs one part, opens the
/// whole library in parts, and saves pictures of the window and the picker.
/// Changes nothing in Photos.
@MainActor
enum PhotosPartsLiveTest {
    static func run(log path: String, shots: String) async {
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
        func snapshot(_ name: String) {
            let window = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }
            guard let view = (name == "picker" ? window?.attachedSheet : window)?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { note("  (no \(name) window to capture)"); return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shots + "/\(name).png"))
        }

        let access = await PhotosLink.requestAccess()
        guard access == .allowed || access == .limited else { note("No access.\nDONE"); return }
        guard let lib = Library.current else { note("No window.\nDONE"); return }

        let everything = PhotosLink.Scope.dates(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(86400))
        let store = PhotosRatingStore()
        var t = Date()
        let all = PhotosLink.items(for: everything, store: store)
        let allTime = Date().timeIntervalSince(t)
        t = Date()
        let part = PhotosLink.items(for: everything, range: PhotosLink.partRange(0, total: all.total), store: store)
        let partTime = Date().timeIntervalSince(t)
        note(String(format: "  info  library has %d photos; loading all took %.2f s, one part %.2f s", all.total, allTime, partTime))

        lib.openPhotos(everything)
        let total = all.total
        if total > PhotosLink.partSize {
            check(lib.photosPart == 0 && lib.items.count == PhotosLink.partSize, "the whole library opens in parts of 500")
            check(lib.items.map(\.id) == Array(all.items.prefix(PhotosLink.partSize)).map(\.id), "part 1 is the oldest 500 photos")
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            snapshot("parts")
            lib.nextPart()
            check(lib.photosPart == 1 && lib.items.first?.id == all.items[PhotosLink.partSize].id, "next part starts at photo 501")
            if let s = PhotosLink.suggestedEnd(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(86400)) {
                check(s.count > 0 && s.count <= PhotosLink.partSize, "suggested date range holds \(s.count) photos (500 or fewer)")
            }
        } else {
            check(lib.photosPart == nil && lib.items.count == total, "a library of \(total) opens whole, no parts needed")
        }

        PhotosPickerSheet.startByDate = true
        PhotosPickerSheet.startFrom = Date(timeIntervalSince1970: 0)
        lib.showPhotosPicker = true
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        snapshot("picker")
        lib.showPhotosPicker = false
        PhotosPickerSheet.startByDate = false
        PhotosPickerSheet.startFrom = nil

        note(failures == 0 ? "PARTS LIVE ALL PASSED" : "PARTS LIVE \(failures) FAILED")
        note("DONE")
    }
}
