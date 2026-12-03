import Foundation
import SwiftData
@testable import Finances

/// Собирает текст справки Т-Банка в том виде, в каком его отдаёт `PDFPage.string`:
/// страницы с повторяющейся шапкой таблицы и подвалом, строки «дата / время / дата / время /
/// суммы + описание», номер карты то в конце первой строки, то отдельной строкой.
struct TBankFixture {
    struct Row {
        let day: String
        let time: String
        let amount: Double
        /// Описание по строкам, как оно переносится в PDF.
        let description: [String]
        var card: String? = "6105"
        /// Номер карты стоит в конце первой строки описания, а не отдельной строкой.
        var cardInline = true
        var foreign: (amount: Double, symbol: String)?
        /// Вместо номера карты — тире (кэшбэк).
        var dashInsteadOfCard = false
    }

    var contract = "5297157462"
    var accountNumber = "40817810500026622727"
    var available: Double? = 1890.50
    var availableDate = "03.12.2026"
    var periodStart = "03.12.2025"
    var periodEnd = "03.12.2026"
    var rowsPerPage = 100
    var rows: [Row] = []
    /// Итоги в конце; nil — посчитать по строкам.
    var totalsOverride: (income: Double, expense: Double)?
    var includeTotals = true

    @discardableResult
    mutating func op(
        _ day: String,
        _ time: String,
        _ amount: Double,
        _ description: String...,
        card: String? = "6105",
        cardInline: Bool = true,
        foreign: (Double, String)? = nil
    ) -> Self {
        rows.append(Row(
            day: day, time: time, amount: amount, description: description,
            card: card, cardInline: cardInline, foreign: foreign.map { ($0.0, $0.1) }
        ))
        return self
    }

    var income: Double { rows.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount } }
    var expense: Double { rows.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount } }

    var pages: [String] {
        let chunks = stride(from: 0, to: max(rows.count, 1), by: rowsPerPage).map {
            Array(rows[$0..<min($0 + rowsPerPage, rows.count)])
        }
        return chunks.enumerated().map { index, chunk in
            var lines: [String] = []
            if index == 0 {
                lines += [
                    "АКЦИОНЕРНОЕ ОБЩЕСТВО «ТБАНК»",
                    "РОССИЯ, 127287, МОСКВА, УЛ. 2-Я ХУТОРСКАЯ, Д. 38А, СТР. 26",
                    "Справка о движении средств",
                    "Исх. № 60ad7bed",
                    "Матиенко Андрей Павлович",
                    "О продукте",
                    "Номер договора: \(contract)",
                    "Номер лицевого счета: \(accountNumber)",
                ]
                if let available {
                    lines.append("Сумма доступного остатка на \(availableDate): \(Self.money(available)) ₽")
                }
                lines.append("Движение средств за период с \(periodStart) по \(periodEnd)")
            }
            lines += [
                "Дата и время", "операции", "Дата", "списания", "Сумма в валюте", "операции",
                "Сумма операции", "в валюте карты", "Описание", "операции", "Номер", "карты",
            ]
            for row in chunk { lines += Self.lines(for: row) }
            if index == chunks.count - 1, includeTotals {
                let totals = totalsOverride ?? (income, expense)
                lines += ["Пополнения:", "Расходы:", Self.commaMoney(totals.income) + " ₽", Self.commaMoney(totals.expense) + " ₽", "С уважением,"]
            }
            lines += [
                "АО «ТБанк» универсальная лицензия Банка России № 2673, к/с 30101810145250000974 в ГУ Банка России по ЦФО",
                "БИК 044525974 ИНН 7710140679 КПП 771301001",
                "\(index + 1)",
            ]
            return lines.joined(separator: "\n")
        }
    }

    var statement: TBankStatement? { TBankStatementParser.parse(pageTexts: pages) }

    private static func lines(for row: Row) -> [String] {
        var lines = [row.day, row.time, row.day, row.time]
        let accountMoney = money(row.amount)
        let symbol = row.foreign?.symbol ?? "₽"
        let operationMoney = row.foreign.map { money($0.amount) } ?? accountMoney

        var first = "\(operationMoney) \(symbol) \(accountMoney) ₽"
        let description = row.description
        if let head = description.first {
            first += " " + head
        }
        if row.cardInline, let card = row.card, description.count == 1 {
            first += " " + card
        }
        lines.append(first)

        if !row.cardInline, let card = row.card {
            lines.append(card)
        }
        lines += description.dropFirst()
        if row.cardInline, let card = row.card, description.count > 1 {
            lines.append(card)
        }
        if row.dashInsteadOfCard { lines.append("—") }
        return lines
    }

    /// «-1 250.00»: пробел между тысячами, точка — разделитель дробной части, знак всегда.
    static func money(_ value: Double) -> String {
        let sign = value < 0 ? "-" : "+"
        return sign + grouped(abs(value), decimal: ".")
    }

    /// «12 272 118,04» — как в итогах выписки.
    static func commaMoney(_ value: Double) -> String {
        grouped(value, decimal: ",")
    }

    private static func grouped(_ value: Double, decimal: String) -> String {
        let cents = Int((value * 100).rounded())
        let whole = String(cents / 100)
        var groupedWhole = ""
        for (index, character) in whole.reversed().enumerated() {
            if index > 0, index % 3 == 0 { groupedWhole.append(" ") }
            groupedWhole.append(character)
        }
        return String(groupedWhole.reversed()) + decimal + String(format: "%02d", cents % 100)
    }
}

/// Дата и время по Москве, как их хранит импорт Т-Банка.
func moscowDate(_ day: String, _ time: String = "00:00") -> Date {
    TBankStatementParser.date(day, time: time)!
}

/// Изолированная среда для Т-Банка и сопутствующих тестов: SwiftData в памяти.
@MainActor
final class BankTestEnvironment {
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        container = try ModelContainer(
            for: Transaction.self, Account.self, ExpenseCategoryItem.self, TransactionTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
    }

    var transactions: [Transaction] { (try? context.fetch(FetchDescriptor<Transaction>())) ?? [] }
    var accounts: [Account] { (try? context.fetch(FetchDescriptor<Account>())) ?? [] }
    var categories: [ExpenseCategoryItem] { (try? context.fetch(FetchDescriptor<ExpenseCategoryItem>())) ?? [] }

    @discardableResult
    func makeAccount(_ name: String, _ currency: String, type: AccountType = .bankCard, note: String? = nil) -> Account {
        let account = Account(name: name, currencyCode: currency, typeRaw: type.rawValue, note: note)
        context.insert(account)
        return account
    }

    func balance(_ account: Account) -> Double {
        AccountBalanceCalculator.balance(for: account, transactions: transactions)
    }

    @discardableResult
    func importTBank(_ fixture: TBankFixture, fileName: String = "tbank.pdf") throws -> (result: PDFImportResult, account: Account) {
        let statement = try unwrap(fixture.statement, "справка Т-Банка не разобрана")
        let imported = try TBankImporter.importStatement(
            statement,
            fileName: fileName,
            existingTransactions: transactions,
            accounts: accounts,
            rules: [],
            categories: []
        )
        imported.result.accountsToCreate.forEach { context.insert($0) }
        imported.result.transactions.forEach { context.insert($0) }
        try context.save()
        return imported
    }

    @discardableResult
    func add(
        _ kind: TransactionKind,
        _ amount: Double,
        _ currency: String,
        _ details: String,
        on day: String,
        from: Account? = nil,
        to: Account? = nil,
        toAmount: Double? = nil,
        category: String? = nil,
        subcategory: String? = nil,
        rub: Double? = nil
    ) -> Transaction {
        let transaction = Transaction(
            date: moscowDate(day, "12:00"),
            kindRaw: kind.rawValue,
            amount: amount,
            currencyCode: currency,
            toAmount: toAmount,
            toCurrencyCode: toAmount == nil ? nil : to?.currencyCode,
            details: details,
            rubAmount: rub,
            categoryName: category,
            subcategoryName: subcategory,
            fromAccount: from,
            toAccount: to
        )
        context.insert(transaction)
        return transaction
    }
}

struct MissingValueError: Error, CustomStringConvertible {
    let description: String
}

func unwrap<T>(_ value: T?, _ message: String = "значение nil") throws -> T {
    guard let value else { throw MissingValueError(description: message) }
    return value
}
