// UniXNU tablet keyboard. The 78 key shapes and positions come from the
// original keyboard. The contact surface uses this same table for hit testing.
import AppKit
import SwiftUI

enum KeyboardTheme: String { case dark, light }
final class KeyHighlight: ObservableObject {
    @Published var down = false
    @Published var latched = false
}

final class PanelPresentation: ObservableObject {
    @Published var frozenWidth: CGFloat?
}

final class VirtualKeyboardModel {
    // Keep modifier feedback local. Toggling Shift changes just its two keycaps.
    private(set) var latched: UInt32 = 0 {
        didSet {
            let changed = oldValue ^ latched
            for (index, bit) in KeyDeck.modifiers where bit & changed != 0 {
                highlights[index].latched = (bit & latched) != 0
            }
        }
    }
    var capsLocked = false {
        didSet {
            if capsLocked != oldValue { highlights[KeyDeck.caps].latched = capsLocked }
        }
    }
    var onKey: ((Stroke) -> Void)?
    var onHide: (() -> Void)?
    private var contacts = TouchState()
    private let repeater = KeyRepeater()
    let highlights = KeyDeck.keys.map { _ in KeyHighlight() }
    private func flush(_ events: [KeyOutput]) {
        if latched != contacts.latched { latched = contacts.latched }
        for event in events {
            switch event {
            case .send(let stroke): onKey?(stroke)
            case .hide: onHide?()
            }
        }
    }
    func begin(_ hits: [TouchBinding]) {
        let events = contacts.begin(hits)
        for hit in hits where contacts.index(for: hit.id) == hit.index {
            if !highlights[hit.index].down { highlights[hit.index].down = true }
            if hit.action.repeats {
                repeater.begin(hit.id) { [weak self] in
                    guard let self else { return }
                    let events = self.contacts.repeatKey(hit.id)
                    self.flush(events)
                }
            }
        }
        flush(events)
    }
    func end(_ id: Int, cancelled: Bool) {
        guard let index = contacts.index(for: id) else { return }
        repeater.end(id)
        let events = contacts.end(id, cancelled: cancelled)
        if !contacts.isHeld(index) { highlights[index].down = false }
        flush(events)
    }
    // Fallback for keyboard access / VoiceOver button activation.
    func activate(_ index: Int) {
        begin([TouchBinding(id: -1, index: index, action: KeyDeck.keys[index].action)])
        end(-1, cancelled: false)
    }
    func cancelContacts() {
        repeater.stop()
        let events = contacts.cancelContacts()
        for h in highlights where h.down { h.down = false }
        flush(events)
    }
    func reset() {
        repeater.stop()
        contacts = TouchState()
        if latched != 0 { latched = 0 }
        for h in highlights where h.down { h.down = false }
    }
}


/// One legend element (a letter, an icon, a word…) inside a key.
///
/// Every number is in reference pixels of the 821×338 keyboard block measured
/// on the Apple photo; the view multiplies them by \`scale\` (752/821):
///   size      font size (for shapes: the diameter)
///   dx / dy   offset of the element's frame centre from the key's centre
///
/// A text frame is taller than its ink (ascent + descent), so dx/dy are not
/// simply "ink centre − key centre": they were calibrated against the ink bbox
/// measured on the reference photo (.tmp/kbtool/measure).
private struct Legend {
    var size: CGFloat = 0
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var weight: Font.Weight = .regular
    var opacity: Double = 1
    var tracking: CGFloat = 0

    static let letterTop = Legend(size: 15, dy: 0.5)
    static let letterHome = Legend(size: 15)
    static let letterBottom = Legend(size: 15, dy: 0.25)
    static let digit = Legend(size: 15.5, dy: 9)

    /// Shifted symbol above a digit on the number row.
    static func numSymbol(_ dy: CGFloat, size: CGFloat = 10.5, dx: CGFloat = 0) -> Legend {
        Legend(size: size, dx: dx, dy: dy)
    }

    /// "F1"…"F12" under the function-row icon.
    static func fCaption(_ dx: CGFloat = 0) -> Legend {
        Legend(size: 6.5, dx: dx, dy: 13, weight: .semibold, opacity: 0.75, tracking: 0.3)
    }

    /// "control" / "option" / "command" under the modifier symbol.
    static func word(_ dx: CGFloat, _ dy: CGFloat) -> Legend {
        Legend(size: 9.5, dx: dx, dy: dy, weight: .medium, opacity: 0.85)
    }
}

private enum KeyFace {
    case text(String, Legend)
    case letter(String, Legend)
    case dual(top: (String, Legend), bottom: (String, Legend))
    case f(symbol: String, caption: String, icon: Legend, captionLegend: Legend)
    case f3(icon: Legend, caption: Legend)
    case glyph(String, Legend)
    case caps(glyph: Legend, dot: Legend)
    case word(symbol: (String, Legend), caption: (String, Legend))
    case fn(globe: Legend, text: Legend)
    case touchID(Legend)
    case space
    case arrow(String, Legend)
}

fileprivate struct KeyItem {
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let h: CGFloat
    let face: KeyFace
    let action: KeyAction
}

/// Button style for one key: draws the keycap behind the legends and lets the
/// legends ride on the face when it sinks.
private struct KeyCapButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let travel: CGFloat
    let contact: KeyHighlight
    let forcePressed: Bool
    let cap: (Bool, Bool) -> AnyView

    func makeBody(configuration: Configuration) -> some View {
        KeyFeedback(config: configuration, style: self, contact: contact)
    }
}

private struct KeyFeedback: View {
    let config: ButtonStyleConfiguration
    let style: KeyCapButtonStyle
    @ObservedObject var contact: KeyHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let pressed = config.isPressed || style.forcePressed || contact.down
        return config.label
            .offset(y: pressed ? style.travel : 0)
            .background(style.cap(pressed, contact.latched))
            .contentShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
            .animation(pressed || reduceMotion ? nil : .easeOut(duration: 0.075), value: pressed)
    }
}

private struct CapsLight: View {
    @ObservedObject var contact: KeyHighlight
    let off: Color
    let on: Color
    var body: some View { Circle().fill(contact.latched ? on : off) }
}

/// Long-press key repeat: after a short hold the key fires again at a steady
/// rate until it is released (characters, space, delete and the arrow keys).
private final class KeyRepeater: ObservableObject {
    private var timers: [Int: Timer] = [:]
    private var actions: [Int: () -> Void] = [:]

    func begin(_ id: Int, _ action: @escaping () -> Void) {
        guard timers[id] == nil else { return }
        actions[id] = action
        let first = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.startRepeating(id)
        }
        RunLoop.main.add(first, forMode: .common)
        timers[id] = first
    }

    private func startRepeating(_ id: Int) {
        guard let action = actions[id] else { return }
        timers[id]?.invalidate()
        action()
        guard actions[id] != nil else { return }
        let steady = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in
            self?.actions[id]?()
        }
        RunLoop.main.add(steady, forMode: .common)
        timers[id] = steady
    }

    func stop() {
        timers.values.forEach { $0.invalidate() }
        timers.removeAll()
        actions.removeAll()
    }

    func end(_ id: Int) {
        timers[id]?.invalidate()
        timers[id] = nil
        actions[id] = nil
    }
}

// Only the V34 capsule is visible. Use the system's adaptive foreground
// outside the tray's fixed theme. The opaque ink covers the material and
// the final clip discards its rim. DragHandleView owns the larger hit area.
private struct KeyboardGrip: View {
    let mark: CGRect
    let theme: KeyboardTheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // A neutral wash inside the mark keeps at least 10% contrast on
        // solid white or black even if the compositor cannot sample behind
        // this window. With the expected foreground, keep V34's 38/28%.
        let target = contrast == .increased || reduceTransparency ? 0.68 : (theme == .dark ? 0.38 : 0.28)
        Rectangle()
            .fill(.primary)
            .frame(width: mark.width + 16, height: mark.height + 16)
            .glassEffect(.regular, in: .rect)
            .frame(width: mark.width, height: mark.height)
            .opacity((target - 0.10) / 0.80)
            .overlay(Color(white: 0.5).opacity(0.20))
            .clipShape(Capsule())
            .position(x: mark.midX, y: mark.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct VirtualKeyboardView: View {
    let model: VirtualKeyboardModel
    @ObservedObject var presentation: PanelPresentation
    var previewPressed: Set<Int> = []
    var previewLatched: Set<Int> = []
    var theme: KeyboardTheme = .dark

    var body: some View {
        GeometryReader { geo in
            let layout = KeyboardGeometry(width: geo.size.width)
            let stable = KeyboardGeometry(width: presentation.frozenWidth ?? layout.width)
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: geo.size.width, height: geo.size.height)
                KeyboardGrip(mark: layout.mark, theme: theme)
                    .frame(width: layout.width, height: KeyboardGeometry.header)
                KeyboardPanel(zoom: stable.zoom, model: model, theme: theme,
                              previewPressed: previewPressed, previewLatched: previewLatched)
                    .equatable()
                    .environment(\.colorScheme, theme == .dark ? .dark : .light)
                    .scaleEffect(layout.width / max(1, stable.width), anchor: .topLeading)
                    .frame(width: layout.tray.width, height: layout.tray.height, alignment: .topLeading)
                    .offset(x: layout.tray.minX, y: layout.tray.minY)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}


/// The keyboard itself at a given zoom, laid out at its real size (not a
/// render-time scale) so text and keycaps stay crisp at any window size.
private struct KeyboardPanel: View, Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.model === b.model && a.theme == b.theme && a.zoom == b.zoom
            && a.previewPressed == b.previewPressed && a.previewLatched == b.previewLatched
    }
    let zoom: CGFloat
    let model: VirtualKeyboardModel
    let theme: KeyboardTheme
    var previewPressed: Set<Int> = []
    var previewLatched: Set<Int> = []


    private let kbWidth: CGFloat
    private let kbHeight: CGFloat
    private let scale: CGFloat
    private var isDark: Bool { theme == .dark }
    private var legendColor: Color { isDark ? Color(white: 0.76) : Color(white: 0.42) }  // legend in the recess
    private var legendEdge: Color { isDark ? Color(white: 0.35) : Color(white: 0.62) }   // caps indicator accent

    init(zoom: CGFloat, model: VirtualKeyboardModel, theme: KeyboardTheme, previewPressed: Set<Int>, previewLatched: Set<Int>) {
        self.zoom = zoom
        self.model = model
        self.theme = theme
        self.previewPressed = previewPressed
        self.previewLatched = previewLatched
        // Key well 822x343.1: top margin 12 units (visible), the other
        // three 10 units. The top bevel sliver sticks 1.1 units above the
        // key frame; the dark side wall reads as part of the well.
        // key table: x 10..812, y 9..329; keys are shifted down 4.1 units.
        kbWidth = 752 * zoom * 822 / 821
        kbHeight = kbWidth * 343.1 / 822
        scale = kbWidth / 822
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(KeyDeck.keys.indices, id: \.self) { index in
                keyView(KeyDeck.keys[index], index: index)
            }
        }
        .frame(width: kbWidth, height: kbHeight, alignment: .topLeading)
        .background(
            ZStack {
                isDark ? Color(red: 0.055, green: 0.056, blue: 0.061) : Color(white: 0.83)
                // The tray is recessed: its top edge shades the first few points.
                RoundedRectangle(cornerRadius: 12 * zoom, style: .continuous)
                    .fill(LinearGradient(stops: [
                        .init(color: .black.opacity(isDark ? 0.50 : 0.18), location: 0),
                        .init(color: .black.opacity(0), location: 0.09)
                    ], startPoint: .top, endPoint: .bottom))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12 * zoom, style: .continuous))
    }

    private func keyView(_ key: KeyItem, index: Int) -> some View {
        let preview = previewLatched.contains(index)
        return Button(action: { model.activate(index) }) {
            keyFace(key.face, key: key)
                .frame(width: key.w * scale, height: key.h * scale)
        }
        .buttonStyle(KeyCapButtonStyle(
            cornerRadius: 6.5 * scale,
            travel: 2.4 * scale,
            contact: model.highlights[index],
            forcePressed: previewPressed.contains(index),
            cap: { AnyView(keycap(pressed: $0, latched: preview || $1)) }
        ))
        .frame(width: key.w * scale, height: key.h * scale)
        .offset(x: key.x * scale, y: (key.y + 4.1) * scale)
    }

    private func keycap(pressed: Bool, latched: Bool) -> some View {
        let r = 6.5 * scale
        let d = 2.4 * scale
        let faceY = pressed ? d : 0     // the face travels its full height into the tray
        return ZStack {
            // Shadow: wide when raised, tight contact shadow when pressed.
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(isDark ? Color.black.opacity(pressed ? 0.45 : 0.60) : Color.black.opacity(pressed ? 0.10 : 0.14))
                .shadow(color: .black.opacity(isDark ? (pressed ? 0.22 : 0.62) : (pressed ? 0.06 : 0.18)),
                        radius: (pressed ? 0.5 : 2.6) * scale,
                        x: 0, y: (pressed ? 0.25 : 2.0) * scale)
            // Flat side wall: nearly gone at the bottom of the travel.
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(isDark ? Color(white: pressed ? 0.020 : 0.035) : Color(white: pressed ? 0.77 : 0.72))
                .offset(y: pressed ? d * 0.15 : d)
            // Bevel edges without gradients: a lit sliver on the top edge when
            // raised; when pressed it turns into the shadow of the hole's rim.
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(isDark ? Color(white: pressed ? 0.010 : 0.36) : (pressed ? Color(white: 0.70) : Color.clear))
                .offset(y: faceY - 1.1 * scale)
            // Dark sliver under the bottom edge of the face.
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(isDark ? Color(white: 0.025) : Color(white: 0.88))
                .offset(y: faceY + 1.2 * scale)
            // Flat matte face: no gradients.
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(faceColor(pressed: pressed, latched: latched))
                .overlay(
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .strokeBorder(isDark ? Color.black.opacity(pressed ? 0.30 : 0.55) : Color.black.opacity(pressed ? 0.05 : 0.09), lineWidth: 1)
                )
                .offset(y: faceY)
        }
    }

    /// Matte key face colours (flat): pressed lighter, latched slightly brighter.
    private func faceColor(pressed: Bool, latched: Bool) -> Color {
        if isDark {
            if pressed { return Color(white: 0.225) }
            if latched { return Color(white: 0.190) }
            return Color(white: 0.120)
        }
        if pressed { return Color(white: 0.870) }
        if latched { return Color(white: 0.900) }
        return Color(white: 0.960)
    }

    /// Neutral grey with the same slight cool cast as the tray.
    private func shade(_ v: CGFloat) -> Color { Color(red: v, green: v, blue: v * 1.06) }

    @ViewBuilder private func keyFace(_ face: KeyFace, key: KeyItem) -> some View {
        switch face {
        case .text(let title, let l):
            placed(Text(title), l, key)
        case .letter(let ch, let l):
            placed(Text(ch.uppercased()), l, key)
        case .dual(let top, let bottom):
            ZStack(alignment: .topLeading) {
                placed(Text(top.0), top.1, key)
                placed(Text(bottom.0), bottom.1, key)
            }
        case .f(let symbol, let caption, let icon, let captionLegend):
            ZStack(alignment: .topLeading) {
                placed(Image(systemName: symbol), icon, key)
                placed(Text(caption), captionLegend, key)
            }
        case .f3(let icon, let caption):
            ZStack(alignment: .topLeading) {
                carved(missionControl, opacity: 1)
                    .frame(width: key.w * scale, height: key.h * scale, alignment: .center)
                    .offset(x: icon.dx * scale, y: icon.dy * scale)
                placed(Text("F3"), caption, key)
            }
        case .glyph(let symbol, let l):
            placed(Image(systemName: symbol), l, key)
        case .caps(let glyph, let dot):
            ZStack(alignment: .topLeading) {
                placed(Image(systemName: "capslock"), glyph, key)
                CapsLight(contact: model.highlights[KeyDeck.caps],
                          off: legendColor.opacity(dot.opacity), on: legendEdge)
                    .frame(width: dot.size * scale, height: dot.size * scale)
                    .frame(width: key.w * scale, height: key.h * scale, alignment: .center)
                    .offset(x: dot.dx * scale, y: dot.dy * scale)
            }
        case .word(let symbol, let caption):
            ZStack(alignment: .topLeading) {
                placed(Image(systemName: symbol.0), symbol.1, key)
                placed(Text(caption.0), caption.1, key)
            }
        case .fn(let globe, let text):
            ZStack(alignment: .topLeading) {
                placed(Image(systemName: "globe"), globe, key)
                placed(Text("fn"), text, key)
            }
        case .touchID(let l):
            ZStack {
                touchIDRing(diameter: l.size)
                // The top-right key closes the keyboard: an engraved xmark
                // (same carved glyph treatment as the legends) inside the ring.
                carved(
                    Image(systemName: "xmark")
                        .font(.system(size: l.size * 0.36, weight: .medium)),
                    opacity: 1
                )
            }
                .frame(width: key.w * scale, height: key.h * scale, alignment: .center)
                .offset(x: l.dx * scale, y: l.dy * scale)
        case .space:
            Color.clear
        case .arrow(let symbol, let l):
            placed(Image(systemName: symbol), l, key)
        }
    }

    /// Centres a text legend on its key, then applies the legend's dx/dy.
    private func placed(_ text: Text, _ l: Legend, _ key: KeyItem) -> some View {
        let glyph = text
            .font(.system(size: l.size * scale, weight: l.weight))
            .tracking(l.tracking * scale)
            .fixedSize()
        return carved(glyph, opacity: l.opacity)
            .frame(width: key.w * scale, height: key.h * scale, alignment: .center)
            .offset(x: l.dx * scale, y: l.dy * scale)
    }

    /// Engraved legend: the glyph is the dark recess and a thin lit lip sits
    /// just below it (light from above). Flat colours only.
    private func carved<V: View>(_ content: V, opacity: CGFloat) -> some View {
        ZStack {
            // Faint lit lip at the bottom of the groove.
            content
                .foregroundStyle(isDark ? Color(white: 0.80).opacity(opacity * 0.30) : Color.white.opacity(opacity * 0.60))
                .offset(y: 0.55 * scale)
            // Dark inner shadow at the top of the groove.
            content
                .foregroundStyle(Color.black.opacity(isDark ? opacity * 0.90 : opacity * 0.25))
                .offset(y: -0.45 * scale)
            // Crisp white legend in the recess.
            content
                .foregroundStyle(legendColor.opacity(opacity))
        }
    }

    /// Same for SF Symbols, whose image frame is already tight around the glyph.
    private func placed(_ image: Image, _ l: Legend, _ key: KeyItem) -> some View {
        let glyph = image
            .font(.system(size: l.size * scale, weight: l.weight))
            .fixedSize()
        return carved(glyph, opacity: l.opacity)
            .frame(width: key.w * scale, height: key.h * scale, alignment: .center)
            .offset(x: l.dx * scale, y: l.dy * scale)
    }

    /// F3 Mission Control: two stacked windows on the left, one tall window on
    /// the right (about 15×10 px on the reference photo).
    private var missionControl: some View {
        HStack(alignment: .center, spacing: 1.6 * scale) {
            VStack(spacing: 1.0 * scale) {
                ForEach(0..<2, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.1 * scale, style: .continuous)
                        .strokeBorder(legendColor, lineWidth: 0.8 * scale)
                        .frame(width: 9.0 * scale, height: 4.3 * scale)
                }
            }
            RoundedRectangle(cornerRadius: 1.1 * scale, style: .continuous)
                .strokeBorder(legendColor, lineWidth: 0.8 * scale)
                .frame(width: 4.4 * scale, height: 9.6 * scale)
        }
    }

    /// Touch ID: a recessed disc whose rim catches light at the top and bottom.
    private func touchIDRing(diameter: CGFloat) -> some View {
        let ring: [CGFloat] = isDark ? [0.56, 0.27, 0.10, 0.08, 0.25, 0.48] : [0.40, 0.20, 0.08, 0.06, 0.18, 0.34]
        return Circle()
            .fill(LinearGradient(colors: isDark ? [Color(white: 0.055), Color(white: 0.085)]
                                                   : [Color(white: 0.84), Color(white: 0.93)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(stops: [
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[0]), location: 0),
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[1]), location: 0.17),
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[2]), location: 0.34),
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[3]), location: 0.66),
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[4]), location: 0.83),
                            .init(color: (isDark ? Color.white : Color.black).opacity(ring[5]), location: 1)
                        ], startPoint: .top, endPoint: .bottom),
                        lineWidth: 2.2 * scale)
            )
            .frame(width: diameter * scale, height: diameter * scale)
    }
}

enum KeyDeck {
    fileprivate static let keys: [KeyItem] = [
        // Function row: icon near the top, "Fn" caption near the bottom.
        KeyItem(x: 10, y: 9, w: 76, h: 48, face: .text("esc", .init(size: 10.5, dx: -22.5, dy: 12.5, weight: .medium)), action: .code(0x29)),
        KeyItem(x: 94, y: 9, w: 47, h: 48, face: .f(symbol: "sun.min", caption: "F1", icon: .init(size: 10.5, dx: -0.5, dy: -7), captionLegend: .fCaption(0.5)), action: .code(0x3a)),
        KeyItem(x: 149, y: 9, w: 48, h: 48, face: .f(symbol: "sun.max", caption: "F2", icon: .init(size: 10.7, dx: 0.2, dy: -6.3), captionLegend: .fCaption(1)), action: .code(0x3b)),
        KeyItem(x: 205, y: 9, w: 48, h: 48, face: .f3(icon: .init(dx: 0, dy: -7), caption: .fCaption()), action: .code(0x3c)),
        KeyItem(x: 261, y: 9, w: 48, h: 48, face: .f(symbol: "magnifyingglass", caption: "F4", icon: .init(size: 10.3, dx: 0, dy: -7), captionLegend: .fCaption(1)), action: .code(0x3d)),
        KeyItem(x: 317, y: 9, w: 48, h: 48, face: .f(symbol: "mic", caption: "F5", icon: .init(size: 10, dx: 0, dy: -6), captionLegend: .fCaption()), action: .code(0x3e)),
        KeyItem(x: 373, y: 9, w: 48, h: 48, face: .f(symbol: "moon", caption: "F6", icon: .init(size: 10.8, dx: 0.5, dy: -7.5), captionLegend: .fCaption(0.5)), action: .code(0x3f)),
        KeyItem(x: 429, y: 9, w: 48, h: 48, face: .f(symbol: "backward", caption: "F7", icon: .init(size: 10.6, dx: -0.3, dy: -6.8), captionLegend: .fCaption()), action: .code(0x40)),
        KeyItem(x: 485, y: 9, w: 47, h: 48, face: .f(symbol: "playpause", caption: "F8", icon: .init(size: 10, dx: 0.5, dy: -7), captionLegend: .fCaption(0.5)), action: .code(0x41)),
        KeyItem(x: 540, y: 9, w: 48, h: 48, face: .f(symbol: "forward", caption: "F9", icon: .init(size: 10, dx: 0.5, dy: -7), captionLegend: .fCaption(0.5)), action: .code(0x42)),
        KeyItem(x: 596, y: 9, w: 48, h: 48, face: .f(symbol: "speaker.slash", caption: "F10", icon: .init(size: 10, dx: 1, dy: -6), captionLegend: .fCaption(0.5)), action: .code(0x43)),
        KeyItem(x: 652, y: 9, w: 48, h: 48, face: .f(symbol: "speaker.wave.1", caption: "F11", icon: .init(size: 11, dx: 0, dy: -6.5), captionLegend: .fCaption(0.5)), action: .code(0x44)),
        KeyItem(x: 708, y: 9, w: 48, h: 48, face: .f(symbol: "speaker.wave.3", caption: "F12", icon: .init(size: 10.5, dx: 0.25, dy: -6.5), captionLegend: .fCaption()), action: .code(0x45)),
        KeyItem(x: 764, y: 9, w: 48, h: 48, face: .touchID(.init(size: 29.5)), action: .hide),
        // Number row: small shifted symbol above, digit below.
        KeyItem(x: 10, y: 64, w: 48, h: 47, face: .dual(top: ("~", .numSymbol(-10.75, size: 13, dx: -0.5)), bottom: ("`", .init(size: 15.5, dy: 11))), action: .code(0x35)),
        KeyItem(x: 66, y: 64, w: 48, h: 47, face: .dual(top: ("!", .numSymbol(-10.5, size: 11.5, dx: -0.5)), bottom: ("1", .digit)), action: .code(0x1e)),
        KeyItem(x: 122, y: 64, w: 47, h: 47, face: .dual(top: ("@", .numSymbol(-10.5, dx: -0.5)), bottom: ("2", .digit)), action: .code(0x1f)),
        KeyItem(x: 177, y: 64, w: 48, h: 47, face: .dual(top: ("#", .numSymbol(-10.5, size: 11)), bottom: ("3", .digit)), action: .code(0x20)),
        KeyItem(x: 233, y: 64, w: 48, h: 47, face: .dual(top: ("$", .numSymbol(-10.5, size: 10)), bottom: ("4", .digit)), action: .code(0x21)),
        KeyItem(x: 289, y: 64, w: 48, h: 47, face: .dual(top: ("%", .numSymbol(-10.5, size: 10, dx: 0.5)), bottom: ("5", .digit)), action: .code(0x22)),
        KeyItem(x: 345, y: 64, w: 48, h: 47, face: .dual(top: ("^", .numSymbol(-8.75, size: 15, dx: -0.25)), bottom: ("6", .digit)), action: .code(0x23)),
        KeyItem(x: 401, y: 64, w: 48, h: 47, face: .dual(top: ("&", .numSymbol(-9.5, dx: -1)), bottom: ("7", .digit)), action: .code(0x24)),
        KeyItem(x: 457, y: 64, w: 48, h: 47, face: .dual(top: ("*", .numSymbol(-9.75, size: 15, dx: -0.5)), bottom: ("8", .digit)), action: .code(0x25)),
        KeyItem(x: 513, y: 64, w: 47, h: 47, face: .dual(top: ("(", .numSymbol(-10.5, dx: -0.5)), bottom: ("9", .digit)), action: .code(0x26)),
        KeyItem(x: 568, y: 64, w: 48, h: 47, face: .dual(top: (")", .numSymbol(-10.5, dx: 1)), bottom: ("0", .digit)), action: .code(0x27)),
        KeyItem(x: 624, y: 64, w: 48, h: 47, face: .dual(top: ("_", .numSymbol(-12, size: 16)), bottom: ("-", .init(size: 15.5, dy: 7.5))), action: .code(0x2d)),
        KeyItem(x: 680, y: 64, w: 48, h: 47, face: .dual(top: ("+", .numSymbol(-10.5, size: 14)), bottom: ("=", .init(size: 11.5, dy: 8))), action: .code(0x2e)),
        KeyItem(x: 736, y: 64, w: 76, h: 47, face: .glyph("delete.left", .init(size: 11.5, dx: 24, dy: 10, weight: .medium)), action: .code(0x2a)),
        // QWERTY row.
        KeyItem(x: 10, y: 118, w: 76, h: 47, face: .glyph("arrow.right.to.line", .init(size: 11, dx: -24.5, dy: 11.5, weight: .medium)), action: .code(0x2b)),
        KeyItem(x: 94, y: 118, w: 47, h: 47, face: .letter("q", .letterTop), action: .code(0x14)),
        KeyItem(x: 149, y: 118, w: 48, h: 47, face: .letter("w", .letterTop), action: .code(0x1a)),
        KeyItem(x: 205, y: 118, w: 48, h: 47, face: .letter("e", .letterTop), action: .code(0x08)),
        KeyItem(x: 261, y: 118, w: 48, h: 47, face: .letter("r", .letterTop), action: .code(0x15)),
        KeyItem(x: 317, y: 118, w: 48, h: 47, face: .letter("t", .letterTop), action: .code(0x17)),
        KeyItem(x: 373, y: 118, w: 48, h: 47, face: .letter("y", .letterTop), action: .code(0x1c)),
        KeyItem(x: 429, y: 118, w: 48, h: 47, face: .letter("u", .letterTop), action: .code(0x18)),
        KeyItem(x: 485, y: 118, w: 47, h: 47, face: .letter("i", .letterTop), action: .code(0x0c)),
        KeyItem(x: 541, y: 118, w: 47, h: 47, face: .letter("o", .letterTop), action: .code(0x12)),
        KeyItem(x: 596, y: 118, w: 48, h: 47, face: .letter("p", .letterTop), action: .code(0x13)),
        KeyItem(x: 652, y: 118, w: 48, h: 47, face: .dual(top: ("{", .init(size: 14, dx: 0.5, dy: -10.5)), bottom: ("[", .init(size: 14, dx: 0.5, dy: 9.5))), action: .code(0x2f)),
        KeyItem(x: 708, y: 118, w: 48, h: 47, face: .dual(top: ("}", .init(size: 14, dx: 0.5, dy: -10.5)), bottom: ("]", .init(size: 14, dx: 0.5, dy: 9.5))), action: .code(0x30)),
        KeyItem(x: 764, y: 118, w: 48, h: 47, face: .dual(top: ("|", .init(size: 14, dy: -11.5)), bottom: ("\\", .init(size: 14, dx: -0.5, dy: 9.5))), action: .code(0x31)),
        // Home row.
        KeyItem(x: 10, y: 172, w: 90, h: 48, face: .caps(glyph: .init(size: 11.5, dx: -31.5, dy: 10, weight: .medium), dot: .init(size: 4, dx: -35, dy: -13, opacity: 0.9)), action: .toggleCaps),
        KeyItem(x: 108, y: 172, w: 47, h: 48, face: .letter("a", .letterHome), action: .code(0x04)),
        KeyItem(x: 164, y: 172, w: 47, h: 48, face: .letter("s", .letterHome), action: .code(0x16)),
        KeyItem(x: 219, y: 172, w: 48, h: 48, face: .letter("d", .letterHome), action: .code(0x07)),
        KeyItem(x: 275, y: 172, w: 48, h: 48, face: .letter("f", .letterHome), action: .code(0x09)),
        KeyItem(x: 331, y: 172, w: 48, h: 48, face: .letter("g", .letterHome), action: .code(0x0a)),
        KeyItem(x: 387, y: 172, w: 48, h: 48, face: .letter("h", .letterHome), action: .code(0x0b)),
        KeyItem(x: 443, y: 172, w: 47, h: 48, face: .letter("j", .letterHome), action: .code(0x0d)),
        KeyItem(x: 499, y: 172, w: 47, h: 48, face: .letter("k", .letterHome), action: .code(0x0e)),
        KeyItem(x: 554, y: 172, w: 48, h: 48, face: .letter("l", .letterHome), action: .code(0x0f)),
        KeyItem(x: 610, y: 172, w: 48, h: 48, face: .dual(top: (":", .init(size: 14, dx: 0.5, dy: -10.5)), bottom: (";", .init(size: 14, dx: 1, dy: 9))), action: .code(0x33)),
        KeyItem(x: 666, y: 172, w: 48, h: 48, face: .dual(top: ("\"", .init(size: 14, dx: -0.5, dy: -8)), bottom: ("'", .init(size: 14, dy: 11.5))), action: .code(0x34)),
        KeyItem(x: 722, y: 172, w: 90, h: 48, face: .glyph("return", .init(size: 11.5, dx: 31, dy: 10.5, weight: .medium)), action: .code(0x28)),
        // Bottom row.
        KeyItem(x: 10, y: 227, w: 117, h: 47, face: .glyph("shift", .init(size: 11, dx: -44.5, dy: 10.5, weight: .medium)), action: .toggleShift),
        KeyItem(x: 136, y: 227, w: 47, h: 47, face: .letter("z", .letterBottom), action: .code(0x1d)),
        KeyItem(x: 191, y: 227, w: 48, h: 47, face: .letter("x", .letterBottom), action: .code(0x1b)),
        KeyItem(x: 247, y: 227, w: 48, h: 47, face: .letter("c", .letterBottom), action: .code(0x06)),
        KeyItem(x: 303, y: 227, w: 48, h: 47, face: .letter("v", .letterBottom), action: .code(0x19)),
        KeyItem(x: 359, y: 227, w: 48, h: 47, face: .letter("b", .letterBottom), action: .code(0x05)),
        KeyItem(x: 415, y: 227, w: 48, h: 47, face: .letter("n", .letterBottom), action: .code(0x11)),
        KeyItem(x: 471, y: 227, w: 47, h: 47, face: .letter("m", .letterBottom), action: .code(0x10)),
        KeyItem(x: 527, y: 227, w: 47, h: 47, face: .dual(top: ("<", .init(size: 15, dy: -10)), bottom: (",", .init(size: 14, dx: 0.5, dy: 9))), action: .code(0x36)),
        KeyItem(x: 582, y: 227, w: 48, h: 47, face: .dual(top: (">", .init(size: 15, dy: -10)), bottom: (".", .init(size: 14, dx: 0.5, dy: 9.5))), action: .code(0x37)),
        KeyItem(x: 638, y: 227, w: 48, h: 47, face: .dual(top: ("?", .init(size: 15, dx: 0.5, dy: -9.5)), bottom: ("/", .init(size: 14, dy: 9))), action: .code(0x38)),
        KeyItem(x: 694, y: 227, w: 118, h: 47, face: .glyph("shift", .init(size: 11, dx: 45, dy: 10.5, weight: .medium)), action: .toggleShift),
        // Modifier row: fn at the bottom-left, symbol top-outer + word at the bottom.
        KeyItem(x: 10, y: 281, w: 47, h: 47, face: .fn(globe: .init(size: 12, dx: -9.5, dy: 9.5), text: .init(size: 10, dx: 12.5, dy: 12)), action: .modifier(.fn)),
        KeyItem(x: 66, y: 281, w: 47, h: 47, face: .word(symbol: ("control", .init(size: 11, dx: -11, dy: -11.5)), caption: ("control", .word(0.5, 12.5))), action: .modifier(.control)),
        KeyItem(x: 122, y: 281, w: 47, h: 47, face: .word(symbol: ("option", .init(size: 11, dx: -10, dy: -9)), caption: ("option", .word(-1.5, 12.5))), action: .modifier(.option)),
        KeyItem(x: 178, y: 281, w: 61, h: 47, face: .word(symbol: ("command", .init(size: 11, dx: -18, dy: -9.5)), caption: ("command", .word(0, 12))), action: .modifier(.command)),
        KeyItem(x: 247, y: 281, w: 271, h: 47, face: .space, action: .code(0x2c)),
        KeyItem(x: 527, y: 281, w: 61, h: 47, face: .word(symbol: ("command", .init(size: 11, dx: 17.5, dy: -9.5)), caption: ("command", .word(1, 12))), action: .modifier(.command)),
        KeyItem(x: 597, y: 281, w: 47, h: 47, face: .word(symbol: ("option", .init(size: 11, dx: 10, dy: -9)), caption: ("option", .word(1.5, 12))), action: .modifier(.option)),
        KeyItem(x: 708, y: 281, w: 48, h: 19, face: .arrow("arrowtriangle.up.fill", .init(size: 6, dy: 1.5, weight: .semibold)), action: .code(0x52)),
        KeyItem(x: 652, y: 305, w: 48, h: 23, face: .arrow("arrowtriangle.left.fill", .init(size: 6, dy: 0.5, weight: .semibold)), action: .code(0x50)),
        KeyItem(x: 708, y: 306, w: 48, h: 23, face: .arrow("arrowtriangle.down.fill", .init(size: 6, dy: 1, weight: .semibold)), action: .code(0x51)),
        KeyItem(x: 764, y: 305, w: 47, h: 23, face: .arrow("arrowtriangle.right.fill", .init(size: 6, dx: 0.5, dy: 0.5, weight: .semibold)), action: .code(0x4f)),
    ]
    static func rect(_ index: Int, unit: CGFloat) -> CGRect {
        let k = keys[index]
        return CGRect(x: k.x * unit, y: (k.y + 4.1) * unit, width: k.w * unit, height: k.h * unit)
    }

    // Convert from the AppKit overlay's local, flipped points to the reference
    // drawing. Assign a narrow gap to its nearest key; leave the tray rim inert.
    static func index(at point: CGPoint, unit: CGFloat) -> Int? {
        guard unit.isFinite, unit > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let p = CGPoint(x: point.x / unit, y: point.y / unit)
        var nearest: Int?
        var distance: CGFloat = 4.5 * 4.5 + 0.01
        for i in keys.indices {
            let r = rect(i, unit: 1)
            if r.contains(p) { return i }
            let dx = max(0, r.minX - p.x, p.x - r.maxX)
            let dy = max(0, r.minY - p.y, p.y - r.maxY)
            let d = dx * dx + dy * dy
            if d < distance { nearest = i; distance = d }
        }
        return nearest
    }
    static func binding(_ index: Int, id: Int) -> TouchBinding {
        TouchBinding(id: id, index: index, action: keys[index].action)
    }
    static var count: Int { keys.count }
    static let modifiers: [(Int, UInt32)] = keys.enumerated().compactMap { i, key in
        key.action.bit != 0 ? (i, key.action.bit) : nil
    }
    fileprivate static let caps: Int = keys.firstIndex { $0.action == .toggleCaps }!
}
