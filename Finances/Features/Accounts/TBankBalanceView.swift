import SwiftUI
import SwiftData

/// Выравнивание баланса счёта Т-Банка.
///
/// Дебет: вводится баланс. Кредитка: в выписке нет баланса (только «доступный остаток» —
/// лимит минус долг), поэтому вводятся лимит и «доступно», а долг считается.
struct TBankBalanceView: View {
    let account: Account
    let appBalance: Double
    let isCredit: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var limitText = ""
    @State private var text = ""
    @State private var errorMessage: String?

    private var limit: Double? { AmountInputFormatter.parse(limitText).map(abs) }
    private var entered: Double? { AmountInputFormatter.parse(text) }

    /// Долг по кредитке: лимит минус доступно.
    private var debt: Double? {
        guard let limit, let entered else { return nil }
        return max(limit - entered, 0)
    }

    /// Баланс, к которому приведём счёт: у кредитки долг — это минус.
    private var target: Double? {
        isCredit ? debt.map { -$0 } : entered
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Сейчас в приложении", value: format(appBalance))

                    if isCredit {
                        amountRow("Кредитный лимит", text: $limitText)
                        amountRow("Доступно", text: $text)
                    } else {
                        amountRow("Баланс", text: $text)
                    }
                } footer: {
                    if let target {
                        if isCredit, let debt {
                            Text("Долг \(format(debt)). Баланс счёта станет \(format(target)); разница запишется операцией «\(TBankImporter.balanceAdjustmentDetails)» — в расходы и доходы она не попадает.")
                        } else {
                            Text("Баланс счёта станет \(format(target)). Разница запишется операцией «\(TBankImporter.balanceAdjustmentDetails)» — в расходы и доходы она не попадает.")
                        }
                    } else if isCredit {
                        Text("«Доступно» — сумма доступного остатка из выписки или приложения банка.")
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
            .onAppear {
                if let saved = account.creditLimit, limitText.isEmpty {
                    limitText = format(number: saved)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func amountRow(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .onChange(of: text.wrappedValue) { _, newValue in
                    let formatted = AmountInputFormatter.format(newValue)
                    if formatted != newValue { text.wrappedValue = formatted }
                }
            Text(account.currencyCode)
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard let target else { return }
        do {
            if isCredit, let limit {
                account.creditLimit = limit
            }
            try TBankImporter.setBalance(account: account, to: target, context: modelContext)
            try modelContext.save()
            dismiss()
        } catch {
            errorMessage = "Не удалось сохранить: \(error.localizedDescription)"
        }
    }

    private func format(number value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = " "
        formatter.decimalSeparator = ","
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func format(_ value: Double) -> String {
        "\(value < 0 ? "-" : "")\(format(number: abs(value))) \(account.currencyCode)"
    }
}
