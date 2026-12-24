import HelioLanguage
import SwiftUI

/// Chooses what goes into the CSV files and hands them to the system's share sheet.
struct ExportScreen: View {
    @State private var request: ExportRequest
    @State private var files: ExportFiles?
    @State private var work: Task<Void, Never>?
    @State private var failure: Failure?
    @Environment(\.appData) private var data
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ request: ExportRequest) { _request = State(initialValue: request) }

    enum Failure {
        case noData, stillSyncing, notWritten

        var title: String {
            switch self {
            case .noData: localized(.Export.noDataTitle)
            case .stillSyncing: localized(.Export.syncingTitle)
            case .notWritten: localized(.Export.notWrittenTitle)
            }
        }

        var advice: String {
            switch self {
            case .noData: localized(.Export.noDataAdvice)
            case .stillSyncing: localized(.Export.syncingAdvice)
            case .notWritten: localized(.Export.notWrittenAdvice)
            }
        }
    }

    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if data?.isSample == true {
                        Section {
                            FactRow(
                                localized(.Export.sample),
                                symbol: "theatermasks")
                        }
                    }
                    span
                    ForEach(TrendKind.Group.allCases) { group in
                        Section(group.title) { ForEach(group.kinds, content: row) }
                    }
                    Section {
                        Text(localized(.Export.note))
                            .footnote()
                        Text(localized(.Export.notEncrypted))
                            .footnote()
                    }
                }
                .groupedRow()
            }
            .groupedStyle()
            .disabled(work != nil)
            .navigationTitle(localized(.Export.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized(.Export.close)) { dismiss() } }
            }
            .bottomActions {
                Button(action: export) {
                    if work == nil { Text(localized(.Export.share)) } else { BusyLabel(localized(.Export.preparing)) }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(work != nil || request.kinds.isEmpty)
                .accessibilityIdentifier("share")
            }
        }
        .sheet(item: $files) { files in
            ShareSheet(urls: files.urls) { self.files = nil }
                .presentationDetents([.medium, .large])
                .onDisappear(perform: files.remove)
        }
        .alert(
            failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: {
            Text($0.advice)
        }
        .onDisappear { work?.cancel() }
    }

    private var span: some View {
        Section {
            Picker(localized(.Common.period), selection: $request.span) {
                ForEach(ExportRequest.Span.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(DS.Palette.textSecondary.color)
        }
    }

    private func row(_ kind: TrendKind) -> some View {
        let isChosen = request.kinds.contains(kind)
        return Button {
            request.kinds.formSymmetricDifference([kind])
        } label: {
            // At the largest sizes the mark goes next to the symbol: beside the name it would break a long word.
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(ZStackLayout(alignment: .topTrailing)) : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
            layout {
                TrendLabel(kind: kind).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChosen ? DS.Palette.text : DS.Palette.textSecondary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func export() {
        guard let data else { return }
        work = Task {
            do {
                let made = try await ExportFiles.make(request, from: data)
                if Task.isCancelled {
                    made?.remove()
                } else if let made {
                    files = made
                } else {
                    failure = strap.isAwaitingData ? .stillSyncing : .noData
                }
            } catch {
                if !Task.isCancelled { failure = .notWritten }
            }
            work = nil
        }
    }
}
