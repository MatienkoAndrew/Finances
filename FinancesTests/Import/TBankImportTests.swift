import Foundation
import SwiftData
import Testing
@testable import Finances

// MARK: - Парсер

@MainActor
@Suite("Т-Банк: разбор справки")
struct TBankParserTests {
    private func basic() -> TBankFixture {
        var fixture = TBankFixture()
        fixture.op("28.11.2026", "07:11", -850, "Оплата в EuroAvia")
        fixture.op("26.11.2026", "13:46", -75_000, "Внешний перевод по", "номеру телефона", "+79533181323")
        fixture.op("25.11.2026", "15:43", 10_000, "Пополнение. Система", "быстрых платежей")
        return fixture
    }

    @Test("Читает договор, счёт, остаток, период и строки; итоги сходятся")
    func parsesHeaderAndRows() throws {
        let statement = try unwrap(basic().statement)

        #expect(statement.contractNumber == "5297157462")
        #expect(statement.accountNumber == "40817810500026622727")
        #expect(statement.availableBalance == 1890.50)
        #expect(statement.isCredit == false)
        #expect(statement.rows.count == 3)
        #expect(statement.unrecognizedCount == 0)
        #expect(statement.mismatchedTotals.isEmpty)
        #expect(statement.totalIncome == 10_000 && statement.totalExpense == 75_850)
        #expect(statement.periodStart == moscowDate("03.12.2025") && statement.periodEnd == moscowDate("03.12.2026"))
    }

    @Test("Дата и время операции — по Москве")
    func moscowTime() throws {
        let row = try unwrap(basic().statement?.rows.first)
        #expect(row.date == moscowDate("28.11.2026", "07:11"))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        let parts = calendar.dateComponents([.hour, .minute, .day], from: row.date)
        #expect(parts.hour == 7 && parts.minute == 11 && parts.day == 28)
    }

    @Test("Описание в несколько строк склеивается, номер карты отделяется")
    func multilineDescriptionAndCard() throws {
        let rows = try unwrap(basic().statement).rows
        #expect(rows[0].details == "Оплата в EuroAvia" && rows[0].cardLast4 == "6105")
        #expect(rows[1].details == "Внешний перевод по номеру телефона +79533181323" && rows[1].cardLast4 == "6105")
        #expect(rows[2].details == "Пополнение. Система быстрых платежей")
    }

    @Test("Номер карты отдельной строкой посреди описания не попадает в текст")
    func cardInTheMiddle() throws {
        var fixture = TBankFixture()
        fixture.rows.append(.init(
            day: "03.12.2025", time: "13:56", amount: -1250,
            description: ["Оплата в", "RK*TELECOM_OPERATORS"], card: "6105", cardInline: false
        ))
        let row = try unwrap(fixture.statement?.rows.first)
        #expect(row.details == "Оплата в RK*TELECOM_OPERATORS")
        #expect(row.cardLast4 == "6105")
    }

    @Test("Кэшбэк с тире вместо карты: карты нет, тире в описание не попадает")
    func dashInsteadOfCard() throws {
        var fixture = TBankFixture()
        fixture.rows.append(.init(
            day: "26.08.2026", time: "10:00", amount: 10,
            description: ["Кэшбэк за обычные", "покупки"], card: nil, cardInline: false, dashInsteadOfCard: true
        ))
        let row = try unwrap(fixture.statement?.rows.first)
        #expect(row.details == "Кэшбэк за обычные покупки")
        #expect(row.cardLast4 == nil)
    }

    @Test("Подвал страницы (лицензия, БИК, номер страницы) не попадает в описание последней операции")
    func footerDoesNotLeak() throws {
        var fixture = basic()
        fixture.rowsPerPage = 1
        let statement = try unwrap(fixture.statement)
        #expect(statement.rows.count == 3)
        #expect(statement.rows.allSatisfy { !$0.details.contains("ТБанк") && !$0.details.contains("БИК") })
        #expect(statement.mismatchedTotals.isEmpty)
    }

    @Test("Операции на нескольких страницах: ни одна не теряется и не дублируется")
    func multiplePages() throws {
        var fixture = TBankFixture()
        fixture.rowsPerPage = 7
        for index in 0..<50 {
            fixture.op("\(String(format: "%02d", index % 27 + 1)).10.2026", "10:\(String(format: "%02d", index % 60))", -Double(index + 1), "Оплата в SHOP\(index)")
        }
        let statement = try unwrap(fixture.statement)
        #expect(statement.rows.count == 50)
        #expect(Set(statement.rows.map(\.details)).count == 50)
        #expect(statement.mismatchedTotals.isEmpty)
    }

    @Test("Кредитка определяется по лицевому счёту 474…")
    func creditDetection() throws {
        var fixture = basic()
        fixture.accountNumber = "47427810100034548343"
        fixture.contract = "0719439523"
        let statement = try unwrap(fixture.statement)
        #expect(statement.isCredit)
        #expect(statement.contractNumber == "0719439523")
    }

    @Test("Итоги не сошлись — выписка помечает, какие")
    func mismatchedTotals() throws {
        var fixture = basic()
        fixture.totalsOverride = (income: 10_000, expense: 1)
        let statement = try unwrap(fixture.statement)
        #expect(statement.mismatchedTotals == ["Расходы"])

        fixture.totalsOverride = (income: 0, expense: 75_850)
        #expect(try unwrap(fixture.statement).mismatchedTotals == ["Пополнения"])
    }

    @Test("Выписка без итогов не считается несошедшейся")
    func noTotals() throws {
        var fixture = basic()
        fixture.includeTotals = false
        let statement = try unwrap(fixture.statement)
        #expect(statement.totalIncome == nil && statement.mismatchedTotals.isEmpty)
    }

    @Test("Операция в валюте: сумма в валюте счёта и сумма в валюте операции")
    func foreignCurrency() throws {
        var fixture = TBankFixture()
        fixture.op("01.11.2026", "12:00", -900, "Оплата в SOME SHOP", foreign: (-10, "$"))
        let row = try unwrap(fixture.statement?.rows.first)
        #expect(row.amount == -900)
        #expect(row.foreignAmount == -10 && row.foreignCurrency == "USD")
    }

    @Test("Рублёвая операция: валюты операции нет")
    func rubleHasNoForeign() throws {
        let row = try unwrap(basic().statement?.rows.first)
        #expect(row.foreignAmount == nil && row.foreignCurrency == nil)
    }

    @Test("Разделители тысяч: обычный, неразрывный и узкий пробелы")
    func thousandsSeparators() throws {
        var fixture = TBankFixture()
        fixture.op("01.11.2026", "12:00", -1_234_567.89, "Оплата в BIG")
        let normal = try unwrap(fixture.statement).rows[0].amount

        var pages = fixture.pages
        pages = pages.map { $0.replacingOccurrences(of: "1 234 567.89", with: "1\u{00A0}234\u{00A0}567.89") }
        let nbsp = try unwrap(TBankStatementParser.parse(pageTexts: pages)).rows[0].amount

        pages = fixture.pages.map { $0.replacingOccurrences(of: "1 234 567.89", with: "1\u{202F}234\u{202F}567.89") }
        let narrow = try unwrap(TBankStatementParser.parse(pageTexts: pages)).rows[0].amount

        #expect(normal == -1_234_567.89 && nbsp == normal && narrow == normal)
    }

    @Test("Не справка Т-Банка — nil; выписка Kaspi не принимается за Т-Банк")
    func notTBank() {
        #expect(TBankStatementParser.parse(pageTexts: ["просто текст"]) == nil)
        #expect(TBankStatementParser.parse(pageTexts: []) == nil)
        #expect(!TBankStatementParser.isTBank(firstPage: "ВЫПИСКА по Kaspi Gold за период с 01.03.26 по 19.03.26"))
        #expect(TBankStatementParser.isTBank(firstPage: "АКЦИОНЕРНОЕ ОБЩЕСТВО «ТБАНК»\nСправка о движении средств"))
    }

    @Test("Строка, похожая на операцию, но без суммы, считается нераспознанной")
    func unrecognizedRow() throws {
        var pages = basic().pages
        pages[0] = pages[0].replacingOccurrences(of: "Номер\nкарты\n", with: "Номер\nкарты\n01.01.2026\n10:00\n01.01.2026\n10:01\nне сумма\n")
        let statement = try unwrap(TBankStatementParser.parse(pageTexts: pages))
        #expect(statement.unrecognizedCount == 1)
        #expect(statement.rows.count == 3)
    }

    @Test("Пустая справка: ни одной строки, но разбор не падает")
    func emptyStatement() throws {
        var fixture = TBankFixture()
        fixture.includeTotals = false
        let statement = try unwrap(fixture.statement)
        #expect(statement.rows.isEmpty)
    }
}

// MARK: - Импорт

@MainActor
@Suite("Т-Банк: импорт, классификация, дубли, баланс", .serialized)
struct TBankImporterTests {
    private func makeFixture() -> TBankFixture {
        var fixture = TBankFixture()
        fixture.available = nil
        fixture.op("10.11.2026", "10:00", -500, "Оплата в KRASNOE&BELOE", "MOSCOW RUS")
        fixture.op("10.11.2026", "11:00", -49, "Комиссия за перевод", "денежных средств mBank.")
        fixture.op("11.11.2026", "09:00", -5_000, "Снятие наличных. Банк", "ВТБ, Москва Россия")
        fixture.op("12.11.2026", "09:00", -20_000, "Внутренний перевод на", "договор 0719439523")
        fixture.op("12.11.2026", "10:00", -3_000, "Внешний перевод по", "номеру телефона", "+79533181323")
        fixture.op("13.11.2026", "09:00", 700, "Возврат покупки через", "СБП. Сервисы Яндекса")
        fixture.op("14.11.2026", "09:00", 1_000, "Перевод себе")
        fixture.op("14.11.2026", "10:00", 10_000, "Пополнение. Система", "быстрых платежей")
        fixture.op("15.11.2026", "09:00", 150_000, "Пополнение. ООО \"ВБ ТЕХ\".", "Начисление зарплаты")
        return fixture
    }

    private func transaction(_ env: BankTestEnvironment, _ fragment: String) throws -> Transaction {
        try unwrap(env.transactions.first { $0.details.contains(fragment) }, "нет операции «\(fragment)»")
    }

    @Test("Каждый вид строки становится своей операцией")
    func classification() throws {
        let env = try BankTestEnvironment()
        let (result, account) = try env.importTBank(makeFixture())
        #expect(result.transactions.count == 9)
        #expect(account.name == "Т-Банк" && account.currencyCode == "RUB")

        let purchase = try transaction(env, "KRASNOE")
        #expect(purchase.kind == .expense && purchase.details == "KRASNOE&BELOE MOSCOW RUS" && purchase.fromAccount === account)

        let fee = try transaction(env, "Комиссия")
        #expect(fee.kind == .expense && fee.countsAsExpenseInAnalytics)

        let cash = try transaction(env, "Снятие наличных")
        #expect(cash.kind == .transfer && cash.toAccount?.name == "Cash RUB" && cash.toAmount == 5_000)

        let own = try transaction(env, "Внутренний перевод")
        #expect(own.kind == .transfer && own.toAccount == nil && own.purpose == .ownTransfer)

        let external = try transaction(env, "Внешний перевод")
        #expect(external.kind == .transfer && external.toAccount == nil && external.purpose == nil)

        let refund = try transaction(env, "Возврат")
        #expect(refund.kind == .income && refund.isRefund)

        let ownIn = try transaction(env, "Перевод себе")
        #expect(ownIn.kind == .income && ownIn.isOwnAccountsMove)

        let sbp = try transaction(env, "Система быстрых платежей")
        #expect(sbp.kind == .income && sbp.isOwnAccountsMove)

        let salary = try transaction(env, "зарплаты")
        #expect(salary.kind == .income && salary.purpose == nil && salary.countsAsIncomeInAnalytics)
    }

    @Test("Инвариант: баланс счёта = сумма всех строк выписки со знаком")
    func balanceEqualsSumOfRows() throws {
        let env = try BankTestEnvironment()
        let fixture = makeFixture()
        let (_, account) = try env.importTBank(fixture)
        let expected = fixture.rows.reduce(0) { $0 + $1.amount }
        #expect(abs(env.balance(account) - expected) < 0.005)
    }

    @Test("Инвариант: деньги не пропадают — своя сторона переводов и снятие наличных сходятся по счетам")
    func cashWithdrawalMovesMoney() throws {
        let env = try BankTestEnvironment()
        let (_, account) = try env.importTBank(makeFixture())
        let cash = try #require(env.accounts.first { $0.name == "Cash RUB" })
        #expect(env.balance(cash) == 5_000)
    }

    @Test("Аналитика: расходы — только покупки и комиссии, доходы — только зарплата")
    func analyticsInvariant() throws {
        let env = try BankTestEnvironment()
        try env.importTBank(makeFixture())

        let snapshot = AnalyticsSnapshotBuilder.build(
            transactions: env.transactions,
            scale: .month,
            anchorDate: moscowDate("15.11.2026"),
            settings: nil,
            trackedRates: []
        )
        // 500 + 49 − возврат 700 (возврат без привязки к покупке уменьшает расходы)
        #expect(abs(snapshot.totalExpensesRub - (500 + 49 - 700)) < 0.01)
        #expect(abs(snapshot.totalIncomeRub - 150_000) < 0.01)
    }

    @Test("Повторный импорт той же справки не создаёт дублей")
    func reimportIsRejected() throws {
        let env = try BankTestEnvironment()
        try env.importTBank(makeFixture())
        let count = env.transactions.count

        #expect(throws: PDFImporterError.self) {
            try env.importTBank(makeFixture())
        }
        #expect(env.transactions.count == count)
    }

    @Test("Пересекающаяся справка импортирует только новое")
    func overlappingStatement() throws {
        let env = try BankTestEnvironment()
        let first = makeFixture()
        try env.importTBank(first)
        let before = env.transactions.count

        var second = first
        second.op("20.11.2026", "09:00", -111, "Оплата в NEW SHOP")
        let (result, _) = try env.importTBank(second)

        #expect(result.transactions.count == 1)
        #expect(result.skippedDuplicatesCount == first.rows.count)
        #expect(env.transactions.count == before + 1)
    }

    @Test("Одинаковые операции в одну минуту — разные; повтор не плодит, а добавленная третья импортируется")
    func identicalRowsAreDistinct() throws {
        let env = try BankTestEnvironment()
        var first = TBankFixture()
        first.available = nil
        first.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        first.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        try env.importTBank(first)
        #expect(env.transactions.count == 2)

        #expect(throws: PDFImporterError.self) { try env.importTBank(first) }
        #expect(env.transactions.count == 2)

        var third = first
        third.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        let (result, _) = try env.importTBank(third)
        #expect(result.transactions.count == 1)
        #expect(env.transactions.count == 3)
    }

    @Test("Один и тот же набор операций по разным договорам не склеивается")
    func differentContractsDoNotCollide() throws {
        let env = try BankTestEnvironment()
        var debit = TBankFixture()
        debit.available = nil
        debit.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        try env.importTBank(debit)

        var credit = debit
        credit.contract = "0719439523"
        credit.accountNumber = "47427810100034548343"
        let (_, creditAccount) = try env.importTBank(credit)

        #expect(env.transactions.count == 2)
        #expect(creditAccount.name == "Т-Банк Кредитка")
        #expect(env.accounts.filter { $0.note?.contains("договор") == true }.count == 2)
    }

    @Test("Счёт создаётся один раз и находится по номеру договора")
    func accountReuse() throws {
        let env = try BankTestEnvironment()
        let (first, account) = try env.importTBank(makeFixture())
        #expect(first.result_accountNames.contains("Т-Банк"))

        var next = TBankFixture()
        next.available = nil
        next.op("20.11.2026", "09:00", -111, "Оплата в NEW SHOP")
        let (second, sameAccount) = try env.importTBank(next)

        #expect(second.accountsToCreate.isEmpty)
        #expect(sameAccount === account)
    }

    @Test("Если пользователь переименовал счёт, импорт всё равно находит его по договору")
    func renamedAccountIsFound() throws {
        let env = try BankTestEnvironment()
        let renamed = env.makeAccount("Моя дебетовая", "RUB", note: "Т-Банк · договор 5297157462")
        var fixture = TBankFixture()
        fixture.available = nil
        fixture.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        let (result, account) = try env.importTBank(fixture)
        #expect(account === renamed)
        #expect(result.accountsToCreate.isEmpty)
    }

    @Test("Справка без операций: ошибка «не найдено», а не пустой импорт")
    func emptyStatementThrows() throws {
        let env = try BankTestEnvironment()
        var fixture = TBankFixture()
        fixture.includeTotals = false
        #expect(throws: PDFImporterError.self) { try env.importTBank(fixture) }
        #expect(env.transactions.isEmpty)
    }

    @Test("Несошедшиеся итоги попадают в результат импорта")
    func mismatchIsReported() throws {
        let env = try BankTestEnvironment()
        var broken = makeFixture()
        broken.totalsOverride = (income: 1, expense: 1)
        let (result, _) = try env.importTBank(broken)
        #expect(Set(result.mismatchedOperationTypes) == ["Пополнения", "Расходы"])
    }

    @Test("Операции Т-Банка — в рублях, с рублёвой суммой и отпечатком импорта")
    func storedFields() throws {
        let env = try BankTestEnvironment()
        let (result, _) = try env.importTBank(makeFixture())
        for transaction in result.transactions {
            #expect(transaction.currencyCode == "RUB")
            #expect(transaction.rubAmount == transaction.amount)
            #expect(transaction.fingerprint?.hasPrefix("tbank:") == true)
            #expect(transaction.importedAt == result.importedAt)
            #expect(transaction.amount > 0)
        }
        #expect(Set(result.transactions.compactMap(\.fingerprint)).count == result.transactions.count)
    }

    // MARK: Баланс

    @Test("Дебет: баланс выравнивается по «доступному остатку», повторно ничего не меняет")
    func debitAlignment() throws {
        let env = try BankTestEnvironment()
        var fixture = makeFixture()
        fixture.available = 1890.50
        fixture.availableDate = "20.11.2026"
        let (_, account) = try env.importTBank(fixture)
        let statement = try unwrap(fixture.statement)

        let applied = try TBankImporter.alignBalance(statement: statement, account: account, context: env.context)
        #expect(applied != nil)
        #expect(abs(env.balance(account) - 1890.50) < 0.005)

        // Повторно — править нечего, операция выравнивания не размножается.
        #expect(try TBankImporter.alignBalance(statement: statement, account: account, context: env.context) == nil)
        #expect(env.transactions.filter { $0.details == TBankImporter.balanceAdjustmentDetails }.count == 1)
    }

    @Test("Выравнивание ставится раньше самой ранней операции и не влияет на аналитику")
    func adjustmentIsNeutralAndEarly() throws {
        let env = try BankTestEnvironment()
        var fixture = makeFixture()
        fixture.available = 99_999
        fixture.availableDate = "20.11.2026"
        let (_, account) = try env.importTBank(fixture)
        try TBankImporter.alignBalance(statement: try unwrap(fixture.statement), account: account, context: env.context)

        let adjustment = try transaction(env, TBankImporter.balanceAdjustmentDetails)
        let earliest = env.transactions.filter { $0 !== adjustment }.map(\.date).min()!
        #expect(adjustment.date < earliest)
        #expect(adjustment.kind == .transfer && !adjustment.countsAsExpenseInAnalytics && !adjustment.countsAsIncomeInAnalytics)
    }

    @Test("Кредитку выравнивание по выписке не трогает: там «остаток» — свободный лимит")
    func creditIsNotAligned() throws {
        let env = try BankTestEnvironment()
        var fixture = makeFixture()
        fixture.accountNumber = "47427810100034548343"
        fixture.contract = "0719439523"
        fixture.available = 72_543.54
        fixture.availableDate = "20.11.2026"
        let (_, account) = try env.importTBank(fixture)
        #expect(try TBankImporter.alignBalance(statement: try unwrap(fixture.statement), account: account, context: env.context) == nil)
        #expect(!env.transactions.contains { $0.details == TBankImporter.balanceAdjustmentDetails })
    }

    @Test("Остаток указан на дату раньше последних операций — сверять не с чем, баланс не трогаем")
    func alignmentSkippedWhenOperationsAreNewer() throws {
        let env = try BankTestEnvironment()
        var fixture = makeFixture()
        fixture.available = 5
        fixture.availableDate = "01.11.2026"
        let (_, account) = try env.importTBank(fixture)
        #expect(try TBankImporter.alignBalance(statement: try unwrap(fixture.statement), account: account, context: env.context) == nil)
    }

    @Test("setBalance: долг кредитки ставится вручную, повторно поправляет ту же операцию")
    func setBalanceForCreditDebt() throws {
        let env = try BankTestEnvironment()
        var fixture = makeFixture()
        fixture.accountNumber = "47427810100034548343"
        fixture.contract = "0719439523"
        fixture.available = nil
        let (_, account) = try env.importTBank(fixture)

        try TBankImporter.setBalance(account: account, to: -87_456.46, context: env.context)
        #expect(abs(env.balance(account) + 87_456.46) < 0.005)

        try TBankImporter.setBalance(account: account, to: -50_000, context: env.context)
        #expect(abs(env.balance(account) + 50_000) < 0.005)
        #expect(env.transactions.filter { $0.details == TBankImporter.balanceAdjustmentDetails }.count == 1)

        // Совпало с текущим — нечего править.
        #expect(try TBankImporter.setBalance(account: account, to: -50_000, context: env.context) == nil)
    }

    @Test("setBalance в ноль убирает операцию выравнивания совсем")
    func setBalanceBackToNaturalRemovesAdjustment() throws {
        let env = try BankTestEnvironment()
        var fixture = TBankFixture()
        fixture.available = nil
        fixture.op("10.11.2026", "10:00", -100, "Оплата в KIOSK")
        let (_, account) = try env.importTBank(fixture)

        try TBankImporter.setBalance(account: account, to: 500, context: env.context)
        #expect(env.transactions.contains { $0.details == TBankImporter.balanceAdjustmentDetails })

        try TBankImporter.setBalance(account: account, to: -100, context: env.context)
        #expect(!env.transactions.contains { $0.details == TBankImporter.balanceAdjustmentDetails })
        #expect(abs(env.balance(account) + 100) < 0.005)
    }

    @Test("Следующий импорт двигает долг сам, выровненная точка отсчёта остаётся")
    func debtMovesWithNewImports() throws {
        let env = try BankTestEnvironment()
        var first = TBankFixture()
        first.accountNumber = "47427810100034548343"
        first.contract = "0719439523"
        first.available = nil
        first.op("10.11.2026", "10:00", -1_000, "Оплата в KIOSK")
        let (_, account) = try env.importTBank(first)
        try TBankImporter.setBalance(account: account, to: -10_000, context: env.context)

        var second = first
        second.op("12.11.2026", "10:00", -300, "Оплата в SHOP")
        try env.importTBank(second)
        #expect(abs(env.balance(account) + 10_300) < 0.005)
    }
}

private extension PDFImportResult {
    var result_accountNames: [String] { accountsToCreate.map(\.name) }
}
