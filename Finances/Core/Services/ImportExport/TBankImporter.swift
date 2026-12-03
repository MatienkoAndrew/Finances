//
//  TBankImporter.swift
//  Finances
//
//  Импорт выписки Т-Банка (дебетовый счёт или кредитная карта) в операции приложения.
//

import Foundation
import SwiftData
import CryptoKit

enum TBankImporter {
    static let debitAccountName = "Т-Банк"
    static let creditAccountName = "Т-Банк Кредитка"
    static let balanceAdjustmentDetails = "Начальный остаток Т-Банк"

    // MARK: - Классификация строки

    private enum Classification {
        /// Покупка у мерчанта (категория — по правилам).
        case purchase(merchant: String)
        /// Комиссия, проценты, плата за услуги — расход.
        case fee
        /// Снятие наличных — перевод на наличный счёт в рублях.
        case cashWithdrawal
        /// Перевод между своими счетами и вложениями: деньги уходят, но это не расход.
        case ownTransferOut
        /// Перевод другому человеку или на чужую карту.
        case externalTransferOut
        /// Возврат за покупку.
        case refund
        /// Деньги с моих других счетов — не доход.
        case ownTransferIn
        /// Зарплата, аванс, прочие поступления — доход.
        case income
    }

    private static func classify(_ row: TBankRow) -> Classification {
        let text = row.details.lowercased()

        if row.amount < 0 {
            if text.hasPrefix("оплата") {
                let merchant = row.details.replacingOccurrences(
                    of: #"^Оплата в\s+"#, with: "", options: [.regularExpression, .caseInsensitive]
                )
                return .purchase(merchant: merchant)
            }
            if text.contains("снятие наличных") { return .cashWithdrawal }
            if text.hasPrefix("внутренний перевод") || text.contains("инвесткопилк") || text.contains("брокерск")
                || text.hasPrefix("перевод для пополнения") || text.hasPrefix("перевод на") {
                return .ownTransferOut
            }
            if text.hasPrefix("внешний перевод") || text.hasPrefix("перевод") { return .externalTransferOut }
            if text.hasPrefix("комисси") || text.hasPrefix("плата за") || text.hasPrefix("проценты") { return .fee }
            return .fee
        }

        if text.hasPrefix("возврат") { return .refund }
        if text.hasPrefix("перевод себе") || text.hasPrefix("внутрибанковский перевод") || text.hasPrefix("перевод с договора")
            || text.contains("вывод средств") || text.hasPrefix("внесение наличных")
            // Пополнения с чужих сервисов и по СБП — чаще всего мои же деньги с других карт.
            || text.hasPrefix("пополнение. система быстрых платежей") || text.hasPrefix("пополнение. yoomoney")
            || text.hasPrefix("пополнение. сбербанк") {
            return .ownTransferIn
        }
        return .income
    }

    // MARK: - Счета

    private static func resolveAccount(
        for statement: TBankStatement,
        accounts: [Account],
        accountsToCreate: inout [Account]
    ) -> Account {
        let marker = "договор \(statement.contractNumber)"
        if let existing = accounts.first(where: { ($0.note ?? "").contains(marker) }) {
            return existing
        }
        let account = Account(
            name: statement.isCredit ? creditAccountName : debitAccountName,
            currencyCode: "RUB",
            typeRaw: AccountType.bankCard.rawValue,
            note: "Т-Банк · \(marker)"
        )
        accountsToCreate.append(account)
        return account
    }

    // MARK: - Импорт

    static func importStatement(
        _ statement: TBankStatement,
        fileName: String,
        existingTransactions: [Transaction],
        accounts: [Account],
        rules: [CategoryRule],
        categories: [ExpenseCategoryItem],
        importedAt: Date = Date()
    ) throws -> (result: PDFImportResult, account: Account) {
        guard !statement.rows.isEmpty else {
            throw PDFImporterError.noTransactionsFound
        }

        var workingAccounts = accounts
        var accountsToCreate: [Account] = []
        let account = resolveAccount(for: statement, accounts: accounts, accountsToCreate: &accountsToCreate)
        workingAccounts.append(contentsOf: accountsToCreate)

        let memory = MerchantCategoryMemory(transactions: existingTransactions)
        let knownFingerprints = Set(existingTransactions.compactMap(\.fingerprint))

        var occurrences: [String: Int] = [:]
        var skipped = 0
        var newTransactions: [Transaction] = []

        for row in statement.rows {
            let baseKey = [
                "tbank", statement.contractNumber, row.timestampKey,
                String(Int((row.amount * 100).rounded())), StatementDeduplicator.normalizedDetails(row.details)
            ].joined(separator: "|")
            let occurrence = occurrences[baseKey, default: 0]
            occurrences[baseKey] = occurrence + 1

            let fingerprint = "tbank:" + hash("\(baseKey)|\(occurrence)")
            if knownFingerprints.contains(fingerprint) {
                skipped += 1
                continue
            }

            newTransactions.append(makeTransaction(
                from: row,
                fingerprint: fingerprint,
                account: account,
                fileName: fileName,
                importedAt: importedAt,
                rules: rules,
                categories: categories,
                memory: memory,
                accounts: &workingAccounts,
                accountsToCreate: &accountsToCreate
            ))
        }

        guard !newTransactions.isEmpty else {
            throw PDFImporterError.noNewTransactionsFound
        }

        PDFImporter.linkRefunds(newTransactions, existing: existingTransactions)

        let result = PDFImportResult(
            importedAt: importedAt,
            fileName: fileName,
            accountsToCreate: accountsToCreate,
            transactions: newTransactions,
            walletConfirmations: [],
            skippedDuplicatesCount: skipped,
            settledAmountsCount: 0,
            repairedCount: 0,
            modifications: [],
            mismatchedOperationTypes: statement.mismatchedTotals,
            unrecognizedLinesCount: statement.unrecognizedCount
        )
        return (result, account)
    }

    private static func makeTransaction(
        from row: TBankRow,
        fingerprint: String,
        account: Account,
        fileName: String,
        importedAt: Date,
        rules: [CategoryRule],
        categories: [ExpenseCategoryItem],
        memory: MerchantCategoryMemory,
        accounts: inout [Account],
        accountsToCreate: inout [Account]
    ) -> Transaction {
        let classification = classify(row)
        let absoluteAmount = abs(row.amount)

        var kind: TransactionKind
        var details = row.details
        var fromAccount: Account?
        var toAccount: Account?
        var toAmount: Double?
        var toCurrency: String?
        var category: CategoryMatch?
        var purpose: TransactionPurpose?

        switch classification {
        case .purchase(let merchant):
            kind = .expense
            details = merchant
            fromAccount = account
            category = CategoryRuleEngine.match(
                operationType: "Покупка", details: merchant,
                rules: rules, existingCategories: categories, memory: memory
            )

        case .fee:
            kind = .expense
            fromAccount = account
            category = CategoryRuleEngine.match(
                operationType: "Разное", details: row.details,
                rules: rules, existingCategories: categories, memory: memory
            )

        case .cashWithdrawal:
            kind = .transfer
            fromAccount = account
            toAccount = PDFImporter.resolveOrCreateCashAccount(
                currencyCode: "RUB", accounts: &accounts, accountsToCreate: &accountsToCreate
            )
            toAmount = absoluteAmount
            toCurrency = "RUB"

        case .ownTransferOut:
            // Вторая половина перевода придёт в выписке другого счёта (как доход «своих денег»),
            // поэтому здесь получатель не указывается — иначе баланс посчитался бы дважды.
            kind = .transfer
            fromAccount = account
            purpose = .ownTransfer

        case .externalTransferOut:
            kind = .transfer
            fromAccount = account

        case .refund:
            kind = .income
            toAccount = account
            purpose = .refund
            category = CategoryRuleEngine.match(
                operationType: "Покупка", details: row.details,
                rules: rules, existingCategories: categories, memory: memory
            )

        case .ownTransferIn:
            kind = .income
            toAccount = account
            purpose = .ownTransfer

        case .income:
            kind = .income
            toAccount = account
        }

        let transaction = Transaction(
            date: row.date,
            kindRaw: kind.rawValue,
            amount: absoluteAmount,
            currencyCode: "RUB",
            toAmount: toAmount,
            toCurrencyCode: toCurrency,
            details: details,
            foreignAmount: row.foreignAmount.map(abs),
            foreignCurrencyCode: row.foreignCurrency,
            rubAmount: absoluteAmount,
            categoryName: category?.category,
            subcategoryName: category?.subcategory,
            fingerprint: fingerprint,
            sourceFileName: fileName,
            importedAt: importedAt,
            createdAt: importedAt,
            fromAccount: fromAccount,
            toAccount: toAccount
        )
        if let purpose {
            transaction.purpose = purpose
        }
        return transaction
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    // MARK: - Баланс дебетового счёта

    /// Выравнивает баланс дебетового счёта по «доступному остатку» из выписки: у счёта нет
    /// начального остатка, поэтому баланс по операциям за период отличается от настоящего
    /// на то, что лежало на счёте до выписки. Заводит (или поправляет) одну операцию
    /// «Начальный остаток Т-Банк» — перевод извне перед самой ранней операцией.
    ///
    /// Кредитную карту не трогает: там «доступный остаток» — это свободный лимит.
    /// - Returns: на сколько поправлен баланс; nil — править было нечего.
    @discardableResult
    static func alignBalance(statement: TBankStatement, account: Account, context: ModelContext) throws -> Double? {
        guard !statement.isCredit,
              let closing = statement.availableBalance,
              let balanceDate = statement.availableBalanceDate else { return nil }

        let all = try AllTransactionsFetch.all(in: context)
        let accountID = account.persistentModelID

        func touches(_ transaction: Transaction) -> Bool {
            transaction.fromAccount?.persistentModelID == accountID || transaction.toAccount?.persistentModelID == accountID
        }

        let ownTransactions = all.filter(touches)
        let existingAdjustment = ownTransactions.first { $0.kind == .transfer && $0.details == balanceAdjustmentDetails }
        let realOperations = ownTransactions.filter { $0 !== existingAdjustment }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TBankStatementParser.moscow
        guard let cutoff = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: balanceDate)),
              // Остаток указан на дату выписки: если в счёте есть операции позже, сверять не с чем.
              realOperations.allSatisfy({ $0.date < cutoff }) else { return nil }

        return try setBalance(account: account, to: closing, context: context)
    }

    /// Доводит баланс счёта до `target` операцией «Начальный остаток Т-Банк» — переводом
    /// извне перед самой ранней операцией счёта (в аналитику такие переводы не попадают).
    /// Повторный вызов поправляет ту же операцию.
    /// - Returns: на сколько поправлен баланс; nil — править было нечего.
    @discardableResult
    static func setBalance(account: Account, to target: Double, context: ModelContext) throws -> Double? {
        let all = try AllTransactionsFetch.all(in: context)
        let accountID = account.persistentModelID

        let ownTransactions = all.filter {
            $0.fromAccount?.persistentModelID == accountID || $0.toAccount?.persistentModelID == accountID
        }
        let existingAdjustment = ownTransactions.first { $0.kind == .transfer && $0.details == balanceAdjustmentDetails }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TBankStatementParser.moscow
        let earliest = ownTransactions.filter { $0 !== existingAdjustment }.map(\.date).min() ?? Date()

        let appBalance = AccountBalanceCalculator.balance(for: account, transactions: ownTransactions)
        let difference = ((target - appBalance) * 100).rounded() / 100
        guard abs(difference) >= 0.005 else { return nil }

        let currentValue = existingAdjustment.map { $0.toAccount?.persistentModelID == accountID ? $0.amount : -$0.amount } ?? 0
        let newValue = ((currentValue + difference) * 100).rounded() / 100

        let adjustment: Transaction
        if let existingAdjustment {
            adjustment = existingAdjustment
        } else {
            let dayBefore = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: earliest)) ?? earliest
            adjustment = Transaction(
                date: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayBefore) ?? dayBefore,
                kindRaw: TransactionKind.transfer.rawValue,
                amount: 0,
                currencyCode: "RUB",
                details: balanceAdjustmentDetails,
                note: "Выровнено по данным Т-Банка"
            )
            context.insert(adjustment)
        }

        if abs(newValue) < 0.005 {
            context.delete(adjustment)
        } else {
            adjustment.amount = abs(newValue)
            adjustment.toAmount = nil
            adjustment.fromAccount = newValue < 0 ? account : nil
            adjustment.toAccount = newValue > 0 ? account : nil
        }

        try context.save()
        return difference
    }
}
