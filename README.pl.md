<h1 align="center">Helio Monitor</h1>

<p align="center">
  <b>Natywna aplikacja na iPhone'a, która czyta Amazfit Helio Strap bezpośrednio przez Bluetooth<br>i trzyma wszystkie pomiary w telefonie.</b>
</p>

<p align="center"><a href="README.md">English, pełna wersja</a></p>

<p align="center">
  <img src="docs/images/banner.webp" width="100%" alt="Helio Monitor na trzech iPhone'ach: fazy snu, regeneracja 88% i trening w piątej strefie tętna">
</p>

Regeneracja, fazy snu, HRV, gotowość do treningu i tętno na żywo w pięciu strefach. Bez serwera, bez analityki, bez abonamentu.
Każdy wynik pokazuje, z czego się składa. Aplikacja mówi po polsku i po angielsku.

> [!NOTE]
> Projekt nieoficjalny, niezwiązany z Amazfit ani Zepp Health. **To nie jest wyrób medyczny.**

## Prywatność

Dane zdrowotne zostają w bazie na telefonie, a klucz opaski w pęku kluczy. Internet służy tylko do jednego: Apple zamienia adres
miejsca treningu, które sam dodasz, na punkt na mapie albo odwrotnie. Aplikacja nigdy nie pyta o hasło do Zepp.

## Wypróbuj bez opaski

Potrzebny jest Mac z Xcode 27 i symulator iPhone'a z iOS 26 lub nowszym.

```bash
git clone https://github.com/kamszulc/helio-monitor.git
cd helio-monitor
open ios/HelioMonitor.xcodeproj
```

Wybierz symulator iPhone'a, naciśnij **Run** (⌘R) i na pierwszym ekranie dotknij **Zobacz na danych przykładowych**.

## Z własną opaską

1. Sparuj opaskę raz w Zepp i odczytaj jej klucz na komputerze
   ([instrukcja Gadgetbridge, po angielsku](https://gadgetbridge.org/basics/pairing/huami-xiaomi-server/)). Traktuj go jak hasło.
2. Skopiuj `ios/Config/Local.example.xcconfig` do `ios/Config/Local.xcconfig` i wpisz swój bundle id oraz team id.
3. Uruchom aplikację z Xcode na iPhonie, zamknij Zepp na wszystkich urządzeniach i przejdź przez konfigurację.

Synchronizuj co najmniej raz dziennie: część pomiarów opaska trzyma tylko około 3 dni.

## Więcej

Stan projektu, architektura, testy i FAQ są w [angielskim README](README.md). Wzory wyników: [Scores](docs/en/SCORES.md).
Jak pomóc: [CONTRIBUTING.md](CONTRIBUTING.md). Zgłoszenia po polsku też są w porządku.

Licencja: [MIT](LICENSE). Aplikacja korzysta z pracy projektu [unstrap](https://github.com/sayed0am/unstrap) i biblioteki
[GRDB.swift](https://github.com/groue/GRDB.swift): [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
