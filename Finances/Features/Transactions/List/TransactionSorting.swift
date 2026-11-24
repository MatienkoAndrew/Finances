//
//  TransactionSorting.swift
//  Finances
//
//  Сортировка списков, которые открываются из аналитики: операции по дням
//  или по сумме, категории по сумме, числу покупок или названию.
//

import SwiftUI
import SwiftData

/// Порядок операций в списках из аналитики. Выбор запоминается.
enum TransactionListSort: String, CaseIterable, Identifiable {
    case date
    case amountDescending
    case amountAscending

    static let storageKey = "analytics.transactionSort"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .date: return "По дням"
        case .amountDescending: return "От большого к малому"
        case .amountAscending: return "От малого к большому"
        }
    }


    /// Коротко для кнопки: иконка и одно слово.
    var symbol: String {
        switch self {
        case .date: return "calendar"
        case .amountDescending: return "arrow.down"
        case .amountAscending: return "arrow.up"
        }
    }

    var shortTitle: String {
        self == .date ? "Дата" : "Сумма"
    }

    /// Следующий порядок по кругу: по дням → от большого → от малого → по дням.
    var next: TransactionListSort {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// Порядок категорий в аналитике. Выбор запоминается.
enum CategoryListSort: String, CaseIterable, Identifiable {
    case amount
    case count
    case name

    static let storageKey = "analytics.categorySort"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .amount: return "По сумме"
        case .count: return "По покупкам"
        case .name: return "По названию"
        }
    }

    var symbol: String {
        switch self {
        case .amount, .count: return "arrow.down"
        case .name: return "textformat"
        }
    }

    var shortTitle: String {
        switch self {
        case .amount: return "Сумма"
        case .count: return "Покупки"
        case .name: return "А–Я"
        }
    }

    /// Следующий порядок по кругу.
    var next: CategoryListSort {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }


    func sorted(_ items: [AnalyticsCategoryTotal]) -> [AnalyticsCategoryTotal] {
        switch self {
        case .amount:
            return items.sorted { $0.total > $1.total }
        case .count:
            return items.sorted { ($0.count, $0.total) > ($1.count, $1.total) }
        case .name:
            return items.sorted { $0.category.localizedCompare($1.category) == .orderedAscending }
        }
    }
}

/// Компактный переключатель порядка: иконка и одно слово. Касание меняет
/// порядок по кругу — иконка плавно сменяется, телефон отвечает лёгким щелчком.
struct SortToggle: View {
    let symbol: String
    let title: String
    /// Полное название порядка — для VoiceOver.
    let accessibilityTitle: String
    /// В панели навигации капсулу рисует сама система.
    var hasBackground = true
    let action: () -> Void

    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            withAnimation(.snappy(duration: 0.25), action)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.caption.weight(.bold))
                    .contentTransition(.symbolEffect(.replace.downUp))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.interpolate)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, hasBackground ? 10 : 2)
            .padding(.vertical, hasBackground ? 5 : 0)
            .background {
                if hasBackground {
                    Capsule().fill(Color(.tertiarySystemFill))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: taps)
        .accessibilityLabel("Сортировка: \(accessibilityTitle)")
        .accessibilityHint("Переключить порядок")
    }
}

/// Операции в выбранном порядке: по дате — карточками дней, по сумме — одним списком.
struct SortedTransactionSections: View {
    let transactions: [Transaction]
    let folded: FoldedExchangeRateDifferences
    let sort: TransactionListSort

    var body: some View {
        switch sort {
        case .date:
            TransactionDaySections(transactions: transactions, folded: folded)
        case .amountDescending, .amountAscending:
            let sorted = sortedByAmount()
            Section {
                ForEach(sorted) { transaction in
                    NavigationLink {
                        TransactionDetailView(transaction: transaction)
                    } label: {
                        TransactionRowView(transaction: transaction, showsDate: true)
                    }
                }
            }
        }
    }

    /// Сумма в рублях вместе с курсовой разницей — как её видит аналитика.
    private func sortedByAmount() -> [Transaction] {
        let keyed = transactions.map { transaction -> (Transaction, Double) in
            let rub = folded.finalRubAmount(for: transaction) ?? transaction.rubAmount ?? transaction.amount
            return (transaction, rub)
        }
        let ordered = sort == .amountDescending
            ? keyed.sorted { $0.1 > $1.1 }
            : keyed.sorted { $0.1 < $1.1 }
        return ordered.map(\.0)
    }
}

extension View {
    /// Порядок операций в панели навигации: касание переключает его по кругу,
    /// как заголовок «По дням / По неделям» в аналитике.
    func transactionSortToolbar(_ sort: Binding<TransactionListSort>) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortToggle(
                    symbol: sort.wrappedValue.symbol,
                    title: sort.wrappedValue.shortTitle,
                    accessibilityTitle: sort.wrappedValue.title,
                    hasBackground: false
                ) {
                    sort.wrappedValue = sort.wrappedValue.next
                }
            }
        }
    }
}
