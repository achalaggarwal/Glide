import SwiftUI
import GlideCore

/// Positions use points from the top center of the face. Each key draws its
/// own highlight and owns its hit area, including the four sectors of the rim.
struct RemoteView: View {
    @ObservedObject var activity: RemoteActivity
    let highlight: Control?
    let hasClickpad: Bool
    let menuRing: Bool
    @Binding var hover: Control?
    var select: (Control) -> Void

    private func ring(_ item: Control) -> Color {
        if activity.held.contains(item) { return Color(red: 0.34, green: 0.93, blue: 0.81) }
        if highlight == item || hover == item { return Color(red: 0.39, green: 0.75, blue: 1) }
        return .clear
    }

    var body: some View {
        Group {
            if hasClickpad { clickpadRemote } else { touchSurfaceRemote }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var touchSurfaceRemote: some View {
        let shell = RoundedRectangle(cornerRadius: 23, style: .continuous)
        return ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                Color.black
                // Glossy lower glass, separated from the matte Touch surface.
                Path { path in
                    path.move(to: CGPoint(x: 17, y: 188))
                    path.addLine(to: CGPoint(x: 130, y: 188))
                    path.addLine(to: CGPoint(x: 130, y: 430))
                    path.addLine(to: CGPoint(x: 101, y: 430))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [Color(white: 0.72), Color(white: 0.25), .black],
                                     startPoint: UnitPoint(x: 0.85, y: 0.44),
                                     endPoint: UnitPoint(x: 0.45, y: 0.89)))
                Button { select(.click) } label: {
                    ZStack(alignment: .top) {
                        LinearGradient(colors: [Color(white: 0.245), Color(white: 0.16), Color(white: 0.2)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay(FineGrain())
                        microphonePort.offset(y: 13)
                        if let p = activity.contact {
                            contact.position(x: 9 + p.x * 112, y: 9 + p.y * 120)
                        }
                        UnevenRoundedRectangle(topLeadingRadius: 23, topTrailingRadius: 23, style: .continuous)
                            .strokeBorder(ring(.click), lineWidth: 2)
                    }
                    .frame(height: 188)
                    .contentShape(Rectangle())
                }
                .remoteButton(.click, hover: $hover, hasClickpad: false)
            }
            .frame(width: 130, height: 430)
            .clipShape(shell)
            .overlay(shell.strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.23), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.22), radius: 10, y: 9)

            key(.menu) { Text("MENU").font(.system(size: 9.5)) }
                .offset(x: -29, y: 136.5)
            key(.tv) { mark(.tv) }.offset(x: 29, y: 136.5)
            key(.siri) { Image(systemName: "mic.fill").font(.system(size: 16)) }
                .offset(x: -29, y: 192.5)
            key(.playPause) { Image(systemName: "playpause.fill").font(.system(size: 11.5)) }
                .offset(x: -29, y: 248.5)
            volumeKeys.offset(x: 29, y: 192.5)
        }
    }

    private var clickpadRemote: some View {
        let shell = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ZStack(alignment: .top) {
            shell.fill(LinearGradient(
                colors: [Color(red: 0.94, green: 0.945, blue: 0.95),
                         Color(red: 0.855, green: 0.86, blue: 0.87),
                         Color(red: 0.715, green: 0.72, blue: 0.73),
                         Color(red: 0.62, green: 0.625, blue: 0.635)],
                startPoint: UnitPoint(x: 0.75, y: 0), endPoint: UnitPoint(x: 0.46, y: 1)))
                .overlay(FineGrain().clipShape(shell))
                .overlay(shell.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25), .black.opacity(0.09)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
                .overlay(shell.strokeBorder(.black.opacity(0.11), lineWidth: 0.5))
                .frame(width: 121, height: 472)
                .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.16), radius: 10, y: 9)

            microphonePort.offset(y: 22.5)
            Button { select(.power) } label: {
                Circle().strokeBorder(Color(white: 0.27), lineWidth: 0.7)
                    .overlay(Image(systemName: "power").font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(white: 0.12)))
                    .overlay(Circle().strokeBorder(ring(.power), lineWidth: 2))
                    .frame(width: 21.5, height: 21.5)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .remoteButton(.power, hover: $hover, hasClickpad: true)
            .offset(x: 36.5, y: 8)
            clickpad.offset(y: 44.5)
            key(.menu) { mark(.menu) }.offset(x: -26, y: 156.5)
            key(.tv) { mark(.tv) }.offset(x: 26, y: 156.5)
            key(.playPause) { mark(.playPause) }.offset(x: -26, y: 208)
            key(.mute) { Image(systemName: "speaker.slash").font(.system(size: 12)) }
                .offset(x: -26, y: 259.5)
            volumeKeys.offset(x: 26, y: 208)
            sideKey.offset(x: 71.5, y: 70.5)
        }
        // Keep the extra hit area for the side key inside the parent frame.
        .frame(width: 172, height: 472)
    }

    private var sideKey: some View {
        Button { select(.siri) } label: {
            HStack(spacing: 4) {
                Capsule().fill(LinearGradient(
                    colors: [.white, Color(white: 0.76), Color(white: 0.93), Color(white: 0.68)],
                    startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(.black.opacity(0.18), lineWidth: 0.5))
                    .overlay(Capsule().fill(ring(.siri)))
                    .shadow(color: .black.opacity(0.16), radius: 0.7, x: 0.5, y: 0.5)
                    .frame(width: 4, height: 50)
                Image(systemName: "mic.fill").foregroundStyle(ring(.siri))
            }
            .frame(width: 24, height: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .remoteButton(.siri, hover: $hover, hasClickpad: true)
    }

    private var microphonePort: some View {
        Capsule().fill(Color(white: 0.055))
            .overlay(Capsule().strokeBorder(.black.opacity(0.65), lineWidth: 0.6))
            .frame(width: hasClickpad ? 7.5 : 8.5, height: 3)
            .shadow(color: .white.opacity(0.5), radius: 0.4, y: 0.5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var contact: some View {
        Circle().fill(.mint).frame(width: 14, height: 14)
            .shadow(color: .mint, radius: 5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var clickpad: some View {
        let radius = ClickpadSector.radius
        let center = ClickpadSector.centerRadius
        return ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.03), Color(white: 0.17), Color(white: 0.09)],
                                         center: .center, startRadius: 24, endRadius: radius))
                .overlay(Circle().fill(LinearGradient(
                    colors: [.white.opacity(0.17), .clear, .black.opacity(0.1)],
                    startPoint: .top, endPoint: UnitPoint(x: 0.25, y: 0.48))))
                .overlay(Circle().strokeBorder(.black.opacity(0.72), lineWidth: 0.6))
                .shadow(color: .white.opacity(0.8), radius: 0.3, y: 0.65)
            direction(.ringUp, angle: 0)
            direction(.ringRight, angle: 90)
            direction(.ringDown, angle: 180)
            direction(.ringLeft, angle: 270)
            Button { select(.click) } label: {
                Circle().fill(LinearGradient(colors: [Color(white: 0.09), Color(white: 0.205)],
                                              startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(.black.opacity(0.9), lineWidth: 0.85))
                    .overlay(Circle().strokeBorder(ring(.click), lineWidth: 2))
                    .shadow(color: .white.opacity(0.20), radius: 0.35, y: 0.55)
                    .frame(width: center * 2, height: center * 2)
                    .contentShape(Circle())
            }
            .remoteButton(.click, hover: $hover, hasClickpad: true)
            if let p = activity.contact {
                let dx = 2 * p.x - 1, dy = 2 * p.y - 1
                let scale = (radius - 7) / max(1, hypot(dx, dy))
                contact.offset(x: dx * scale, y: dy * scale)
            }
        }
        .frame(width: radius * 2, height: radius * 2)
    }

    private func direction(_ item: Control, angle: Double) -> some View {
        let sector = ClickpadSector()
        let radius = ClickpadSector.radius
        let height = radius - ClickpadSector.centerRadius / CGFloat(2).squareRoot()
        return Button { select(item) } label: {
            sector.fill(ring(item).opacity(0.22))
                .overlay(sector.stroke(ring(item), lineWidth: 1.8))
                .overlay(alignment: .top) {
                    Circle().fill(.white.opacity(0.95)).frame(width: 2.5, height: 2.5)
                        .padding(.top, 5)
                }
                .frame(width: radius * CGFloat(2).squareRoot(), height: height)
                .contentShape(sector)
        }
        .remoteButton(item, hover: $hover, hasClickpad: true)
        .frame(width: radius * 2, height: radius * 2, alignment: .top)
        .rotationEffect(.degrees(angle))
    }

    private var volumeKeys: some View {
        let height: CGFloat = hasClickpad ? 94.5 : 102
        return VStack(spacing: 0) {
            ForEach([Control.volumeUp, .volumeDown]) { item in
                Button { select(item) } label: {
                    mark(item)
                        .offset(y: (item == .volumeUp ? -1 : 1) * (hasClickpad ? 2.1 : 2.5))
                        .frame(width: 42, height: height / 2)
                        .overlay(Circle().strokeBorder(ring(item), lineWidth: 2))
                        .contentShape(Rectangle())
                }
                .remoteButton(item, hover: $hover, hasClickpad: hasClickpad)
            }
        }
        .background(keySurface(RoundedRectangle(cornerRadius: 21, style: .circular)))
    }

    private func keySurface<S: InsettableShape>(_ shape: S) -> some View {
        shape.fill(LinearGradient(colors: [Color(white: 0.105), Color(white: hasClickpad ? 0.14 : 0.19)],
                                  startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.black.opacity(0.82), lineWidth: 0.75))
            .overlay(shape.inset(by: 0.6).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.32), .clear], startPoint: .top, endPoint: .center),
                lineWidth: 0.55))
            .shadow(color: hasClickpad ? .white.opacity(0.76) : .black.opacity(0.65), radius: 0.35, y: 0.6)
    }

    private func key<Label: View>(_ item: Control, @ViewBuilder label: () -> Label) -> some View {
        let diameter: CGFloat = hasClickpad ? 43 : 46
        return Button { select(item) } label: {
            label().foregroundStyle(.white.opacity(0.96))
                .frame(width: diameter, height: diameter)
                .background(keySurface(Circle()))
                .overlay {
                    if item == .menu && !hasClickpad && menuRing {
                        Circle().strokeBorder(.white.opacity(0.86), lineWidth: 2.6)
                    }
                }
                .overlay(Circle().strokeBorder(ring(item), lineWidth: 2))
                .contentShape(Circle())
        }
        .remoteButton(item, hover: $hover, hasClickpad: hasClickpad)
    }

    // Thin, outlined markings at the scale of the physical keycaps.
    private func mark(_ item: Control) -> some View {
        Path { p in
            func line(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat) {
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: u, y: v))
            }
            switch item {
            case .menu:
                line(11, 3.5, 5.5, 9)
                p.addLine(to: CGPoint(x: 11, y: 14.5))
            case .tv:
                p.addRoundedRect(in: CGRect(x: 2.6, y: 4.2, width: 12.8, height: 8.2),
                                 cornerSize: CGSize(width: 0.9, height: 0.9))
                line(6.5, 14.4, 11.5, 14.4)
            case .playPause:
                line(2, 5, 9, 9)
                p.addLine(to: CGPoint(x: 2, y: 13))
                p.closeSubpath()
                line(12, 5, 12, 13)
                line(15.5, 5, 15.5, 13)
            case .volumeUp, .volumeDown:
                line(4, 9, 14, 9)
                if item == .volumeUp { line(9, 4, 9, 14) }
            default: break
            }
        }
        .stroke(.white.opacity(0.96), style: StrokeStyle(lineWidth: item == .playPause ? 0.9 : 1.1,
                                                        lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 18)
        .scaleEffect(hasClickpad ? 1 : 1.1)
    }
}

private extension View {
    func remoteButton(_ item: Control, hover: Binding<Control?>, hasClickpad: Bool) -> some View {
        buttonStyle(.plain)
            .onHover { inside in
                if inside { hover.wrappedValue = item }
                else if hover.wrappedValue == item { hover.wrappedValue = nil }
            }
            .accessibilityLabel(item.label(hasClickpad: hasClickpad))
    }
}

/// A small, fixed tile keeps the anodized finish steady during touch updates.
private struct FineGrain: View {
    private static let tile: CGImage? = {
        let side = 96
        var seed: UInt32 = 187
        let bytes = Data((0..<(side * side)).map { _ -> UInt8 in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(seed >> 24)
        })
        guard let source = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 2).resizable(resizingMode: .tile)
                .opacity(0.036).allowsHitTesting(false)
        }
    }
}

private struct ClickpadSector: Shape {
    static let radius: CGFloat = 54
    static let centerRadius: CGFloat = 30.5

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.minY + Self.radius)
        var path = Path()
        path.addArc(center: center, radius: Self.radius, startAngle: .degrees(-135),
                    endAngle: .degrees(-45), clockwise: false)
        path.addArc(center: center, radius: Self.centerRadius, startAngle: .degrees(-45),
                    endAngle: .degrees(-135), clockwise: true)
        path.closeSubpath()
        return path
    }
}
