import Foundation
import Combine

struct BudgetSuggestionBook: LedgerOnlineBook {
    typealias Write = BudgetSuggestionWrite
    static let path = "/budget/suggestions"
    static let title = "本月预算建议"

    struct Month: Decodable {
        let month: String
        let expenseCents: Int64
        let incomeExcludingRefundsCents: Int64
    }

    struct Category: Decodable {
        let categoryId: String
        let name: String
        let limitCents: Int64
    }

    struct Fixed: Decodable {
        let actualCents: Int64
        let pendingCents: Int64
        let ungeneratedCents: Int64
        let reviewCount: Int
    }

    struct Goal: Decodable {
        let dueDay: String
        let overdue: Bool
        let gapCents: Int64
        let months: Int64
        let monthlyCents: Int64?
    }

    enum Choice: String, Codable {
        case mean, median
        var title: String { self == .mean ? "按月均支出" : "按支出中位数" }
    }

    struct Option: Decodable, Equatable {
        let choice: Choice
        let referenceCents: Int64
        let totalCents: Int64
    }

    let userId: String
    let asOfDay: String
    let month: String
    let revision: String
    let budgetRevision: Int64
    let totalCents: Int64
    let payDay: Int?
    let categories: [Category]
    let categoryTotalCents: Int64
    let usedCents: Int64
    let history: [Month]
    let averageIncomeCents: Int64?
    let fixed: Fixed
    let fixedCents: Int64
    let floorCents: Int64
    let goal: Goal?
    let goalCapCents: Int64?
    let options: [Option]

    var confirmation: JSONValue {
        .object(["month": .string(month), "revision": .string(revision), "expectedUserId": .string(userId)])
    }

    // Check the displayed server figures before offering a write. Three months and up to 200
    // category limits at the wire maximum still fit in Int64 after individual range checks.
    var valid: Bool {
        func safe(_ value: Int64) -> Bool { (0...9_007_199_254_740_991).contains(value) }
        guard !userId.isEmpty, !revision.isEmpty, LedgerBillDates.validDay(asOfDay),
              month == String(asOfDay.prefix(7)),
              [budgetRevision, totalCents, usedCents, categoryTotalCents, fixedCents, fixed.actualCents,
               fixed.pendingCents, fixed.ungeneratedCents].allSatisfy(safe),
              payDay.map({ (1...31).contains($0) }) ?? true,
              budgetRevision > 0 || (totalCents == 0 && payDay == nil && categories.isEmpty),
              categories.count <= 200, Set(categories.map(\.categoryId)).count == categories.count,
              categories.allSatisfy({ !$0.categoryId.isEmpty && safe($0.limitCents) }),
              categories.reduce(Int64(0), { $0 + $1.limitCents }) == categoryTotalCents,
              categoryTotalCents <= totalCents, fixed.reviewCount >= 0, fixed.actualCents <= usedCents,
              fixed.actualCents + fixed.pendingCents + fixed.ungeneratedCents == fixedCents,
              floorCents == max(usedCents, categoryTotalCents, fixedCents), history.count == 3 else { return false }
        for (index, row) in history.enumerated() {
            guard row.month == MonthlyBudgetSnapshot.shifted(month, by: index - 3),
                  safe(row.expenseCents), safe(row.incomeExcludingRefundsCents) else { return false }
        }
        let incomes = history.map(\.incomeExcludingRefundsCents)
        guard averageIncomeCents == (incomes.contains(0) ? nil : incomes.reduce(0, +) / 3) else { return false }
        var cap: Int64?
        if let goal {
            guard safe(goal.gapCents), LedgerBillDates.validDay(goal.dueDay),
                  goal.overdue == (goal.dueDay < asOfDay) else { return false }
            let dueMonth = String(goal.dueDay.prefix(7))
            if goal.overdue {
                guard dueMonth <= month, goal.months == 0, goal.monthlyCents == nil else { return false }
            } else {
                guard (1...96_000).contains(goal.months),
                      dueMonth == MonthlyBudgetSnapshot.shifted(month, by: Int(goal.months - 1)),
                      let reserve = goal.monthlyCents, reserve == (goal.gapCents + goal.months - 1) / goal.months else { return false }
                if reserve > 0, let averageIncomeCents { cap = max(0, averageIncomeCents - reserve) }
            }
        }
        guard goalCapCents == cap else { return false }
        let expenses = history.map(\.expenseCents).sorted()
        if expenses.contains(0) { return options.isEmpty }
        var expected: [Option] = []
        for choice in [Choice.mean, .median] {
            let reference = choice == .mean ? expenses.reduce(0, +) / 3 : expenses[1]
            let total = max(floorCents, min(reference, cap ?? reference))
            if expected.last?.totalCents != total {
                expected.append(Option(choice: choice, referenceCents: reference, totalCents: total))
            }
        }
        return options == expected
    }

    func write(for option: Option) -> Write? {
        guard valid, options.contains(option), budgetRevision == 0 || totalCents != option.totalCents else { return nil }
        return Write(id: UUID(), expectedUserId: userId, month: month, revision: revision,
                     expectedRevision: budgetRevision, categoryTotalCents: categoryTotalCents,
                     choice: option.choice, totalCents: option.totalCents)
    }
}

struct BudgetSuggestionWrite: LedgerOnlineWrite {
    static let checkpointName = "budget-suggestion.json"
    let id: UUID
    let expectedUserId: String
    let month: String
    let revision: String
    let expectedRevision: Int64
    let categoryTotalCents: Int64
    let choice: BudgetSuggestionBook.Choice
    let totalCents: Int64

    var path: String { BudgetSuggestionBook.path }
    var method: String { "PUT" }
    var expectedStatus: Int { 200 }
    var targetsExisting: Bool { false }
    var body: JSONValue {
        .object(["operationId": .string(operationID), "expectedUserId": .string(expectedUserId),
                 "month": .string(month), "revision": .string(revision),
                 "expectedRevision": .integer(expectedRevision), "categoryTotalCents": .integer(categoryTotalCents),
                 "choice": .string(choice.rawValue), "totalCents": .integer(totalCents)])
    }

    func matches(_ response: JSONValue) -> Bool {
        expectedRevision >= 0 && expectedRevision < 9_007_199_254_740_991 &&
        response["request"] == body && response["revision"] == .integer(expectedRevision + 1)
    }

    func rejection(_ error: APIError) -> String? {
        if error.status == 409 && error.code == "CONFLICT" { return "预算或建议依据已变化，未保存。请重新读取后核对。" }
        if error.status == 400 && error.code == "VALIDATION" { return "未保存，请先核对预算金额和末级支出分类。" }
        return nil
    }
}

struct BudgetRecommendation: Decodable {
    let userId: String
    let revision: String
    let choice: BudgetSuggestionBook.Choice
    let focus: String

    func reason(in page: BudgetSuggestionBook) -> String? {
        guard userId == page.userId, revision == page.revision,
              page.options.contains(where: { $0.choice == choice }) else { return nil }
        switch focus {
        case "history": return "核对前三个月中是否有一次性大额支出。"
        case "spent" where page.usedCents > 0: return "核对本月已经记下的支出和剩余额度。"
        case "fixed" where page.fixedCents > 0: return "核对待确认扣款是否已随账单导入。"
        case "categories" where page.categoryTotalCents > 0: return "核对各项分类限额是否留出了其他开销的空间。"
        case "savings" where page.goalCapCents != nil: return "核对这个月能否留足存钱目标所需金额。"
        default: return nil
        }
    }
}

@MainActor final class BudgetRecommendationStore: ObservableObject {
    @Published private(set) var result: BudgetRecommendation?
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published private(set) var stale = false
    private var generation = 0

    func clear() {
        generation += 1
        result = nil
        message = nil
        stale = false
        busy = false
    }

    func request(_ page: BudgetSuggestionBook, api: APIClient, confirmedRevision: String) async {
        guard !busy, !stale, !Task.isCancelled, api.hasSession, page.valid, !page.options.isEmpty,
              page.revision == confirmedRevision else { return }
        clear()
        let ticket = generation
        let version = api.ledgerRevision
        busy = true
        defer { if ticket == generation { busy = false } }
        do {
            let pick: BudgetRecommendation = try await api.request("/ai/budget-suggestions", method: "POST",
                                                                    body: page.confirmation, expectedStatus: 200)
            guard ticket == generation, !Task.isCancelled, api.hasSession, api.ledgerRevision == version else { return }
            guard pick.reason(in: page) != nil else { throw APIError.invalidResponse }
            result = pick
        } catch {
            guard ticket == generation, !Task.isCancelled, api.hasSession, api.ledgerRevision == version else { return }
            stale = (error as? APIError)?.status == 409
            message = stale ? "建议依据已变化，请重新读取。" : "AI 推荐未完成。" + error.localizedDescription
        }
    }
}
