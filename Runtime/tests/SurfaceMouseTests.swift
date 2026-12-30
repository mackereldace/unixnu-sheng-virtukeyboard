import AppKit
import SwiftUI

// Synthetic window-local mouse events only. No agent connection, no activation,
// no global event posting, and never an HID call.
@main enum SurfaceMouseTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let model = VirtualKeyboardModel()
        let options = PanelPresentation()
        let layout = KeyboardGeometry(width: 772)
        let window = NSPanel(contentRect: NSRect(origin:.zero,size:layout.size),
                             styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host = NSHostingView(rootView:VirtualKeyboardView(model:model,presentation:options))
        host.sizingOptions=[]
        window.contentView=host
        let surface = KeySurface(frame:layout.tray,model:model)
        let strip = DragHandleView(frame:layout.top)
        strip.panel=window
        host.addSubview(surface);host.addSubview(strip)
        surface.install();strip.install()
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible)
        var keys=[UInt32]()
        model.onKey = { keys.append($0.key) }
        func position(_ code:UInt32) -> CGPoint {
            let index = (0..<KeyDeck.count).first { KeyDeck.binding($0,id:1).action == .code(code) }!
            let r=KeyDeck.rect(index,unit:layout.unit)
            return surface.convert(CGPoint(x:r.midX,y:r.midY),to:nil)
        }
        var receiver: NSView?
        var number = 0
        func send(_ type:NSEvent.EventType, at point:CGPoint) {
            number += 1
            let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                       windowNumber:window.windowNumber,context:nil,eventNumber:number,clickCount:1,pressure:0)!
            // A hidden window doesn't participate in WindowServer event
            // routing. Verify hit testing and deliver to the real responder.
            switch type {
            case .leftMouseDown:
                let p = host.superview?.convert(point,from:nil) ?? point
                receiver = host.hitTest(p)
                precondition(receiver === surface)
                for g in surface.gestureRecognizers {
                    precondition(surface.gestureRecognizer(g,shouldAttemptToRecognizeWith:event)==false)
                }
                receiver?.mouseDown(with:event)
            case .leftMouseDragged: receiver?.mouseDragged(with:event)
            case .leftMouseUp: receiver?.mouseUp(with:event);receiver=nil
            default: preconditionFailure()
            }
        }
        send(.leftMouseDown,at:position(4))
        let downCount = keys.count
        send(.leftMouseUp,at:position(4))
        send(.leftMouseDown,at:position(5))
        send(.leftMouseDragged,at:position(6))
        send(.leftMouseUp,at:position(6))
        print("private NSPanel input",keys,"onDown",downCount,"active",model.highlights.filter{$0.down}.count)
        guard keys==[4,5],downCount==1,!model.highlights.contains(where:{$0.down}) else {exit(5)}
        print("PASS press starts immediately, no duplicate on lift, drag off cancels only the original press")
        window.close()
    }
}
