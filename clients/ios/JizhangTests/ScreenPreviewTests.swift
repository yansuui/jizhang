import SwiftUI
import UIKit
import XCTest
@testable import Jizhang

/// These attachments are real simulator renders with explicitly labelled synthetic data.
/// They support visual review; they do not claim live-provider or physical-device acceptance.
final class ScreenPreviewTests: XCTestCase {
    private static let monthlyBudget = """
    {"month":"2026-10","revision":0,"configured":false,"totalCents":0,"daysRemaining":3,
     "usedCents":0,"remainingCents":0,"dailyAvailableCents":0,"projectedCents":0,
     "refundIncomeCents":0,"categories":[],"alerts":[],"basis":"gross-expense"}
    """


    @MainActor
    func testOfflineBillsAt375PointsWithPrivacyAndLargeText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let credentials = CoreMemoryCredentialStore()
        let address = try ServerAddress.parse("https://example.com")
        try credentials.save(SessionCookie(value: "fixture-token", domain: "example.com", path: "/",
            secure: true, hostOnly: true, expiresAt: Date().addingTimeInterval(3600)), server: address.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: address, credentialStore: credentials, configuration: config)
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer {
            privacy.isBalanceHidden = previous
            api.invalidate()
            CoreMockURLProtocol.setHandler(nil)
        }
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("浏览草稿不应发起网络请求")
            throw URLError(.badURL)
        }
        api.activateOfflineBills(userID: "fixture", directory: directory)
        let bills = try XCTUnwrap(api.offlineBills)
        let options = LedgerOfflineOptions(userId: "fixture", operationVersion: 1,
            categories: [LedgerCategory(id: "food", name: "餐饮", type: 0, parentId: nil,
                icon: "food", color: 0, isBuiltin: true, updatedAt: 1)],
            accounts: [.init(id: "cash", name: "日常消费账户", type: 0, isBuiltin: true, updatedAt: 2)])
        var draft = LedgerTransactionDraft()
        draft.categoryId = "food"
        draft.accountId = "cash"
        draft.amount = "13.34"
        draft.note = "早餐"
        draft.date = Date(timeIntervalSince1970: 1797307200.123)
        _ = try bills.store(draft, replacing: nil, options: options, confirmed: true, api: api)
        draft.note = "午餐"
        draft.amount = "35"
        _ = try bills.store(draft, replacing: nil, options: options, confirmed: false, api: api)
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            try await captureJizhangPreview(hidden ? "offline-bills-hidden-large-dark" : "offline-bills",
                                            appearance: hidden ? .dark : .light) {
                LedgerOfflineBillsView(api: api, bills: bills)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(bills.items.map(\.status), [.draft, .queued])
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testFourPurposeOverviewAndGuideAtCompactWidth() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let scenarios = ["plan-empty", "plan-balances", "plan-pending-large-dark"]
        for name in scenarios {
            let empty = name == "plan-empty"
            let pending = name == "plan-pending-large-dark"
            let ready = expectation(description: name)
            ready.expectedFulfillmentCount = 6
            CoreMockURLProtocol.setHandler { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(request.httpMethod, "GET")
                let json: String
                switch url.path {
                case "/api/v1/spending-alerts":
                    json = empty ? SpendingAlertsTests.empty : SpendingAlertsTests.page
                case "/api/v1/recurring/fixed-expenses":
                    json = empty ? FixedExpenseTests.empty : FixedExpenseTests.page
                case "/api/v1/financial-goals":
                    json = empty ? SavingsGoalTests.empty : SavingsGoalTests.page
                case "/api/v1/budget/monthly":
                    json = Self.monthlyBudget
                case "/api/v1/financial-funds/config":
                    json = """
                    {"contractVersion":1,"config":{"revision":1,"timeZone":"Asia/Shanghai",
                     "ratiosBps":{"growth":2500,"reserve":1500,"essentials":5000,"joy":1000}}}
                    """
                case "/api/v1/financial-funds/summary":
                    let zero = #"{"growth":0,"reserve":0,"essentials":0,"joy":0}"#
                    let funded = #"{"growth":250000,"reserve":150000,"essentials":500000,"joy":100000}"#
                    let spent = #"{"growth":0,"reserve":0,"essentials":185000,"joy":\#(pending ? 102000 : 46000)}"#
                    let balance = #"{"growth":250000,"reserve":150000,"essentials":315000,"joy":\#(pending ? -2000 : 54000)}"#
                    json = """
                    {"contractVersion":1,"asOf":1793836800000,"snapshotToken":"preview","balances":\(empty ? zero : balance),
                     "totals":{"funded":\(empty ? zero : funded),"income":\(zero),"refunded":\(zero),"grossSpent":\(empty ? zero : spent)},
                     "coverage":{"complete":\(!pending),"unallocatedSalaryCount":0,"unallocatedSalaryCents":0,
                     "unassignedTransactionCount":\(pending ? 2 : 0),"unassignedTransactionCents":\(pending ? 5600 : 0),
                     "invalidRefundCount":0,"unresolvedRefundCents":0,"issueCount":0,"unknownUnallocatedSalaryCount":0}}
                    """
                default:
                    XCTFail("Unexpected plan request")
                    throw URLError(.badURL)
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Type": "application/json"]))
                ready.fulfill()
                return (response, Data(json.utf8))
            }
            try await captureJizhangPreview(name, ready: ready, appearance: pending ? .dark : .light, captureBottom: pending) {
                PlanView(api: api).environment(\.dynamicTypeSize, pending ? .accessibility1 : .large)
                    .environment(\.jizhangAccountScope, api.baseURL.absoluteString + "|fixture")
            }
        }
        try await captureJizhangPreview("plan-purpose-guide", wrapsInNavigationStack: false, appearance: .light) {
            PlanPurposeGuide(ratios: LedgerPurposeAmounts(growth: 2501, reserve: 1499, essentials: 5000, joy: 1000))
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testHomeSimplifiedOverviewAt375PointsWithPrivacyAndLargeText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        let privacy = HomePrivacyStore.shared
        let previousPrivacy = privacy.isBalanceHidden
        defer {
            privacy.isBalanceHidden = previousPrivacy
            api.invalidate()
            CoreMockURLProtocol.setHandler(nil)
        }

        let rows = (0..<5).map { index in
            #"{"id":"bill-\#(index)","type":0,"amountCents":2800,"categoryId":"food","accountId":"cash","date":1793836800000,"note":"午餐","tags":[],"isRefund":false,"fundPurpose":null,"fundIncomeAllocated":null,"refundSummary":null,"refundDetails":null,"refundLinkedTxIds":null,"updatedAt":1793836800000}"#
        }.joined(separator: ",")

        for (name, hidden, appearance, largeText, providesRecordAction) in [
            ("home-simplified-375", false, UIUserInterfaceStyle.light, DynamicTypeSize.large, true),
            ("home-simplified-375-four-actions-large-dark", true, UIUserInterfaceStyle.dark, DynamicTypeSize.accessibility1, true),
            ("home-simplified-375-hidden-large-dark", true, UIUserInterfaceStyle.dark, DynamicTypeSize.accessibility1, false)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: name + " data")
            ready.expectedFulfillmentCount = 6
            CoreMockURLProtocol.setHandler { request in
                let url = try XCTUnwrap(request.url)
                let json: String
                switch url.path {
                case "/api/v1/budget/monthly":
                    json = Self.monthlyBudget
                case "/api/v1/accounts/balances":
                    json = #"{"items":[{"accountId":"cash","name":"日常账户","type":0,"balanceCents":1268000,"initialBalanceCents":0,"incomeCents":860000,"expenseCents":324000,"salaryCents":0,"transferInCents":0,"transferOutCents":0}],"totalBalanceCents":1268000,"totalAssetsCents":1268000,"totalLiabilitiesCents":0}"#
                case "/api/v1/stats/monthly-trend":
                    json = """
                    {"items":[{"month":"2026-12","monthStart":1796054400000,"incomeCents":860000,"netExpenseCents":324000,
                      "salaryIncomeCents":800000,"refundIncomeCents":3000,"surplusCents":536000,"ordinaryIncomeCents":57000,
                      "incomeExcludingRefundsCents":857000,"netConsumptionCents":321000}],"range":null,"truncated":false}
                    """
                case "/api/v1/transactions":
                    json = #"{"items":[\#(rows)],"total":5,"limit":5,"offset":0}"#
                case "/api/v1/categories":
                    json = #"{"items":[{"id":"food","name":"餐饮","type":0,"parentId":null,"icon":"food","color":8355711,"isBuiltin":true}],"total":1,"limit":100,"offset":0}"#
                case "/api/v1/accounts":
                    json = #"{"items":[{"id":"cash","name":"日常账户","type":0,"initialBalanceCents":0,"isBuiltin":true}],"total":1,"limit":100,"offset":0}"#
                default:
                    XCTFail("Unexpected home request: \(url.path)")
                    throw URLError(.badURL)
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Type": "application/json"]))
                ready.fulfill()
                return (response, Data(json.utf8))
            }

            let onRecord: (() -> Void)? = providesRecordAction ? { () -> Void in } : nil
            try await captureJizhangPreview(name, ready: ready, appearance: appearance, captureBottom: true) {
                HomeView(api: api, username: "测试用户", onRecord: onRecord)
                    .environment(\.dynamicTypeSize, largeText)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testNetConsumptionAt375PointsWithRefundOnlyAndHiddenIncome() async throws {
        let trend = try JSONDecoder().decode(LedgerTrend.self, from: Data(LedgerStatisticsFixture.refundMonth.utf8))
        let refund = try XCTUnwrap(trend.items.last?.breakdown)
        let income = try XCTUnwrap(LedgerStatisticsFixture.report().summary.breakdown)
        for hidden in [false, true] {
            let name = hidden ? "income-breakdown-hidden-large-dark" : "net-consumption-negative"
            try await captureJizhangPreview(name, appearance: hidden ? .dark : .light) {
                ScrollView {
                    HeroOverviewCard {
                        LedgerIncomeBreakdownView(amounts: hidden ? income : refund, hidden: hidden, collapsible: false)
                    }
                    .padding(18)
                }
                .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
                .navigationTitle("收支拆解")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @MainActor
    func testLedgerEntriesAt375PointsWithPrivacyAndLargeText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        let transfers = LedgerTransferMutation(api: api, userID: nil)
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer {
            privacy.isBalanceHidden = previous
            api.invalidate()
            CoreMockURLProtocol.setHandler(nil)
        }
        for hidden in [false, true] {
            let name = hidden ? "ledger-entries-375-hidden-large-dark" : "ledger-entries-375"
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: name)
            ready.expectedFulfillmentCount = 3
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                let url = try XCTUnwrap(request.url)
                let json: String
                switch url.path {
                case "/api/v1/ledger-entries": json = LedgerEntriesFixture.page()
                case "/api/v1/accounts": json = LedgerEntriesFixture.accounts
                case "/api/v1/categories": json = LedgerEntriesFixture.categories
                default:
                    XCTFail("Unexpected ledger request: \(url.path)")
                    throw URLError(.badURL)
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Type": "application/json"]))
                ready.fulfill()
                return (response, Data(json.utf8))
            }
            try await captureJizhangPreview(name, ready: ready, appearance: hidden ? .dark : .light, captureBottom: true) {
                LedgerEntriesView(api: api, bills: LedgerBillQuery())
                    .environmentObject(transfers)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testTransferRecoveryAt375PointsWithLargeText() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        let sent = await mutation.submit(.create, fields: LedgerTransferFields(fixture.row),
                                         accountNames: "日常账户 → 备用卡", api: api)
        XCTAssertFalse(sent)
        XCTAssertTrue(mutation.canRetry)
        try await captureJizhangPreview("transfer-recovery-375-large-dark", appearance: .dark) {
            List {
                LedgerTransferRecovery(api: api, mutation: mutation, allowManualCheck: true) {
                    XCTFail("A preview must not resolve a transfer")
                }.jizhangThemedRow()
            }
            .jizhangThemedList()
            .navigationTitle("核对转账").navigationBarTitleDisplayMode(.inline)
            .environment(\.dynamicTypeSize, .accessibility1)
        }
        XCTAssertEqual(fixture.writes.count, 1)
        XCTAssertEqual(fixture.lookups.count, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testAccountManagementAndSingleAccountTransferAt375Points() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }

        let balances = """
        {"items":[
          {"accountId":"cash","name":"默认账户","type":0,"balanceCents":9000,"initialBalanceCents":10000,
           "incomeCents":0,"expenseCents":0,"salaryCents":0,"transferInCents":0,"transferOutCents":1000,
           "isBuiltin":true,"disabled":false,"updatedAt":1},
          {"accountId":"bank","name":"备用储蓄卡","type":1,"balanceCents":800,"initialBalanceCents":0,
           "incomeCents":0,"expenseCents":200,"salaryCents":0,"transferInCents":1000,"transferOutCents":0,
           "isBuiltin":false,"disabled":true,"updatedAt":2}],
          "totalBalanceCents":9800,"totalAssetsCents":9800,"totalLiabilitiesCents":0}
        """
        let overview = try JSONDecoder().decode(LedgerBalances.self, from: Data(balances.utf8))
        let initial = try XCTUnwrap(overview.items.first)
        let listReady = expectation(description: "Account overview")
        let transferReady = expectation(description: "Only one usable account")
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            let json: String
            switch url.path {
            case "/api/v1/accounts/balances":
                json = balances
                listReady.fulfill()
            case "/api/v1/accounts":
                json = #"{"items":[{"id":"cash","name":"默认账户","type":0,"initialBalanceCents":10000,"isBuiltin":true}]}"#
                transferReady.fulfill()
            default:
                XCTFail("Unexpected account request")
                throw URLError(.badURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(json.utf8))
        }
        try await captureJizhangPreview("accounts-375", ready: listReady, appearance: .light) {
            LedgerAccountsView(api: api)
        }
        try await captureJizhangPreview("account-editor-large-dark", wrapsInNavigationStack: false, appearance: .dark) {
            LedgerAccountEditor(api: api, account: initial).environment(\.dynamicTypeSize, .accessibility1)
        }
        try await captureJizhangPreview("transfer-add-account", ready: transferReady, wrapsInNavigationStack: false) {
            LedgerTransferEditor(api: api, mutation: LedgerTransferMutation(api: api, userID: nil), onSaved: { XCTFail("Preview must not write") })
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testAssistantExecutionStepsAtCompactWidth() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        let lock = NSLock()
        var traceRequests = 0
        defer {
            api.invalidate()
            CoreMockURLProtocol.setHandler(nil)
            XCTAssertEqual(lock.withLock { traceRequests }, 1, "Expected exactly one trace GET")
            XCTAssertEqual(api.ledgerRevision, 0)
        }
        let rows: [[String: Any]] = (0..<32).map { index in
            let start = 1_000 * index
            return ["id": "step-\(index)", "step": index / 2, "kind": index.isMultiple(of: 2) ? "thinking" : "tool",
                    "toolName": "transactions.query", "status": index == 31 ? "failed" : "ok",
                    "startedAt": start, "finishedAt": start + 750, "argumentSummary": "不可展示的旧参数"]
        }
        let ready = expectation(description: "AssistantTraceView observed the execution steps")
        CoreMockURLProtocol.setHandler { request in
            lock.withLock { traceRequests += 1 }
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/assistant/conversations/chat/generations/g/trace")
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                         headerFields: ["Content-Type": "application/json"]))
            let payload: [String: Any] = ["generationStatus": "failed", "items": rows]
            return (response, try JSONSerialization.data(withJSONObject: payload))
        }
        try await captureJizhangPreview("assistant-trace-large-dark", ready: ready, appearance: .dark, captureBottom: true) {
            ScrollView {
                AssistantTraceView(api: api, conversationID: "chat", generationID: "g", autoExpand: true,
                                   active: true, progressChanged: { ready.fulfill() })
                    // The preview window can inherit a background scene even for an active generation.
                    .environment(\.scenePhase, .active)
                    .padding()
            }
            .environment(\.dynamicTypeSize, .accessibility1)
            .navigationTitle("AI 助手")
        }
    }

    @MainActor
    func testAnnualReportAt375PointsWithPrivacyAndLargeText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        for (name, hidden, large) in [("annual-375", false, false), ("annual-large-dark", false, true), ("annual-private", true, true)] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Annual report and account filter loaded")
            ready.expectedFulfillmentCount = 3
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                let url = try XCTUnwrap(request.url)
                let json: String
                switch url.path {
                case "/api/v1/accounts":
                    json = #"{"items":[{"id":"a+b","name":"日常开销","type":0,"initialBalanceCents":0,"isBuiltin":false}]}"#
                case "/api/v1/categories": json = #"{"items":[]}"#
                case "/api/v1/stats/report":
                    XCTAssertEqual(url.query, "kind=year&year=2024&accountId=a%2Bb")
                    json = AnnualReportFixture.json
                default: throw URLError(.badURL)
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Type": "application/json"]))
                ready.fulfill()
                return (response, Data(json.utf8))
            }
            try await captureJizhangPreview(name, ready: ready, appearance: large ? .dark : .light, captureBottom: !hidden) {
                LedgerStatisticsView(api: api, initialFilter: AnnualReportFixture.filter)
                    .environment(\.dynamicTypeSize, large ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testStatisticsFiltersAndReportAtCompactWidth() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let scenarios: [(LedgerStatisticsMode, String, Bool)] = [
            (.categories, "statistics-compact", false), (.categories, "statistics-large-dark", true),
            (.flow, "statistics-flow", false), (.calendar, "statistics-calendar", false),
            (.calendar, "statistics-calendar-large-dark", true)
        ]
        for (mode, name, large) in scenarios {
            let ready = expectation(description: "Statistics report and account filter loaded")
            ready.expectedFulfillmentCount = mode == .calendar ? (large ? 4 : 5) : 3
            CoreMockURLProtocol.setHandler { request in
                let url = try XCTUnwrap(request.url)
                let json: String
                switch url.path {
                case "/api/v1/accounts":
                    XCTAssertEqual(url.query, "includeDeleted=true")
                    json = #"{"items":[{"id":"cash","name":"日常开销","type":0,"initialBalanceCents":0,"isBuiltin":false}]}"#
                case "/api/v1/categories":
                    XCTAssertEqual(url.query, "includeDeleted=true")
                    json = """
                    {"items":[{"id":"food","name":"餐饮","type":0,"icon":"food","color":8355711,"isBuiltin":true},
                    {"id":"transport","name":"交通","type":0,"icon":"transport","color":4249800,"isBuiltin":true}]}
                    """
                case "/api/v1/stats/report":
                    XCTAssertEqual(url.query, "kind=month")
                    json = LedgerStatisticsFixture.json
                case "/api/v1/ledger-entries/daily-summary":
                    XCTAssertEqual(mode, .calendar)
                    XCTAssertFalse(url.query?.contains("type=") == true)
                    XCTAssertTrue(url.query?.contains("from=1788192000000") == true)
                    XCTAssertTrue(url.query?.contains("to=1790784000000") == true)
                    json = LedgerStatisticsFixture.calendar
                case "/api/v1/ledger-entries":
                    XCTAssertEqual(mode, .calendar)
                    XCTAssertFalse(large)
                    XCTAssertEqual(url.query, "kind=cashflow&limit=3&offset=0&from=1788364800000&to=1788451200000")
                    json = LedgerStatisticsFixture.dayPreview
                default:
                    XCTFail("Unexpected statistics request")
                    throw URLError(.badURL)
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Type": "application/json"]))
                ready.fulfill()
                return (response, Data(json.utf8))
            }
            try await captureJizhangPreview(name, ready: ready,
                                            appearance: (large || mode == .flow) ? .dark : .light, captureBottom: true) {
                LedgerStatisticsView(api: api, initialMode: mode).environment(\.dynamicTypeSize, large ? .accessibility1 : .large)
            }
        }
    }

    @MainActor
    func testProfileAndSettingsAtCompactWidth() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
        defer {
            NativeWorkspaceSessions.clear(apiIdentity: api.identity)
            api.invalidate()
            CoreMockURLProtocol.setHandler(nil)
        }
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("Opening the profile must not request ledger data")
            throw URLError(.badURL)
        }
        let user = AuthenticatedUser(id: "profile-fixture", username: "小林", role: "admin",
                                     capabilities: ["manageInvitations"], expiresAt: 4_102_444_800_000)
        try await captureJizhangPreview("profile-compact") {
            MyView(api: api, user: user, onLogout: { XCTFail("Unexpected sign out") })
        }
        try await captureJizhangPreview("profile-large-dark", appearance: .dark) {
            MyView(api: api, user: user, onLogout: {}).environment(\.dynamicTypeSize, .accessibility1)
        }
        try await captureJizhangPreview("profile-settings-compact") {
            ProfileSettingsView(api: api, user: user, onLogout: {})
        }
    }

    @MainActor
    func testAssistantPagedAccountSelectionAtCompactWidth() async throws {
        let ready = expectation(description: "Authoritative account selection page loaded")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let names = ["日常账户", "日常账户", "工资账户", "备用金", "储蓄账户", "现金", "旅行账户"]
        let object: [String: Any] = ["id": "account-choice-preview", "version": 1, "type": "selection", "kind": "account",
            "title": "选择这笔午餐支出的支付账户", "status": "pending", "multiple": false, "expiresAt": 4102444800000,
            "items": names.enumerated().map { index, name in
                ["id": "account-\(index)", "title": name, "subtitle": "测试账本 · 账户 \(index + 1)"]
            }, "page": ["offset": 0, "limit": 7, "total": 18, "hasMore": true]]
        let value = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: object))
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/assistant/conversations/selection-preview/workspace/interactions/account-choice-preview")
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            ready.fulfill()
            return (response, try JSONSerialization.data(withJSONObject: ["interaction": object]))
        }
        try await captureJizhangPreview("assistant-account-selection-paged-compact", ready: ready) {
            ScrollView {
                AssistantSelectionCard(api: api, conversationID: "selection-preview", value: value, enabled: true,
                                       onGeneration: { _ in XCTFail("A read-only preview must not create a generation") })
                    .padding()
            }.navigationTitle("AI 助手")
        }
    }

    @MainActor
    func testDailyReminderSettingsAtCompactWidth() async throws {
        let ready = expectation(description: "Authorized reminder fixture scheduled")
        let suite = "reminder-preview-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { api.invalidate() }
        let user = try JSONDecoder().decode(AuthenticatedUser.self,
            from: Data(#"{"id":"reminder-preview-owner","username":"界面预览","expiresAt":4102444800000}"#.utf8))
        let center = ReminderCenterFixture()
        let store = DailyReminderStore(center: center, preferences: preferences,
                                      outbox: ReminderOutboxFixture(preferences: preferences))
        store.updateSession(api: api, user: user)
        await store.waitForScheduling()
        XCTAssertEqual(store.scheduledKinds, Set([.recording, .review]))
        XCTAssertEqual(center.permissionRequests, 0)
        ready.fulfill()
        try await captureJizhangPreview("daily-reminders-authorized-compact", ready: ready) {
            DailyReminderSettingsView().environmentObject(store)
        }
    }

    @MainActor
    func testDailyReminderPermissionDeniedAtLargeText() async throws {
        let ready = expectation(description: "Denied permission fixture ready")
        let suite = "reminder-denied-preview-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { api.invalidate() }
        let user = try JSONDecoder().decode(AuthenticatedUser.self,
            from: Data(#"{"id":"reminder-preview-owner","username":"界面预览","expiresAt":4102444800000}"#.utf8))
        let center = ReminderCenterFixture(); center.permission = .denied
        let store = DailyReminderStore(center: center, preferences: preferences,
                                      outbox: ReminderOutboxFixture(preferences: preferences))
        store.updateSession(api: api, user: user)
        await store.waitForScheduling()
        XCTAssertTrue(store.scheduledKinds.isEmpty)
        XCTAssertTrue(center.pending.isEmpty)
        ready.fulfill()
        try await captureJizhangPreview("daily-reminders-denied-large-dark", ready: ready) {
            DailyReminderSettingsView().environmentObject(store)
                .environment(\.dynamicTypeSize, .xxxLarge).preferredColorScheme(.dark)
        }
    }

    @MainActor
    func testNativeCSVImportPreviewAtCompactWidth() async throws {
        let ready = expectation(description: "Read-only CSV preview loaded")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { NativeWorkspaceSessions.clear(apiIdentity: api.identity); api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/assistant/data-import/preview")
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            let value: [String: Any] = ["preview": ["id": "csv-preview", "kind": "transactions",
                "expiresAt": 4102444800000, "columns": ["账户", "分类", "金额", "备注"],
                "rows": [["日常账户", "餐饮", "35.00", "午餐"], ["日常账户", "交通", "6.00", "地铁"]],
                "totalRows": 2, "rowsOmitted": false, "result": ["inserted": 2, "skipped": 0]]]
            return (response, try JSONSerialization.data(withJSONObject: value))
        }
        let store = NativeWorkspaceSessions.csv(api)
        store.choose(NativeBillFile(name: "账单预览.csv", bytes: Data("account,category,amount,note\nfixture,food,35.00,lunch\n".utf8)))
        await store.prepare()
        XCTAssertNotNil(store.preview)
        XCTAssertNil(store.result)
        XCTAssertEqual(api.ledgerRevision, 0)
        ready.fulfill()
        try await captureJizhangPreview("native-csv-import-review-compact", ready: ready) {
            NativeCSVImportView(api: api)
        }
    }

    @MainActor
    func testBackgroundSpendingTaskCardAtCompactWidth() async throws {
        let ready = expectation(description: "Read-only background progress loaded")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/organization-runs/preview-run")
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            let value: [String: Any] = ["runId": "preview-run", "status": "ready", "eligibleCount": 36, "completedCount": 36, "canResume": false]
            ready.fulfill()
            return (response, try JSONSerialization.data(withJSONObject: value))
        }
        try await captureJizhangPreview("assistant-background-run-card-compact", ready: ready) {
            List {
                AssistantSpendingRunStatus(api: api, runID: "preview-run", initial: .null, onSuggestion: { _ in })
            }.navigationTitle("历史账单整理")
        }
    }

    @MainActor
    func testActionConfirmationAtCompactWidth() async throws {
        let ready = expectation(description: "Action preview ready")
        ready.fulfill()
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore())
        defer { api.invalidate() }
        let store = AssistantStore(api: api)
        let card: JSONValue = .object(["version": .integer(1), "actionId": .string("preview-action"),
            "toolName": .string("transaction.create"), "status": .string("pending"), "writes": .bool(true),
            "summary": .string("记录今天的午餐支出 28 元"), "affected": .object(["count": .integer(1)]),
            "values": .object(["amountCents": .integer(2800), "accountName": .string("日常账户"), "categoryName": .string("餐饮"), "date": .integer(1793808000000)]),
            "preview": .object(["note": .string("午餐"), "fundPurpose": .string("essentials")]),
            "warnings": .array([])])
        try await captureJizhangPreview("assistant-action-confirm-compact", ready: ready) {
            AssistantActionReviewView(store: store, conversationID: "preview", review: AssistantActionReview(card: card))
        }
    }

    @MainActor
    func testAssistantBatchReviewAt375PointsWithLargeTextAndDarkAppearance() async throws {
        let card = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
            {"version":1,"actionId":"batch","toolName":"transaction.batch-create","writes":true,
             "fingerprint":"fixture","status":"pending","summary":"共 2 笔普通收支，待核对","affected":{"count":2},
             "values":{"expenseCents":2800,"incomeCents":125000},
             "warnings":["同日、同账户、同方向和同金额仅为疑似重复线索。请逐笔核对。"],
             "preview":{"missing":[],"rows":[
                {"type":0,"amountCents":2800,"date":1793894400000,"accountId":"cash","accountName":"日常账户",
                 "categoryId":"food","categoryName":"餐饮","note":"午饭","tags":["出差"],"fundPurpose":"essentials",
                 "missing":[],"possibleDuplicate":true,"duplicateInLedger":true,"duplicateInBatch":false},
                {"type":1,"amountCents":125000,"date":1793894400000,"accountId":"bank","accountName":"储蓄卡",
                 "categoryId":"bonus","categoryName":"奖金","note":"项目奖励","tags":[],"fundPurpose":null,
                 "missing":[],"possibleDuplicate":false,"duplicateInLedger":false,"duplicateInBatch":false}
             ]}}
            """#.utf8))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: config)
        defer { CoreMockURLProtocol.setHandler(nil); api.invalidate() }
        let message: JSONValue = .object(["id": .string("batch-message"), "conversationId": .string("preview"),
            "role": .string("assistant"), "kind": .string("tool-card"), "createdAt": .integer(1),
            "content": .object(["version": .integer(1), "card": card])])
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            let items: [JSONValue]
            switch url.path {
            case "/api/v1/assistant/conversations/preview/messages": items = [message]
            case "/api/v1/assistant/conversations/preview/generations": items = []
            default: throw URLError(.unsupportedURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
            return (response, try JSONEncoder().encode(JSONValue.object(["items": .array(items)])))
        }
        let store = AssistantStore(api: api)
        await store.open("preview")
        XCTAssertTrue(store.canAct(on: card, in: "preview"))
        try await captureJizhangPreview("assistant-batch-review-375-large-dark", appearance: .dark, captureBottom: true) {
            AssistantActionReviewView(store: store, conversationID: "preview", review: AssistantActionReview(card: card))
                .environment(\.dynamicTypeSize, .xxxLarge)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    /// The write receipt answers "how much, and for what" on the card face; the
    /// account, bill date, tags and type stay behind the folded 更多信息 row.
    @MainActor
    func testAssistantTransactionReceiptAtCompactWidth() async throws {
        let ready = expectation(description: "Receipt fixtures ready")
        ready.fulfill()
        func decode<Value: Decodable>(_ json: String, as: Value.Type) throws -> Value {
            try JSONDecoder().decode(Value.self, from: Data(json.utf8))
        }
        let expense = try decode(#"""
            {"id":"receipt-preview-expense","type":0,"amountCents":2800,"categoryId":"preview-food",
             "accountId":"preview-account","date":1793808000000,"note":"猪肘饭","tags":["午饭"],
             "isRefund":false,"fundPurpose":"essentials","updatedAt":1793808000000}
            """#, as: LedgerTransaction.self)
        let income = try decode(#"""
            {"id":"receipt-preview-income","type":1,"amountCents":120000,"categoryId":"preview-other-income",
             "accountId":"preview-account","date":1793808000000,"note":"","tags":[],
             "isRefund":false,"fundPurpose":null,"updatedAt":1793808000000}
            """#, as: LedgerTransaction.self)
        let categories = [try decode(#"""
            {"id":"preview-food","name":"餐饮","type":0,"parentId":null,"icon":"fork.knife","color":0,"isBuiltin":true}
            """#, as: LedgerCategory.self), try decode(#"""
            {"id":"preview-other-income","name":"其他收入","type":1,"parentId":null,"icon":"tray","color":0,"isBuiltin":true}
            """#, as: LedgerCategory.self)]
        let account = try decode(#"""
            {"id":"preview-account","name":"微信","type":4,"initialBalanceCents":0,"isBuiltin":false}
            """#, as: LedgerAccount.self)
        let metadata = LedgerMetadata(categories: categories, accounts: [account])
        try await captureJizhangPreview("assistant-transaction-receipt-compact", ready: ready) {
            ScrollView {
                VStack(spacing: 12) {
                    AssistantTransactionReceipt(transaction: expense, metadata: metadata)
                    AssistantTransactionReceipt(transaction: income, metadata: metadata)
                }.padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("AI 助手")
        }
    }

    @MainActor
    func testHistoricalSuggestionsAtLargeText() async throws {
        let ready = expectation(description: "Historical preview ready")
        ready.fulfill()
        let card: JSONValue = .object(["runId": .string("preview-run"), "status": .string("ready"), "expiresAt": .integer(4102444800000),
            "actions": .array([.object(["actionId": .string("preview-category"), "kind": .string("category"),
                "transactionDateLabel": .string("2026-11-05"), "transactionAmountCents": .integer(2800),
                "afterCategoryName": .string("餐饮"), "reason": .string("备注为午餐，建议归入餐饮分类。")])]), "templateProposals": .array([])])
        try await captureJizhangPreview("assistant-history-review-large", ready: ready) {
            ScrollView { AssistantSpendingReview(card: card, onSuggestion: { _ in }).padding() }
                .environment(\.dynamicTypeSize, .xxxLarge)
        }
    }

    @MainActor
    func testInvitationRegistrationAtCompactIPhoneWidth() async throws {
        let ready = expectation(description: "Registration form ready")
        ready.fulfill()
        let session = AppSession(credentialStore: CoreMemoryCredentialStore())
        try await captureJizhangPreview("invite-registration-compact", ready: ready) {
            RegistrationView(session: session, serverAddress: "https://example.com")
        }
    }

    @MainActor
    func testAdminInvitationsWithLargeText() async throws {
        let ready = expectation(description: "Invitation list loaded")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                                credentialStore: CoreMemoryCredentialStore(), configuration: configuration)
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let user = try JSONDecoder().decode(AuthenticatedUser.self, from: Data(#"{"id":"preview-owner","username":"我的账号","role":"admin","capabilities":["manageInvitations"],"expiresAt":4102444800000}"#.utf8))
        CoreMockURLProtocol.setHandler { request in
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            let json = #"{"invitations":[{"id":"preview-invite","createdAt":1793750400000,"expiresAt":4102444800000,"status":"active","usedAt":null}]}"#
            ready.fulfill()
            return (response, Data(json.utf8))
        }
        try await captureJizhangPreview("invitation-management-large", ready: ready) {
            InvitationManagementView(api: api, user: user)
                .environment(\.dynamicTypeSize, .xxxLarge)
        }
    }

    @MainActor
    func testConversationListAtCompactIPhoneWidth() async throws {
        let ready = expectation(description: "History and provider summary loaded")
        ready.expectedFulfillmentCount = 2
        let api = try previewClient { ready.fulfill() }
        defer { api.invalidate(); ScreenPreviewProtocol.setHandler(nil) }
        try await captureJizhangPreview("conversation-list-compact", ready: ready, wrapsInNavigationStack: false) {
            AssistantView(api: api)
        }
    }

    @MainActor
    func testCompactProviderConfiguration() async throws {
        let ready = expectation(description: "Provider summary loaded")
        let api = try previewClient { ready.fulfill() }
        defer { api.invalidate(); ScreenPreviewProtocol.setHandler(nil) }
        try await captureJizhangPreview("provider-settings-compact", ready: ready) {
            ProviderSettingsView(api: api)
        }
    }

    @MainActor
    func testProviderConfigurationWithLargeTextAndDarkAppearance() async throws {
        let ready = expectation(description: "Provider summary loaded")
        let api = try previewClient { ready.fulfill() }
        defer { api.invalidate(); ScreenPreviewProtocol.setHandler(nil) }
        try await captureJizhangPreview("provider-settings-large-dark", ready: ready) {
            ProviderSettingsView(api: api)
                .environment(\.dynamicTypeSize, .xxxLarge)
                .preferredColorScheme(.dark)
        }
    }

    @MainActor
    func testNormalizedDraftAt375PointsWithLargeText() async throws {
        let ready = expectation(description: "Both draft pickers have names")
        ready.expectedFulfillmentCount = 2
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false, configuration: configuration)
        defer { CoreMockURLProtocol.setHandler(nil); api.invalidate() }
        let assistant = AssistantStore(api: api)
        let card: [String: Any] = ["version": 1, "actionId": "draft", "toolName": "transaction.create", "status": "pending",
            "writes": true, "fingerprint": "fixture", "summary": "记录午餐支出 28 元", "preview": ["note": "午餐"]]
        let message: [String: Any] = ["id": "message", "conversationId": "chat", "role": "assistant", "kind": "tool-card",
            "createdAt": 1, "content": ["version": 1, "card": card]]
        let fields: [String: Any] = ["type": ["enum": ["expense", "income"]], "amountCents": ["type": "integer"],
            "categoryId": ["type": "string"], "accountId": ["type": "string"], "date": ["type": ["string", "integer"]]]
        let action: [String: Any] = ["id": "draft", "conversationId": "chat", "status": "pending", "toolName": "transaction.create",
            "inputSchema": ["properties": fields], "arguments": ["type": 0, "amountCents": 2800, "categoryId": "food",
            "accountId": "cash", "date": 1793808000000]]
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            let body: [String: Any]
            switch url.path {
            case "/api/v1/assistant/conversations/chat/messages": body = ["items": [message]]
            case "/api/v1/assistant/conversations/chat/generations": body = ["items": []]
            case "/api/v1/assistant/conversations/chat/workspace/actions/draft": body = ["action": action]
            case "/api/v1/accounts":
                body = ["items": [["id": "cash", "name": "日常账户", "type": 0, "initialBalanceCents": 0, "isBuiltin": true]]]
                ready.fulfill()
            case "/api/v1/categories":
                body = ["items": [["id": "food", "name": "餐饮", "type": 0, "icon": "fork.knife", "color": 0, "isBuiltin": true]]]
                ready.fulfill()
            default: throw URLError(.unsupportedURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
            return (response, try JSONSerialization.data(withJSONObject: body))
        }
        await assistant.open("chat")
        let pending = try XCTUnwrap(assistant.thread("chat").messages.first?.content.card)
        XCTAssertTrue(assistant.canAct(on: pending, in: "chat"))
        try await captureJizhangPreview("assistant-revise-expense-375-large-dark", ready: ready, appearance: .dark, captureBottom: true) {
            AssistantDraftRevisionView(assistant: assistant, conversationID: "chat", card: pending)
                .environment(\.dynamicTypeSize, .xxxLarge)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension LedgerCreditCardTests {
    @MainActor func testCreditCardAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let transfers = try XCTUnwrap(api.offlineBills?.transfers)
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Credit card statement")
            CoreMockURLProtocol.setHandler {
                XCTAssertEqual($0.httpMethod, "GET")
                XCTAssertEqual($0.url?.path, "/api/v1/accounts/credit-cards")
                XCTAssertEqual($0.url?.query, "accountId=card")
                ready.fulfill()
                return try Self.respond($0, Self.page())
            }
            try await captureJizhangPreview(hidden ? "credit-card-private-large-dark" : "credit-card-375",
                                            ready: ready, appearance: hidden ? .dark : .light, captureBottom: hidden) {
                LedgerCreditCardView(api: api, accountID: "card")
                    .environmentObject(transfers)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
        XCTAssertNil(transfers.pending)
    }
}

extension LedgerOfflineEditTests {
    @MainActor func testOfflineEditsAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        Self.online()
        let bills = try XCTUnwrap(api.offlineBills)
        let options = try await bills.options(api: api).values
        let original = try Self.bill()
        for index in 1...4 {
            let detail = Self.detail.replacingOccurrences(of: #""bill""#, with: "\"other-\(index)\"")
                .replacingOccurrences(of: "原备注", with: "示例收支 \(index)")
            try bills.cacheViewedBill(Self.bill(detail), api: api)
        }
        var draft = LedgerTransactionDraft(transaction: original)
        draft.amount = "16.03"
        draft.note = "早餐和饮料"
        _ = try bills.store(draft, replacing: nil, options: options, confirmed: true, api: api, original: original)
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("浏览离线修改不应发请求")
            throw URLError(.badURL)
        }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            try await captureJizhangPreview(hidden ? "offline-edits-hidden-large-dark" : "offline-edits",
                                            appearance: hidden ? .dark : .light, captureBottom: true) {
                LedgerOfflineBillsView(api: api, bills: bills)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(bills.items.first?.original?.id, original.id)
        XCTAssertEqual(bills.items.first?.status, .queued)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension LedgerOfflineTransferTests {
    @MainActor func testHomePendingAfterOfflineRestartAt375Points() async throws {
        let first = try api()
        let journal = try XCTUnwrap(first.offlineBills)
        let choices = try JSONDecoder().decode(LedgerOfflineOptions.self, from: Data(Self.choices.utf8))
        var bill = LedgerTransactionDraft()
        bill.accountId = "cash"
        bill.categoryId = "food"
        bill.amount = "12.34"
        _ = try journal.store(bill, replacing: nil, options: choices, confirmed: false, api: first)
        let accounts = try JSONDecoder().decode(LedgerOfflineOptions.self, from: Data(Self.accounts.utf8))
        var transfer = LedgerTransferDraft()
        transfer.fromAccountId = "cash"
        transfer.toAccountId = "bank"
        transfer.amount = "15"
        try journal.transfers.store(transfer, replacing: nil, options: accounts, confirmed: true, api: first)
        first.invalidate()

        let restored = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; restored.invalidate() }
        privacy.isBalanceHidden = true
        let ready = expectation(description: "离线首页读取余额")
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/accounts/balances" { ready.fulfill() }
            throw URLError(.notConnectedToInternet)
        }
        try await captureJizhangPreview("home-pending-offline-375", ready: ready, appearance: .dark) {
            HomeView(api: restored, username: "测试用户").environment(\.dynamicTypeSize, .large)
        }
        let pending = try XCTUnwrap(restored.offlineBills).homePending(api: restored)
        XCTAssertEqual(pending.bills, "本机草稿 1 笔")
        XCTAssertEqual(pending.transfers, "待同步 1 笔")
        XCTAssertEqual(restored.ledgerRevision, 0)
    }

    @MainActor func testOfflineTransfersAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        let transfers = try XCTUnwrap(api.offlineBills?.transfers)
        let options = try JSONDecoder().decode(LedgerOfflineOptions.self, from: Data(Self.accounts.utf8))
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("浏览本机转账不应发请求")
            throw URLError(.badURL)
        }
        var draft = LedgerTransferDraft()
        draft.fromAccountId = "cash"
        draft.toAccountId = "bank"
        draft.date = Date(timeIntervalSince1970: 1_797_307_200.123)
        draft.amount = "15"
        draft.note = "备用金"
        try transfers.store(draft, replacing: nil, options: options, confirmed: false, api: api)
        draft.amount = "10"
        draft.note = "账户调整"
        try transfers.store(draft, replacing: nil, options: options, confirmed: true, api: api)
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            try await captureJizhangPreview(hidden ? "offline-transfers-hidden-large-dark" : "offline-transfers",
                                            appearance: hidden ? .dark : .light) {
                LedgerOfflineTransfersView(api: api, mutation: transfers)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(transfers.entries.map(\.status), [.draft])
        XCTAssertEqual(transfers.pending?.queued, true)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension LedgerBillTemplateTests {
    @MainActor func testTemplatesAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        let store = await editor(api)
        let bills = try XCTUnwrap(api.offlineBills)
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("浏览模板不应发请求")
            throw URLError(.badURL)
        }
        try store.saveTemplate(named: "工作日早餐", api: api)
        store.selectMode(.income)
        store.draft.amount = ""
        store.draft.tags = "闲置"
        store.draft.note = "转卖闲置物品"
        try store.saveTemplate(named: "闲置物品转让", api: api)
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            try await captureJizhangPreview(hidden ? "bill-templates-hidden-large-dark" : "bill-templates",
                                            wrapsInNavigationStack: false, appearance: hidden ? .dark : .light) {
                LedgerBillTemplatesView(api: api, bills: bills, store: store)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(bills.templates.count, 2)
        XCTAssertTrue(bills.items.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension XCTestCase {
    /// A child controller keeps the requested viewport even when the simulator resizes its scene window.
    @MainActor
    func captureJizhangPreview<Content: View>(_ name: String, ready: XCTestExpectation? = nil,
                                            bottomReady: XCTestExpectation? = nil,
                                            wrapsInNavigationStack: Bool = true,
                                            size: CGSize = CGSize(width: 375, height: 812),
                                            appearance: UIUserInterfaceStyle = .unspecified,
                                            captureBottom: Bool = false,
                                            @ViewBuilder content: () -> Content) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.rootViewController = container
        window.overrideUserInterfaceStyle = appearance
        let controller = UIHostingController(rootView:
            // A sibling reserves its own space. A top inset can paint across the inline title.
            VStack(spacing: 0) {
                Text("界面预览 · 测试数据")
                    .font(.caption2).frame(maxWidth: .infinity)
                    .padding(4).background(Color.yellow.opacity(0.25))
                    .fixedSize(horizontal: false, vertical: true)
                if wrapsInNavigationStack { NavigationStack { content() } }
                else { content() }
            }
                .environment(\.scenePhase, .active)
                .environment(\.horizontalSizeClass, .compact)
                .environment(\.verticalSizeClass, size.width > size.height ? .compact : .regular)
                .tint(Color(uiColor: AppThemePreset.lime.dynamicAccentUIColor))
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }
        container.addChild(controller)
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.autoresizingMask = []
        container.view.addSubview(controller.view)
        controller.didMove(toParent: container)
        if let ready { await fulfillment(of: [ready], timeout: 10) }
        // Give SwiftUI a render cycle after the asynchronous fixture response.
        try await Task.sleep(nanoseconds: 500_000_000)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.view.bounds.size, size)
        func attach(_ title: String) {
            let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds)
            let screenshot = renderer.image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: screenshot)
            attachment.name = title
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        attach(name)
        guard captureBottom || bottomReady != nil else { return }

        func verticalList(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.bounds.height > 0,
               bottomReady != nil || scroll.contentSize.height > scroll.bounds.inset(by: scroll.adjustedContentInset).height {
                return scroll
            }
            for child in view.subviews {
                if let list = verticalList(in: child) { return list }
            }
            return nil
        }
        let list = try XCTUnwrap(verticalList(in: controller.view), "Expected scrollable content in \(name)")
        let start = list.contentOffset.y
        @MainActor func scrollToEnd() async throws {
            // List replaces offscreen row estimates as the footer comes into view.
            for _ in 0..<8 {
                let end = max(-list.adjustedContentInset.top,
                              list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: end), animated: false)
                try await Task.sleep(for: .milliseconds(100))
                controller.view.layoutIfNeeded()
                if abs(list.bounds.maxY - list.adjustedContentInset.bottom - list.contentSize.height) <= 1 { break }
            }
        }
        try await scrollToEnd()
        if let bottomReady {
            // A lazy List section can start its fixture request only after scrolling into view.
            await fulfillment(of: [bottomReady], timeout: 10)
            try await Task.sleep(for: .milliseconds(500))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            try await scrollToEnd()
        }
        guard captureBottom else { return }
        XCTAssertGreaterThan(list.contentOffset.y, start, name)
        XCTAssertEqual(list.bounds.maxY - list.adjustedContentInset.bottom, list.contentSize.height, accuracy: 1, name)
        attach(name + "-bottom")
    }
}

extension ScreenPreviewTests {
    @MainActor
    private func previewClient(onResponse: @escaping () -> Void) throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScreenPreviewProtocol.self]
        ScreenPreviewProtocol.setHandler { request in
            let path = try XCTUnwrap(request.url?.path)
            let object: [String: Any]
            switch path {
            case "/api/v1/assistant/workspace/capabilities":
                object = ["version": 1, "items": [[String: Any]](), "nativeActions": [[String: Any]]()]
            case "/api/v1/ai/config":
                object = [
                    "configured": true, "enabled": true, "encryptionKeyConfigured": true,
                    "hasSecret": true, "mode": "chat-completions", "name": "",
                    "url": "https://api.example.com/v1/chat/completions", "method": "POST",
                    "model": "my-chat-model", "timeoutMs": 20_000, "headers": [String: String](),
                    "auth": ["kind": "bearer"], "bodyTemplate": NSNull(),
                    "responsePath": "choices[0].message.content", "updatedAt": 1_793_750_400_000
                ]
            case "/api/v1/assistant/conversations":
                let now = Int64(Date().timeIntervalSince1970 * 1_000)
                let titles = ["这个月的支出主要花在哪里？", "梳理最近几个月的生活开销，看看哪些地方可以更从容地安排",
                              "周末出行预算", "给未来留一点余地"]
                object = ["items": titles.enumerated().map { index, title -> [String: Any] in
                    let date = now - Int64(index) * 86_400_000
                    return ["id": "preview-\(index)", "title": title, "archived": false,
                            "createdAt": date, "updatedAt": date]
                }]
            default:
                XCTFail("Unexpected preview request: \(path)")
                throw URLError(.unsupportedURL)
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            if path != "/api/v1/assistant/workspace/capabilities" { onResponse() }
            return (response, data)
        }
        return try APIClient(baseURL: URL(string: "https://preview.example")!,
                             restoreSession: false, configuration: configuration)
    }
}

private final class ScreenPreviewProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    private static var handler: Handler?

    static func setHandler(_ value: Handler?) {
        lock.lock(); handler = value; lock.unlock()
    }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "preview.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let work = Self.handler; Self.lock.unlock()
        do {
            guard let work else { throw URLError(.cancelled) }
            let (response, data) = try work(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

extension LedgerLoanTests {
    @MainActor func testLoansAt375PointsWithPrivacyAndLargeText() async throws {
        var page = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Self.page.utf8)) as? [String: Any])
        let original = try XCTUnwrap((page["items"] as? [[String: Any]])?.first)
        let count = 8
        page["items"] = (0..<count).map { index in
            var loan = original
            let id = "preview-loan-\(index)"
            loan["id"] = id
            loan["counterparty"] = "示例联系人 \(index + 1)"
            loan["repayments"] = (original["repayments"] as? [[String: Any]])?.map { originalPayment in
                var payment = originalPayment
                payment["id"] = "preview-repayment-\(index)"
                payment["loanId"] = id
                payment["interestTransactionId"] = "preview-interest-\(index)"
                return payment
            }
            return loan
        }
        page["payableCents"] = 70_000 * count
        let preview = try JSONSerialization.data(withJSONObject: page)
        XCTAssertTrue(try JSONDecoder().decode(LedgerLoanBook.self, from: preview).valid)
        let payload = String(decoding: preview, as: UTF8.self)
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Loan book")
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/loans")
                ready.fulfill()
                return try Self.respond(request, payload)
            }
            try await captureJizhangPreview(hidden ? "loans-private-large-dark" : "loans-375",
                                            ready: ready, appearance: hidden ? .dark : .light, captureBottom: hidden) {
                LedgerLoansView(api: api)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension LedgerInstallmentTests {
    @MainActor func testInstallmentsAt375PointsWithPrivacyAndLargeText() async throws {
        var page = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Self.page.utf8)) as? [String: Any])
        let original = try XCTUnwrap((page["items"] as? [[String: Any]])?.first)
        page["items"] = (0..<8).map { index in
            var plan = original
            let id = "preview-plan-\(index)"
            plan["id"] = id
            plan["purchaseId"] = "preview-purchase-\(index)"
            plan["payments"] = (original["payments"] as? [[String: Any]])?.map { originalPayment in
                var payment = originalPayment
                payment["planId"] = id
                payment["transferId"] = "preview-transfer-\(index)"
                payment["feeTransactionId"] = "preview-fee-\(index)"
                return payment
            }
            return plan
        }
        let preview = try JSONSerialization.data(withJSONObject: page)
        XCTAssertTrue(try JSONDecoder().decode(LedgerInstallmentBook.self, from: preview).valid)
        let payload = String(decoding: preview, as: UTF8.self)
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Installment book")
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/installments")
                ready.fulfill()
                return try Self.respond(request, payload)
            }
            try await captureJizhangPreview(hidden ? "installments-private-large-dark" : "installments-375",
                                            ready: ready, appearance: hidden ? .dark : .light, captureBottom: hidden) {
                LedgerInstallmentsView(api: api)
                    .environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension SavingsGoalTests {
    @MainActor func testSavingsGoalAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Savings overview")
            let historyReady = expectation(description: "Savings history after scrolling")
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url?.path == "/api/v1/financial-goals" {
                    ready.fulfill()
                    return try Self.respond(request, Self.page)
                }
                XCTAssertEqual(request.url?.path, "/api/v1/financial-goals/entries")
                XCTAssertTrue(request.url?.query?.contains("goal=reserve") == true)
                historyReady.fulfill()
                return try Self.respond(request, Self.entries)
            }
            try await captureJizhangPreview(hidden ? "savings-private-large-dark" : "savings-375", ready: ready,
                                            bottomReady: historyReady, appearance: hidden ? .dark : .light, captureBottom: hidden) {
                SavingsGoalView(api: api).environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension FixedExpenseTests {
    @MainActor func testFixedExpenseOriginalsAfterAnotherDeviceChangesCountAt375Points() async throws {
        let api = try api()
        let transfers = try XCTUnwrap(api.offlineBills?.transfers)
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        privacy.isBalanceHidden = false
        let ready = expectation(description: "固定支出原单和账户分类")
        ready.expectedFulfillmentCount = 3
        let query = LedgerEntriesQuery(bills: LedgerBillQuery(accountId: "cash", from: 1796054400000,
                                                              to: 1798732800000), filter: .fixedExpense)
        let path = "/api/v1" + query.path()
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            let response: String
            switch url.path {
            case "/api/v1/ledger-entries":
                XCTAssertEqual(url.path + "?" + (url.query ?? ""), path)
                response = LedgerEntriesFixture.fixedExpenses()
            case "/api/v1/accounts": response = LedgerEntriesFixture.accounts
            case "/api/v1/categories": response = LedgerEntriesFixture.categories
            default: throw URLError(.badURL)
            }
            ready.fulfill()
            return try Self.respond(request, response)
        }
        try await captureJizhangPreview("monthly-fixed-originals-changed-375", ready: ready, appearance: .light) {
            LedgerEntriesView(api: api, query: query, expectedCount: 3)
                .environmentObject(transfers).environment(\.dynamicTypeSize, .large)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testFixedExpensesAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: "Fixed expense overview")
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/recurring/fixed-expenses")
                ready.fulfill()
                return try Self.respond(request, Self.page)
            }
            try await captureJizhangPreview(hidden ? "fixed-private-large-dark" : "fixed-375", ready: ready,
                                            appearance: hidden ? .dark : .light, captureBottom: hidden) {
                FixedExpensesView(api: api).environment(\.dynamicTypeSize, hidden ? .accessibility1 : .large)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

extension SpendingAlertsStoreTests {
    @MainActor func testSpendingAlertsAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for (name, hidden, dark, payload) in [
            ("alerts-375", false, false, SpendingAlertsTests.page),
            ("alerts-large-dark", false, true, SpendingAlertsTests.page),
            ("alerts-private-large-dark", true, true, SpendingAlertsTests.page),
            ("alerts-empty", false, false, SpendingAlertsTests.empty)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = expectation(description: name)
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/spending-alerts")
                ready.fulfill()
                return try Self.respond(request, payload)
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                SpendingAlertsView(api: api).environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.jizhangAccountScope, api.baseURL.absoluteString + "|fixture")
            }
        }
        let page = try JSONDecoder().decode(SpendingAlertsPage.self, from: Data(SpendingAlertsTests.page.utf8))
        try await captureJizhangPreview("alerts-settings-375", wrapsInNavigationStack: false, appearance: .light) {
            SpendingAlertEditor(page: page) { _ in
                XCTFail("Preview must not write settings")
                return false
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
