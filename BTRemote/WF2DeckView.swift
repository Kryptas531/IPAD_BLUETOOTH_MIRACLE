#if os(iOS)
    import SwiftUI
    import UIKit

    struct WF2DeckView: View {
        @ObservedObject var gyro: GyroAimController
        let menuOpen: Bool
        let openMenu: () -> Void
        let resume: () -> Void
        let exit: () -> Void

        var body: some View {
            GeometryReader { geo in
                let layout = WF2Layout(size: geo.size)
                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.06, green: 0.08, blue: 0.10))
                        .allowsHitTesting(false)
                    ZStack(alignment: .topLeading) {
                        target("BRAKE", hint: "LT", color: .red, held: gyro.wf2Held.lt != 0, in: layout.brake)
                        target("THROTTLE", hint: "RT", color: .mint, held: gyro.wf2Held.rt != 0, in: layout.throttle)
                        target("HANDBRAKE", hint: "SLIDE UP FROM THROTTLE", color: .orange,
                               held: gyro.wf2Held.buttons.contains(.a), in: layout.handbrake)
                        target("RESET", hint: "HOLD 0.7 s", color: .orange,
                               held: gyro.wf2Held.buttons.contains(.b), in: layout.recovery)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    WF2TouchSurface(gyro: gyro)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(!menuOpen)
                    HStack {
                        Button("MENU", action: openMenu)
                        Spacer()
                        VStack(spacing: 3) {
                            Text("WF2").font(.headline.monospaced())
                            if !gyro.isAvailable {
                                Text("Steering unavailable").font(.caption2).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("RECENTER") { gyro.recenterWF2() }
                    }
                    .buttonStyle(.bordered)
                    .padding(12)
                    if menuOpen {
                        VStack(spacing: 12) {
                            Text("WF2 MENU").font(.headline.monospaced())
                            Text("Controls released").font(.caption)
                            HStack {
                                Button("Resume", action: resume)
                                Button("Exit WF2", action: exit)
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
            }
        }

        private func target(
            _ title: String, hint: String, color: Color, held: Bool, in rect: CGRect
        ) -> some View {
            VStack(spacing: 4) {
                Text(title).font(.headline.monospaced()).lineLimit(1).minimumScaleFactor(0.6)
                Text(hint).font(.caption2.monospaced()).lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.opacity(held ? 0.44 : 0.15), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.54))
            }
            .padding(2)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
        }
    }

    private struct WF2TouchSurface: UIViewRepresentable {
        let gyro: GyroAimController

        func makeUIView(context: Context) -> WF2TouchView { WF2TouchView(gyro: gyro) }
        func updateUIView(_ view: WF2TouchView, context: Context) {}
    }

    /// A single multi-touch view keeps throttle ownership across the strip boundary.
    /// Each begin gets a fresh ID; a touch still down after neutralization has no state
    /// to mutate even if UIKit subsequently delivers moves for it.
    private final class WF2TouchView: UIView {
        private weak var gyro: GyroAimController?
        private var ids: [ObjectIdentifier: UUID] = [:]

        init(gyro: GyroAimController) {
            self.gyro = gyro
            super.init(frame: .zero)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { return nil }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let layout = WF2Layout(size: bounds.size)
            for touch in touches {
                guard let region = layout.region(at: touch.location(in: self)) else { continue }
                let id = UUID()
                ids[ObjectIdentifier(touch)] = id
                gyro?.beginWF2Touch(id, in: region)
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let layout = WF2Layout(size: bounds.size)
            for touch in touches {
                guard let id = ids[ObjectIdentifier(touch)] else { continue }
                // A brief excursion from RESET between delivered events still cancels the hold.
                let samples = event?.coalescedTouches(for: touch) ?? [touch]
                for sample in samples {
                    gyro?.moveWF2Touch(id, to: layout.region(at: sample.location(in: self)))
                }
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }

        private func release(_ touches: Set<UITouch>) {
            for touch in touches {
                guard let id = ids.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
                gyro?.endWF2Touch(id)
            }
        }
    }
#endif
