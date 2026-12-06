import AppKit
import SwiftUI

@MainActor
enum Motion {
    static var reduce: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func spring(response: Double, damping: Double) -> Animation {
        reduce ? .easeInOut(duration: 0.2) : .spring(response: response, dampingFraction: damping)
    }

    static var pop: Animation { spring(response: 0.30, damping: 0.62) }
    static var soft: Animation { spring(response: 0.40, damping: 0.82) }
    static var settle: Animation { spring(response: 0.30, damping: 1.0) }
    static var level: Animation { reduce ? .linear(duration: 0.05) : .spring(response: 0.14, dampingFraction: 0.72) }
    static var exit: Animation { reduce ? .easeOut(duration: 0.15) : .easeIn(duration: 0.2) }

    static func materialize(anchor: UnitPoint, scale: CGFloat, offset: CGSize = .zero) -> Materialize {
        reduce ? Materialize(anchor: anchor, scale: 1, offset: .zero, blur: 0) : Materialize(anchor: anchor, scale: scale, offset: offset, blur: 6)
    }
}

struct Materialize: Transition {
    let anchor: UnitPoint
    let scale: CGFloat
    let offset: CGSize
    let blur: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .scaleEffect(phase.isIdentity ? 1 : scale, anchor: anchor)
            .offset(phase.isIdentity ? .zero : offset)
            .blur(radius: phase.isIdentity ? 0 : blur)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
