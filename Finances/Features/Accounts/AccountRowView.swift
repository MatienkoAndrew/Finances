//
//  AccountRowView.swift
//  Finances
//
//  Created by Андрей Матиенко on 30.03.2026.
//


import SwiftUI

struct AccountRowView: View {
    let account: Account
    let balance: Double
    /// Баланс в рублях по последнему курсу; nil — счёт в рублях или курса нет.
    var rubEquivalent: Double? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: account.type.systemImage)
                .font(.title3)
                .frame(width: 36, height: 36)
                .background(Color.gray.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(account.name)
                    .font(.headline)

                Text(account.type.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let note = account.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                if account.hasCreditLimit, let limit = account.creditLimit {
                    // Кредитка: главное — сколько доступно, под ним долг и лимит.
                    let debt = max(-balance, 0)
                    let available = limit - debt

                    Text(formattedAmount(available, currency: account.currencyCode))
                        .font(.title3.bold())
                        .foregroundStyle(balanceColor(available))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text("долг: \(formattedAmount(debt, currency: account.currencyCode))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    plainBalance
                }
            }
        }
        .padding()
        .background(Color.gray.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var plainBalance: some View {
        Text(formattedAmount(balance, currency: account.currencyCode))
            .font(.headline)
            .foregroundStyle(balanceColor(balance))

        if let rubEquivalent {
            Text("≈ \(formattedAmount(rubEquivalent, currency: "₽"))")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(account.currencyCode)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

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

    private func formattedAmount(_ value: Double, currency: String) -> String {
        let sign = value < 0 ? "-" : ""
        let number = Self.numberFormatter.string(from: NSNumber(value: abs(value))) ?? "\(abs(value))"
        return "\(sign)\(number) \(currency)"
    }

    private func balanceColor(_ value: Double) -> Color {
        if value < 0 {
            return .red
        } else if value > 0 {
            return .primary
        } else {
            return .secondary
        }
    }
}