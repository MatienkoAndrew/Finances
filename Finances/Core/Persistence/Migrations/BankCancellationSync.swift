//
//  BankCancellationSync.swift
//  Finances
//
//  Банк отменяет снятие наличных и комиссию за него отдельными строками выписки
//  («Отмена снятия …», «Отмена комиссии …») на ту же сумму. Без сведения пары
//  выглядят как расход и доход, а наличный счёт получает деньги, которых не было.
//

import Foundation
import SwiftData

enum BankCancellationSync {
    /// Окно поиска исходной операции до её отмены.
    private static let maxDaysBeforeCancellation = 31

    static func run(context: ModelContext) {
        guard let transactions = try? context.fetch(FetchDescriptor<Transaction>()) else { return }
        if apply(to: transactions) > 0 {
            try? context.save()
        }
    }

    /// Сводит пары «операция — отмена»; возвращает, сколько пар сведено. Повторный вызов
    /// ничего не меняет: сведённые операции пропускаются.
    ///
    /// - Снятие наличных (перевод на кошелёк наличных) и его отмена: оба перестают влиять
    ///   на расходы и доходы, а кошелёк наличных деньги не получает — на Kaspi остаётся ноль.
    /// - Комиссия и её отмена: отмена становится возвратом комиссии, расход уходит в ноль.
    @discardableResult
    static func apply(to transactions: [Transaction]) -> Int {
        let cancellations = transactions
            .filter { $0.kind == .income && $0.purpose == nil && isCancellation($0.details) }
            .sorted { $0.date < $1.date }
        guard !cancellations.isEmpty else { return 0 }

        // Комиссии, к которым уже привязан возврат, заново не берём.
        var usedLinkKeys = Set(transactions.compactMap(\.refundOfLinkKey))
        var matched = 0

        for cancellation in cancellations {
            let text = cancellation.details.lowercased()

            if text.contains("комисс") {
                guard let fee = original(for: cancellation, in: transactions, where: { candidate in
                    candidate.kind == .expense
                        && candidate.details.lowercased().contains("комисс")
                        && !(candidate.linkKey.map(usedLinkKeys.contains) ?? false)
                }) else { continue }
                cancellation.linkRefund(to: fee)
                if let key = fee.linkKey { usedLinkKeys.insert(key) }
                matched += 1
            } else if text.contains("снят") {
                guard let withdrawal = original(for: cancellation, in: transactions, where: isOpenWithdrawal) else { continue }
                // Деньги вернулись на карту — на наличный счёт они так и не попали.
                withdrawal.toAccount = nil
                withdrawal.purpose = .ownTransfer
                withdrawal.note = "Снятие отменено банком"
                cancellation.purpose = .ownTransfer
                cancellation.note = "Отмена снятия"
                matched += 1
            }
        }
        return matched
    }

    private static func isCancellation(_ details: String) -> Bool {
        details.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("отмена")
    }

    private static func isOpenWithdrawal(_ transaction: Transaction) -> Bool {
        transaction.kind == .transfer
            && transaction.fromAccount != nil
            && transaction.toAccount?.type == .cash
            && transaction.purpose == nil
    }

    /// Ближайшая раньше отмены операция на ту же сумму и в той же валюте.
    private static func original(
        for cancellation: Transaction,
        in transactions: [Transaction],
        where isCandidate: (Transaction) -> Bool
    ) -> Transaction? {
        let calendar = Calendar.current
        let earliest = calendar.date(byAdding: .day, value: -maxDaysBeforeCancellation, to: cancellation.date) ?? .distantPast
        let latest = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cancellation.date)) ?? cancellation.date

        return transactions
            .filter { candidate in
                candidate !== cancellation
                    && isCandidate(candidate)
                    && candidate.currencyCode == cancellation.currencyCode
                    && abs(candidate.amount - cancellation.amount) < 0.005
                    && candidate.date >= earliest
                    && candidate.date < latest
            }
            .max { $0.date < $1.date }
    }
}
