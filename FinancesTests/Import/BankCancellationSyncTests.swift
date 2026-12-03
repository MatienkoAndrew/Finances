import Foundation
import SwiftData
import Testing
@testable import Finances

@MainActor
@Suite("Отмена снятия и комиссии банком гасит свою операцию")
struct BankCancellationSyncTests {
    private let env: BankTestEnvironment
    private let kaspi: Account
    private let cashVND: Account

    init() throws {
        env = try BankTestEnvironment()
        kaspi = env.makeAccount("Kaspi", "KZT")
        cashVND = env.makeAccount("Cash VND", "VND", type: .cash)
    }

    // MARK: - Построение операций

    @discardableResult
    private func withdrawal(_ kzt: Double, _ vnd: Double, on day: String = "29.11.2026") -> Transaction {
        env.add(.transfer, kzt, "KZT", "Банкомат CHO DEM AN THUONG, DUONG", on: day, from: kaspi, to: cashVND, toAmount: vnd)
    }

    @discardableResult
    private func withdrawalCancel(_ kzt: Double, on day: String = "29.11.2026", currency: String = "KZT") -> Transaction {
        env.add(.income, kzt, currency, "Отмена снятия Банкомат CHO DEM AN THUONG, DUONG", on: day, to: kaspi, rub: kzt * 0.2)
    }

    @discardableResult
    private func fee(_ kzt: Double, on day: String = "29.11.2026") -> Transaction {
        env.add(.expense, kzt, "KZT", "Комиссия за снятие наличных сверх лимита", on: day, from: kaspi, category: "Комиссия", rub: kzt * 0.2)
    }

    @discardableResult
    private func feeCancel(_ kzt: Double, on day: String = "29.11.2026") -> Transaction {
        env.add(.income, kzt, "KZT", "Отмена комиссии за снятие наличных сверх лимита", on: day, to: kaspi, rub: kzt * 0.2)
    }

    private func analytics() -> AnalyticsSnapshot {
        AnalyticsSnapshotBuilder.build(
            transactions: env.transactions,
            scale: .month,
            anchorDate: moscowDate("15.11.2026"),
            settings: nil,
            trackedRates: []
        )
    }

    // MARK: - Снятие и его отмена

    @Test("Снятие и отмена гасятся: наличный счёт ничего не получает, Kaspi остаётся при своём")
    func withdrawalIsCancelled() throws {
        let original = withdrawal(54_745.34, 3_055_000)
        let cancel = withdrawalCancel(54_745.34)
        let kaspiBefore = env.balance(kaspi)
        #expect(env.balance(cashVND) == 3_055_000)

        #expect(BankCancellationSync.apply(to: env.transactions) == 1)

        #expect(env.balance(cashVND) == 0)
        // Инвариант: деньги на карте не изменились — ушли и вернулись.
        #expect(abs(env.balance(kaspi) - kaspiBefore) < 0.005)
        #expect(original.toAccount == nil && original.purpose == .ownTransfer)
        #expect(cancel.purpose == .ownTransfer && !cancel.countsAsIncomeInAnalytics)
    }

    @Test("После сведения аналитика не видит ни расхода, ни дохода")
    func withdrawalHasNoAnalyticsFootprint() {
        withdrawal(54_745.34, 3_055_000)
        withdrawalCancel(54_745.34)

        // До сведения отмена выглядит доходом.
        #expect(analytics().totalIncomeRub > 0)
        BankCancellationSync.apply(to: env.transactions)

        let snapshot = analytics()
        #expect(snapshot.totalIncomeRub == 0 && snapshot.totalExpensesRub == 0)
    }

    @Test("Повторный запуск ничего не меняет (идемпотентность)")
    func idempotent() {
        withdrawal(36_827.59, 2_055_000)
        withdrawalCancel(36_827.59)
        fee(349.86)
        feeCancel(349.86)

        #expect(BankCancellationSync.apply(to: env.transactions) == 2)
        let state = snapshot()
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
        #expect(snapshot() == state)
    }

    @Test("Сумма не совпала — ничего не гасится")
    func differentAmount() {
        withdrawal(54_745.34, 3_055_000)
        let cancel = withdrawalCancel(54_745.35)
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
        #expect(cancel.purpose == nil && env.balance(cashVND) == 3_055_000)
    }

    @Test("Разница в доли копейки (ошибка округления) всё равно совпадение")
    func floatingPointTolerance() {
        withdrawal(0.1 + 0.2, 1_000)
        withdrawalCancel(0.3)
        #expect(BankCancellationSync.apply(to: env.transactions) == 1)
    }

    @Test("Оригинал позже отмены — не пара")
    func originalAfterCancellation() {
        withdrawalCancel(1_000, on: "10.11.2026")
        withdrawal(1_000, 50_000, on: "20.11.2026")
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
    }

    @Test("Оригинал за месяц до отмены ещё пара, а за 32 дня — уже нет")
    func windowBoundary() {
        withdrawal(1_000, 50_000, on: "01.10.2026")
        withdrawalCancel(1_000, on: "01.11.2026") // 31 день
        #expect(BankCancellationSync.apply(to: env.transactions) == 1)

        let second = try! BankTestEnvironment()
        let kaspi2 = second.makeAccount("Kaspi", "KZT")
        let cash2 = second.makeAccount("Cash VND", "VND", type: .cash)
        second.add(.transfer, 1_000, "KZT", "Банкомат X", on: "29.09.2026", from: kaspi2, to: cash2, toAmount: 50_000)
        second.add(.income, 1_000, "KZT", "Отмена снятия Банкомат X", on: "01.11.2026", to: kaspi2) // 33 дня
        #expect(BankCancellationSync.apply(to: second.transactions) == 0)
    }

    @Test("Другая валюта операции — не пара")
    func differentCurrency() {
        withdrawal(1_000, 50_000)
        withdrawalCancel(1_000, currency: "USD")
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
    }

    @Test("Два одинаковых снятия и одна отмена: гасится ближайшее раньше, второе остаётся")
    func twoWithdrawalsOneCancel() {
        let early = withdrawal(1_000, 50_000, on: "27.11.2026")
        let late = withdrawal(1_000, 50_000, on: "29.11.2026")
        withdrawalCancel(1_000, on: "29.11.2026")

        #expect(BankCancellationSync.apply(to: env.transactions) == 1)
        #expect(late.toAccount == nil)
        #expect(early.toAccount === cashVND)
        #expect(env.balance(cashVND) == 50_000)
    }

    @Test("Две отмены на две одинаковые суммы гасят обе операции по одной")
    func twoCancelsTwoWithdrawals() {
        withdrawal(1_000, 50_000, on: "28.11.2026")
        withdrawal(1_000, 50_000, on: "29.11.2026")
        withdrawalCancel(1_000, on: "29.11.2026")
        withdrawalCancel(1_000, on: "29.11.2026")

        #expect(BankCancellationSync.apply(to: env.transactions) == 2)
        #expect(env.balance(cashVND) == 0)
        #expect(env.transactions.filter { $0.kind == .transfer && $0.toAccount != nil }.isEmpty)
    }

    @Test("Отмена без исходного снятия остаётся обычным поступлением")
    func orphanCancellation() {
        let cancel = withdrawalCancel(1_000)
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
        #expect(cancel.purpose == nil && cancel.kind == .income)
    }

    @Test("Операция, где пользователь уже выставил назначение, не перезаписывается")
    func existingPurposeRespected() {
        withdrawal(1_000, 50_000)
        let cancel = withdrawalCancel(1_000)
        cancel.purpose = .refund
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
        #expect(cancel.purpose == .refund)
    }

    @Test("Снятие, которое пользователь перевёл не на наличные, не гасится")
    func withdrawalToNonCashAccountIsLeftAlone() {
        let savings = env.makeAccount("Накопления", "KZT", type: .savings)
        env.add(.transfer, 1_000, "KZT", "Перевод себе", on: "29.11.2026", from: kaspi, to: savings)
        withdrawalCancel(1_000)
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
    }

    // MARK: - Комиссия и её отмена

    @Test("Отмена комиссии — возврат комиссии: расход уходит в ноль")
    func feeIsRefunded() throws {
        let original = fee(349.86)
        let cancel = feeCancel(349.86)

        let before = analytics().totalExpensesRub
        #expect(before > 0)
        #expect(BankCancellationSync.apply(to: env.transactions) == 1)

        #expect(cancel.isRefund && cancel.refundOfLinkKey == original.linkKey && original.linkKey != nil)
        #expect(cancel.categoryName == "Комиссия")
        #expect(abs(analytics().totalExpensesRub) < 0.01)
        #expect(analytics().totalIncomeRub == 0)
    }

    @Test("Регресс: «Отмена комиссии за снятие» — это комиссия, даже если рядом есть снятие на ту же сумму")
    func feeCancelDoesNotTouchWithdrawal() {
        let withdrawalOp = withdrawal(500, 25_000)
        let feeOp = fee(500)
        let cancel = feeCancel(500)

        #expect(BankCancellationSync.apply(to: env.transactions) == 1)
        #expect(cancel.isRefund && cancel.refundOfLinkKey == feeOp.linkKey)
        #expect(withdrawalOp.toAccount === cashVND && withdrawalOp.purpose == nil)
        #expect(env.balance(cashVND) == 25_000)
    }

    @Test("Две одинаковые комиссии и одна отмена: к одной комиссии привязывается один возврат")
    func twoFeesOneCancel() {
        let first = fee(100, on: "28.11.2026")
        let second = fee(100, on: "29.11.2026")
        feeCancel(100)

        #expect(BankCancellationSync.apply(to: env.transactions) == 1)
        let linked = [first, second].filter { $0.linkKey != nil }
        #expect(linked.count == 1 && linked.first === second)
    }

    @Test("Две отмены не привязываются к одной и той же комиссии")
    func cancelsDoNotShareOneFee() {
        let first = fee(100, on: "28.11.2026")
        let second = fee(100, on: "29.11.2026")
        let cancelA = feeCancel(100)
        let cancelB = feeCancel(100)

        #expect(BankCancellationSync.apply(to: env.transactions) == 2)
        #expect(Set([cancelA.refundOfLinkKey, cancelB.refundOfLinkKey]).count == 2)
        #expect(first.linkKey != second.linkKey)
    }

    @Test("Комиссия не из слов «комисс» — не пара")
    func nonFeeExpense() {
        env.add(.expense, 100, "KZT", "Магазин", on: "29.11.2026", from: kaspi)
        feeCancel(100)
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
    }

    @Test("Пустой список и список без отмен — ноль, без падений")
    func emptyInputs() {
        #expect(BankCancellationSync.apply(to: []) == 0)
        withdrawal(1_000, 50_000)
        #expect(BankCancellationSync.apply(to: env.transactions) == 0)
    }

    @Test("run(context:) сохраняет сведённое в базу")
    func runPersists() throws {
        withdrawal(1_000, 50_000)
        withdrawalCancel(1_000)
        try env.context.save()

        BankCancellationSync.run(context: env.context)
        #expect(env.balance(cashVND) == 0)
        #expect(env.transactions.filter { $0.purpose == .ownTransfer }.count == 2)
    }

    // MARK: -

    private func snapshot() -> [String] {
        env.transactions.map {
            [$0.details, $0.kindRaw, String($0.amount), $0.purposeRaw ?? "-", $0.toAccount?.name ?? "-",
             $0.linkKey == nil ? "-" : "k", $0.refundOfLinkKey == nil ? "-" : "r", $0.note ?? "-"].joined(separator: "|")
        }
        .sorted()
    }
}
