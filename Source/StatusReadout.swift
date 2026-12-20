import AppKit
import QuartzCore

struct StatusRate {
    private(set) var value = 0.0
    private(set) var updating = false
    private(set) var waiting = false
    private(set) var rateCount = 0
    private var contributors = Set<String>()

    mutating func update(_ snapshot: PulseSnapshot, now: Double = Date().timeIntervalSince1970) {
        updating = !snapshot.active.isEmpty
        let measured = snapshot.active.compactMap { reading in
            activeRate(reading, now: now).map { (reading.thread, $0) }
        }
        rateCount = measured.count
        waiting = updating && measured.isEmpty
        if !measured.isEmpty {
            contributors = Set(measured.map { $0.0 })
            value = measured.reduce(0) { $0 + $1.1 }
        } else if !updating || !contributors.isSubset(of: Set(snapshot.active.map(\.thread))) {
            contributors.removeAll()
            value = 0
        }
    }

    var number: String {
        if value == 0 { return "0" }
        if value >= 1000 { return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }
        return String(format: "%.1f", value)
    }
}

final class StatusReadout: NSView {
    static let width: CGFloat = 82
    private static let imageSize = NSSize(width: width - 4, height: 18)
    private static let sweepKey = "readout-sweep"
    private static let breathKey = "readout-breath"

    private weak var button: NSStatusBarButton?
    private let highlight = CALayer()
    private let textMask = CATextLayer()
    private let sweep = CAGradientLayer()
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private var displayNumber = ""
    private var animated = false

    init(button: NSStatusBarButton) {
        self.button = button
        super.init(frame: button.bounds)

        autoresizingMask = [.width, .height]
        wantsLayer = true
        button.imagePosition = .imageOnly
        button.addSubview(self)

        textMask.foregroundColor = NSColor.black.cgColor
        textMask.alignmentMode = .left
        highlight.mask = textMask
        layer?.addSublayer(highlight)

        sweep.startPoint = CGPoint(x: 0, y: 0.5)
        sweep.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.locations = [0, 0.28, 0.5, 0.72, 1]
        highlight.addSublayer(sweep)
        highlight.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(button:)") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    func show(_ reading: StatusRate) {
        let number = reading.number
        let changed = displayNumber != number
        if changed {
            displayNumber = number
            let text = attributed(number + " token/s")
            let size = Self.imageSize
            let textSize = text.size()
            let image = NSImage(size: size, flipped: false) { rect in
                text.draw(at: NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2))
                return true
            }
            image.isTemplate = true
            button?.image = image
        }

        let shouldAnimate = reading.updating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if changed || animated != shouldAnimate {
            animated = shouldAnimate
            needsLayout = true
            layoutSubtreeIfNeeded()
        }

        let label = "本机总速率 \(number) token/s"
        let status = reading.waiting ? " · 等待新读数" : reading.updating ? " · 更新中" : ""
        button?.toolTip = label + status
        button?.setAccessibilityLabel("Codex Pulse · " + label + status)
    }

    override func layout() {
        super.layout()

        let text = attributed(displayNumber + " token/s")
        let textSize = text.size()
        let textRect = CGRect(x: (bounds.width - textSize.width) / 2,
                              y: (bounds.height - textSize.height) / 2,
                              width: ceil(textSize.width), height: ceil(textSize.height))
        let geometryChanged = highlight.frame != textRect

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.frame = textRect
        highlight.isHidden = !animated
        textMask.contentsScale = window?.backingScaleFactor ?? 2
        textMask.string = text
        textMask.frame = CGRect(origin: .zero, size: textRect.size)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let shade = isDark ? NSColor.black : NSColor.white
        sweep.colors = [shade.withAlphaComponent(0).cgColor, shade.withAlphaComponent(0.18).cgColor,
                        shade.withAlphaComponent(0.67).cgColor, shade.withAlphaComponent(0.18).cgColor,
                        shade.withAlphaComponent(0).cgColor]
        sweep.bounds = CGRect(x: 0, y: 0, width: max(10, textRect.width * 1.15), height: textRect.height)
        sweep.position = CGPoint(x: -sweep.bounds.width / 2, y: textRect.height / 2)

        if animated, geometryChanged || sweep.animation(forKey: Self.sweepKey) == nil {
            let animation = CABasicAnimation(keyPath: "position.x")
            animation.fromValue = sweep.position.x
            animation.toValue = textRect.width + sweep.bounds.width / 2
            animation.duration = 2.4
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.repeatCount = .infinity
            sweep.add(animation, forKey: Self.sweepKey)

            let breath = CAKeyframeAnimation(keyPath: "opacity")
            breath.values = [0.3, 0.95, 0.3]
            breath.keyTimes = [0, 0.5, 1]
            breath.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 2)
            breath.duration = animation.duration
            breath.repeatCount = .infinity
            highlight.add(breath, forKey: Self.breathKey)
        } else if !animated {
            sweep.removeAnimation(forKey: Self.sweepKey)
            highlight.removeAnimation(forKey: Self.breathKey)
        }
        CATransaction.commit()
    }

    var isShimmering: Bool { sweep.animation(forKey: Self.sweepKey) != nil }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
    }
}
