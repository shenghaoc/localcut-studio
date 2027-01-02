import SwiftUI

/// Full-screen overlay that displays a countdown before recording starts.
/// Shown as a sheet or overlay from the recorder setup or main content view.
struct RecordingCountdownView: View {
    @Bindable var model: EditorModel

    @State private var scale: CGFloat = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: EditorModel) {
        self.model = model
    }

    var body: some View {
        ZStack {
            // Semi-transparent backdrop.
            Color.black.opacity(0.6)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Text(model.recorder.countdownRemaining > 0 ? "\(model.recorder.countdownRemaining)" : "Recording")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.white)
                    .scaleEffect(reduceMotion ? 1.0 : scale)
                    .animation(reduceMotion ? .none : .easeInOut(duration: 0.3), value: scale)
                    .accessibilityLabel(model.recorder.countdownRemaining > 0
                        ? "Starting in \(model.recorder.countdownRemaining) seconds"
                        : "Recording started")

                if model.recorder.countdownRemaining > 0 {
                    Button("Cancel Countdown") {
                        model.recorder.cancelCountdown()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel("Cancel countdown")
                }
            }
        }
        .onAppear {
            announceCountdown(model.recorder.countdownRemaining)
            pulse()
        }
        .onChange(of: model.recorder.countdownRemaining) { _, newValue in
            announceCountdown(newValue)
            guard newValue > 0 else { return }
            pulse()
        }
    }

    private func announceCountdown(_ value: Int) {
        let message = value > 0
            ? "Starting in \(value) seconds"
            : "Recording started"
        AccessibilityNotification.Announcement(message).post()
    }

    private func pulse() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.15)) { scale = 1.2 }
        withAnimation(.easeInOut(duration: 0.2).delay(0.15)) { scale = 1.0 }
    }
}
