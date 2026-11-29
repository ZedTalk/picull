import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Saves ratings as standard XMP so Lightroom, Bridge, Capture One and darktable see them.
///
/// - RAW files get a sidecar beside them (photo.ORF -> photo.xmp). An existing sidecar is
///   edited in place: only xmp:Rating and picull:Level change, byte for byte everything
///   else (Lightroom's develop settings, keywords, labels) is left as it was.
/// - JPEG and HEIC files get the rating written into their own embedded XMP, without
///   re-encoding the image.
/// - picull:Level keeps the exact 4-level rating so a round trip loses nothing.
enum XMPRating {
    static let picullNS = "http://ns.picull.app/1.0/"
    static let xmpNS = "http://ns.adobe.com/xap/1.0/"
    static let rdfNS = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    enum XMPError: LocalizedError {
        case unreadable(String), unsupported(String), notWritten(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let s), .unsupported(let s), .notWritten(let s): return s
            }
        }
    }

    // MARK: Mapping

    /// Reject -1, heavy edit 3 stars, light edit 4, great 5, unrated 0.
    static func stars(_ r: Rating?) -> Int {
        switch r {
        case nil: return 0
        case .delete?: return -1
        case .heavyEdit?: return 3
        case .lightEdit?: return 4
        case .great?: return 5
        }
    }

    static func rating(fromStars v: Int) -> Rating? {
        switch v {
        case 5...: return .great
        case 4: return .lightEdit
        case 1...3: return .heavyEdit
        case ..<0: return .delete
        default: return nil
        }
    }

    // MARK: Which files get what

    enum Kind { case sidecar, embedded, none }

    static func kind(of url: URL) -> Kind {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return .none }
        if t.conforms(to: .rawImage) { return .sidecar }
        if t.conforms(to: .jpeg) || t.conforms(to: .heic) || t.conforms(to: .heif) { return .embedded }
        return .none
    }

    /// photo.xmp, the sidecar Lightroom, Bridge and Capture One use.
    static func isStandardSidecar(_ url: URL, of id: String) -> Bool {
        url.lastPathComponent.lowercased() == id + ".xmp"
    }

    /// photo.ORF.xmp, darktable's own sidecar.
    static func isDarktableSidecar(_ url: URL) -> Bool {
        let name = url.deletingPathExtension()
        return url.pathExtension.lowercased() == "xmp" && kind(of: name) != .none
    }

    static func defaultSidecar(for raw: URL) -> URL {
        raw.deletingPathExtension().appendingPathExtension("xmp")
    }

    // MARK: Reading

    struct Found {
        /// picull:Level, when present.
        var level: Rating?
        var hasLevel = false
        /// xmp:Rating, when present.
        var stars: Int?

        /// piCull's own field wins; otherwise map the stars.
        var rating: Rating? { hasLevel ? level : stars.flatMap(XMPRating.rating(fromStars:)) }
        var isEmpty: Bool { !hasLevel && stars == nil }
    }

    static func read(_ meta: CGImageMetadata) -> Found {
        var found = Found()
        // Match on namespace, not prefix: old files call the xmp namespace "xap".
        CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { _, tag in
            let ns = CGImageMetadataTagCopyNamespace(tag) as String?
            let name = CGImageMetadataTagCopyName(tag) as String?
            let value = CGImageMetadataTagCopyValue(tag) as? String
            if ns == xmpNS, name == "Rating", let v = value.flatMap({ Double($0) }) {
                found.stars = Int(v.rounded())
            } else if ns == picullNS, name == "Level", let v = value.flatMap({ Int($0) }) {
                found.level = Rating(rawValue: v)
                found.hasLevel = true
            }
            return true
        }
        return found
    }

    static func readSidecar(_ url: URL) -> Found {
        guard let data = try? Data(contentsOf: url),
              let meta = CGImageMetadataCreateFromXMPData(data as CFData) else { return Found() }
        return read(meta)
    }

    static func readEmbedded(_ url: URL) -> Found {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return Found() }
        return read(meta)
    }

    // MARK: Writing a sidecar

    static let newSidecarTemplate = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="piCull">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:picull="http://ns.picull.app/1.0/">
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>

    """

    /// Writes the rating into the sidecar at `url`. Returns true if it created a new file.
    /// Nothing is written for "unrated" when there is no sidecar yet.
    @discardableResult
    static func writeSidecar(_ r: Rating?, at url: URL) throws -> Bool {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: url.path)
        guard exists || r != nil else { return false }

        let original: String
        if exists {
            let data = try Data(contentsOf: url)
            guard let s = String(data: data, encoding: .utf8),
                  CGImageMetadataCreateFromXMPData(data as CFData) != nil
            else { throw XMPError.unreadable("\(url.lastPathComponent) isn't a readable XMP file, so it was left alone.") }
            original = s
        } else {
            original = newSidecarTemplate
        }

        let text = try edit(original, r, name: url.lastPathComponent, checkOthers: exists)
        // Atomic: written to a temporary file, then swapped in, so a crash can't leave half a file.
        try Data(text.utf8).write(to: url, options: .atomic)
        return !exists
    }

    /// Sets xmp:Rating and picull:Level in an XMP packet and changes nothing else.
    /// Throws, without changing anything, if the result doesn't check out.
    static func edit(_ original: String, _ r: Rating?, name: String, checkOthers: Bool) throws -> String {
        var text = original
        let xmpPrefix = prefix(for: xmpNS, in: text) ?? "xmp"
        text = try setProperty(text, prefix: xmpPrefix, name: "Rating", namespace: xmpNS, value: String(stars(r)))
        if let r {
            text = try setProperty(text, prefix: "picull", name: "Level", namespace: picullNS, value: String(r.rawValue))
        } else {
            text = removeProperty(text, prefix: "picull", name: "Level")
        }

        // Check the edit before it touches the disk: it must parse, read back as intended,
        // and leave every other value exactly as it was.
        guard let newData = text.data(using: .utf8),
              let newMeta = CGImageMetadataCreateFromXMPData(newData as CFData)
        else { throw XMPError.notWritten("Couldn't update \(name) safely, so it was left alone.") }
        let back = read(newMeta)
        guard back.stars == stars(r), back.hasLevel == (r != nil), back.level == r
        else { throw XMPError.notWritten("Couldn't update \(name) safely, so it was left alone.") }
        if checkOthers {
            guard let oldMeta = CGImageMetadataCreateFromXMPData(Data(original.utf8) as CFData)
            else { throw XMPError.unreadable("\(name) has XMP piCull can't read, so it was left alone.") }
            let before = leafValues(oldMeta)
            let after = leafValues(newMeta)
            for (path, value) in before where !isOurs(path) && after[path] != value {
                throw XMPError.notWritten("Couldn't update \(name) without changing other settings, so it was left alone.")
            }
        }
        return text
    }

    /// The prefix a file uses for a namespace, e.g. "xmp" or the older "xap".
    static func prefix(for namespace: String, in text: String) -> String? {
        let pattern = #"xmlns:([A-Za-z_][\w.-]*)\s*=\s*["']"# + NSRegularExpression.escapedPattern(for: namespace) + #"["']"#
        guard let m = firstMatch(pattern, in: text), let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func setProperty(_ text: String, prefix: String, name: String, namespace: String, value: String) throws -> String {
        let q = NSRegularExpression.escapedPattern(for: "\(prefix):\(name)")
        let ns = text as NSString

        // Attribute form, as Lightroom writes it: xmp:Rating="3"
        if let m = firstMatch(#"(\s)"# + q + #"\s*=\s*(["'])[^"']*\2"#, in: text) {
            let quote = ns.substring(with: m.range(at: 2))
            return ns.replacingCharacters(in: m.range, with: "\(ns.substring(with: m.range(at: 1)))\(prefix):\(name)=\(quote)\(value)\(quote)")
        }
        // Element form: <xmp:Rating>3</xmp:Rating>
        if let m = firstMatch("<" + q + #"(\s[^>]*)?>[^<]*</"# + q + ">", in: text) {
            return ns.replacingCharacters(in: m.range, with: "<\(prefix):\(name)>\(value)</\(prefix):\(name)>")
        }
        // Not there yet: add it to the first rdf:Description, declaring the namespace if needed.
        let rdf = self.prefix(for: rdfNS, in: text) ?? "rdf"
        guard let m = firstMatch("<" + NSRegularExpression.escapedPattern(for: rdf) + #":Description\b[^>]*>"#, in: text)
        else { throw XMPError.unsupported("No rdf:Description to add the rating to.") }
        let startTag = ns.substring(with: m.range)
        let inScope = ns.substring(to: m.range.location + m.range.length)
        var insert = ""
        if !inScope.contains("xmlns:\(prefix)=\"\(namespace)\"") && !inScope.contains("xmlns:\(prefix)='\(namespace)'") {
            insert += "\n    xmlns:\(prefix)=\"\(namespace)\""
        }
        insert += "\n   \(prefix):\(name)=\"\(value)\""
        // Add it at the end of the tag, so the existing lines stay exactly as they were.
        let ending = startTag.hasSuffix("/>") ? "/>" : ">"
        let newTag = String(startTag.dropLast(ending.count)) + insert + ending
        return ns.replacingCharacters(in: m.range, with: newTag)
    }

    static func removeProperty(_ text: String, prefix: String, name: String) -> String {
        let q = NSRegularExpression.escapedPattern(for: "\(prefix):\(name)")
        var t = text
        for pattern in [#"\s+"# + q + #"\s*=\s*(["'])[^"']*\1"#,
                        #"\n?[ \t]*<"# + q + #"(\s[^>]*)?>[^<]*</"# + q + ">"] {
            t = (try? NSRegularExpression(pattern: pattern))
                .map { $0.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "") } ?? t
        }
        return t
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func isOurs(_ path: String) -> Bool {
        path == "\(xmpNS)Rating" || path == "\(picullNS)Level"
    }

    /// Every simple value in the file, keyed by namespace + path, for the before/after check.
    private static func leafValues(_ meta: CGImageMetadata) -> [String: String] {
        var out: [String: String] = [:]
        func walk(_ tag: CGImageMetadataTag, _ path: String) {
            let value = CGImageMetadataTagCopyValue(tag)
            if let s = value as? String { out[path] = s; return }
            if let arr = value as? [CGImageMetadataTag] {
                for (i, t) in arr.enumerated() { walk(t, path + "[\(i)]") }
            } else if let dict = value as? [String: CGImageMetadataTag] {
                for (k, t) in dict { walk(t, path + "/" + k) }
            }
        }
        CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { _, tag in
            let ns = (CGImageMetadataTagCopyNamespace(tag) as String?) ?? ""
            let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
            walk(tag, ns + name)
            return true
        }
        return out
    }

    // MARK: Writing into a JPEG or HEIC

    static func writeEmbedded(_ r: Rating?, to url: URL) throws {
        // Skip the rewrite when the file already says the same thing.
        let current = readEmbedded(url)
        if current.hasLevel == (r != nil), current.level == r, (current.stars ?? 0) == stars(r) { return }

        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).picull-\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ext = url.pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" || UTType(filenameExtension: ext)?.conforms(to: .jpeg) == true {
            try Data(try jpegWithRating(r, Data(contentsOf: url), name: url.lastPathComponent)).write(to: tmp)
        } else {
            try imageIOCopy(r, from: url, to: tmp)
        }
        // Nothing else in the file may change: if anything would be lost, keep the original.
        try verifyNothingLost(from: url, to: tmp, r)
        // Swap the new file in only once it is complete. This keeps the original's
        // creation date and other file details.
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    private static let jpegXMPHeader = Array("http://ns.adobe.com/xap/1.0/\0".utf8)

    /// Edits the JPEG's XMP block in place. Every other byte (Exif, maker notes,
    /// thumbnails, the image itself) is copied unchanged.
    static func jpegWithRating(_ r: Rating?, _ data: Data, name: String) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { throw XMPError.unreadable("\(name) isn't a readable JPEG.") }

        // Walk the header segments up to the start of the image data.
        var pos = 2
        var xmp: (start: Int, end: Int)?
        var afterAppHeaders = 2
        var sawOther = false
        while pos + 4 <= b.count, b[pos] == 0xFF {
            let marker = b[pos + 1]
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(b[pos + 2]) << 8 | Int(b[pos + 3])
            let end = pos + 2 + length
            guard length >= 2, end <= b.count else { throw XMPError.unreadable("\(name) has a damaged header.") }
            if marker == 0xE1, length - 2 >= jpegXMPHeader.count,
               Array(b[(pos + 4)..<(pos + 4 + jpegXMPHeader.count)]) == jpegXMPHeader {
                xmp = (pos, end)
            }
            if !sawOther, marker == 0xE0 || marker == 0xE1 { afterAppHeaders = end } else { sawOther = true }
            pos = end
        }

        var packet: String
        var oldPacketBytes = 0
        if let xmp {
            let start = xmp.start + 4 + jpegXMPHeader.count
            oldPacketBytes = xmp.end - start
            guard let text = String(bytes: b[start..<xmp.end], encoding: .utf8)
            else { throw XMPError.unreadable("\(name) has XMP piCull can't read, so it was left alone.") }
            packet = try edit(text, r, name: name, checkOthers: true)
        } else {
            guard r != nil else { return data }
            packet = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
                + (try edit(newSidecarTemplate, r, name: name, checkOthers: false))
                + String(repeating: " ", count: 200) + "\n<?xpacket end=\"w\"?>"
        }
        var newBytes = Array(packet.utf8)

        // XMP packets keep spare spaces before <?xpacket end so they can grow in place.
        // Use them, so the block stays the same size.
        if xmp != nil, newBytes.count > oldPacketBytes,
           let endRange = packet.range(of: "<?xpacket end") {
            let before = packet[..<endRange.lowerBound]
            let spare = before.reversed().prefix { $0 == " " || $0 == "\n" }.filter { $0 == " " }.count
            let extra = newBytes.count - oldPacketBytes
            if spare > extra {
                var trimmed = String(before)
                var toRemove = extra
                while toRemove > 0, let idx = trimmed.lastIndex(of: " ") { trimmed.remove(at: idx); toRemove -= 1 }
                packet = trimmed + packet[endRange.lowerBound...]
                newBytes = Array(packet.utf8)
            }
        }

        let segmentLength = 2 + jpegXMPHeader.count + newBytes.count
        guard segmentLength <= 0xFFFF else { throw XMPError.notWritten("The XMP in \(name) is too large to update.") }
        var segment: [UInt8] = [0xFF, 0xE1, UInt8(segmentLength >> 8), UInt8(segmentLength & 0xFF)]
        segment += jpegXMPHeader + newBytes

        var out = Data(capacity: b.count + segment.count)
        if let xmp {
            out.append(contentsOf: b[0..<xmp.start]); out.append(contentsOf: segment); out.append(contentsOf: b[xmp.end...])
        } else {
            out.append(contentsOf: b[0..<afterAppHeaders]); out.append(contentsOf: segment); out.append(contentsOf: b[afterAppHeaders...])
        }
        return out
    }

    /// HEIC and others: let ImageIO rewrite the metadata without re-encoding the image.
    private static func imageIOCopy(_ r: Rating?, from url: URL, to tmp: URL) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src)
        else { throw XMPError.unreadable("Couldn't open \(url.lastPathComponent) to save its rating.") }
        let meta = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(meta, xmpNS as CFString, "xmp" as CFString, nil)
        CGImageMetadataRegisterNamespaceForPrefix(meta, picullNS as CFString, "picull" as CFString, nil)
        CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, String(stars(r)) as CFString)
        // With merging on, a null value removes the tag and everything else in the file is kept.
        CGImageMetadataSetValueWithPath(meta, nil, "picull:Level" as CFString,
                                        r.map { String($0.rawValue) as CFString } ?? kCFNull)
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil)
        else { throw XMPError.unsupported("Can't write ratings into \(url.pathExtension.uppercased()) files.") }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true]
        guard CGImageDestinationCopyImageSource(dest, src, options as CFDictionary, nil)
        else { throw XMPError.notWritten("Couldn't save the rating inside \(url.lastPathComponent).") }
    }

    private static let auxTypes: [CFString] = [
        kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
        kCGImageAuxiliaryDataTypePortraitEffectsMatte, kCGImageAuxiliaryDataTypeHDRGainMap,
        kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte,
    ]

    /// The rewritten file must have the same image, the same number of images,
    /// the same depth maps and HDR data, and the same metadata apart from the rating.
    private static func verifyNothingLost(from a: URL, to b: URL, _ r: Rating?) throws {
        let fail = XMPError.notWritten("Saving the rating inside \(a.lastPathComponent) would have lost other data, so the file was left alone.")
        guard let sa = CGImageSourceCreateWithURL(a as CFURL, nil), let sb = CGImageSourceCreateWithURL(b as CFURL, nil),
              CGImageSourceGetCount(sa) == CGImageSourceGetCount(sb) else { throw fail }
        for t in auxTypes {
            let had = CGImageSourceCopyAuxiliaryDataInfoAtIndex(sa, 0, t) != nil
            let has = CGImageSourceCopyAuxiliaryDataInfoAtIndex(sb, 0, t) != nil
            if had && !has { throw fail }
        }
        func flat(_ d: [String: Any], _ p: String = "") -> [String: String] {
            var out: [String: String] = [:]
            for (k, v) in d {
                if let sub = v as? [String: Any] { out.merge(flat(sub, p + k + "."), uniquingKeysWith: { x, _ in x }) }
                else { out[p + k] = "\(v)" }
            }
            return out
        }
        let pa = flat(CGImageSourceCopyPropertiesAtIndex(sa, 0, nil) as? [String: Any] ?? [:])
        let pb = flat(CGImageSourceCopyPropertiesAtIndex(sb, 0, nil) as? [String: Any] ?? [:])
        for (k, v) in pa where k != "{IPTC}.StarRating" && pb[k] != v { throw fail }
        let back = readEmbedded(b)
        guard back.stars == stars(r), back.hasLevel == (r != nil), back.level == r else { throw fail }
    }
}
