import SwiftUI
import SwiftData

/// Выравнивание баланса счёта Т-Банка. У кредитной карты в выписке нет баланса (только
/// свободный лимит), поэтому долг вводится вручную: лимит минус «доступный остаток».
struct TBankBalanceView: View {
    let account: Account
    let appBalance: Double
    let isCredit: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var text = ""
    @State private var errorMessage: String?

    /// Баланс, к которому приведём счёт: у кредитки долг — это минус.
    private var target: Double? {
        guard let value = AmountInputFormatter.parse(text) else { return nil }
        return isCredit ? -abs(value) : value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Сейчас в приложении", value: format(appBalance))

                    HStack {
                        Text(isCredit ? "Долг банку" : "Баланс")
                        Spacer()
                        TextField("0", text: $text)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: text) { _, newValue in
                                let formatted = AmountInputFormatter.format(newValue)
                                if formatted != newValue { text = formatted }
                            }
                        Text(account.currencyCode)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if let target {
                        Text("Баланс счёта станет \(format(target)). Разница запишется операцией «\(TBankImporter.balanceAdjustmentDetails)» — в расходы и доходы она не попадает.")
                    } else if isCredit {
                        Text("Долг = кредитный лимит минус «доступный остаток» в выписке.")
                    }
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle(isCredit ? "Сверить долг" : "Сверить баланс")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить", action: save)
                        .disabled(target == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        guard let target else { return }
        do {
            try TBankImporter.setBalance(account: account, to: target, context: modelContext)
            dismiss()
        } catch {
            errorMessage = "Не удалось сохранить: \(error.localizedDescription)"
        }
    }

    private func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = " "
        formatter.decimalSeparator = ","
        let number = formatter.string(from: NSNumber(value: abs(value))) ?? "\(abs(value))"
        return "\(value < 0 ? "-" : "")\(number) \(account.currencyCode)"
    }
}
