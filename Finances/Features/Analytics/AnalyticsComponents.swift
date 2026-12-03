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
    /// Маленькая стрелка-подсказка: плитку можно коснуться, чтобы сменить значение.
    var showsSwitchHint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())

            HStack(spacing: 3) {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.interpolate)

                if showsSwitchHint {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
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
