//
//  AnalyticsComponents.swift
//  Finances
//
//  Детали экрана аналитики: карточки на сгруппированном фоне, плашка тренда,
//  плитки показателей и полоски долей — в одном стиле с экраном настроек.
//

import SwiftUI

extension View {
    /// Карточка раздела: светлая подложка на сгруппированном фоне.
    func analyticsCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Переключатель месяц / год: капсула со скользящим выделением. Недели —
/// не отдельный масштаб, а вид раздела «По неделям» внутри месяца и года.
struct AnalyticsScaleTabs: View {
    @Binding var selection: AnalyticsTimeScale

    var body: some View {
        CapsuleTabs(options: [AnalyticsTimeScale.month, .year], selection: $selection, title: \.tabTitle)
    }
}

/// Подложка шапки: карточка с мягким цветным отсветом в углу.
struct AnalyticsHeroBackground: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(RadialGradient(
                        colors: [color.opacity(0.20), color.opacity(0)],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 320
                    ))
            }
    }
}

/// Плашка изменения к прошлому периоду: рост трат — красная, снижение — зелёная.
struct AnalyticsTrendBadge: View {
    let delta: Double

    private var isUp: Bool { delta > 0 }
    private var color: Color { isUp ? .red : .green }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: isUp ? "arrow.up.right" : "arrow.down.right")
                .font(.caption2.weight(.bold))
            Text(abs(delta).formatted(.percent.precision(.fractionLength(0))))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
    }
}

/// Плитка показателя в шапке: значение крупно, подпись мелко.
struct AnalyticsMetricTile: View {
    let value: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())

            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color(.tertiarySystemFill).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Тонкая полоска доли от максимума.
struct AnalyticsShareBar: View {
    let share: Double
    let color: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(color.opacity(0.14))
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(geometry.size.width * min(max(share, 0), 1), share > 0 ? height : 0))
            }
        }
        .frame(height: height)
    }
}

/// Иконка категории в скруглённом квадрате — как иконки строк в настройках.
struct AnalyticsCategoryIcon: View {
    let category: ExpenseCategoryItem?
    var size: CGFloat = 32

    private var color: Color {
        category.flatMap { Color(hex: $0.colorHex) } ?? .gray
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                if let emoji = category?.emoji, !emoji.isEmpty {
                    Text(emoji)
                        .font(.system(size: size * 0.52))
                } else {
                    Image(systemName: category?.iconName ?? "questionmark")
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Строка, которую можно смахнуть слева направо, чтобы не учитывать её, и обратно —
/// справа налево. Строка едет за пальцем, под ней открывается плашка действия;
/// отпущенная дальше порога — переключается. Исключённая строка серая, касание
/// тоже возвращает её. Пока идёт смахивание, касания внутри строки не срабатывают.
struct SwipeExcludeRow<Content: View>: View {
    let isEnabled: Bool
    let isExcluded: Bool
    let onToggle: () -> Void
    /// Момент последнего смахивания. Кнопка отпускается внутри строки и после жеста
    /// сама считает его нажатием, поэтому действия кнопок сверяются с этим временем.
    @Binding var lastSwipe: Date
    @ViewBuilder var content: Content

    @State private var offset: CGFloat = 0
    @State private var isSwiping = false
    @State private var isPastThreshold = false

    private let threshold: CGFloat = 72

    var body: some View {
        ZStack {
            if offset != 0 {
                reveal
            }

            content
                .opacity(isExcluded ? 0.45 : 1)
                .offset(x: offset)
                .overlay {
                    if isEnabled && isExcluded && !isSwiping {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.25)) { onToggle() }
                            }
                    }
                }
        }
        .clipped()
        // Жест — UIKit-овский и начинается только на горизонтальном движении внутри строки:
        // SwiftUI-овский DragGesture внутри ScrollView мешал вертикальной прокрутке.
        .overlay {
            HorizontalPanRecognizer(isEnabled: isEnabled, onChanged: panChanged, onEnded: panEnded)
                .allowsHitTesting(false)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isPastThreshold)
    }

    private var reveal: some View {
        let progress = min(abs(offset) / threshold, 1)
        let color: Color = isExcluded ? .green : .gray

        return ZStack(alignment: isExcluded ? .trailing : .leading) {
            color.opacity(0.25 + 0.35 * progress)

            HStack(spacing: 6) {
                Image(systemName: isExcluded ? "eye" : "eye.slash")
                Text(isExcluded ? "Учитывать" : "Не учитывать")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .opacity(0.4 + 0.6 * progress)
            .scaleEffect(0.9 + 0.1 * progress)
            .padding(.horizontal, 18)
        }
    }

    private func panChanged(_ dx: CGFloat) {
        isSwiping = true
        lastSwipe = .now
        // Исключить — вправо, вернуть — влево; в другую сторону строка не идёт.
        let signed = isExcluded ? min(dx, 0) : max(dx, 0)
        let magnitude = abs(signed)
        // За порогом строка тянется с сопротивлением.
        let eased = magnitude <= threshold ? magnitude : threshold + (magnitude - threshold) * 0.3
        offset = signed < 0 ? -eased : eased
        isPastThreshold = magnitude >= threshold
    }

    private func panEnded(_ dx: CGFloat) {
        let shouldToggle = abs(dx) >= threshold
            && ((dx > 0 && !isExcluded) || (dx < 0 && isExcluded))

        withAnimation(.snappy(duration: 0.25)) {
            offset = 0
            if shouldToggle { onToggle() }
        }
        isPastThreshold = false
        lastSwipe = .now
        // Касание, которым закончился жест, не должно открыть строку.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            isSwiping = false
        }
    }
}

/// Горизонтальное смахивание поверх строки в `ScrollView`. Распознаватель цепляется к
/// ближайшему `UIScrollView` и начинает жест, только если палец пошёл заметно вбок и
/// начался внутри строки, — вертикальная прокрутка остаётся нетронутой.
private struct HorizontalPanRecognizer: UIViewRepresentable {
    let isEnabled: Bool
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void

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
        var parent: HorizontalPanRecognizer?
        weak var anchor: UIView?
        private weak var host: UIView?
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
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
            target.addGestureRecognizer(pan)
            host = target
        }

        func detach() {
            host?.removeGestureRecognizer(pan)
            host = nil
        }

        @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
            let dx = recognizer.translation(in: recognizer.view).x
            switch recognizer.state {
            case .began, .changed:
                parent?.onChanged(dx)
            case .ended:
                parent?.onEnded(dx)
            case .cancelled, .failed:
                parent?.onEnded(0)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let parent, parent.isEnabled,
                  let anchor, anchor.window != nil,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            return anchor.bounds.contains(pan.location(in: anchor))
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
