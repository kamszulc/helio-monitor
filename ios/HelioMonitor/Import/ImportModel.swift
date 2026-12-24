import Foundation
import HelioStore
import HelioSync
import Observation

/// One import of a Zepp export: reading the files, what would be added, and adding it.
@MainActor @Observable final class ImportModel {
    enum Step: Equatable {
        case choosing
        case reading
        case ready(ZeppExport, ImportOutcome)
        case saving(ZeppExport, ImportOutcome)
        case saved(ZeppExport, ImportOutcome)
        case failed(Failure)
    }

    enum Failure: Equatable {
        case notRead, notSaved
    }

    private(set) var step = Step.choosing
    /// What is in the database from imports. Nil: nothing, or not read yet.
    private(set) var totals: ImportedTotals?
    /// The results of the imported days are being worked out.
    private(set) var isWorkingOut = false
    private(set) var isRemoving = false
    var hasRemovingFailed = false

    private let data: AppData
    private let strap: StrapModel?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(data: AppData, strap: StrapModel?) {
        self.data = data
        self.strap = strap
    }

    var isSample: Bool { data.isSample }

    var isBusy: Bool {
        switch step {
        case .reading, .saving: true
        default: isWorkingOut || isRemoving
        }
    }

    func loadTotals() async {
        // What is shown stays when the database cannot be read.
        if let loaded = try? await data.database.importedTotals() { totals = loaded }
    }

    func read(_ urls: [URL]) {
        guard !urls.isEmpty, !isBusy else { return }
        step = .reading
        work = Task { [data] in
            // Files outside of the app are open to it only in between.
            let opened = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { for url in opened { url.stopAccessingSecurityScopedResource() } }
            do {
                let export = try await ZeppExport.read(urls, now: data.now)
                let outcome = try await data.database.preview(export.history)
                try Task.checkCancellation()
                step = .ready(export, outcome)
            } catch {
                step = Task.isCancelled ? .choosing : .failed(.notRead)
            }
        }
    }

    func save() {
        guard case .ready(let export, let expected) = step else { return }
        step = .saving(export, expected)
        work = Task { [data] in
            do {
                let outcome = try await data.database.save(export.history)
                step = .saved(export, outcome)
                updateResults()
            } catch {
                // Nothing of it was saved, so it can be tried again from here.
                step = Task.isCancelled ? .ready(export, expected) : .failed(.notSaved)
            }
        }
    }

    /// Waits for reading or saving to end.
    func finishWork() async { await work?.value }

    /// Ends reading or saving. What was not saved whole is not saved at all.
    func stop() { work?.cancel() }

    func remove() {
        guard !isBusy else { return }
        isRemoving = true
        Task {
            do {
                try await data.database.removeImport()
                totals = nil
                step = .choosing
                updateResults()
            } catch {
                hasRemovingFailed = true
            }
            isRemoving = false
        }
    }

    func fail() { step = .failed(.notRead) }

    /// Not a part of `work`: what is saved needs its results also when the screen is closed.
    private func updateResults() {
        isWorkingOut = true
        Task {
            totals = (try? await data.database.importedTotals()) ?? nil
            await strap?.refresh()
            isWorkingOut = false
        }
    }
}
