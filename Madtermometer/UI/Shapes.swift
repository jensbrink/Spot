import SwiftUI

/// The soft form: the CSS `border-radius: a% b% c% d% / e% f% g% h%` shape.
func blobPath(center: CGPoint, diameter d: CGFloat, radii: BlobRadii,
              rotation: Double = 0, scale: CGFloat = 1) -> Path {
    let w = d, h = d
    let k: CGFloat = 0.5523 // quarter-ellipse bezier constant
    let tlh = w * radii.h[0] / 100, trh = w * radii.h[1] / 100
    let brh = w * radii.h[2] / 100, blh = w * radii.h[3] / 100
    let tlv = h * radii.v[0] / 100, trv = h * radii.v[1] / 100
    let brv = h * radii.v[2] / 100, blv = h * radii.v[3] / 100

    var p = Path()
    p.move(to: CGPoint(x: tlh, y: 0))
    p.addLine(to: CGPoint(x: w - trh, y: 0))
    p.addCurve(to: CGPoint(x: w, y: trv),
               control1: CGPoint(x: w - trh + trh * k, y: 0),
               control2: CGPoint(x: w, y: trv - trv * k))
    p.addLine(to: CGPoint(x: w, y: h - brv))
    p.addCurve(to: CGPoint(x: w - brh, y: h),
               control1: CGPoint(x: w, y: h - brv + brv * k),
               control2: CGPoint(x: w - brh + brh * k, y: h))
    p.addLine(to: CGPoint(x: blh, y: h))
    p.addCurve(to: CGPoint(x: 0, y: h - blv),
               control1: CGPoint(x: blh - blh * k, y: h),
               control2: CGPoint(x: 0, y: h - blv + blv * k))
    p.addLine(to: CGPoint(x: 0, y: tlv))
    p.addCurve(to: CGPoint(x: tlh, y: 0),
               control1: CGPoint(x: 0, y: tlv - tlv * k),
               control2: CGPoint(x: tlh - tlh * k, y: 0))
    p.closeSubpath()

    let t = CGAffineTransform(translationX: center.x, y: center.y)
        .scaledBy(x: scale, y: scale)
        .rotated(by: rotation * .pi / 180)
        .translatedBy(x: -w / 2, y: -h / 2)
    return p.applying(t)
}

/// A still blob as a SwiftUI shape (alarm card, settings dot, first start).
struct BlobShape: Shape {
    var radii: BlobRadii = .a

    func path(in rect: CGRect) -> Path {
        blobPath(center: CGPoint(x: rect.midX, y: rect.midY), diameter: min(rect.width, rect.height), radii: radii)
    }
}

/// Icons drawn from the mockup's 24×24 SVGs (stroke 1.75, round caps).
enum IconKind { case phone, base }

struct StrokeIcon: View {
    let kind: IconKind
    var slashed: Bool

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 24
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let style = StrokeStyle(lineWidth: 1.75 * s, lineCap: .round, lineJoin: .round)
            var p = Path()
            switch kind {
            case .phone:
                p.addRoundedRect(in: CGRect(x: 7 * s, y: 3 * s, width: 10 * s, height: 18 * s),
                                 cornerSize: CGSize(width: 2.5 * s, height: 2.5 * s))
                p.move(to: pt(11, 17.5)); p.addLine(to: pt(13, 17.5))
            case .base:
                p.addRoundedRect(in: CGRect(x: 3 * s, y: 10 * s, width: 18 * s, height: 9 * s),
                                 cornerSize: CGSize(width: 2.5 * s, height: 2.5 * s))
                p.move(to: pt(8, 10)); p.addLine(to: pt(8, 5))
                p.addEllipse(in: CGRect(x: 14.8 * s, y: 13.3 * s, width: 2.4 * s, height: 2.4 * s))
            }
            ctx.stroke(p, with: .foreground, style: style)
            if slashed {
                var slash = Path()
                slash.move(to: pt(3, 3)); slash.addLine(to: pt(21, 21))
                ctx.stroke(slash, with: .foreground, style: style)
            }
        }
        .frame(width: 20, height: 20)
    }
}

/// Back chevron from the settings mockup (M15 5l-7 7 7 7, stroke 2).
struct Chevron: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 24
        var p = Path()
        p.move(to: CGPoint(x: 15 * s, y: 5 * s))
        p.addLine(to: CGPoint(x: 8 * s, y: 12 * s))
        p.addLine(to: CGPoint(x: 15 * s, y: 19 * s))
        return p
    }
}

/// Small gear for the settings entry next to Ambient (a gap the designer listed).
struct GearIcon: View {
    var body: some View {
        Image(systemName: "gearshape")
            .font(.system(size: 17, weight: .regular))
            .foregroundStyle(Color.inkSecondary)
    }
}
