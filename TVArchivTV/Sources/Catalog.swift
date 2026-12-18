import Foundation

/// Priame oficiálne archívy (bez tv-archiv.sk): STVR, TV Lux a vstavané relácie (Hotel Paradise – prehrávač TV JOJ).
enum Provider: String, Codable, CaseIterable {
    case archive, stvr, lux, joj

    var name: String {
        switch self {
        case .archive: return "tv-archiv.sk"
        case .stvr: return "STVR"
        case .lux: return "TV Lux"
        case .joj: return "TV JOJ"
        }
    }

    var logo: String {
        switch self {
        case .archive: return ""
        case .stvr: return "stvr.png"
        case .lux: return "lux2.png"
        case .joj: return "joj.png"
        }
    }

    var source: VideoSource {
        switch self {
        case .archive: return .other
        case .stvr: return .stvr
        case .lux: return .lux
        case .joj: return .joj
        }
    }
}

struct Category: Identifiable, Hashable {
    let id: String        // napr. "stvr:serialy", "lux:vzdelavanie", "joj:archiv"
    let title: String
    let provider: Provider
    let query: String     // STVR: parametre pre /chunk/tv-archiv, TV Lux: slug kategórie
}

enum Catalog {
    // MARK: - Kategórie

    static let categories: [Category] = {
        let stvr: [(String, String, String)] = [
            ("serialy", "Seriály", "t=s&node=2801"),
            ("filmy", "Filmy", "t=f&node=2800"),
            ("zabava", "Zábava", "t=08&node=2806"),
            ("dokument", "Dokumenty", "t=01&node=2809"),
            ("publicistika", "Publicistika", "t=05&node=2803"),
            ("spravodajstvo", "Spravodajstvo", "t=06&node=2802"),
            ("sport", "Šport", "t=07&node=2804"),
            ("hudba", "Hudba", "t=03&node=2808"),
            ("vzdelavanie", "Vzdelávanie", "t=09&node=2805"),
            ("umenie", "Umenie", "t=&node=2810&sub=0205%2C0217%2C0220%2C0239"),
            ("nabozenstvo", "Náboženstvo", "t=04&node=2807")
        ]
        let lux: [(String, String)] = [
            ("detske", "Detské"), ("filmy-a-dokumenty", "Filmy a dokumenty"), ("hudobne", "Hudobné"),
            ("kultura-a-umenie", "Kultúra a umenie"), ("pre-mladych", "Pre mladých"),
            ("rozhovory-a-diskusie", "Rozhovory a diskusie"), ("spravodajstvo", "Spravodajstvo"),
            ("vzdelavanie", "Vzdelávanie"), ("prednasky", "Prednášky"), ("svedectva", "Svedectvá"),
            ("zamyslenia", "Zamyslenia"), ("sutaze", "Súťaže"), ("pute", "Púte"),
            ("svate-omse", "Sväté omše"), ("modlitby", "Modlitby"), ("homilie-a-prihovory", "Homílie a príhovory"),
            ("pre-greckokatolikov", "Pre gréckokatolíkov"), ("pre-nepocujucich", "Pre nepočujúcich"),
            ("mimoriadne-udalosti", "Mimoriadne udalosti")
        ]
        // tv-archiv.sk: stanice a abeceda (cesty na stránke)
        let archive = Site.channels.map { Category(id: "archive:" + $0.path, title: $0.name, provider: .archive, query: $0.path) }
            + Site.letters.map { Category(id: "archive:az-" + $0, title: $0.uppercased(), provider: .archive, query: "/-filter?pismena=" + $0) }
        return archive
            + [Category(id: "joj:archiv", title: "Archív", provider: .joj, query: "")]
            + stvr.map { Category(id: "stvr:" + $0.0, title: $0.1, provider: .stvr, query: $0.2) }
            + lux.map { Category(id: "lux:" + $0.0, title: $0.1, provider: .lux, query: $0.0) }
    }()

    // MARK: - Vstavané relácie (Hotel Paradise)

    struct BundledShow: Decodable {
        struct Ep: Decodable { let title: String; let date: String; let embed: String; let image: String? }
        let id: String
        let title: String
        let info: String
        let description: String
        let image: String?
        let logo: String?
        let episodes: [Ep]
    }

    static let bundled: [BundledShow] = {
        guard let url = Bundle.main.url(forResource: "bundled-shows", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONDecoder().decode([String: [BundledShow]].self, from: data.dropVersion()) else { return [] }
        return obj["shows"] ?? []
    }()

    static var bundledCards: [ShowCard] {
        bundled.map { ShowCard(path: "joj:" + $0.id, title: $0.title, info: $0.info, image: $0.image,
                               logo: $0.logo, hasVideo: true, kind: .full) }
    }

    // MARK: - Relácie v kategórii

    static func shows(in cat: Category) async throws -> [ShowCard] {
        switch cat.provider {
        case .archive:
            return try await Site.shows(at: cat.query)
        case .joj:
            return bundledCards
        case .stvr:
            var out: [ShowCard] = []
            var seen = Set<String>()
            for page in 1...20 {
                guard let url = URL(string: "https://www.stvr.sk/chunk/tv-archiv?\(cat.query)&page=\(page)") else { break }
                let html = try await Net.text(url, referer: "https://www.stvr.sk/televizia/archiv")
                let items = parseSTVRItems(html)
                let fresh = items.filter { !seen.contains($0.path) }
                fresh.forEach { seen.insert($0.path) }
                out += fresh
                if items.count < 20 || fresh.isEmpty { break }
            }
            return out
        case .lux:
            guard let url = URL(string: "https://www.tvlux.sk/archiv/kategoria/\(cat.query)") else { return [] }
            let html = try await Net.text(url, referer: "https://www.tvlux.sk/archiv")
            var out: [ShowCard] = []
            var seen = Set<String>()
            for m in HTML.all("<a class=\"relation-item\" href=\"/archiv/relacia/([^\"]+)\" title=\"([^\"]*)\">\\s*<img src=\"([^\"]+)\"", in: html) {
                let path = "lux:" + m[1]
                guard !seen.contains(path) else { continue }
                seen.insert(path)
                out.append(ShowCard(path: path, title: HTML.text(m[2]).capitalizedSentence, info: cat.title,
                                    image: m[3], logo: Provider.lux.logo, kind: .full))
            }
            return out
        }
    }

    /// Položky STVR (karta relácie s posledným dielom).
    static func parseSTVRItems(_ html: String) -> [ShowCard] {
        var out: [ShowCard] = []
        for m in HTML.all("data-series-id=\"(\\d+)\">\\s*<a href=\"/televizia/archiv/\\d+(?:/\\d+)?\"[^>]*data-item-name=\"([^\"]*)\".*?<img src=\"([^\"]+)\"", in: html) {
            out.append(ShowCard(path: "stvr:" + m[1], title: HTML.text(m[2]), info: "STVR",
                                image: m[3], logo: Provider.stvr.logo, kind: .full))
        }
        return out
    }

    // MARK: - Epizódy

    static func detail(of show: ShowCard) async throws -> ShowDetail {
        let parts = show.path.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let provider = Provider(rawValue: parts[0]) else {
            return ShowDetail(card: show, description: "", groups: [])
        }
        let id = parts[1]
        switch provider {
        case .archive:
            return try await Site.archiveDetail(of: show)
        case .joj:
            guard let b = bundled.first(where: { $0.id == id }) else { return ShowDetail(card: show, description: "", groups: []) }
            let items = b.episodes.reversed().map { e -> VideoItem in
                VideoItem(path: "https://media.joj.sk/embed/\(e.embed)", title: "\(e.title) (\(Self.skDate(e.date)))",
                          showTitle: b.title, source: .joj, logo: b.logo, kind: .full,
                          image: e.image ?? b.image, show: show.path)
            }
            return ShowDetail(card: show, description: b.description, groups: [EpisodeGroup(id: tr("Epizódy"), items: items)])

        case .stvr:
            guard let url = URL(string: "https://www.stvr.sk/json/tv/archiv?e=1&s=\(id)") else { break }
            let data = try await Net.data(url, referer: "https://www.stvr.sk/televizia/archiv/\(id)")
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let programs = obj?["program"] as? [[String: Any]] ?? []
            var desc = ""
            let items: [VideoItem] = programs.compactMap { p in
                guard let epID = p["ID"] as? String ?? (p["ID"] as? Int).map(String.init) else { return nil }
                let name = (p["name"] as? String ?? show.title).trimmingCharacters(in: .whitespaces)
                let sub = (p["subtitle"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let air = p["air"] as? String ?? ""
                if desc.isEmpty { desc = (p["synopsis"] as? String ?? p["description"] as? String ?? "") }
                let date = air.count >= 10 ? Self.skDate(String(air.prefix(10))) : ""
                let title = (sub.isEmpty ? name : sub) + (date.isEmpty ? "" : " (\(date))")
                return VideoItem(path: "https://www.stvr.sk/embed/archive/\(id)/\(epID)", title: title,
                                 showTitle: name, source: .stvr, logo: Provider.stvr.logo, kind: .full,
                                 image: p["image"] as? String, show: show.path)
            }
            .sorted { ($0.dateKey ?? 0) > ($1.dateKey ?? 0) }
            return ShowDetail(card: show, description: HTML.text(desc), groups: items.isEmpty ? [] : [EpisodeGroup(id: tr("Epizódy"), items: items)])

        case .lux:
            var items: [VideoItem] = []
            var seen = Set<String>()
            var desc = ""
            for page in 1...4 {
                guard let url = URL(string: "https://www.tvlux.sk/archiv/relacia/\(id)?page=\(page)") else { break }
                let html = try await Net.text(url, referer: "https://www.tvlux.sk/archiv")
                if desc.isEmpty {
                    desc = HTML.text(HTML.first("<div class=\"relation-desc[^\"]*\">(.*?)</div>", in: html) ?? "")
                }
                let found = HTML.all("<div class=\"archive-item\">\\s*<a href=\"([^\"]+)\" title=\"([^\"]*)\">.*?<img src=\"([^\"]+)\".*?<div class=\"tag dark\">([^<]+)</div>", in: html)
                var added = 0
                for m in found where !seen.contains(m[1]) {
                    seen.insert(m[1]); added += 1
                    let date = m[4].replacingOccurrences(of: " ", with: "")
                    items.append(VideoItem(path: m[1], title: "\(HTML.text(m[2]).capitalizedSentence) (\(date))",
                                           showTitle: show.title, source: .lux, logo: Provider.lux.logo, kind: .full,
                                           image: m[3], show: show.path))
                }
                if added == 0 || found.count < 12 { break }
            }
            return ShowDetail(card: show, description: desc, groups: items.isEmpty ? [] : [EpisodeGroup(id: tr("Epizódy"), items: items)])
        }
        return ShowDetail(card: show, description: "", groups: [])
    }

    // MARK: - Domov

    /// STVR „Odporúčame“ (veľký pás) + sekcie archívu STVR ako police, Hotel Paradise.
    static func home() async throws -> HomeFeed {
        async let archiveTask = try? Site.archiveHome()
        let direct = try? await directHome()
        let archive = await archiveTask
        if archive == nil && direct == nil { throw Net.NetError.blocked }
        var hero = archive?.hero ?? []
        if hero.isEmpty { hero = direct?.hero ?? [] }
        let shelves = (archive?.shelves ?? []) + (direct?.shelves ?? [])
        return HomeFeed(hero: hero, shelves: shelves)
    }

    /// Domov z priamych archívov (STVR + Hotel Paradise).
    static func directHome() async throws -> HomeFeed {
        let html = try await Net.text(URL(string: "https://www.stvr.sk/televizia/archiv")!, referer: "https://www.stvr.sk/")
        var hero: [HeroItem] = []
        var shelves: [Shelf] = []
        let sections = html.components(separatedBy: "data-item-list-name=\"").dropFirst()
        for sec in sections {
            let title = String(sec.prefix { $0 != "\"" }).trimmingCharacters(in: .whitespaces)
            guard !["Hero", "Archív", ""].contains(title) else { continue }
            let body = String(sec.prefix(60000))
            let cards = parseSTVRItems(body)
            guard !cards.isEmpty else { continue }
            if hero.isEmpty && title == "Odporúčame" {
                for m in HTML.all("data-series-id=\"(\\d+)\">\\s*<a href=\"/televizia/archiv/(\\d+)/(\\d+)\"[^>]*data-item-name=\"([^\"]*)\".*?<img src=\"([^\"]+)\"", in: body).prefix(12) {
                    let video = VideoItem(path: "https://www.stvr.sk/embed/archive/\(m[2])/\(m[3])", title: tr("Najnovšia epizóda"),
                                          showTitle: HTML.text(m[4]), source: .stvr, logo: Provider.stvr.logo, kind: .full,
                                          image: m[5], show: "stvr:" + m[1])
                    hero.append(HeroItem(video: video, image: m[5]))
                }
            }
            if title == "Odporúčame" && !shelves.contains(where: { $0.id == title }) {
                shelves.append(Shelf(id: tr(title), items: cards))
            }
        }
        // police podľa kategórií STVR (prvá strana = 20 relácií), načítané súbežne
        let stvrCats = categories.filter { $0.provider == .stvr }
        var byCat: [String: [ShowCard]] = [:]
        await withTaskGroup(of: (String, [ShowCard]).self) { group in
            for cat in stvrCats {
                group.addTask {
                    guard let url = URL(string: "https://www.stvr.sk/chunk/tv-archiv?\(cat.query)&page=1"),
                          let html = try? await Net.text(url, referer: "https://www.stvr.sk/televizia/archiv") else { return (cat.id, []) }
                    return (cat.id, Catalog.parseSTVRItems(html))
                }
            }
            for await (id, list) in group { byCat[id] = list }
        }
        for cat in stvrCats {
            if let list = byCat[cat.id], !list.isEmpty {
                shelves.append(Shelf(id: "STVR · " + tr(cat.title), items: list))
            }
        }
        if !bundledCards.isEmpty {
            shelves.insert(Shelf(id: "TV JOJ – " + tr("Archív"), items: bundledCards), at: min(1, shelves.count))
        }
        return HomeFeed(hero: hero, shelves: shelves)
    }

    /// Najnovšie diely TV Lux.
    static func latest() async throws -> [VideoItem] {
        async let archiveTask = try? Site.archiveLatest()
        let lux = (try? await luxLatest()) ?? []
        let archive = await archiveTask ?? []
        return archive + lux
    }

    static func luxLatest() async throws -> [VideoItem] {
        let html = try await Net.text(URL(string: "https://www.tvlux.sk/archiv/najnovsie/")!, referer: "https://www.tvlux.sk/archiv")
        var out: [VideoItem] = []
        var seen = Set<String>()
        for m in HTML.all("<div class=\"archive-item\">\\s*<a href=\"([^\"]+)\" title=\"([^\"]*)\">.*?<img src=\"([^\"]+)\".*?<div class=\"tag dark\">([^<]+)</div>.*?<a class=\"rel-link\" href=\"/(?:archiv/)?relacia/([^\"]+)\" title=\"([^\"]*)\"", in: html) {
            guard !seen.contains(m[1]) else { continue }
            seen.insert(m[1])
            let date = m[4].replacingOccurrences(of: " ", with: "")
            out.append(VideoItem(path: m[1], title: "\(HTML.text(m[2]).capitalizedSentence) (\(date))",
                                 showTitle: HTML.text(m[6]).capitalizedSentence, source: .lux, logo: Provider.lux.logo,
                                 kind: .full, image: m[3], show: "lux:" + m[5]))
        }
        return out
    }

    // MARK: - Hľadanie (v uloženom katalógu)

    private static var memoryCatalog: [ShowCard]?

    private static var cacheFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("catalog.v1.json")
    }

    /// Všetky relácie zo všetkých kategórií; uložené na deň.
    static func allShows() async -> [ShowCard] {
        if let m = memoryCatalog { return m }
        if let f = cacheFile, let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
           let mod = attrs[.modificationDate] as? Date, Date().timeIntervalSince(mod) < 86400,
           let data = try? Data(contentsOf: f), let list = try? JSONDecoder().decode([ShowCard].self, from: data) {
            memoryCatalog = list
            return list
        }
        var all: [ShowCard] = bundledCards
        var seen = Set(all.map(\.path))
        await withTaskGroup(of: [ShowCard].self) { group in
            for cat in categories where cat.provider == .stvr || cat.provider == .lux {
                group.addTask { (try? await Catalog.shows(in: cat)) ?? [] }
            }
            for await list in group {
                for s in list where !seen.contains(s.path) { seen.insert(s.path); all.append(s) }
            }
        }
        memoryCatalog = all
        if let f = cacheFile, let data = try? JSONEncoder().encode(all) { try? data.write(to: f) }
        return all
    }

    static func search(_ query: String) async -> [ShowCard] {
        let q = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        let all = await allShows()
        return all.filter {
            $0.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(q)
        }
    }

    // MARK: - Pomôcky

    /// „2026-12-05“ → „05.12.2026“
    static func skDate(_ iso: String) -> String {
        let p = iso.split(separator: "-")
        guard p.count == 3 else { return iso }
        return "\(p[2]).\(p[1]).\(p[0])"
    }
}

extension String {
    /// „KVÍZOVKA (61)“ → „Kvízovka (61)“ (TV Lux píše názvy veľkými písmenami).
    var capitalizedSentence: String {
        let letters = self.filter { $0.isLetter }
        guard !letters.isEmpty, letters == letters.uppercased() else { return self }
        let lower = self.lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}

extension Data {
    /// bundled-shows.json má aj kľúč "version" – pre jednoduché dekódovanie ho odstránime.
    func dropVersion() -> Data {
        guard var obj = (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] else { return self }
        obj.removeValue(forKey: "version")
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? self
    }
}
