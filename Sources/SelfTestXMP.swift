import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Checks XMP ratings with made-up files: a RAW with no sidecar, a RAW with a
/// Lightroom sidecar, a JPEG and a HEIC. Run with `--selftest <empty folder>`.
@MainActor
enum XMPSelfTest {
    static let lightroomSidecar = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000 1.000000, 0000/00/00-00:00:00        ">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
        xmlns:dc="http://purl.org/dc/elements/1.1/"
        xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/"
        xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
       xmp:ModifyDate="2026-11-20T10:12:04-08:00"
       xmp:CreatorTool="Adobe Photoshop Lightroom Classic 14.0 (Macintosh)"
       xmp:Rating="2"
       xmp:Label="Blue"
       tiff:Make="OLYMPUS CORPORATION"
       crs:Version="17.0"
       crs:ProcessVersion="15.4"
       crs:WhiteBalance="As Shot"
       crs:Exposure2012="+0.65"
       crs:Contrast2012="+12"
       crs:Highlights2012="-48"
       crs:Shadows2012="+31"
       crs:Clarity2012="+8"
       crs:Vibrance="+15"
       crs:HasSettings="True"
       crs:CropTop="0.04"
       crs:CropLeft="0.02"
       crs:HasCrop="True">
       <dc:subject>
        <rdf:Bag>
         <rdf:li>Alaska</rdf:li>
         <rdf:li>waterfall</rdf:li>
        </rdf:Bag>
       </dc:subject>
       <xmpMM:History>
        <rdf:Seq>
         <rdf:li
          stEvt:action="saved"
          stEvt:softwareAgent="Adobe Photoshop Lightroom Classic 14.0 (Macintosh)"
          stEvt:changed="/metadata"/>
        </rdf:Seq>
       </xmpMM:History>
       <crs:ToneCurvePV2012>
        <rdf:Seq>
         <rdf:li>0, 0</rdf:li>
         <rdf:li>64, 58</rdf:li>
         <rdf:li>255, 255</rdf:li>
        </rdf:Seq>
       </crs:ToneCurvePV2012>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>

    """

    static func run(in root: URL) -> Bool {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("xmp")
        try? fm.removeItem(at: dir)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

        // d1: RAW alone. e1: RAW + Lightroom sidecar. f1: JPEG. g1: HEIC.
        // x1, x2: RAWs rated by another app (stars only).
        try! Data("raw".utf8).write(to: url("d1.dng"))
        try! Data("raw".utf8).write(to: url("e1.dng"))
        try! lightroomSidecar.write(to: url("e1.xmp"), atomically: true, encoding: .utf8)
        // e2: RAW that darktable has already imported (it has darktable's own photo.dng.xmp).
        try! Data("raw".utf8).write(to: url("e2.dng"))
        try! XMPRating.newSidecarTemplate
            .replacingOccurrences(of: "xmlns:picull=\"http://ns.picull.app/1.0/\">", with: "xmlns:darktable=\"http://darktable.sf.net/\"\n   xmp:Rating=\"1\"\n   darktable:history_end=\"17\">")
            .write(to: url("e2.dng.xmp"), atomically: true, encoding: .utf8)
        makeImage(url("f1.jpg"), type: .jpeg)
        makeImage(url("g1.heic"), type: .heic)
        try! Data("raw".utf8).write(to: url("x1.dng"))
        try! Data("raw".utf8).write(to: url("x2.dng"))
        try! XMPRating.newSidecarTemplate.replacingOccurrences(of: "\n  </rdf:Description>", with: "\n   <xmp:Rating>-1</xmp:Rating>\n  </rdf:Description>")
            .write(to: url("x1.xmp"), atomically: true, encoding: .utf8)
        try! lightroomSidecar.replacingOccurrences(of: "xmp:Rating=\"2\"", with: "xmp:Rating=\"1\"")
            .replacingOccurrences(of: "xmlns:xmp=", with: "xmlns:xap=").replacingOccurrences(of: "xmp:", with: "xap:")
            .write(to: url("x2.xmp"), atomically: true, encoding: .utf8)
        let jpegPixels = pixels(url("f1.jpg")), heicPixels = pixels(url("g1.heic"))

        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "  ok    " : "  FAIL  ", what)
            if !ok { failures += 1 }
        }

        print("XMP")
        let lib = Library()
        lib.trasher = { _ in nil }
        lib.open(dir, loadDatesInBackground: false)
        func at(_ id: String) -> Int { lib.items.firstIndex { $0.id == id }! }
        func rate(_ id: String, _ key: Character) { lib.select(at(id)); lib.handle(.char(key)) }

        check(lib.items.map(\.id) == ["d1", "e1", "e2", "f1", "g1", "x1", "x2"], "seven photos found")
        check(lib.items[at("e2")].files.contains(url("e2.dng.xmp")), "darktable's photo.dng.xmp is grouped with its photo")
        check(lib.items[at("e2")].rating == nil, "darktable's default 1 star doesn't count as a piCull rating")
        check(lib.items[at("e1")].rating == .heavyEdit, "Lightroom's 2 stars reads in as 2 Heavy edit")
        check(lib.items[at("x1")].rating == .delete, "a -1 (rejected) rating reads in as 1 Delete")
        check(lib.items[at("x2")].rating == .heavyEdit, "1 star in an old-style (xap:) sidecar reads in as 2 Heavy edit")

        // RAW with no sidecar
        rate("d1", "4")
        let d1 = XMPRating.readSidecar(url("d1.xmp"))
        check(d1.stars == 5 && d1.level == .great, "RAW alone: rating 4 creates d1.xmp with 5 stars and Level 4")
        check(lib.items[at("d1")].files.contains(url("d1.xmp")), "the new sidecar travels with its photo")
        lib.undo()
        let d1u = XMPRating.readSidecar(url("d1.xmp"))
        check(d1u.stars == 0 && !d1u.hasLevel && lib.items[at("d1")].rating == nil, "undo sets the sidecar back to unrated")

        // RAW with a Lightroom sidecar
        rate("e1", "1")
        let e1Text = try! String(contentsOf: url("e1.xmp"), encoding: .utf8)
        let e1 = XMPRating.readSidecar(url("e1.xmp"))
        check(e1.stars == -1 && e1.level == .delete, "Lightroom sidecar: rating 1 writes -1 (rejected) and Level 1")
        // Byte for byte: only the rating changed, and piCull's two lines were added at the end of the tag.
        let expected = lightroomSidecar
            .replacingOccurrences(of: "xmp:Rating=\"2\"", with: "xmp:Rating=\"-1\"")
            .replacingOccurrences(of: "crs:HasCrop=\"True\">", with: "crs:HasCrop=\"True\"\n    xmlns:picull=\"http://ns.picull.app/1.0/\"\n   picull:Level=\"1\">")
        check(e1Text == expected, "the rest of the Lightroom sidecar is byte for byte unchanged (develop settings, keywords, label)")
        check(!fm.fileExists(atPath: url("e1.dng.xmp").path) && !fm.fileExists(atPath: url("e1.XMP.tmp").path), "no stray files left behind")
        rate("e1", "3")
        let e1b = XMPRating.readSidecar(url("e1.xmp"))
        check(e1b.stars == 4 && e1b.level == .lightEdit, "re-rating edits the same sidecar in place")

        // RAW already in darktable
        rate("e2", "1")
        let e2dt = XMPRating.readSidecar(url("e2.dng.xmp")), e2 = XMPRating.readSidecar(url("e2.xmp"))
        let e2Text = try! String(contentsOf: url("e2.dng.xmp"), encoding: .utf8)
        check(e2dt.stars == -1 && e2dt.level == .delete && e2Text.contains("darktable:history_end=\"17\""),
              "darktable's sidecar is updated in place (rejected), its own fields kept")
        check(e2.stars == -1 && e2.level == .delete, "the standard photo.xmp is written too")

        // JPEG
        rate("f1", "3")
        let f1 = XMPRating.readEmbedded(url("f1.jpg"))
        check(f1.stars == 4 && f1.level == .lightEdit, "JPEG: rating 3 is saved inside the file as 4 stars and Level 3")
        check(pixels(url("f1.jpg")) == jpegPixels, "JPEG image data is untouched")
        check(FinderTags.rating(of: url("f1.jpg")) == .lightEdit, "JPEG keeps its Finder tag after the rewrite")
        check(!fm.fileExists(atPath: url("f1.xmp").path), "JPEG gets no sidecar")
        rate("f1", "0")
        let f1c = XMPRating.readEmbedded(url("f1.jpg"))
        check(f1c.stars == 0 && !f1c.hasLevel, "clearing a JPEG sets 0 stars and removes Level")

        // HEIC
        rate("g1", "2")
        let g1 = XMPRating.readEmbedded(url("g1.heic"))
        check(g1.stars == 3 && g1.level == .heavyEdit, "HEIC: rating 2 is saved inside the file as 3 stars and Level 2")
        check(pixels(url("g1.heic")) == heicPixels, "HEIC image data is untouched")

        // Reading back with no Finder tags at all
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FinderTags.setRating(nil, on: f)
        }
        let again = Library.scan(dir)
        func r(_ id: String) -> Rating? { again.first { $0.id == id }?.rating }
        check(r("e1") == .lightEdit && r("g1") == .heavyEdit && r("f1") == nil && r("d1") == nil && r("e2") == .delete,
              "reopening the folder reads every rating back from XMP")

        // Finish moves the sidecar with its RAW
        rate("d1", "4")
        lib.performFinish(trashOnes: false, move: [.great])
        let edit = dir.appendingPathComponent(Library.editFolderName)
        check(fm.fileExists(atPath: edit.appendingPathComponent("d1.dng").path)
              && fm.fileExists(atPath: edit.appendingPathComponent("d1.xmp").path), "Finish moves the sidecar along with the RAW")

        // Option: create darktable sidecars for photos darktable hasn't seen yet.
        let dtDir = root.appendingPathComponent("xmp-darktable")
        try? fm.removeItem(at: dtDir)
        try! fm.createDirectory(at: dtDir, withIntermediateDirectories: true)
        try! Data("raw".utf8).write(to: dtDir.appendingPathComponent("k1.dng"))
        makeImage(dtDir.appendingPathComponent("k2.jpg"), type: .jpeg)
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "createDarktableSidecars")
        let lib2 = Library()
        lib2.open(dtDir, loadDatesInBackground: false)
        lib2.select(0); lib2.handle(.char("2"))
        check(!fm.fileExists(atPath: dtDir.appendingPathComponent("k1.dng.xmp").path), "option off: no darktable sidecar is created")
        defaults.set(true, forKey: "createDarktableSidecars")
        lib2.select(0); lib2.handle(.char("4"))
        lib2.select(1); lib2.handle(.char("1"))
        let k1 = XMPRating.readSidecar(dtDir.appendingPathComponent("k1.dng.xmp"))
        let k2 = XMPRating.readSidecar(dtDir.appendingPathComponent("k2.jpg.xmp"))
        check(k1.stars == 5 && k1.level == .great, "option on: k1.dng.xmp is created with 5 stars")
        check(k2.stars == -1 && k2.level == .delete, "option on: JPEGs get one too (k2.jpg.xmp, rejected)")
        check(lib2.items[0].files.contains(dtDir.appendingPathComponent("k1.dng.xmp")), "the darktable sidecar travels with its photo")
        if let saved { defaults.set(saved, forKey: "createDarktableSidecars") } else { defaults.removeObject(forKey: "createDarktableSidecars") }

        print(failures == 0 ? "XMP ALL PASSED" : "XMP \(failures) FAILED")
        return failures == 0
    }

    private static func makeImage(_ url: URL, type: UTType) {
        let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<8 {
            ctx.setFillColor(red: CGFloat(i) / 8, green: 0.5, blue: 1 - CGFloat(i) / 8, alpha: 1)
            ctx.fill(CGRect(x: i * 40, y: 0, width: 40, height: 240))
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        let props = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:01 10:00:00"]] as CFDictionary
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props)
        CGImageDestinationFinalize(dest)
    }

    /// The decoded pixels, to prove a metadata write didn't re-encode the image.
    private static func pixels(_ url: URL) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let data = img.dataProvider?.data else { return nil }
        return data as Data
    }
}
