import Foundation
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI
import Testing

@testable import HelioMonitor

/// Made up, in the middle of the sea.
private let sea = Coordinate(latitude: 10, longitude: -40)
private let start = 1_796_900_400

@MainActor private final class FakeLocation: LocationSource {
    var access: LocationAccess
    var isPrecise = true
    var onVisit: (Stay) -> Void = { _ in }
    var reading: Stay?
    private(set) var isWatching = false
    private(set) var questions: [LocationAccess] = []
    private(set) var readCount = 0

    init(_ access: LocationAccess = .whenInUse) { self.access = access }

    func askWhenInUse() {
        questions.append(.whenInUse)
        access = .denied
    }
    func askAlways() { questions.append(.always) }
    func read() async -> Stay? {
        readCount += 1
        return reading
    }
    func watchVisits(_ isOn: Bool) { isWatching = isOn }
}

private actor FakeLookup: AddressLookup {
    private var isOnline = false

    func goOnline() { isOnline = true }
    func point(at address: String) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate) {
        guard isOnline else { throw .unavailable }
        return (address, sea)
    }
    func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String { throw .notFound }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PlaceTests {
    private let database: HelioDatabase
    private let location = FakeLocation()
    private let lookup = FakeLookup()
    private let defaults: UserDefaults
    private let gym = WorkoutPlace(name: "Klub", kind: .gym, coordinate: sea, isNotFound: true)

    init() throws {
        database = try HelioDatabase()
        defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
    }

    private func model(internet: AsyncStream<Void> = AsyncStream { _ in }) -> PlacesModel {
        PlacesModel(
            location: location, lookup: lookup, database: { [database] in database }, defaults: defaults,
            now: { Date(timeIntervalSince1970: Double(start + 7200)) }, internet: { internet })
    }

    private func reading(accuracy: Double = 10) -> Stay {
        Stay(coordinate: sea, accuracy: accuracy, arrival: start, departure: start)
    }

    private func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
        for _ in 0..<1_000 {
            if try await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func anAddressWaitsForTheInternet() async throws {
        let (internet, arrival) = AsyncStream<Void>.makeStream()
        let model = model(internet: internet)
        await model.start()
        #expect(await model.save(WorkoutPlace(name: "Klub", kind: .bjj, address: "Zmyślona 1")))
        #expect(await eventually { !model.isLookingUp && model.places?.first?.lookup == .waitingForPoint })

        await lookup.goOnline()
        arrival.yield()
        #expect(await eventually { model.places?.first?.lookup == .done })
        #expect(model.places?.first?.coordinate == sea)
    }

    @Test func aWorkoutAtAPlaceGetsItsKindAtTheStart() async throws {
        try await database.save(gym)
        location.reading = reading()
        let model = model()
        let recorder = WorkoutRecorder(
            feed: StrapService(defaults: defaults), database: { [database] in database },
            now: { Date(timeIntervalSince1970: Double(start)) }, kindHere: { await model.kindHere() })
        await recorder.start()
        #expect(await eventually { recorder.kind == WorkoutKindLabel(.gym, .place) })
        #expect(try await database.stays().count == 1)
        await recorder.setKind(.bjj)
        #expect(recorder.kind == WorkoutKindLabel(.bjj, .manual))
    }

    @Test func thePositionIsNotReadWithoutNeed() async throws {
        #expect(await model().kindHere() == nil)
        try await database.save(gym)
        location.access = .denied
        #expect(await model().kindHere() == nil)
        location.access = .notAsked
        #expect(await model().kindHere() == nil)
        #expect(location.readCount == 0)
        #expect(location.questions.isEmpty)
        #expect(try await database.stays().isEmpty)
    }

    @Test func whereTheUserIs() async {
        let model = model()
        #expect(await model.here() == .unknown)
        location.reading = reading(accuracy: 400)
        #expect(await model.here() == .unknown)
        location.reading = reading()
        #expect(await model.here() == .found(sea, accuracy: 10))
        location.isPrecise = false
        #expect(await model.here() == .imprecise)
        location.access = .denied
        #expect(await model.here() == .denied)
    }

    /// Said also before there is any place.
    @Test(.language(.polish)) func onlySettingsCanHelp() {
        let model = model()
        #expect(model.trouble == nil)
        location.isPrecise = false
        #expect(model.trouble?.contains("dokładną") == true)
        location.access = .notAsked
        #expect(model.trouble == nil)
        location.access = .denied
        #expect(model.trouble?.contains("Bez zgody") == true)
    }

    @Test func aVisitNamesATrainingOfTheStrap() async throws {
        let summary = WorkoutSummary(
            startTime: start, utcOffset: 3600, sportType: WorkoutSport.detectedActivity, sportSubtype: nil,
            totalSeconds: 3600, exerciseSeconds: nil, calories: nil, averageHeartRate: 130, maximumHeartRate: 160,
            minimumHeartRate: 90, aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil, trainingLoad: nil,
            vo2Max: nil, steps: nil)
        try await database.save(
            .success(StrapWorkout(summary: summary, detail: nil, detailRetryCursor: nil)), nextCursor: start + 1)
        try await database.save(gym)
        location.access = .always
        let model = model()
        await model.start()
        #expect(!location.isWatching)
        #expect(model.setVisits(true))
        #expect(location.isWatching)

        location.onVisit(Stay(coordinate: sea, accuracy: 40, arrival: start - 300, departure: start + 4000))
        let day = CalendarDay(epochSeconds: start, timeZone: .gmt)
        #expect(
            try await eventually {
                try await database.strapTrainings(in: day...day).trainings.first?.kind == WorkoutKindLabel(.gym, .place)
            })

        // The next launch goes on by itself, until the last place is gone.
        let next = self.model()
        await next.start()
        #expect(location.isWatching)
        #expect(await next.delete(gym))
        #expect(!location.isWatching)
    }

    @Test func alwaysIsAskedForOnlyOnce() {
        let model = model()
        #expect(model.setVisits(true))
        #expect(!model.isWatchingVisits)
        #expect(!model.setVisits(true))
        #expect(location.questions == [.always])
        location.access = .always
        #expect(model.isWatchingVisits)
        #expect(model.setVisits(false))
        #expect(!location.isWatching)
    }

    @Test func timesOfAVisitThatIOSDoesNotKnow() {
        let date = Date(timeIntervalSince1970: 1000)
        #expect(Stay(coordinate: sea, accuracy: 5, from: .distantPast, to: date) == nil)
        #expect(Stay(coordinate: sea, accuracy: 5, from: date, to: .distantFuture)?.departure == nil)
        #expect(Stay(coordinate: sea, accuracy: 5, from: date, to: date + 60)?.departure == 1060)
    }

    @Test func theFormOfAPlace() throws {
        var draft = PlaceDraft()
        #expect(draft.place == nil)
        draft.address = " Zmyślona 1 "
        #expect(draft.place == nil)
        draft.kind = .bjj
        #expect(draft.place?.address == "Zmyślona 1")
        #expect(draft.place?.lookup == .waitingForPoint)
        draft.use(sea, accuracy: 12)
        #expect(draft.place?.lookup == .waitingForAddress)

        // Another name keeps the point, another address needs a new one.
        let stored = WorkoutPlace(name: "A", kind: .gym, address: "Zmyślona 1", coordinate: sea)
        draft = PlaceDraft(stored)
        #expect(!draft.isChanged)
        draft.name = "B"
        #expect(draft.place?.coordinate == sea)
        draft.address = "Zmyślona 2"
        #expect(draft.place?.coordinate == nil)
        draft.address = "Zmyślona 1"
        #expect(draft.place?.coordinate == sea)
        #expect(!PlaceDraft(gym).isChanged)
    }

    @Test(.language(.polish)) func theFormOfHours() throws {
        var draft = HourRuleDraft()
        #expect(draft.rule == nil)
        draft.kind = .gym
        #expect(draft.rule?.name == "")
        draft.end = draft.start
        #expect(draft.rule == nil)
        (draft.start, draft.end, draft.name) = (23 * 60 + 5, 30, " Hala ")
        let rule = try #require(draft.rule)
        #expect(rule.hours == "23:05–0:30")
        #expect(rule.subtitle == "Siłownia, Hala")
        #expect(!HourRuleDraft(rule).isChanged)
    }

    @Test func hoursAndThePartnerAreSaved() async throws {
        let model = model()
        await model.start()
        #expect(model.hours.isEmpty && model.partner == nil)
        let rule = HourRule(start: 300, end: 360, kind: .gym)
        #expect(await model.save(rule))
        #expect(model.hours == [rule])
        let version = model.labelVersion
        #expect(await model.setPartner(" Ania "))
        #expect(model.partner == "Ania")
        #expect(model.labelVersion > version)
        #expect(await model.setPartner(""))
        #expect(model.partner == nil)
        #expect(await model.delete(rule))
        #expect(model.hours.isEmpty)
    }

    @Test func onlyAMissingAddressIsFinal() {
        #expect(AppleAddressLookup.reason(URLError(.notConnectedToInternet)) == .unavailable)
        #expect(AppleAddressLookup.reason(AddressLookupError.notFound) == .notFound)
        #expect(AppleAddressLookup.reason(NSError(domain: "MKErrorDomain", code: 4)) == .notFound)
        #expect(AppleAddressLookup.reason(NSError(domain: "MKErrorDomain", code: 3)) == .unavailable)
    }
}
