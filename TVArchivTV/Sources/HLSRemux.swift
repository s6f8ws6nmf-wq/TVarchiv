import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Prerábanie MP4 na HLS za behu. Pri jednom veľkom súbore MP4 sa cez AirPlay časom stráca zvuk, pri HLS nie.
// Obraz ani zvuk sa neprekódujú, len sa prebalia do 6-sekundových úsekov, ktoré prehrávač berie z 127.0.0.1.

// MARK: - Zdroj dát

protocol ByteSource: Sendable {
    /// Bajty from…to vrátane; total = veľkosť celého súboru.
    func fetch(from: Int64, to: Int64) async throws -> (data: Data, total: Int64?)
}

/// HTTP Range; výpadok siete sa skúsi znova (spolu 6×), prehrávač o ňom nevie.
final class HTTPByteSource: ByteSource, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let log: @Sendable (String) -> Void

    init(url: URL, headers: [String: String], log: @escaping @Sendable (String) -> Void) {
        self.url = url
        self.headers = headers
        self.log = log
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.urlCache = nil
        session = URLSession(configuration: c)
    }

    func cancel() { session.invalidateAndCancel() }

    func fetch(from: Int64, to: Int64) async throws -> (data: Data, total: Int64?) {
        var attempt = 0
        while true {
            do {
                var r = URLRequest(url: url)
                headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
                r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
                let (data, response) = try await session.data(for: r)
                guard let http = response as? HTTPURLResponse, http.statusCode == 206, !data.isEmpty else {
                    throw URLError(.badServerResponse)
                }
                let total = http.value(forHTTPHeaderField: "Content-Range")?
                    .split(separator: "/").last.flatMap { Int64($0) }
                return (data, total)
            } catch {
                try Task.checkCancellation()
                attempt += 1
                if attempt >= 6 { throw error }
                log("Sťahovanie prerušené, pokus \(attempt): \(error.localizedDescription)")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
            }
        }
    }
}

// MARK: - Čítanie a zápis boxov MP4

struct RemuxError: LocalizedError {
    let text: String
    init(_ t: String) { text = t }
    var errorDescription: String? { text }
}

private struct Box {
    let type: String
    let data: [UInt8]      // celý súbor boxov, z ktorého box pochádza
    let start: Int         // začiatok boxu
    let body: Int          // začiatok obsahu
    let end: Int

    var raw: [UInt8] { Array(data[start..<end]) }

    static func parse(_ d: [UInt8], _ from: Int, _ to: Int) -> [Box] {
        var out: [Box] = []
        var o = from
        while o + 8 <= to {
            var size = Int(u32(d, o)), head = 8
            if size == 1, o + 16 <= to { size = Int(truncatingIfNeeded: u64(d, o + 8)); head = 16 }
            if size == 0 { size = to - o }
            guard size >= head, size <= to - o else { break }
            out.append(Box(type: String(decoding: d[o + 4..<o + 8], as: UTF8.self), data: d, start: o, body: o + head, end: o + size))
            o += size
        }
        return out
    }

    var children: [Box] { Box.parse(data, body, end) }
    func child(_ t: String) -> Box? { children.first { $0.type == t } }
    func path(_ p: String...) -> Box? {
        var b: Box? = self
        for t in p { b = b?.child(t) }
        return b
    }
    var version: UInt8 { body < end ? data[body] : 0 }

    /// Položky tabuľky (po version/flags a počte) s kontrolou rozsahu.
    func table(entry: Int, at offset: Int = 4) throws -> (count: Int, first: Int) {
        guard body + offset + 4 <= end else { throw RemuxError("poškodený box \(type)") }
        let n = Int(u32(data, body + offset))
        guard body + offset + 4 + n * entry <= end else { throw RemuxError("poškodený box \(type)") }
        return (n, body + offset + 4)
    }
}

private func u32(_ d: [UInt8], _ o: Int) -> UInt32 {
    UInt32(d[o]) << 24 | UInt32(d[o + 1]) << 16 | UInt32(d[o + 2]) << 8 | UInt32(d[o + 3])
}
private func u64(_ d: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(d, o)) << 32 | UInt64(u32(d, o + 4)) }

private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
private func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(truncatingIfNeeded: v)) }
private func box(_ type: String, _ parts: [UInt8]...) -> [UInt8] {
    let n = parts.reduce(8) { $0 + $1.count }
    var out = be32(UInt32(n)) + Array(type.utf8)
    out.reserveCapacity(n)
    parts.forEach { out += $0 }
    return out
}

// MARK: - Stopa

private struct Track {
    let isVideo: Bool
    let id: UInt32
    let timescale: Int64
    var offsets: [Int64] = []
    var sizes: [Int] = []
    var dts: [Int64] = []       // aj koncový čas (count + 1)
    var cts: [Int64] = []       // prázdne = samé nuly
    var keys: [Int] = []
    /// Posun časovej osi (edit list, pri zvuku aj posun nastavený používateľom).
    var shift: Int64 = 0
    let initTrak: [UInt8]

    var count: Int { sizes.count }
    func pts(_ i: Int) -> Int64 { dts[i] + (cts.isEmpty ? 0 : cts[i]) + shift }
    func seconds(_ i: Int) -> Double { Double(pts(i)) / Double(timescale) }

    init(trak: Box, movieTimescale: Int64) throws {
        guard let tkhd = trak.child("tkhd"), let mdia = trak.child("mdia"), let mdhd = mdia.child("mdhd"),
              let hdlr = mdia.child("hdlr"), let minf = mdia.child("minf"), let dinf = minf.child("dinf"),
              let stbl = minf.child("stbl"), let stsd = stbl.child("stsd"), let stts = stbl.child("stts"),
              let stsc = stbl.child("stsc"), let stsz = stbl.child("stsz"),
              let media = minf.child("vmhd") ?? minf.child("smhd") else { throw RemuxError("neúplná stopa") }
        let d = trak.data
        isVideo = media.type == "vmhd"
        let long = tkhd.version == 1
        id = u32(d, tkhd.body + (long ? 20 : 12))
        timescale = Int64(u32(d, mdhd.body + (mdhd.version == 1 ? 20 : 12)))
        guard timescale > 0 else { throw RemuxError("nulová časová základňa") }

        let entries = Box.parse(d, stsd.body + 8, stsd.end)
        guard entries.count == 1, ["avc1", "hvc1", "mp4a"].contains(entries[0].type) else {
            throw RemuxError("nepodporovaný kodek \(entries.map(\.type))")
        }

        // veľkosti
        guard stsz.body + 12 <= stsz.end else { throw RemuxError("poškodený box stsz") }
        let fixed = Int(u32(d, stsz.body + 4)), n = Int(u32(d, stsz.body + 8))
        if fixed > 0 {
            guard n < 20_000_000 else { throw RemuxError("príliš veľa vzoriek") }
            sizes = Array(repeating: fixed, count: n)
        } else {
            let t = try stsz.table(entry: 4, at: 8)
            sizes = (0..<t.count).map { Int(u32(d, t.first + $0 * 4)) }
        }
        guard n > 0 else { throw RemuxError("súbor nemá index vzoriek") }

        // časy
        dts.reserveCapacity(n + 1)
        var time: Int64 = 0
        let tt = try stts.table(entry: 8)
        for e in 0..<tt.count {
            let c = Int(u32(d, tt.first + e * 8)), step = Int64(u32(d, tt.first + e * 8 + 4))
            for _ in 0..<min(c, n - dts.count) { dts.append(time); time += step }
        }
        guard dts.count == n else { throw RemuxError("neúplné časy") }
        dts.append(time)
        if let ctts = stbl.child("ctts") {
            let t = try ctts.table(entry: 8)
            cts.reserveCapacity(n)
            for e in 0..<t.count {
                let c = Int(u32(d, t.first + e * 8)), v = Int64(Int32(bitPattern: u32(d, t.first + e * 8 + 4)))
                for _ in 0..<min(c, n - cts.count) { cts.append(v) }
            }
            while cts.count < n { cts.append(0) }
        }
        if let stss = stbl.child("stss") {
            let t = try stss.table(entry: 4)
            keys = (0..<t.count).map { Int(u32(d, t.first + $0 * 4)) - 1 }.filter { $0 >= 0 && $0 < n }
        } else {
            keys = Array(0..<n)
        }

        // polohy v súbore
        var chunks: [Int64]
        if let co = stbl.child("co64") {
            let t = try co.table(entry: 8)
            chunks = (0..<t.count).map { Int64(bitPattern: u64(d, t.first + $0 * 8)) }
        } else if let co = stbl.child("stco") {
            let t = try co.table(entry: 4)
            chunks = (0..<t.count).map { Int64(u32(d, t.first + $0 * 4)) }
        } else { throw RemuxError("chýbajú polohy") }
        let sc = try stsc.table(entry: 12)
        offsets.reserveCapacity(n)
        for e in 0..<sc.count {
            let first = Int(u32(d, sc.first + e * 12)) - 1
            let next = e + 1 < sc.count ? Int(u32(d, sc.first + (e + 1) * 12)) - 1 : chunks.count
            let per = Int(u32(d, sc.first + e * 12 + 4))
            guard first >= 0, first <= next, next <= chunks.count else { throw RemuxError("poškodený box stsc") }
            for c in first..<next {
                var o = chunks[c]
                for _ in 0..<min(per, n - offsets.count) { offsets.append(o); o += Int64(sizes[offsets.count - 1]) }
            }
        }
        guard offsets.count == n else { throw RemuxError("neúplné polohy") }

        // edit list: prázdny úsek na začiatku a počiatočný čas médií
        if let elst = trak.path("edts", "elst") {
            let v1 = elst.version == 1, size = v1 ? 20 : 12
            let t = try elst.table(entry: size)
            for e in 0..<t.count {
                let o = t.first + e * size
                let dur = v1 ? Int64(bitPattern: u64(d, o)) : Int64(u32(d, o))
                let start = v1 ? Int64(bitPattern: u64(d, o + 8)) : Int64(Int32(bitPattern: u32(d, o + 4)))
                if start < 0 { shift += dur * timescale / movieTimescale } else { shift -= start; break }
            }
        }

        // hlavička stopy pre HLS: rovnaké parametre, prázdne tabuľky, nulové dĺžky
        func zeroed(_ b: Box, _ offset: Int, _ length: Int) -> [UInt8] {
            var r = b.raw
            let at = b.body - b.start + offset
            for i in at..<min(at + length, r.count) { r[i] = 0 }
            return r
        }
        let empty = [UInt8](repeating: 0, count: 8)
        initTrak = box("trak", zeroed(tkhd, long ? 28 : 20, long ? 8 : 4),
                       box("mdia", zeroed(mdhd, mdhd.version == 1 ? 24 : 16, mdhd.version == 1 ? 8 : 4), hdlr.raw,
                           box("minf", media.raw, dinf.raw,
                               box("stbl", stsd.raw, box("stts", empty), box("stsc", empty),
                                   box("stsz", empty + be32(0)), box("stco", empty)))))
    }
}

// MARK: - Prevodník

final class HLSRemuxer: @unchecked Sendable {
    private let source: ByteSource
    private let video: Track
    private let audio: Track?
    private let mvhd: [UInt8]
    /// Začiatky úsekov: index kľúčovej snímky a jej čas.
    private let starts: [(sample: Int, time: Double)]
    private let audioStarts: [Int]
    private let lead: Double
    let duration: Double
    var segmentCount: Int { starts.count }

    /// Prečíta index súboru. audioOffset: kladné = zvuk neskôr (sekundy).
    init(source: ByteSource, audioOffset: Double = 0) async throws {
        self.source = source
        let moov = try await HLSRemuxer.readMoov(source)
        guard let root = Box.parse(moov, 0, moov.count).first(where: { $0.type == "moov" }),
              let mv = root.child("mvhd") else { throw RemuxError("chýba index súboru") }
        let long = mv.version == 1
        let movieScale = max(1, Int64(u32(moov, mv.body + (long ? 20 : 12))))
        var m = mv.raw
        for i in 0..<(long ? 8 : 4) { m[mv.body - mv.start + (long ? 24 : 16) + i] = 0 }
        mvhd = m

        var v: Track?, a: Track?
        for t in root.children where t.type == "trak" {
            guard let minf = t.path("mdia", "minf") else { continue }
            if minf.child("vmhd") != nil, v == nil { v = try Track(trak: t, movieTimescale: movieScale) }
            if minf.child("smhd") != nil, a == nil { a = try Track(trak: t, movieTimescale: movieScale) }
        }
        guard let v, let firstKey = v.keys.first else { throw RemuxError("chýba obraz") }
        video = v
        if let scale = a?.timescale { a?.shift += Int64((audioOffset * Double(scale)).rounded()) }
        audio = a

        var s: [(sample: Int, time: Double)] = [(firstKey, v.seconds(firstKey))]
        for k in v.keys where v.seconds(k) - s[s.count - 1].time >= 5.9 { s.append((k, v.seconds(k))) }
        starts = s
        lead = max(0, -Double(v.shift) / Double(v.timescale))
        duration = (max(0, v.count - 32)..<v.count).map { Double(v.pts($0) + v.dts[$0 + 1] - v.dts[$0]) / Double(v.timescale) }.max() ?? 0

        // prvá zvuková vzorka každého úseku (podľa času); vzorky pred nulou sa vynechajú
        var idx: [Int] = []
        if let a {
            var i = 0
            while i < a.count, a.pts(i) < 0 { i += 1 }
            idx.append(i)
            for next in s.dropFirst() {
                while i < a.count, a.seconds(i) < next.time { i += 1 }
                idx.append(i)
            }
            idx.append(a.count)
        }
        audioStarts = idx
    }

    private static func readMoov(_ source: ByteSource) async throws -> [UInt8] {
        var (head, size) = try await source.fetch(from: 0, to: 65_535)
        guard let size else { throw RemuxError("neznáma veľkosť súboru") }
        var base: Int64 = 0, offset: Int64 = 0
        for _ in 0..<32 {
            guard offset + 16 <= size else { break }
            if offset + 16 > base + Int64(head.count) {
                base = offset
                head = try await source.fetch(from: offset, to: min(size, offset + 65_536) - 1).data
            }
            let h = [UInt8](head.dropFirst(Int(offset - base)).prefix(16))
            guard h.count == 16 else { break }
            var n = Int64(u32(h, 0))
            if n == 1 { n = Int64(bitPattern: u64(h, 8)) }
            if n == 0 { n = size - offset }
            guard n >= 8, n <= size - offset else { break }
            if h[4..<8].elementsEqual("moov".utf8) {
                guard n < 100_000_000 else { throw RemuxError("príliš veľký index") }
                return [UInt8](try await HLSRemuxer.read(source, offset, offset + n))
            }
            offset += n
        }
        throw RemuxError("index súboru sa nenašiel")
    }

    /// Prečíta from..<to po častiach najviac 2 MB.
    private static func read(_ source: ByteSource, _ from: Int64, _ to: Int64) async throws -> Data {
        var out = Data()
        var o = from
        while o < to {
            let d = try await source.fetch(from: o, to: min(to, o + 2_097_152) - 1).data
            out.append(d.prefix(Int(to - o)))
            o = from + Int64(out.count)
        }
        return out
    }

    // MARK: Výstup

    func playlist() -> String {
        let lengths = starts.indices.map { i in
            max(0.001, (i + 1 < starts.count ? starts[i + 1].time : max(duration, starts[i].time)) - starts[i].time)
        }
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int((lengths.max() ?? 6).rounded(.up)))\n"
        s += "#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        for (i, l) in lengths.enumerated() {
            s += String(format: "#EXTINF:%.5f,\n", locale: Locale(identifier: "en_US_POSIX"), l) + "\(i).m4s\n"
        }
        return s + "#EXT-X-ENDLIST\n"
    }

    func initSegment() -> Data {
        let tracks = [video] + (audio.map { [$0] } ?? [])
        let trex = tracks.flatMap { box("trex", be32(0), be32($0.id), be32(1), be32(0), be32(0), be32(0)) }
        return Data(box("ftyp", Array("iso6".utf8), be32(0), Array("iso6mp41dash".utf8))
            + box("moov", mvhd, tracks.flatMap(\.initTrak), box("mvex", trex)))
    }

    func segment(_ i: Int) async throws -> Data {
        guard starts.indices.contains(i) else { throw RemuxError("úsek neexistuje") }
        let vr = starts[i].sample..<(i + 1 < starts.count ? starts[i + 1].sample : video.count)
        let ar = audio == nil ? 0..<0 : audioStarts[i]..<audioStarts[i + 1]

        // súvislé bloky súboru, ktoré treba stiahnuť
        var ranges = vr.map { (video.offsets[$0], video.offsets[$0] + Int64(video.sizes[$0])) }
        if let audio { ranges += ar.map { (audio.offsets[$0], audio.offsets[$0] + Int64(audio.sizes[$0])) } }
        ranges.sort { $0.0 < $1.0 }
        var runs: [(Int64, Int64)] = []
        for r in ranges {
            if let last = runs.last, r.0 - last.1 < 524_288 { runs[runs.count - 1].1 = max(last.1, r.1) } else { runs.append(r) }
        }
        var blocks: [(start: Int64, data: Data)] = []
        for r in runs { blocks.append((r.0, try await HLSRemuxer.read(source, r.0, r.1))) }

        var payload = Data()
        func append(_ t: Track, _ range: Range<Int>) throws {
            for k in range {
                let o = t.offsets[k], n = t.sizes[k]
                guard let b = blocks.last(where: { $0.start <= o }), o - b.start + Int64(n) <= Int64(b.data.count) else {
                    throw RemuxError("chýbajú dáta")
                }
                let at = b.data.startIndex + Int(o - b.start)
                payload.append(b.data[at..<at + n])
            }
        }
        try append(video, vr)
        let audioAt = payload.count
        if let audio { try append(audio, ar) }

        func moof(_ size: Int) -> [UInt8] {
            var trafs = traf(video, vr, dataOffset: size + 8)
            if let audio, !ar.isEmpty { trafs += traf(audio, ar, dataOffset: size + 8 + audioAt) }
            return box("moof", box("mfhd", be32(0), be32(UInt32(i + 1))), trafs)
        }
        var out = Data(box("styp", Array("msdh".utf8), be32(0), Array("msdhmsix".utf8)))
        out.append(contentsOf: moof(moof(0).count))
        out.append(contentsOf: be32(UInt32(payload.count + 8)) + Array("mdat".utf8))
        out.append(payload)
        return out
    }

    private func traf(_ t: Track, _ r: Range<Int>, dataOffset: Int) -> [UInt8] {
        // celá os je posunutá o lead, aby časy dekódovania neboli záporné (obraz aj zvuk rovnako)
        let first = t.dts[r.lowerBound] + t.shift + Int64((lead * Double(t.timescale)).rounded())
        var e: [UInt8] = []
        e.reserveCapacity(r.count * 16)
        let keys = t.isVideo ? Set(keysIn(r)) : []
        for k in r {
            e += be32(UInt32(truncatingIfNeeded: t.dts[k + 1] - t.dts[k]))
            e += be32(UInt32(t.sizes[k]))
            e += be32(!t.isVideo || keys.contains(k) ? 0x0200_0000 : 0x0101_0000)
            let c = t.cts.isEmpty ? 0 : t.cts[k]
            e += be32(UInt32(bitPattern: Int32(truncatingIfNeeded: c)))
        }
        return box("traf", box("tfhd", be32(0x0002_0000), be32(t.id)),
                   box("tfdt", be32(0x0100_0000), be64(UInt64(max(0, first)))),
                   box("trun", be32(0x0100_0F01), be32(UInt32(r.count)), be32(UInt32(dataOffset)), e))
    }

    private func keysIn(_ r: Range<Int>) -> ArraySlice<Int> {
        var lo = 0, hi = video.keys.count
        while lo < hi { let m = (lo + hi) / 2; if video.keys[m] < r.lowerBound { lo = m + 1 } else { hi = m } }
        var end = lo
        while end < video.keys.count, video.keys[end] < r.upperBound { end += 1 }
        return video.keys[lo..<end]
    }
}

// MARK: - Malý HTTP server len pre toto zariadenie (127.0.0.1)

final class HLSServer: @unchecked Sendable {
    private let remuxer: HLSRemuxer
    private let token = UUID().uuidString
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var port: UInt16 = 0
    private var stopped = false
    private let log: @Sendable (String) -> Void

    var url: URL { URL(string: "http://127.0.0.1:\(port)/\(token)/index.m3u8")! }

    init(remuxer: HLSRemuxer, log: @escaping @Sendable (String) -> Void) throws {
        self.remuxer = remuxer
        self.log = log
        try listen()
        let t = Thread { [weak self] in
            while let fd = self?.currentListener() { HLSServer.acceptOnce(fd, self) }
        }
        t.name = "hls-server"
        t.start()
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if listener >= 0 { shutdown(listener, Int32(SHUT_RDWR)); close(listener); listener = -1 }
    }

    private func currentListener() -> Int32? {
        lock.lock(); defer { lock.unlock() }
        return stopped ? nil : listener
    }

    private func listen() throws {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { throw RemuxError("server: socket") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(4))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && systemListen(fd) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        guard ok else { close(fd); throw RemuxError("server: port") }
        port = UInt16(bigEndian: a.sin_port)
        listener = fd
    }

    /// Po uspaní zariadenia môže systém spojenie zrušiť – otvorí sa znova na tom istom porte.
    private func reopen(_ failed: Int32) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped, listener == failed else { return }
        if listener >= 0 { close(listener); listener = -1 }
        try? listen()
    }

    private static func acceptOnce(_ fd: Int32, _ server: HLSServer?) {
        let c = fd >= 0 ? accept(fd, nil, nil) : -1
        guard c >= 0 else {
            if fd >= 0, errno == EINTR { return }
            usleep(300_000)
            server?.reopen(fd)
            return
        }
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(4))
        #endif
        var t = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        guard let server else { close(c); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var req = [UInt8](), buf = [UInt8](repeating: 0, count: 4096)
            while req.count < 32_768, !(req.count >= 4 && req.suffix(4).elementsEqual([13, 10, 13, 10])) {
                let n = recv(c, &buf, buf.count, 0)
                guard n > 0 else { close(c); return }
                req += buf[0..<n]
            }
            let line = String(decoding: req.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
            guard line.count >= 2 else { close(c); return }
            let head = line[0] == "HEAD", path = String(line[1])
            Task.detached {
                let r = await server.respond(path)
                DispatchQueue.global(qos: .userInitiated).async {
                    var out = Data("HTTP/1.1 \(r.status)\r\nContent-Type: \(r.type)\r\nContent-Length: \(r.body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
                    if !head { out.append(r.body) }
                    HLSServer.sendAll(c, out)
                    shutdown(c, Int32(SHUT_WR))
                    close(c)
                }
            }
        }
    }

    private static func sendAll(_ fd: Int32, _ d: Data) {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        d.withUnsafeBytes { p in
            var o = 0
            while o < p.count {
                let n = send(fd, p.baseAddress! + o, p.count - o, flags)
                if n <= 0 { return }
                o += n
            }
        }
    }

    private func respond(_ path: String) async -> (status: String, type: String, body: Data) {
        let prefix = "/\(token)/"
        guard path.hasPrefix(prefix) else { return ("404 Not Found", "text/plain", Data()) }
        let name = String(path.dropFirst(prefix.count).prefix { $0 != "?" })
        if name == "index.m3u8" { return ("200 OK", "application/vnd.apple.mpegurl", Data(remuxer.playlist().utf8)) }
        if name == "init.mp4" { return ("200 OK", "video/mp4", remuxer.initSegment()) }
        guard name.hasSuffix(".m4s"), let i = Int(name.dropLast(4)), i >= 0, i < remuxer.segmentCount else {
            return ("404 Not Found", "text/plain", Data())
        }
        do {
            return ("200 OK", "video/mp4", try await remuxer.segment(i))
        } catch {
            log("Úsek \(i) sa nepodarilo pripraviť: \(error.localizedDescription)")
            return ("503 Service Unavailable", "text/plain", Data())
        }
    }
}

private func systemListen(_ fd: Int32) -> Int32 { listen(fd, 16) }
