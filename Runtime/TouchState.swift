// Independent of AppKit so simultaneous contacts and cancellations can be replayed.
enum StickyModifier: UInt32 { case control = 1, shift = 2, option = 4, command = 8, fn = 16 }
enum KeyAction: Equatable {
    case code(UInt32)
    case toggleShift, toggleCaps, hide
    case modifier(StickyModifier)
    var bit: UInt32 {
        switch self {
        case .toggleShift: return StickyModifier.shift.rawValue
        case .modifier(let m): return m.rawValue
        default: return 0
        }
    }
    var repeats: Bool {
        guard case .code(let code) = self else { return false }
        return (4...0x27).contains(code) || (0x2c...0x38).contains(code)
            || code == 0x2a || (0x4f...0x52).contains(code)
    }
}

struct TouchBinding {
    let id: Int
    let index: Int
    let action: KeyAction
}

enum KeyOutput {
    case send(Stroke)
    case hide
}

struct TouchState {
    private struct Press {
        let binding: TouchBinding
        var chord = false
    }
    private var held: [Int: Press] = [:]
    private(set) var latched: UInt32 = 0
    private(set) var switcher = false
    func index(for id: Int) -> Int? { held[id]?.binding.index }
    func isHeld(_ index: Int) -> Bool { held.values.contains { $0.binding.index == index } }
    var mask: UInt32 { held.values.reduce(latched) { $0 | $1.binding.action.bit } }

    // AppKit returns an unordered set of contacts per report. Bind modifiers
    // before the other keys in that report; order distinct reports by arrival.
    mutating func begin(_ hits: [TouchBinding]) -> [KeyOutput] {
        var output: [KeyOutput] = []
        let sorted = hits.count < 2 ? hits : hits.sorted {
            if ($0.action.bit != 0) != ($1.action.bit != 0) { return $0.action.bit != 0 }
            return $0.index == $1.index ? $0.id < $1.id : $0.index < $1.index
        }
        for hit in sorted where held[hit.id] == nil {
            held[hit.id] = Press(binding: hit)
            if case .code(let key) = hit.action { output += emit(key) }
        }
        return output
    }

    mutating func repeatKey(_ id: Int) -> [KeyOutput] {
        guard let hit = held[id]?.binding, hit.action.repeats,
              case .code(let key) = hit.action else { return [] }
        // Two fingers on the same key still have one repeat stream.
        guard !held.contains(where: { $0.key < id && $0.value.binding.index == hit.index }) else { return [] }
        return emit(key)
    }

    mutating func end(_ id: Int, cancelled: Bool) -> [KeyOutput] {
        guard let press = held.removeValue(forKey: id) else { return [] }
        let action = press.binding.action
        if action.bit != 0 {
            let duplicate = held.values.contains { $0.binding.action.bit == action.bit }
            if !cancelled && !press.chord && !duplicate { latched ^= action.bit }
            if switcher && mask & Stroke.command == 0 { return finishSwitch() }
        } else if !cancelled {
            if action == .hide { return [.hide] }
            if action == .toggleCaps { return emit(0x39) }
        }
        return []
    }

    mutating func cancelContacts() -> [KeyOutput] {
        held.removeAll(keepingCapacity: true)
        if switcher && latched & Stroke.command == 0 { return finishSwitch() }
        return []
    }

    private mutating func finishSwitch() -> [KeyOutput] {
        switcher = false
        latched &= ~Stroke.command
        return [.send(.release)]
    }

    private mutating func emit(_ usage: UInt32) -> [KeyOutput] {
        var output: [KeyOutput] = []
        if held.count > 1 {
            for id in Array(held.keys) where held[id]?.binding.action.bit != 0 {
                held[id]?.chord = true
            }
        }
        if switcher && usage != 0x2b {
            if usage == 0x29 { output.append(.send(Stroke(usage, Stroke.command))) }
            output += finishSwitch()
            if usage == 0x28 || usage == 0x29 { return output }
        }
        let modifiers = mask
        if usage == 0x2b && modifiers & Stroke.command != 0 { switcher = true }
        output.append(.send(Stroke(usage,modifiers)))
        return output
    }
}
