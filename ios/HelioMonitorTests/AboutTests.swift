import Foundation
import Testing

@testable import HelioMonitor

@Test func licencesComeWithTheirWholeText() throws {
    for license in License.allCases {
        let text = try #require(license.text, "\(license)")
        #expect(text.contains("Copyright (c)") || text.contains("Copyright (C)"))
        #expect(text.contains("THE SOFTWARE IS PROVIDED \"AS IS\""))
    }
}

@Test(.language(.polish)) func wordsForTheScreenAndForVoiceOver() {
    #expect(Wording.spoken("zwykle 41–55 ms") == "zwykle 41 do 55 ms")
    #expect(Wording.capitalized("środa, 23 grudnia") == "Środa, 23 grudnia")
    #expect(Wording.axis(-10) == "−10")
    #expect(MeasureReading.skinTemperatureChange(0, spread: 0.3).parts.first?.number == "±0,0")
}
