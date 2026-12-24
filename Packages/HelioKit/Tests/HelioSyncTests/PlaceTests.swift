import Foundation
import Testing

@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

/// Every point is made up, in the middle of the sea.
private let sea = Coordinate(latitude: 10, longitude: -40)

/// `metres` north of `sea`.
private func north(_ metres: Double) -> Coordinate {
    Coordinate(latitude: sea.latitude + metres / 111_195, longitude: sea.longitude)
}

private let begin = 1_796_900_400
private let training = begin..<begin + 3600

private func visit(
    _ metres: Double = 0, from: Int, to: Int?, accuracy: Double = 30
) -> Stay { Stay(coordinate: north(metres), accuracy: accuracy, arrival: from, departure: to) }

private func reading(_ metres: Double = 0, at time: Int = begin, accuracy: Double = 20) -> Stay {
    visit(metres, from: time, to: time, accuracy: accuracy)
}

struct PlaceMatcherTests {
    private let gym = WorkoutPlace(name: "Klub", kind: .gym, coordinate: sea)
    private let home = WorkoutPlace(name: "Dom", kind: .home, coordinate: north(5000))

    private func kind(_ stays: [Stay], now: Int = begin + 7200) -> WorkoutKind? {
        let stored = stays.sorted { $0.arrival < $1.arrival }.enumerated().map {
            StoredStay(id: Int64($0.offset), stay: $0.element, isKept: false)
        }
        return PlaceMatcher([gym, home]).place(during: training, stays: TimedStay.all(stored, now: now))?.kind
    }

    @Test func distance() {
        #expect(abs(sea.distance(to: north(1000)) - 1000) < 1)
        let east = Coordinate(latitude: 60, longitude: 1)
        #expect(abs(Coordinate(latitude: 60, longitude: 0).distance(to: east) - 55_597) < 50)
        #expect(sea.distance(to: sea) == 0)
    }

    @Test func insideAndOutside() {
        let matcher = PlaceMatcher([gym, home])
        #expect(matcher.place(at: north(100), accuracy: 10) == gym)
        // The accuracy widens the circle.
        #expect(matcher.place(at: north(190), accuracy: 50) == gym)
        #expect(matcher.place(at: north(190), accuracy: 30) == nil)
        #expect(matcher.place(at: north(2000), accuracy: 30) == nil)
    }

    @Test func aRoughPositionSaysNothing() {
        #expect(PlaceMatcher([gym]).place(at: sea, accuracy: 151) == nil)
        // iOS says that there is no position with a negative one.
        #expect(PlaceMatcher([gym]).place(at: sea, accuracy: -1) == nil)
    }

    @Test func nearPlacesAreToldApartOnlyWhenItIsClear() {
        let next = WorkoutPlace(kind: .bjj, coordinate: north(250))
        let matcher = PlaceMatcher([gym, next])
        #expect(matcher.place(at: north(125), accuracy: 10) == nil)
        #expect(matcher.place(at: north(20), accuracy: 10) == gym)
        #expect(matcher.place(at: north(20), accuracy: 100) == gym)
        #expect(matcher.place(at: north(20), accuracy: 110) == nil)
        #expect(matcher.place(at: north(240), accuracy: 60) == next)
        // The same is trained at both.
        let second = WorkoutPlace(kind: .gym, coordinate: north(250))
        #expect(PlaceMatcher([gym, second]).place(at: north(125), accuracy: 100)?.kind == .gym)
    }

    @Test func aPlaceWithoutAPointCannotMatch() {
        #expect(PlaceMatcher([WorkoutPlace(kind: .bjj, address: "Zmyślona 1")]).place(at: sea, accuracy: 5) == nil)
    }

    @Test func aVisitHasToCoverHalfOfTheTraining() {
        #expect(kind([visit(from: begin - 600, to: begin + 3700)]) == .gym)
        #expect(kind([visit(from: begin + 1700, to: begin + 9000)]) == .gym)
        #expect(kind([visit(from: begin + 1900, to: begin + 9000)]) == nil)
        #expect(kind([visit(from: begin - 9000, to: begin - 10)]) == nil)
        #expect(kind([]) == nil)
    }

    @Test func aVisitWithoutAnEnd() {
        #expect(kind([visit(from: begin - 600, to: nil)]) == .gym)
        // Still at the beginning of the training as far as anyone knows.
        #expect(kind([visit(from: begin - 600, to: nil)], now: begin + 60) == nil)
        // The next visit ends it, also when iOS never said so.
        #expect(kind([visit(from: begin - 9000, to: nil), visit(5000, from: begin - 60, to: nil)]) == .home)
        // Much too long ago.
        #expect(kind([visit(from: begin - 90_000, to: nil)]) == nil)
    }

    @Test func aReadingAtTheStart() {
        #expect(kind([reading()]) == .gym)
        #expect(kind([reading(at: begin - 200)]) == .gym)
        #expect(kind([reading(at: begin - 400)]) == nil)
        #expect(kind([reading(), reading(5000, at: begin + 60)]) == nil)
        // A run that starts at home is not a workout at home.
        #expect(kind([reading(5000), visit(5000, from: begin - 9000, to: begin + 300)]) == nil)
    }
}

struct PlaceLabelTests {
    private let database: HelioDatabase
    private let gym = WorkoutPlace(name: "Klub", kind: .gym, coordinate: sea)
    private let now = Date(timeIntervalSince1970: Double(begin + 7200))

    init() async throws {
        database = try HelioDatabase()
        try await database.save(gym)
    }

    private func recordOnPhone(at start: Int = begin) async throws {
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: nil, endTime: start + 3600))
    }

    private func recordOnStrap(sport: Int, seconds: Int = 3600) async throws {
        let summary = WorkoutSummary(
            startTime: begin, utcOffset: 3600, sportType: sport, sportSubtype: nil, totalSeconds: seconds,
            exerciseSeconds: nil, calories: 200, averageHeartRate: 130, maximumHeartRate: 160, minimumHeartRate: 90,
            aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil, trainingLoad: nil, vo2Max: nil, steps: nil)
        try await database.save(
            .success(StrapWorkout(summary: summary, detail: nil, detailRetryCursor: nil)), nextCursor: begin + 1)
    }

    private var days: ClosedRange<CalendarDay> {
        CalendarDay(number: begin / 86_400 - 30)...CalendarDay(number: begin / 86_400 + 1)
    }
    private func phoneKind() async throws -> WorkoutKindLabel? {
        .best(try await database.phoneWorkouts(in: days).last?.labels ?? [])
    }
    private func strapKind() async throws -> WorkoutKindLabel? {
        try await database.strapTrainings(in: days).trainings.first?.kind
    }

    @Test func trainingsGetTheKindOfThePlace() async throws {
        try await recordOnPhone()
        try await recordOnStrap(sport: WorkoutSport.detectedActivity)
        try await database.save(visit(from: begin - 600, to: begin + 4000))
        try await database.updateKinds(now: now)
        #expect(try await phoneKind() == WorkoutKindLabel(.gym, .place))
        #expect(try await strapKind() == WorkoutKindLabel(.gym, .place))

        // The place turns out to be something else, then it is deleted.
        var changed = gym
        changed.kind = .bjj
        try await database.save(changed)
        try await database.updateKinds(now: now)
        #expect(try await strapKind() == WorkoutKindLabel(.bjj, .place))
        try await database.deletePlace(gym.id)
        try await database.updateKinds(now: now)
        #expect(try await phoneKind() == nil)
        #expect(try await strapKind() == nil)
    }

    @Test func theUserAndTheSportComeFirst() async throws {
        try await recordOnPhone()
        try await recordOnStrap(sport: 1)
        try await database.setKind(.bjj, source: .manual, of: .phone(begin))
        try await database.save(visit(from: begin - 600, to: begin + 4000))
        try await database.updateKinds(now: now)
        #expect(try await phoneKind() == WorkoutKindLabel(.bjj, .manual))
        #expect(try await strapKind() == WorkoutKindLabel(.running, .sport))
    }

    /// Its steps and heart rate say running, but only the user, the strap or a place can name it.
    @Test func aClearRunWithoutAPlaceHasNoKind() async throws {
        let minutes = (0..<60).map { minute in
            ActivityMinute(
                time: begin + minute * 60, rawMode: 0, intensity: 110, steps: 165, heartRate: 155, rawSleep: [])
        }
        try await database.save(
            ParsedHistory(records: .activity(minutes), nextCursor: begin, skippedRecords: 0, droppedBytes: 0),
            from: HistoryChunk(
                type: .activity, firstRecordTime: HistoryTime(epochSeconds: begin, timeZone: .gmt), payload: []),
            timeZone: .gmt)
        try await recordOnStrap(sport: WorkoutSport.detectedActivity)
        // Far from every place.
        try await database.save(visit(5000, from: begin - 600, to: begin + 4000))
        try await database.updateKinds(now: now)
        #expect(try await database.strapTrainings(in: days).trainings.count == 1)
        #expect(try await strapKind() == nil)
        #expect(try await database.place(during: training, now: now) == nil)

        // Home is a place like any other.
        let home = WorkoutPlace(name: "Dom", kind: .home, coordinate: north(5000))
        try await database.save(home)
        try await database.updateKinds(now: now)
        #expect(try await strapKind() == WorkoutKindLabel(.home, .place))
        #expect(try await database.place(during: training, now: now) == home)
    }

    /// However long ago it was.
    @Test func aChangedPlaceNamesOldTrainings() async throws {
        try await recordOnPhone()
        try await database.save(visit(from: begin - 600, to: begin + 4000))
        try await database.updateKinds(now: now.addingTimeInterval(8 * 86_400))
        var changed = gym
        changed.kind = .bjj
        try await database.save(changed)
        let nextYear = now.addingTimeInterval(400 * 86_400)
        try await database.updateKinds(now: nextYear)
        #expect(try await phoneKind() == WorkoutKindLabel(.bjj, .place))
        #expect(try await database.place(during: training, now: nextYear) == changed)
    }

    /// All of the way: an address, a visit as iOS tells it, a training of the strap and its kind.
    @Test(arguments: [true, false]) func anAddressNamesATraining(isVisitFirst: Bool) async throws {
        struct Lookup: AddressLookup {
            func point(
                at address: String
            ) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate) { (address, north(5000)) }
            func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String { throw .notFound }
        }
        try await database.save(WorkoutPlace(name: "Mata", kind: .bjj, address: "Zmyślona 1"))
        #expect(try await database.lookUpPlaces(with: Lookup()))
        if !isVisitFirst {
            try await recordOnStrap(sport: WorkoutSport.detectedActivity)
            try await database.updateKinds(now: now)
            #expect(try await strapKind() == nil)
        }
        // On arrival, and again after the departure.
        for departure in [nil, begin + 4500] {
            try await database.save(visit(5000, from: begin - 900, to: departure))
        }
        if isVisitFirst { try await recordOnStrap(sport: WorkoutSport.detectedActivity) }
        try await database.updateKinds(now: now)
        #expect(try await strapKind() == WorkoutKindLabel(.bjj, .place))
        #expect(try await database.place(during: training, now: now)?.name == "Mata")
    }

    @Test func aPlaceDoesNotMakeATraining() async throws {
        // Ten minutes are not a training, wherever they were.
        try await recordOnStrap(sport: WorkoutSport.detectedActivity, seconds: 600)
        try await database.save(visit(from: begin - 600, to: begin + 4000))
        try await database.updateKinds(now: now)
        let stored = try await database.strapTrainings(in: days)
        #expect(stored.trainings.isEmpty)
        #expect(stored.hidden.map(\.labels) == [[]])
    }

    @Test func onlyStaysOfTrainingsAreKept() async throws {
        try await recordOnPhone()
        try await database.save(visit(from: begin - 600, to: begin + 4000))
        try await database.save(visit(5000, from: begin + 6000, to: begin + 20_000))
        try await database.updateKinds(now: now)
        #expect(try await database.stays().count == 2)

        let later = now.addingTimeInterval(8 * 86_400)
        try await database.updateKinds(now: later)
        #expect(try await database.stays().map(\.stay.arrival) == [begin - 600])
        #expect(try await database.stays().map(\.isKept) == [true])
        #expect(try await phoneKind() == WorkoutKindLabel(.gym, .place))

        // A label without a stay stays, and a stay without its workout goes.
        try await database.deleteWorkout(phone: begin)
        #expect(try await database.stays().isEmpty)
    }

    @Test func theDepartureReplacesTheArrival() async throws {
        try await database.save(visit(from: begin, to: nil))
        try await database.save(visit(10, from: begin + 60, to: begin + 4000))
        try await database.save(reading(at: begin))
        #expect(try await database.stays().map(\.stay.departure) == [begin, begin + 4000])
        try await database.save(visit(5000, from: begin + 9000, to: nil))
        try await database.save(visit(9000, from: begin + 9900, to: nil))
        #expect(try await database.stays().count == 4)
    }
}

struct PlaceQueueTests {
    /// Knows one address and one point.
    private struct FakeLookup: AddressLookup {
        var isOnline = true

        func point(at address: String) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate) {
            guard isOnline else { throw .unavailable }
            guard address == "zmyslona 1" else { throw .notFound }
            return ("Zmyślona 1, Nigdzie", sea)
        }

        func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String {
            guard isOnline else { throw .unavailable }
            guard coordinate == sea else { throw .notFound }
            return "Zmyślona 1, Nigdzie"
        }
    }

    private let database: HelioDatabase
    private let typed = WorkoutPlace(name: "A", kind: .gym, address: "zmyslona 1")
    private let here = WorkoutPlace(name: "B", kind: .bjj, coordinate: sea)
    private let wrong = WorkoutPlace(name: "C", kind: .home, address: "nie ma takiej")
    private let nameless = WorkoutPlace(name: "D", kind: .home, coordinate: north(900))

    init() async throws {
        database = try HelioDatabase()
        for place in [typed, here, wrong, nameless] { try await database.save(place) }
    }

    @Test func everythingWaitsForTheNetwork() async throws {
        let waiting: [WorkoutPlace.Lookup] = [
            .waitingForPoint, .waitingForAddress, .waitingForPoint, .waitingForAddress,
        ]
        #expect(try await !database.lookUpPlaces(with: FakeLookup(isOnline: false)))
        #expect(try await database.places() == [typed, here, wrong, nameless])
        #expect(try await database.places().map(\.lookup) == waiting)

        #expect(try await database.lookUpPlaces(with: FakeLookup()))
        let places = try await database.places()
        #expect(places.map(\.lookup) == [.done, .done, .addressNotFound, .done])
        #expect(places.map(\.address) == ["Zmyślona 1, Nigdzie", "Zmyślona 1, Nigdzie", "nie ma takiej", nil])
        #expect(places.map(\.coordinate) == [sea, sea, nil, north(900)])
        // Nothing is asked twice.
        #expect(try await !database.lookUpPlaces(with: FakeLookup(isOnline: false)))
    }

    @Test func anAnswerToAnOldQuestionIsNotUsed() async throws {
        var changed = typed
        changed.address = "Inna 2"
        try await database.save(changed)
        #expect(
            try await !database.saveLookup(address: "X", coordinate: sea, isNotFound: false, of: typed))
        #expect(try await database.places().first == changed)
        try await database.eraseAllData()
        #expect(try await database.places().isEmpty)
    }
}
