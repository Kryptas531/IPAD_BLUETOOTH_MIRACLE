#if os(iOS)
    import SwiftUI
    import UIKit

    private enum WF2Color {
        static let background = Color(red: 0.070, green: 0.088, blue: 0.076)
        static let plate = Color(red: 0.139, green: 0.158, blue: 0.132)
        static let inset = Color(red: 0.113, green: 0.139, blue: 0.110)
        static let edge = Color(red: 0.31, green: 0.35, blue: 0.30)
        static let text = Color(red: 0.95, green: 0.96, blue: 0.90)
        static let muted = Color(red: 0.69, green: 0.74, blue: 0.68)
        static let ice = Color(red: 0.72, green: 0.90, blue: 0.93)
        static let amber = Color(red: 1, green: 0.70, blue: 0.21)
        static let red = Color(red: 1, green: 0.30, blue: 0.23)
        static let green = Color(red: 0.59, green: 0.85, blue: 0.68)
        static let coldPlate = Color(red: 0.12, green: 0.20, blue: 0.19)
        static let warmPlate = Color(red: 0.21, green: 0.16, blue: 0.10)
    }

    private extension View {
        func wf2Placed(_ rect: CGRect) -> some View {
            frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
        }
    }

    struct WF2DeckView: View {
        @ObservedObject var gyro: GyroAimController
        let shifter: WF2Shifter
        let route: WF2Route
        let link: WF2Link
        let menuOpen: Bool
        let selectShifter: (WF2Shifter) -> Void
        let selectRoute: (WF2Route) -> Void
        let openMenu: () -> Void
        let resume: () -> Void
        let exit: () -> Void

        @Environment(\.scenePhase) private var scenePhase
        @State private var rpm: WF2RPM?
        private var listensForRPM: Bool { scenePhase == .active && !menuOpen }

        private var state: GyroAimController.WF2Display { gyro.wf2Display }

        init(
            gyro: GyroAimController, shifter: WF2Shifter, route: WF2Route, link: WF2Link, menuOpen: Bool,
            selectShifter: @escaping (WF2Shifter) -> Void, selectRoute: @escaping (WF2Route) -> Void,
            openMenu: @escaping () -> Void, resume: @escaping () -> Void, exit: @escaping () -> Void
        ) {
            self.gyro = gyro
            self.shifter = shifter
            self.route = route
            self.link = link
            self.menuOpen = menuOpen
            self.selectShifter = selectShifter
            self.selectRoute = selectRoute
            self.openMenu = openMenu
            self.resume = resume
            self.exit = exit
        }

        var body: some View {
            GeometryReader { geo in
                let l = WF2Layout(size: geo.size, shifter: shifter, analog: route == .analog)
                ZStack(alignment: .topLeading) {
                    WF2Color.background.ignoresSafeArea()
                    deckArt(l)
                        .allowsHitTesting(false)
                    WF2TouchSurface(gyro: gyro, layout: l)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(!menuOpen)
                    header(l)
                        .allowsHitTesting(!menuOpen)
                    adjustableControls(l)
                        .allowsHitTesting(!menuOpen)
                    if menuOpen { menu(l) }
                }
            }
            .foregroundStyle(WF2Color.text)
            .environment(\.colorScheme, .dark)
            .task(id: listensForRPM) { await receiveRPM() }
        }

        @MainActor
        private func receiveRPM() async {
            rpm = nil
            guard listensForRPM, !Task.isCancelled, let socket = WF2TelemetrySocket() else { return }
            while !Task.isCancelled {
                rpm = socket.sample()
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        private var linkLabel: (String, Color) {
            if !link.service { return ("HID OFFLINE", WF2Color.amber) }
            if link.hosts.isEmpty { return ("NO HOST", WF2Color.amber) }
            if route == .keyboard {
                return link.canDrive(route) ? ("KEYBOARD SUB", WF2Color.green) : ("NO KEYBOARD", WF2Color.amber)
            }
            if !link.canDrive(route) { return ("NO GAMEPAD", WF2Color.amber) }
            return ("GAMEPAD SUB", WF2Color.green)
        }

        @ViewBuilder private func header(_ l: WF2Layout) -> some View {
            HStack(spacing: 9 * l.scale) {
                stripes(WF2Color.amber, scale: l.scale)
                (Text("DERBY ").foregroundColor(WF2Color.text) + Text("DECK").foregroundColor(WF2Color.amber))
                    .font(.system(size: 25 * l.scale, weight: .black).italic())
                Text("/  WF2")
                    .font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(WF2Color.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .wf2Placed(l.rect(27, 12, 290, 46))

            HStack(spacing: 4 * l.scale) {
                ForEach(WF2Shifter.allCases, id: \.self) { mode in
                    Button { selectShifter(mode) } label: {
                        Text(mode.rawValue).font(.system(size: 15 * l.scale, weight: .semibold))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .foregroundStyle(shifter == mode ? WF2Color.background : WF2Color.muted)
                            .background(shifter == mode ? WF2Color.amber : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shifter == mode ? .isSelected : [])
                }
            }
            .padding(4 * l.scale)
            .background { plate(WF2Color.inset, scale: l.scale, corner: 8) }
            .wf2Placed(l.rect(442, 11, 316, 48))

            let (label, color) = linkLabel
            Text(label)
                .font(.system(size: 13 * l.scale, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { plate(color.opacity(0.12), edge: color.opacity(0.5), scale: l.scale, corner: 4) }
                .accessibilityLabel("Input link: \(label)")
                .wf2Placed(l.rect(918, 18, 136, 35))

            Button(action: openMenu) {
                HStack(spacing: 8 * l.scale) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(WF2Color.amber)
                    Text("Menu")
                }
                .font(.system(size: 16 * l.scale, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { plate(WF2Color.plate, scale: l.scale, corner: 4) }
            }
            .buttonStyle(.plain)
            .wf2Placed(l.rect(1070, 12, 110, 46))

            Rectangle().fill(WF2Color.edge).wf2Placed(l.rect(20, 69, 1160, 1))
                .allowsHitTesting(false)
        }

        @ViewBuilder private func deckArt(_ l: WF2Layout) -> some View {
            dashboard(l).wf2Placed(l.rect(386, 84, 428, 193))
            if l.analog {
                let zero = l.pedalMark(0, for: .clutch)
                Rectangle().fill(WF2Color.edge)
                    .wf2Placed(CGRect(x: l.clutch.minX, y: zero, width: l.throttle.maxX - l.clutch.minX, height: l.scale))
                analogPedal("CLUTCH", axis: "Y+", region: .clutch, frame: l.clutch, level: state.clutchLevel,
                            color: WF2Color.ice, fill: WF2Color.coldPlate, l)
                analogPedal("BRAKE", axis: "LT", region: .brake, frame: l.brake, level: state.held.lt,
                            color: WF2Color.ice, fill: WF2Color.coldPlate, l)
                analogPedal("THROTTLE", axis: "RT", region: .throttle, frame: l.throttle, level: state.held.rt,
                            color: WF2Color.amber, fill: WF2Color.warmPlate, l)
            } else {
                pedal(brake: true, l).wf2Placed(l.brake)
                pedal(brake: false, l).wf2Placed(l.throttle)
            }
            holdPlate("Handbrake", hint: "B / HOLD", tint: WF2Color.amber, fill: WF2Color.warmPlate,
                      held: state.held.buttons.contains(.wf2Handbrake), l).wf2Placed(l.analog ? l.analogHandbrake : l.handbrake)
            let rearEnabled = route == .analog && link.canDrive(route)
            let rearHeld = state.held.buttons.contains(.wf2RearView)
            controlPlate("A", hint: "REAR VIEW", tint: rearHeld ? WF2Color.background : WF2Color.ice,
                         fill: rearHeld ? WF2Color.ice : WF2Color.coldPlate, l)
                .foregroundStyle(rearHeld ? WF2Color.background : WF2Color.text)
                .opacity(rearEnabled ? 1 : 0.4)
                .accessibilityLabel(rearEnabled ? "A, rear view" : "A, rear view unavailable")
                .wf2Placed(l.analog ? l.analogRearView : l.rearView)
            if l.analog {
                shiftLane(l)
                analogShiftHint(l)
                if state.shifterOpen {
                    if shifter == .paddles {
                        paddle(up: false, l).wf2Placed(l.shiftDown)
                        paddle(up: true, l).wf2Placed(l.shiftUp)
                    } else {
                        hGate(l)
                    }
                } else {
                    Text(shifter == .paddles ? "SEQUENTIAL  /  FULL CLUTCH TO SHIFT" : "H-PATTERN  /  \(state.gear.map { "SELECTED \($0.label)" } ?? "FULL CLUTCH TO SHIFT")")
                        .font(.system(size: 14 * l.scale, weight: .bold))
                        .foregroundStyle(WF2Color.muted)
                        .wf2Placed(l.gatePanel)
                }
            } else if shifter == .paddles {
                paddle(up: false, l).wf2Placed(l.leftTop)
                paddle(up: true, l).wf2Placed(l.rightTop)
                holdPlate("Clutch", tint: WF2Color.ice, fill: WF2Color.coldPlate,
                          held: state.held.buttons.contains(.wf2Clutch), l).wf2Placed(l.leftStrip)
            } else {
                ZStack(alignment: .topLeading) {
                    plate(state.held.buttons.contains(.wf2Clutch) ? WF2Color.coldPlate : WF2Color.plate, scale: l.scale)
                    VStack(spacing: 9 * l.scale) {
                        Text("Clutch").font(.system(size: 49 * l.scale, weight: .bold))
                        Text("HOLD TO DISENGAGE")
                            .font(.system(size: 14 * l.scale, weight: .medium)).foregroundStyle(WF2Color.ice)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text("01 / CLUTCH")
                        .font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(WF2Color.ice)
                        .padding(21 * l.scale)
                }
                .wf2Placed(l.leftTop)
                hGate(l)
            }
            wheel(l)
            let fired = state.held.buttons.contains(.wf2Reset)
            controlPlate("RESET", hint: fired ? "ACTIVE" : "HOLD 0.7 s", tint: WF2Color.amber,
                         fill: state.holdingRecovery ? WF2Color.warmPlate : WF2Color.plate, l)
                .overlay(alignment: .bottom) {
                    Capsule().fill(WF2Color.amber)
                        .frame(height: 3 * l.scale)
                        .scaleEffect(x: state.holdingRecovery ? 1 : 0, y: 1, anchor: .leading)
                        .animation(state.holdingRecovery ? .linear(duration: WF2Input.recoveryHold) : nil,
                                   value: state.holdingRecovery)
                        .padding(.horizontal, 7 * l.scale)
                }
                .wf2Placed(l.recovery)
        }

        private func plate(_ fill: Color, edge: Color = WF2Color.edge, scale: CGFloat, corner: CGFloat = 12) -> some View {
            RoundedRectangle(cornerRadius: corner * scale).fill(fill)
                .overlay { RoundedRectangle(cornerRadius: corner * scale).strokeBorder(edge, lineWidth: max(1, scale)) }
        }

        private func stripes(_ tint: Color, scale: CGFloat) -> some View {
            HStack(spacing: 4 * scale) {
                ForEach(0..<3) { _ in
                    Rectangle().fill(tint).frame(width: 6 * scale, height: 28 * scale).rotationEffect(.degrees(21))
                }
            }
        }

        private func hatch(_ tint: Color) -> some View {
            Canvas { context, size in
                var path = Path()
                for x in stride(from: -size.height, through: size.width, by: 18) {
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
                context.stroke(path, with: .color(tint.opacity(0.19)), lineWidth: 1.3)
            }
            .clipped()
        }

        private func controlPlate(_ label: String, hint: String, tint: Color,
                                  fill: Color = WF2Color.plate, _ l: WF2Layout) -> some View {
            VStack(spacing: 4 * l.scale) {
                Text(label).font(.system(size: 18 * l.scale, weight: .bold))
                Text(hint).font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { plate(fill, scale: l.scale, corner: 6) }
        }

        private func paddle(up: Bool, _ l: WF2Layout) -> some View {
            ZStack(alignment: .topLeading) {
                plate(WF2Color.plate, scale: l.scale)
                hatch(WF2Color.muted)
                    .frame(width: 88 * l.scaleX)
                    .padding(.vertical, 15 * l.scaleY).padding(.trailing, 13 * l.scaleX)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text(up ? "Y / SHIFT UP" : "X / SHIFT DOWN")
                    .font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(WF2Color.muted)
                    .padding((l.analog ? 11 : 21) * l.scale)
                ZStack {
                    RoundedRectangle(cornerRadius: 3 * l.scale).frame(width: (l.analog ? 58 : 101) * l.scale, height: (l.analog ? 10 : 14) * l.scale)
                    if up {
                        RoundedRectangle(cornerRadius: 3 * l.scale).frame(width: (l.analog ? 10 : 14) * l.scale, height: (l.analog ? 58 : 101) * l.scale)
                    }
                }
                .foregroundStyle(state.held.buttons.contains(up ? .wf2ShiftUp : .wf2ShiftDown)
                    ? WF2Color.amber : state.paddleCandidate == (up ? .up : .down) ? WF2Color.ice : WF2Color.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity).offset(y: 10 * l.scale)
                stripes(WF2Color.amber, scale: 0.58 * l.scale)
                    .frame(maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 22 * l.scale).padding(.bottom, (l.analog ? 12 : 26) * l.scale)
            }
        }

        private func holdPlate(_ label: String, hint: String = "HOLD", tint: Color, fill: Color,
                               held: Bool, _ l: WF2Layout) -> some View {
            ZStack {
                plate(fill, edge: tint.opacity(held ? 1 : 0.45), scale: l.scale, corner: 10)
                HStack {
                    VStack(alignment: .leading, spacing: 10 * l.scale) {
                        Text(hint).font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(tint)
                        Text(label).font(.system(size: 34 * l.scale, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .foregroundStyle(held ? tint : WF2Color.text)
                    }
                    Spacer()
                    stripes(tint, scale: 1.3 * l.scale)
                }
                .padding(.horizontal, 22 * l.scale)
            }
        }

        private func analogShiftHint(_ l: WF2Layout) -> some View {
            let hint = state.shiftConsumed ? "SHIFT SENT  /  BACK TO PEDAL, ↓ RELEASE"
                : state.shiftLaneActive ? (shifter == .paddles ? "SWIPE ↑ + / ↓ −   •   OR GLIDE RIGHT AND LIFT" : "↑ TO H GATE  /  FOLLOW THE RAIL")
                : "↑ APPLY  /  ↓ RELEASE  /  AT 100%, SLIDE LEFT TO SHIFT"
            return VStack(spacing: 5 * l.scale) {
                Text(hint)
                    .font(.system(size: 11 * l.scale, weight: .bold))
                    .foregroundStyle(state.shifterOpen ? WF2Color.ice : WF2Color.muted)
                    .lineLimit(1).minimumScaleFactor(0.75)
                if shifter == .paddles, state.shifterOpen {
                    pitchIndicator(l)
                } else if shifter == .hPattern, state.shiftLaneActive {
                    Text("LIFT IN GEAR OR RETURN TO CLUTCH AND RELEASE")
                        .font(.system(size: 10 * l.scale, weight: .semibold))
                        .foregroundStyle(WF2Color.muted)
                }
            }
            .wf2Placed(l.rect(20, 235, 350, 52))
        }

        @ViewBuilder private func shiftLane(_ l: WF2Layout) -> some View {
            let lane = l.shiftLane
            let y = l.pedalMark(1, for: .clutch)
            let tint = WF2Color.ice.opacity(state.shifterOpen ? 0.92 : 0.48)
            if state.shifterOpen {
                Path { path in
                    path.move(to: CGPoint(x: lane.midX, y: l.gatePanel.maxY))
                    path.addLine(to: CGPoint(x: lane.midX, y: lane.minY))
                }
                .stroke(tint.opacity(0.6), style: StrokeStyle(lineWidth: l.scale, dash: [4 * l.scale, 5 * l.scale]))
            }
            ZStack {
                plate(state.shiftLaneActive ? WF2Color.coldPlate : WF2Color.inset, edge: tint, scale: l.scale, corner: 7)
                VStack(spacing: 0) {
                    Text(shifter == .paddles ? "↑  +" : "↑")
                    Spacer()
                    Text(shifter == .paddles ? "↓  −" : "H")
                }
                .font(.system(size: 15 * l.scale, weight: .bold))
                .padding(.vertical, 12 * l.scale)
                .foregroundStyle(tint)
            }
            .wf2Placed(lane)
            Path { path in
                let x = lane.midX + 5 * l.scaleX
                path.move(to: CGPoint(x: l.clutch.minX, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.move(to: CGPoint(x: x + 6 * l.scaleX, y: y - 5 * l.scaleY))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + 6 * l.scaleX, y: y + 5 * l.scaleY))
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 2 * l.scale, lineCap: .round, lineJoin: .round))
        }

        private func analogPedal(_ title: String, axis: String, region: WF2Region, frame: CGRect, level: UInt8,
                                 color: Color, fill: Color, _ l: WF2Layout) -> some View {
            let amount = CGFloat(level) / 255
            let highlighted = region == .clutch && state.shifterOpen
            return ZStack(alignment: .topLeading) {
                plate(fill, edge: color.opacity(highlighted ? 0.94 : 0.46), scale: l.scale, corner: 9)
                Canvas { context, size in
                    let top = l.pedalMark(1, for: region) - frame.minY
                    let bottom = l.pedalMark(0, for: region) - frame.minY
                    let handleY = l.pedalMark(amount, for: region) - frame.minY
                    let trackX = size.width * 0.5
                    let trackW = size.width * 0.41
                    let track = CGRect(x: trackX - trackW / 2, y: top - 8 * l.scaleY,
                                       width: trackW, height: bottom - top + 16 * l.scaleY)
                    let active = CGRect(x: track.minX, y: handleY, width: trackW, height: bottom - handleY)
                    context.fill(Path(roundedRect: track, cornerRadius: 5 * l.scale), with: .color(WF2Color.background))
                    context.fill(Path(active), with: .color(color.opacity(0.28)))
                    for i in 0...10 {
                        let y = l.pedalMark(CGFloat(i) / 10, for: region) - frame.minY
                        let major = i.isMultiple(of: 5)
                        var tick = Path()
                        tick.move(to: CGPoint(x: track.minX, y: y))
                        tick.addLine(to: CGPoint(x: track.minX + (major ? 11 : 6) * l.scaleX, y: y))
                        context.stroke(tick, with: .color(color.opacity(major ? 0.85 : 0.44)), lineWidth: l.scale)
                        if major {
                            context.draw(Text("\(i * 10)").font(.system(size: 10 * l.scale, weight: .medium))
                                .foregroundColor(WF2Color.muted),
                                at: CGPoint(x: track.minX - 5 * l.scaleX, y: y), anchor: .trailing)
                        }
                    }
                    var zero = Path()
                    zero.move(to: CGPoint(x: 5 * l.scaleX, y: bottom))
                    zero.addLine(to: CGPoint(x: size.width - 5 * l.scaleX, y: bottom))
                    context.stroke(zero, with: .color(color.opacity(0.45)), lineWidth: l.scale)
                    let handle = CGRect(x: track.minX - 4 * l.scaleX, y: handleY - 5 * l.scaleY,
                                        width: trackW + 8 * l.scaleX, height: 10 * l.scaleY)
                    context.fill(Path(roundedRect: handle, cornerRadius: 3 * l.scale), with: .color(color))
                    for i in -1...1 {
                        let x = trackX + CGFloat(i) * 6 * l.scaleX
                        let grip = CGRect(x: x - l.scaleX, y: handleY - 2 * l.scaleY, width: 2 * l.scaleX, height: 4 * l.scaleY)
                        context.fill(Path(grip), with: .color(WF2Color.background))
                    }
                }
                Text(title)
                    .font(.system(size: 15 * l.scale, weight: .black))
                    .frame(maxWidth: .infinity)
                    .offset(y: 10 * l.scaleY)
                Text("\(axis)   /   \(level == 255 ? 100 : min(99, Int((amount * 100).rounded())))%")
                    .font(.system(size: 12 * l.scale, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity)
                    .offset(y: frame.height - 27 * l.scaleY)
            }
            .wf2Placed(frame)
        }

        private func pitchIndicator(_ l: WF2Layout) -> some View {
            let label = !gyro.isAvailable ? "PITCH UNAVAILABLE" : state.shiftConsumed ? "SHIFT SENT" :
                state.pitchReady ? "PITCH  \(state.pitchDegrees)°  /  ±12° SHIFT" : "PITCH  /  RETURN TO CENTER"
            return Text(label)
                .font(.system(size: 12 * l.scale, weight: .semibold).monospacedDigit())
                .foregroundStyle(state.pitchReady ? WF2Color.ice : WF2Color.muted)
        }

        private func pedal(brake: Bool, _ l: WF2Layout) -> some View {
            let color = brake ? WF2Color.ice : WF2Color.amber
            let amount = Double(brake ? state.held.lt : state.held.rt) / 255
            return ZStack(alignment: .topLeading) {
                plate(brake ? WF2Color.coldPlate : WF2Color.warmPlate,
                      edge: color.opacity(0.47), scale: l.scale)
                hatch(color)
                    .frame(width: 147 * l.scaleX, height: 83 * l.scaleY).offset(x: 182 * l.scaleX, y: 17 * l.scaleY)
                Text(brake ? "LT" : "RT")
                    .font(.system(size: 13 * l.scale, weight: .bold)).foregroundStyle(WF2Color.background)
                    .frame(width: 43 * l.scaleX, height: 27 * l.scaleY)
                    .background(color, in: RoundedRectangle(cornerRadius: 4 * l.scale))
                    .offset(x: 22 * l.scaleX, y: 22 * l.scaleY)
                Text(brake ? "Brake" : "Throttle").font(.system(size: 42 * l.scale, weight: .bold))
                    .offset(x: 22 * l.scaleX, y: 57 * l.scaleY)
                Text("\(Int((amount * 100).rounded()))%")
                    .font(.system(size: 33 * l.scale, weight: .black).monospacedDigit().italic())
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 26 * l.scaleX).offset(y: 17 * l.scaleY)
                pedalScale(color, amount: amount, region: brake ? .brake : .throttle, l)
                    .frame(width: 306 * l.scaleX, height: (l.analog ? 319 : 262) * l.scaleY)
                    .offset(x: 22 * l.scaleX, y: (l.analog ? 105 : 117) * l.scaleY)
            }
        }

        private func pedalScale(_ color: Color, amount: Double, region: WF2Region, _ l: WF2Layout) -> some View {
            Canvas { context, _ in
                let x = l.scaleX, y = l.scaleY
                let origin = l.brake.minY + (l.analog ? 105 : 117) * y
                let bottom = l.pedalMark(0, for: region) - origin
                let level = l.pedalMark(CGFloat(amount), for: region) - origin
                let fill = CGRect(x: 62 * x, y: level, width: 222 * x, height: bottom - level)
                context.fill(Path(fill), with: .color(color.opacity(0.34)))
                for i in 0...20 {
                    let atY = l.pedalMark(CGFloat(20 - i) / 20, for: region) - origin
                    let major = i.isMultiple(of: 5)
                    var tick = Path()
                    tick.move(to: CGPoint(x: 62 * x, y: atY))
                    tick.addLine(to: CGPoint(x: (major ? 96 : 83) * x, y: atY))
                    context.stroke(tick, with: .color(WF2Color.muted), lineWidth: max(0.7, l.scale))
                    if major {
                        context.draw(Text("\(100 - i * 5)").font(.system(size: 13 * l.scale))
                            .foregroundColor(WF2Color.muted), at: CGPoint(x: 47 * x, y: atY), anchor: .trailing)
                    }
                }
                for i in 0..<3 {
                    let cap = (122 + CGFloat(i) * 17) * y
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: 159 * x, y: cap + 15 * y))
                    arrow.addLine(to: CGPoint(x: 180 * x, y: cap))
                    arrow.addLine(to: CGPoint(x: 201 * x, y: cap + 15 * y))
                    context.stroke(arrow, with: .color(color), lineWidth: 3.4 * l.scale)
                }
                let handle = CGRect(x: 58 * x, y: level - 6 * y, width: 231 * x, height: 12 * y)
                context.fill(Path(roundedRect: handle, cornerRadius: 5 * l.scale), with: .color(color))
                for i in -1...1 {
                    let grip = CGRect(x: (172 + CGFloat(i) * 8) * x, y: level - 3 * y, width: 2 * x, height: 6 * y)
                    context.fill(Path(grip), with: .color(WF2Color.background))
                }
            }
            .background(WF2Color.background, in: RoundedRectangle(cornerRadius: 8 * l.scale))
        }

        private func dashboard(_ l: WF2Layout) -> some View {
            ZStack(alignment: .topLeading) {
                plate(WF2Color.inset, scale: l.scale)
                Canvas { context, _ in
                    let x = l.scaleX, y = l.scaleY
                    for i in 0..<14 {
                        let position = Double(i + 1) / 14
                        let tint = position >= (rpm?.redlineFraction ?? .infinity) ? WF2Color.red : WF2Color.amber
                        let live = position <= (rpm?.fraction ?? 0)
                        let r = CGRect(x: (20 + CGFloat(i) * 28) * x, y: 14 * y, width: 24 * x, height: 9 * y)
                        context.fill(Path(roundedRect: r, cornerRadius: 3 * l.scale), with: .color(tint.opacity(live ? 1 : 0.20)))
                    }
                    for i in 0...40 {
                        let position = Double(i) / 40
                        let atX = (22 + CGFloat(i) * 9.6) * x
                        let start = (i.isMultiple(of: 5) ? 48.0 : 53.0) * y
                        let tint = position >= (rpm?.redlineFraction ?? .infinity) ? WF2Color.red : WF2Color.amber
                        let live = (rpm?.fraction).map { position <= $0 && $0 > 0 } ?? false
                        var tick = Path()
                        tick.move(to: CGPoint(x: atX + 4 * x, y: start))
                        tick.addLine(to: CGPoint(x: atX, y: 73 * y))
                        context.stroke(tick, with: .color(live ? tint : WF2Color.muted.opacity(0.36)), lineWidth: 5.5 * l.scale)
                    }
                    if let limit = rpm?.limiter, limit > 0 {
                        for i in 0...4 {
                            let label = Int(Int64(limit) * Int64(i) / 4)
                            context.draw(Text("\(label)").font(.system(size: 12 * l.scale)).foregroundColor(WF2Color.muted),
                                         at: CGPoint(x: (23 + CGFloat(i) * 96) * x, y: 38 * y))
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    gaugeValue("KM/H", tint: WF2Color.muted, l)
                        .wf2Placed(CGRect(x: 13 * l.scaleX, y: 88 * l.scaleY, width: 155 * l.scaleX, height: 91 * l.scaleY))
                    gaugeValue("RPM", value: rpm.map { String($0.rpm) } ?? "—", tint: WF2Color.amber, l)
                        .wf2Placed(CGRect(x: 270 * l.scaleX, y: 88 * l.scaleY, width: 142 * l.scaleX, height: 91 * l.scaleY))
                    VStack(spacing: 0) {
                        Text("–").font(.system(size: 59 * l.scale, weight: .black))
                        Text("GEAR").font(.system(size: 13 * l.scale, weight: .bold))
                    }
                    .foregroundStyle(WF2Color.background)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WF2Color.amber, in: RoundedRectangle(cornerRadius: 7 * l.scale))
                    .wf2Placed(CGRect(x: 174 * l.scaleX, y: 87 * l.scaleY, width: 80 * l.scaleX, height: 91 * l.scaleY))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rpm.map { "\($0.rpm) revolutions per minute; speed and gear unavailable" }
                ?? "Game telemetry unavailable: speed, gear and RPM")
        }

        private func gaugeValue(_ label: String, value: String = "—", tint: Color, _ l: WF2Layout) -> some View {
            VStack(spacing: 0) {
                Text(value).font(.system(size: 58 * l.scale, weight: .black).italic())
                    .lineLimit(1).minimumScaleFactor(0.4)
                Text(label).font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(tint)
            }
        }

        @ViewBuilder private func wheel(_ l: WF2Layout) -> some View {
            let diameter = 332 * l.scale
            let center = CGPoint(x: 600 * l.scaleX, y: 460 * l.scaleY)
            let box = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            ZStack {
                Circle().fill(WF2Color.inset).overlay { Circle().strokeBorder(WF2Color.edge, lineWidth: 2 * l.scale) }
                Canvas { context, size in
                    let mid = size.width / 2
                    for i in 0..<72 {
                        let a = Double(i) * .pi / 36 - .pi / 2
                        let big = i.isMultiple(of: 6)
                        let r = mid - 8 * l.scale
                        let inner = r - (big ? 14 : 7) * l.scale
                        let dx = CGFloat(cos(a)), dy = CGFloat(sin(a))
                        var tick = Path()
                        tick.move(to: CGPoint(x: mid + r * dx, y: mid + r * dy))
                        tick.addLine(to: CGPoint(x: mid + inner * dx, y: mid + inner * dy))
                        let index = (i + 36) % 72 - 36
                        let live = (state.angle >= 0 ? index >= 0 : index <= 0) && abs(index * 5) <= abs(state.angle)
                        context.stroke(tick, with: .color(live ? WF2Color.amber : WF2Color.muted),
                                       lineWidth: (big ? 2.6 : 1) * l.scale)
                    }
                }
                ZStack {
                    Circle().fill(WF2Color.background).frame(width: 268 * l.scale)
                    ForEach(0..<3) { i in
                        ZStack {
                            Capsule().fill(WF2Color.muted.opacity(0.64))
                                .frame(width: 28 * l.scale, height: 98 * l.scale).offset(y: -75 * l.scale)
                            ForEach(0..<2) { hole in
                                Circle().fill(WF2Color.background).frame(width: 10 * l.scale)
                                    .offset(y: -(72 + CGFloat(hole) * 18) * l.scale)
                            }
                        }
                        .rotationEffect(.degrees(Double(i) * 120 - 30))
                    }
                    Circle().strokeBorder(WF2Color.edge, lineWidth: 21 * l.scale).frame(width: 268 * l.scale)
                    Circle().strokeBorder(WF2Color.muted, lineWidth: 14 * l.scale).frame(width: 260 * l.scale)
                    Rectangle().fill(WF2Color.amber).frame(width: 14 * l.scale, height: 26 * l.scale)
                        .offset(y: -125 * l.scale)
                }
                .rotationEffect(.degrees(Double(state.angle)))
                VStack(spacing: 5 * l.scale) {
                    Text("\(state.angle > 0 ? "+" : "")\(state.angle)°")
                        .font(.system(size: 32 * l.scale, weight: .bold).monospacedDigit())
                    if gyro.isAvailable {
                        Text("LX \(signedLX)%").font(.system(size: 15 * l.scale, weight: .bold))
                            .foregroundStyle(WF2Color.amber)
                    } else {
                        Text(link.canDrive(route) ? "NO MOTION" : "INPUT OFFLINE")
                            .font(.system(size: 11 * l.scale, weight: .bold)).foregroundStyle(WF2Color.amber)
                    }
                }
                .frame(width: 132 * l.scale, height: 132 * l.scale)
                .background(WF2Color.background, in: Circle())
                .overlay { Circle().strokeBorder(WF2Color.muted.opacity(0.7), lineWidth: 3 * l.scale) }
            }
            .wf2Placed(box)

            let ratio = Double(state.held.lx) / 127
            Canvas { context, size in
                let middle = size.width / 2
                let moved = middle + CGFloat(ratio) * middle
                let h = size.height / 2
                let bar = CGRect(x: 0, y: h - 4 * l.scale, width: size.width, height: 8 * l.scale)
                context.fill(Path(roundedRect: bar, cornerRadius: 4 * l.scale), with: .color(WF2Color.edge))
                let active = CGRect(x: min(middle, moved), y: bar.minY, width: abs(moved - middle), height: bar.height)
                context.fill(Path(active), with: .color(WF2Color.amber))
                let mark = CGRect(x: middle - l.scale, y: 0, width: 2 * l.scale, height: size.height)
                context.fill(Path(mark), with: .color(WF2Color.text))
                let dot = CGRect(x: moved - 7 * l.scale, y: h - 7 * l.scale, width: 14 * l.scale, height: 14 * l.scale)
                context.fill(Path(ellipseIn: dot), with: .color(WF2Color.amber))
            }
            .wf2Placed(l.rect(451, 639, 298, 21))
            Text("L").font(.system(size: 13 * l.scale)).foregroundStyle(WF2Color.muted).wf2Placed(l.rect(405, 639, 26, 21))
            Text("R").font(.system(size: 13 * l.scale)).foregroundStyle(WF2Color.muted).wf2Placed(l.rect(769, 639, 26, 21))
        }

        private var signedLX: String {
            let percent = Int((Double(state.held.lx) * 100 / 127).rounded())
            return percent > 0 ? "+\(percent)" : "\(percent)"
        }

        @ViewBuilder private func hGate(_ l: WF2Layout) -> some View {
            let panel = l.gatePanel
            let railY = l.gateRail.midY - panel.minY
            plate(WF2Color.inset, scale: l.scale).wf2Placed(panel)
            Canvas { context, _ in
                func p(_ gear: WF2Gear) -> CGPoint {
                    let detent = l.gear(gear)
                    return CGPoint(x: detent.midX - panel.minX, y: detent.midY - panel.minY)
                }
                var gate = Path()
                gate.move(to: CGPoint(x: p(.first).x, y: railY))
                gate.addLine(to: CGPoint(x: p(.reverse).x, y: railY))
                for (upper, lower) in [(WF2Gear.first, WF2Gear.second), (.third, .fourth), (.fifth, .sixth), (.neutral, .reverse)] {
                    gate.move(to: upper == .neutral ? CGPoint(x: p(lower).x, y: railY) : p(upper))
                    gate.addLine(to: p(lower))
                }
                context.stroke(gate, with: .color(WF2Color.background), style: StrokeStyle(lineWidth: 15 * l.scale, lineCap: .round))
                context.stroke(gate, with: .color(WF2Color.edge), style: StrokeStyle(lineWidth: 3 * l.scale, lineCap: .round))
                if let gear = state.gear, gear != .neutral {
                    var active = Path()
                    active.move(to: CGPoint(x: p(gear).x, y: railY))
                    active.addLine(to: p(gear))
                    context.stroke(active, with: .color(WF2Color.amber), lineWidth: 8 * l.scale)
                }
            }
            .wf2Placed(panel)
            ForEach(WF2Gear.allCases, id: \.self) { gear in
                let isSelected = gear == state.gear
                let isCandidate = gear == state.gearCandidate
                let buttonSize = (gear == .neutral ? 28.0 : l.analog ? 34.0 : isSelected ? 56.0 : 47.0) * l.scale
                Text(gear.label)
                    .font(.system(size: (gear == .neutral ? 14 : 25) * l.scale, weight: .bold))
                    .foregroundStyle(isSelected ? WF2Color.background : gear == .reverse ? WF2Color.red : WF2Color.text)
                    .frame(width: buttonSize, height: buttonSize)
                    .background(isSelected ? WF2Color.amber : gear == .neutral ? WF2Color.inset : WF2Color.edge.opacity(0.32), in: Circle())
                    .overlay {
                        if isCandidate || isSelected {
                            Circle().strokeBorder(isCandidate ? WF2Color.ice : WF2Color.amber, lineWidth: 2 * l.scale)
                                .padding(-5 * l.scale)
                        } else {
                            Circle().strokeBorder(WF2Color.edge, lineWidth: l.scale)
                        }
                    }
                    .accessibilityLabel("Gear \(gear.label)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .wf2Placed(l.gear(gear))
            }
        }

        @ViewBuilder private func adjustableControls(_ l: WF2Layout) -> some View {
            Button { gyro.recenterWF2() } label: {
                controlPlate("RECENTER", hint: "ZERO LX", tint: WF2Color.muted, l)
            }
            .buttonStyle(.plain)
            .wf2Placed(l.recenter)

            ZStack {
                plate(WF2Color.inset, scale: l.scale, corner: 8)
                HStack {
                    if shifter == .paddles || l.analog { limitStep(-1, l) }
                    Spacer()
                    Text("FULL LX").font(.system(size: 14 * l.scale, weight: .semibold)).foregroundStyle(WF2Color.muted)
                    Spacer()
                    Text("±\(state.limit)°").font(.system(size: 27 * l.scale, weight: .bold).monospacedDigit())
                    Spacer()
                    if shifter == .paddles || l.analog {
                        limitStep(1, l)
                    } else {
                        Text("\(state.limit * 2)° TOTAL")
                            .font(.system(size: 13 * l.scale)).foregroundStyle(WF2Color.muted)
                        Spacer()
                    }
                }
                .padding(7 * l.scale)
            }
            .wf2Placed(l.rect(386, 676, 428, 58))

            if shifter == .hPattern, !l.analog {
                VStack(alignment: .leading, spacing: 14 * l.scale) {
                    Text("STEERING LIMIT").font(.system(size: 13 * l.scale, weight: .medium)).foregroundStyle(WF2Color.ice)
                    HStack(spacing: 7 * l.scale) {
                        ForEach(WF2Input.limits, id: \.self) { limit in
                            Button {
                                gyro.setWF2Limit(limit)
                            } label: {
                                Text("\(limit)°").font(.system(size: 16 * l.scale, weight: .bold))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .foregroundStyle(state.limit == limit ? WF2Color.background : WF2Color.text)
                                    .background(state.limit == limit ? WF2Color.ice : WF2Color.background,
                                                in: RoundedRectangle(cornerRadius: 4 * l.scale))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(state.limit == limit ? .isSelected : [])
                        }
                    }
                }
                .padding(20 * l.scale)
                .background { plate(WF2Color.coldPlate, edge: WF2Color.ice.opacity(0.45), scale: l.scale) }
                .wf2Placed(l.leftStrip)
            }
        }

        private func limitStep(_ delta: Int, _ l: WF2Layout) -> some View {
            let steps = WF2Input.limits
            let next = (steps.firstIndex(of: state.limit) ?? 1) + delta
            let enabled = steps.indices.contains(next)
            return Button {
                if enabled { gyro.setWF2Limit(steps[next]) }
            } label: {
                Text(delta < 0 ? "−" : "+")
                    .font(.system(size: 25 * l.scale, weight: .bold)).foregroundStyle(WF2Color.amber)
                    .frame(width: 46 * l.scaleX).frame(maxHeight: .infinity)
                    .background { plate(WF2Color.edge.opacity(0.55), scale: l.scale, corner: 4) }
                    .opacity(enabled ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(delta < 0 ? "Decrease steering limit" : "Increase steering limit")
        }

        private func menu(_ l: WF2Layout) -> some View {
            ZStack {
                WF2Color.background.opacity(0.84).ignoresSafeArea()
                VStack(spacing: 12 * l.scale) {
                    Text("WF2 MENU").font(.system(size: 26 * l.scale, weight: .black))
                    Text("Controls released • choose an input mode")
                        .font(.system(size: 17 * l.scale)).foregroundStyle(WF2Color.muted)
                    HStack {
                        modeButton(.analog)
                        modeButton(.keyboard)
                    }
                    Text("Gamepad: \(link.gamepads.isEmpty ? "not subscribed" : "subscribed")   •   Keyboard: \(link.keyboards.isEmpty ? "not subscribed" : "subscribed")")
                    if route == .analog {
                        Text("In WF2 Wheel controls, bind X / Y+ (clutch) / Z / Rz, buttons 1, 2, 4–6 and H-Pattern buttons 7–13. Button 14 (N) is optional. No keyboard needed.")
                    } else {
                        Text("Bind A/D, S/W, Space/C/R and Q/E. H-Pattern: 1–6 / V; N is optional. Rear view is disabled.")
                    }
                    Text("Analog: slide up to 100%, then left into the shift lane. Paddles: swipe straight up (+) or down (−) in the lane, or glide diagonally up-right and lift on X − / Y +. H: follow the rail, then lift in the detent or return to the clutch. Slide down the clutch scale to release.\nSubscription does not confirm a game binding.")
                    HStack {
                        Button("Resume", action: resume).tint(WF2Color.green)
                        Button("Exit WF2", action: exit)
                    }
                    .buttonStyle(.bordered)
                }
                .multilineTextAlignment(.center)
                .padding(23 * l.scale)
                .background { plate(WF2Color.plate, scale: l.scale) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private func modeButton(_ selection: WF2Route) -> some View {
            Button(selection.rawValue) { selectRoute(selection) }
                .buttonStyle(.borderedProminent)
                .tint(selection == route ? WF2Color.amber : WF2Color.edge)
        }
    }

    private struct WF2TouchSurface: UIViewRepresentable {
        let gyro: GyroAimController
        let layout: WF2Layout

        func makeUIView(context: Context) -> WF2TouchView { WF2TouchView(gyro: gyro, layout: layout) }
        func updateUIView(_ view: WF2TouchView, context: Context) { view.layout = layout }
    }

    /// One raw multi-touch view; a beginning touch owns its region until it ends.
    private final class WF2TouchView: UIView {
        private weak var gyro: GyroAimController?
        var layout: WF2Layout
        private var ids: [ObjectIdentifier: (id: UUID, region: WF2Region)] = [:]

        init(gyro: GyroAimController, layout: WF2Layout) {
            self.gyro = gyro
            self.layout = layout
            super.init(frame: .zero)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { return nil }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            // The first accepted gate touch owns it; other fingers can still drive the pedals.
            for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
                let point = touch.location(in: self)
                guard let gyro, let region = layout.region(at: point, shifterOpen: gyro.wf2Display.shifterOpen) else { continue }
                let id = UUID()
                ids[ObjectIdentifier(touch)] = (id, region)
                if layout.analog, region == .clutch {
                    let sign: Double = window?.windowScene?.interfaceOrientation == .landscapeRight ? -1 : 1
                    gyro.beginWF2Clutch(id, at: point, layout: layout, pitchSign: sign)
                } else if layout.analog, region == .gate || region == .up || region == .down {
                    gyro.beginWF2AnalogShift(id, at: point, layout: layout)
                } else if region == .gate {
                    gyro.beginWF2Gate(id, at: point, layout: layout)
                } else {
                    gyro.beginWF2Touch(id, in: region, level: layout.pedalLevel(at: point.y, for: region))
                }
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                guard let owned = ids[ObjectIdentifier(touch)] else { continue }
                // Keep the trajectory for the gate and RESET; pedals use the latest level.
                let tracksPath = owned.region == .gate || owned.region == .recovery
                    || (layout.analog && owned.region == .clutch)
                let samples = tracksPath ? event?.coalescedTouches(for: touch) ?? [touch] : [touch]
                for sample in samples {
                    let point = sample.location(in: self)
                    if layout.analog, owned.region == .clutch {
                        gyro?.moveWF2Clutch(owned.id, to: point)
                    } else if layout.analog, owned.region == .gate || owned.region == .up || owned.region == .down {
                        gyro?.moveWF2AnalogShift(owned.id, to: point)
                    } else if owned.region == .gate {
                        gyro?.moveWF2Gate(owned.id, to: point)
                    } else {
                        gyro?.moveWF2Touch(owned.id, to: layout.region(at: point), level: layout.pedalLevel(at: point.y, for: owned.region))
                    }
                }
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches, event: event, cancelled: false)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            release(touches, event: event, cancelled: true)
        }

        private func release(_ touches: Set<UITouch>, event: UIEvent?, cancelled: Bool) {
            var released: [UUID] = []
            var gateLifts: [UUID: CGPoint] = [:]
            for touch in touches {
                guard let owned = ids.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
                released.append(owned.id)
                guard !cancelled else { continue }
                let point = touch.location(in: self)
                let earlier = (event?.coalescedTouches(for: touch) ?? []).dropLast()
                if layout.analog, owned.region == .clutch {
                    for sample in earlier { gyro?.moveWF2Clutch(owned.id, to: sample.location(in: self)) }
                    gateLifts[owned.id] = point
                } else if owned.region == .gate {
                    for sample in earlier {
                        let p = sample.location(in: self)
                        if layout.analog { gyro?.moveWF2AnalogShift(owned.id, to: p) }
                        else { gyro?.moveWF2Gate(owned.id, to: p) }
                    }
                    gateLifts[owned.id] = point
                } else if layout.analog, owned.region == .up || owned.region == .down {
                    gateLifts[owned.id] = point
                }
            }
            gyro?.endWF2Touches(released, gateLifts: gateLifts)
        }
    }
#endif
