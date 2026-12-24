# Architecture

```
ios/HelioMonitor.xcodeproj     SwiftUI app: screens, state, background work, keychain
Packages/HelioKit/             Swift package without UI, tested on macOS with `swift test`
  Sources/HelioLanguage        the app's language and its string catalogs
  Sources/HelioProtocol        bytes, encryption, frames, session, history, parsers; no CoreBluetooth
  Sources/HelioBLE             CoreBluetooth transport, shared by iOS and macOS
  Sources/HelioStore           SQLite database (GRDB), sync cursors, CSV export
  Sources/HelioAnalytics       nights, usual ranges, recovery, load, zones; pure functions
  Sources/HelioSync            sync order, cursors and progress, daily results, Zepp import
  Sources/HelioDemo            sample data: scenarios, in-memory database, live heart rate
  Sources/helio-probe          command line tool for trying a real strap from a Mac
  Tests/HelioTestSupport       simulated strap and manual clock, shared by the tests
third_party/unstrap/           reference material, read-only, never compiled
```

`HelioProtocol` and `HelioAnalytics` depend on nothing but `HelioLanguage`. Views never see bytes or SQL. The only external
library is GRDB.

```mermaid
flowchart TD
    app["ios/HelioMonitor"] --> demo[HelioDemo]
    app --> sync[HelioSync]
    app --> ble[HelioBLE]
    app --> analytics[HelioAnalytics]
    probe[helio-probe] --> ble
    probe --> protocol
    demo --> sync
    sync --> store[HelioStore]
    sync --> analytics
    sync --> protocol
    store --> protocol[HelioProtocol]
    ble --> protocol
```

## Decisions

1. **The transport hides behind a Swift protocol, `StrapTransport`.** The app uses CoreBluetooth, the tests use `SimulatedStrap`.
   The screens can run on sample data, because the iOS simulator has no Bluetooth.
2. **Mac first.** `helio-probe` uses the same `HelioBLE` as the app, so the protocol can be tried without an iPhone.
3. **One operation at a time.** The session is an actor, and history is read type by type.
4. **A cursor is saved in the same transaction as its records.** An interrupted sync neither loses nor duplicates data.
5. **The acknowledgement `03 01` leaves the data on the strap.**
6. **Works while the phone is locked.** The database is protected with `completeUntilFirstUserAuthentication` and the key with
   `AfterFirstUnlockThisDeviceOnly`. Stricter protection would break sync in the background.
7. **Times are UTC with a time zone offset.** A night belongs to the day you wake up.
8. **Derived results can always be recalculated** from raw records. They carry a version of the algorithm: raise
   `DailyResults.version` after changing a formula.

## Finding the strap

iOS and macOS hide the MAC address. The app remembers the strap's CoreBluetooth identifier once the strap has accepted the key,
and otherwise looks for the name "Amazfit Helio Strap". `StrapConnector` reconnects with a growing delay, each time with a new
`StrapSession`.

## Sync

`StrapSync.run(with:)` sets the strap's clock, asks which history types it has and reads them in order, activity first. An error in
one type goes to `SyncReport`; a lost connection ends the run. Each portion of history has its own cursor in the database, so the
next run continues where this one stopped. After the data, `updateDailyResults()` recalculates from the first day without a result.
Nothing the app has saved is deleted by a sync.

### In the background

`StrapService` holds one connection for the whole app. `SyncLoop` syncs when an hour has passed since the last time. iOS suspends the
app in between, and these wake it:

- a message from the strap, or the strap coming back in range,
- iOS restoring the app's Bluetooth state,
- `BGAppRefreshTask`, at a time iOS chooses.

iOS stops all of this when the app is closed with a swipe. An optional reminder comes 30 hours after the last successful read.

### How long the strap keeps data

Measured on one strap with firmware 3.27.0.1. Real limits may be longer.

| Data | Kept for about |
|---|---|
| Heart rate every second | 3 days |
| Blood oxygen at night, breathing rate | 4 days |
| Training effect | the last workout only |
| HRV (RMSSD) | 3 weeks |
| Workouts, sleep, activity by minute, stress | 4 weeks or more |

## Workouts

`WorkoutRecorder` records on the phone even without its screen. Each sample is saved at once, so an interrupted recording can be
continued. The strap records almost every movement as a workout; `StrapTrainings` joins neighbouring recordings and leaves out
everyday walking. Raw recordings stay in the database, and the user's edits are kept next to them.

The type of a workout comes from the first of these that is known: set by hand, the sport chosen on the strap, a place the user
added, the hour (only for old workouts and only with rules the user set). Otherwise it has no type. The app does not guess from heart
rate or movement.

## Network and location

The only network request is Apple's address lookup for workout places (`AddressLookup`). It gets the address or the point of the
place. Location is read once at the start of a workout, or comes from iOS visits when the user turned that on. With no places added,
location is not read. Places are left out of the CSV export.

## Import from Zepp

```
CSV files -> ZeppExport.read -> ImportedHistory -> preview / save -> updateDailyResults -> screens
```

Records from the strap always win over imported ones, and `removeImport` takes away only what was imported. The format has not yet
been checked against a real export.

## Two languages

iOS picks English or Polish. Every text for the user is a key in an `.xcstrings` catalog and is read with one function:

```swift
import HelioLanguage

Text(localized(.Common.noData))            // key "noData" in Common.xcstrings
localized(.Common.countNights(count: 5))   // "5 nights" / "5 nocy"
```

- The file name is the table and the namespace, so it has to be unique.
- One sentence is one key with named parameters, never glued pieces. Plurals live in the catalog.
- Dates and numbers go through `Wording` and `PeriodText`, which follow the app's language.
- `scripts/strings.py` adds texts without opening Xcode. `CatalogTests` finds a missing language, a missing plural form, different
  parameters and text typed straight into the code.

## Sample data and launch arguments

`DemoData` writes made-up raw records the same way a sync does, so the screens run on the real code path. In Debug builds launch
arguments open a chosen state, which is how the screenshots were made. The values are Polish:

```bash
xcrun simctl launch booted com.example.heliomonitor \
  -AppleLanguages "(en)" -AppleLocale en_US -dane dobra-noc -zakladka sen
```

| Argument | Values |
|---|---|
| `-dane` (sample data) | `dobra-noc` good night, `slaba-noc` poor night, `pierwszy-dzien` first day, `piec-nocy` five nights, `braki` missing data, `dwa-lata` two years, `dawno-bez-synchronizacji` long without a sync |
| `-dane-dzien` (its day) | a date, for example `2026-11-28` |
| `-zakladka` (tab) | `dzis` today, `sen` sleep, `trening` workout, `trendy` trends, `opaska` strap |
| `-miara` (measure, in Trends) | for example `hrv`, `sen`, `regeneracja`; all are in `TrendKind` |
| `-okres` (period) | `tydzien` week, `rok` year, `2025`, `2025-03` |

## Commands the app may send

A closed list. One place enforces it, `HelioProtocol/Session/AllowedCommands.swift`, and `StrapSession` checks every message there
before it is written.

| Purpose | Endpoint and bytes |
|---|---|
| Channel version, chunk ACK, list of services | `0016`: `01`; `0017`; `0x0000`: `03` |
| Authentication with a known key | `0x0082`: `04`, `05` |
| MTU, battery, setting the clock | `0x0015`: `01`; `0x0029`: `03`; `0x0047`: `05` |
| Answer to the strap's ping | `0x0015`: `04` |
| Live heart rate | `0x001D`: `04 00`, `04 01`, `04 02`; `0x0048`: `03 00`, `03 01`; as a fallback `2A39`: `15 01 00`, `15 01 01`, `16` |
| Live steps | `0x0016`: `03`, `05 00`, `05 01` |
| Alarms | `0x000F`: `01` version, `09` list, `03 01` add one, `07 01` change one, `05 01` delete one |
| History | `0x004B`: `00`, `01`, `02`, `03 01`; data arrives on `0005` |

Never sent: firmware updates, factory reset, unpairing, power-off, first pairing, and deleting all alarms at once.

## Trying a real strap from a Mac

`scripts/probe.sh <command>` builds `helio-probe` as a small app, because macOS ends a plain command that touches Bluetooth. Without
a command it prints the list.

1. Create `~/.config/helio-monitor/auth_key` with your key in a text editor, then `chmod 600` it. The tool refuses a file that others
   can read. Do not pass the key on the command line.
2. `scripts/probe.sh scan`, then `scripts/probe.sh info`.
3. `scripts/probe.sh live --seconds 60`.
4. `scripts/probe.sh dump --since 60 --out dumps/a`. Git ignores `dumps/`; the files are your health data, so do not share them.

The output has counts, ages and formats, not measurements, unless you add `--show-values`.
