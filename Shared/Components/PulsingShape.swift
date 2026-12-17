import SwiftUI
import AppKit

/// A filled rounded rectangle whose opacity, width or glow moves forever
/// without costing the app anything.
///
/// A `repeatForever` SwiftUI animation redraws its view on every frame of the
/// display: a few small bars kept a tenth of a core busy for as long as a
/// session was thinking. Here the animation is handed to Core Animation once
/// and the window server plays it. Use it for anything that loops on its own;
/// an animation that ends is fine in SwiftUI.
struct PulsingShape: NSViewRepresentable {
    struct Glow: Equatable {
        var opacity: ClosedRange<Double>
        var radius: ClosedRange<CGFloat>
    }

    /// Springs out to `scale` times its width and back, over and over, from
    /// one of its sides.
    struct Stretch: Equatable {
        var scale: CGFloat
        var pivot: HorizontalEdge
        var spring: Spring
    }

    var color: Color
    var cornerRadius: CGFloat
    /// The range the opacity travels, its upper end when it does not pulse.
    var opacity: ClosedRange<Double> = 1...1
    /// The range the glow travels, its lower end when it does not pulse.
    var glow: Glow?
    /// Half a cycle: from one end of the range to the other.
    var duration: TimeInterval = 1
    /// Off, the opacity and the glow stand still.
    var isPulsing = false
    var stretch: Stretch?

    func makeNSView(context: Context) -> PulsingShapeView { PulsingShapeView() }

    func updateNSView(_ view: PulsingShapeView, context: Context) { view.apply(self) }
}

final class PulsingShapeView: NSView {
    private struct Motion: Equatable {
        var opacity: ClosedRange<Double>
        var glow: PulsingShape.Glow?
        var duration: TimeInterval
        var isPulsing: Bool
    }

    /// A layer of its own: AppKit owns the shadow of a view's backing layer
    /// and clears it.
    private let shape = CALayer()
    private static let keys = ["opacity", "shadowOpacity", "shadowRadius"]
    private static let stretchKey = "stretch"
    private var motion: Motion?
    private var stretch: PulsingShape.Stretch?
    private var stretchedWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.cornerCurve = .continuous
        // Scales from its left side.
        shape.anchorPoint = .zero
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { nil }

    /// Decoration only: the view under it takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.position = .zero
        shape.bounds = bounds
        updateShadowPath()
        CATransaction.commit()
        // The pivot is a distance in points, so it follows the width.
        if stretch != nil, stretchedWidth != bounds.width { restartStretch() }
    }

    /// A layer drops its animations when it leaves the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            restartAnimations()
            restartStretch()
        }
    }

    func apply(_ model: PulsingShape) {
        let next = Motion(opacity: model.opacity, glow: model.glow, duration: model.duration, isPulsing: model.isPulsing)
        let color = NSColor(model.color).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.backgroundColor = color
        shape.cornerRadius = model.cornerRadius
        shape.shadowColor = color
        shape.shadowOffset = .zero
        shape.opacity = Float(model.opacity.upperBound)
        shape.shadowOpacity = Float(model.glow?.opacity.lowerBound ?? 0)
        shape.shadowRadius = model.glow?.radius.lowerBound ?? 0
        updateShadowPath()
        CATransaction.commit()
        if next != motion {
            motion = next
            restartAnimations()
        }
        if model.stretch != stretch {
            stretch = model.stretch
            if stretch == nil { settleStretch() } else { restartStretch() }
        }
    }

    private func updateShadowPath() {
        guard motion?.glow != nil || shape.shadowOpacity > 0 else { return }
        let radius = min(shape.cornerRadius, bounds.width / 2, bounds.height / 2)
        shape.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func restartAnimations() {
        Self.keys.forEach { shape.removeAnimation(forKey: $0) }
        guard let motion, motion.isPulsing else { return }
        if motion.opacity.lowerBound < motion.opacity.upperBound {
            pulse("opacity", motion.opacity.lowerBound, motion.opacity.upperBound, motion.duration)
        }
        if let glow = motion.glow {
            pulse("shadowOpacity", glow.opacity.lowerBound, glow.opacity.upperBound, motion.duration)
            pulse("shadowRadius", glow.radius.lowerBound, glow.radius.upperBound, motion.duration)
        }
    }

    // MARK: - Stretch

    private func transform(scale: CGFloat, pivot: HorizontalEdge) -> CATransform3D {
        // The layer scales from its left side; the other one is held by
        // moving it back by what it gained.
        let shift = pivot == .leading ? 0 : bounds.width * (1 - scale)
        return CATransform3DScale(CATransform3DMakeTranslation(shift, 0, 0), scale, 1, 1)
    }

    /// What SwiftUI plays for a repeating, autoreversing spring: out, a rest
    /// once it has settled, back with the same spring, a rest, and again. The
    /// spring is sampled, so the curve and its timing are SwiftUI's own.
    private func restartStretch() {
        guard let stretch, bounds.width > 0 else { return }
        stretchedWidth = bounds.width
        let leg = stretch.spring.settlingDuration
        let steps = max(2, Int(leg * 60))
        let out = (0...steps).map { stretch.spring.value(target: 1.0, time: leg * Double($0) / Double(steps)) }
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = (out + out.map { 1 - $0 }).map { progress in
            transform(scale: 1 + (stretch.scale - 1) * progress, pivot: stretch.pivot)
        }
        animation.duration = leg * 2
        animation.repeatCount = .infinity
        shape.add(animation, forKey: Self.stretchKey)
    }

    private func settleStretch() {
        guard shape.animation(forKey: Self.stretchKey) != nil else { return }
        let current = shape.presentation()?.transform ?? CATransform3DIdentity
        shape.removeAnimation(forKey: Self.stretchKey)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = current
        animation.toValue = CATransform3DIdentity
        animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.add(animation, forKey: "settle")
    }

    private func pulse(_ keyPath: String, _ from: Any, _ to: Any, _ duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shape.add(animation, forKey: keyPath)
    }
}
