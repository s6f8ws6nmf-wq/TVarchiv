import Foundation

/// Jazyk aplikácie (predvolene slovenčina). Texty zo stránok (názvy relácií…) sa neprekladajú.
enum AppLanguage: String, CaseIterable, Identifiable {
    case sk, en
    var id: String { rawValue }
    var name: String { self == .sk ? "Slovenčina" : "English" }

    static let storageKey = "app.lang"
    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "sk") ?? .sk
    }
}

/// Preklad textu (kľúč = slovenský text).
func tr(_ sk: String) -> String {
    AppLanguage.current == .sk ? sk : (L10n.en[sk] ?? sk)
}

/// Preklad s parametrami (%@, %d).
func trf(_ sk: String, _ args: CVarArg...) -> String {
    String(format: tr(sk), arguments: args)
}

enum L10n {
    static let en: [String: String] = [
        // menu
        "Domov": "Home",
        "Relácie": "Shows",
        "Live": "Live",
        "Hľadať": "Search",
        "Nastavenia": "Settings",
        // domov
        "NOVÁ EPIZÓDA": "NEW EPISODE",
        "Prehrať": "Play",
        "Pokračovať v pozeraní": "Continue Watching",
        "Obľúbené relácie": "Favorite Shows",
        "Obľúbené webkamery": "Favorite Webcams",
        "Najnovšie videá": "Latest Videos",
        "Najnovšie": "Latest",
        "Obnoviť": "Refresh",
        "Skúsiť znova": "Try Again",
        "Nič sa nenašlo.": "Nothing found.",
        // relácie
        "Relácie A – Z": "Shows A – Z",
        "Relácie, seriály, filmy": "Shows, series, movies",
        "Videá": "Videos",
        "Prehrať najnovšie": "Play Latest",
        "Pokračovať": "Resume",
        "V obľúbených": "In Favorites",
        "Obľúbené": "Favorites",
        "Táto relácia zatiaľ nemá žiadne videá.": "This show has no videos yet.",
        "Žiadne dostupné videá v tejto skupine.": "No available videos in this group.",
        "Overujem dostupnosť…": "Checking availability…",
        "Prehrať od začiatku": "Play from Beginning",
        "Odstrániť z histórie": "Remove from History",
        "Pridať do obľúbených": "Add to Favorites",
        "Odobrať z obľúbených": "Remove from Favorites",
        "Zoradiť": "Sort",
        "Od najnovšieho": "Newest First",
        "Od najstaršieho": "Oldest First",
        "Iba dostupné": "Available only",
        "Iba dostupné · %d z %d": "Available only · %d of %d",
        "Pripravujem video…": "Preparing video…",
        "Video": "Video",
        // live
        "Živé vysielanie": "Live TV",
        "NAŽIVO": "LIVE",
        "Webkamery": "Webcams",
        "Všetko": "All",
        "Hľadať kameru": "Search webcams",
        "Obľúbené kamery": "Favorite Webcams",
        "Žiadna kamera nezodpovedá hľadaniu.": "No webcam matches your search.",
        "Zatiaľ nemáte obľúbené kamery. Podržte stredné tlačidlo na kamere a zvoľte Pridať do obľúbených.":
            "No favorite webcams yet. Press and hold the center button on a webcam and choose Add to Favorites.",
        "Česká televize vysiela väčšinu programov len pre Česko; ČT24 býva dostupná aj na Slovensku.":
            "Czech Television streams most channels only in Czechia; ČT24 is usually available in Slovakia too.",
        "Živý prenos sa nepodarilo spustiť. Môže byť dostupný len v určitej krajine alebo je práve mimo vysielania.":
            "The live stream could not be started. It may be available only in certain countries or currently off air.",
        // nastavenia
        "Obsah": "Content",
        "Zobrazovať": "Show",
        "Všetok obsah": "All content",
        "Iba dostupný obsah": "Available content only",
        "Pri „Iba dostupný obsah“ aplikácia overí, či sa video naozaj dá prehrať, a nedostupné skryje. Výsledok si pamätá 3 dni.":
            "With “Available content only” the app checks whether each video can really be played and hides unavailable ones. Results are remembered for 3 days.",
        "Jazyk": "Language",
        "O aplikácii": "About",
        "Verzia": "Version",
        "Zostava": "Build",
        "Dátum zostavy": "Build date",
        "Tvorca aplikácie": "Developer",
        "Zdroje": "Sources",
        "Údaje": "Data",
        "Vymazať históriu pozerania": "Clear Watch History",
        "Vymazať overenia dostupnosti": "Clear Availability Cache",
        "Hotovo": "Done",
        // prehrávač
        "Obraz": "Picture",
        "Pôvodný pomer strán": "Original Aspect Ratio",
        "Roztiahnuť na 16:9": "Stretch to 16:9",
        "Vyplniť obrazovku (orezať)": "Fill Screen (Crop)",
        "Synchronizácia zvuku": "Audio Sync",
        "Posunúť zvuk neskôr (+50 ms)": "Delay Audio (+50 ms)",
        "Posunúť zvuk skôr (−50 ms)": "Advance Audio (−50 ms)",
        "keď zvuk predbieha obraz": "when audio is ahead of video",
        "keď zvuk mešká za obrazom": "when audio lags behind video",
        "Predvoľby": "Presets",
        "Načítavam…": "Loading…",
        "Automatická obnova zvuku": "Automatic Audio Refresh",
        "Vypnutá": "Off",
        "Každé %d min": "Every %d min",
        "Diagnostika prehrávania": "Playback Diagnostics",
        "Vymazať záznam": "Clear Log",
        "Bez posunu": "No Offset",
        "bez posunu": "no offset",
        "Zvuk neskôr o %d ms": "Audio %d ms later",
        "Zvuk skôr o %d ms": "Audio %d ms earlier",
        "zvuk neskôr o %d ms": "audio %d ms later",
        "zvuk skôr o %d ms": "audio %d ms earlier",
        // chyby
        "Server vrátil chybu %d.": "The server returned error %d.",
        "Stránka dočasne odmietla pripojenie. Skúste to o chvíľu znova.": "The site temporarily refused the connection. Please try again shortly.",
        "Neplatná adresa.": "Invalid address.",
        "Video sa nepodarilo načítať.": "The video could not be loaded.",
        "Na stránke epizódy sa nenašlo video.": "No video was found on the episode page.",
        "%@ vyžaduje predplatné alebo DRM a na Apple TV sa prehrať nedá.": "%@ requires a subscription or DRM and cannot be played on Apple TV.",
        "Tento zdroj (%@) vyžaduje predplatné alebo DRM a na Apple TV sa v tejto aplikácii prehrať nedá.":
            "This source (%@) requires a subscription or DRM and cannot be played on Apple TV in this app.",
        "Video TV JOJ nie je dostupné (licencia alebo krajina).": "This TV JOJ video is not available (license or country).",
        "Video TV JOJ už nie je dostupné.": "This TV JOJ video is no longer available.",
        "Video STVR sa nenašlo.": "STVR video not found.",
        "Video STVR nie je dostupné.": "STVR video is not available.",
        "Video ČT sa nenašlo.": "Czech TV video not found.",
        "Video ČT nie je dostupné (možno je obmedzené na Česko).": "Czech TV video is not available (it may be restricted to Czechia).",
        "Video je dostupné len na Slovensku / v Česku (licencia).": "This video is available only in Slovakia / Czechia (license).",
        "Toto video je chránené (Voyo / DRM) a na Apple TV sa prehrať nedá.": "This video is protected (Voyo / DRM) and cannot be played on Apple TV.",
        "Video sa v prehrávači nenašlo.": "No video found in the player.",
        "Stránka %@ dočasne blokuje automatické načítanie (Cloudflare).": "The site %@ is temporarily blocking automated loading (Cloudflare).",
        "Zdroj %@ sa na Apple TV prehrať nedá.": "The source %@ cannot be played on Apple TV.",
        "Toto video je na YouTube. Nainštalujte si aplikáciu YouTube na Apple TV (ID videa: %@).":
            "This video is on YouTube. Please install the YouTube app on Apple TV (video ID: %@).",
        "Len s predplatným": "Subscription only",
        "Bez videí": "No videos",
        "Zadarmo": "Free",
        "Filmy a seriály z verejnej domény – bez DRM, bez prihlásenia a bez obmedzení podľa krajiny. Zdroj: Internet Archive (archive.org). Ide hlavne o anglické filmy; jazyk vidíte na dlaždici, ak ho zdroj uvádza.":
            "Public-domain movies and series – no DRM, no login, no country restrictions. Source: Internet Archive (archive.org). Mostly English-language films; the language is shown on the tile when the source states it.",
        "Celovečerné filmy (verejná doména)": "Feature films (public domain)",
        "Klasické seriály": "Classic TV series",
        "Animované filmy a kreslené seriály": "Animation and cartoons",
        "Sci-fi a horory": "Sci-fi and horror",
        "Nemé filmy": "Silent films",
        "Archívne a dokumentárne filmy": "Archive and documentary films",
        "Streamovacie služby – otvoria sa vo vlastnej aplikácii": "Streaming services – open in their own app",
        "Filmy týchto služieb chráni DRM alebo prihlásenie, preto ich cudzia aplikácia prehrať nemôže. Tlačidlo otvorí ich oficiálnu aplikáciu; musí byť nainštalovaná na Apple TV a služba dostupná vo vašej krajine.":
            "These services' movies are protected by DRM or a login, so a third-party app cannot play them. The button opens their official app; it must be installed on Apple TV and the service available in your country.",
        "Filmy a seriály zadarmo s reklamami": "Free movies and series with ads",
        "Živé kanály a filmy zadarmo": "Free live channels and movies",
        "Zadarmo filmy, seriály a živé kanály": "Free movies, series and live channels",
        "Sekcia Zadarmo (Free)": "The Free section",
        "Filmy zadarmo s reklamami": "Free movies with ads",
        "Filmy a seriály s reklamami": "Movies and series with ads",
        "Aplikáciu %@ sa nepodarilo otvoriť. Nainštalujte si ju z App Store na Apple TV alebo ju otvorte ručne.":
            "Could not open the %@ app. Install it from the App Store on Apple TV or open it manually.",
        "Zahraničný obsah a VPN": "Foreign content and VPN",
        "Táto aplikácia nemôže vytvoriť VPN pripojenie: aplikácia nainštalovaná cez Sideloadly s bezplatným Apple ID na to nemá oprávnenie. VPN zapnite na routeri, alebo si na Apple TV nainštalujte VPN aplikáciu z App Store (Proton VPN na Apple TV vyžaduje platený plán). Bezplatným VPN neodporúčame dôverovať: často sú pomalé, obmedzené a nevhodné na streamovanie. Obchádzanie regionálnych obmedzení môže byť v rozpore s podmienkami služieb.":
            "This app cannot create a VPN connection: an app installed via Sideloadly with a free Apple ID is not entitled to do so. Turn on a VPN on your router, or install a VPN app from the App Store on Apple TV (Proton VPN on Apple TV requires a paid plan). We do not recommend trusting free VPNs: they are often slow, limited and unsuitable for streaming. Bypassing regional restrictions may violate the services' terms.",
        "Jazyk zvuku podľa zdroja (SK, CZ, EN…). Ak zdroj jazyk neuvádza, nezobrazí sa nič.":
            "Audio language as stated by the source (SK, CZ, EN…). If the source does not state it, nothing is shown.",
        "Epizódy": "Episodes",
        "Archív": "Archive",
        "Najnovšia epizóda": "Latest episode",
        "Seriály": "Series",
        "Filmy": "Movies",
        "Zábava": "Entertainment",
        "Dokumenty": "Documentaries",
        "Publicistika": "Current affairs",
        "Spravodajstvo": "News",
        "Šport": "Sport",
        "Hudba": "Music",
        "Vzdelávanie": "Education",
        "Umenie": "Arts",
        "Náboženstvo": "Religion",
        "Detské": "Kids",
        "Filmy a dokumenty": "Movies & documentaries",
        "Hudobné": "Music",
        "Kultúra a umenie": "Culture & arts",
        "Pre mladých": "Youth",
        "Rozhovory a diskusie": "Interviews & debates",
        "Prednášky": "Lectures",
        "Svedectvá": "Testimonies",
        "Zamyslenia": "Reflections",
        "Súťaže": "Quizzes",
        "Púte": "Pilgrimages",
        "Sväté omše": "Holy Masses",
        "Modlitby": "Prayers",
        "Homílie a príhovory": "Homilies & addresses",
        "Pre gréckokatolíkov": "Greek Catholic",
        "Pre nepočujúcich": "For the deaf",
        "Mimoriadne udalosti": "Special events",
        "tv-archiv.sk teraz chráni stránku pred aplikáciami (Cloudflare) a obsah z nej sa nedá načítať. Live, webkamery a obľúbené fungujú ďalej.":
            "tv-archiv.sk now protects the site against apps (Cloudflare), so its content cannot be loaded. Live, webcams and favorites keep working.",
        "Celá relácia / celý diel": "Full show / full episode",
        "Video na YouTube": "YouTube video",
        "Bonus": "Bonus",
        "Video na webe": "Web video",
        "Iba klipy a ukážky": "Clips and previews only",
        "Relácie bez videí": "Shows without videos",
        "Čiernobielo a skryť na Domove": "Grayscale, hidden on Home",
        "Zobrazovať normálne": "Show normally",
        "Ikonky na dlaždiciach": "Tile icons",
        "Logo televízie, na ktorej relácia beží": "Logo of the TV channel airing the show",
        "Zatiaľ nemáte nič v obľúbených.": "You have no favorites yet.",
        "Reláciu pridáte tlačidlom ☆ Obľúbené na jej stránke, webkameru podržaním stredného tlačidla.":
            "Add a show with the ☆ Favorites button on its page, a webcam by pressing and holding the center button.",
        "funguje": "working",
        "nefunguje (Sideloadly ju nezachoval)": "not working (not kept by Sideloadly)",
        "nepoužíva sa (bezplatný podpis ju nepodporuje)": "not used (not supported by free signing)",
        "Posledný beh doplnku": "Last extension run",
        "zatiaľ nebežal (alebo nevidno – App Group)": "not run yet (or not visible – App Group)",
        "Top Shelf sa zobrazí, keď je ikona aplikácie v hornom rade a prejdete na ňu. Po inštalácii môže trvať pár minút, kým ho tvOS prvýkrát načíta.":
            "Top Shelf appears when the app icon is in the top row and focused. After installing it may take a few minutes until tvOS loads it for the first time.",
        "Platnosť aplikácie dnes vyprší. Nainštalujte ju znovu cez Sideloadly.": "The app expires today. Please reinstall it with Sideloadly.",
        "O 1 deň bude potrebné aplikáciu nainštalovať znovu cez Sideloadly.": "In 1 day you will need to reinstall the app with Sideloadly.",
        "Platnosť inštalácie": "Installation valid for",
        "Platí ešte %d dní": "Valid for %d more days",
        "Platí ešte 1 deň": "Valid for 1 more day",
        "Platnosť vypršala": "Expired",
        "do %@": "until %@",
        "odhad od prvého spustenia": "estimated from first launch",
        "Upozornenie": "Notice",
        "Webkamery a živé zábery z YouTube sa otvárajú v aplikácii YouTube.": "Webcams and live feeds from YouTube open in the YouTube app."
    ]
}


/// Jazyky zvuku zobrazované na dlaždiciach.
enum LangInfo {
    /// Jazyk podľa stanice (vysielateľ = jazyk zvuku v archíve); neznáme zdroje nemajú jazyk.
    static func codes(source: VideoSource) -> [String] {
        switch source {
        case .joj, .markiza, .stvr, .lux: return ["SK"]
        case .nova, .prima, .ct: return ["CZ"]
        default: return []
        }
    }

    static func codes(logo: String?) -> [String] {
        guard let l = logo?.lowercased() else { return [] }
        if l.hasPrefix("plus") || l.hasPrefix("dajto") || l.hasPrefix("doma") || l.hasPrefix("wau") { return ["SK"] }
        return codes(source: .from(logo: logo))
    }

    static func codes(forShowPath path: String, logo: String?) -> [String] {
        if path.hasPrefix("stvr:") || path.hasPrefix("lux:") || path.hasPrefix("joj:") { return ["SK"] }
        return codes(logo: logo)
    }

    /// Vlajka na tv-archiv.sk (flag-sk2.png, flag-cz2.png…) → kód jazyka.
    static func code(forFlag flag: String) -> String {
        switch flag {
        case "gb", "us", "en": return "EN"
        default: return flag.uppercased()
        }
    }
}
