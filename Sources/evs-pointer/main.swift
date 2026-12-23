import CoreGraphics
import Foundation

// Development tool: sends real mouse input, so the interface can be exercised from a
// script. Positions are screen points measured from the top-left of the main display.
//
//   evs-pointer move X Y
//   evs-pointer click X Y
//   evs-pointer doubleclick X Y
//   evs-pointer down X Y            press and hold the left button
//   evs-pointer dragto X Y          move with the button held
//   evs-pointer up X Y              release
//   evs-pointer drag X1 Y1 X2 Y2    down, dragto, up
//   evs-pointer check               say whether this process may send input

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

func post(_ type: CGEventType, at position: CGPoint, clicks: Int64 = 1) {
    guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: .left) else {
        fail("evs-pointer: could not create an event")
    }
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    event.post(tap: .cghidEventTap)
    usleep(12_000)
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

func click(at position: CGPoint, count: Int64) {
    glide(to: position, type: .mouseMoved)
    for index in 1...count {
        post(.leftMouseDown, at: position, clicks: index)
        post(.leftMouseUp, at: position, clicks: index)
    }
}

guard let command = arguments.first else {
    fail("usage: evs-pointer move|click|doubleclick|down|dragto|up|drag|check …")
}

switch command {
case "check":
    print("may send input: \(CGPreflightPostEventAccess())")
case "move":
    glide(to: point(1), type: .mouseMoved)
case "click":
    click(at: point(1), count: 1)
case "doubleclick":
    click(at: point(1), count: 2)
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
