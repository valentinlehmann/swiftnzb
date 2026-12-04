//
//  DownloadLiveActivity.swift
//  SwiftNZBWidgets
//
//  Lock Screen + Dynamic Island presentation of the active download / post-processing job.
//

import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

/// One layout for the Lock Screen and the expanded Island: the state as a round symbol, the name over
/// a status line, the pause/resume button, and the progress bar below. Round things go where the
/// Island's corners are round, and the text sits between them, so nothing runs into a curve.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            // No forced background tint: on iOS 26 the system renders Live Activities on adaptive
            // glass, so an opaque black tint looks foreign in light environments / StandBy.
            VStack(spacing: 10) {
                row(context)
                progressBar(context.state)
            }
            .padding(16)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                // One region, the Lock Screen's row: split across leading/center/trailing, the text
                // and the symbol were centred in different boxes and sat at different heights.
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        row(context)
                        // Inset so both ends of the bar stay clear of the Island's round bottom corners.
                        progressBar(state).padding(.horizontal, 14)
                    }
                }
            } compactLeading: {
                Image(systemName: glyph(state))
                    .fontWeight(.bold)
                    .foregroundStyle(tint(state))
            } compactTrailing: {
                ring(state)
            } minimal: {
                ring(state)
                    .overlay {
                        Image(systemName: glyph(state))
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(tint(state))
                    }
            }
            .keylineTint(tint(state))
        }
    }

    // MARK: - Pieces

    private func row(_ context: ActivityViewContext<DownloadActivityAttributes>) -> some View {
        HStack(spacing: 12) {
            symbol(context.state)
            titleAndStatus(context.state)
            actionButton(context)
        }
    }

    /// The state, not a control: a solid circle the button's size, unlike its translucent plate.
    private func symbol(_ state: DownloadActivityAttributes.ContentState) -> some View {
        Image(systemName: glyph(state))
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(tint(state), in: .circle)
            .accessibilityHidden(true)   // the status line says the same in words
    }

    private func titleAndStatus(_ state: DownloadActivityAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Middle truncation keeps both ends of a long release name, which is where they differ.
            Text(state.jobName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            StatusLine(state: state)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progressBar(_ state: DownloadActivityAttributes.ContentState) -> some View {
        ProgressView(value: state.fractionComplete).tint(tint(state))
    }

    /// The compact gauge, drawn so its track shows on black and a few percent are visible.
    private func ring(_ state: DownloadActivityAttributes.ContentState) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: state.fractionComplete)
                .stroke(tint(state), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 20, height: 20)
        .accessibilityElement()
        .accessibilityValue(Text(state.fractionComplete, format: .percent.precision(.fractionLength(0))))
    }

    /// Interactive pause/resume. Runs `PauseJobIntent` / `ResumeJobIntent` in the app process.
    /// Live Activities don't support glass button styles, so a tinted 44pt circle gives the
    /// required hit target. None while post-processing, which the app cannot pause either.
    @ViewBuilder
    private func actionButton(_ context: ActivityViewContext<DownloadActivityAttributes>) -> some View {
        let state = context.state
        if state.stepRaw == nil {
            Group {
                if state.isPaused {
                    Button(intent: ResumeJobIntent(jobID: context.attributes.jobID)) {
                        buttonLabel("play.fill", state)
                    }
                    .accessibilityLabel(Text("Resume"))
                } else {
                    Button(intent: PauseJobIntent(jobID: context.attributes.jobID)) {
                        buttonLabel("pause.fill", state)
                    }
                    .accessibilityLabel(Text("Pause"))
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func buttonLabel(_ systemName: String, _ state: DownloadActivityAttributes.ContentState) -> some View {
        Image(systemName: systemName)
            .font(.title3)
            .foregroundStyle(tint(state))
            .frame(width: 44, height: 44)
            .background(tint(state).opacity(0.2), in: .circle)
    }

    /// Filled symbols in the spirit of the app's `JobStatus.systemImage`.
    private func glyph(_ state: DownloadActivityAttributes.ContentState) -> String {
        switch state.stepRaw {
        case "verify": return "checkmark.shield.fill"
        case "repair": return "wrench.and.screwdriver.fill"
        case "extract": return "shippingbox.fill"
        case .some: return "gearshape.2.fill"
        case nil:
            if state.isWaitingForNetwork { return "wifi.slash" }
            return state.isPaused ? "pause.fill" : "arrow.down"
        }
    }

    /// One colour per state, the app's: orange on hold, purple post-processing, else the accent.
    private func tint(_ state: DownloadActivityAttributes.ContentState) -> Color {
        if state.stepRaw != nil { return .purple }
        if state.isWaitingForNetwork || state.isPaused { return .orange }
        return .accentColor
    }
}

/// "37% · 48 MB/s · 12:34 left", "64% · Paused", or the post-processing step. The speed is left out
/// at very large text sizes, where the line would otherwise cut a value off. The countdown goes
/// last: `Text(timerInterval:)` claims the width of its longest value and would push anything after
/// it aside (which is also why `ViewThatFits` cannot measure this line).
private struct StatusLine: View {
    let state: DownloadActivityAttributes.ContentState
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 4) {
            if let step = state.stepRaw {
                Text(stepLabel(step))
            } else {
                Text(verbatim: "\(Int((state.fractionComplete * 100).rounded()))%")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                if state.isWaitingForNetwork {
                    separator
                    Text("Waiting for network…")
                } else if state.isPaused {
                    separator
                    Text("Paused")
                } else {
                    // No speed in the first second after a start or resume: no "Zero kB/s".
                    if state.bytesPerSecond > 0, typeSize < .xxLarge {
                        separator
                        Text(verbatim: "\(Int64(state.bytesPerSecond).formatted(.byteCount(style: .file)))/s")
                    }
                    // `Text(timerInterval:)` traps on a lower bound past its upper one.
                    if let deadline = state.etaDeadline, deadline > .now {
                        separator
                        Text("\(Text(timerInterval: Date.now...deadline, countsDown: true)) left")
                    }
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    private var separator: some View { Text(verbatim: "·") }

    private func stepLabel(_ raw: String) -> LocalizedStringKey {
        switch raw {
        case "assemble": return "Assembling"
        case "verify": return "Verifying"
        case "repair": return "Repairing"
        case "extract": return "Extracting"
        case "cleanup": return "Cleaning up"
        default: return "Processing"
        }
    }
}

#if DEBUG
private extension DownloadActivityAttributes.ContentState {
    static let paused = Self(jobName: "ubuntu-24.04-desktop-amd64", fractionComplete: 0.64,
                             bytesPerSecond: 0, etaDeadline: nil, stepRaw: nil,
                             isPaused: true, isWaitingForNetwork: false, additionalJobCount: 0)
    static let downloading = Self(jobName: "ubuntu-24.04-desktop-amd64", fractionComplete: 0.37,
                                  bytesPerSecond: 48_000_000, etaDeadline: .now.addingTimeInterval(754),
                                  stepRaw: nil, isPaused: false, isWaitingForNetwork: false,
                                  additionalJobCount: 0)
    static let waiting = Self(jobName: "ubuntu-24.04-desktop-amd64", fractionComplete: 0.37,
                              bytesPerSecond: 0, etaDeadline: nil, stepRaw: nil,
                              isPaused: false, isWaitingForNetwork: true, additionalJobCount: 0)
    static let verifying = Self(jobName: "ubuntu-24.04-desktop-amd64", fractionComplete: 1,
                                bytesPerSecond: 0, etaDeadline: nil, stepRaw: "verify",
                                isPaused: false, isWaitingForNetwork: false, additionalJobCount: 0)
}

private let previewAttributes = DownloadActivityAttributes(jobID: "preview")

#Preview("Expanded", as: .dynamicIsland(.expanded), using: previewAttributes) {
    DownloadLiveActivity()
} contentStates: {
    DownloadActivityAttributes.ContentState.downloading
    DownloadActivityAttributes.ContentState.paused
    DownloadActivityAttributes.ContentState.waiting
    DownloadActivityAttributes.ContentState.verifying
}

#Preview("Compact", as: .dynamicIsland(.compact), using: previewAttributes) {
    DownloadLiveActivity()
} contentStates: {
    DownloadActivityAttributes.ContentState.downloading
}

#Preview("Minimal", as: .dynamicIsland(.minimal), using: previewAttributes) {
    DownloadLiveActivity()
} contentStates: {
    DownloadActivityAttributes.ContentState.downloading
}

#Preview("Lock Screen", as: .content, using: previewAttributes) {
    DownloadLiveActivity()
} contentStates: {
    DownloadActivityAttributes.ContentState.downloading
    DownloadActivityAttributes.ContentState.paused
    DownloadActivityAttributes.ContentState.waiting
    DownloadActivityAttributes.ContentState.verifying
}
#endif
