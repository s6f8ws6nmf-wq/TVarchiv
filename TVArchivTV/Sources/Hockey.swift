import SwiftUI

/// Zostrih z oficiálneho YouTube kanála IIHF (otvára sa v aplikácii YouTube).
struct HockeyVideo: Identifiable, Hashable {
    let id: String
    let title: String
    let date: String

    var thumbnail: [URL] {
        ["maxresdefault", "hqdefault"].compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") }
    }
}

enum Hockey {
    /// Zoznam „Videá“ kanála IIHF (youtube.com/@iihf) – bez krátkych Shorts, 15 najnovších.
    private static let feed = "https://www.youtube.com/feeds/videos.xml?playlist_id=UULFtmgna7qB0oQF2oOcVgndbw"

    static func latest() async -> [HockeyVideo] {
        guard let u = URL(string: feed), let xml = try? await Net.text(u) else { return [] }
        return parse(xml)
    }

    static func parse(_ xml: String) -> [HockeyVideo] {
        var titles = Set<String>()
        return HTML.all("<entry>(.*?)</entry>", in: xml).compactMap { m in
            guard let id = HTML.first("<yt:videoId>([A-Za-z0-9_-]{11})</yt:videoId>", in: m[1]),
                  let raw = HTML.first("<title>(.*?)</title>", in: m[1]) else { return nil }
            let title = localized(HTML.text(raw))
            guard titles.insert(title).inserted else { return nil } // to isté video nahrané dvakrát
            let d = HTML.first("<published>([0-9]{4}-[0-9]{2}-[0-9]{2})", in: m[1])?.split(separator: "-").compactMap { Int($0) } ?? []
            return HockeyVideo(id: id, title: title, date: d.count == 3 ? "\(d[2]). \(d[1]). \(d[0])" : "")
        }
    }

    private static let countries = [
        "Slovakia": "Slovensko", "Czechia": "Česko", "Canada": "Kanada", "Sweden": "Švédsko", "Finland": "Fínsko",
        "Germany": "Nemecko", "Switzerland": "Švajčiarsko", "Latvia": "Lotyšsko", "Norway": "Nórsko", "Denmark": "Dánsko",
        "Austria": "Rakúsko", "France": "Francúzsko", "Kazakhstan": "Kazachstan", "Slovenia": "Slovinsko",
        "Hungary": "Maďarsko", "Italy": "Taliansko", "Poland": "Poľsko", "Great Britain": "Veľká Británia", "Japan": "Japonsko"
    ]

    /// „Highlights: Slovakia vs Sweden | 2027 #WorldJuniors“ → „Zostrih: Slovensko – Švédsko“
    private static func localized(_ s: String) -> String {
        let clean = HTML.remove("\\s*#\\w+", from: s).trimmingCharacters(in: .whitespaces)
        guard tr("Zostrih") == "Zostrih", let m = HTML.all("^Highlights: (.+?) vs\\.? (.+?)(?:\\s*\\|.*)?$", in: clean).first else { return clean }
        return "Zostrih: \(countries[m[1]] ?? m[1]) – \(countries[m[2]] ?? m[2])"
    }
}

struct HockeyShelf: View {
    @EnvironmentObject private var player: PlayerCenter
    @State private var videos: [HockeyVideo] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !videos.isEmpty {
                ShelfRow(title: tr("Hokej – zostrihy IIHF (YouTube)")) {
                    ForEach(videos) { tile($0) }
                }
            }
        }
        .task { if videos.isEmpty { videos = await Hockey.latest() } }
    }

    private func tile(_ v: HockeyVideo) -> some View {
        let size = Theme.tileSize
        return VStack(alignment: .leading, spacing: 14) {
            Button { player.openYouTube(v.id) } label: {
                ZStack(alignment: .topLeading) {
                    RemoteImage(urls: v.thumbnail)
                    Image(systemName: "play.rectangle.fill")
                        .font(.caption2)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .glassCapsule()
                        .padding(14)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .reportsBackdrop(v.thumbnail)
            }
            .buttonStyle(.card)
            VStack(alignment: .leading, spacing: 3) {
                Text(v.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(v.date).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}
