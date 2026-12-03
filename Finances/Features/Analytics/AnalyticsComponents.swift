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
    @State private var axis: Axis?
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
                .allowsHitTesting(!isSwiping)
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
        .simultaneousGesture(isEnabled ? drag : nil)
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

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if axis == nil {
                    guard abs(dx) > 8 || abs(dy) > 8 else { return }
                    axis = abs(dx) > abs(dy) ? .horizontal : .vertical
                }
                guard axis == .horizontal else { return }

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
            .onEnded { value in
                let wasHorizontal = axis == .horizontal
                let dx = value.translation.width
                let shouldToggle = wasHorizontal
                    && abs(dx) >= threshold
                    && ((dx > 0 && !isExcluded) || (dx < 0 && isExcluded))

                withAnimation(.snappy(duration: 0.25)) {
                    offset = 0
                    if shouldToggle { onToggle() }
                }
                axis = nil
                isPastThreshold = false
                if wasHorizontal { lastSwipe = .now }
                // Касание, которым закончился жест, не должно открыть строку.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    isSwiping = false
                }
            }
    }
}
