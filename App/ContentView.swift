import SwiftUI

struct ContentView: View {
    @Bindable var model: SplitModel
    @State private var isTargeted = false

    private var mood: CassetteView.Mood {
        if isTargeted, !model.isWorking { return .hungry }
        if model.isWorking { return .busy }
        return model.phase == .finished && model.savedTracks > 0 ? .happy : .calm
    }

    var body: some View {
        VStack(spacing: 16) {
            header
            if !model.mixes.isEmpty { list }
            options
            splitButton
            supportButton
        }
        .padding(24)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .background(LinearGradient(colors: [.skyTop, .skyBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
        .foregroundStyle(Color.ink)
        .fontDesign(.rounded)
        .tint(.berry)
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return !model.isWorking
        } isTargeted: { isTargeted = $0 }
        .alert("Oops", isPresented: Binding { model.error != nil } set: { if !$0 { model.error = nil } }) {
        } message: {
            Text(model.error ?? "")
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            CassetteView(mood: mood)
                .frame(maxHeight: model.mixes.isEmpty ? 170 : 100)
            Text(title)
                .font(.title2.bold())
                .monospacedDigit()
            if model.isWorking {
                HStack(spacing: 12) {
                    ProgressView(value: model.progress)
                        .accessibilityLabel("Total progress")
                    Text(model.progress, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(Color.softInk)
                        .frame(width: 44, alignment: .trailing)
                }
                .padding(.horizontal, 24)
            } else {
                Text(subtitle)
                    .foregroundStyle(Color.softInk)
            }
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: model.mixes.isEmpty ? .infinity : nil)
        .background {
            RoundedRectangle(cornerRadius: 26)
                .fill(Color.card.opacity(isTargeted ? 0.9 : 0.5))
                .strokeBorder(Color.berry.opacity(isTargeted ? 1 : 0.45),
                              style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [9, 8]))
        }
    }

    private var title: LocalizedStringKey {
        switch model.phase {
        case .ready: model.mixes.isEmpty ? "Drop your long mixes here" : "Ready to split"
        case .listening: "Listening for fade-outs…"
        case .matching: "Looking for duplicates…"
        case .saving(let done, let total): "Saving track \(min(done + 1, total)) of \(total)"
        case .finished: "All done! ^[\(model.savedTracks) track](inflect: true) saved"
        }
    }

    private var subtitle: LocalizedStringKey {
        switch model.phase {
        case .ready: model.mixes.isEmpty ? "I’ll find the fade-outs and cut them back into songs" : "You can drop more"
        default: "Drop more mixes to start again"
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(model.mixes) { mix in
                    MixRow(mix: mix, onRemove: model.phase == .ready ? { model.remove(mix) } : nil)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Save tracks", selection: $model.layout) {
                Text("All together").tag(SplitOptions.Layout.together)
                Text("Each mix in its own folder").tag(SplitOptions.Layout.separate)
            }
            .pickerStyle(.segmented)
            if model.layout == .together {
                LabeledContent("Track name") {
                    TextField("Track name", text: $model.name, prompt: Text("Same as the mix"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
            }
            Toggle(isOn: $model.skipDuplicates) {
                Text("Skip duplicate tracks")
            }
            .toggleStyle(.switch)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card.opacity(0.75), in: .rect(cornerRadius: 20))
        .disabled(model.isWorking)
    }

    private var splitButton: some View {
        Button {
            Task { await model.chooseFolderAndSplit() }
        } label: {
            Text("Split")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.button, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .disabled(isSplitDisabled)
        .opacity(isSplitDisabled ? 0.4 : 1)
    }

    private var supportButton: some View {
        Link(destination: URL(string: "https://ko-fi.com/W3R22DEK1W")!) {
            Label("Support me on Ko-fi", systemImage: "cup.and.saucer.fill")
                .fontWeight(.semibold)
                .foregroundStyle(Color.berry)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.card.opacity(0.75), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("Opens ko-fi.com in the browser")
    }

    private var isSplitDisabled: Bool { model.mixes.isEmpty || model.phase != .ready }
}

private struct MixRow: View {
    let mix: SplitModel.Mix
    let onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(mix.name)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(mix.name)
                status
                    .font(.callout)
                    .foregroundStyle(Color.softInk)
            }
            Spacer(minLength: 0)
            if let onRemove {
                Button("Remove", systemImage: "xmark.circle.fill", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.softInk)
                    .font(.title3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.card.opacity(0.75), in: .rect(cornerRadius: 16))
    }

    @ViewBuilder private var status: some View {
        switch mix.state {
        case .waiting: Text("Waiting")
        case .analyzing(let progress): ProgressView(value: progress)
        case .analyzed(let tracks): Text("^[\(tracks) track](inflect: true) found")
        case .done(let tracks, 0): Text("^[\(tracks) track](inflect: true)")
        case .done(let tracks, let skipped):
            Text("^[\(tracks) track](inflect: true), ^[\(skipped) duplicate](inflect: true) skipped")
        case .failed(let message): Text(message).foregroundStyle(Color.berry)
        }
    }
}
