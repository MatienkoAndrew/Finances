import Foundation

/// Исключение категорий и подкатегорий из отчёта метки. Исключённые хранятся ключами:
/// «Транспорт» — вся категория, «Транспорт␟Самолёт» — одна подкатегория.
enum TagCategoryFilter {
    static let separator = "\u{1F}"

    static func key(_ category: String, _ subcategory: String? = nil) -> String {
        subcategory.map { category + separator + $0 } ?? category
    }

    /// Название для плашки «Без: …» — у подкатегории только её имя.
    static func displayName(of key: String) -> String {
        key.components(separatedBy: separator).last ?? key
    }

    static func isExcluded(_ transaction: Transaction, in excluded: Set<String>) -> Bool {
        guard !excluded.isEmpty else { return false }
        let category = CategoryTotalsAccumulator.categoryName(of: transaction)
        if excluded.contains(category) { return true }
        guard let sub = CategoryTotalsAccumulator.subcategoryName(of: transaction) else { return false }
        return excluded.contains(key(category, sub))
    }

    static func apply(_ excluded: Set<String>, to transactions: [Transaction]) -> [Transaction] {
        excluded.isEmpty ? transactions : transactions.filter { !isExcluded($0, in: excluded) }
    }
}
