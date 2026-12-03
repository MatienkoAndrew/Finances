//
//  AccountsView.swift
//  Finances
//
//  Created by Андрей Матиенко on 30.03.2026.
//


import SwiftUI
import SwiftData

struct AccountsView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Expense.createdAt, order: .forward)
    private var legacyExpenses: [Expense]

    @Query(sort: \Account.createdAt, order: .forward)
    private var accounts: [Account]

    @AllTransactions
    private var transactions: [Transaction]

    // Курсы обновляются в фоне — подписка, чтобы рублёвый эквивалент пересчитался.
    @Query private var trackedRates: [TrackedExchangeRate]
    /// Курсы — общим снимком: он обновляется сам, когда сохраняются курсы.
    private var rateStore = RubRateTableStore.shared
    @Environment(\.allTransactionsSnapshot) private var transactionsSnapshot

    @State private var isShowingAddAccount = false
    @State private var isShowingFilter = false
    @State private var isShowingEmpty = false
    /// Перетаскивание карточки: порядок меняется сразу, пока палец движется (как значки на iPhone).
    @State private var reorderKeys: [String]?
    @State private var draggingKey: String?
    @State private var dragStartIndex = 0
    @State private var dragTranslation: CGFloat = 0
    /// Высота карточки счёта — по ней считается, на какое место пришёл палец.
    @State private var rowHeight: CGFloat = 78
    private let rowSpacing: CGFloat = 12

    /// Счета, снятые в фильтре (не входят в итог), — ключи через перевод строки. Хранятся именно они,
    /// чтобы новый счёт (например, созданный импортом) сразу входил в итог.
    @AppStorage("accounts.hiddenKeys") private var hiddenKeysRaw = ""

    private var hiddenKeys: Set<String> {
        Set(hiddenKeysRaw.split(separator: "\n").map(String.init))
    }

    private var isFiltered: Bool {
        accounts.contains { hiddenKeys.contains(AccountsView.filterKey($0)) }
    }

    private var activeAccounts: [Account] {
        accounts.filter { !$0.isArchived }
    }

    private var archivedAccounts: [Account] {
        accounts.filter(\.isArchived)
    }

    /// Счёт не входит в «Всего в рублях» — сняли в фильтре.
    private func isExcludedFromTotal(_ account: Account) -> Bool {
        hiddenKeys.contains(Self.filterKey(account))
    }

    /// Стабильный ключ счёта для хранения фильтра (идентификатор SwiftData для этого не годится).
    static func filterKey(_ account: Account) -> String {
        "\(account.name)|\(account.currencyCode)|\(Int(account.createdAt.timeIntervalSince1970))"
    }

    var body: some View {
        let balances = AccountBalanceCalculator.cachedBalances(transactionsSnapshot)
        let rubRates = rateStore.table

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if activeAccounts.isEmpty {
                        emptyState
                    } else {
                        totalCard(balances, rubRates: rubRates)

                        activeSection(balances, rubRates: rubRates)

                        if !archivedAccounts.isEmpty {
                            archivedSection(balances, rubRates: rubRates)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Счета")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isShowingFilter = true
                    } label: {
                        Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingAddAccount = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $isShowingFilter) {
                AccountsFilterSheet(accounts: accounts, hiddenKeysRaw: $hiddenKeysRaw)
            }
            .sheet(isPresented: $isShowingAddAccount) {
                AddAccountView()
            }
            .task(id: accounts.count) {
                DefaultAccountsSeeder.seedIfNeeded(
                    existingAccounts: accounts,
                    modelContext: modelContext
                )

                LegacyExpenseMigrator.migrateIfNeeded(
                    expenses: legacyExpenses,
                    existingTransactions: transactions,
                    accounts: accounts,
                    modelContext: modelContext
                )
            }
        }
    }

    // MARK: - Sections

    /// Рублёвая стоимость счёта для сортировки и долей; без курса — nil.
    private func rubValue(of account: Account, balances: [PersistentIdentifier: Double], rubRates: RubRateTable) -> Double? {
        let balance = balances[account.persistentModelID] ?? 0
        if CurrencyDisplay.normalizedCode(from: account.currencyCode) == "RUB" {
            return balance
        }
        return rubEquivalent(of: balance, account: account, rubRates: rubRates)
    }

    private func isEmpty(_ account: Account, balances: [PersistentIdentifier: Double]) -> Bool {
        abs(balances[account.persistentModelID] ?? 0) < 0.005
    }

    private func activeSection(_ balances: [PersistentIdentifier: Double], rubRates: RubRateTable) -> some View {
        // Порядок: как расставил пользователь, остальные — по размеру остатка.
        let nonEmpty = activeAccounts
            .filter { !isEmpty($0, balances: balances) }
            .sorted { lhs, rhs in
                let (left, right) = (lhs.sortOrder ?? Int.max, rhs.sortOrder ?? Int.max)
                if left != right { return left < right }
                return abs(rubValue(of: lhs, balances: balances, rubRates: rubRates) ?? 0)
                    > abs(rubValue(of: rhs, balances: balances, rubRates: rubRates) ?? 0)
            }
        let empty = activeAccounts
            .filter { isEmpty($0, balances: balances) }
            .sorted { ($0.sortOrder ?? Int.max) < ($1.sortOrder ?? Int.max) }
        let ordered = nonEmpty + empty
        // Во время перетаскивания порядок берётся из рабочего списка, а не из sortOrder.
        let shown: [Account]
        if let reorderKeys {
            let byKey = Dictionary(uniqueKeysWithValues: nonEmpty.map { (Self.filterKey($0), $0) })
            shown = reorderKeys.compactMap { byKey[$0] }
        } else {
            shown = nonEmpty
        }

        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Счета")

            VStack(spacing: rowSpacing) {
                ForEach(shown) { account in
                    reorderableLink(account, balances: balances, rubRates: rubRates, shown: shown, ordered: ordered)
                }
            }
            .onPreferenceChange(AccountRowHeightKey.self) { height in
                if height > 0 { rowHeight = height }
            }

            if !empty.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { isShowingEmpty.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Пустые · \(empty.count)")
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .rotationEffect(.degrees(isShowingEmpty ? 180 : 0))
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isShowingEmpty {
                    ForEach(empty) { account in
                        accountLink(account, balances: balances, rubRates: rubRates)
                            .opacity(0.6)
                    }
                }
            }
        }
    }

    private func archivedSection(_ balances: [PersistentIdentifier: Double], rubRates: RubRateTable) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Архив")

            ForEach(archivedAccounts) { account in
                accountLink(account, balances: balances, rubRates: rubRates)
                    .opacity(0.55)
            }
        }
    }

    private func accountLink(
        _ account: Account,
        balances: [PersistentIdentifier: Double],
        rubRates: RubRateTable
    ) -> some View {
        let balance = balances[account.persistentModelID] ?? 0

        return NavigationLink {
            AccountDetailView(account: account)
        } label: {
            AccountRowView(
                account: account,
                balance: balance,
                rubEquivalent: rubEquivalent(of: balance, account: account, rubRates: rubRates)
            )
            .opacity(isExcludedFromTotal(account) ? 0.45 : 1)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Перетаскивание

    /// Карточку берут долгим нажатием и ведут пальцем: остальные расступаются сразу,
    /// как значки на экране iPhone. Порядок запоминается, когда палец отпущен.
    private func reorderableLink(
        _ account: Account,
        balances: [PersistentIdentifier: Double],
        rubRates: RubRateTable,
        shown: [Account],
        ordered: [Account]
    ) -> some View {
        let key = Self.filterKey(account)
        let isDragging = draggingKey == key
        let currentIndex = shown.firstIndex { Self.filterKey($0) == key } ?? 0
        let pitch = rowHeight + rowSpacing
        // Карточка под пальцем остаётся там, где палец, даже когда её слот в списке сменился.
        let offset = isDragging ? dragTranslation - CGFloat(currentIndex - dragStartIndex) * pitch : 0

        return accountLink(account, balances: balances, rubRates: rubRates)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: AccountRowHeightKey.self, value: proxy.size.height)
            })
            .scaleEffect(isDragging ? 1.03 : 1)
            .shadow(color: .black.opacity(isDragging ? 0.45 : 0), radius: 14, y: 8)
            .offset(y: offset)
            .zIndex(isDragging ? 1 : 0)
            .animation(isDragging ? nil : .snappy(duration: 0.25), value: currentIndex)
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.28)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        if draggingKey == nil {
                            beginDrag(key: key, in: shown)
                        }
                        if let drag {
                            updateDrag(translation: drag.translation.height, key: key)
                        }
                    }
                    .onEnded { _ in
                        endDrag(ordered: ordered)
                    }
            )
            .sensoryFeedback(.impact(weight: .medium), trigger: draggingKey)
    }

    private func beginDrag(key: String, in shown: [Account]) {
        let keys = shown.map(Self.filterKey)
        reorderKeys = keys
        draggingKey = key
        dragStartIndex = keys.firstIndex(of: key) ?? 0
        dragTranslation = 0
    }

    private func updateDrag(translation: CGFloat, key: String) {
        guard var keys = reorderKeys, let current = keys.firstIndex(of: key) else { return }
        dragTranslation = translation

        let pitch = rowHeight + rowSpacing
        let top = CGFloat(dragStartIndex) * pitch + translation
        let target = min(max(Int((top / pitch).rounded()), 0), keys.count - 1)
        guard target != current else { return }

        keys.move(fromOffsets: IndexSet(integer: current), toOffset: target > current ? target + 1 : target)
        withAnimation(.snappy(duration: 0.22)) {
            reorderKeys = keys
        }
    }

    private func endDrag(ordered: [Account]) {
        defer {
            withAnimation(.snappy(duration: 0.25)) {
                draggingKey = nil
                dragTranslation = 0
                reorderKeys = nil
            }
        }
        guard let keys = reorderKeys else { return }

        let byKey = Dictionary(uniqueKeysWithValues: ordered.map { (Self.filterKey($0), $0) })
        let reordered = keys.compactMap { byKey[$0] }
        let rest = ordered.filter { !keys.contains(Self.filterKey($0)) }
        for (index, account) in (reordered + rest).enumerated() {
            account.sortOrder = index
        }
        try? modelContext.save()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.bold))
            .tracking(1.2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    /// Баланс в рублях по последнему известному курсу (знак сохраняется).
    private func rubEquivalent(of balance: Double, account: Account, rubRates: RubRateTable) -> Double? {
        let code = CurrencyDisplay.normalizedCode(from: account.currencyCode)
        guard code != "RUB", let rate = rubRates.latest(code)?.rubPerUnit, rate > 0 else {
            return nil
        }
        return balance * rate
    }

    // MARK: - Total

    /// Сумма счетов, входящих в итог, в рублях. Счета без курса в сумму не входят.
    private func totalCard(_ balances: [PersistentIdentifier: Double], rubRates: RubRateTable) -> some View {
        var total = 0.0
        var skipped: [String] = []
        var segments: [(Double, Color)] = []

        for account in activeAccounts where !isExcludedFromTotal(account) {
            let balance = balances[account.persistentModelID] ?? 0
            let code = CurrencyDisplay.normalizedCode(from: account.currencyCode)
            let rub: Double?
            if code == "RUB" {
                rub = balance
            } else {
                rub = rubEquivalent(of: balance, account: account, rubRates: rubRates)
            }

            if let rub {
                total += rub
                if rub > 0 { segments.append((rub, account.accentColor)) }
            } else if balance != 0 {
                skipped.append(account.name)
            }
        }
        segments.sort { $0.0 > $1.0 }

        let glow: Color = total < 0 ? .red : (Color(hex: "#5E5CE6") ?? .indigo)
        let includedCount = activeAccounts.filter { !isExcludedFromTotal($0) }.count

        return VStack(alignment: .leading, spacing: 14) {
            Text("ВСЕГО В РУБЛЯХ")
                .font(.caption.weight(.bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.55))

            totalAmount(total)

            if segments.count > 1 {
                compositionBar(segments)
            }

            HStack(spacing: 8) {
                chip(isFiltered ? "В итоге \(includedCount) из \(activeAccounts.count)" : "\(activeAccounts.count) \(Self.accountsWord(activeAccounts.count))",
                     systemImage: isFiltered ? "line.3.horizontal.decrease" : "square.stack.3d.up.fill")

                if !skipped.isEmpty {
                    chip("Без курса: \(skipped.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.13), Color(white: 0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(RadialGradient(
                        colors: [glow.opacity(0.42), glow.opacity(0)],
                        center: .topTrailing,
                        startRadius: 0,
                        endRadius: 300
                    ))
            }
        )
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [glow.opacity(0.6), Color.white.opacity(0.05)],
                        startPoint: .topTrailing,
                        endPoint: .bottomLeading
                    ),
                    lineWidth: 1
                )
        }
        .environment(\.colorScheme, .dark)
    }

    private func totalAmount(_ value: Double) -> some View {
        let text = Self.formattedNumber(value)
        let parts = text.split(separator: ",", maxSplits: 1).map(String.init)
        let whole = parts.first ?? text
        let fraction = parts.count > 1 ? "," + parts[1] : ""

        return (
            Text("≈ ")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.45))
            + Text(whole)
                .font(.system(size: 46, weight: .heavy, design: .rounded))
                .foregroundStyle(value < 0 ? Color.red : Color.white)
            + Text(fraction + " ₽")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
        )
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .contentTransition(.numericText(value: value))
    }

    /// Из чего складывается итог: полоса по долям положительных счетов в их цветах.
    private func compositionBar(_ segments: [(Double, Color)]) -> some View {
        let sum = segments.reduce(0) { $0 + $1.0 }

        return GeometryReader { proxy in
            let gap: CGFloat = 3
            let usable = proxy.size.width - gap * CGFloat(segments.count - 1)

            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Capsule()
                        .fill(LinearGradient(colors: [segment.1, segment.1.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(usable * segment.0 / sum, 5))
                }
            }
        }
        .frame(height: 8)
    }

    private func chip(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.1), in: Capsule())
    }

    private static func accountsWord(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "счёт" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "счёта" }
        return "счетов"
    }

    private static let rubFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = " "
        formatter.decimalSeparator = ","
        return formatter
    }()

    private static func formattedNumber(_ value: Double) -> String {
        let sign = value < 0 ? "-" : ""
        let number = rubFormatter.string(from: NSNumber(value: abs(value))) ?? "\(abs(value))"
        return "\(sign)\(number)"
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "wallet.bifold")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)

            Text("Пока нет счетов")
                .font(.headline)

            Text("Добавь счет или дождись автоматического создания дефолтных счетов")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("Добавить счет") {
                isShowingAddAccount = true
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// Какие счета входят в «Всего в рублях». Остальные остаются в списке, но серыми
/// и в итог не идут.
private struct AccountsFilterSheet: View {
    let accounts: [Account]
    @Binding var hiddenKeysRaw: String

    @Environment(\.dismiss) private var dismiss

    private var hiddenKeys: Set<String> {
        Set(hiddenKeysRaw.split(separator: "\n").map(String.init))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        quickButton("Выбрать все", systemImage: "checkmark.circle") {
                            hiddenKeysRaw = ""
                        }
                        .disabled(hiddenKeys.isEmpty)

                        quickButton("Убрать все", systemImage: "circle.slash") {
                            hiddenKeysRaw = accounts.map(AccountsView.filterKey).sorted().joined(separator: "\n")
                        }
                        .disabled(accounts.allSatisfy { hiddenKeys.contains(AccountsView.filterKey($0)) })
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    ForEach(accounts.filter { !$0.isArchived }) { account in
                        row(account)
                    }
                }

                let archived = accounts.filter(\.isArchived)
                if !archived.isEmpty {
                    Section("Архив") {
                        ForEach(archived) { account in
                            row(account)
                        }
                    }
                }
            }
            .navigationTitle("Счета в итоге")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func quickButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func row(_ account: Account) -> some View {
        let key = AccountsView.filterKey(account)
        return Toggle(isOn: Binding(
            get: { !hiddenKeys.contains(key) },
            set: { isVisible in
                var keys = hiddenKeys
                if isVisible { keys.remove(key) } else { keys.insert(key) }
                hiddenKeysRaw = keys.sorted().joined(separator: "\n")
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                Text("\(account.type.title) · \(account.currencyCode)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}


/// Высота карточки счёта: по ней считается, на какое место пришёл палец при перетаскивании.
private struct AccountRowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
