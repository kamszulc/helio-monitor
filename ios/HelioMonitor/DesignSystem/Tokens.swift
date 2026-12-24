import SwiftUI

/// The only place with colours, type, spacing, shape and motion values.
enum DS {
    enum Palette {
        static let background = ColorToken(0x000000)
        /// Cards, and rows of system lists.
        static let surface = ColorToken(0x1C1C1E)
        /// Controls and tracks lying on a card.
        static let surfaceRaised = ColorToken(0x36363A)
        /// Between the rows of a card, and the grid of a chart.
        static let line = ColorToken(0x38383B)
        static let text = ColorToken(0xFFFFFF)
        static let textSecondary = ColorToken(0xA9A9B1)
        /// The usual range behind a line, the same for every measure.
        static let norm = ColorToken(0x303034)

        static let recovery = ColorToken(0xFFB340)
        static let sleep = ColorToken(0x8E8CFF)
        static let hrv = ColorToken(0x5DE0C5)
        static let heartRate = ColorToken(0xFF6482)
        static let stress = ColorToken(0xE58CF0)
        static let spo2 = ColorToken(0x5C9DFF)
        static let skinTemperature = ColorToken(0xFF9F5A)
        static let respiration = ColorToken(0x70C8FF)
        static let steps = ColorToken(0xC2E65C)
        /// Scores that are no measure; the sleep score is `sleep` and the load focus is `workout`.
        static let readiness = ColorToken(0x6FDD78)
        static let energy = ColorToken(0x34D3E8)
        static let vo2Max = ColorToken(0xBBA4FF)

        static let stageAwake = ColorToken(0xFF8A66)
        static let stageREM = ColorToken(0x7FD0FF)
        static let stageLight = ColorToken(0x6E7BFF)
        /// Lighter than in the mock-up (#4A3FC4), which has only 2.3:1 on a card.
        static let stageDeep = ColorToken(0x6153DE)
        /// Joins two stages that follow each other.
        static let stageLink = ColorToken(0x66666E)

        /// Time of a workout.
        static let workout = ColorToken(0xFFE04D)
        /// Kinds of workouts. Between the hues of the zones and a little darker, so that no kind looks like a zone.
        static let kindBJJ = ColorToken(0xA974FF)
        static let kindGym = ColorToken(0x58C322)
        static let kindHome = ColorToken(0xB07A52)
        static let kindRunning = ColorToken(0x4C86FF)
        static let kindCycling = ColorToken(0xF56AE0)
        static let kindOther = ColorToken(0xB9BDC6)
        /// The "Opaska" tab: states of the strap, its battery and its data. The words always stand next to them.
        static let stateGood = readiness
        static let stateBusy = energy
        static let stateAttention = skinTemperature
        static let stateLow = heartRate
        static let stateOff = kindOther
        /// Groups of settings, each with a symbol of its own colour.
        static let groupAlarms = recovery
        static let groupPlaces = spo2
        static let groupImport = sleep
        static let groupProfile = vo2Max
        static let groupKey = workout
        static let groupReminder = stress
        static let groupLog = respiration
        static let groupDemo = hrv
        static let groupPlain = kindOther
        static let destructive = heartRate
        /// From the easiest to the hardest.
        static let zones = [respiration, hrv, workout, skinTemperature, heartRate]
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        /// Between cards.
        static let cards: CGFloat = 10
        static let m: CGFloat = 12
        /// Inside a card.
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        /// Side margin of every screen.
        static let screen: CGFloat = 16
    }

    enum Radius {
        static let card: CGFloat = 22
        /// Blocks and bars inside charts.
        static let mark: CGFloat = 5
        static let zone: CGFloat = 14
        /// Coloured square under the symbol of a settings row.
        static let tile: CGFloat = 8
    }

    enum Size {
        static let touch: CGFloat = 44
        static let hairline: CGFloat = 1
        static let dot: CGFloat = 12
        static let symbol: CGFloat = 24
        /// Symbol of a measure on the first screen.
        static let emblem: CGFloat = 60
        static let emblemMax: CGFloat = 104
        /// Coloured square of a settings row, its limit at accessibility text sizes and its symbol.
        static let tile: CGFloat = 30
        static let tileMax: CGFloat = 52
        static let tileSymbolShare: CGFloat = 0.55

        /// Symbol of a kind of workout in a list, and its limit at accessibility text sizes.
        static let kindEmblem: CGFloat = 36
        static let kindEmblemMax: CGFloat = 60
        static let kindSymbolShare: CGFloat = 0.45

        /// The recovery score, and the heart rate before a workout.
        static let heroNumber: CGFloat = 66
        /// Upper limits at accessibility text sizes.
        static let heroNumberMax: CGFloat = 104
        /// The heart rate during a workout, read at arm's length.
        static let pulseNumber: CGFloat = 116
        static let pulseNumberMax: CGFloat = 136
        static let workoutTime: CGFloat = 58
        static let workoutTimeMax: CGFloat = 72
        /// Ten hours still take one line.
        static let workoutTimeScale: CGFloat = 0.5
        static let nightNumber: CGFloat = 42
        static let nightNumberMax: CGFloat = 60

        /// Scores of the last days on the recovery card: 100 is as high as this.
        static let scoreBars: CGFloat = 92
        static let scoreBarWidth: CGFloat = 14
        static let scoreBarGap: CGFloat = 6
        /// Influence of one contributor on the recovery score.
        static let impactWidth: CGFloat = 96
        static let impactBar: CGFloat = 6

        /// A line without axes, inside a card.
        static let trace: CGFloat = 46
        static let traceWidth: CGFloat = 158
        static let chart: CGFloat = 220
        /// Bars of the workouts of a period, under their totals.
        static let periodChart: CGFloat = 120
        static let chartLine: CGFloat = 2.5
        static let tracePoint: CGFloat = 8
        /// Areas, as Charts takes them: 6 and 12 pt across.
        static let chartPoint: CGFloat = 28
        static let chartPointChosen: CGFloat = 113
        /// One lane of the night, and the share of it taken by its block.
        static let stageLane: CGFloat = 34
        static let stageBlock: Double = 0.7
        static let stageLink: CGFloat = 1.5
        /// The longest night in the strip of nights.
        static let nightBar: CGFloat = 70
        static let nightBarWidth: CGFloat = 24
        /// The current zone is this many times as wide as the others.
        static let zoneCurrent: CGFloat = 2.6
    }

    enum Opacity {
        /// Earlier days, other zones: what must not compete with today.
        static let context: Double = 0.45
        /// A control or card while it is pressed.
        static let pressed: Double = 0.6
        static let disabled: Double = 0.4
    }

    enum Typography {
        static let title = Font.system(.largeTitle, weight: .bold)
        /// Headings of screens parts, verdicts and buttons.
        static let headline = Font.system(.headline)
        /// Symbol and name at the top of a card.
        static let cardTitle = Font.system(.subheadline, weight: .semibold)
        /// Name in a row of a card.
        static let row = Font.system(.callout, weight: .medium)
        static let rowText = Font.system(.callout)
        static let value = numeral(.title2, weight: .semibold)
        static let valueLarge = numeral(.title, weight: .bold)
        static let unit = Font.system(.subheadline, weight: .medium)
        static let label = Font.system(.subheadline)
        static let body = Font.system(.body)
        static let caption = Font.system(.footnote)
        static let chevron = Font.system(.footnote, weight: .semibold)

        /// Measured numbers have digits of equal width, so they do not jump when they change.
        static func numeral(_ style: Font.TextStyle, weight: Font.Weight) -> Font {
            Font.system(style, weight: weight).monospacedDigit()
        }

        /// Of a `KindEmblem`, whose size the caller scales.
        static func kindSymbol(_ size: CGFloat) -> Font { Font.system(size: size, weight: .semibold) }

        /// The one large number of a card or screen, scaled by the caller.
        static func display(_ size: CGFloat, limit: CGFloat, weight: Font.Weight = .bold) -> Font {
            Font.system(size: min(size, limit), weight: weight).monospacedDigit()
        }
    }

    enum Motion {
        /// The one authored moment: bars growing to their height when a screen opens.
        static let grow = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.7)
        /// Value and state changes.
        static let change = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.25)
        static let press = Animation.easeOut(duration: 0.15)
        /// One half of the slow pulse of `LoadingText`.
        static let breathe = Animation.easeInOut(duration: 1.1)
    }
}

/// An sRGB colour that can also tell its contrast, so tests can check the palette.
struct ColorToken: ShapeStyle, Equatable, Sendable {
    let hex: UInt32

    init(_ hex: UInt32) {
        self.hex = hex
    }

    var color: Color {
        Color(.sRGB, red: channel(16), green: channel(8), blue: channel(0))
    }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        color.resolve(in: environment)
    }

    /// WCAG 2 contrast ratio, 1...21.
    func contrast(with other: ColorToken) -> Double {
        let pair = [luminance, other.luminance].sorted()
        return (pair[1] + 0.05) / (pair[0] + 0.05)
    }

    private var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(channel(16)) + 0.7152 * linear(channel(8)) + 0.0722 * linear(channel(0))
    }

    private func channel(_ shift: UInt32) -> Double {
        Double((hex >> shift) & 0xFF) / 255
    }
}
