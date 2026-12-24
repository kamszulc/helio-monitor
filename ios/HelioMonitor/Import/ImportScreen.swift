import HelioAnalytics
import HelioDemo
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI
import UniformTypeIdentifiers

/// Adds older workouts, nights and days from an unpacked Zepp account export.
struct ImportScreen: View {
    @Environment(\.appData) private var data
    @Environment(StrapModel.self) private var strap: StrapModel?
    @State private var model: ImportModel?

    var body: some View {
        // Not a `Group`: while it is empty, its modifiers and so the task would do nothing.
        ZStack {
            DS.Palette.background.color.ignoresSafeArea()
            if let model { ImportContent(model: model, isSample: data?.isSample ?? false) }
        }
        .navigationTitle(localized(.Import.title))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard model == nil, let data else { return }
            let model = ImportModel(data: data, strap: strap)
            self.model = model
            await model.loadTotals()
            #if DEBUG
                await model.rehearse(now: data.now)
            #endif
        }
        .onDisappear { model?.stop() }
    }
}

struct ImportContent: View {
    let model: ImportModel
    let isSample: Bool
    @State private var isChoosing = false
    @State private var isAskingToRemove = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        List {
            Group {
                switch model.step {
                case .choosing, .reading: instructions
                case .ready(let export, let outcome), .saving(let export, let outcome):
                    summary(export, outcome, isSaved: false)
                case .saved(let export, let outcome): summary(export, outcome, isSaved: true)
                case .failed(let failure): problem(failure)
                }
                if let totals = model.totals { stored(totals) }
                if isSample {
                    Section {
                        FactRow(
                            localized(.Import.sample),
                            symbol: "theatermasks")
                    }
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .animation(reduceMotion ? nil : DS.Motion.change, value: model.step)
        .animation(reduceMotion ? nil : DS.Motion.change, value: model.totals)
        .bottomActions { actions }
        .fileImporter(
            isPresented: $isChoosing, allowedContentTypes: [.folder, .commaSeparatedText, .zip],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): model.read(urls)
            case .failure: model.fail()
            }
        }
        .alert(localized(.Import.removeTitle), isPresented: $isAskingToRemove) {
            Button(localized(.Import.removeAction), role: .destructive) { model.remove() }
            Button(localized(.Common.actionCancel), role: .cancel) {}
        } message: {
            Text(ImportText.removal)
        }
        .alert(localized(.Import.removeFailedTitle), isPresented: $model.hasRemovingFailed) {
            Button("OK") {}
        } message: {
            Text(localized(.Import.removeFailedMessage))
        }
    }

    // MARK: - Parts

    private var instructions: some View {
        Group {
            Section {
                ForEach(Array(ImportText.steps.enumerated()), id: \.offset) { index, step in
                    FactRow(step, symbol: "\(index + 1).circle", tint: DS.Palette.text)
                }
            } footer: {
                Text(ImportText.promise).footnote()
            }
            Section {
                FactRow(ImportText.rules, symbol: "checkmark.shield")
            }
        }
    }

    @ViewBuilder private func summary(_ export: ZeppExport, _ outcome: ImportOutcome, isSaved: Bool) -> some View {
        if !isSaved, let nothing = ImportText.nothing(export, outcome) {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(nothing.title).font(DS.Typography.label).foregroundStyle(DS.Palette.text)
                    Text(nothing.advice).lead()
                }
                .accessibilityElement(children: .combine)
            }
        } else {
            Section(isSaved ? localized(.Import.added) : localized(.Import.toAdd)) {
                if let days = export.history.days {
                    ValueRow(localized(.Import.filesRange), value: ImportText.range(days))
                }
                rows(ImportText.added(outcome))
                if model.isWorkingOut {
                    BusyLabel(localized(.Import.computing)).foregroundStyle(DS.Palette.textSecondary)
                }
            }
        }
        let leftOut = ImportText.leftOut(export, outcome)
        if !leftOut.isEmpty {
            Section {
                rows(leftOut)
            } header: {
                Text(localized(.Import.skipped))
            } footer: {
                if export.skippedRows > 0 {
                    Text(localized(.Import.skippedNote))
                        .footnote()
                }
            }
        }
    }

    private func problem(_ failure: ImportModel.Failure) -> some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(failure == .notRead ? localized(.Import.failedReadTitle) : localized(.Import.failedSaveTitle))
                    .font(DS.Typography.label).foregroundStyle(DS.Palette.text)
                Text(
                    failure == .notRead
                        ? localized(.Import.failedReadAdvice)
                        : localized(.Import.failedSaveAdvice)
                )
                .lead()
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func stored(_ totals: ImportedTotals) -> some View {
        Section(localized(.Import.inPhone)) {
            rows(ImportText.totals(totals))
            Button(role: .destructive) {
                isAskingToRemove = true
            } label: {
                ValueRow(localized(.Import.removeAction), titleTint: DS.Palette.destructive)
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("remove-import")
        }
    }

    private func rows(_ rows: [ImportText.Row]) -> some View {
        ForEach(rows) { ValueRow($0.title, value: $0.value) }
    }

    @ViewBuilder private var actions: some View {
        switch model.step {
        case .choosing, .failed:
            choose(localized(.Import.chooseFirst)).buttonStyle(PrimaryButtonStyle(isWide: true))
        case .reading: busy(localized(.Import.reading))
        case .saving: busy(localized(.Import.saving))
        case .ready(_, let outcome):
            if outcome.hasChanges {
                Button(localized(.Import.save), action: model.save)
                    .buttonStyle(PrimaryButtonStyle(isWide: true))
                    .accessibilityIdentifier("save-import")
                choose(localized(.Import.chooseOther)).buttonStyle(SecondaryButtonStyle(isWide: true))
            } else {
                choose(localized(.Import.chooseOther)).buttonStyle(PrimaryButtonStyle(isWide: true))
            }
        case .saved: choose(localized(.Import.chooseMore)).buttonStyle(SecondaryButtonStyle(isWide: true))
        }
    }

    private func choose(_ title: String) -> some View {
        Button(title) { isChoosing = true }.disabled(model.isBusy).accessibilityIdentifier("choose-files")
    }

    @ViewBuilder private func busy(_ title: String) -> some View {
        BusyLabel(title).foregroundStyle(DS.Palette.textSecondary)
        Button(localized(.Import.stop), action: model.stop).buttonStyle(SecondaryButtonStyle(isWide: true))
    }
}

#if DEBUG
    extension ImportModel {
        /// `-import podglad|gotowe` reads a made-up export, only on sample data (screenshots).
        fileprivate func rehearse(now: Date) async {
            guard isSample, let stage = UserDefaults.standard.string(forKey: "import") else { return }
            let folder = URL.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let today = CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: .current)
            let last = CalendarDay(DayNumber(today) - 60)
            guard (try? DemoZeppExport(last: last, days: 420).write(to: folder)) != nil else { return }
            read([folder])
            await finishWork()
            guard stage == "gotowe" else { return }
            save()
            await finishWork()
        }
    }
#endif
