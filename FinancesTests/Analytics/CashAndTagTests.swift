import Foundation
import SwiftData
import Testing
@testable import Finances

// MARK: - Сверка остатка наличных

@MainActor
@Suite("Сверка остатка наличных")
struct CashReconciliationTests {
    private let env: BankTestEnvironment
    private let usd: Account
    private let kaspi: Account

    init() throws {
        env = try BankTestEnvironment()
        usd = env.makeAccount("Cash USD", "USD", type: .cash)
        kaspi = env.makeAccount("Kaspi", "KZT")
        // На счёте по записям 800 долларов.
        env.add(.transfer, 400_000, "KZT", "Банкомат", on: "01.11.2026", from: kaspi, to: usd, toAmount: 800)
    }

    private func analytics(rubPerUSD: Double = 90) -> AnalyticsSnapshot {
        AnalyticsSnapshotBuilder.build(
            transactions: env.transactions,
            scale: .month,
            anchorDate: moscowDate("15.12.2026"),
            settings: nil,
            trackedRates: [TrackedExchangeRate(code: "USD", displayName: "Доллар", flag: "🇺🇸", rubPerUnit: rubPerUSD)]
        )
    }

    @Test("Денег меньше, чем в записях: расход «Неучтённые траты» в категории «Неучтённое», баланс = факту")
    func shortfallBecomesExpense() throws {
        let appBalance = env.balance(usd)
        #expect(appBalance == 800)

        let transaction = try #require(try CashReconciliation.apply(
            account: usd, appBalance: appBalance, actualBalance: 100,
            date: moscowDate("03.12.2026"), context: env.context
        ))

        #expect(transaction.kind == .expense && transaction.amount == 700 && transaction.currencyCode == "USD")
        #expect(transaction.categoryName == "Неучтённое" && transaction.details == "Неучтённые траты")
        #expect(transaction.isCategoryManuallySet == true)
        #expect(transaction.date == moscowDate("03.12.2026"))
        #expect(env.balance(usd) == 100)
        #expect(transaction.fromAccount === usd)
    }

    @Test("Неучтённый расход виден в аналитике как расход в своей категории")
    func shortfallCountsInAnalytics() throws {
        try CashReconciliation.apply(account: usd, appBalance: 800, actualBalance: 100, date: moscowDate("03.12.2026"), context: env.context)

        let snapshot = analytics()
        #expect(abs(snapshot.totalExpensesRub - 700 * 90) < 0.01)
        #expect(snapshot.categoryTotals.contains { $0.category == "Неучтённое" })
    }

    @Test("Денег больше, чем в записях: поступление на счёт без влияния на расходы и доходы")
    func surplusIsNeutralTransfer() throws {
        let transaction = try #require(try CashReconciliation.apply(
            account: usd, appBalance: 800, actualBalance: 1_000,
            date: moscowDate("03.12.2026"), context: env.context
        ))

        #expect(transaction.kind == .transfer && transaction.amount == 200 && transaction.toAccount === usd)
        #expect(env.balance(usd) == 1_000)
        let snapshot = analytics()
        #expect(snapshot.totalExpensesRub == 0 && snapshot.totalIncomeRub == 0)
    }

    @Test("Совпало — ничего не создаётся")
    func noDifference() throws {
        let result = try CashReconciliation.apply(account: usd, appBalance: 800, actualBalance: 800, date: .now, context: env.context)
        #expect(result == nil)
        #expect(env.transactions.count == 1)
    }

    @Test("Разница меньше полкопейки и ошибки округления — не разница")
    func roundingNoise() throws {
        #expect(CashReconciliation.difference(appBalance: 0.1 + 0.2, actualBalance: 0.3) == 0)
        #expect(CashReconciliation.difference(appBalance: 100.004, actualBalance: 100) == 0)
        #expect(CashReconciliation.difference(appBalance: 100.01, actualBalance: 100) == 0.01)
        let result = try CashReconciliation.apply(account: usd, appBalance: 100.004, actualBalance: 100, date: .now, context: env.context)
        #expect(result == nil)
    }

    @Test("Категория «Неучтённое» заводится один раз, сколько бы ни было сверок")
    func categoryCreatedOnce() throws {
        try CashReconciliation.apply(account: usd, appBalance: 800, actualBalance: 500, date: .now, context: env.context)
        try CashReconciliation.apply(account: usd, appBalance: 500, actualBalance: 100, date: .now, context: env.context)

        #expect(env.categories.filter { $0.name == "Неучтённое" }.count == 1)
        #expect(env.balance(usd) == 100)
    }

    @Test("Уже есть пользовательская категория с таким именем (другой регистр) — второй не заводим")
    func existingCategoryIsReused() throws {
        env.context.insert(ExpenseCategoryItem(name: "неучтённое"))
        try env.context.save()
        try CashReconciliation.apply(account: usd, appBalance: 800, actualBalance: 100, date: .now, context: env.context)
        #expect(env.categories.count == 1)
    }

    @Test("Фактический остаток ноль: списывается весь баланс")
    func zeroActual() throws {
        try CashReconciliation.apply(account: usd, appBalance: 800, actualBalance: 0, date: .now, context: env.context)
        #expect(env.balance(usd) == 0)
    }

    @Test("Отрицательный баланс по записям (потратил больше, чем внёс) — сверка поднимает до факта")
    func negativeAppBalance() throws {
        let empty = env.makeAccount("Cash VND", "VND", type: .cash)
        env.add(.expense, 1_515_000, "VND", "Расходы", on: "01.12.2026", from: empty)
        #expect(env.balance(empty) == -1_515_000)

        try CashReconciliation.apply(account: empty, appBalance: -1_515_000, actualBalance: 1_000_000, date: .now, context: env.context)
        #expect(env.balance(empty) == 1_000_000)
        // Поступление — перевод, а не доход.
        #expect(analytics().totalIncomeRub == 0)
    }
}

// MARK: - Фильтр категорий метки

@MainActor
@Suite("Фильтр категорий метки")
struct TagCategoryFilterTests {
    private let env: BankTestEnvironment
    private let account: Account

    init() throws {
        env = try BankTestEnvironment()
        account = env.makeAccount("Kaspi", "KZT")
    }

    @discardableResult
    private func spend(_ rub: Double, _ category: String, _ sub: String?, on day: String, tag: String? = "Вьетнам", currency: String = "RUB") -> Transaction {
        let transaction = env.add(.expense, rub, currency, "\(category)/\(sub ?? "-")", on: day, from: account, category: category, subcategory: sub, rub: rub)
        if let tag { transaction.addTag(tag) }
        return transaction
    }

    @Test("Ключи: категория целиком и подкатегория, имя для плашки «Без: …»")
    func keys() {
        #expect(TagCategoryFilter.key("Транспорт") == "Транспорт")
        #expect(TagCategoryFilter.key("Транспорт", "Самолёт") == "Транспорт\u{1F}Самолёт")
        #expect(TagCategoryFilter.displayName(of: "Транспорт") == "Транспорт")
        #expect(TagCategoryFilter.displayName(of: "Транспорт\u{1F}Самолёт") == "Самолёт")
    }

    @Test("Исключённая категория уходит целиком, со всеми подкатегориями")
    func categoryExcludedWholly() {
        let plane = spend(30_000, "Транспорт", "Самолёт", on: "05.01.2026")
        let taxi = spend(500, "Транспорт", "Такси", on: "06.01.2026")
        let food = spend(700, "Еда", "Кафе", on: "06.01.2026")

        let excluded: Set<String> = [TagCategoryFilter.key("Транспорт")]
        #expect(TagCategoryFilter.isExcluded(plane, in: excluded))
        #expect(TagCategoryFilter.isExcluded(taxi, in: excluded))
        #expect(!TagCategoryFilter.isExcluded(food, in: excluded))
    }

    @Test("Исключённая подкатегория не трогает соседние")
    func subcategoryExcluded() {
        let plane = spend(30_000, "Транспорт", "Самолёт", on: "05.01.2026")
        let taxi = spend(500, "Транспорт", "Такси", on: "06.01.2026")

        let excluded: Set<String> = [TagCategoryFilter.key("Транспорт", "Самолёт")]
        #expect(TagCategoryFilter.isExcluded(plane, in: excluded))
        #expect(!TagCategoryFilter.isExcluded(taxi, in: excluded))
    }

    @Test("Подкатегория с тем же именем в другой категории не исключается")
    func sameSubcategoryNameElsewhere() {
        let other = spend(100, "Еда", "Самолёт", on: "06.01.2026")
        #expect(!TagCategoryFilter.isExcluded(other, in: [TagCategoryFilter.key("Транспорт", "Самолёт")]))
    }

    @Test("Пустой набор — всё как было, тот же список")
    func emptyFilterKeepsEverything() {
        let list = [spend(1, "Еда", nil, on: "06.01.2026"), spend(2, "Еда", nil, on: "07.01.2026")]
        #expect(TagCategoryFilter.apply([], to: list).count == 2)
    }

    @Test("Операция без категории — «Без категории»: её тоже можно исключить")
    func uncategorized() {
        let transaction = env.add(.expense, 10, "RUB", "?", on: "06.01.2026", from: account, rub: 10)
        #expect(TagCategoryFilter.isExcluded(transaction, in: [CategoryTotalsAccumulator.uncategorized]))
        #expect(!TagCategoryFilter.isExcluded(transaction, in: ["Еда"]))
    }

    @Test("Инвариант: исключённое + оставшееся = всё, суммы по метке сходятся")
    func partitionInvariant() {
        let tag = TransactionTag(name: "Вьетнам", startDate: moscowDate("05.01.2026", "12:00"), endDate: moscowDate("12.01.2026", "12:00"))
        spend(30_000, "Транспорт", "Самолёт", on: "05.01.2026")
        spend(500, "Транспорт", "Такси", on: "06.01.2026")
        spend(700, "Еда", "Кафе", on: "07.01.2026")
        spend(900, "Еда", "Рестораны", on: "08.01.2026")

        let all = env.transactions
        let excluded: Set<String> = [TagCategoryFilter.key("Транспорт", "Самолёт")]
        let kept = TagCategoryFilter.apply(excluded, to: all)
        let removed = all.filter { TagCategoryFilter.isExcluded($0, in: excluded) }
        #expect(kept.count + removed.count == all.count)

        let full = TagAnalyticsBuilder.buildSnapshot(tag: tag, transactions: all, settings: nil, trackedRates: [])
        let filtered = TagAnalyticsBuilder.buildSnapshot(tag: tag, transactions: kept, settings: nil, trackedRates: [])
        #expect(abs(full.totalExpensesRub - 32_100) < 0.01)
        #expect(abs(filtered.totalExpensesRub - 2_100) < 0.01)
        #expect(abs((full.totalExpensesRub - filtered.totalExpensesRub) - 30_000) < 0.01)
        #expect(!filtered.categoryTotals.flatMap(\.subcategories).contains { $0.name == "Самолёт" })
    }

    @Test("Исключили всё: пустая метка не падает и показывает нули")
    func everythingExcluded() throws {
        let tag = TransactionTag(name: "Вьетнам", startDate: moscowDate("05.01.2026", "12:00"), endDate: moscowDate("12.01.2026", "12:00"))
        spend(500, "Транспорт", "Такси", on: "06.01.2026")
        spend(700, "Еда", "Кафе", on: "07.01.2026")

        let kept = TagCategoryFilter.apply(["Транспорт", "Еда"], to: env.transactions)
        #expect(kept.isEmpty)

        let snapshot = TagAnalyticsBuilder.buildSnapshot(tag: tag, transactions: kept, settings: nil, trackedRates: [])
        #expect(snapshot.totalExpensesRub == 0 && snapshot.expenseCount == 0)
        #expect(snapshot.averageExpensePerBin == 0)
        #expect(TripStats.make(tag: tag, transactions: kept, settings: nil, trackedRates: [], folded: ExchangeRateDifferenceMatcher.fold(kept)) == nil
                || TripStats.make(tag: tag, transactions: kept, settings: nil, trackedRates: [], folded: ExchangeRateDifferenceMatcher.fold(kept))?.totalRub == 0)
    }
}

// MARK: - Среднее по датам пребывания

@MainActor
@Suite("Среднее в день: все траты метки ÷ дни на месте")
struct TripAverageTests {
    private let env: BankTestEnvironment
    private let account: Account

    init() throws {
        env = try BankTestEnvironment()
        account = env.makeAccount("Kaspi", "KZT")
    }

    @discardableResult
    private func spend(_ rub: Double, on day: String, category: String = "Еда", tag: String = "Поездка") -> Transaction {
        let transaction = env.add(.expense, rub, "RUB", "покупка", on: day, from: account, category: category, rub: rub)
        transaction.addTag(tag)
        return transaction
    }

    private func tripStats(for tag: TransactionTag, transactions: [Transaction]? = nil) -> TripStats? {
        let list = transactions ?? env.transactions
        return TripStats.make(tag: tag, transactions: list, settings: nil, trackedRates: [], folded: ExchangeRateDifferenceMatcher.fold(list))
    }

    @Test("Билет за месяц до отпуска входит в среднее; делится на дни на месте, а не на весь период")
    func ticketCountsAndDaysAreOnSite() throws {
        let tag = TransactionTag(name: "Поездка", startDate: moscowDate("10.01.2026", "12:00"), endDate: moscowDate("11.01.2026", "12:00"))
        spend(30_000, on: "10.12.2025", category: "Транспорт")  // билет за месяц
        spend(1_000, on: "10.01.2026")
        spend(3_000, on: "11.01.2026")

        let stats = try #require(tripStats(for: tag))
        #expect(stats.stayDays == 2)
        #expect(abs(stats.onSiteRub - 4_000) < 0.01 && abs(stats.beforeRub - 30_000) < 0.01)
        #expect(abs(stats.totalRub - 34_000) < 0.01)
        // 34 000 ÷ 2 дня на месте. Если бы делили на весь период с билетом (~33 дня), вышло бы ~1 000.
        #expect(abs(stats.perDay - 17_000) < 0.01)
        #expect(stats.perDay > 10_000)
    }

    @Test("Отпуск ещё идёт: считаются дни до сегодняшнего, а не весь заявленный период")
    func ongoingTripIsCappedAtToday() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let end = calendar.date(byAdding: .day, value: 13, to: today)!
        let tag = TransactionTag(name: "Поездка", startDate: yesterday, endDate: end)

        let transaction = Transaction(date: yesterday.addingTimeInterval(3600), kindRaw: TransactionKind.expense.rawValue, amount: 2_000, currencyCode: "RUB", details: "x", rubAmount: 2_000, categoryName: "Еда", fromAccount: account)
        transaction.addTag("Поездка")
        env.context.insert(transaction)

        let stats = try #require(tripStats(for: tag))
        #expect(stats.stayDays == 2)
        #expect(abs(stats.perDay - 1_000) < 0.01)
    }

    @Test("Один день отпуска: среднее равно сумме этого дня")
    func singleDay() throws {
        let tag = TransactionTag(name: "Поездка", startDate: moscowDate("10.01.2026", "12:00"), endDate: moscowDate("10.01.2026", "12:00"))
        spend(777, on: "10.01.2026")
        let stats = try #require(tripStats(for: tag))
        #expect(stats.stayDays == 1 && abs(stats.perDay - 777) < 0.01)
    }

    @Test("Метка начинается в будущем и без операций: статистики нет, без падения")
    func futureTag() {
        let future = Calendar.current.date(byAdding: .day, value: 10, to: .now)!
        let tag = TransactionTag(name: "Поездка", startDate: future, endDate: future.addingTimeInterval(86_400))
        #expect(tripStats(for: tag) == nil)
    }

    @Test("Метка без дат: период берётся по датам операций")
    func tagWithoutDates() throws {
        let tag = TransactionTag(name: "Поездка")
        spend(600, on: "10.01.2026")
        spend(600, on: "12.01.2026")
        let stats = try #require(tripStats(for: tag))
        #expect(stats.stayDays == 3)
        #expect(abs(stats.perDay - 400) < 0.01)
    }

    @Test("Поздние списания после окончания входят в среднее — это траты метки")
    func afterTripCounted() throws {
        let tag = TransactionTag(name: "Поездка", startDate: moscowDate("10.01.2026", "12:00"), endDate: moscowDate("11.01.2026", "12:00"))
        spend(2_000, on: "10.01.2026")
        spend(2_000, on: "11.01.2026")
        spend(5_000, on: "20.01.2026")

        let stats = try #require(tripStats(for: tag))
        #expect(abs(stats.afterRub - 5_000) < 0.01)
        #expect(abs(stats.perDay - 4_500) < 0.01)
    }

    @Test("Исключили билет, купленный до поездки, — среднее в день падает")
    func excludingPreTripTicketChangesAverage() throws {
        let tag = TransactionTag(name: "Поездка", startDate: moscowDate("10.01.2026", "12:00"), endDate: moscowDate("11.01.2026", "12:00"))
        spend(30_000, on: "10.12.2025", category: "Транспорт")
        spend(1_000, on: "10.01.2026")

        let withTicket = try #require(tripStats(for: tag))
        #expect(abs(withTicket.perDay - 15_500) < 0.01)

        let kept = TagCategoryFilter.apply(["Транспорт"], to: env.transactions)
        let withoutTicket = try #require(tripStats(for: tag, transactions: kept))
        #expect(abs(withoutTicket.perDay - 500) < 0.01)
    }

    @Test("Фильтр категорий меняет среднее: без перелёта внутри поездки среднее падает")
    func filterChangesAverage() throws {
        let tag = TransactionTag(name: "Поездка", startDate: moscowDate("10.01.2026", "12:00"), endDate: moscowDate("11.01.2026", "12:00"))
        spend(1_000, on: "10.01.2026")
        spend(9_000, on: "11.01.2026", category: "Транспорт")  // перелёт внутри поездки

        let withAll = try #require(tripStats(for: tag))
        #expect(abs(withAll.perDay - 5_000) < 0.01)

        let kept = TagCategoryFilter.apply(["Транспорт"], to: env.transactions)
        let without = try #require(tripStats(for: tag, transactions: kept))
        #expect(abs(without.perDay - 500) < 0.01)
        #expect(abs(withAll.totalRub - without.totalRub - 9_000) < 0.01)
    }
}

// MARK: - Ввод суммы

@Suite("Ввод суммы: разряды и разбор")
struct AmountInputFormatterTests {
    @Test("Разряды разделяются пробелами, как вводят миллионы донгов")
    func grouping() {
        #expect(AmountInputFormatter.format("3000000") == "3 000 000")
        #expect(AmountInputFormatter.format("1055000") == "1 055 000")
        #expect(AmountInputFormatter.format("999") == "999")
        #expect(AmountInputFormatter.format("1000") == "1 000")
    }

    @Test("Дробная часть: запятая, не больше двух знаков, точка заменяется запятой")
    func fraction() {
        #expect(AmountInputFormatter.format("3055000,5") == "3 055 000,5")
        #expect(AmountInputFormatter.format("1.5") == "1,5")
        #expect(AmountInputFormatter.format("1,234") == "1,23")
        #expect(AmountInputFormatter.format("1,") == "1,")
    }

    @Test("Повторное форматирование ничего не меняет (поле не зацикливается)")
    func idempotent() {
        for input in ["3000000", "3 055 000,50", "58 027,56", "0,5", "7", ""] {
            let once = AmountInputFormatter.format(input)
            #expect(AmountInputFormatter.format(once) == once)
        }
    }

    @Test("Мусор отфильтровывается, пустота остаётся пустой")
    func garbage() {
        #expect(AmountInputFormatter.format("") == "")
        #expect(AmountInputFormatter.format("abc") == "")
        #expect(AmountInputFormatter.format("12a3") == "123")
        #expect(AmountInputFormatter.format("1 2 3 4") == "1 234")
    }

    @Test("Очень длинное число не переполняет Int и не падает")
    func overflow() {
        let digits = String(repeating: "9", count: 30)
        #expect(AmountInputFormatter.format(digits) == digits)
    }

    @Test("Разбор: пробелы, запятая, пусто, мусор")
    func parse() {
        #expect(AmountInputFormatter.parse("3 000 000,50") == 3_000_000.5)
        #expect(AmountInputFormatter.parse("  42 ") == 42)
        #expect(AmountInputFormatter.parse("-5,5") == -5.5)
        #expect(AmountInputFormatter.parse("") == nil)
        #expect(AmountInputFormatter.parse("abc") == nil)
        #expect(AmountInputFormatter.parse("1,2,3") == nil)
    }

    @Test("Форматирование и разбор взаимно обратны")
    func roundTrip() {
        for value in [0.0, 5, 1_000, 3_055_000, 1_234_567.89] {
            let text = AmountInputFormatter.format(String(format: "%.2f", value).replacingOccurrences(of: ".", with: ","))
            #expect(AmountInputFormatter.parse(text) == value)
        }
    }
}
