import Foundation
import HelioProtocol
import Testing
import UIKit

@testable import HelioMonitor

@Test func textContrastIsAtLeast4And5() {
    let backgrounds = [DS.Palette.background, DS.Palette.surface, DS.Palette.surfaceRaised, DS.Palette.norm]
    for background in backgrounds {
        #expect(DS.Palette.text.contrast(with: background) >= 4.5)
        #expect(DS.Palette.textSecondary.contrast(with: background) >= 4.5)
    }
    for measure in Measure.allCases {
        #expect(measure.tint.contrast(with: DS.Palette.surface) >= 4.5, "\(measure)")
    }
    // Text of a button or a zone lying on its colour.
    for fill in DS.Palette.zones + [DS.Palette.text] {
        #expect(DS.Palette.background.contrast(with: fill) >= 4.5)
    }
    // Marks of the stages carry a meaning, but no text.
    for stage in [DS.Palette.stageAwake, DS.Palette.stageREM, DS.Palette.stageLight, DS.Palette.stageDeep] {
        #expect(stage.contrast(with: DS.Palette.surface) >= 3)
    }
    #expect(DS.Palette.workout.contrast(with: DS.Palette.surface) >= 4.5)
    for kind in [WorkoutKind?.none] + WorkoutKind.allCases {
        #expect(kind.ink.contrast(with: kind.fill) >= 4.5, "\(kind.title)")
        if kind != nil { #expect(kind.fill.contrast(with: DS.Palette.surface) >= 4.5, "\(kind.title)") }
    }
    // Reference pair, so a broken formula cannot pass everything.
    #expect(abs(ColorToken(0xFFFFFF).contrast(with: ColorToken(0x000000)) - 21) < 0.01)
}

@Test func coloursOfTheStrapTabAreReadable() {
    let palette = DS.Palette.self
    let tints = [
        palette.stateGood, palette.stateBusy, palette.stateAttention, palette.stateLow, palette.stateOff,
        palette.groupAlarms, palette.groupPlaces, palette.groupProfile, palette.groupKey, palette.groupReminder,
        palette.groupLog, palette.groupDemo, palette.groupPlain, palette.destructive,
    ]
    for tint in tints {
        // The black symbol on the square, and the square or the word on a card.
        #expect(palette.background.contrast(with: tint) >= 4.5)
        #expect(tint.contrast(with: palette.surface) >= 4.5)
    }
}

@Test func strapTones() {
    #expect(StrapTone.connection(isConnected: true, isBusy: false, hasProblem: false) == .good)
    #expect(StrapTone.connection(isConnected: true, isBusy: true, hasProblem: false) == .busy)
    #expect(StrapTone.connection(isConnected: false, isBusy: false, hasProblem: true) == .attention)
    #expect(StrapTone.connection(isConnected: false, isBusy: false, hasProblem: false) == .off)
    #expect(StrapTone.battery(nil, isCharging: false) == .off)
    #expect(
        [40, 39, 20, 19].map { StrapTone.battery($0, isCharging: false) } == [.good, .attention, .attention, .low])
    #expect(StrapTone.battery(5, isCharging: true) == .good)
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(StrapTone.freshness(lastSync: nil, now: now) == .off)
    #expect(StrapTone.freshness(lastSync: now - SyncReminder.delay, now: now) == .good)
    #expect(StrapTone.freshness(lastSync: now - SyncReminder.delay - 1, now: now) == .attention)
}

@Test func kindsOfWorkoutsDifferWithoutColour() {
    let kinds = [WorkoutKind?.none] + WorkoutKind.allCases
    #expect(Set(kinds.map(\.title)).count == kinds.count)
    #expect(Set(kinds.map(\.symbol)).count == kinds.count)
    #expect(Set(kinds.map(\.fill.hex)).count == kinds.count)
    #expect(kinds.allSatisfy { UIImage(systemName: $0.symbol) != nil })
    #expect(Set(WorkoutKind.allCases.map(\.tint.hex)).isDisjoint(with: DS.Palette.zones.map(\.hex)))
}

@Test(.language(.polish)) func missingReadingIsNeverZero() {
    for measure in Measure.allCases {
        #expect(measure.accessibilityText(for: nil) == "\(measure.title), brak danych")
    }
}

@Test func normStatus() {
    #expect(NormReading(value: 40, range: 41...55).status == .below)
    #expect(NormReading(value: 41, range: 41...55).status == .within)
    #expect(NormReading(value: 56, range: 41...55).status == .above)
    #expect(NormReading(value: 5, range: 5...5).status == .within)
}

@MainActor @Test func chartBreaksLineOnMissingValues() {
    let points = [1, nil, 2, 3, nil].enumerated().map { index, value in
        TrendPoint(date: Date(timeIntervalSince1970: Double(index)), value: value)
    }
    let segments = TrendChart(measure: .hrv, points: points).segments
    #expect(segments.map { $0.map(\.value) } == [[1], [2, 3]])
}

/// Colours, spacing and font sizes may be written only in Tokens.swift.
@Test func viewsUseOnlyTokens() throws {
    let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "HelioMonitor")
    let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Tokens.swift" }
    #expect(files.count > 5)
    let forbidden =
        /ColorToken\(0x|Color\(\.?(?:red|sRGB|hue)|Color\.(?:red|green|blue|orange|yellow|purple|pink|gray|white|black)|\.system\(size:|\.padding\((?:\.\w+, *)?[1-9]|spacing: *[1-9]|cornerRadius: *[1-9]|duration:/
    for file in files {
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(source.firstMatch(of: forbidden) == nil, "\(file.lastPathComponent)")
    }
}
