import Foundation

let serviceName = "org.unixnu.tablet-keyboard.hid"

// Only the 78-key surface and release-all cross the process boundary.
// No raw sysctl or variable-sized data interface.
@objc(UXTabletKeyboardHID) protocol KeyboardHID {
    func tap(_ key: UInt32, modifiers: UInt32, reply: @escaping (Int32) -> Void)
}

struct Stroke {
    let key: UInt32
    let modifiers: UInt32
    init(_ key: UInt32, _ modifiers: UInt32 = 0) {
        self.key = key
        self.modifiers = modifiers
    }

    static let release = Stroke(0)
    static let clear: [UInt64] = [1, 2, 3]
    static let command: UInt32 = 8
    static let ctrl: UInt32 = 1
    static let fn: UInt32 = 16
    static let consumer: [UInt32: UInt64] = [
        0x3a: 0x70, 0x3b: 0x6f, 0x3e: 0xcf,
        0x40: 0xb6, 0x41: 0xcd, 0x42: 0xb5, 0x43: 0xe2, 0x44: 0xea, 0x45: 0xe9
    ]

    // fn selects the physical F row locally. Never send virtual character text.
    var reports: [UInt64]? {
        guard modifiers < 32 else { return nil }
        if key == 0 { return modifiers == 0 ? Stroke.clear : nil }
        guard (4...0x45).contains(key) || (0x4f...0x52).contains(key) else { return nil }
        var usage = key
        var mods = modifiers & 15
        if modifiers & Stroke.fn == 0 {
            if let media = Stroke.consumer[key] { return [media << 8 | 2, 2] }
            switch key {
            case 0x3c: usage = 0x52; mods = Stroke.ctrl     // Mission Control, Ctrl-Up
            case 0x3d: usage = 0x2c; mods = Stroke.command  // Spotlight, Cmd-Space
            case 0x3f: return [0x103, 3]
            default: break
            }
        }
        // A modifier-only state before key down and after key up preserves chords.
        let flags = UInt64(mods) << 8 | 1
        var frames: [UInt64] = []
        if mods != 0 { frames.append(flags) }
        frames += [UInt64(usage) << 16 | flags, flags]
        if mods != 0 && !(usage == 0x2b && mods & Stroke.command != 0) {
            frames.append(1)
        }
        return frames
    }
}

func readStatus(_ name: String) -> Int32? {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == 4 else { return nil }
    return value
}
