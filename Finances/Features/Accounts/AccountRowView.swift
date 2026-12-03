//
//  AccountRowView.swift
//  Finances
//
//  Created by Андрей Матиенко on 30.03.2026.
//


import SwiftUI

extension Account {
    /// Цвет счёта: по нему узнаются тип и доля в итоге на экране «Счета».
    var accentColor: Color {
        if hasCreditLimit { return Color(hex: "#BF5AF2") ?? .purple }
        switch type {
        case .cash: return Color(hex: "#30D158") ?? .green
        case .bankCard: return Color(hex: "#0A84FF") ?? .blue
        case .bankAccount: return Color(hex: "#64D2FF") ?? .cyan
        case .savings: return Color(hex: "#FFD60A") ?? .yellow
        case .other: return Color(hex: "#8E8E93") ?? .gray
        }
    }
}

/// Карточка счёта: цветная плитка с иконкой, название, баланс крупно и тонкая полоса
/// с долей счёта в итоге. У кредитки главное — «Доступно», под ним долг и полоса долга.
struct AccountRowView: View {
    let account: Account
    let balance: Double
    /// Баланс в рублях по последнему курсу; nil — счёт в рублях или курса нет.
    var rubEquivalent: Double? = nil
    /// Доля счёта в сумме положительных остатков, 0…1; nil — полоса не нужна.
    var share: Double? = nil

    private var color: Color { account.accentColor }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                iconTile

                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name)
                        .font(.headline)
                        .lineLimit(1)

                    Text("\(account.type.title) · \(account.currencyCode)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                amountBlock
            }

            bar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(cardBackground)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [color.opacity(0.35), Color.white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        }
    }

    // MARK: - Parts

    private var iconTile: some View {
        Image(systemName: account.type.systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(
                LinearGradient(
                    colors: [color, color.opacity(0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
    }

    @ViewBuilder
    private var amountBlock: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if account.hasCreditLimit, let limit = account.creditLimit {
                let debt = max(-balance, 0)
                let available = limit - debt

                amountText(available)
                    .foregroundStyle(available < 0 ? Color.red : Color.primary)

                Text("долг: \(Self.format(debt)) \(Self.symbol(account.currencyCode))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                amountText(balance)
                    .foregroundStyle(balance < 0 ? Color.red : (balance == 0 ? Color.secondary : Color.primary))

                if let rubEquivalent {
                    Text("≈ \(Self.format(rubEquivalent)) ₽")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
    }

    /// Сумма крупно, копейки и валюта мельче.
    private func amountText(_ value: Double) -> some View {
        let text = Self.format(value)
        let parts = text.split(separator: ",", maxSplits: 1).map(String.init)
        let whole = parts.first ?? text
        let fraction = parts.count > 1 ? "," + parts[1] : ""

        return (
            Text(whole)
                .font(.system(size: 22, weight: .bold, design: .rounded))
            + Text(fraction + " " + Self.symbol(account.currencyCode))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        )
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    /// Долг кредитки к лимиту либо доля счёта в итоге — тонкая полоса под строкой.
    @ViewBuilder
    private var bar: some View {
        if account.hasCreditLimit, let limit = account.creditLimit {
            let used = min(max(-balance / limit, 0), 1)
            capsuleBar(fraction: used, tint: used > 0.8 ? .red : color)
        } else if let share {
            capsuleBar(fraction: share, tint: color)
        }
    }

    private func capsuleBar(fraction: Double, tint: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.07))
                Capsule()
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(proxy.size.width * fraction, fraction > 0 ? 4 : 0))
            }
        }
        .frame(height: 4)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(RadialGradient(
                        colors: [color.opacity(0.16), color.opacity(0)],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 220
                    ))
            }
    }

    // MARK: - Formatting

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = " "
        formatter.decimalSeparator = ","
        return formatter
    }()

    static func format(_ value: Double) -> String {
        let sign = value < 0 ? "-" : ""
        let number = numberFormatter.string(from: NSNumber(value: abs(value))) ?? "\(abs(value))"
        return "\(sign)\(number)"
    }

    /// RUB → ₽, остальные — код валюты как есть.
    static func symbol(_ code: String) -> String {
        CurrencyDisplay.normalizedCode(from: code) == "RUB" ? "₽" : code
    }
}
