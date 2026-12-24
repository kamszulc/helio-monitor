import Foundation
import HelioStore
import Testing

@testable import HelioMonitor

@Test(.language(.polish)) func keyEntryHelpsWithoutShowingTheText() {
    // Made up: the same byte sixteen times.
    let text = String(repeating: "a1", count: 16)
    #expect(KeyEntry(text: text).key != nil)
    #expect(KeyEntry(text: " 0x\(text)\n").key != nil)
    #expect(KeyEntry(text: "").key == nil)
    #expect(KeyEntry(text: String(text.dropLast(2))).hint == "Wpisano 30 z 32 znaków.")
    #expect(KeyEntry(text: "zz").hint.contains("tylko cyfry"))
    #expect(KeyEntry(text: text).hint == "Klucz ma właściwą długość.")
    let entry = KeyEntry(text: text)
    var dumped = ""
    dump(entry, to: &dumped)
    for shown in ["\(entry)", String(reflecting: entry), dumped] { #expect(!shown.contains("a1a1")) }
}

@Test(.language(.polish)) func profileDraftReadsPolishNumbers() throws {
    let now = Date(timeIntervalSince1970: 1_796_892_060)
    var draft = ProfileDraft(UserProfile(sleepNeedMinutes: 450), now: now)
    #expect(draft.profile == UserProfile(sleepNeedMinutes: 450))
    draft[.birthYear] = "1990"
    draft[.weight] = "78,5"
    draft[.height] = " 180 "
    draft.sex = .male
    let profile = try #require(draft.profile)
    #expect(
        profile
            == UserProfile(
                birthYear: 1990, sex: .male, heightCentimetres: 180, weightKilograms: 78.5, sleepNeedMinutes: 450))
    // Written back the way it was typed.
    #expect(ProfileDraft(profile, now: now)[.weight] == "78,5")
    #expect(ProfileDraft(profile, now: now).profile == profile)
}

@Test func profileDraftRefusesImpossibleNumbers() {
    let now = Date(timeIntervalSince1970: 1_796_892_060)
    for (field, text) in [
        (ProfileDraft.Field.birthYear, "36"), (.birthYear, "2026"), (.height, "1,80"), (.weight, "abc"),
        (.maximumHeartRate, "0"), (.maximumHeartRate, "185,5"),
    ] {
        var draft = ProfileDraft(now: now)
        draft[field] = text
        #expect(draft.error(in: field) != nil, "\(field) \(text)")
        #expect(draft.profile == nil)
    }
}
