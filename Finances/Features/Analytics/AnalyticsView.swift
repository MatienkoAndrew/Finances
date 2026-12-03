import SwiftUI
import SwiftData
import Charts

struct AnalyticsView: View {
    @AllTransactions
    private var allTransactions: [Transaction]

    /// Операции и их ревизия — ключ общего индекса аналитики.
    @Environment(\.allTransactionsSnapshot) private var transactionsSnapshot

    /// Аналитика по выборке из списка операций: только подходящие под фильтр.
    private let transactionFilter: TransactionFilter?

    /// Подходит ли операция под фильтр выборки (без фильтра — любая).
    private var filterMatches: (Transaction) -> Bool {
        guard let transactionFilter else { return { _ in true } }
        let interval = transactionFilter.dateInterval()
        return { transactionFilter.matches($0, interval: interval) }
    }

    @Query(sort: \ExpenseCategoryItem.name, order: .forward)
    private var categories: [ExpenseCategoryItem]

    @Query(sort: \TrackedExchangeRate.code, order: .forward)
    private var trackedRates: [TrackedExchangeRate]
    
    @Query(sort: \TransactionTag.createdAt, order: .reverse)
    private var tags: [TransactionTag]

    @Query
    private var settingsList: [AppSettings]

    @State private var selectedMode: AnalyticsViewMode = .time
    @State private var selectedScale: AnalyticsTimeScale = .month
    @State private var pageAnchorDate: Date = .now
    
    // Для режима Tags
    @State private var selectedTag: TransactionTag?
    /// Интервал графика, выбранный вручную; nil — автоматический по длине метки.
    @State private var tagGranularityOverride: TagBinGranularity?

    @State private var categoryNavigationTarget: String?
    /// Операции категории или подкатегории из списка категорий.
    @State private var categoryListTarget: CategoryListTarget?
    /// Когда строку категории смахнули в последний раз (см. `SwipeExcludeRow`).
    @State private var lastRowSwipe: Date = .distantPast
    /// Свёрнут ли раздел «По дням / неделям / месяцам» (запоминается).
    /// Вид «Динамики»: график, календарь (месяцы в году) или недели. Запоминается.
    @AppStorage("analytics.dynamicsView") private var dynamicsView: DynamicsView = .chart
    /// Вид графика по категориям (выбор запоминается между запусками).
    @AppStorage("analytics.categoryChartStyle") private var categoryChartStyle: CategoryChartStyle = .bars
    /// Порядок строк в списке категорий (запоминается).
    /// Исключённые из метки категории («Транспорт») и подкатегории («Транспорт␟Самолёт»).
    /// Не запоминается: сбрасывается при смене метки и выходе с экрана.
    @State private var excludedTagCategories: Set<String> = []

    @State private var isShowingPeriodPicker = false

    /// Самый ранний год с операциями — граница выбора месяца.
    private var earliestYear: Int {
        let calendar = Calendar.current
        let current = calendar.component(.year, from: .now)
        return allTransactions.map(\.date).min().map { calendar.component(.year, from: $0) } ?? current
    }
    /// Категории с подкатегориями раскрыты сразу, как в Alipay; здесь — свёрнутые вручную.
    @State private var collapsedCategories: Set<String> = []

    @State private var didInitializeAnchor = false
    @AppStorage(ReconciliationStatus.visibilityKey) private var isReconciliationVisible = true

    /// Аналитика одной метки — открыта из её экрана: без ленты меток и
    /// переключателя режимов, внутри уже существующей навигации.
    private let focusedTag: TransactionTag?
    /// Открыт внутри чужой навигации (из метки или из сводки на экране
    /// транзакций): без своего NavigationStack и без переключателя меток.
    private let isEmbedded: Bool

    init(focusedTag: TransactionTag? = nil) {
        self.focusedTag = focusedTag
        transactionFilter = nil
        isEmbedded = focusedTag != nil
        _selectedMode = State(initialValue: focusedTag == nil ? .time : .tags)
        _selectedTag = State(initialValue: focusedTag)
    }

    /// Аналитика месяца — открыта из сводки на экране транзакций.
    init(month: Date, filter: TransactionFilter? = nil) {
        focusedTag = nil
        transactionFilter = filter
        isEmbedded = true
        _selectedScale = State(initialValue: .month)
        _pageAnchorDate = State(initialValue: AnalyticsSnapshotBuilder.makePage(for: .month, anchorDate: month).startDate)
        _didInitializeAnchor = State(initialValue: true)
    }

    private var settings: AppSettings? {
        settingsList.first
    }
    
    // MARK: - Report

    /// Всё, что показывает экран, — посчитанное один раз за отрисовку.
    ///
    /// Раньше снапшот был вычисляемым свойством, и каждое обращение к нему
    /// (шапка, строки категорий и мест, ссылки на списки — за отрисовку их
    /// набиралось больше сотни) заново проходило по всем операциям. Экран замирал
    /// на доли секунды, и не только открытый: вкладка перерисовывается при каждом
    /// сохранении в базу, даже когда на экране другая.
    private struct Report {
        let snapshot: AnalyticsSnapshot
        /// Тот же масштаб периодом раньше — для плашки тренда (режим времени).
        let previousSnapshot: AnalyticsSnapshot?
        /// Вся история столбиками — для прокручиваемого графика (режим времени).
        let timeline: ExpenseTimelineData?
        /// Интервал графика метки: ручной выбор, если он допустим для её периода,
        /// иначе автоматический. Нужен для подзаголовков «ДЕНЬ/НЕДЕЛЯ/МЕСЯЦ».
        let tagGranularity: TagBinGranularity?
        /// Интервалы, между которыми можно переключать график метки.
        let availableTagGranularities: [TagBinGranularity]
        /// Какие операции показывают списки по ссылкам: все расходы, категория, место.
        let scope: AnalyticsScope
        /// Траты по дням (начало дня → ₽) — для клеток в строках недель.
        var tagDailyTotals: [Date: Double] = [:]
        /// Недели месяца или года для раздела «По неделям» (режим времени).
        var timeWeeks: [AnalyticsChartPoint] = []
        /// «Что изменилось»: разница с прошлым периодом по категориям (режим времени).
        var comparison: AnalyticsPeriodComparison? = nil
        /// «Kaspi сверена по 18 ноября · 3 оплаты Apple Pay ждут выписку» —
        /// когда данные периода могут быть неполными; nil — период сверен целиком.
        var coverageNote: String? = nil
        /// Цифры поездки: полная стоимость и траты в день за дни пребывания (режим меток).
        var tripStats: TripStats? = nil
        /// Категории метки целиком, вместе с исключёнными, — чтобы их можно было вернуть.
        /// Пусто, пока ничего не исключено.
        var allCategoryTotals: [AnalyticsCategoryTotal] = []
    }

    // MARK: - Исключение категорий из метки

    /// Действие строки категории — не сразу после смахивания, которое кнопка приняла за нажатие.
    private func rowTap(_ action: () -> Void) {
        guard Date.now.timeIntervalSince(lastRowSwipe) > 0.4 else { return }
        action()
    }

    private struct CategoryListTarget: Hashable {
        let category: String
        var subcategory: String?
    }

    private static let categoryKeySeparator = "\u{1F}"

    private static func categoryKey(_ category: String, _ subcategory: String? = nil) -> String {
        subcategory.map { category + categoryKeySeparator + $0 } ?? category
    }

    private static func isExcluded(_ transaction: Transaction, in excluded: Set<String>) -> Bool {
        guard !excluded.isEmpty else { return false }
        let category = CategoryTotalsAccumulator.categoryName(of: transaction)
        if excluded.contains(category) { return true }
        guard let sub = CategoryTotalsAccumulator.subcategoryName(of: transaction) else { return false }
        return excluded.contains(categoryKey(category, sub))
    }

    private func coverageNote(for page: AnalyticsPeriodPage) -> String? {
        // Скрытый статус не считаем вовсе.
        guard isReconciliationVisible else { return nil }
        let status = ReconciliationStatus.cached(transactionsSnapshot)
        let awaiting = status.awaitingStatement.filter { page.contains($0.date) }.count
        guard !status.isFullyCovered(start: page.startDate, endExclusive: page.endDateExclusive) || awaiting > 0 else {
            return nil
        }
        var parts = [status.coverageLine]
        if awaiting > 0 {
            let word = ReconciliationStatus.word(awaiting, "оплата", "оплаты", "оплат")
            parts.append("\(awaiting) \(word) Apple Pay \(awaiting == 1 ? "ждёт" : "ждут") выписку")
        }
        return parts.joined(separator: " · ")
    }

    private func makeReport() -> Report {
        // Общий индекс: пары «покупка — курсовая разница / возврат», суммы и
        // категории операций готовы заранее и пересчитываются только при изменении
        // данных. Пары ищутся по всем операциям: курсовая разница или возврат могут
        // не попасть в фильтр.
        let fullIndex = AnalyticsIndex.current(transactionsSnapshot, settings: settings, trackedRates: trackedRates)
        let folded = fullIndex.folded
        let filterMatches = filterMatches
        let index = transactionFilter.map { filteredIndex(fullIndex, filter: $0, matches: filterMatches) } ?? fullIndex

        switch selectedMode {
        case .time:
            let snapshot = AnalyticsSnapshotBuilder.build(
                index: index,
                scale: selectedScale,
                anchorDate: pageAnchorDate
            )
            let page = snapshot.page

            return Report(
                snapshot: snapshot,
                previousSnapshot: AnalyticsSnapshotBuilder.build(
                    index: index,
                    scale: selectedScale,
                    anchorDate: previousAnchorDate
                ),
                timeline: ExpenseTimelineData.build(
                    index: index,
                    scale: selectedScale,
                    pageStart: page.startDate
                ),
                tagGranularity: nil,
                availableTagGranularities: [],
                scope: AnalyticsScope(
                    title: page.displayTitle,
                    matches: { tx in page.contains(tx.date) && filterMatches(tx) },
                    containsDate: { date in page.contains(date) }
                ),
                tagDailyTotals: dynamicsView == .weeks ? index.dailyExpense : [:],
                timeWeeks: dynamicsView == .weeks ? Self.weeks(in: page, dailyExpense: index.dailyExpense) : [],
                comparison: AnalyticsPeriodComparisonBuilder.build(
                    index: index,
                    scale: selectedScale,
                    page: page,
                    restrict: transactionFilter == nil ? nil : filterMatches
                ),
                coverageNote: coverageNote(for: page)
            )

        case .tags:
            guard let tag = selectedTag else {
                let emptyPage = AnalyticsPeriodPage(
                    startDate: .now,
                    endDateExclusive: .now,
                    displayTitle: "Нет метки",
                    binCount: 0
                )
                return Report(
                    snapshot: AnalyticsSnapshot.empty(for: emptyPage),
                    previousSnapshot: nil,
                    timeline: nil,
                    tagGranularity: nil,
                    availableTagGranularities: [],
                    scope: AnalyticsScope(
                        title: "Нет метки",
                        matches: { _ in false },
                        containsDate: { _ in false }
                    )
                )
            }

            let allTagged = index.tagged(tag.name)
            let excluded = excludedTagCategories
            // Всё в отчёте метки — суммы, график, среднее, список операций — без исключённых.
            let tagged = excluded.isEmpty ? allTagged : allTagged.filter { !Self.isExcluded($0, in: excluded) }
            let available = TagAnalyticsBuilder.availableGranularities(for: tag, taggedTransactions: tagged)
            let granularity: TagBinGranularity?
            if dynamicsView == .weeks {
                granularity = .weekly
            } else if dynamicsView == .calendar {
                // Календарь по дням, а для долгой метки — плитки месяцев.
                granularity = available.contains(.daily) ? .daily : .monthly
            } else if let tagGranularityOverride, available.contains(tagGranularityOverride) {
                granularity = tagGranularityOverride
            } else if available.contains(.daily) {
                // По умолчанию — дни (календарь), если период не слишком длинный.
                granularity = .daily
            } else {
                granularity = TagAnalyticsBuilder.granularity(for: tag, taggedTransactions: tagged)
            }

            // Для недель нужны ещё и траты по дням — клетки Пн–Вс в каждой строке.
            var dailyTotals: [Date: Double] = [:]
            if granularity == .weekly {
                let daily = TagAnalyticsBuilder.buildSnapshot(
                    tag: tag,
                    transactions: tagged,
                    settings: settings,
                    trackedRates: trackedRates,
                    granularity: .daily,
                    folded: folded
                )
                for point in daily.chartPoints {
                    dailyTotals[Calendar.current.startOfDay(for: point.date)] = point.total
                }
            }

            // В режиме Tags строим снапшот по эффективному периоду метки
            // (без пустых дней до/после) с авто-гранулярностью бинов.
            let fullSnapshot: AnalyticsSnapshot? = excluded.isEmpty ? nil : TagAnalyticsBuilder.buildSnapshot(
                tag: tag,
                transactions: allTagged,
                settings: settings,
                trackedRates: trackedRates,
                granularity: granularity,
                folded: folded
            )
            return Report(
                snapshot: TagAnalyticsBuilder.buildSnapshot(
                    tag: tag,
                    transactions: tagged,
                    settings: settings,
                    trackedRates: trackedRates,
                    granularity: granularity,
                    folded: folded
                ),
                previousSnapshot: nil,
                timeline: nil,
                tagGranularity: granularity,
                availableTagGranularities: available,
                scope: tagScope(for: tag, taggedTransactions: tagged, excluded: excluded),
                tagDailyTotals: dailyTotals,
                tripStats: TripStats.make(
                    tag: tag,
                    transactions: tagged,
                    settings: settings,
                    trackedRates: trackedRates,
                    folded: folded
                ),
                allCategoryTotals: fullSnapshot?.categoryTotals ?? []
            )
        }
    }

    /// Индекс выборки по фильтру — тоже один на ревизию данных и фильтр.
    private static var filteredIndexCache: (key: String, index: AnalyticsIndex)?

    private func filteredIndex(
        _ full: AnalyticsIndex,
        filter: TransactionFilter,
        matches: (Transaction) -> Bool
    ) -> AnalyticsIndex {
        let key = "\(transactionsSnapshot.revision)|\(full.transactions.count)|\(filter.hashValue)"
        if let cached = Self.filteredIndexCache, cached.key == key { return cached.index }
        let index = AnalyticsIndex(
            transactions: full.transactions.filter(matches),
            folded: full.folded,
            settings: settings,
            trackedRates: trackedRates
        )
        Self.filteredIndexCache = (key, index)
        return index
    }

    /// Последний посчитанный отчёт — для скрытой вкладки.
    private final class ReportCache {
        var report: Report?
    }

    @State private var reportCache = ReportCache()
    @Environment(\.isTabVisible) private var isTabVisible

    /// Пока вкладка скрыта, после сохранений в базу отчёт не пересчитывается:
    /// это несколько проходов по всем операциям, а экрана всё равно не видно.
    /// Открыли вкладку — отчёт строится заново по свежим данным.
    private func currentReport() -> Report {
        if !isTabVisible, let cached = reportCache.report {
            return cached
        }
        let report = makeReport()
        reportCache.report = report
        return report
    }

    /// Начало периода того же масштаба, но раньше — для сравнения в шапке.
    private var previousAnchorDate: Date {
        let calendar = Calendar.current

        switch selectedScale {
        case .month:
            return calendar.date(byAdding: .month, value: -1, to: pageAnchorDate) ?? pageAnchorDate
        case .year:
            return calendar.date(byAdding: .year, value: -1, to: pageAnchorDate) ?? pageAnchorDate
        }
    }

    /// В режиме меток drill-down должен показывать ТОЛЬКО транзакции
    /// с этим тегом — иначе после ручного снятия метки транзакция
    /// продолжала бы всплывать в детализации по диапазону дат.
    private func tagScope(
        for tag: TransactionTag,
        taggedTransactions: [Transaction],
        excluded: Set<String> = []
    ) -> AnalyticsScope {
        let tagName = tag.name
        // Тот же период, что и у снапшота: даты метки, расширенные до дат
        // помеченных транзакций (билет, купленный до поездки, тоже виден).
        guard let period = TagAnalyticsBuilder.effectivePeriod(
            for: tag,
            taggedTransactions: taggedTransactions
        ) else {
            return AnalyticsScope(
                title: tag.name,
                matches: { tx in tx.hasTag(tagName) },
                containsDate: { _ in true }
            )
        }
        let start = period.start
        let endExclusive = period.endExclusive
        return AnalyticsScope(
            title: tag.name,
            matches: { tx in
                tx.hasTag(tagName) && tx.date >= start && tx.date < endExclusive
                    && !Self.isExcluded(tx, in: excluded)
            },
            containsDate: { date in date >= start && date < endExclusive }
        )
    }

    /// Лента времени пересоздаётся при смене масштаба и длины страницы (28/30/31 день,
    /// 365/366). Иначе Charts при смене ширины видимого окна сбрасывает прокрутку
    /// к началу истории, не сообщив об этом, и график остаётся пустым.
    private func timelineChartIdentity(_ page: AnalyticsPeriodPage) -> String {
        let days = Calendar.current.dateComponents([.day], from: page.startDate, to: page.endDateExclusive).day ?? 0
        return "\(selectedScale)-\(days)"
    }

    /// Смена метки или интервала пересоздаёт график (сбрасывает выбор столбика).
    private func tagChartIdentity(_ report: Report) -> String {
        let name = selectedTag?.name ?? ""
        let granularity = report.tagGranularity?.shortTitle ?? ""
        return name + "|" + granularity
    }

    var body: some View {
        let report = currentReport()

        if isEmbedded {
            content(report)
                .navigationTitle(transactionFilter == nil ? "Аналитика" : "Аналитика выборки")
        } else {
            NavigationStack {
                content(report)
            }
        }
    }

    private func content(_ report: Report) -> some View {
        reportScroll(report)
    }

    private func reportScroll(_ report: Report) -> some View {
        ScrollView {
            // Ленивый стек: при смене масштаба строятся только видимые разделы.
            LazyVStack(alignment: .leading, spacing: 24) {
                if selectedMode == .time {
                    periodHeroCard(report)
                } else {
                    // В режиме меток период задан самой меткой, поэтому
                    // W/M/Y и стрелки скрыты: сверху лента меток и карточка
                    // выбранной метки с итогами.
                    if focusedTag == nil {
                        tagSelector
                    }
                    if let tag = selectedTag {
                        tagHeroCard(tag, report: report)
                    }
                }

                // Разбивки — общие для обоих режимов и стоят в одном месте:
                // у разделов с `.id` не должно быть двойников в разных ветках.
                if selectedMode == .time || selectedTag != nil {
                    breakdownSections(report)
                }

                if selectedMode == .time {
                    comparisonSection(report)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if selectedMode == .time {
                ToolbarItem(placement: .principal) {
                    AnalyticsScaleTabs(selection: Binding(
                        get: { selectedScale },
                        set: { selectScale($0) }
                    ))
                }
            }
            if !isEmbedded {
                ToolbarItem(placement: .topBarTrailing) {
                    tagToggleButton
                }
            }
        }
        // Переход из графика и легенды категорий. Скрытая NavigationLink(isActive:)
        // при быстром «назад» и новом касании оставляла пустую страницу.
        .sheet(isPresented: $isShowingPeriodPicker) {
            AnalyticsPeriodPickerSheet(
                scale: selectedScale,
                current: report.snapshot.page.startDate,
                earliestYear: earliestYear
            ) { date in
                withAnimation(.snappy(duration: 0.3)) {
                    pageAnchorDate = snappedAnchorDate(clampAnchorDate(date), scale: selectedScale)
                }
            }
        }
        .navigationDestination(item: $categoryListTarget) { target in
            TransactionListByCategoryView(
                categoryTitle: target.category,
                subcategoryTitle: target.subcategory,
                scope: report.scope
            )
        }
        .navigationDestination(item: $categoryNavigationTarget) { categoryTitle in
            TransactionListByCategoryView(
                categoryTitle: categoryTitle,
                scope: report.scope
            )
        }
        .onAppear {
            guard !didInitializeAnchor else { return }
            didInitializeAnchor = true
            pageAnchorDate = latestAllowedAnchorDate
        }
        .onChange(of: selectedMode) { _, newMode in
            // При переключении в режим Tags, автоматически выбираем первую метку
            if newMode == .tags {
                if selectedTag == nil {
                    selectedTag = tags.first
                }
                // Устанавливаем anchor на начало периода метки
                if let tag = selectedTag, let start = tag.startDate {
                    pageAnchorDate = start
                }
            }
        }
        .onChange(of: selectedTag) { _, newTag in
            tagGranularityOverride = nil
            excludedTagCategories = []
            
            // При смене метки обновляем anchor date
            if selectedMode == .tags, let tag = newTag, let start = tag.startDate {
                pageAnchorDate = start
            }
        }
    }

    // MARK: - Top
    
    // Иконка-тумблер в правом верхнем углу: переключает экран между
    // режимами времени и меток (заменяет прежний сегмент Time/Tags).
    private var tagToggleButton: some View {
        Button {
            withAnimation {
                selectedMode = selectedMode == .tags ? .time : .tags
            }
        } label: {
            Image(systemName: selectedMode == .tags ? "tag.fill" : "tag")
        }
        .accessibilityLabel(selectedMode == .tags ? "Закрыть метки" : "Метки")
    }
    
    /// График и разбивки — общие для режимов времени и меток.
    @ViewBuilder
    private func breakdownSections(_ report: Report) -> some View {
        dynamicsSection(report)
        categorySection(report)
        merchantSection(report)
    }

    // MARK: - Tags mode

    private func tagColor(_ tag: TransactionTag) -> Color {
        tag.colorHex.flatMap { Color(hex: $0) } ?? .accentColor
    }

    /// Горизонтальная лента меток: переключение в одно касание.
    @ViewBuilder
    private var tagSelector: some View {
        if tags.isEmpty {
            tagsEmptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tags) { tag in
                            tagChip(tag)
                                .id(tag.persistentModelID)
                        }

                        NavigationLink {
                            TagsManagementView()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, height: 34)
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Управление метками")

                        // Сравнение двух меток — рядом с лентой, чтобы не искать его в карточке.
                        if tags.count > 1 {
                            NavigationLink {
                                TripComparisonView(initialTagName: selectedTag?.name)
                            } label: {
                                Label("Сравнить", systemImage: "rectangle.split.2x1")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
                .onAppear {
                    if let id = selectedTag?.persistentModelID {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private func tagChip(_ tag: TransactionTag) -> some View {
        let isSelected = selectedTag?.persistentModelID == tag.persistentModelID
        let color = tagColor(tag)

        return Button {
            withAnimation(.snappy(duration: 0.25)) {
                selectedTag = tag
            }
        } label: {
            HStack(spacing: 6) {
                TagIconView(icon: tag.icon, colorHex: tag.colorHex, size: 26)
                Text(tag.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? color.opacity(0.16) : Color(.secondarySystemGroupedBackground)))
            .overlay(Capsule().strokeBorder(isSelected ? color.opacity(0.55) : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var tagsEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tag")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.secondary)

            Text("Пока нет меток")
                .font(.headline)

            Text("Метки собирают траты поездки, проекта или события — здесь появится их аналитика.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            NavigationLink {
                TagsManagementView()
            } label: {
                Label("Создать метку", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// Карточка выбранной метки: иконка, период, сумма и ключевые цифры.
    private func tagHeroCard(_ tag: TransactionTag, report: Report) -> some View {
        let snapshot = report.snapshot
        let color = tagColor(tag)
        // Дни — дни пребывания (заранее купленный билет не растягивает поездку).
        // Среднее в день — только по датам пребывания (до сегодня): траты в эти
        // дни ÷ эти дни. Билет, купленный за месяц, среднее не размывает.
        let trip = report.tripStats
        let days = trip?.stayDays ?? tagPeriodDays(snapshot)
        let periodDays = tagPeriodDays(snapshot)
        let perDay = trip?.perDayOnSite ?? (periodDays > 0 ? snapshot.totalExpensesRub / Double(periodDays) : 0)

        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                TagIconView(icon: tag.icon, colorHex: tag.colorHex, size: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text(tag.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)

                    Text(tagPeriodLine(for: tag, snapshot: snapshot))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 4)

                if tag.contains(date: .now) {
                    Text("Сейчас")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(color.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("ПОТРАЧЕНО ВСЕГО")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                heroAmount(snapshot.totalExpensesRub)
            }

            if let trip, trip.beforeRub >= 0.5 {
                Text("Включая \(TagFormatting.rub(trip.beforeRub)) до поездки — билеты и брони")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !excludedTagCategories.isEmpty {
                excludedCategoriesNote
            }

            HStack(spacing: 8) {
                AnalyticsMetricTile(value: "\(snapshot.expenseCount)", title: operationsWord(snapshot.expenseCount))
                AnalyticsMetricTile(value: TagFormatting.rub(perDay), title: "в среднем в день")
                AnalyticsMetricTile(value: "\(days)", title: daysWord(days))
            }

            let pendingCount = allTransactions.reduce(0) { $0 + ($1.isTagPending(tag.name) ? 1 : 0) }
            if pendingCount > 0 {
                NavigationLink {
                    TagReviewView(tag: tag)
                } label: {
                    reviewLinkLabel(count: pendingCount)
                }
                .buttonStyle(.plain)
            }

            NavigationLink {
                TransactionListByKindView(
                    kind: .expense,
                    scope: report.scope
                )
            } label: {
                heroLinkLabel("Все расходы по метке", color: color)
            }
            .buttonStyle(.plain)

            if tags.count > 1 {
                NavigationLink {
                    TripComparisonView(initialTagName: tag.name)
                } label: {
                    heroLinkLabel("Сравнить с другой поездкой", color: color)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(heroBackground(color))
    }

    /// Переключатель интервала графика метки: Дни / Недели / Месяцы.
    @ViewBuilder
    private func tagGranularityPicker(_ report: Report) -> some View {
        let options = report.availableTagGranularities
        if options.count > 1, let current = report.tagGranularity {
            Picker(
                "Интервал",
                selection: Binding(
                    get: { current },
                    set: { newValue in
                        withAnimation(.snappy(duration: 0.25)) {
                            tagGranularityOverride = newValue
                        }
                    }
                )
            ) {
                ForEach(options, id: \.self) { option in
                    Text(option.shortTitle).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    /// Явный период метки, а без него — фактический диапазон её операций.
    private func tagPeriodLine(for tag: TransactionTag, snapshot: AnalyticsSnapshot) -> String {
        if let period = TagFormatting.period(of: tag) {
            return period
        }
        return snapshot.page.binCount > 0 ? snapshot.page.displayTitle : "Пока нет операций"
    }

    private func daysWord(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "день" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "дня" }
        return "дней"
    }

    /// Сколько дней в эффективном периоде метки (до сегодня включительно).
    private func tagPeriodDays(_ snapshot: AnalyticsSnapshot) -> Int {
        let page = snapshot.page
        guard page.binCount > 0 else { return 0 }
        let days = Calendar.current.dateComponents([.day], from: page.startDate, to: page.endDateExclusive).day ?? 0
        return max(days, 1)
    }

    // MARK: - Hero

    /// Шапка периода: переключение страниц, итог, тренд к прошлому периоду
    /// и ключевые цифры.
    private func periodHeroCard(_ report: Report) -> some View {
        let snapshot = report.snapshot
        let isYear = selectedScale == .year

        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                periodArrow("chevron.left", isEnabled: true, action: moveToPreviousPeriod)
                    .accessibilityLabel("Предыдущий период")

                Spacer(minLength: 0)

                // Название периода — кнопка выбора месяца (или года).
                Button {
                    isShowingPeriodPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Text(snapshot.page.displayTitle)
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .contentTransition(.opacity)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Выбрать месяц и год")

                Spacer(minLength: 0)

                periodArrow("chevron.right", isEnabled: canMoveToNextPeriod, action: moveToNextPeriod)
                    .accessibilityLabel("Следующий период")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("ПОТРАЧЕНО")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                heroAmount(snapshot.totalExpensesRub)

                if let delta = trendDeltaFraction(report), abs(delta) >= 0.005 {
                    HStack(spacing: 6) {
                        AnalyticsTrendBadge(delta: delta)
                        Text(trendCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .transition(.opacity)
                }
            }

            HStack(spacing: 8) {
                AnalyticsMetricTile(
                    value: "\(snapshot.expenseCount)",
                    title: operationsWord(snapshot.expenseCount)
                )
                AnalyticsMetricTile(
                    value: TagFormatting.rub(snapshot.averageExpensePerBin),
                    title: isYear ? "в месяц" : "в день"
                )
                AnalyticsMetricTile(
                    value: snapshot.peakChartPoint.flatMap { $0.total > 0 ? TagFormatting.rub($0.total) : nil } ?? "—",
                    title: "максимум"
                )
            }

            if isReconciliationVisible, let note = report.coverageNote {
                HStack(alignment: .top, spacing: 8) {
                    Label(note, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button {
                        withAnimation { isReconciliationVisible = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Скрыть статус сверки")
                }
            }

            NavigationLink {
                TransactionListByKindView(
                    kind: .expense,
                    scope: report.scope
                )
            } label: {
                heroLinkLabel("Все расходы за период", color: .red)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(heroBackground(.red))
        .animation(.snappy(duration: 0.25), value: snapshot.page.startDate)
    }

    private func periodArrow(_ systemImage: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.35))
                .frame(width: 34, height: 34)
                .background(Color(.tertiarySystemFill), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    /// Крупная сумма: рубли жирно, копейки и знак — мельче и светлее.
    private func heroAmount(_ value: Double) -> some View {
        let text = formattedRubAmount(value)
        let parts = text.split(separator: ",", maxSplits: 1).map(String.init)
        let whole = parts.first ?? text
        let fraction = parts.count > 1 ? "," + parts[1] : ""

        return (
            Text(whole)
                .font(.system(size: 40, weight: .bold, design: .rounded))
            + Text(fraction)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        )
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .contentTransition(.numericText(value: value))
    }

    private func heroLinkLabel(_ title: String, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    /// «На рассмотрении: N» — расходы за даты поездки не в её валюте, ждут решения.
    private func reviewLinkLabel(count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.orange)
            Text("На рассмотрении: \(count)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Text("Разобрать")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    private func heroBackground(_ color: Color) -> some View {
        AnalyticsHeroBackground(color: color)
    }

    private var trendCaption: String {
        switch selectedScale {
        case .month: return "в день к прошлому месяцу"
        case .year: return "в месяц к прошлому году"
        }
    }

    private func operationsWord(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "операция" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "операции" }
        return "операций"
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, 4)
    }

    // MARK: - Comparison

    @ViewBuilder
    private func comparisonSection(_ report: Report) -> some View {
        if let comparison = report.comparison {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("Что изменилось")
                AnalyticsComparisonCard(
                    comparison: comparison,
                    categoryItem: { categoryItem(for: $0) }
                )
            }
        }
    }

    // MARK: - Expense chart

    /// «Динамика»: траты по времени одним разделом. Справа от заголовка —
    /// вид, как у категорий: график, календарь по дням (в году — плитки
    /// месяцев) или строки недель.
    private func dynamicsSection(_ report: Report) -> some View {
        let snapshot = report.snapshot
        let hasData = !snapshot.chartPoints.isEmpty

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Динамика")
                Spacer()
                if hasData {
                    Picker("Вид", selection: $dynamicsView.animation(.snappy(duration: 0.25))) {
                        ForEach(DynamicsView.allCases) { view in
                            Image(systemName: view.iconName(showsMonths: calendarShowsMonths(report)))
                                .accessibilityLabel(view.title(showsMonths: calendarShowsMonths(report)))
                                .tag(view)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }

            if !hasData {
                emptyText("Нет расходов для выбранного периода")
                    .analyticsCard()
            } else {
                switch dynamicsView {
                case .chart:
                    chartCard(report)
                case .calendar, .weeks:
                    VStack(alignment: .leading, spacing: 14) {
                        dynamicsAverage(report)
                        dynamicsBreakdown(report)
                    }
                    .analyticsCard(padding: 12)
                }
            }
        }
    }

    /// В году и у долгой метки календарь — это плитки месяцев.
    private func calendarShowsMonths(_ report: Report) -> Bool {
        selectedMode == .time ? selectedScale == .year : report.tagGranularity == .monthly
    }

    /// Среднее в день у метки — только по датам пребывания (как в карточке метки):
    /// билет, купленный за месяц, его не размывает. Для недель и месяцев не нужно.
    private func tagOnSiteAverage(_ report: Report) -> Double? {
        guard selectedMode == .tags, report.tagGranularity == .daily else { return nil }
        return report.tripStats?.perDayOnSite
    }

    /// Среднее над календарём и неделями — как над графиком.
    private func dynamicsAverage(_ report: Report) -> some View {
        let snapshot = report.snapshot
        let onSite = tagOnSiteAverage(report)
        let average = onSite ?? snapshot.averageExpensePerBin
        // Среднее по дням пребывания — подпись с датами метки, а не с днями покупки билетов.
        let subtitle = onSite != nil && selectedTag != nil
            ? tagPeriodLine(for: selectedTag!, snapshot: snapshot)
            : snapshot.page.displayTitle
        let title = selectedMode == .time
            ? selectedScale.averageTitle
            : (report.tagGranularity?.averageTitle ?? "СРЕДНЕЕ")
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(TagFormatting.rub(average))
                .font(.title.weight(.bold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    @ViewBuilder
    private func dynamicsBreakdown(_ report: Report) -> some View {
        let snapshot = report.snapshot
        let page = snapshot.page
        switch (selectedMode, dynamicsView) {
        case (.time, .weeks):
            weekRows(
                report.timeWeeks,
                periodStart: page.startDate,
                periodEnd: page.endDateExclusive,
                dailyTotals: report.tagDailyTotals,
                scope: timeWeekScope
            )
        case (.time, _):
            if selectedScale == .year {
                monthTiles(snapshot, tag: nil)
            } else {
                dailyCalendar(snapshot)
            }
        case (.tags, .weeks):
            if let tag = selectedTag {
                weekRows(
                    snapshot.chartPoints,
                    periodStart: page.startDate,
                    periodEnd: page.endDateExclusive,
                    dailyTotals: report.tagDailyTotals,
                    scope: { week in
                        tagBinScope(
                            for: AnalyticsTimeTotal(id: week.id, date: week.date, title: week.title, total: week.total),
                            tag: tag,
                            granularity: .weekly
                        )
                    }
                )
            }
        case (.tags, _):
            if let tag = selectedTag {
                if report.tagGranularity == .monthly {
                    monthTiles(snapshot, tag: tag)
                } else {
                    dailyCalendar(snapshot, tag: tag)
                }
            }
        }
    }

    /// Вид «график»: вся история лентой (время) или столбики периода метки.
    private func chartCard(_ report: Report) -> some View {
        let snapshot = report.snapshot

        return VStack(alignment: .leading, spacing: 14) {
                if selectedMode == .tags {
                    tagGranularityPicker(report)
                }

                if let timeline = report.timeline {
                    // Вся история одной лентой: листается пальцем, как в «Здоровье»,
                    // и доводится до границы недели / месяца / года.
                    ExpenseBarChart(
                        bars: timeline.bars,
                        domain: timeline.domain,
                        averageTitle: selectedScale.averageTitle,
                        timeline: ExpenseChartTimeline(
                            scale: selectedScale,
                            pageStart: snapshot.page.startDate,
                            onPageSettled: settlePage(at:)
                        )
                    )
                    .id(timelineChartIdentity(snapshot.page))
                } else if let first = snapshot.chartPoints.first {
                    let points = snapshot.chartPoints
                    let pageEnd = snapshot.page.endDateExclusive
                    let bars = points.enumerated().map { index, point in
                        ExpenseBar(
                            start: point.date,
                            end: index + 1 < points.count ? points[index + 1].date : pageEnd,
                            total: point.total,
                            title: point.title
                        )
                    }
                    ExpenseBarChart(
                        bars: bars,
                        domain: first.date..<pageEnd,
                        averageTitle: report.tagGranularity?.averageTitle ?? "СРЕДНЕЕ",
                        rangeTitle: tagOnSiteAverage(report) != nil && selectedTag != nil
                            ? tagPeriodLine(for: selectedTag!, snapshot: snapshot)
                            : snapshot.page.displayTitle,
                        averageOverride: tagOnSiteAverage(report),
                        axisLabels: points.map(\.axisLabel),
                        tint: selectedTag.map(tagColor) ?? .red
                    )
                    .id(tagChartIdentity(report))
                } else {
                    emptyText("Нет расходов для выбранного периода")
                }
        }
        .analyticsCard()
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }

    // MARK: - Lower sections

    /// Недели Пн–Вс внутри периода (крайние обрезаны по его границам), до сегодня.
    private static func weeks(in page: AnalyticsPeriodPage, dailyExpense: [Date: Double]) -> [AnalyticsChartPoint] {
        let calendar = TagAnalyticsBuilder.weekCalendar
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        let end = min(page.endDateExclusive, tomorrow)
        var result: [AnalyticsChartPoint] = []
        var current = page.startDate
        while current < end {
            let weekEnd = min(
                calendar.dateInterval(of: .weekOfYear, for: current)?.end
                    ?? calendar.date(byAdding: .day, value: 7, to: current) ?? end,
                page.endDateExclusive
            )
            var total = 0.0
            var day = current
            while day < weekEnd {
                total += dailyExpense[day] ?? 0
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? weekEnd
            }
            let lastDay = calendar.date(byAdding: .day, value: -1, to: weekEnd) ?? current
            result.append(AnalyticsChartPoint(
                id: "week-\(current.timeIntervalSince1970)",
                index: result.count,
                date: current,
                axisLabel: "",
                title: "\(AnalyticsDateFormat.dayMonth.string(from: current))–\(AnalyticsDateFormat.dayMonth.string(from: lastDay))",
                total: total,
                showsGridline: false
            ))
            current = weekEnd
        }
        return result
    }

    /// Операции недели в режиме времени — с учётом фильтра.
    private func timeWeekScope(_ week: AnalyticsChartPoint) -> AnalyticsScope {
        let calendar = TagAnalyticsBuilder.weekCalendar
        let start = week.date
        let end = calendar.dateInterval(of: .weekOfYear, for: start)?.end
            ?? calendar.date(byAdding: .day, value: 7, to: start) ?? start
        let matches = filterMatches
        return AnalyticsScope(
            title: week.title,
            matches: { tx in tx.date >= start && tx.date < end && matches(tx) },
            containsDate: { date in date >= start && date < end }
        )
    }

    // Неделя и месяц: сетка-календарь с суммой по дням и подсветкой по интенсивности трат.
    /// `tag` задан в режиме меток: клетка открывает только траты с меткой,
    /// а если период захватывает несколько месяцев, первое число подписано месяцем.
    private func dailyCalendar(_ snapshot: AnalyticsSnapshot, tag: TransactionTag? = nil) -> some View {
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "ru_RU")

        let points = snapshot.chartPoints
        let maxTotal = max(points.map(\.total).max() ?? 0, 1)
        let leadingBlanks = points.first.map { first in
            (calendar.component(.weekday, from: first.date) - calendar.firstWeekday + 7) % 7
        } ?? 0
        let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 7)
        let spansMonths: Bool = {
            guard tag != nil, let first = points.first, let last = points.last else { return false }
            return !calendar.isDate(first.date, equalTo: last.date, toGranularity: .month)
        }()

        return VStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(orderedWeekdaySymbols(calendar), id: \.self) { symbol in
                    Text(symbol)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(0..<leadingBlanks, id: \.self) { _ in
                    Color.clear.frame(height: 48)
                }

                ForEach(points) { point in
                    monthDayCell(
                        point,
                        maxTotal: maxTotal,
                        calendar: calendar,
                        tag: tag,
                        showsMonth: spansMonths && (
                            point.id == points.first?.id ||
                            calendar.component(.day, from: point.date) == 1
                        )
                    )
                }
            }
        }
    }

    private func monthDayCell(
        _ point: AnalyticsChartPoint,
        maxTotal: Double,
        calendar: Calendar,
        tag: TransactionTag? = nil,
        showsMonth: Bool = false
    ) -> some View {
        let day = calendar.component(.day, from: point.date)
        let dayLabel: String = {
            guard showsMonth else { return "\(day)" }
            let month = AnalyticsDateFormat.monthShort.string(from: point.date)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return "\(day) \(month)"
        }()
        let hasSpend = point.total > 0
        let intensity = hasSpend ? min(point.total / maxTotal, 1) : 0
        let isToday = calendar.isDateInToday(point.date)
        let isFuture = point.date > .now
        let background = hasSpend
            ? Color.red.opacity(0.10 + 0.45 * intensity)
            : Color(.tertiarySystemFill).opacity(0.5)

        return NavigationLink {
            if let tag {
                TransactionListByKindView(
                    kind: .expense,
                    scope: tagBinScope(
                        for: AnalyticsTimeTotal(id: point.id, date: point.date, title: point.title, total: point.total),
                        tag: tag,
                        granularity: .daily
                    )
                )
            } else {
                TransactionListByDateView(date: point.date)
            }
        } label: {
            VStack(spacing: 2) {
                Text(dayLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(intensity > 0.6 ? Color.white : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Text(hasSpend ? dayCellAmount(point.total) : " ")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(intensity > 0.6 ? Color.white.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if isToday {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.red, lineWidth: 1.5)
                }
            }
            .opacity(isFuture ? 0.4 : 1)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Weeks & months

    private static let weekLabelWidth: CGFloat = 78
    private static let weekAmountWidth: CGFloat = 64

    /// Недели метки: строка на неделю — даты, семь клеток Пн–Вс
    /// с подсветкой по тратам дня и сумма за неделю.
    /// Строки недель: подпись, клетки Пн–Вс по интенсивности трат и сумма.
    private func weekRows(
        _ weeks: [AnalyticsChartPoint],
        periodStart: Date,
        periodEnd: Date,
        dailyTotals: [Date: Double],
        scope: @escaping (AnalyticsChartPoint) -> AnalyticsScope
    ) -> some View {
        let calendar = TagAnalyticsBuilder.weekCalendar
        let maxDay = max(weeks.isEmpty ? 0 : dailyTotals.filter { $0.key >= periodStart && $0.key < periodEnd }.values.max() ?? 0, 1)
        let maxWeek = weeks.map(\.total).max() ?? 0

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Color.clear.frame(width: Self.weekLabelWidth, height: 1)
                HStack(spacing: 3) {
                    ForEach(orderedWeekdaySymbols(calendar), id: \.self) { symbol in
                        Text(symbol)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                Color.clear.frame(width: Self.weekAmountWidth, height: 1)
            }

            ForEach(weeks) { week in
                NavigationLink {
                    TransactionListByKindView(kind: .expense, scope: scope(week))
                } label: {
                    weekRow(
                        week,
                        periodStart: periodStart,
                        periodEnd: periodEnd,
                        dailyTotals: dailyTotals,
                        maxDay: maxDay,
                        isPeak: week.total > 0 && week.total == maxWeek,
                        calendar: calendar
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func weekRow(
        _ week: AnalyticsChartPoint,
        periodStart: Date,
        periodEnd: Date,
        dailyTotals: [Date: Double],
        maxDay: Double,
        isPeak: Bool,
        calendar: Calendar
    ) -> some View {
        let weekInterval = calendar.dateInterval(of: .weekOfYear, for: week.date)
        let weekStart = weekInterval?.start ?? week.date
        let weekEnd = min(weekInterval?.end ?? week.date, periodEnd)
        let lastDay = calendar.date(byAdding: .day, value: -1, to: weekEnd) ?? week.date
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }

        return HStack(spacing: 8) {
            Text(weekRangeLabel(from: week.date, to: lastDay, calendar: calendar))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(week.total > 0 ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: Self.weekLabelWidth, alignment: .leading)

            HStack(spacing: 3) {
                ForEach(days, id: \.self) { day in
                    let inPeriod = day >= periodStart && day < periodEnd
                    let total = dailyTotals[calendar.startOfDay(for: day)] ?? 0
                    let intensity = total > 0 ? min(total / maxDay, 1) : 0
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            !inPeriod ? Color.clear
                                : total > 0 ? Color.red.opacity(0.12 + 0.6 * intensity)
                                : Color(.tertiarySystemFill).opacity(0.6)
                        )
                        .overlay {
                            if !inPeriod {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color(.tertiarySystemFill), lineWidth: 1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                }
            }

            Text(week.total > 0 ? weekAmount(week.total) : "—")
                .font(.footnote.weight(isPeak ? .bold : .semibold))
                .monospacedDigit()
                .foregroundStyle(week.total > 0 ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: Self.weekAmountWidth, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// «3–9 нояб» или «27 окт – 2 нояб».
    private func weekRangeLabel(from start: Date, to end: Date, calendar: Calendar) -> String {
        let startDay = calendar.component(.day, from: start)
        let endDay = calendar.component(.day, from: end)
        let endMonth = shortMonth(end)
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(startDay) \(endMonth)"
        }
        if calendar.isDate(start, equalTo: end, toGranularity: .month) {
            return "\(startDay)–\(endDay) \(endMonth)"
        }
        // Через границу месяцев — трёхбуквенные месяцы, чтобы влезло в колонку.
        return "\(startDay) \(shortMonth(start).prefix(3))–\(endDay) \(endMonth.prefix(3))"
    }

    private func shortMonth(_ date: Date) -> String {
        AnalyticsDateFormat.monthShort.string(from: date)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private func weekAmount(_ value: Double) -> String {
        value < 1_000 ? "\(Int(value.rounded())) ₽" : "\(ExpenseChartFormat.compact(value)) ₽"
    }

    private static let standaloneMonthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "LLLL"
        return formatter
    }()

    /// Месяцы (метка или год): плитки по три в ряд, цвет — доля от самого дорогого.
    /// `tag` задан — плитка открывает траты метки за месяц, иначе все расходы месяца.
    private func monthTiles(_ snapshot: AnalyticsSnapshot, tag: TransactionTag?) -> some View {
        let calendar = Calendar.current
        let points = snapshot.chartPoints
        let maxTotal = max(points.map(\.total).max() ?? 0, 1)
        let years = Set(points.map { calendar.component(.year, from: $0.date) })
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(points) { point in
                NavigationLink {
                    if let tag {
                        TransactionListByKindView(
                            kind: .expense,
                            scope: tagBinScope(
                                for: AnalyticsTimeTotal(id: point.id, date: point.date, title: point.title, total: point.total),
                                tag: tag,
                                granularity: .monthly
                            )
                        )
                    } else {
                        TransactionListByKindView(kind: .expense, scope: monthScope(for: point.date))
                    }
                } label: {
                    monthTile(point, maxTotal: maxTotal, showsYear: years.count > 1, calendar: calendar)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func monthTile(
        _ point: AnalyticsChartPoint,
        maxTotal: Double,
        showsYear: Bool,
        calendar: Calendar
    ) -> some View {
        let hasSpend = point.total > 0
        let intensity = hasSpend ? min(point.total / maxTotal, 1) : 0
        let isCurrent = calendar.isDate(point.date, equalTo: .now, toGranularity: .month)
        let isFuture = point.date > .now
        let onDark = intensity > 0.6
        var name = Self.standaloneMonthFormatter.string(from: point.date).capitalized
        if showsYear {
            name += " ’\(calendar.component(.year, from: point.date) % 100)"
        }
        let background = hasSpend
            ? Color.red.opacity(0.10 + 0.45 * intensity)
            : Color(.tertiarySystemFill).opacity(0.5)

        return VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(onDark ? Color.white : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(hasSpend ? weekAmount(point.total) : " ")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(onDark ? Color.white.opacity(0.9) : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .frame(height: 58)
        .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red, lineWidth: 1.5)
            }
        }
        .opacity(isFuture ? 0.4 : 1)
    }

    /// Сумма в клетке: до тысячи — целым числом, дальше — «12,5к».
    private func dayCellAmount(_ value: Double) -> String {
        value < 1_000 ? "\(Int(value.rounded()))" : ExpenseChartFormat.compact(value)
    }

    // Короткие названия дней недели в порядке от firstWeekday (Пн … Вс для ru).
    private func orderedWeekdaySymbols(_ calendar: Calendar) -> [String] {
        let symbols = calendar.shortWeekdaySymbols.map { $0.capitalized }
        let shift = calendar.firstWeekday - 1
        guard shift > 0 else { return symbols }
        return Array(symbols[shift...] + symbols[..<shift])
    }

    /// Создаёт скоуп для конкретного бина (день/неделя/месяц) в режиме Tags.
    private func tagBinScope(
        for item: AnalyticsTimeTotal,
        tag: TransactionTag,
        granularity: TagBinGranularity?
    ) -> AnalyticsScope {
        let calendar = Calendar.current
        let tagName = tag.name
        let binStart = item.date

        let binEndExclusive: Date
        switch granularity {
        case .daily, nil:
            binEndExclusive = calendar.date(byAdding: .day, value: 1, to: binStart) ?? binStart
        case .weekly:
            binEndExclusive = TagAnalyticsBuilder.weekCalendar.dateInterval(of: .weekOfYear, for: binStart)?.end
                ?? calendar.date(byAdding: .day, value: 7, to: binStart)
                ?? binStart
        case .monthly:
            binEndExclusive = calendar.dateInterval(of: .month, for: binStart)?.end
                ?? calendar.date(byAdding: .month, value: 1, to: binStart)
                ?? binStart
        }

        return AnalyticsScope(
            title: item.title,
            matches: { tx in
                tx.hasTag(tagName) &&
                tx.date >= binStart &&
                tx.date < binEndExclusive
            },
            containsDate: { date in
                date >= binStart && date < binEndExclusive
            }
        )
    }

    // MARK: - Categories

    /// «Без: Самолёт, Такси» — напоминание под суммой, что часть трат не учтена; касание возвращает всё.
    private var excludedCategoriesNote: some View {
        let names = excludedTagCategories
            .map { $0.components(separatedBy: Self.categoryKeySeparator).last ?? $0 }
            .sorted()
            .joined(separator: ", ")

        return Button {
            withAnimation(.snappy(duration: 0.25)) { excludedTagCategories = [] }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                Text("Без: \(names)")
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill).opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Категории: график выбранного вида и список с подкатегориями.
    private func categorySection(_ report: Report) -> some View {
        let snapshot = report.snapshot
        // У метки список показывает и исключённые категории (с пустой галочкой).
        let isFilterable = selectedMode == .tags && selectedTag != nil
        let listTotals = report.allCategoryTotals.isEmpty ? snapshot.categoryTotals : report.allCategoryTotals

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Категории")

                Spacer()

                // Вид графика: полосы, кольцо или лента — запоминается.
                if !snapshot.categoryTotals.isEmpty {
                    Picker("Вид графика", selection: $categoryChartStyle.animation(.snappy(duration: 0.25))) {
                        ForEach(CategoryChartStyle.allCases) { style in
                            Image(systemName: style.iconName)
                                .accessibilityLabel(style.title)
                                .tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }

            if snapshot.categoryTotals.isEmpty && !(isFilterable && !listTotals.isEmpty) {
                emptyText("Нет данных для выбранного периода")
                    .analyticsCard()
            } else {
                if snapshot.categoryTotals.isEmpty {
                    emptyText("Все категории исключены")
                        .analyticsCard()
                } else {
                switch categoryChartStyle {
                case .bars:
                    CategoryBarsChart(
                        totals: snapshot.categoryTotals,
                        totalExpenses: snapshot.totalExpensesRub,
                        colors: categoryColors(for: snapshot.categoryTotals),
                        onOpenCategory: { categoryNavigationTarget = $0 }
                    )
                case .donut:
                    categoryDonutChart(snapshot)
                case .strip:
                    categoryStripChart(snapshot)
                }

                }

                categoryList(
                    listTotals,
                    totalExpenses: listTotals.reduce(0) { $0 + $1.total },
                    scope: report.scope,
                    isFilterable: isFilterable
                )
            }
        }
    }

    private func categoryList(
        _ totals: [AnalyticsCategoryTotal],
        totalExpenses: Double,
        scope: AnalyticsScope,
        isFilterable: Bool
    ) -> some View {
        let maxTotal = totals.map(\.total).max() ?? 0

        return SettingsCard {
            ForEach(Array(totals.sorted { $0.total > $1.total }.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    SettingsDivider()
                }
                categoryRow(
                    item,
                    maxTotal: maxTotal,
                    share: item.share(of: totalExpenses),
                    scope: scope,
                    isFilterable: isFilterable
                )
            }
        }
    }

    // MARK: Исключение смахиванием

    private func toggleCategory(_ item: AnalyticsCategoryTotal) {
        withAnimation(.snappy(duration: 0.25)) {
            if excludedTagCategories.contains(item.category) {
                excludedTagCategories.remove(item.category)
            } else {
                excludedTagCategories.insert(item.category)
                for sub in item.subcategories {
                    excludedTagCategories.remove(Self.categoryKey(item.category, sub.name))
                }
            }
        }
    }

    private func toggleSubcategory(_ subcategory: AnalyticsSubcategoryTotal, in item: AnalyticsCategoryTotal) {
        withAnimation(.snappy(duration: 0.25)) {
            let key = Self.categoryKey(item.category, subcategory.name)
            if excludedTagCategories.contains(key) {
                excludedTagCategories.remove(key)
            } else {
                excludedTagCategories.insert(key)
                // Убрали все подкатегории — это то же, что убрать категорию.
                let allKeys = item.subcategories.map { Self.categoryKey(item.category, $0.name) }
                if allKeys.allSatisfy(excludedTagCategories.contains) {
                    excludedTagCategories.subtract(allKeys)
                    excludedTagCategories.insert(item.category)
                }
            }
        }
    }

    /// Строка категории. Категория с подкатегориями раскрывает их списком
    /// (свёрнуть — тапом по строке), остальные сразу ведут к операциям.
    /// - Parameter share: доля категории во всех расходах периода.
    @ViewBuilder
    private func categoryRow(
        _ item: AnalyticsCategoryTotal,
        maxTotal: Double,
        share: Double,
        scope: AnalyticsScope,
        isFilterable: Bool = false
    ) -> some View {
        let isExcluded = excludedTagCategories.contains(item.category)
        let isExpanded = !collapsedCategories.contains(item.category) && !isExcluded

        SwipeExcludeRow(
            isEnabled: isFilterable,
            isExcluded: isExcluded,
            onToggle: { toggleCategory(item) },
            lastSwipe: $lastRowSwipe
        ) {
            categoryRowBody(item, maxTotal: maxTotal, share: share, scope: scope, isExpanded: isExpanded)
        }

        if isExpanded && !item.subcategories.isEmpty {
            subcategoryRows(item, scope: scope, isFilterable: isFilterable)
        }
    }

    /// Строка категории без подкатегорий: сама строка, без раскрытого списка.
    @ViewBuilder
    private func categoryRowBody(
        _ item: AnalyticsCategoryTotal,
        maxTotal: Double,
        share: Double,
        scope: AnalyticsScope,
        isExpanded: Bool
    ) -> some View {
        if item.subcategories.isEmpty {
            Button {
                rowTap { categoryListTarget = CategoryListTarget(category: item.category) }
            } label: {
                categoryRowLabel(item, maxTotal: maxTotal, share: share, accessoryRotation: nil)
            }
            .buttonStyle(SettingsPressStyle())
        } else {
            Button {
                rowTap {
                    withAnimation(.snappy(duration: 0.25)) {
                        if isExpanded {
                            collapsedCategories.insert(item.category)
                        } else {
                            collapsedCategories.remove(item.category)
                        }
                    }
                }
            } label: {
                categoryRowLabel(item, maxTotal: maxTotal, share: share, accessoryRotation: isExpanded ? 180 : 0)
            }
            .buttonStyle(SettingsPressStyle())

        }
    }

    /// Раскрытые подкатегории и ссылка на все операции категории.
    private func subcategoryRows(_ item: AnalyticsCategoryTotal, scope: AnalyticsScope, isFilterable: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(item.subcategories) { subcategory in
                let isExcluded = excludedTagCategories.contains(Self.categoryKey(item.category, subcategory.name))
                SwipeExcludeRow(
                    isEnabled: isFilterable,
                    isExcluded: isExcluded,
                    onToggle: { toggleSubcategory(subcategory, in: item) },
                    lastSwipe: $lastRowSwipe
                ) {
                    Button {
                        rowTap { categoryListTarget = CategoryListTarget(category: item.category, subcategory: subcategory.name) }
                    } label: {
                        subcategoryRow(subcategory, in: item)
                    }
                    .buttonStyle(SettingsPressStyle())
                }
            }

            Button {
                categoryListTarget = CategoryListTarget(category: item.category)
            } label: {
                HStack(spacing: 4) {
                    Text("Все операции категории")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(categoryColor(item.category))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 62)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsPressStyle())
        }
        .padding(.bottom, 4)
    }

    /// - Parameter accessoryRotation: nil — шеврон перехода, иначе — раскрытия с поворотом.
    private func categoryRowLabel(
        _ item: AnalyticsCategoryTotal,
        maxTotal: Double,
        share categoryShare: Double,
        accessoryRotation: Double?
    ) -> some View {
        let color = categoryColor(item.category)
        let share = maxTotal > 0 ? max(item.total, 0) / maxTotal : 0

        return HStack(spacing: 14) {
            AnalyticsCategoryIcon(category: categoryItem(for: item.category))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.category)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(formattedRubAmount(item.total))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .fixedSize()
                }

                HStack(spacing: 8) {
                    AnalyticsShareBar(share: share, color: color)

                    Text("\(formattedPercent(categoryShare)) · \(item.count) шт.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }

            Image(systemName: accessoryRotation == nil ? "chevron.right" : "chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(accessoryRotation ?? 0))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func subcategoryRow(
        _ subcategory: AnalyticsSubcategoryTotal,
        in category: AnalyticsCategoryTotal,
        leading: CGFloat = 58
    ) -> some View {
        let share = category.total > 0 ? subcategory.total / category.total : 0

        return HStack(spacing: 10) {
            Text(subcategory.emoji ?? "•")
                .font(.callout)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(subcategory.name)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(formattedPercent(share)) · \(subcategory.count) шт.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            Text(formattedRubAmount(subcategory.total))
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .fixedSize()

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.leading, leading)
        .padding(.trailing, 16)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    // MARK: - Merchants

    private func merchantSection(_ report: Report) -> some View {
        let snapshot = report.snapshot

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Топ мест и сервисов")

            if snapshot.merchantTotals.isEmpty {
                emptyText("Нет расходов для выбранного периода")
                    .analyticsCard()
            } else {
                let maxTotal = snapshot.merchantTotals.map(\.total).max() ?? 0

                SettingsCard {
                    ForEach(Array(snapshot.merchantTotals.enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            SettingsDivider()
                        }

                        NavigationLink {
                            TransactionListByMerchantView(
                                merchantTitle: item.merchant,
                                scope: report.scope
                            )
                        } label: {
                            merchantRow(rank: index + 1, item: item, maxTotal: maxTotal)
                        }
                        .buttonStyle(SettingsPressStyle())
                    }
                }
            }
        }
    }

    /// Строка места: номер в рейтинге (первые три — на цветной плашке), сумма и доля.
    private func merchantRow(rank: Int, item: AnalyticsMerchantTotal, maxTotal: Double) -> some View {
        let isTop = rank <= 3
        let share = maxTotal > 0 ? max(item.total, 0) / maxTotal : 0

        return HStack(spacing: 14) {
            Text("\(rank)")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(isTop ? Color.white : Color.secondary)
                .frame(width: 32, height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isTop ? AnyShapeStyle(Color.orange.gradient) : AnyShapeStyle(Color(.tertiarySystemFill)))
                }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.merchant)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(formattedRubAmount(item.total))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .fixedSize()
                }

                AnalyticsShareBar(share: share, color: .orange)
            }

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: - Category charts

    /// Категории с положительной суммой — для кольца и ленты (доли не бывают отрицательными).
    private func positiveCategoryTotals(_ snapshot: AnalyticsSnapshot) -> [AnalyticsCategoryTotal] {
        snapshot.categoryTotals.filter { $0.total > 0 }
    }

    private func categoryColor(_ name: String) -> Color {
        categoryItem(for: name).flatMap { Color(hex: $0.colorHex) } ?? .gray
    }

    /// Цвета категорий для графиков, которые живут в отдельных видах.
    private func categoryColors(for items: [AnalyticsCategoryTotal]) -> [String: Color] {
        Dictionary(
            items.map { ($0.category, categoryColor($0.category)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // Кольцо: доли категорий, в центре — итог или выбранная категория.
    private func categoryDonutChart(_ snapshot: AnalyticsSnapshot) -> some View {
        let items = positiveCategoryTotals(snapshot)
        let total = items.reduce(0) { $0 + $1.total }

        return VStack(spacing: 16) {
            CategoryDonutChart(items: items, total: total, colors: categoryColors(for: items))

            categoryLegend(items, total: total)
        }
        .analyticsCard()
    }

    // Лента: одна полоса 100%, поделённая на категории, и легенда под ней.
    private func categoryStripChart(_ snapshot: AnalyticsSnapshot) -> some View {
        let items = positiveCategoryTotals(snapshot)
        let total = items.reduce(0) { $0 + $1.total }
        let gap: CGFloat = 2

        return VStack(alignment: .leading, spacing: 16) {
            GeometryReader { geometry in
                let available = max(geometry.size.width - gap * CGFloat(max(items.count - 1, 0)), 0)

                HStack(spacing: gap) {
                    ForEach(items) { item in
                        Rectangle()
                            .fill(categoryColor(item.category))
                            .frame(width: total > 0 ? max(available * CGFloat(item.total / total), 2) : 0)
                    }
                }
            }
            .frame(height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            categoryLegend(items, total: total)
        }
        .analyticsCard()
    }

    /// Легенда в две колонки: цвет, категория, доля. Тап — операции категории.
    /// Легенда в два столбца, читается сверху вниз: сначала левый столбец,
    /// потом правый (а не строками-зигзагом).
    private func categoryLegend(_ items: [AnalyticsCategoryTotal], total: Double) -> some View {
        let leftCount = (items.count + 1) / 2
        let columns = [Array(items.prefix(leftCount)), Array(items.dropFirst(leftCount))]

        return HStack(alignment: .top, spacing: 12) {
            ForEach(columns.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(columns[index]) { item in
                        legendRow(item, total: total)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private func legendRow(_ item: AnalyticsCategoryTotal, total: Double) -> some View {
        Button {
            categoryNavigationTarget = item.category
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(categoryColor(item.category))
                    .frame(width: 8, height: 8)

                Text(item.category)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(formattedPercent(total > 0 ? item.total / total : 0))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Chart paging

    private var latestAllowedAnchorDate: Date {
        AnalyticsSnapshotBuilder.makePage(for: selectedScale, anchorDate: .now).startDate
    }

    /// Смена масштаба: масштаб и дата страницы меняются вместе — отчёт строится
    /// один раз, а не дважды (раньше дату подгонял отдельный onChange).
    private func selectScale(_ scale: AnalyticsTimeScale) {
        guard scale != selectedScale else { return }
        let latest = AnalyticsSnapshotBuilder.makePage(for: scale, anchorDate: .now).startDate
        var anchor = pageAnchorDate
        if selectedScale == .year, scale == .month {
            // Из года — его последний месяц (у текущего года — текущий), а не январь.
            let yearPage = AnalyticsSnapshotBuilder.makePage(for: .year, anchorDate: pageAnchorDate)
            anchor = Calendar.current.date(byAdding: .day, value: -1, to: yearPage.endDateExclusive) ?? anchor
        }
        selectedScale = scale
        pageAnchorDate = snappedAnchorDate(min(anchor, latest), scale: scale)
    }

    /// График долистали до другой страницы — переключаем на неё весь экран.
    private func settlePage(at pageStart: Date) {
        let target = snappedAnchorDate(clampAnchorDate(pageStart), scale: selectedScale)
        let currentPage = AnalyticsSnapshotBuilder.makePage(for: selectedScale, anchorDate: pageAnchorDate)
        guard !currentPage.contains(target) else { return }
        pageAnchorDate = target
    }

    private func clampAnchorDate(_ date: Date) -> Date {
        min(date, latestAllowedAnchorDate)
    }

    private func snappedAnchorDate(_ date: Date, scale: AnalyticsTimeScale) -> Date {
        let calendar = Calendar.current

        switch scale {
        case .month:
            return calendar.startOfDay(for: date)

        case .year:
            return calendar.dateInterval(of: .month, for: date)?.start ?? date
        }
    }

    // MARK: - Period navigation

    private var canMoveToNextPeriod: Bool {
        let calendar = Calendar.current
        let nextAnchor: Date
        
        switch selectedScale {
        case .month:
            nextAnchor = calendar.date(byAdding: .month, value: 1, to: pageAnchorDate) ?? pageAnchorDate
        case .year:
            nextAnchor = calendar.date(byAdding: .year, value: 1, to: pageAnchorDate) ?? pageAnchorDate
        }
        
        return nextAnchor <= latestAllowedAnchorDate
    }

    private func moveToPreviousPeriod() {
        let calendar = Calendar.current
        
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            switch selectedScale {
            case .month:
                pageAnchorDate = calendar.date(byAdding: .month, value: -1, to: pageAnchorDate) ?? pageAnchorDate
            case .year:
                pageAnchorDate = calendar.date(byAdding: .year, value: -1, to: pageAnchorDate) ?? pageAnchorDate
            }
        }
    }

    private func moveToNextPeriod() {
        guard canMoveToNextPeriod else { return }
        
        let calendar = Calendar.current
        
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            switch selectedScale {
            case .month:
                pageAnchorDate = calendar.date(byAdding: .month, value: 1, to: pageAnchorDate) ?? pageAnchorDate
            case .year:
                pageAnchorDate = calendar.date(byAdding: .year, value: 1, to: pageAnchorDate) ?? pageAnchorDate
            }
            
            pageAnchorDate = clampAnchorDate(pageAnchorDate)
        }
    }

    // MARK: - Trend / insights helpers

    private func trendDeltaFraction(_ report: Report) -> Double? {
        guard let previous = report.previousSnapshot, previous.averageExpensePerBin > 0 else { return nil }
        return (report.snapshot.averageExpensePerBin - previous.averageExpensePerBin) / previous.averageExpensePerBin
    }

    private func formattedPercent(_ value: Double) -> String {
        AnalyticsFormat.percent(value)
    }

    private func categoryItem(for categoryName: String) -> ExpenseCategoryItem? {
        CategoryLookup.findCategory(named: categoryName, in: categories)
    }

    private func monthScope(for date: Date) -> AnalyticsScope {
        let interval = Calendar.current.dateInterval(of: .month, for: date)!
        return AnalyticsScope(
            title: monthYear(date),
            matches: { tx in tx.date >= interval.start && tx.date < interval.end },
            containsDate: { d in d >= interval.start && d < interval.end }
        )
    }

    private func monthYear(_ date: Date) -> String {
        AnalyticsFormat.monthYear(date)
    }

    private func formattedRubAmount(_ value: Double) -> String {
        AnalyticsFormat.rub(value)
    }
}

/// Вид «Динамики».
enum DynamicsView: String, CaseIterable, Identifiable {
    case chart
    /// Календарь по дням; в году и у долгой метки — плитки месяцев.
    case calendar
    case weeks

    var id: String { rawValue }

    func title(showsMonths: Bool) -> String {
        switch self {
        case .chart: return "График"
        case .calendar: return showsMonths ? "По месяцам" : "По дням"
        case .weeks: return "По неделям"
        }
    }

    func iconName(showsMonths: Bool) -> String {
        switch self {
        case .chart: return "chart.bar.fill"
        case .calendar: return showsMonths ? "square.grid.3x3.fill" : "calendar"
        case .weeks: return "list.bullet"
        }
    }
}

/// Варианты отображения графика по категориям.
enum CategoryChartStyle: String, CaseIterable, Identifiable {
    case bars
    case donut
    case strip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bars: return "Полосы"
        case .donut: return "Кольцо"
        case .strip: return "Лента"
        }
    }

    var iconName: String {
        switch self {
        case .bars: return "chart.bar.xaxis"
        case .donut: return "chart.pie.fill"
        case .strip: return "rectangle.split.3x1.fill"
        }
    }
}

// MARK: - Category charts with finger selection

/// Полосы категорий: ведёшь пальцем — полоса выделяется, короткое касание
/// открывает операции категории.
///
/// Выделение хранится здесь, а не в `AnalyticsView`: пока палец двигается,
/// перерисовывается только график, а не весь экран аналитики.
private struct CategoryBarsChart: View {
    let totals: [AnalyticsCategoryTotal]
    /// Все расходы периода — от них считаются доли у полос.
    let totalExpenses: Double
    let colors: [String: Color]
    let onOpenCategory: (String) -> Void

    @State private var selectedCategoryName: String?
    @State private var lastHapticCategoryName: String?

    var body: some View {
        Chart {
            ForEach(totals) { item in
                let isSelected = selectedCategoryName == item.category
                let color = colors[item.category] ?? .gray

                BarMark(
                    x: .value("Сумма", item.total),
                    y: .value("Категория", item.category),
                    height: .fixed(isSelected ? 26 : 18)
                )
                .foregroundStyle(isSelected ? color : color.opacity(0.72))
                .cornerRadius(isSelected ? 8 : 5)
                .annotation(position: .trailing) {
                    Text(AnalyticsFormat.percent(item.share(of: totalExpenses)))
                        .font(isSelected ? .caption.bold() : .caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(height: chartHeight)
        .chartXAxis {
            AxisMarks(position: .bottom)
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let name = value.as(String.self) {
                        let isSelected = selectedCategoryName == name
                        Text(name)
                            .font(isSelected ? .caption.bold() : .caption)
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let plotFrame = geometry[proxy.plotAreaFrame]
                                let yInPlot = value.location.y - plotFrame.origin.y

                                guard yInPlot >= 0, yInPlot <= proxy.plotAreaSize.height else {
                                    return
                                }

                                if let nearestCategoryName = nearestCategory(
                                    at: yInPlot,
                                    plotHeight: proxy.plotAreaSize.height
                                ) {
                                    if selectedCategoryName != nearestCategoryName {
                                        selectedCategoryName = nearestCategoryName

                                        if lastHapticCategoryName != nearestCategoryName {
                                            let generator = UIImpactFeedbackGenerator(style: .light)
                                            generator.impactOccurred(intensity: 0.7)
                                            lastHapticCategoryName = nearestCategoryName
                                        }
                                    }
                                }
                            }
                            .onEnded { value in
                                let totalTranslation = abs(value.translation.width) + abs(value.translation.height)

                                if totalTranslation < 10, let selectedCategoryName {
                                    onOpenCategory(selectedCategoryName)
                                }

                                selectedCategoryName = nil
                                lastHapticCategoryName = nil
                            }
                    )
            }
        }
        .analyticsCard()
        .animation(.smooth(duration: 0.25), value: selectedCategoryName)
    }

    private var chartHeight: CGFloat {
        let count = max(totals.count, 1)
        let base = CGFloat(count) * 44
        return min(max(base, 180), 420)
    }

    private func nearestCategory(at yInPlot: CGFloat, plotHeight: CGFloat) -> String? {
        guard !totals.isEmpty, plotHeight > 0 else { return nil }

        let rowHeight = plotHeight / CGFloat(totals.count)
        let rawIndex = Int((yInPlot / rowHeight).rounded(.down))
        let index = min(max(rawIndex, 0), totals.count - 1)

        return totals[index].category
    }
}

/// Кольцо долей категорий: палец на кольце показывает категорию в центре.
///
/// Выбор хранится здесь же: пока палец двигается, перерисовывается только кольцо.
private struct CategoryDonutChart: View {
    let items: [AnalyticsCategoryTotal]
    let total: Double
    let colors: [String: Color]

    /// Значение под пальцем (накопленная сумма).
    @State private var selectedValue: Double?

    var body: some View {
        let selected = selectedValue.flatMap { category(atCumulative: $0) }

        Chart(items) { item in
            let isSelected = selected?.category == item.category

            SectorMark(
                angle: .value("Сумма", item.total),
                innerRadius: .ratio(0.62),
                outerRadius: .ratio(isSelected ? 1 : 0.93),
                angularInset: 1.5
            )
            .cornerRadius(4)
            .foregroundStyle(colors[item.category] ?? .gray)
            .opacity(selected == nil || isSelected ? 1 : 0.35)
        }
        .chartAngleSelection(value: $selectedValue)
        .chartBackground { proxy in
            GeometryReader { geometry in
                if let plotFrame = proxy.plotFrame {
                    let frame = geometry[plotFrame]
                    VStack(spacing: 2) {
                        Text(selected?.category ?? "Всего")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Text(TagFormatting.rub(selected?.total ?? total))
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)

                        if let selected {
                            Text(AnalyticsFormat.percent(total > 0 ? selected.total / total : 0))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: frame.width * 0.55)
                    .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .frame(height: 240)
        .sensoryFeedback(.selection, trigger: selected?.category)
        .animation(.smooth(duration: 0.25), value: selected?.category)
    }

    private func category(atCumulative value: Double) -> AnalyticsCategoryTotal? {
        var accumulated = 0.0
        for item in items {
            accumulated += item.total
            if value <= accumulated {
                return item
            }
        }
        return items.last
    }
}

private extension AnalyticsCategoryTotal {
    /// Доля категории во всех расходах периода.
    func share(of totalExpenses: Double) -> Double {
        totalExpenses > 0 ? total / totalExpenses : 0
    }
}

/// Форматтеры аналитики создаются один раз: NumberFormatter и DateFormatter
/// дорогие, а суммы и доли форматируются в каждой строке на каждой отрисовке.
private enum AnalyticsFormat {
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

    private static let percentFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        return formatter
    }()

    private static let monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "LLL yyyy"
        return formatter
    }()

    /// «1 234,50 ₽».
    static func rub(_ value: Double) -> String {
        let number = rubFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
        return "\(number) ₽"
    }

    /// «12 %».
    static func percent(_ value: Double) -> String {
        percentFormatter.string(from: NSNumber(value: value)) ?? "\(Int(value * 100))%"
    }

    /// «Окт. 2026».
    static func monthYear(_ date: Date) -> String {
        monthYearFormatter.string(from: date).capitalized
    }
}
