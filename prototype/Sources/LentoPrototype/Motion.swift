import AppKit
import SwiftUI

@MainActor
enum Motion {
    static var slow = false

    static var reduce: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var factor: Double {
        slow ? 4 : 1
    }

    static func spring(response: Double, damping: Double) -> Animation {
        if reduce {
            return .easeInOut(duration: 0.2).speed(1 / factor)
        }
        return .spring(response: response, dampingFraction: damping).speed(1 / factor)
    }

    static var pop: Animation { spring(response: 0.30, damping: 0.62) }
    static var soft: Animation { spring(response: 0.40, damping: 0.82) }
    static var settle: Animation { spring(response: 0.30, damping: 1.0) }
    static var level: Animation { spring(response: 0.14, damping: 0.72) }

    static var exit: Animation {
        reduce ? .easeOut(duration: 0.15).speed(1 / factor) : .easeIn(duration: 0.2).speed(1 / factor)
    }

    static func delay(_ milliseconds: Double) -> Duration {
        .milliseconds(Int(milliseconds * factor))
    }
}

struct Materialize: Transition {
    var anchor: UnitPoint = .center
    var scale: CGFloat = 0.8
    var offset: CGSize = .zero

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .scaleEffect(phase.isIdentity ? 1 : scale, anchor: anchor)
            .offset(phase.isIdentity ? .zero : offset)
            .blur(radius: phase.isIdentity ? 0 : 6)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
