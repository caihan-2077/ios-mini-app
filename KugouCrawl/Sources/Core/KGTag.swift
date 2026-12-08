import Foundation

/// 标签写入（替代脚本里的 mutagen）：ID3v2.4（MP3）与 Vorbis comment + PICTURE（FLAC）。
/// 写失败时调用方退化为落同名 .lrc，和脚本行为一致。
enum KGTag {

    struct Payload {
        var title: String = ""
        var artist: String = ""
        var album: String = ""
        var lyric: String?
        var cover: Data?
    }

    /// 就地写标签；返回是否成功
    @discardableResult
    static func write(to path: String, payload: Payload) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]) else {
            return false
        }
        let lower = path.lowercased()
        var out: Data?
        if lower.hasSuffix(".flac") {
            out = writeFLAC(data: data, payload: payload)
        } else if lower.hasSuffix(".mp3") {
            out = writeID3(data: data, payload: payload)
        }
        guard let final = out else { return false }
        return (try? final.write(to: URL(fileURLWithPath: path), options: [.atomic])) != nil
    }

    /// 写不了标签时，歌词落到同名 .lrc
    static func writeSidecarLRC(for path: String, lyric: String) {
        let lrc = (path as NSString).deletingPathExtension + ".lrc"
        try? lyric.write(toFile: lrc, atomically: true, encoding: .utf8)
    }

    // MARK: - ID3v2.4

    private static func writeID3(data: Data, payload: Payload) -> Data? {
        // 剥掉已有的 ID3v2 头（可能带 footer）
        var body = data
        if body.count > 10, body.starts(with: Data([0x49, 0x44, 0x33])) {   // "ID3"
            let bytes = [UInt8](body.prefix(10))
            let size = synchsafeToInt(bytes[6], bytes[7], bytes[8], bytes[9])
            var total = 10 + size
            if bytes[5] & 0x10 != 0 { total += 10 }
            if total <= body.count {
                body = Data(body.dropFirst(total))
            }
        }

        var frames = Data()
        if !payload.title.isEmpty {
            frames.append(textFrame("TIT2", payload.title))
        }
        if !payload.artist.isEmpty {
            frames.append(textFrame("TPE1", payload.artist))
        }
        if !payload.album.isEmpty {
            frames.append(textFrame("TALB", payload.album))
        }
        if let cover = payload.cover, !cover.isEmpty {
            frames.append(apicFrame(cover))
        }
        if let lyric = payload.lyric, !lyric.isEmpty {
            frames.append(usltFrame(lyric))
        }

        var out = Data()
        out.append(contentsOf: [0x49, 0x44, 0x33])      // "ID3"
        out.append(contentsOf: [0x04, 0x00])            // v2.4.0
        out.append(contentsOf: [0x00])                  // flags
        out.append(intToSynchsafe(frames.count))
        out.append(frames)
        out.append(body)
        return out
    }

    private static func textFrame(_ id: String, _ text: String) -> Data {
        var body = Data([0x03])                         // UTF-8
        body.append(Data(text.utf8))
        return frame(id, body)
    }

    private static func apicFrame(_ image: Data) -> Data {
        var body = Data([0x03])                         // UTF-8
        body.append(Data("image/jpeg".utf8))
        body.append(0x00)
        body.append(0x03)                               // front cover
        body.append(0x00)                               // 空描述
        body.append(image)
        return frame("APIC", body)
    }

    private static func usltFrame(_ lyric: String) -> Data {
        var body = Data([0x03])                         // UTF-8
        body.append(Data("chi".utf8))
        body.append(0x00)                               // 空描述
        body.append(Data(lyric.utf8))
        return frame("USLT", body)
    }

    private static func frame(_ id: String, _ body: Data) -> Data {
        var out = Data(Data(id.utf8).prefix(4))
        out.append(intToSynchsafe(body.count))
        out.append(contentsOf: [0x00, 0x00])            // flags
        out.append(body)
        return out
    }

    private static func intToSynchsafe(_ value: Int) -> Data {
        let v = max(value, 0)
        return Data([
            UInt8((v >> 21) & 0x7f),
            UInt8((v >> 14) & 0x7f),
            UInt8((v >> 7) & 0x7f),
            UInt8(v & 0x7f),
        ])
    }

    private static func synchsafeToInt(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7f) << 21) | (Int(b1 & 0x7f) << 14) | (Int(b2 & 0x7f) << 7) | Int(b3 & 0x7f)
    }

    // MARK: - FLAC

    private struct Block {
        var type: UInt8
        var data: Data
    }

    private static func writeFLAC(data: Data, payload: Payload) -> Data? {
        guard data.count > 8,
              data.starts(with: Data([0x66, 0x4c, 0x61, 0x43])) else {   // "fLaC"
            return nil
        }
        let bytes = [UInt8](data)
        var index = 4
        var blocks: [Block] = []

        while index + 4 <= bytes.count {
            let header = bytes[index]
            let isLast = (header & 0x80) != 0
            let type = header & 0x7f
            let length = (Int(bytes[index + 1]) << 16) | (Int(bytes[index + 2]) << 8) | Int(bytes[index + 3])
            index += 4
            guard index + length <= bytes.count else { return nil }
            let content = data.subdata(in: index..<(index + length))
            index += length
            // 丢掉旧的注释块（4）与图片块（6），其余保留
            if type != 4 && type != 6 {
                blocks.append(Block(type: type, data: content))
            }
            if isLast { break }
        }
        guard !blocks.isEmpty else { return nil }

        var newBlocks = blocks
        newBlocks.append(Block(type: 4, data: vorbisComment(payload)))
        if let cover = payload.cover, !cover.isEmpty {
            newBlocks.append(Block(type: 6, data: pictureBlock(cover)))
        }

        var out = Data([0x66, 0x4c, 0x61, 0x43])
        for (i, block) in newBlocks.enumerated() {
            let last: UInt8 = i == newBlocks.count - 1 ? 0x80 : 0x00
            out.append(last | (block.type & 0x7f))
            let len = block.data.count
            out.append(contentsOf: [
                UInt8((len >> 16) & 0xff),
                UInt8((len >> 8) & 0xff),
                UInt8(len & 0xff),
            ])
            out.append(block.data)
        }
        if index < data.count {
            out.append(data.subdata(in: index..<data.count))
        }
        return out
    }

    private static func vorbisComment(_ payload: Payload) -> Data {
        var entries: [(String, String)] = []
        if !payload.title.isEmpty { entries.append(("TITLE", payload.title)) }
        if !payload.artist.isEmpty { entries.append(("ARTIST", payload.artist)) }
        if !payload.album.isEmpty { entries.append(("ALBUM", payload.album)) }
        if let lyric = payload.lyric, !lyric.isEmpty { entries.append(("LYRICS", lyric)) }

        let vendor = "kugou-crawl-ios"
        var out = Data()
        out.append(uint32LE(vendor.utf8.count))
        out.append(Data(vendor.utf8))
        out.append(uint32LE(entries.count))
        for (k, v) in entries {
            let item = Data("\(k)=\(v)".utf8)
            out.append(uint32LE(item.count))
            out.append(item)
        }
        return out
    }

    private static func pictureBlock(_ image: Data) -> Data {
        let size = jpegSize(image) ?? (width: 0, height: 0)
        var out = Data()
        out.append(uint32BE(3))                                   // front cover
        let mime = Data("image/jpeg".utf8)
        out.append(uint32BE(mime.count))
        out.append(mime)
        out.append(uint32BE(0))                                   // 空描述
        out.append(uint32BE(size.width))
        out.append(uint32BE(size.height))
        out.append(uint32BE(24))                                  // 色深
        out.append(uint32BE(0))                                   // 索引色数
        out.append(uint32BE(image.count))
        out.append(image)
        return out
    }

    private static func uint32LE(_ v: Int) -> Data {
        Data([
            UInt8(v & 0xff), UInt8((v >> 8) & 0xff),
            UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff),
        ])
    }

    private static func uint32BE(_ v: Int) -> Data {
        Data([
            UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff),
            UInt8((v >> 8) & 0xff), UInt8(v & 0xff),
        ])
    }

    /// 从 JPEG 的 SOF 段取宽高，失败返回 nil
    static func jpegSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return nil }
        var i = 2
        while i + 9 < bytes.count {
            guard bytes[i] == 0xff else { i += 1; continue }
            let marker = bytes[i + 1]
            if marker == 0xd8 || marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7) {
                i += 2
                continue
            }
            let length = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
            if length < 2 { return nil }
            let isSOF = (marker >= 0xc0 && marker <= 0xc3)
                || (marker >= 0xc5 && marker <= 0xc7)
                || (marker >= 0xc9 && marker <= 0xcb)
                || (marker >= 0xcd && marker <= 0xcf)
            if isSOF {
                let h = (Int(bytes[i + 5]) << 8) | Int(bytes[i + 6])
                let w = (Int(bytes[i + 7]) << 8) | Int(bytes[i + 8])
                return (width: w, height: h)
            }
            i += 2 + length
        }
        return nil
    }
}
