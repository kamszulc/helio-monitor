import HelioAnalytics
import Testing

@testable import HelioMonitor

/// Scores of 0-100 are written "62%" and read "62 procent".
@MainActor
struct PercentTests {
    @Test(.language(.polish)) func scoresAreWrittenWithoutASpace() {
        let reading = MeasureReading.percent(62)
        #expect(reading.parts == [.init(number: "62", unit: "%")])
        #expect(reading.spoken == "62 procent")
        #expect(Indicator.score(62) == reading)
        #expect(Wording.percent(62) == "62%")
        #expect(Measure.recovery.text(62) == "62%")
        #expect(Measure.stress.text(41) == "41%")
        #expect(Measure.stress.text(30...45) == "30–45%")
        #expect(Measure.recovery.reading(62).spoken == "62 procent")
        #expect(Measure.stress.reading(41).spoken == "41 procent")
    }

    @Test(.language(.polish)) func trendsWriteScoresTheSameWay() {
        for kind in [TrendKind.recovery, .readiness, .energy, .sleepScore, .stress] {
            #expect(kind.text(62) == "62%")
            #expect(kind.reading(62).spoken == "62 procent")
            #expect(kind.text(55...70) == "55–70%")
        }
        #expect(TrendKind.load.text(62) == "62")
        #expect(TrendKind.form.text(3) == "+3")
        #expect(TrendKind.readiness.isScore && !TrendKind.stress.isScore)
    }

    @Test(.language(.polish)) func aMissingScoreIsNeverZeroPercent() {
        let spoken = Measure.recovery.accessibilityText(for: nil)
        #expect(spoken == "Regeneracja, brak danych")
        #expect(!spoken.contains("0"))
        let card = RecoveryCard(state: .missing(reason: "Powód."), history: [])
        #expect(!card.accessibilityText.contains("procent"))
    }

    @Test(.language(.polish)) func theCsvKeepsItsColumns() {
        #expect(TrendKind.recovery.column == "Regeneracja [0-100]")
        #expect(TrendKind.recovery.exported(62) == 62)
    }
}
