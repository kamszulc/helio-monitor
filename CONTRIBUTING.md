# Contributing

Thank you for looking. Small, focused changes are the easiest to merge. For something big, open an issue first.

## The most useful things

- **Firmware reports.** Which firmware your Helio Strap has, and what works or does not.
- **Bugs** with steps to repeat them, ideally on sample data.
- **Translations.** Texts live in `.xcstrings` catalogs, see [Two languages](docs/en/ARCHITECTURE.md#two-languages).

## Setup

You need a Mac with Xcode 27. The [README](README.md#try-it-without-a-strap) has the steps; the simulator needs no signing and
no strap. For a real iPhone copy `ios/Config/Local.example.xcconfig` to `ios/Config/Local.xcconfig`. Git ignores it, so never
put your team id or bundle id in the shared files.

## Before a pull request

```bash
swift test --package-path Packages/HelioKit   # while you work
scripts/verify.sh                             # before you push
TEST_LANGUAGES="pl en" scripts/verify.sh      # after changing texts or screens
```

`SIM_ID` picks the simulator, for example `SIM_ID=<udid> scripts/verify.sh`. Add a screenshot on sample data when a screen changes.

## Rules that do not bend

1. **No secrets and no real health data** in code, tests, logs, screenshots or issues. Tests use made-up data.
2. **Nothing dangerous goes to the strap.** No firmware, factory reset, unpairing, power-off or pairing commands. A new command
   needs an entry in `AllowedCommands.swift` and in the [list](docs/en/ARCHITECTURE.md#commands-the-app-may-send), with a reason.
3. **Missing is not zero.** An unknown or invalid value is "no data".
4. **Health data stays on the phone.** No analytics, no server, no new network request without a discussion first.
5. **Clean sources.** Protocol code may come from unstrap (MIT) or your own work. Do not copy from Gadgetbridge or other AGPL
   projects, or from code without a license.

## Style

- `xcrun swift-format lint --strict` decides about formatting; `scripts/verify.sh` runs it.
- Calculations are pure functions in `HelioAnalytics` with tests. Views get ready values.
- Every text for the user is in both English and Polish.
- Some launch arguments and older notes are in Polish. English is welcome everywhere.

Your contribution is released under the [MIT license](LICENSE).
