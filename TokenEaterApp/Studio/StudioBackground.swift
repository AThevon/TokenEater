import SwiftUI
import AppKit

/// Ambient background of the Studio space -> a slow violet/blue aurora
/// drifting over the base dark, darkened towards the edges (vignette) so the
/// switcher cards and the artboard stay the focal point.
///
/// Two radial gradients in layers of their own, moved by Core Animation. It
/// was a `TimelineView` at 12 frames per second, and every one of those
/// ticks made SwiftUI go over the whole window: Studio held between a third
/// and a half of a core just by being open. The drift is slow enough for the
/// same low frame rate, which the animations ask for, since the glass cards
/// above have to blur what moves behind them. Under Reduce Motion the glows
/// stand still.
struct StudioBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            DS.Palette.bgBase

            AuroraLayer(isMoving: !reduceMotion)

            // Vignette -> keeps the edges quiet so the work plane pops.
            RadialGradient(
                colors: [.clear, Color.black.opacity(0.40)],
                center: .center,
                startRadius: 200,
                endRadius: 760
            )
        }
    }
}

private struct AuroraLayer: NSViewRepresentable {
    let isMoving: Bool

    func makeNSView(context: Context) -> AuroraView { AuroraView() }

    func updateNSView(_ view: AuroraView, context: Context) { view.isMoving = isMoving }
}

private final class AuroraView: NSView {
    /// A round glow and the box it drifts in, in fractions of the view with
    /// the origin at the top left.
    private struct Glow {
        let layer = CAGradientLayer()
        let radius: CGFloat
        let x: (from: CGFloat, to: CGFloat)
        let y: (from: CGFloat, to: CGFloat)

        init(color: Color, opacity: Double, radius: CGFloat, x: (CGFloat, CGFloat), y: (CGFloat, CGFloat)) {
            self.radius = radius
            self.x = x
            self.y = y
            let tint = NSColor(color)
            layer.type = .radial
            layer.colors = [tint.withAlphaComponent(opacity).cgColor, tint.withAlphaComponent(0).cgColor]
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        }
    }

    /// Two slow, coprime periods so the two glows never lock into an obvious
    /// repeating pattern.
    private static let periodX: TimeInterval = 41
    private static let periodY: TimeInterval = 53

    private let glows = [
        Glow(color: DS.Palette.accentStudio, opacity: 0.15, radius: 480, x: (0.14, 0.70), y: (0.14, 0.30)),
        Glow(color: DS.Palette.semanticInfo, opacity: 0.09, radius: 520, x: (0.86, 0.26), y: (0.86, 0.68)),
    ]
    private var animatedSize: CGSize?

    var isMoving = true {
        didSet { if isMoving != oldValue { animatedSize = nil; needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        glows.forEach { layer?.addSublayer($0.layer) }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A layer drops its animations when it leaves the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        animatedSize = nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard animatedSize != bounds.size else { return }
        animatedSize = bounds.size
        // The phase follows the clock, so resizing the window or coming back
        // to Studio never restarts the drift from the same corner.
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for glow in glows {
            glow.layer.position = CGPoint(x: glow.x.from * bounds.width, y: glow.y.from * bounds.height)
            glow.layer.removeAllAnimations()
            guard isMoving else { continue }
            drift(glow.layer, "position.x", glow.x.from * bounds.width, glow.x.to * bounds.width, Self.periodX, now)
            drift(glow.layer, "position.y", glow.y.from * bounds.height, glow.y.to * bounds.height, Self.periodY, now)
        }
        CATransaction.commit()
    }

    private func drift(_ layer: CALayer, _ keyPath: String, _ from: CGFloat, _ to: CGFloat, _ period: TimeInterval, _ now: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = period / 2
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.timeOffset = now.truncatingRemainder(dividingBy: period)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        layer.add(animation, forKey: keyPath)
    }
}
