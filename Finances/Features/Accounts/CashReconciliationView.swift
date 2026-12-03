import SwiftUI
import SwiftData

/// «Сверить остаток» наличного счёта: вводишь, сколько денег на самом деле, и
/// приложение записывает разницу как неучтённые траты.
struct CashReconciliationView: View {
    let account: Account
    let appBalance: Double

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var actualText = ""
    @State private var date = Date()
    @State private var errorMessage: String?

    private var actualBalance: Double? {
        AmountInputFormatter.parse(actualText)
    }

    private var difference: Double? {
        actualBalance.map { CashReconciliation.difference(appBalance: appBalance, actualBalance: $0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("В приложении", value: format(appBalance))

                    HStack {
                        Text("На самом деле")
                        Spacer()
                        TextField("0", text: $actualText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: actualText) { _, newValue in
                                let formatted = AmountInputFormatter.format(newValue)
                                if formatted != newValue { actualText = formatted }
                            }
                        Text(account.currencyCode)
                            .foregroundStyle(.secondary)
                    }
                }

                if let difference, abs(difference) >= 0.005 {
                    Section {
                        if difference > 0 {
                            DatePicker("Когда примерно ушли", selection: $date, in: ...Date(), displayedComponents: .date)
                        }
                    } footer: {
                        Text(summary(for: difference))
                    }
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Сверить остаток")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сверить", action: save)
                        .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var canSave: Bool {
        guard let difference else { return false }
        return abs(difference) >= 0.005
    }

    private func summary(for difference: Double) -> String {
        if difference > 0 {
            return "Будет записан расход \(format(difference)) в категории «\(CashReconciliation.categoryName)». "
                + "Позже его можно открыть и поменять категорию, метку или дату."
        }
        return "Денег больше, чем в приложении: на \(format(-difference)). "
            + "Это будет записано как поступление на счёт и не попадёт в расходы."
    }

    private func save() {
        guard let actualBalance else { return }
        do {
            try CashReconciliation.apply(
                account: account,
                appBalance: appBalance,
                actualBalance: actualBalance,
                date: date,
                context: modelContext
            )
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
