import CryptoKit
import Foundation
import SwiftUI

private struct JizhangAccountScopeKey: EnvironmentKey {
    static let defaultValue = "default"
}

extension EnvironmentValues {
    /// Stable per-server + per-user scope key for local UX conveniences (such as pinned refund
    /// sources) so switching accounts or servers never leaks items across ledgers.
    var jizhangAccountScope: String {
        get { self[JizhangAccountScopeKey.self] }
        set { self[JizhangAccountScopeKey.self] = newValue }
    }
}

/// Persists pinned and recently linked original expense IDs per account scope so recurring
/// cashback/recharge bills stay one tap away at the top of the Refund workflow.
@MainActor
final class RefundSourcePinStore: ObservableObject {
    static let shared = RefundSourcePinStore()
    static let maxPinnedCount = 20
    static let maxRecentCount = 8

    @Published private(set) var version = 0

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func pinnedIds(scope: String) -> [String] {
        defaults.stringArray(forKey: storageKey(prefix: "jizhang.refund.pins.", scope: scope)) ?? []
    }

    /// Recently linked original expenses excluding any ID already promoted to pinned.
    func recentIds(scope: String) -> [String] {
        let pinned = Set(pinnedIds(scope: scope))
        let raw = defaults.stringArray(forKey: storageKey(prefix: "jizhang.refund.recents.", scope: scope)) ?? []
        return raw.filter { !pinned.contains($0) }
    }

    func isPinned(_ id: String, scope: String) -> Bool {
        pinnedIds(scope: scope).contains(id)
    }

    func togglePin(_ id: String, scope: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var current = pinnedIds(scope: scope)
        if let idx = current.firstIndex(of: trimmed) {
            current.remove(at: idx)
        } else {
            current.insert(trimmed, at: 0)
            if current.count > Self.maxPinnedCount {
                current = Array(current.prefix(Self.maxPinnedCount))
            }
        }
        save(current, prefix: "jizhang.refund.pins.", scope: scope)
    }

    func recordRecent(_ ids: [String], scope: String) {
        let cleaned = ids
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        var current = defaults.stringArray(forKey: storageKey(prefix: "jizhang.refund.recents.", scope: scope)) ?? []
        for id in cleaned.reversed() {
            current.removeAll { $0 == id }
            current.insert(id, at: 0)
        }
        if current.count > Self.maxRecentCount {
            current = Array(current.prefix(Self.maxRecentCount))
        }
        save(current, prefix: "jizhang.refund.recents.", scope: scope)
    }

    /// Removes a deleted/invalid transaction ID from both pinned and recent lists.
    func remove(_ id: String, scope: String) {
        var pins = pinnedIds(scope: scope)
        let hadPin = pins.contains(id)
        pins.removeAll { $0 == id }

        var recents = defaults.stringArray(forKey: storageKey(prefix: "jizhang.refund.recents.", scope: scope)) ?? []
        let hadRecent = recents.contains(id)
        recents.removeAll { $0 == id }

        guard hadPin || hadRecent else { return }
        if hadPin {
            defaults.set(pins, forKey: storageKey(prefix: "jizhang.refund.pins.", scope: scope))
        }
        if hadRecent {
            defaults.set(recents, forKey: storageKey(prefix: "jizhang.refund.recents.", scope: scope))
        }
        version &+= 1
    }

    private func save(_ ids: [String], prefix: String, scope: String) {
        defaults.set(ids, forKey: storageKey(prefix: prefix, scope: scope))
        version &+= 1
    }

    private func storageKey(prefix: String, scope: String) -> String {
        let digest = SHA256.hash(data: Data(scope.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return prefix + hex
    }
}

/// Hydrates live server-authoritative transaction details (including `refundSummary` and
/// `refundDetails`) for pinned, recent, or selected original expense IDs.
enum RefundSourceDetailLoader {
    @MainActor
    static func load(
        ids: [String],
        api: APIClient,
        pinStore: RefundSourcePinStore,
        scope: String
    ) async -> [LedgerTransaction] {
        var uniqueOrdered: [String] = []
        var seen = Set<String>()
        for id in ids where !id.isEmpty && seen.insert(id).inserted {
            uniqueOrdered.append(id)
        }
        guard !uniqueOrdered.isEmpty else { return [] }

        var resolved: [String: LedgerTransaction] = [:]
        var pruneIds: [String] = []

        enum Outcome {
            case valid(LedgerTransaction)
            case prune(String)
            case transientFailure
        }

        await withTaskGroup(of: Outcome.self) { group in
            for id in uniqueOrdered {
                group.addTask {
                    guard !Task.isCancelled else { return .transientFailure }
                    do {
                        let tx: LedgerTransaction = try await api.request("/transactions/" + LedgerURL.segment(id))
                        if tx.type == .expense && !tx.isRefund {
                            return .valid(tx)
                        }
                        return .prune(id)
                    } catch let error as APIError where error.status == 404 {
                        return .prune(id)
                    } catch {
                        // Transient network failures keep the pin intact for the next reload.
                        return .transientFailure
                    }
                }
            }
            for await outcome in group {
                switch outcome {
                case .valid(let tx):
                    resolved[tx.id] = tx
                case .prune(let id):
                    pruneIds.append(id)
                case .transientFailure:
                    break
                }
            }
        }

        guard !Task.isCancelled else { return [] }
        for id in pruneIds {
            pinStore.remove(id, scope: scope)
        }
        return uniqueOrdered.compactMap { resolved[$0] }
    }
}

struct RefundQuickAmountOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let cents: Int64
    let amountLabel: String
}

/// Computes exact integer-cent quick refund chips (`上次`, `剩余`, `全额`, `1/2`, `1/3`, `1/4`)
/// from live original expense details. Never emits 0 cents and deduplicates equal amounts by priority.
enum RefundQuickAmountCalculator {
    static func options(for originals: [LedgerTransaction]) -> [RefundQuickAmountOption] {
        let valid = originals.filter { $0.type == .expense && !$0.isRefund && $0.amountCents > 0 }
        guard !valid.isEmpty else { return [] }

        let totalOriginalCents = valid.reduce(Int64(0)) { partial, tx in
            let (sum, overflow) = partial.addingReportingOverflow(tx.amountCents)
            return overflow ? partial : sum
        }
        guard totalOriginalCents > 0 else { return [] }

        let totalRefundedCents = valid.reduce(Int64(0)) { partial, tx in
            let refunded = tx.refundSummary?.totalRefundCents ?? 0
            let (sum, overflow) = partial.addingReportingOverflow(max(0, refunded))
            return overflow ? partial : sum
        }
        let remainingCents = max(0, totalOriginalCents - totalRefundedCents)

        var candidates: [(id: String, title: String, cents: Int64)] = []

        // 1. Most recent historical refund amount (single original expense only — ideal for daily cashback).
        if valid.count == 1, let details = valid[0].refundDetails, !details.isEmpty {
            let latest = details.enumerated().max { lhs, rhs in
                if lhs.element.date != rhs.element.date {
                    return lhs.element.date < rhs.element.date
                }
                return lhs.offset < rhs.offset
            }?.element
            if let lastCents = latest?.amountCents, lastCents > 0 {
                candidates.append(("last", "上次", lastCents))
            }
        }

        // 2. Remaining refundable amount when partially refunded.
        if totalRefundedCents > 0, remainingCents > 0, remainingCents < totalOriginalCents {
            candidates.append(("remaining", "剩余", remainingCents))
        }

        // 3. Full amount & standard exact integer-cent fractions (rounded to nearest cent).
        candidates.append(("full", "全额", totalOriginalCents))
        candidates.append(("half", "1/2", (totalOriginalCents + 1) / 2))
        candidates.append(("third", "1/3", (totalOriginalCents + 1) / 3))
        candidates.append(("quarter", "1/4", (totalOriginalCents + 2) / 4))

        var seenCents = Set<Int64>()
        var result: [RefundQuickAmountOption] = []
        for candidate in candidates {
            guard candidate.cents > 0, seenCents.insert(candidate.cents).inserted else { continue }
            result.append(
                RefundQuickAmountOption(
                    id: candidate.id,
                    title: candidate.title,
                    cents: candidate.cents,
                    amountLabel: LedgerFormat.money(candidate.cents)
                )
            )
        }
        return result
    }
}
