import Foundation
import SwiftData
import PDFKit

nonisolated enum PDFImporterError: LocalizedError {
    case failedToAccessFile
    case failedToReadPDF
    case noTransactionsFound
    case noNewTransactionsFound

    var errorDescription: String? {
        switch self {
        case .failedToAccessFile:
            return "Не удалось получить доступ к файлу."
        case .failedToReadPDF:
            return "Не удалось прочитать PDF."
        case .noTransactionsFound:
            return "В PDF не найдено ни одной операции."
        case .noNewTransactionsFound:
            return "Все операции из этого PDF уже были импортированы."
        }
    }
}

/// Что оказалось в PDF: выписка Kaspi Gold или справка Т-Банка.
nonisolated enum ImportedStatement {
    case kaspi(KaspiStatement)
    case tbank(TBankStatement)
}

enum PDFImporter {
    /// Определяет банк по первой странице и разбирает выписку. Медленная часть импорта —
    /// вызывать вне главного потока.
    nonisolated static func readAnyStatement(
        from url: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> ImportedStatement {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let document = PDFDocument(url: url) else {
            throw PDFImporterError.failedToReadPDF
        }

        if let firstPage = document.page(at: 0)?.string, TBankStatementParser.isTBank(firstPage: firstPage) {
            var pageTexts: [String] = []
            for index in 0..<document.pageCount {
                pageTexts.append(document.page(at: index)?.string ?? "")
                progress?(Double(index + 1) / Double(document.pageCount))
            }
            guard let statement = TBankStatementParser.parse(pageTexts: pageTexts) else {
                throw PDFImporterError.failedToReadPDF
            }
            return .tbank(statement)
        }

        let lines = try PDFLayoutTextExtractor.extractLines(from: url, progress: progress)
        return .kaspi(KaspiStatementParser.parse(lines: lines))
    }

    /// Сколько последних дней периода выписки считаются «в обработке».
    /// Для валютных операций Kaspi показывает там предварительную сумму в тенге,
    /// а в следующей выписке — окончательную (разница — единицы и десятки тенге).
    private static let pendingWindowDays = 4

    /// Читает и разбирает PDF. Медленная часть импорта — вызывать вне главного потока.
    ///
    /// - Parameter progress: доля прочитанных страниц, от 0 до 1 (вызывается на том же потоке).
    nonisolated static func readStatement(
        from url: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> KaspiStatement {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let lines = try PDFLayoutTextExtractor.extractLines(from: url, progress: progress)
        return KaspiStatementParser.parse(lines: lines)
    }

    /// Импортирует разобранную выписку Kaspi Gold.
    ///
    /// Новые операции возвращаются в `transactions` — их нужно вставить в контекст.
    /// Уже существующие совпавшие транзакции обновляются на месте (уточнённая сумма,
    /// исправленный знак «Курсовой разницы»), поэтому после вызова контекст нужно сохранить.
    /// Найденные в выписке оплаты из Apple Pay не трогаются: их заменяют строки выписки
    /// из `walletConfirmations` (см. `ApplePayExpenses.replaceWithStatement`).
    static func importStatement(
        _ statement: KaspiStatement,
        fileName: String,
        existingTransactions: [Transaction],
        accounts: [Account],
        rules: [CategoryRule],
        categories: [ExpenseCategoryItem],
        rubRates: RubRateTable,
        importedAt: Date = Date()
    ) throws -> PDFImportResult {
        let rows = statement.rows

        guard !rows.isEmpty else {
            throw PDFImporterError.noTransactionsFound
        }

        let context = ImportContext(
            kaspiAccount: AccountLookup.kaspi(in: accounts),
            rules: rules,
            categories: categories,
            rubRates: rubRates,
            fileName: fileName,
            importedAt: importedAt,
            settledBefore: settledBoundary(for: statement),
            memory: MerchantCategoryMemory(transactions: existingTransactions)
        )

        let candidates = matchCandidates(
            existingTransactions,
            statement: statement,
            kaspiAccount: context.kaspiAccount
        )

        let matching = StatementDeduplicator.match(
            rows: rows,
            existing: candidates.map { snapshot(of: $0, kaspiAccount: context.kaspiAccount) }
        )

        var settledCount = 0
        var repairedCount = 0
        var modifications: [TransactionModification] = []
        var walletMatches: [(rowIndex: Int, payment: Transaction)] = []

        for match in matching.matches {
            let transaction = candidates[match.existingIndex]
            // Оплату из Apple Pay заменит строка выписки — с точной суммой и названием из банка.
            if transaction.isAwaitingStatement {
                walletMatches.append((match.rowIndex, transaction))
                continue
            }

            let before = TransactionFieldValues(transaction)
            let outcome = update(transaction, with: rows[match.rowIndex], context: context)
            if outcome.amountSettled { settledCount += 1 }
            if outcome.repaired { repairedCount += 1 }

            let after = TransactionFieldValues(transaction)
            if after != before {
                modifications.append(TransactionModification(
                    transactionKey: ImportHistory.key(of: transaction),
                    before: before,
                    after: after
                ))
            }
        }

        let newRowIndices = (matching.unmatchedRowIndices + walletMatches.map(\.rowIndex)).sorted()
        let newRows = newRowIndices.map { rows[$0] }
        let fingerprints = StatementDeduplicator.fingerprints(
            for: newRows,
            avoiding: Set(existingTransactions.compactMap(\.fingerprint))
        )
        var workingAccounts = accounts
        var accountsToCreate: [Account] = []

        let newTransactions = zip(newRows, fingerprints).map { row, fingerprint in
            makeTransaction(
                from: row,
                fingerprint: fingerprint,
                context: context,
                accounts: &workingAccounts,
                accountsToCreate: &accountsToCreate
            )
        }

        guard !newTransactions.isEmpty || settledCount > 0 || repairedCount > 0 else {
            throw PDFImporterError.noNewTransactionsFound
        }

        linkRefunds(newTransactions, existing: existingTransactions)

        let transactionsByRow = Dictionary(uniqueKeysWithValues: zip(newRowIndices, newTransactions))
        let walletConfirmations = walletMatches.compactMap { match in
            transactionsByRow[match.rowIndex].map { WalletConfirmation(payment: match.payment, statementTransaction: $0) }
        }

        return PDFImportResult(
            importedAt: context.importedAt,
            fileName: context.fileName,
            accountsToCreate: accountsToCreate,
            transactions: newTransactions,
            walletConfirmations: walletConfirmations,
            skippedDuplicatesCount: matching.matches.count - walletMatches.count,
            settledAmountsCount: settledCount,
            repairedCount: repairedCount,
            modifications: modifications,
            mismatchedOperationTypes: statement.mismatchedTypes.map(\.summaryTitle),
            unrecognizedLinesCount: statement.unrecognizedLines.count
        )
    }

    // MARK: - Matching

    private struct ImportContext {
        let kaspiAccount: Account?
        let rules: [CategoryRule]
        let categories: [ExpenseCategoryItem]
        /// Курсы к рублю по дням — ₽-эквивалент считается по курсу на дату операции.
        let rubRates: RubRateTable
        let fileName: String
        let importedAt: Date
        /// Операции до этой даты (не включительно) уже проведены окончательно.
        let settledBefore: Date
        /// Категории, которые пользователь сам выбирал для мерчантов.
        let memory: MerchantCategoryMemory

        func isSettled(_ row: ParsedStatementRow) -> Bool {
            row.date < settledBefore
        }
    }

    private static func settledBoundary(for statement: KaspiStatement) -> Date {
        let calendar = KaspiStatementParser.calendar
        let periodEnd = statement.periodEnd ?? statement.rows.map(\.date).max() ?? Date()
        let lastDay = calendar.startOfDay(for: periodEnd)
        return calendar.date(byAdding: .day, value: -(pendingWindowDays - 1), to: lastDay) ?? lastDay
    }

    /// Транзакции, с которыми имеет смысл сравнивать строки выписки:
    /// по счёту Kaspi (или созданные импортом) и рядом с периодом выписки. Окно с запасом:
    /// точный день всё равно сверяет `StatementDeduplicator`.
    private static func matchCandidates(
        _ transactions: [Transaction],
        statement: KaspiStatement,
        kaspiAccount: Account?
    ) -> [Transaction] {
        let calendar = KaspiStatementParser.calendar
        let rowDates = statement.rows.map(\.date)

        guard let firstDate = statement.periodStart ?? rowDates.min(),
              let lastDate = statement.periodEnd ?? rowDates.max(),
              let lowerBound = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: firstDate)),
              let upperBound = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: lastDate)) else {
            return []
        }

        // Окно дат — двоичным поиском по списку «новые сверху», без чтения даты
        // у каждой операции истории.
        let window = dateWindow(transactions, from: lowerBound, through: upperBound)
        return window.filter { transaction in
            guard transaction.date >= lowerBound, transaction.date < upperBound else { return false }
            // Оплата из Apple Pay в чужой валюте могла записаться без счёта.
            return transaction.fingerprint != nil
                || (transaction.isAwaitingStatement && transaction.fromAccount == nil)
                || isKaspi(transaction.fromAccount, kaspiAccount)
                || isKaspi(transaction.toAccount, kaspiAccount)
        }
    }

    static func snapshot(of transaction: Transaction, kaspiAccount: Account?) -> TransactionSnapshot {
        TransactionSnapshot(
            date: transaction.date,
            details: transaction.details,
            amount: abs(transaction.amount),
            currencyCode: transaction.currencyCode,
            foreignAmount: transaction.foreignAmount,
            foreignCurrencyCode: transaction.foreignCurrencyCode,
            direction: direction(of: transaction, kaspiAccount: kaspiAccount),
            wasImported: transaction.fingerprint != nil,
            isFromWallet: transaction.isAwaitingStatement
        )
    }

    private static func direction(of transaction: Transaction, kaspiAccount: Account?) -> Int {
        switch transaction.kind {
        case .expense:
            return -1
        case .income:
            return 1
        case .transfer:
            if isKaspi(transaction.toAccount, kaspiAccount) { return 1 }
            return -1
        }
    }

    private static func isKaspi(_ account: Account?, _ kaspiAccount: Account?) -> Bool {
        guard let account, let kaspiAccount else { return false }
        return account.persistentModelID == kaspiAccount.persistentModelID
    }

    // MARK: - Updating existing

    private struct UpdateOutcome {
        var amountSettled = false
        var repaired = false
    }

    private static func update(
        _ transaction: Transaction,
        with row: ParsedStatementRow,
        context: ImportContext
    ) -> UpdateOutcome {
        var outcome = UpdateOutcome()

        // Старый парсер игнорировал знак и записывал «+» по покупке
        // (курсовая разница, возврат) как расход.
        if row.operationType == .purchase || row.operationType == .misc {
            if row.amount > 0, transaction.kind == .expense {
                transaction.kind = .income
                transaction.toAccount = transaction.fromAccount ?? context.kaspiAccount
                transaction.fromAccount = nil
                // Курсовая разница и возврат остаются в категории покупки — в аналитике они её уменьшают.
                if isRefund(row), transaction.purpose == nil {
                    transaction.purpose = .refund
                }
                outcome.repaired = true
            } else if row.amount < 0, transaction.kind == .income {
                transaction.kind = .expense
                transaction.fromAccount = transaction.toAccount ?? context.kaspiAccount
                transaction.toAccount = nil
                if transaction.categoryName == nil {
                    let match = matchCategory(for: row, context: context)
                    transaction.categoryName = match?.category
                    transaction.subcategoryName = match?.subcategory
                }
                outcome.repaired = true
            }
        }

        // Возврат, который раньше импортировался обычным доходом.
        if isRefund(row), transaction.kind == .income, transaction.purpose == nil {
            transaction.purpose = .refund
            if transaction.categoryName == nil {
                let match = matchCategory(for: row, context: context)
                transaction.categoryName = match?.category
                transaction.subcategoryName = match?.subcategory
            }
            outcome.repaired = true
        }

        if row.isExchangeRateDifference, (transaction.note ?? "").isEmpty {
            transaction.note = Transaction.exchangeRateDifferenceNote
            outcome.repaired = true
        }

        // Предварительная сумма в тенге из прошлой выписки → окончательная.
        let settledAmount = abs(row.amount)
        if context.isSettled(row),
           CurrencyDisplay.normalizedCode(from: transaction.currencyCode) == CurrencyDisplay.normalizedCode(from: row.accountCurrency),
           abs(transaction.amount - settledAmount) >= 0.005 {
            if let toCurrency = transaction.toCurrencyCode,
               CurrencyDisplay.normalizedCode(from: toCurrency) == CurrencyDisplay.normalizedCode(from: transaction.currencyCode) {
                transaction.toAmount = settledAmount
            }
            transaction.amount = settledAmount
            transaction.rubAmount = makeRubAmount(
                amount: settledAmount,
                currencyCode: transaction.currencyCode,
                date: transaction.date,
                context: context
            )
            outcome.amountSettled = true
        }

        return outcome
    }

    // MARK: - Creating new

    private static func makeTransaction(
        from row: ParsedStatementRow,
        fingerprint: String,
        context: ImportContext,
        accounts: inout [Account],
        accountsToCreate: inout [Account]
    ) -> Transaction {
        let sourceCurrency = CurrencyDisplay.normalizedCode(from: row.accountCurrency)
        let foreignCurrency = row.foreignCurrency.map { CurrencyDisplay.normalizedCode(from: $0) }
        let absoluteAmount = abs(row.amount)
        let isCredit = row.amount > 0
        let kaspiAccount = context.kaspiAccount

        let kind: TransactionKind
        var fromAccount: Account?
        var toAccount: Account?
        var toAmount: Double?
        var toCurrencyCode: String?
        var category: CategoryMatch?

        switch (row.operationType, isCredit) {
        case (.withdrawal, false):
            // Снятие наличных — перевод с Kaspi на кошелёк наличных в валюте выдачи.
            let destinationCurrency = foreignCurrency ?? sourceCurrency
            kind = .transfer
            fromAccount = kaspiAccount
            toAccount = resolveOrCreateCashAccount(
                currencyCode: destinationCurrency,
                accounts: &accounts,
                accountsToCreate: &accountsToCreate
            )
            toAmount = abs(row.foreignAmount ?? row.amount)
            toCurrencyCode = destinationCurrency

        case (.transfer, false):
            kind = .transfer
            fromAccount = kaspiAccount

        case (_, true):
            kind = .income
            toAccount = kaspiAccount
            // Курсовая разница «в плюс» и возврат уменьшают расходы своей категории — нужна категория покупки.
            if row.isExchangeRateDifference || isRefund(row) {
                category = matchCategory(for: row, context: context)
            }

        case (_, false):
            kind = .expense
            fromAccount = kaspiAccount
            category = matchCategory(for: row, context: context)
        }

        let transaction = Transaction(
            date: row.date,
            kindRaw: kind.rawValue,
            amount: absoluteAmount,
            currencyCode: sourceCurrency,
            toAmount: toAmount,
            toCurrencyCode: toCurrencyCode,
            details: row.details,
            foreignAmount: row.foreignAmount.map(abs),
            foreignCurrencyCode: foreignCurrency,
            rubAmount: makeRubAmount(
                amount: absoluteAmount,
                currencyCode: sourceCurrency,
                date: row.date,
                context: context
            ),
            categoryName: category?.category,
            subcategoryName: category?.subcategory,
            note: row.isExchangeRateDifference ? Transaction.exchangeRateDifferenceNote : nil,
            fingerprint: fingerprint,
            sourceFileName: context.fileName,
            importedAt: context.importedAt,
            createdAt: context.importedAt,
            fromAccount: fromAccount,
            toAccount: toAccount
        )
        if isRefund(row) {
            transaction.purpose = .refund
        }
        return transaction
    }

    /// Зачисление по покупке, кроме курсовой разницы, — возврат от магазина.
    private static func isRefund(_ row: ParsedStatementRow) -> Bool {
        row.operationType == .purchase && row.amount > 0 && !row.isExchangeRateDifference
    }

    /// Возвраты из выписки привязываются к покупке, если она однозначна:
    /// тот же магазин и валюта, сумма не меньше возврата, за полгода до него.
    static func linkRefunds(_ newTransactions: [Transaction], existing: [Transaction]) {
        let refunds = newTransactions.filter { $0.isRefund && $0.refundOfLinkKey == nil }
        guard let earliestRefund = refunds.map(\.date).min(),
              let latestRefund = refunds.map(\.date).max() else { return }
        // Покупки отбираются один раз — только из окна дат возвратов, а не по всей
        // истории на каждый возврат.
        let windowStart = Calendar.current.date(byAdding: .day, value: -RefundLinker.maxDaysBeforeRefund, to: earliestRefund) ?? .distantPast
        let pool = RefundLinker.candidates(
            from: dateWindow(existing, from: windowStart, through: latestRefund) + newTransactions
        )
        for refund in refunds {
            if let purchase = RefundLinker.automaticPurchase(for: refund, among: pool) {
                refund.linkRefund(to: purchase)
            }
        }
    }

    /// Операции в [start, end] из списка «новые сверху» — двоичным поиском,
    /// не читая дату каждой. Неотсортированный список проходится целиком.
    static func dateWindow(_ transactions: [Transaction], from start: Date, through end: Date) -> [Transaction] {
        func firstIndex(where predicate: (Date) -> Bool) -> Int {
            var low = 0
            var high = transactions.count
            while low < high {
                let mid = (low + high) / 2
                if predicate(transactions[mid].date) { high = mid } else { low = mid + 1 }
            }
            return low
        }
        let isNewestFirst = transactions.count < 2 || transactions[0].date >= transactions[transactions.count - 1].date
        guard isNewestFirst else {
            return transactions.filter { $0.date >= start && $0.date <= end }
        }
        let lower = firstIndex { $0 <= end }
        let upper = firstIndex { $0 < start }
        return lower < upper ? Array(transactions[lower..<upper]) : []
    }

    private static func matchCategory(for row: ParsedStatementRow, context: ImportContext) -> CategoryMatch? {
        CategoryRuleEngine.match(
            operationType: row.operationType.rawValue,
            details: row.details,
            rules: context.rules,
            existingCategories: context.categories,
            memory: context.memory
        )
    }

    private static func makeRubAmount(
        amount: Double,
        currencyCode: String,
        date: Date,
        context: ImportContext
    ) -> Double? {
        context.rubRates.rubAmount(amount: amount, currencyCode: currencyCode, on: date)
    }

    static func resolveOrCreateCashAccount(
        currencyCode: String,
        accounts: inout [Account],
        accountsToCreate: inout [Account]
    ) -> Account {
        let normalized = CurrencyDisplay.normalizedCode(from: currencyCode)

        if let existing = accounts.first(where: {
            CurrencyDisplay.normalizedCode(from: $0.currencyCode) == normalized &&
            $0.type == .cash
        }) {
            return existing
        }

        let newAccount = Account(
            name: "Cash \(normalized)",
            currencyCode: normalized,
            typeRaw: AccountType.cash.rawValue,
            note: "Создан автоматически при импорте PDF"
        )

        accounts.append(newAccount)
        accountsToCreate.append(newAccount)
        return newAccount
    }
}
