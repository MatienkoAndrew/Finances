import Foundation

/// Ввод суммы в текстовом поле: пробелы между тысячами и миллионами, запятая как
/// разделитель, не больше двух знаков после неё. «3000000» → «3 000 000».
enum AmountInputFormatter {
    static func format(_ input: String) -> String {
        let filtered = input.filter { $0.isNumber || $0 == "," || $0 == "." || $0 == " " }
        let normalized = filtered
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ".", with: ",")

        guard !normalized.isEmpty else { return "" }

        let parts = normalized.split(separator: ",", omittingEmptySubsequences: false)
        let integerDigits = String(parts.first ?? "").filter(\.isNumber)
        let formattedInteger = groupedInteger(integerDigits)

        if parts.count == 1 {
            return formattedInteger
        }

        let fractionalDigits = parts.dropFirst().joined().filter(\.isNumber)
        let limitedFraction = String(fractionalDigits.prefix(2))

        if normalized.hasSuffix(",") && limitedFraction.isEmpty {
            return formattedInteger + ","
        }

        return limitedFraction.isEmpty
            ? formattedInteger
            : formattedInteger + "," + limitedFraction
    }

    /// Число из поля ввода: пробелы и запятая допустимы; пустая или неверная строка — nil.
    static func parse(_ string: String) -> Double? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Double(trimmed.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: "."))
    }

    private static func groupedInteger(_ digits: String) -> String {
        guard !digits.isEmpty else { return "" }
        guard let number = Int(digits) else { return digits }

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.maximumFractionDigits = 0
        formatter.groupingSeparator = " "
        formatter.decimalSeparator = ","

        return formatter.string(from: NSNumber(value: number)) ?? digits
    }
}
