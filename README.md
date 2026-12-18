# TV Archív pre Apple TV

Aplikácia pre Apple TV (tvOS 17+, vzhľad Liquid Glass na tvOS 26) na pozeranie archívov slovenských televízií,
živého vysielania a webkamier.

**Stiahnuť IPA:** [`download/TV-Archiv-tvOS.ipa`](download/TV-Archiv-tvOS.ipa) – nepodpísané, inštalácia cez Sideloadly.

## Obsah

- **Relácie** – tv-archiv.sk (TV JOJ, JOJ Plus, Markíza, Nova, Prima… a A – Z) a priame oficiálne archívy:
  - **STVR** – seriály, filmy, zábava, dokumenty, publicistika, spravodajstvo, šport, hudba…
  - **TV Lux** – všetky kategórie a relácie
  - **TV JOJ** – Hotel Paradise (57 epizód, prehrávač TV JOJ)
- **Live** – webkamery (Slovensko a svet), živé TV (STVR, ČT, TV Lux), americké televízie, letiská
- **Domov · Hľadať · Obľúbené · Nastavenia** (slovenčina / English)

Aplikácia sa k stránkam hlási pravdivo ako aplikácia na Apple TV. tv-archiv.sk overuje cez Cloudflare iba
webové prehliadače, aplikácie púšťa – ak by sa to zmenilo, ostanú priame archívy STVR, TV Lux a Hotel Paradise.

## Inštalácia cez Sideloadly

1. Pretiahnite `TV-Archiv-tvOS.ipa` do Sideloadly, vyberte Apple TV a Apple ID.
2. Advanced Options: „Dropping 0 of 1 plug-ins“, zaškrtnuté *Use automatic bundle ID*.
3. Start. S bezplatným Apple ID platí inštalácia 7 dní (aplikácia deň vopred upozorní).

## Zostavenie

IPA zostavuje GitHub Actions (`.github/workflows/tv-archiv-tvos.yml`) na macOS s Xcode 26 a ukladá ho do `download/`.

Na vlastnom Macu (Xcode 26 + Homebrew):

```bash
git clone https://github.com/s6f8ws6nmf-wq/TVarchiv.git
cd TVarchiv
./scripts/build-ipa.sh
```

Výsledok je v `download/TV-Archiv-tvOS.ipa`.

Tvorca: **CREATIVISION s. r. o.**
