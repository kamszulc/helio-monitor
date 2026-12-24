<h1 align="center">Helio Monitor</h1>

<p align="center">
  <b>A native iPhone app that reads the Amazfit Helio Strap directly over Bluetooth<br>and keeps every measurement on your phone.</b>
</p>

<p align="center">
  <a href="#try-it-without-a-strap">Try it without a strap</a> ·
  <a href="#use-it-with-your-strap">Use it with your strap</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="README.pl.md">Polski</a>
</p>

<p align="center">
  <img src="docs/images/banner.webp" width="100%" alt="Helio Monitor on three iPhones: last night's sleep stages, today's recovery of 88%, and a workout in heart rate zone 5">
</p>

Recovery, sleep stages, HRV, training readiness and live heart rate zones, from the strap on your wrist to the phone in
your pocket. No server, no analytics, no subscription. Every score shows what went into it.

> [!NOTE]
> An unofficial, independent project. It is not affiliated with or endorsed by Amazfit or Zepp Health, and it is
> **not a medical device**.

## Why

The Helio Strap measures a lot, but out of the box your data goes through the Zepp app and a Zepp account. Helio Monitor
talks to the strap itself, so you can:

- **keep your data.** The strap forgets heart rate per second after about 3 days. The app saves what it reads to a local
  database, with no time limit, and exports it as CSV.
- **see the reason, not just the number.** Each score opens its chart, its parts and "How we calculate it". The formulas
  are [written down](docs/en/SCORES.md), and you can change them.
- **trust the gaps.** Missing data is shown as "No data", never as 0. Recovery waits until it has 7 valid nights to
  compare with.

## What you get

<table>
  <tr>
    <td width="33%"><img src="docs/images/today.webp" alt="Today: recovery 88%, training readiness 70%, body battery 88%"></td>
    <td width="33%"><img src="docs/images/sleep.webp" alt="Sleep: a chart of the night's stages with minutes and percentages"></td>
    <td width="33%"><img src="docs/images/workout.webp" alt="Workout: 166 bpm live, zone 5, with the time spent in each zone"></td>
  </tr>
  <tr>
    <td><b>Today.</b> Recovery, training readiness and body battery first, then sleep, HRV, resting heart rate, stress, SpO₂, skin temperature, breathing and steps.</td>
    <td><b>Sleep.</b> Stages, sleep score, vitals of the night, naps, and every earlier night in a calendar.</td>
    <td><b>Workout.</b> Live heart rate in five zones, recorded on the phone, next to the workouts the strap detected.</td>
  </tr>
  <tr>
    <td><img src="docs/images/readiness.webp" alt="Training readiness: today's 70%, a chart of 30 days and the parts of the score"></td>
    <td><img src="docs/images/trends.webp" alt="Trends: a month of recovery, training readiness and body battery with averages"></td>
    <td><img src="docs/images/hrv.webp" alt="HRV for a month, drawn over the band of your usual range"></td>
  </tr>
  <tr>
    <td><b>The why.</b> What raised or lowered today's score, and how it is calculated.</td>
    <td><b>Trends.</b> Every measure by week, month or year, compared with the period before.</td>
    <td><b>Your usual range.</b> A value is judged against your own past, not against an average person.</td>
  </tr>
</table>

<sub>All screenshots show made-up sample data. The app is dark by design.</sub>

Also inside:

- **Background sync**, about once an hour while the strap is in range and iOS allows it
- **Workout types** set by hand, by the sport chosen on the strap, or by places you add yourself
- **Load focus, fitness balance and VO₂max**, the slow measures of your training
- **CSV export** of raw readings and daily results, and **import** of older history from a Zepp account export
- **Strap alarms**: add, change and delete them from the phone
- **English and Polish**, Dynamic Type, VoiceOver and Reduce Motion

## Privacy

| What | Where it goes |
|---|---|
| **Health data** | Stays in a database on your iPhone. It is never uploaded, and it is left out of iCloud Backup. |
| **Strap key** | Stays in the iPhone's keychain, on that device only. |
| **Network** | One use only: Apple's address lookup, for the workout places you add. It gets the address or the point of the place, nothing else. Add no places, and nothing is looked up. |
| **Location** | Optional. One reading at the start of a workout, or visits noticed by iOS, to recognize your places. No routes. |
| **Accounts and analytics** | None. The app never asks for your Zepp password. |

The strap is treated with care too. Everything the app may send is on a
[closed list](docs/en/ARCHITECTURE.md#commands-the-app-may-send), checked in one place before each write. Firmware updates,
factory reset, unpairing and power-off are not on it.

## Try it without a strap

You need a Mac with Xcode 27 (built and tested with 27.3) and an iPhone simulator with iOS 26 or newer. No Apple
developer account.

```bash
git clone https://github.com/kamszulc/helio-monitor.git
cd helio-monitor
open ios/HelioMonitor.xcodeproj
```

1. Wait until Xcode has fetched the one dependency, GRDB.
2. Pick an iPhone simulator and press **Run** (⌘R).
3. On the first screen tap **Try it with sample data**.

The bar at the top switches between scenarios: a good night, a poor one, the first day, missing data, two years of history.

## Use it with your strap

You need an iPhone with iOS 26 or newer, a Helio Strap that was paired with the Zepp app once, and an Apple ID in Xcode.

1. **Get the strap's auth key.** Zepp creates it during pairing. The
   [Gadgetbridge guide](https://gadgetbridge.org/basics/pairing/huami-xiaomi-server/) explains how to read it on a computer.
   The key is 32 characters, digits and letters a to f. Treat it like a password.
2. **Set up signing.** Copy the example file and put in your own bundle id and team id. Git ignores the copy.

   ```bash
   cp ios/Config/Local.example.xcconfig ios/Config/Local.xcconfig
   open -e ios/Config/Local.xcconfig
   ```

3. **Run it on your iPhone.** Open `ios/HelioMonitor.xcodeproj`, choose your iPhone and press ⌘R. iOS may ask you to turn
   on Developer Mode and to trust your certificate.
4. **Close Zepp on all your devices,** put the strap on and tap **Set up the strap**. The app asks for the key, finds the strap
   and loads its history, which can take a few minutes.

After that, let it sync at least once a day: the strap keeps some measurements for only about 3 days.

> [!IMPORTANT]
> Pairing the strap again or resetting it changes the key. Never post your key in an issue or a screenshot.

## Status

The app is young, so here is what is known and what is not:

| Part | What we know |
|---|---|
| Connection, authentication, history sync, live heart rate | Work with a real strap, firmware 3.27.0.1, from a Mac and an iPhone |
| Strap alarms | Tested only against a simulated strap |
| Import from a Zepp export | Written from public descriptions of the format, not yet tried on a real export |
| Other firmware versions, other Amazfit devices | Not tested |
| App Store or TestFlight | Not available, build it from source |

If you have a Helio Strap, a [short report](https://github.com/kamszulc/helio-monitor/issues/new/choose) of what works on
your firmware is one of the most useful things you can send.

## How it works

```mermaid
flowchart TD
    strap(["Helio Strap"]) <-->|"Bluetooth LE"| ble["HelioBLE<br/>CoreBluetooth"]
    subgraph phone ["On your iPhone"]
        ble <--> protocol["HelioProtocol<br/>encryption, session, parsers"]
        protocol --> sync["HelioSync<br/>history, resume points"]
        sync --> store[("HelioStore<br/>SQLite")]
        store --> analytics["HelioAnalytics<br/>recovery, sleep, load"]
        analytics --> ui["SwiftUI app"]
        protocol -->|"live heart rate"| ui
    end
```

The app is SwiftUI. Everything below the screens is a Swift package without UI, [`HelioKit`](Packages/HelioKit), which is
tested on a Mac in seconds against a simulated strap. The only external library is GRDB.

- [Architecture](docs/en/ARCHITECTURE.md): modules, sync, background work, what the strap keeps, commands
- [Scores](docs/en/SCORES.md): how recovery, readiness, body battery and the rest are calculated
- [Protocol notes](third_party/unstrap/docs/protocol) from the unstrap project

There is also a command line tool for the Mac, `helio-probe`, which talks to a real strap without an iPhone. Run
`scripts/probe.sh` to see its commands.

## Tests

```bash
swift test --package-path Packages/HelioKit   # logic, protocol, database: no simulator needed
scripts/verify.sh                             # everything: package, app build and tests, formatting, key scan
```

## Contributing

Bug reports, firmware reports, translations and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) has the few
rules, and [SECURITY.md](SECURITY.md) says how to report a vulnerability.

## FAQ

<details>
<summary><b>Do I still need the Zepp app?</b></summary>

For the first pairing and for firmware updates, yes. Day to day, no. The strap talks to one app at a time, so keep Zepp closed
while Helio Monitor syncs.
</details>

<details>
<summary><b>Why do the scores differ from Zepp's?</b></summary>

Zepp does not publish its formulas. Helio Monitor uses its own open ones, and the sleep score comes from the strap when the strap
has one. See [Scores](docs/en/SCORES.md).
</details>

<details>
<summary><b>Why is there no recovery score yet?</b></summary>

Recovery compares last night with your own usual nights, so it needs 7 valid ones first. Until 14 nights it is marked as still
learning.
</details>

<details>
<summary><b>Will it work with another Amazfit watch or band?</b></summary>

It looks for a device named "Amazfit Helio Strap", and nothing else has been tried.
</details>

<details>
<summary><b>Is there an Android version?</b></summary>

Not here. Look at [unstrap](https://github.com/sayed0am/unstrap), the Android app whose protocol work made this one possible.
</details>

<details>
<summary><b>Can it write to Apple Health?</b></summary>

Not yet. CSV export is the way out for now.
</details>

## Credits

- [unstrap](https://github.com/sayed0am/unstrap) (MIT or Apache-2.0) documented the strap's protocol and published its score
  calculations. Parts of this app are a Swift port of its work.
- [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT) is the database.

Full texts: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Amazfit, Zepp and Helio Strap are names of their owners, used
here only to say what the app works with.

## License

[MIT](LICENSE). The results are estimates for your own interest, not medical advice. If a reading worries you, talk to a doctor.
