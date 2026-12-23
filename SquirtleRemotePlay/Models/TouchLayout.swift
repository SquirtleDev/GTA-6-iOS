import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Every touch control is individually movable. Positions are saved
/// normalized (0...1) per control id in `AppSettings.buttonPositions`;
/// a control with no saved position uses the default layout derived
/// from the legacy group centers / pill row, so existing saved
/// layouts look identical until a button is dragged. Editor, in-game
/// overlay, and the UIKit touch tracker all resolve centers through
/// here — one source of truth, so what you arrange is exactly what
/// you press in game.
enum TouchControlID {
    static let dpadUp = "dpadUp", dpadRight = "dpadRight"
    static let dpadDown = "dpadDown", dpadLeft = "dpadLeft"
    static let triangle = "triangle", circle = "circle"
    static let cross = "cross", square = "square"
    static let l1 = "l1", r1 = "r1", l2 = "l2", r2 = "r2"
    static let create = "create", touchpad = "touchpad"
    static let options = "options", ps = "ps"
    static let leftStick = "leftStick", rightStick = "rightStick"
    static let all = [dpadUp, dpadRight, dpadDown, dpadLeft,
                      triangle, circle, cross, square,
                      l2, l1, create, touchpad, options, r1, r2, ps,
                      leftStick, rightStick]
}

enum TouchLayout {
    /// Pill width matching the visual: label + s.w(22) padding per side.
    static func pillWidth(_ label: String, size: CGSize) -> CGFloat {
        let x = size.width / 1170, y = size.height / 658
        #if canImport(UIKit)
        var font = UIFont.systemFont(ofSize: 17 * y, weight: .semibold)
        if let d = font.fontDescriptor.withSymbolicTraits(.traitCondensed) {
            font = UIFont(descriptor: d, size: 17 * y)
        }
        return (label as NSString).size(withAttributes: [.font: font]).width + 44 * x
        #else
        return CGFloat(label.count) * 10 * y + 44 * x
        #endif
    }

    static func pillLabels(xbox: Bool) -> [String: String] {
        [TouchControlID.l2: xbox ? "LT" : "L2",
         TouchControlID.l1: xbox ? "LB" : "L1",
         TouchControlID.create: xbox ? "VIEW" : "CREATE",
         TouchControlID.touchpad: xbox ? "SHARE" : "TOUCHPAD",
         TouchControlID.options: xbox ? "MENU" : "OPTIONS",
         TouchControlID.r1: xbox ? "RB" : "R1",
         TouchControlID.r2: xbox ? "RT" : "R2"]
    }

    /// Pixel centers for every control at the given screen size.
    static func centers(settings s: AppSettings, size: CGSize, xbox: Bool) -> [String: CGPoint] {
        let W = size.width, H = size.height
        guard W > 0, H > 0 else { return [:] }
        let x = W / 1170, y = H / 658
        let scale = CGFloat(s.buttonSize) / 7
        var out: [String: CGPoint] = [:]

        func group(_ c: CGPoint, _ ids: [String]) {
            for (i, id) in ids.enumerated() {
                let a = Double(i) * .pi / 2 // up, right, down, left
                out[id] = CGPoint(x: c.x * W + CGFloat(sin(a)) * 54 * y * scale,
                                  y: c.y * H - CGFloat(cos(a)) * 54 * y * scale)
            }
        }
        group(s.dpadCenter, [TouchControlID.dpadUp, TouchControlID.dpadRight,
                             TouchControlID.dpadDown, TouchControlID.dpadLeft])
        group(s.faceCenter, [TouchControlID.triangle, TouchControlID.circle,
                             TouchControlID.cross, TouchControlID.square])
        out[TouchControlID.leftStick] = CGPoint(x: s.leftStickCenter.x * W,
                                                y: s.leftStickCenter.y * H)
        out[TouchControlID.rightStick] = CGPoint(x: s.rightStickCenter.x * W,
                                                 y: s.rightStickCenter.y * H)
        out[TouchControlID.ps] = CGPoint(x: W / 2, y: H * 0.78)

        // Trigger pill row defaults: padding s.w(40), top s.h(108),
        // height s.h(30), spacing s.w(18) — same as the old fixed row.
        let labels = pillLabels(xbox: xbox)
        let pillY = 123 * y, spacing = 18 * x
        func w(_ id: String) -> CGFloat { pillWidth(labels[id]!, size: size) }
        var cx = 40 * x + w(TouchControlID.l2) / 2
        out[TouchControlID.l2] = CGPoint(x: cx, y: pillY)
        cx += w(TouchControlID.l2) / 2 + spacing + w(TouchControlID.l1) / 2
        out[TouchControlID.l1] = CGPoint(x: cx, y: pillY)
        cx = W - 40 * x - w(TouchControlID.r2) / 2
        out[TouchControlID.r2] = CGPoint(x: cx, y: pillY)
        cx -= w(TouchControlID.r2) / 2 + spacing + w(TouchControlID.r1) / 2
        out[TouchControlID.r1] = CGPoint(x: cx, y: pillY)
        let centerIDs = [TouchControlID.create, TouchControlID.touchpad, TouchControlID.options]
        let total = centerIDs.map(w).reduce(0, +) + 2 * spacing
        cx = (W - total) / 2
        for id in centerIDs {
            cx += w(id) / 2
            out[id] = CGPoint(x: cx, y: pillY)
            cx += w(id) / 2 + spacing
        }

        // Left-Handed Flip: mirror every control horizontally
        // (drawn + touch tracker both resolve through here, so
        // they stay matched). Individually dragged positions
        // below still win over the mirrored defaults.
        if s.leftHandedFlip {
            for (id, p) in out { out[id] = CGPoint(x: W - p.x, y: p.y) }
        }
        // Individually dragged positions win over defaults.
        if let saved = s.buttonPositions {
            for (id, p) in saved where out[id] != nil {
                out[id] = CGPoint(x: p.x * W, y: p.y * H)
            }
        }
        return out
    }
}
