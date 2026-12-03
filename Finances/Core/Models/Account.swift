//
//  Account.swift
//  Finances
//
//  Created by Андрей Матиенко on 30.03.2026.
//


import Foundation
import SwiftData

@Model
final class Account {
    var name: String
    var currencyCode: String
    var typeRaw: String
    var note: String?
    var isArchived: Bool
    var createdAt: Date
    /// Кредитный лимит карты; nil — не кредитка. Optional — старые счета не ломаются при миграции.
    var creditLimit: Double?
    /// Порядок счетов на экране «Счета» (перетаскиванием); nil — по умолчанию, по размеру остатка.
    var sortOrder: Int?

    init(
        name: String,
        currencyCode: String,
        typeRaw: String,
        note: String? = nil,
        isArchived: Bool = false,
        createdAt: Date = Date(),
        creditLimit: Double? = nil,
        sortOrder: Int? = nil
    ) {
        self.name = name
        self.currencyCode = currencyCode
        self.typeRaw = typeRaw
        self.note = note
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.creditLimit = creditLimit
        self.sortOrder = sortOrder
    }
}

extension Account {
    /// Кредитная карта с известным лимитом: баланс счёта — минус долг, а «доступно» — лимит минус долг.
    var hasCreditLimit: Bool { (creditLimit ?? 0) > 0 }

    var type: AccountType {
        get { AccountType(rawValue: typeRaw) ?? .cash }
        set { typeRaw = newValue.rawValue }
    }

    var displayTitle: String {
        "\(name) • \(currencyCode)"
    }
}

enum AccountType: String, CaseIterable, Identifiable {
    case cash
    case bankCard
    case bankAccount
    case savings
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cash: return "Наличные"
        case .bankCard: return "Карта"
        case .bankAccount: return "Банковский счет"
        case .savings: return "Накопления"
        case .other: return "Другое"
        }
    }

    var systemImage: String {
        switch self {
        case .cash: return "banknote"
        case .bankCard: return "creditcard"
        case .bankAccount: return "building.columns"
        case .savings: return "tray.full"
        case .other: return "square.stack"
        }
    }
}