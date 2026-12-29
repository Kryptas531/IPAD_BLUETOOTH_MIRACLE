import SwiftUI

#if canImport(UIKit)
    import UIKit

    /// SPEC §5.3 D: dedicated multi-touch iPad rally steering wheel cockpit for sim racing
    /// (Assetto Corsa Rally). Renders in all orientations so iOS auto-rotate never drops out
    /// of wheel mode mid-corner, and uses raw UIKit multi-touch strips/buttons so simultaneous
    /// Brake + Gas (trail-braking) + Handbrake + Shift paddles + Clutch work independently.
    struct RallyWheelView: View {
        @ObservedObject var gyro: GyroAimController
        let lockPreset: WheelLockPreset
        let curvePreset: WheelCurvePreset
        let onCycleLock: () -> Void
        let onToggleCurve: () -> Void

        var body: some View {
            GeometryReader { geo in
                let isCompactWidth = geo.size.width < 700
                let leftColumnWidth = max(92, min(126, geo.size.width * 0.15))
                let rightColumnWidth = max(156, min(214, geo.size.width * 0.25))

                HStack(spacing: isCompactWidth ? 8 : 12) {
                    leftColumn
                        .frame(width: leftColumnWidth)

                    centerCockpit(compact: isCompactWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    rightColumn
                        .frame(width: rightColumnWidth)
                }
                .padding(.horizontal, isCompactWidth ? 4 : 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.black.opacity(0.92))
        }

        // MARK: - Left edge: SHIFT −, Analog BRAKE (Z 0x32), CLUTCH (Btn 11)

        private var leftColumn: some View {
            VStack(spacing: 8) {
                RallyMomentaryPad(
                    title: "SHIFT −",
                    subtitle: "BTN 4",
                    tint: .cyan,
                    height: 58
                ) { pressed in
                    gyro.setWheelButton(.shiftDown, pressed: pressed)
                }

                RallyAnalogStrip(
                    title: "BRAKE",
                    axisTag: "Z",
                    value: gyro.wheelBrakeNormalized,
                    tint: .red
                ) { normalized in
                    gyro.setWheelBrake(normalized)
                }

                RallyMomentaryPad(
                    title: "CLUTCH",
                    subtitle: "BTN 11",
                    tint: .indigo,
                    height: 50
                ) { pressed in
                    gyro.setWheelButton(.clutch, pressed: pressed)
                }
            }
        }

        // MARK: - Right edge: SHIFT +, Analog HANDBRAKE (Slider 0x36) + Analog GAS (Rz 0x35)

        private var rightColumn: some View {
            VStack(spacing: 8) {
                RallyMomentaryPad(
                    title: "SHIFT +",
                    subtitle: "BTN 5",
                    tint: .mint,
                    height: 58
                ) { pressed in
                    gyro.setWheelButton(.shiftUp, pressed: pressed)
                }

                HStack(spacing: 8) {
                    RallyAnalogStrip(
                        title: "HB",
                        axisTag: "SLD",
                        value: gyro.wheelHandbrakeNormalized,
                        tint: .orange
                    ) { normalized in
                        gyro.setWheelHandbrake(normalized)
                    }

                    RallyAnalogStrip(
                        title: "GAS",
                        axisTag: "Rz",
                        value: gyro.wheelGasNormalized,
                        tint: .green
                    ) { normalized in
                        gyro.setWheelGas(normalized)
                    }
                }
            }
        }

        // MARK: - Center cockpit: gauge, presets, meters, RECENTER, rally buttons

        private func centerCockpit(compact: Bool) -> some View {
            VStack(spacing: compact ? 8 : 12) {
                // Leave breathing room at top center for the auto-hidden `•••` chrome toggle.
                HStack(spacing: 8) {
                    Button {
                        Haptics.tap()
                        onCycleLock()
                    } label: {
                        HStack(spacing: 4) {
                            Text("LOCK")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text(lockPreset.label)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Steering lock \(lockPreset.label)")

                    Button {
                        Haptics.tap()
                        onToggleCurve()
                    } label: {
                        Text(curvePreset.shortLabel)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(curvePreset == .linear ? .cyan : .yellow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Steering curve \(curvePreset.shortLabel)")

                    if !gyro.isAvailable {
                        Text(L10n.Input.motionUnavailable)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.18)))
                    }
                }
                .padding(.top, 26)

                Spacer(minLength: 4)

                steeringGauge(compact: compact)

                liveTelemetryBars
                    .frame(maxWidth: 320)

                Button {
                    Haptics.tap()
                    gyro.recenter()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "scope")
                            .font(.system(size: 15, weight: .bold))
                        Text("RECENTER")
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: 260)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.accentColor.opacity(0.85))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.white.opacity(0.25), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                utilityButtonRow

                Text("Tip: Enable iPad Rotation Lock in Control Center when turning >60°.")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 4)
        }

        private func steeringGauge(compact: Bool) -> some View {
            let gaugeSize: CGFloat = compact ? 156 : 196
            let angle = gyro.wheelAngleDegrees
            let normalized = gyro.wheelSteeringNormalized
            let isSaturated = abs(angle) >= lockPreset.degrees

            return ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) * 0.44
                    let lineWidth: CGFloat = compact ? 11 : 14

                    // Outer steering track arc (-135° to +135° from top = 270° sweep).
                    let startAngle = Angle.degrees(-225)
                    let endAngle = Angle.degrees(45)
                    var track = Path()
                    track.addArc(
                        center: center,
                        radius: radius,
                        startAngle: startAngle,
                        endAngle: endAngle,
                        clockwise: false
                    )
                    context.stroke(
                        track,
                        with: .color(.white.opacity(0.14)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )

                    // Top center marker tick.
                    var centerTick = Path()
                    centerTick.move(to: CGPoint(x: center.x, y: center.y - radius - lineWidth * 0.7))
                    centerTick.addLine(to: CGPoint(x: center.x, y: center.y - radius + lineWidth * 0.7))
                    context.stroke(
                        centerTick,
                        with: .color(.white.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )

                    // Live steering deflection arc from 12 o'clock (-90°).
                    let clampedNorm = max(-1.0, min(1.0, normalized))
                    if abs(clampedNorm) > 0.002 {
                        let topAngle = Angle.degrees(-90)
                        let sweepDegrees = clampedNorm * 135.0
                        let targetAngle = Angle.degrees(-90 + sweepDegrees)
                        var active = Path()
                        active.addArc(
                            center: center,
                            radius: radius,
                            startAngle: topAngle,
                            endAngle: targetAngle,
                            clockwise: sweepDegrees < 0
                        )
                        let arcColor: Color = isSaturated ? .yellow : .cyan
                        context.stroke(
                            active,
                            with: .color(arcColor),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                        )
                    }

                    // Rotating top-marker dot following physical unwrapped angle (visually clamped to ±135°).
                    let visualDegrees = max(-135.0, min(135.0, (angle / max(lockPreset.degrees, 1.0)) * 135.0))
                    let markerRad = (visualDegrees - 90.0) * Double.pi / 180.0
                    let mx = center.x + CGFloat(cos(markerRad)) * radius
                    let my = center.y + CGFloat(sin(markerRad)) * radius
                    let dotRect = CGRect(x: mx - 6, y: my - 6, width: 12, height: 12)
                    context.fill(Path(ellipseIn: dotRect), with: .color(.white))
                }
                .frame(width: gaugeSize, height: gaugeSize)

                VStack(spacing: 2) {
                    Text(formattedDegrees(angle))
                        .font(.system(size: compact ? 26 : 32, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(isSaturated ? .yellow : .white)
                    Text(String(format: "LX %+.0f%%", normalized * 100.0))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.65))
                }
            }
        }

        private var liveTelemetryBars: some View {
            HStack(spacing: 10) {
                telemetryMeter(label: "BRK", value: gyro.wheelBrakeNormalized, tint: .red)
                telemetryMeter(label: "HB", value: gyro.wheelHandbrakeNormalized, tint: .orange)
                telemetryMeter(label: "GAS", value: gyro.wheelGasNormalized, tint: .green)
            }
        }

        private func telemetryMeter(label: String, value: Double, tint: Color) -> some View {
            VStack(spacing: 3) {
                HStack {
                    Text(label)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(tint)
                    Spacer()
                    Text("\(Int((value * 100).rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.8))
                }
                GeometryReader { barGeo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.white.opacity(0.12))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(tint)
                            .frame(width: barGeo.size.width * CGFloat(max(0, min(1, value))))
                    }
                }
                .frame(height: 6)
            }
        }

        private var utilityButtonRow: some View {
            HStack(spacing: 6) {
                RallyMomentaryPad(title: "RESET", subtitle: "B6", tint: .red, height: 44) {
                    gyro.setWheelButton(.resetCar, pressed: $0)
                }
                RallyMomentaryPad(title: "CAM", subtitle: "B7", tint: .blue, height: 44) {
                    gyro.setWheelButton(.camera, pressed: $0)
                }
                RallyMomentaryPad(title: "WIPER", subtitle: "B8", tint: .teal, height: 44) {
                    gyro.setWheelButton(.wipers, pressed: $0)
                }
                RallyMomentaryPad(title: "LIGHTS", subtitle: "B9", tint: .yellow, height: 44) {
                    gyro.setWheelButton(.lights, pressed: $0)
                }
                RallyMomentaryPad(title: "MENU", subtitle: "B10", tint: .gray, height: 44) {
                    gyro.setWheelButton(.menu, pressed: $0)
                }
            }
        }

        private func formattedDegrees(_ value: Double) -> String {
            let rounded = Int(value.rounded())
            if rounded == 0 { return "0°" }
            return String(format: "%+d°", rounded)
        }
    }

    // MARK: - Multi-touch analog strip (Brake / Gas / Handbrake)

    private struct RallyAnalogStrip: View {
        let title: String
        let axisTag: String
        let value: Double
        let tint: Color
        let onChange: (Double) -> Void

        var body: some View {
            GeometryReader { geo in
                let clamped = max(0.0, min(1.0, value))
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.white.opacity(0.08))

                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 10)
                            .fill(tint.opacity(0.65))
                            .frame(height: geo.size.height * CGFloat(clamped))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // Subtle 25 / 50 / 75% reference tick lines.
                    VStack {
                        Spacer()
                        Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
                        Spacer()
                        Rectangle().fill(Color.white.opacity(0.22)).frame(height: 1)
                        Spacer()
                        Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)

                    VStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text(axisTag)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(tint)
                        Spacer()
                        Text("\(Int((clamped * 100).rounded()))%")
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(.white)
                    }
                    .padding(.vertical, 10)
                    .allowsHitTesting(false)

                    RoundedRectangle(cornerRadius: 12)
                        .stroke(clamped > 0.01 ? tint : Color.white.opacity(0.22), lineWidth: clamped > 0.01 ? 2 : 1)
                        .allowsHitTesting(false)

                    AnalogPedalStripRepresentable(onChange: onChange)
                }
            }
            .accessibilityLabel(title)
        }
    }

    private struct AnalogPedalStripRepresentable: UIViewRepresentable {
        let onChange: (Double) -> Void

        func makeUIView(context: Context) -> AnalogStripUIView {
            AnalogStripUIView(onChange: onChange)
        }

        func updateUIView(_ uiView: AnalogStripUIView, context: Context) {
            uiView.onChange = onChange
        }
    }

    /// Raw UIKit multi-touch vertical strip (`isMultipleTouchEnabled = true`,
    /// `isExclusiveTouch = false`) tracking each `UITouch` by `ObjectIdentifier` so
    /// simultaneous pedals/handbrake/paddles never block or cancel each other.
    @MainActor
    private final class AnalogStripUIView: UIView {
        var onChange: (Double) -> Void
        private var activeTouches: [ObjectIdentifier: Double] = [:]
        private var lastEmitted: Double = 0

        init(onChange: @escaping (Double) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isExclusiveTouch = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil, !activeTouches.isEmpty || lastEmitted != 0 {
                activeTouches.removeAll()
                emitCurrentValue()
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if activeTouches.isEmpty { Haptics.tap() }
            for touch in touches {
                activeTouches[ObjectIdentifier(touch)] = normalizedValue(for: touch, event: event)
            }
            emitCurrentValue()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                let id = ObjectIdentifier(touch)
                guard activeTouches[id] != nil else { continue }
                activeTouches[id] = normalizedValue(for: touch, event: event)
            }
            emitCurrentValue()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches)
        }

        private func release(_ touches: Set<UITouch>) {
            for touch in touches {
                activeTouches.removeValue(forKey: ObjectIdentifier(touch))
            }
            emitCurrentValue()
        }

        private func normalizedValue(for touch: UITouch, event: UIEvent?) -> Double {
            let latest = (event?.coalescedTouches(for: touch) ?? [touch]).last ?? touch
            let height = max(Double(bounds.height), 1.0)
            let margin = height * 0.08
            let usable = max(height - 2.0 * margin, 1.0)
            let y = Double(latest.location(in: self).y)
            let raw = 1.0 - (y - margin) / usable
            return min(1.0, max(0.0, raw))
        }

        private func emitCurrentValue() {
            let next = activeTouches.values.max() ?? 0.0
            guard next != lastEmitted else { return }
            lastEmitted = next
            onChange(next)
        }
    }

    // MARK: - Multi-touch momentary paddle / rally utility button

    private struct RallyMomentaryPad: View {
        let title: String
        let subtitle: String
        let tint: Color
        let height: CGFloat
        let onPressedChanged: (Bool) -> Void

        @State private var isPressed = false

        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isPressed ? tint.opacity(0.65) : Color.white.opacity(0.10))
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isPressed ? tint : Color.white.opacity(0.22), lineWidth: isPressed ? 2 : 1)

                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    Text(subtitle)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(isPressed ? .white : tint.opacity(0.9))
                }
                .padding(.horizontal, 4)
                .allowsHitTesting(false)

                MomentaryPadRepresentable { pressed in
                    isPressed = pressed
                    onPressedChanged(pressed)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityLabel(title)
        }
    }

    private struct MomentaryPadRepresentable: UIViewRepresentable {
        let onPressedChanged: (Bool) -> Void

        func makeUIView(context: Context) -> MomentaryPadUIView {
            MomentaryPadUIView(onPressedChanged: onPressedChanged)
        }

        func updateUIView(_ uiView: MomentaryPadUIView, context: Context) {
            uiView.onPressedChanged = onPressedChanged
        }
    }

    /// Raw UIKit multi-touch momentary button tracking each `UITouch` by `ObjectIdentifier`,
    /// guaranteeing zero gesture-recognizer conflicts with simultaneous analog pedals.
    @MainActor
    private final class MomentaryPadUIView: UIView {
        var onPressedChanged: (Bool) -> Void
        private var activeTouches: Set<ObjectIdentifier> = []
        private var isPressed = false

        init(onPressedChanged: @escaping (Bool) -> Void) {
            self.onPressedChanged = onPressedChanged
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isExclusiveTouch = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil, isPressed || !activeTouches.isEmpty {
                activeTouches.removeAll()
                updatePressedState()
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                activeTouches.insert(ObjectIdentifier(touch))
            }
            updatePressedState()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches)
        }

        private func release(_ touches: Set<UITouch>) {
            for touch in touches {
                activeTouches.remove(ObjectIdentifier(touch))
            }
            updatePressedState()
        }

        private func updatePressedState() {
            let next = !activeTouches.isEmpty
            guard next != isPressed else { return }
            isPressed = next
            if next { Haptics.tap() }
            onPressedChanged(next)
        }
    }
#endif
