import SwiftUI

/// Karta Relácie: kategórie priamych archívov (STVR, TV Lux, TV JOJ).
struct BrowseView: View {
    @AppStorage("browse.category.v2") private var selected = "archive:/archiv-tv-joj"
    @State private var state: LoadState<[ShowCard]> = .loading

    private var category: Category {
        Catalog.categories.first { $0.id == selected } ?? Catalog.categories[0]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageTitle(text: tr("Relácie"))
                ForEach(Provider.allCases, id: \.self) { p in
                    let cats = Catalog.categories.filter { $0.provider == p }
                    if !cats.isEmpty {
                        HStack(spacing: 18) {
                            ChannelBadge(logo: p.logo)
                            Text(p.name).font(.headline).foregroundStyle(.secondary)
                        }
                        if p == .archive {
                            // stanice a abeceda v dvoch radoch
                            chipRow(cats.filter { !$0.id.contains(":az-") })
                            chipRow(cats.filter { $0.id.contains(":az-") })
                        } else {
                            chipRow(cats)
                        }
                    }
                }

                Text("\(category.provider.name) · \(tr(category.title))")
                    .font(.title3.weight(.bold))
                    .padding(.top, 10)
                switch state {
                case .loading: LoadingView()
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
        state = .loading
        do { state = .loaded(try await Catalog.shows(in: category)) } catch { state = .failed(error.localizedDescription) }
    }
}
