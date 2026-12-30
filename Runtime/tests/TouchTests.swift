import AppKit
import SwiftUI

private func codes(_ actions: [KeyOutput]) -> [UInt64] {
    actions.map {
        switch $0 {
        case .hide: return UInt64.max
        case .send(let s): return UInt64(s.modifiers) << 32 | UInt64(s.key)
        }
    }
}
private func stroke(_ key: UInt32, _ mods: UInt32 = 0) -> UInt64 { UInt64(mods) << 32 | UInt64(key) }

@main enum TouchTests {
    static func testKeys() {
        var state = TouchState()
        func hit(_ id: Int, _ action: KeyAction, at index: Int? = nil) -> TouchBinding {
            TouchBinding(id: id, index: index ?? id, action: action)
        }
        func finish(_ id: Int, _ cancel: Bool = false) -> [UInt64] { codes(state.end(id,cancelled:cancel)) }
        func begin(_ hits: TouchBinding...) -> [UInt64] { codes(state.begin(hits)) }

        precondition(begin(hit(2,.code(4)),hit(1,.toggleShift)) == [stroke(4,2)])
        precondition(state.mask == 2 && state.latched == 0)
        precondition(begin(hit(3,.code(5))) == [stroke(5,2)])
        precondition(finish(1).isEmpty && state.mask == 0 && state.latched == 0)
        precondition(codes(state.repeatKey(2)) == [stroke(4)])
        precondition(finish(2,true).isEmpty && state.repeatKey(2).isEmpty)
        precondition(codes(state.repeatKey(3)) == [stroke(5)])
        precondition(finish(3).isEmpty)
        precondition(begin(hit(4,.toggleShift)).isEmpty && finish(4).isEmpty && state.latched == 2)
        precondition(begin(hit(5,.code(6))) == [stroke(6,2)] && finish(5).isEmpty)
        precondition(begin(hit(4,.toggleShift)).isEmpty && finish(4).isEmpty && state.latched == 0)
        precondition(begin(hit(6,.modifier(.command)),hit(7,.code(0x2b))) == [stroke(0x2b,8)])
        precondition(state.switcher && finish(7).isEmpty)
        precondition(begin(hit(8,.code(0x2b))) == [stroke(0x2b,8)] && finish(8).isEmpty)
        precondition(finish(6) == [0] && !state.switcher)
        precondition(begin(hit(8,.modifier(.command))).isEmpty && finish(8).isEmpty)
        precondition(begin(hit(9,.code(0x2b))) == [stroke(0x2b,8)] && finish(9).isEmpty)
        precondition(begin(hit(1,.code(0x29))) == [stroke(0x29,8),0] && finish(1).isEmpty)
        precondition(!state.switcher && state.mask == 0)
        precondition(begin(hit(1,.modifier(.command)),hit(2,.code(0x2b))) == [stroke(0x2b,8)])
        precondition(codes(state.cancelContacts()) == [0] && !state.switcher)
        precondition(begin(hit(1,.modifier(.fn)),hit(2,.code(0x3e))) == [stroke(0x3e,16)])
        precondition(state.repeatKey(2).isEmpty && finish(1).isEmpty && finish(2).isEmpty)
        precondition(begin(hit(3,.modifier(.control)),hit(4,.modifier(.option)),hit(5,.toggleShift),
                           hit(1,.code(0x16))) == [stroke(0x16,7)])
        for id in [4,5,3,1] { precondition(finish(id).isEmpty) }
        precondition(state.mask == 0)
        precondition(begin(hit(1,.hide)).isEmpty && finish(1,true).isEmpty)
        precondition(begin(hit(1,.hide)).isEmpty && finish(1)==[UInt64.max])
        precondition(begin(hit(1,.toggleCaps)).isEmpty && finish(1)==[stroke(0x39)])
        precondition(begin(hit(5,.toggleShift)).isEmpty && finish(5,true).isEmpty && state.mask == 0)
        precondition(begin(hit(2,.code(0x2a),at:9),hit(3,.code(0x2a),at:9)) == [42,42])
        precondition(state.repeatKey(2).count==1 && state.repeatKey(3).isEmpty)
        precondition(finish(2).isEmpty && state.isHeld(9) && state.repeatKey(3).count==1)
        precondition(finish(3).isEmpty && !state.isHeld(9))
        for round in 0..<250 {
            let keys = (0..<10).map { hit($0,.code(UInt32(4+$0))) }
            precondition(codes(state.begin(keys.reversed())) == Array<UInt64>(4...13))
            precondition(state.begin(keys).isEmpty)
            for id in 0..<10 {
                let next=(id+round)%10
                precondition(state.index(for: next)==next)
                precondition(finish(next, round%2==0).isEmpty && state.repeatKey(next).isEmpty)
            }
            precondition(state.mask==0)
        }
        print("PASS 2500 overlapping presses, ordered chords, independent release, repeat ownership, cancellation, sticky keys, switcher")
    }

    static func testGeometry() {
        let desktop=CGRect(x:-110,y:23,width:1524,height:984)
        var count=0
        for width in [CGFloat(400),510,590,772,797,940,1140,1500] {
            let g=KeyboardGeometry(width: width)
            precondition(g.size.height >= g.tray.maxY && g.top.maxY == g.tray.minY)
            precondition(g.top.height == 48)
            let mark = g.mark
            precondition(g.top.contains(mark) && abs(mark.midX - g.top.midX) < 0.001)
            precondition(abs(mark.width - 44 * g.zoom) < 0.001 && abs(mark.height - 5 * g.zoom) < 0.001)
            precondition(abs((g.tray.minY - mark.midY) - 9 * g.zoom) < 0.001)
            precondition(g.region(mark.minX) == .move && g.region(mark.maxX) == .move)
            if width == 772 { precondition(mark == CGRect(x: 364, y: 36.5, width: 44, height: 5)) }
            precondition(g.region(55.9) == .left && g.region(56) == .move)
            precondition(g.region(g.width - 56) == .right && g.region(g.width - 56.1) == .move)
            precondition(g.region(12) == .left && g.region(g.width/2) == .move && g.region(g.width-1) == .right)
            precondition(g.region(g.width-80) == .move)
            let resized = KeyboardGeometry.centeredSize(width + 100, frame: CGRect(x: 10,y: 45,width: width,height: g.height), screen: desktop)
            precondition(desktop.contains(resized) && resized.minY==45)
            precondition(KeyDeck.count==78)
            for index in 0..<KeyDeck.count {
                let rect = KeyDeck.rect(index,unit:g.unit)
                let x=rect.midX, y=rect.midY
                precondition(KeyDeck.index(at:CGPoint(x:x,y:y), unit:g.unit)==index)
                precondition(CGRect(origin:.zero,size:g.tray.size).contains(rect))
                let shifted = rect.offsetBy(dx:g.tray.minX,dy:g.tray.minY)
                precondition(!shifted.intersects(g.top))
                for p in [CGPoint(x:rect.minX+1,y:rect.minY+1), CGPoint(x:rect.maxX-1,y:rect.maxY-1)] {
                    precondition(KeyDeck.index(at:p,unit:g.unit)==index)
                }
                count+=1
            }
            precondition(KeyDeck.index(at:.zero, unit:g.unit)==nil)
            precondition(KeyDeck.index(at:CGPoint(x:3,y:3), unit:0)==nil)
        }
        let wide = KeyboardGeometry(width: 4096)
        precondition(wide.top.insetBy(dx: -0.001, dy: -0.001).contains(wide.mark))
        print("PASS V34 mark 44 x 5 at 9 pt from tray, transparent 48 pt target, 56 pt edges, 9 sizes")
        let start=KeyboardGeometry.fit(width:772,origin:nil,screen:desktop)
        for dx in stride(from:-2000,through:2000,by:100) {
            for dy in stride(from:-2000,through:2000,by:100) {
                for grip: KeyboardGeometry.Grip in [.move,.left,.right] {
                    let f=KeyboardGeometry.drag(grip,start:start,delta:CGPoint(x:dx,y:dy),screen:desktop)
                    precondition(desktop.contains(f) && f.width>=400)
                    if grip == .left { precondition(f.maxX==start.maxX && f.minY==start.minY) }
                    if grip == .right { precondition(f.minX==start.minX && f.minY==start.minY) }
                    if grip == .move { precondition(f.size==start.size) }
                }
            }
        }
        precondition(KeyboardGeometry.resetSize(start,screen:desktop)==start)
        for screen in [CGRect(x:0,y:0,width:1024,height:810),CGRect(x:0,y:0,width:305,height:415),
                       CGRect(x:0,y:100,width:600,height:190)] {
            let f=KeyboardGeometry.fit(width: .nan,origin:CGPoint(x:CGFloat.nan,y:CGFloat.infinity),screen:screen)
            precondition(screen.contains(f))
        }
        print("PASS \(count) key rectangles / 1872 touch points, 5043 move/resize samples, screen rotation, tiny screen, corrupt saved frame")
    }
    @MainActor static func testModelAndSurface() {
        let model=VirtualKeyboardModel()
        let g=KeyboardGeometry(width:772)
        let surface=KeySurface(frame:g.tray,model:model)
        func find(_ action: KeyAction) -> Int {
            (0..<KeyDeck.count).first {KeyDeck.binding($0,id:0).action==action}!
        }
        func point(_ index:Int) -> CGPoint {
            let r=KeyDeck.rect(index,unit:g.unit)
            return CGPoint(x:r.midX,y:r.midY)
        }
        let shift=find(.toggleShift), a=find(.code(4)), b=find(.code(5)), delete=find(.code(42))
        var sends=[UInt64]()
        model.onKey={sends.append(stroke($0.key,$0.modifiers))}
        surface.press([(7,point(a)),(3,point(shift)),(9,point(b))])
        precondition(sends == [stroke(4,2),stroke(5,2)])
        precondition(model.highlights[shift].down && model.highlights[b].down && model.highlights[a].down)
        surface.finish(3,cancelled:false)
        surface.moved(7,to:point(b))
        precondition(!model.highlights[a].down && model.highlights[b].down)
        surface.finish(9,cancelled:false)
        surface.finish(7,cancelled:false)
        precondition(model.latched==0)
        surface.press([(8,point(delete))])
        RunLoop.main.run(until:Date().addingTimeInterval(0.65))
        precondition(sends.count>=5 && sends.dropFirst(2).allSatisfy {$0==42})
        surface.cancelAll()
        let n=sends.count
        RunLoop.main.run(until:Date().addingTimeInterval(0.21))
        precondition(sends.count==n && !model.highlights.contains {$0.down})
        surface.suspended=true
        surface.press([(2,point(a))]);precondition(sends.count==n)
        surface.suspended=false
        model.activate(shift);model.activate(a)
        precondition(sends.last==stroke(4,2))
        precondition(model.highlights.filter { $0.latched }.count == 2)
        model.capsLocked = true
        precondition(model.highlights.filter { $0.latched }.count == 3)
        model.capsLocked = false
        model.reset()
        precondition(!model.highlights.contains { $0.latched })
        precondition(model.latched==0)
        print("PASS live key surface, simultaneous highlights, repeat timing, cancel on resize, drift, and accessibility fallback")
    }
    @MainActor static func main() {
        testKeys()
        testGeometry()
        testModelAndSurface()
    }
}
