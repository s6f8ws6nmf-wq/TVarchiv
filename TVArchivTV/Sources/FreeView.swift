import SwiftUI

/// Streamovacia služba, ktorá sa otvorí vo vlastnej aplikácii (obsah chráni DRM alebo prihlásenie).
struct ExternalService: Identifiable {
    let id: String
    let name: String
    let note: String
    let urls: [String]

    static let all: [ExternalService] = [
        ExternalService(id: "tubi", name: "Tubi", note: "Filmy a seriály zadarmo s reklamami", urls: ["tubi://", "tubitv://"]),
        ExternalService(id: "pluto", name: "Pluto TV", note: "Živé kanály a filmy zadarmo", urls: ["plutotv://", "pluto://"]),
        ExternalService(id: "plex", name: "Plex", note: "Zadarmo filmy, seriály a živé kanály", urls: ["plex://"]),
        ExternalService(id: "rakuten", name: "Rakuten TV", note: "Sekcia Zadarmo (Free)", urls: ["rakutentv://", "rakuten-tv://"]),
        ExternalService(id: "filmzie", name: "Filmzie", note: "Filmy zadarmo s reklamami", urls: ["filmzie://"]),
        ExternalService(id: "youtube", name: "YouTube – filmy zadarmo", note: "Filmy a seriály s reklamami",
                        urls: ["youtube://www.youtube.com/channel/UClgRkhTL3_hImCAmdLfDE4g", "youtube://"])
    ]
}

/// Karta Zadarmo: filmy bez DRM a bez prihlásenia (Internet Archive) + odkazy na bezplatné streamovacie služby.
struct FreeView: View {
    @EnvironmentObject private var player: PlayerCenter
    @State private var rows: [String: [VideoItem]] = [:]
    @State private var loaded = false

    private let columns = Array(repeating: GridItem(.fixed(380), spacing: 30), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                PageTitle(text: tr("Zadarmo")).padding(.horizontal, 80)
                Text(tr("Filmy a seriály z verejnej domény – bez DRM, bez prihlásenia a bez obmedzení podľa krajiny. Zdroj: Internet Archive (archive.org). Ide hlavne o anglické filmy; jazyk vidíte na dlaždici, ak ho zdroj uvádza."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 80)
                HockeyShelf()
                if !loaded { LoadingView() }
                ForEach(InternetArchive.collections) { c in
                    if let items = rows[c.id], !items.isEmpty {
                        ShelfRow(title: tr(c.title)) {
                            ForEach(items) { VideoTile(item: $0) }
                        }
                    }
                }
                servicesSection
                vpnSection
            }
            .padding(.bottom, 80)
        }
        .task { await load() }
    }

    private var servicesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(tr("Streamovacie služby – otvoria sa vo vlastnej aplikácii")).font(.title3.weight(.bold))
            Text(tr("Filmy týchto služieb chráni DRM alebo prihlásenie, preto ich cudzia aplikácia prehrať nemôže. Tlačidlo otvorí ich oficiálnu aplikáciu; musí byť nainštalovaná na Apple TV a služba dostupná vo vašej krajine."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GlassGroup(spacing: 30) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                    ForEach(ExternalService.all) { s in
                        Button { player.openExternalApp(name: s.name, urls: s.urls) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.name).font(.system(size: 32, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                                Text(tr(s.note)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .frame(width: 320, height: 110, alignment: .leading)
                        }
                        .glassButton()
                    }
                }
            }
        }
        .padding(.horizontal, 80)
    }

    private var vpnSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(tr("Zahraničný obsah a VPN"), systemImage: "network").font(.title3.weight(.bold))
            Text(tr("Táto aplikácia nemôže vytvoriť VPN pripojenie: aplikácia nainštalovaná cez Sideloadly s bezplatným Apple ID na to nemá oprávnenie. VPN zapnite na routeri, alebo si na Apple TV nainštalujte VPN aplikáciu z App Store (Proton VPN na Apple TV vyžaduje platený plán). Bezplatným VPN neodporúčame dôverovať: často sú pomalé, obmedzené a nevhodné na streamovanie. Obchádzanie regionálnych obmedzení môže byť v rozpore s podmienkami služieb."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(cornerRadius: 36)
        .padding(.horizontal, 80)
    }

    private func load() async {
        guard !loaded else { return }
        await withTaskGroup(of: (String, [VideoItem]).self) { group in
            for c in InternetArchive.collections {
                group.addTask { (c.id, await InternetArchive.items(in: c.id)) }
            }
            for await (id, items) in group { rows[id] = items }
        }
        loaded = true
    }
}
