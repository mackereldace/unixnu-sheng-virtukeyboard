import Foundation
@main enum Tests {
    static func main() {
        var s = CoverPolicy()
        s.open()
        precondition(s.display == .hidden)
        s.setAttached(true, autoFocus: false)
        s.open()
        precondition(s.display == .hidden)
        s.setAttached(false, autoFocus: false)
        precondition(s.display == .keyboard)
        s.close()
        s.setAttached(false, autoFocus: false)
        precondition(s.display == .handle)
        s.open()
        s.setFocus(.inactive, identity: 0)
        precondition(s.display == .keyboard && s.manual) // explicit open survives blur
        s.setFocus(.editing, identity: 88)
        s.setFocus(.inactive, identity: 0) // switch applications
        s.setFocus(.unknown, identity: 0)
        precondition(s.display == .keyboard && s.manual)
        s.close()
        precondition(s.display == .handle && !s.manual)
        s.open()
        s.setAttached(true, autoFocus: false)
        s.setAttached(false, autoFocus: false)
        precondition(s.display == .keyboard)
        s.setFocus(.inactive, identity: 0)
        precondition(s.display == .handle && !s.manual) // blank after fallback
        s.setFocus(.editing, identity: 5)
        s.close()
        precondition(s.isDismissed && s.display == .handle)
        s.setFocus(.editing, identity: 5)
        precondition(s.display == .handle)
        s.setFocus(.editing, identity: 5, interaction: true)
        precondition(s.display == .keyboard)
        s.setFocus(.inactive, identity: 0)
        precondition(s.display == .handle)
        s.setFocus(.editing, identity: 5)
        precondition(s.display == .keyboard)
        s.close()
        s.setFocus(.unknown, identity: 0)
        s.setFocus(.editing, identity: 5)
        precondition(s.display == .handle)
        s.open()
        s.setFocus(.editing, identity: 5)
        precondition(s.display == .keyboard)
        s.setAttached(true, autoFocus: true)
        precondition(s.display == .hidden)
        s.setAttached(false, autoFocus: true)
        precondition(s.display == .handle)
        s.setFocus(.editing, identity: 1)
        precondition(s.display == .keyboard)
        s.close()
        s.setFocus(.editing, identity: 1)
        precondition(s.display == .handle)
        s.setFocus(.editing, identity: 2)
        precondition(s.display == .keyboard)
        s.open()
        s.setActive(false)
        precondition(!s.manual)
        s.open()
        precondition(s.display == .hidden)
        s.setActive(true)
        precondition(s.display == .handle)
        s.setAttached(nil, autoFocus: false)
        precondition(s.display == .hidden)
        s.setFocus(.editing, identity: 77, interaction: true)
        precondition(s.display == .hidden)
        for (role, subrole, enabled, editable, ancestor, expected) in [
            ("AXTextField",nil,nil,nil,false,CoverFocus.editing),
            ("AXTextArea",nil,true,false,false,.inactive),
            ("AXTextField",nil,false,true,false,.inactive),
            ("AXGroup","AXSearchField",true,nil,false,.editing),
            ("AXGroup","AXSecureTextField",true,nil,false,.editing),
            ("AXWebArea",nil,true,true,false,.editing),
            ("AXWebArea",nil,true,nil,false,.inactive),
            ("AXStaticText",nil,true,nil,true,.editing),
            ("AXButton",nil,true,nil,false,.inactive),
            (nil,nil,nil,nil,false,.unknown)
        ] as [(String?,String?,Bool?,Bool?,Bool,CoverFocus)] {
            precondition(classifyEditor(role: role, subrole: subrole, enabled: enabled,
                                         editable: editable, ancestor: ancestor) == expected)
        }
        precondition(Stroke(4).reports == [0x040001,1])
        precondition(Stroke(0x2b,8).reports == [0x801,0x2b0801,0x801])
        precondition(Stroke(0x3d).reports == [0x801,0x2c0801,0x801,1])
        precondition(Stroke(0x3f).reports == [259,3])
        precondition(Stroke(0x45).reports == [0xe902,2])
        precondition(Stroke(0x3c).reports == [257,0x520101,257,1])
        precondition(Stroke(0x20,10).reports == [0xa01,0x200a01,0xa01,1])
        for key: UInt32 in 0x3a...0x45 {
            precondition(Stroke(key,16).reports == [UInt64(key) << 16 | 1,1])
        }
        precondition(Stroke(0x66).reports == nil && Stroke(4,32).reports == nil)
        precondition(Stroke.release.reports == [1,2,3])
        print("PASS cover, focus, sessions, gestures, HID chords, F1-F12 and release")
    }
}
