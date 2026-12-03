import SwiftUI
import UIKit

/// Действие, которое открывается под строкой при смахивании.
struct SwipeRowAction {
    let title: String
    let systemImage: String
    let color: Color
}

/// Строка внутри `ScrollView` с двумя смахиваниями: слева направо и справа налево. Строка едет
/// за пальцем, под ней открывается плашка действия; отпущенная дальше порога — выполняет его.
/// Жест — UIKit-овский (`HorizontalPanRecognizer`), вертикальной прокрутке он не мешает.
struct SwipeActionsRow<Content: View>: View {
    /// Смахивание вправо; nil — в эту сторону строка не едет.
    let leading: SwipeRowAction?
    /// Смахивание влево; nil — в эту сторону строка не едет.
    let trailing: SwipeRowAction?
    var isEnabled = true
    let onLeading: () -> Void
    let onTrailing: () -> Void
    /// Момент последнего смахивания: кнопки внутри строки сверяются с ним, чтобы жест
    /// не открыл строку как нажатие.
    @Binding var lastSwipe: Date
    var cornerRadius: CGFloat = 22
    @ViewBuilder var content: Content

    @State private var offset: CGFloat = 0
    @State private var isPastThreshold = false

    private let threshold: CGFloat = 76

    var body: some View {
        ZStack {
            if offset != 0 {
                reveal
            }

            content
                .offset(x: offset)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            HorizontalPanRecognizer(
                isEnabled: isEnabled && (leading != nil || trailing != nil),
                onChanged: panChanged,
                onEnded: panEnded
            )
            .allowsHitTesting(false)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isPastThreshold)
    }

    private var reveal: some View {
        let action = offset > 0 ? leading : trailing
        let progress = min(abs(offset) / threshold, 1)

        return ZStack(alignment: offset > 0 ? .leading : .trailing) {
            (action?.color ?? .gray).opacity(0.28 + 0.4 * progress)

            if let action {
                HStack(spacing: 8) {
                    Image(systemName: action.systemImage)
                    Text(action.title)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .opacity(0.4 + 0.6 * progress)
                .scaleEffect(0.92 + 0.08 * progress)
                .padding(.horizontal, 20)
            }
        }
    }

    private func panChanged(_ dx: CGFloat) {
        lastSwipe = .now

        let allowed: CGFloat
        if dx > 0 {
            allowed = leading == nil ? 0 : dx
        } else {
            allowed = trailing == nil ? 0 : dx
        }

        let magnitude = abs(allowed)
        // За порогом строка тянется с сопротивлением.
        let eased = magnitude <= threshold ? magnitude : threshold + (magnitude - threshold) * 0.3
        offset = allowed < 0 ? -eased : eased
        isPastThreshold = magnitude >= threshold
    }

    private func panEnded(_ dx: CGFloat) {
        let passed = abs(offset) >= threshold * 0.98 && abs(dx) >= threshold
        let direction = dx

        withAnimation(.snappy(duration: 0.25)) {
            offset = 0
            if passed {
                if direction > 0, leading != nil {
                    onLeading()
                } else if direction < 0, trailing != nil {
                    onTrailing()
                }
            }
        }
        isPastThreshold = false
        lastSwipe = .now
    }
}

/// Долгое нажатие на строку в `ScrollView`, после которого палец «ведёт» строку (перетаскивание).
/// Распознаватель цепляется к ближайшему `UIScrollView` и срабатывает только на нажатии внутри
/// строки; пока строку ведут, прокрутка списка отключена.
struct LongPressDragRecognizer: UIViewRepresentable {
    var isEnabled = true
    let onBegan: () -> Void
    /// Смещение пальца по вертикали от места, где началось перетаскивание.
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        context.coordinator.anchor = view
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                coordinator?.detach()
            } else {
                coordinator?.attach(to: self)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: LongPressDragRecognizer?
        weak var anchor: UIView?
        private weak var host: UIView?
        private var startY: CGFloat = 0
        private var wasScrollEnabled = true
        private var isActive = false

        private lazy var press: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.minimumPressDuration = 0.3
            recognizer.allowableMovement = 10
            recognizer.delegate = self
            return recognizer
        }()

        func attach(to view: UIView) {
            var candidate = view.superview
            while let current = candidate, !(current is UIScrollView) {
                candidate = current.superview
            }
            guard let target = candidate ?? view.window, target !== host else { return }
            detach()
            target.addGestureRecognizer(press)
            host = target
        }

        func detach() {
            host?.removeGestureRecognizer(press)
            host = nil
        }

        @objc private func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard let host else { return }
            let y = recognizer.location(in: host).y

            switch recognizer.state {
            case .began:
                isActive = true
                startY = y
                if let scroll = host as? UIScrollView {
                    wasScrollEnabled = scroll.isScrollEnabled
                    scroll.isScrollEnabled = false
                }
                parent?.onBegan()
            case .changed:
                parent?.onChanged(y - startY)
            case .ended, .cancelled, .failed:
                guard isActive else { return }
                isActive = false
                if let scroll = host as? UIScrollView {
                    scroll.isScrollEnabled = wasScrollEnabled
                }
                parent?.onEnded()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let parent, parent.isEnabled, let anchor, anchor.window != nil else { return false }
            return anchor.bounds.contains(gestureRecognizer.location(in: anchor))
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
