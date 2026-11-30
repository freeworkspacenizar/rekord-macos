import AppKit
import SwiftUI

/// Translucent floating 3-2-1 countdown badge centered in the capture region.
/// Closed completely before ScreenCaptureKit starts so it never leaks into the recording.
@MainActor
final class CountdownHUD {
    private var panel: NSPanel?
    private var countdownTask: Task<Void, Never>?

    var windowID: CGWindowID? {
        panel.map { CGWindowID($0.windowNumber) }
    }

    func run(seconds: Int, centeredIn globalRect: CGRect, onComplete: @escaping @MainActor () -> Void) {
        cancel()
        guard seconds > 0 else {
            onComplete()
            return
        }

        let size: CGFloat = 124
        let origin = CGPoint(
            x: globalRect.midX - size / 2,
            y: globalRect.midY - size / 2
        )

        let hudPanel = NSPanel(
            contentRect: CGRect(origin: origin, size: CGSize(width: size, height: size)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.backgroundColor = .clear
        hudPanel.isOpaque = false
        hudPanel.hasShadow = true
        hudPanel.ignoresMouseEvents = true
        hudPanel.level = .screenSaver
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let model = CountdownModel(value: seconds)
        let host = NSHostingView(rootView: CountdownBadgeView(model: model))
        hudPanel.contentView = host
        hudPanel.orderFrontRegardless()
        self.panel = hudPanel

        countdownTask = Task { @MainActor [weak self] in
            for tick in stride(from: seconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                model.value = tick
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
            if Task.isCancelled { return }
            self?.dismiss()
            // Tiny buffer so WindowServer flushes the closed HUD before first captured frame
            try? await Task.sleep(nanoseconds: 90_000_000)
            if !Task.isCancelled {
                onComplete()
            }
        }
    }

    func cancel() {
        countdownTask?.cancel()
        countdownTask = nil
        dismiss()
    }

    private func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class CountdownModel: ObservableObject {
    @Published var value: Int
    init(value: Int) { self.value = value }
}

private struct CountdownBadgeView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.red.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2.5
                        )
                )
            Text("\(model.value)")
                .font(.system(size: 56, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                .contentTransition(.numericText())
                .animation(.spring(response: 0.28, dampingFraction: 0.72), value: model.value)
        }
        .frame(width: 112, height: 112)
        .padding(6)
    }
}
