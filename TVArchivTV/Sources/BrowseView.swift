import SwiftUI

/// Karta Relácie: hore zdroj, pod ním jeho kategórie a hneď za nimi výsledky (aby boli vždy na obrazovke).
struct BrowseView: View {
    @AppStorage("browse.category.v2") private var selected = "archive:/archiv-tv-joj"
    @State private var state: LoadState<[ShowCard]> = .loading
    @State private var loadingMore = false
    /// Už načítané kategórie – návrat na ne je okamžitý.
    @State private var cache: [String: [ShowCard]] = [:]

    private var category: Category {
        Catalog.categories.first { $0.id == selected } ?? Catalog.categories[0]
    }

    var body: some View {
        let cats = Catalog.categories.filter { $0.provider == category.provider }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                providerRow
                if category.provider == .archive {
                    // stanice a abeceda v dvoch radoch
                    chipRow(cats.filter { !$0.id.contains(":az-") })
                    chipRow(cats.filter { $0.id.contains(":az-") })
                } else {
                    chipRow(cats)
                }
                HStack(spacing: 20) {
                    Text(heading).font(.title3.weight(.bold))
                    if isLoading || loadingMore { ProgressView() }
                }
                .padding(.vertical, 10)
                switch state {
                case .loading: Text(tr("Načítavam…")).foregroundStyle(.secondary)
                case .failed(let msg): ErrorView(message: msg) { Task { await load() } }
                case .loaded(let shows):
                    if shows.isEmpty { Text(tr("Nič sa nenašlo.")).foregroundStyle(.secondary) } else { ShowGrid(shows: shows) }
                }
            }
            .padding(.horizontal, 80)
            .padding(.bottom, 80)
        }
        .task(id: selected) { await load() }
    }

    private var isLoading: Bool { if case .loading = state { return true } else { return false } }

    private var heading: String {
        let name = "\(category.provider.name) · \(tr(category.title))"
        if case .loaded(let shows) = state, !shows.isEmpty { return "\(name) (\(shows.count))" }
        return name
    }

    private var providerRow: some View {
        HStack(spacing: 14) {
            ForEach(Provider.allCases, id: \.self) { p in
                Button {
                    if p != category.provider, let first = Catalog.categories.first(where: { $0.provider == p }) {
                        selected = first.id
                    }
                } label: {
                    Text(p.name).font(.headline).lineLimit(1).fixedSize()
                }
                .glassButton(prominent: p == category.provider)
            }
        }
        .padding(.vertical, 12)
    }

    private func chipRow(_ cats: [Category]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    ForEach(cats) { c in
                        Button { selected = c.id } label: {
                            Text(tr(c.title)).lineLimit(1).fixedSize()
                        }
                        .glassButton(prominent: c.id == selected)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
    }

    private func load() async {
        let cat = category
        loadingMore = false
        if let hit = cache[cat.id] { state = .loaded(hit); return }
        state = .loading
        do {
            var shows = try await Catalog.shows(in: cat)
            // medzitým mohol používateľ vybrať inú kategóriu – starý výsledok ani chybu nezobrazovať
            guard !Task.isCancelled else { return }
            state = .loaded(shows)
            if cat.provider == .archive {
                loadingMore = true
                let more = (try? await Site.moreShows(after: cat.query)) ?? []
                guard !Task.isCancelled else { return }
                loadingMore = false
                var seen = Set(shows.map(\.path))
                shows += more.filter { seen.insert($0.path).inserted }
                state = .loaded(shows)
            }
            if !shows.isEmpty { cache[cat.id] = shows }
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }
}
