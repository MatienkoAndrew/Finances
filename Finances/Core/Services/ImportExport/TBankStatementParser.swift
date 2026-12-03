//
//  TBankStatementParser.swift
//  Finances
//
//  Выписка Т-Банка («Справка о движении средств»): дебетовый счёт или кредитная карта.
//

import Foundation

nonisolated struct TBankRow {
    /// Момент операции по Москве.
    let date: Date
    /// Сумма в валюте счёта (₽) со знаком: «+» — зачисление, «-» — списание.
    let amount: Double
    /// Сумма в валюте операции со знаком, если операция была не в рублях.
    let foreignAmount: Double?
    let foreignCurrency: String?
    /// Описание целиком, без переносов строк и без номера карты.
    let details: String
    let cardLast4: String?
    /// «дд.мм.гггг чч:мм» — часть ключа для защиты от дублей при повторном импорте.
    let timestampKey: String
}

nonisolated struct TBankStatement {
    let contractNumber: String
    let accountNumber: String?
    let periodStart: Date?
    let periodEnd: Date?
    /// «Сумма доступного остатка» на дату выписки. У кредитной карты это доступный
    /// лимит, а не баланс.
    let availableBalance: Double?
    let availableBalanceDate: Date?
    let rows: [TBankRow]
    /// Итоги в конце выписки: «Пополнения» и «Расходы».
    let totalIncome: Double?
    let totalExpense: Double?
    /// Строки, начинавшиеся как операция, но не разобранные.
    let unrecognizedCount: Int

    /// Кредитная карта: лицевой счёт 474…, у дебетового — 408….
    var isCredit: Bool {
        accountNumber?.hasPrefix("474") == true
    }

    /// Итоги, которые не сошлись с суммой разобранных строк.
    var mismatchedTotals: [String] {
        var result: [String] = []
        let income = rows.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }
        let expense = rows.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount }
        if let totalIncome, abs(totalIncome - income) > 0.005 { result.append("Пополнения") }
        if let totalExpense, abs(totalExpense - expense) > 0.005 { result.append("Расходы") }
        return result
    }
}

nonisolated enum TBankStatementParser {
    static let moscow = TimeZone(identifier: "Europe/Moscow") ?? TimeZone(secondsFromGMT: 3 * 3600)!

    /// Текст первой страницы похож на справку Т-Банка.
    static func isTBank(firstPage: String) -> Bool {
        let text = firstPage.uppercased()
        return text.contains("ТБАНК") && text.contains("СПРАВКА О ДВИЖЕНИИ СРЕДСТВ")
    }

    /// - Parameter pageTexts: текст каждой страницы PDF (`PDFPage.string`).
    static func parse(pageTexts: [String]) -> TBankStatement? {
        guard let header = pageTexts.first, isTBank(firstPage: header) else { return nil }
        guard let contract = capture(#"Номер договора:\s*(\d+)"#, in: header) else { return nil }
        let accountNumber = capture(#"Номер лицевого счета:\s*(\d+)"#, in: header)

        var periodStart: Date?
        var periodEnd: Date?
        if let groups = captures(#"за период с (\d{2}\.\d{2}\.\d{4}) по (\d{2}\.\d{2}\.\d{4})"#, in: header), groups.count == 2 {
            periodStart = date(groups[0], time: "00:00")
            periodEnd = date(groups[1], time: "00:00")
        }

        var balance: Double?
        var balanceDate: Date?
        if let groups = captures(
            #"Сумма доступного остатка на (\d{2}\.\d{2}\.\d{4}):\s*([-+]?[\d\s  ]+\.\d{2})"#,
            in: header
        ), groups.count == 2 {
            balanceDate = date(groups[0], time: "00:00")
            balance = number(groups[1])
        }

        var rows: [TBankRow] = []
        var unrecognized = 0
        var totalIncome: Double?
        var totalExpense: Double?

        for page in pageTexts {
            var lines = page
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            // Итоги стоят в конце последней страницы, до подписи.
            if let totalsIndex = lines.firstIndex(of: "Пополнения:") {
                let amounts = lines[totalsIndex...].compactMap { line -> Double? in
                    guard line.hasSuffix("₽"), !line.contains("-"), !line.contains("+") else { return nil }
                    return number(line.replacingOccurrences(of: "₽", with: "").replacingOccurrences(of: ",", with: "."))
                }
                if amounts.count >= 2 {
                    totalIncome = amounts[0]
                    totalExpense = amounts[1]
                }
            }

            // Подвал страницы (лицензия, БИК, номер страницы) и подпись — не операции.
            if let footer = lines.firstIndex(where: { $0.hasPrefix("АО «ТБанк» универсальная") || $0 == "Пополнения:" }) {
                lines = Array(lines[..<footer])
            }

            parseRows(in: lines, into: &rows, unrecognized: &unrecognized)
        }

        return TBankStatement(
            contractNumber: contract,
            accountNumber: accountNumber,
            periodStart: periodStart,
            periodEnd: periodEnd,
            availableBalance: balance,
            availableBalanceDate: balanceDate,
            rows: rows,
            totalIncome: totalIncome,
            totalExpense: totalExpense,
            unrecognizedCount: unrecognized
        )
    }

    // MARK: - Rows

    private static let dateRegex = try! NSRegularExpression(pattern: #"^\d{2}\.\d{2}\.\d{4}$"#)
    private static let timeRegex = try! NSRegularExpression(pattern: #"^\d{2}:\d{2}$"#)
    /// «-850.00 ₽ -850.00 ₽ Оплата в …»; первая валюта — валюта операции, может быть не рубль.
    private static let amountRegex = try! NSRegularExpression(
        pattern: #"^([-+][\d\s  ]*\d\.\d{2})\s*(\S{1,3})\s+([-+][\d\s  ]*\d\.\d{2})\s*₽\s*(.*)$"#
    )
    private static let cardRegex = try! NSRegularExpression(pattern: #"^\d{4}$"#)

    private static let currencyBySymbol: [String: String] = [
        "$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₸": "KZT", "₫": "VND", "฿": "THB", "₩": "KRW"
    ]

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isRowStart(_ lines: [String], at index: Int) -> Bool {
        index + 3 < lines.count
            && matches(dateRegex, lines[index]) && matches(timeRegex, lines[index + 1])
            && matches(dateRegex, lines[index + 2]) && matches(timeRegex, lines[index + 3])
    }

    private static func parseRows(in lines: [String], into rows: inout [TBankRow], unrecognized: inout Int) {
        var index = 0
        while index < lines.count {
            guard isRowStart(lines, at: index) else {
                index += 1
                continue
            }

            let day = lines[index]
            let time = lines[index + 1]
            let amountLineIndex = index + 4

            guard amountLineIndex < lines.count,
                  let match = amountRegex.firstMatch(
                    in: lines[amountLineIndex],
                    range: NSRange(lines[amountLineIndex].startIndex..., in: lines[amountLineIndex])
                  ),
                  let operationAmount = capture(match, group: 1, in: lines[amountLineIndex]).flatMap(number),
                  let accountAmount = capture(match, group: 3, in: lines[amountLineIndex]).flatMap(number),
                  let moment = date(day, time: time) else {
                unrecognized += 1
                index += 1
                continue
            }

            let currencySymbol = capture(match, group: 2, in: lines[amountLineIndex]) ?? "₽"
            var description: [String] = []
            var card: String?

            if let rest = capture(match, group: 4, in: lines[amountLineIndex]), !rest.isEmpty {
                description.append(rest)
            }

            var cursor = amountLineIndex + 1
            while cursor < lines.count, !isRowStart(lines, at: cursor) {
                let line = lines[cursor]
                if matches(cardRegex, line) {
                    card = card ?? line
                } else if line != "—" {
                    description.append(line)
                }
                cursor += 1
            }

            var text = description.joined(separator: " ").replacingOccurrences(of: "  ", with: " ")
            // Номер карты может стоять в конце первой строки описания.
            let words = text.split(separator: " ")
            if card == nil, words.count > 1, let last = words.last, matches(cardRegex, String(last)) {
                card = String(last)
                text = words.dropLast().joined(separator: " ")
            }

            let isForeign = currencySymbol != "₽" && abs(operationAmount - accountAmount) > 0.005
            rows.append(TBankRow(
                date: moment,
                amount: accountAmount,
                foreignAmount: isForeign ? operationAmount : nil,
                foreignCurrency: isForeign ? currencyBySymbol[currencySymbol] : nil,
                details: text,
                cardLast4: card,
                timestampKey: "\(day) \(time)"
            ))
            index = cursor
        }
    }

    // MARK: - Helpers

    static func date(_ day: String, time: String) -> Date? {
        let dayParts = day.split(separator: ".").compactMap { Int($0) }
        let timeParts = time.split(separator: ":").compactMap { Int($0) }
        guard dayParts.count == 3, timeParts.count == 2 else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = moscow
        return calendar.date(from: DateComponents(
            year: dayParts[2], month: dayParts[1], day: dayParts[0],
            hour: timeParts[0], minute: timeParts[1]
        ))
    }

    /// «-1 250.00» → -1250.
    private static func number(_ text: String) -> Double? {
        let kept = text.filter { !$0.isWhitespace && $0 != "\u{00A0}" && $0 != "\u{202F}" }
        return Double(kept)
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        captures(pattern, in: text)?.first
    }

    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { capture(match, group: $0, in: text) }
    }

    private static func capture(_ match: NSTextCheckingResult, group: Int, in text: String) -> String? {
        guard let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }
}
