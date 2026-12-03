import SwiftUI
import SwiftData

struct RootTabView: View {
    private enum RootTab: Hashable {
        case transactions, accounts, analytics, settings
    }

    @Environment(\.modelContext) private var modelContext

    @Query(sort: \ExpenseCategoryItem.name, order: .forward)
    private var categories: [ExpenseCategoryItem]

    @Query
    private var accounts: [Account]

    @Query
    private var settingsList: [AppSettings]

    @Query(sort: \TrackedExchangeRate.code, order: .forward)
    private var trackedRates: [TrackedExchangeRate]

    @Query(sort: \TransactionTag.createdAt, order: .reverse)
    private var tags: [TransactionTag]

    /// Все операции — один список на приложение, экраны берут его из окружения.
    @State private var transactionsStore = TransactionsStore(context: AppModelContainer.shared.mainContext)

    @State private var selectedTab: RootTab = .transactions
    /// PDF, отправленный в приложение через «Поделиться» (например, выписка из Kaspi).
    @State private var sharedStatementURL: URL?

    var body: some View {
        TabView(selection: $selectedTab) {
            TransactionsView(sharedStatementURL: $sharedStatementURL)
                .tabItem {
                    Label("Транзакции", systemImage: "list.bullet.rectangle")
                }
                .tag(RootTab.transactions)
            
            
            AccountsView()
                .tabItem {
                    Label("Счета", systemImage: "wallet.bifold")
                }
                .tag(RootTab.accounts)
            
            AnalyticsView()
                .environment(\.isTabVisible, selectedTab == .analytics)
                .tabItem {
                    Label("Аналитика", systemImage: "chart.bar")
                }
                .tag(RootTab.analytics)

            SettingsView()
                .tabItem {
                    Label("Настройки", systemImage: "gearshape")
                }
                .tag(RootTab.settings)
        }
        // Справочники для строк операций — один набор на все списки приложения.
        .environment(\.transactionRowLookup, TransactionRowLookup(
            categories: categories,
            settings: settingsList.first,
            trackedRates: trackedRates,
            tags: tags
        ))
        .environment(\.allTransactionsSnapshot, AllTransactionsSnapshot(
            items: transactionsStore.items,
            revision: transactionsStore.revision
        ))
        .onOpenURL { url in
            // Импорт и его итог показывает экран транзакций.
            guard url.isFileURL else { return }
            selectedTab = .transactions
            sharedStatementURL = url
        }
        .onAppear {
            CategorySeeder.seedIfNeeded(existing: categories, modelContext: modelContext)
            CategoryStructureMigration.runIfNeeded(context: modelContext)
            SubcategoryRegistry.shared.load(context: modelContext)
            DefaultAccountsSeeder.seedIfNeeded(existingAccounts: accounts, modelContext: modelContext)
            // Убирает дубли, накопившиеся до автоочистки (например, от старого импорта).
            DuplicateCleaner.autoCleanupIfEnabled(context: modelContext)
            // «Другое» и пустые категории — по правилам, истории выбора и словарю мерчантов.
            AutoCategorizationSync.run(context: modelContext)
            ExchangeRateDifferenceCategorySync.run(context: modelContext)
            // Отмены снятия наличных и комиссий банком гасят свои операции.
            BankCancellationSync.run(context: modelContext)
            TBankCreditLimitMigration.run(context: modelContext)
            // Копии меток с одинаковым именем (например, от двойного касания).
            TransactionTagSync.removeDuplicates(context: modelContext)
        }
        .task {
            // Курсы ЦБ по дням и ₽-эквивалент операций по курсу на их дату.
            await ExchangeRateSync.shared.run(context: modelContext)
        }
        .task {
            // Оставшееся «Другое» — нейросеть на устройстве, в фоне.
            await AICategorizer.runIfEnabled(context: modelContext)
        }
    }
}
