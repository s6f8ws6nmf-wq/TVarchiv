import Foundation

/// Internet Archive: filmy a seriály z verejnej domény – bez DRM, bez prihlásenia a bez obmedzení podľa krajiny.
enum InternetArchive {
    struct Collection: Identifiable, Hashable {
        let id: String      // identifikátor kolekcie na archive.org
        let title: String   // slovenský názov (kľúč pre tr())
    }

    static let collections: [Collection] = [
        Collection(id: "feature_films", title: "Celovečerné filmy (verejná doména)"),
        Collection(id: "classic_tv", title: "Klasické seriály"),
        Collection(id: "animationandcartoons", title: "Animované filmy a kreslené seriály"),
        Collection(id: "SciFi_Horror", title: "Sci-fi a horory"),
        Collection(id: "silent_films", title: "Nemé filmy"),
        Collection(id: "prelinger", title: "Archívne a dokumentárne filmy")
    ]

    /// Slová, ktoré v názve vylučujú položku (archív obsahuje aj exploitačné filmy pre dospelých).
    private static let blocked = ["sex", "erotic", "nude", "nudist", "porn", "xxx", "strip"]

    private static let langMap: [String: String] = [
        "en": "EN", "eng": "EN", "english": "EN", "de": "DE", "ger": "DE", "deu": "DE", "german": "DE",
        "fr": "FR", "fre": "FR", "fra": "FR", "french": "FR", "es": "ES", "spa": "ES", "spanish": "ES",
        "it": "IT", "ita": "IT", "italian": "IT", "ru": "RU", "rus": "RU", "russian": "RU",
        "cs": "CZ", "cz": "CZ", "cze": "CZ", "ces": "CZ", "czech": "CZ",
        "sk": "SK", "slk": "SK", "slo": "SK", "slovak": "SK"
    ]

    /// Jazyky z poľa `language` (reťazec alebo zoznam); prázdne = zdroj jazyk neuvádza.
    static func languages(_ raw: Any?) -> [String] {
        let list: [String] = (raw as? [String]) ?? (raw as? String).map { [$0] } ?? []
        var out: [String] = []
        for entry in list {
            for token in entry.lowercased().split(whereSeparator: { !$0.isLetter }) {
                if let code = langMap[String(token)], !out.contains(code) { out.append(code) }
            }
        }
        return out
    }

    static func items(in collection: String, limit: Int = 40) async -> [VideoItem] {
        var comps = URLComponents(string: "https://archive.org/advancedsearch.php")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "collection:(\(collection)) AND mediatype:(movies) AND NOT subject:(sex OR erotic OR nudist OR adult OR xxx OR porn)"),
            URLQueryItem(name: "fl[]", value: "identifier"),
            URLQueryItem(name: "fl[]", value: "title"),
            URLQueryItem(name: "fl[]", value: "year"),
            URLQueryItem(name: "fl[]", value: "language"),
            URLQueryItem(name: "sort[]", value: "downloads desc"),
            URLQueryItem(name: "rows", value: String(limit * 2)),
            URLQueryItem(name: "output", value: "json")
        ]
        guard let url = comps.url,
              let data = try? await Net.data(url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = (obj["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { return [] }

        var out: [VideoItem] = []
        for d in docs {
            guard let id = d["identifier"] as? String else { continue }
            var title = (d["title"] as? String ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = title.lowercased()
            if blocked.contains(where: { lower.contains($0) }) { continue }
            if let y = (d["year"] as? Int) ?? Int(d["year"] as? String ?? "") { title += " (\(y))" }
            out.append(VideoItem(path: "ia:" + id, title: title, showTitle: "", source: .other,
                                 kind: .full, image: "https://archive.org/services/img/" + id,
                                 langs: languages(d["language"])))
            if out.count >= limit { break }
        }
        return out
    }

    /// Nájde na archive.org najvhodnejší súbor MP4 (H.264) a vráti jeho adresu.
    static func resolve(identifier: String) async -> Playback {
        let failed = Playback.unavailable(tr("Video sa nepodarilo načítať."))
        guard let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://archive.org/metadata/" + encoded),
              let data = try? await Net.data(url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = obj["files"] as? [[String: Any]] else { return failed }

        let preference = ["h.264", "h.264 hd", "mpeg4", "512kb mpeg4", "h.264 ia"]
        let best = files.compactMap { f -> (Int, String)? in
            guard let name = f["name"] as? String else { return nil }
            let l = name.lowercased()
            guard l.hasSuffix(".mp4") || l.hasSuffix(".m4v"),
                  let rank = preference.firstIndex(of: (f["format"] as? String ?? "").lowercased()) else { return nil }
            return (rank, name)
        }.min { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }

        guard let name = best?.1,
              let fileEncoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let stream = URL(string: "https://archive.org/download/\(encoded)/\(fileEncoded)") else { return failed }
        return .stream(stream, headers: [:])
    }
}
