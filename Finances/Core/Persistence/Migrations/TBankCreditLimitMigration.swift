import Foundation
import SwiftData

/// Одноразово проставляет лимит 160 000 ₽ на уже заведённой кредитке Т-Банка: до появления
/// поля лимита счёт создавался без него, а лимит известен владельцу. Дальше лимит меняется
/// в «Сверить долг».
enum TBankCreditLimitMigration {
    private static let flagKey = "tbankCreditLimitMigrated"
    private static let limit = 160_000.0

    static func run(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }
        guard let accounts = try? context.fetch(FetchDescriptor<Account>()) else { return }

        let creditCards = accounts.filter {
            $0.note?.hasPrefix("Т-Банк") == true && $0.name.localizedCaseInsensitiveContains("кредит")
        }
        // Счёта ещё нет (импорт не делали) — попробуем при следующем запуске.
        guard !creditCards.isEmpty else { return }

        for account in creditCards where account.creditLimit == nil {
            account.creditLimit = limit
        }
        try? context.save()
        UserDefaults.standard.set(true, forKey: flagKey)
    }
}
