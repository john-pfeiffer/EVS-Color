import CoreGraphics
import Foundation

// Development tool: sends real mouse input, so the interface can be exercised from a
// script. Positions are screen points measured from the top-left of the main display.
//
//   evs-pointer move X Y
//   evs-pointer click X Y [command|shift]   with that key held
//   evs-pointer doubleclick X Y
//   evs-pointer rightclick X Y
//   evs-pointer scroll X Y POINTS   down the page under X Y; up when negative
//   evs-pointer down X Y            press and hold the left button
//   evs-pointer dragto X Y          move with the button held
//   evs-pointer up X Y              release
//   evs-pointer drag X1 Y1 X2 Y2    down, dragto, up
//   evs-pointer check               say whether this process may send input
//   evs-pointer keys                say which of ⌘ ⇧ ⌥ ⌃ the system takes to be held

let arguments = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8) ?? Data())
    exit(2)
}

func number(_ index: Int) -> CGFloat {
    guard arguments.indices.contains(index), let value = Double(arguments[index]) else {
        fail("evs-pointer: expected a number at position \(index)")
    }
    return CGFloat(value)
}

func point(_ index: Int) -> CGPoint {
    CGPoint(x: number(index), y: number(index + 1))
}

let source = CGEventSource(stateID: .hidSystemState)

func post(_ type: CGEventType, at position: CGPoint, clicks: Int64 = 1, button: CGMouseButton = .left, flags: CGEventFlags = []) {
    guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button) else {
        fail("evs-pointer: could not create an event")
    }
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    // Always said, also when no key is held: left alone, an event takes the keys the
    // system believes are down, and after a ⌘-click it can go on believing that, which
    // made the next plain click a ⌘-click.
    event.flags = flags
    event.post(tap: .cghidEventTap)
    usleep(12_000)
}

/// Presses or lets go of one of the keys that change a click, as a hand would, so the
/// system's own record of what is held follows.
func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
        fail("evs-pointer: could not create an event")
    }
    event.flags = down ? flags : []
    event.post(tap: .cghidEventTap)
    usleep(30_000)
}

var current: CGPoint {
    CGEvent(source: nil)?.location ?? .zero
}

/// Moves in small steps, as a hand would, so views see the pointer arrive and travel.
func glide(to target: CGPoint, type: CGEventType) {
    let start = current
    let distance = hypot(target.x - start.x, target.y - start.y)
    let steps = max(2, min(40, Int(distance / 12)))
    for step in 1...steps {
        let t = CGFloat(step) / CGFloat(steps)
        post(type, at: CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
    }
}

/// A key to hold through a click: what the events say, and the key to press for it.
struct HeldKey {
    var flags: CGEventFlags
    var code: CGKeyCode
}

func click(at position: CGPoint, count: Int64, holding held: HeldKey? = nil) {
    glide(to: position, type: .mouseMoved)
    if let held {
        key(held.code, down: true, flags: held.flags)
    }
    for index in 1...count {
        post(.leftMouseDown, at: position, clicks: index, flags: held?.flags ?? [])
        post(.leftMouseUp, at: position, clicks: index, flags: held?.flags ?? [])
    }
    if let held {
        key(held.code, down: false, flags: held.flags)
    }
}

/// The key named after a position, if any.
func heldKey(_ index: Int) -> HeldKey? {
    guard arguments.indices.contains(index) else { return nil }
    switch arguments[index] {
    case "command": return HeldKey(flags: .maskCommand, code: 55)
    case "shift": return HeldKey(flags: .maskShift, code: 56)
    default: fail("evs-pointer: unknown key \(arguments[index])")
    }
}

/// The keys that change a click, by name; "none" when none is held.
func names(of flags: CGEventFlags) -> String {
    let held: [(CGEventFlags, String)] = [(.maskCommand, "command"), (.maskShift, "shift"), (.maskAlternate, "option"), (.maskControl, "control")]
    let found = held.filter { flags.contains($0.0) }.map { $0.1 }
    return found.isEmpty ? "none" : found.joined(separator: " ")
}

guard let command = arguments.first else {
    fail("usage: evs-pointer move|click|doubleclick|rightclick|scroll|down|dragto|up|drag|check|keys …")
}

switch command {
case "check":
    print("may send input: \(CGPreflightPostEventAccess())")
case "keys":
    // What the keyboard is taken to hold, and what this login session is: the two differ
    // when a program, and not a hand, sent the last key.
    print("keys held: \(names(of: CGEventSource.flagsState(.hidSystemState))); in this session: \(names(of: CGEventSource.flagsState(.combinedSessionState)))")
case "move":
    glide(to: point(1), type: .mouseMoved)
case "click":
    click(at: point(1), count: 1, holding: heldKey(3))
case "doubleclick":
    click(at: point(1), count: 2)
case "rightclick":
    let position = point(1)
    glide(to: position, type: .mouseMoved)
    post(.rightMouseDown, at: position, button: .right)
    post(.rightMouseUp, at: position, button: .right)
case "scroll":
    glide(to: point(1), type: .mouseMoved)
    // In a few steps, as a wheel or a trackpad would send it.
    let total = Int(number(3)), steps = max(1, abs(total) / 40)
    for step in 1...steps {
        let part = total * step / steps - total * (step - 1) / steps
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: Int32(-part), wheel2: 0, wheel3: 0) else {
            fail("evs-pointer: could not create an event")
        }
        // Without a key, as for a click: with ⇧ a page scrolls sideways.
        event.flags = []
        event.post(tap: .cghidEventTap)
        usleep(12_000)
    }
case "down":
    let position = point(1)
    glide(to: position, type: .mouseMoved)
    post(.leftMouseDown, at: position)
case "dragto":
    glide(to: point(1), type: .leftMouseDragged)
case "up":
    post(.leftMouseUp, at: point(1))
case "drag":
    let from = point(1)
    let to = point(3)
    glide(to: from, type: .mouseMoved)
    post(.leftMouseDown, at: from)
    usleep(80_000)
    glide(to: to, type: .leftMouseDragged)
    usleep(80_000)
    post(.leftMouseUp, at: to)
default:
    fail("evs-pointer: unknown command \(command)")
}
// Give the window server a moment to deliver the last event.
usleep(60_000)
