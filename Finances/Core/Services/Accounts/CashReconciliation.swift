import Foundation
import SwiftData

/// Сверка остатка наличного счёта с тем, что реально лежит в кошельке.
///
/// Баланс счёта — сумма операций. Если часть денег потрачена и не записана, баланс
/// завышен. Сверка заводит одну операцию на разницу:
/// - денег меньше, чем в приложении — расход в категории «Неучтённое» (считается в
///   аналитике, потому что деньги действительно ушли);
/// - денег больше — перевод извне на счёт: в аналитику он не попадает.
enum CashReconciliation {
    static let categoryName = "Неучтённое"
    static let expenseDetails = "Неучтённые траты"
    static let incomeDetails = "Корректировка остатка"

    /// Разница между балансом в приложении и реальным остатком: > 0 — не хватает денег.
    static func difference(appBalance: Double, actualBalance: Double) -> Double {
        ((appBalance - actualBalance) * 100).rounded() / 100
    }

    @discardableResult
    static func apply(
        account: Account,
        appBalance: Double,
        actualBalance: Double,
        date: Date,
        context: ModelContext
    ) throws -> Transaction? {
        let diff = difference(appBalance: appBalance, actualBalance: actualBalance)
        guard abs(diff) >= 0.005 else { return nil }

        let transaction: Transaction
        if diff > 0 {
            try ensureCategory(in: context)
            transaction = Transaction(
                date: date,
                kindRaw: TransactionKind.expense.rawValue,
                amount: diff,
                currencyCode: account.currencyCode,
                details: expenseDetails,
                categoryName: categoryName,
                isCategoryManuallySet: true,
                note: "Сверка остатка наличных",
                fromAccount: account
            )
        } else {
            transaction = Transaction(
                date: date,
                kindRaw: TransactionKind.transfer.rawValue,
                amount: -diff,
                currencyCode: account.currencyCode,
                details: incomeDetails,
                note: "Сверка остатка наличных",
                toAccount: account
            )
        }

        context.insert(transaction)
        try context.save()
        return transaction
    }

    /// Категория «Неучтённое» заводится при первой сверке — у существующих пользователей
    /// её в списке ещё нет.
    private static func ensureCategory(in context: ModelContext) throws {
        let key = CategoryNameNormalizer.normalize(categoryName)
        let existing = try context.fetch(FetchDescriptor<ExpenseCategoryItem>())
        guard !existing.contains(where: { CategoryNameNormalizer.normalize($0.name) == key }) else { return }
        context.insert(ExpenseCategoryItem(
            name: categoryName,
            iconName: "questionmark.circle.fill",
            colorHex: "#A2845E",
            isSystem: false
        ))
    }
}
