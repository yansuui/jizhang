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
    /// One expense uses the server's remainder. With multiple expenses, group by receipt ID:
    /// count selected confirmed shares, or the gross amount once for a fully selected group.
    private static func remainingCents(for originals: [LedgerTransaction], total: Int64) -> Int64? {
        if originals.count == 1 {
            guard let summary = originals[0].refundSummary, summary.attributedRefundCents != nil else { return nil }
            return summary.remainingRefundableCents
        }
        var groups: [String: [LedgerRefundDetail]] = [:]
        for original in originals {
            guard let summary = original.refundSummary, summary.refundCount > 0 else { continue }
            guard let details = original.refundDetails, details.count == summary.refundCount,
                  Set(details.map(\.id)).count == details.count else { return nil }
            for detail in details {
                guard detail.amountCents > 0, !detail.id.isEmpty else { return nil }
                groups[detail.id, default: []].append(detail)
            }
        }

        var remaining = total
        for group in groups.values {
            guard let first = group.first, group.allSatisfy({
                $0.amountCents == first.amountCents && $0.originalCount == first.originalCount &&
                $0.attribution == first.attribution
            }) else { return nil }
            let used: Int64
            switch first.attribution {
            case "direct", "split":
                guard let count = first.originalCount, group.count <= count else { return nil }
                var sum: Int64 = 0
                for detail in group {
                    guard let share = detail.originalAmount, share <= first.amountCents - sum else { return nil }
                    sum += share
                }
                if group.count == count && sum != first.amountCents { return nil }
                used = sum
            case "shared":
                guard group.count == first.originalCount else { return nil }
                used = first.amountCents
            case nil:
                // Legacy responses lack the group size. Retain ID deduplication only when
                // the same receipt is actually visible on multiple selected expenses.
                guard group.count > 1 else { return nil }
                used = first.amountCents
            default:
                return nil
            }
            guard used < remaining else { return nil }
            remaining -= used
        }
        return remaining
    }

    static func options(for originals: [LedgerTransaction]) -> [RefundQuickAmountOption] {
        let valid = originals.filter { $0.type == .expense && !$0.isRefund && $0.amountCents > 0 }
        guard !valid.isEmpty, valid.count == originals.count, Set(valid.map(\.id)).count == valid.count else { return [] }

        var totalOriginalCents: Int64 = 0
        for original in valid {
            let (sum, overflow) = totalOriginalCents.addingReportingOverflow(original.amountCents)
            guard !overflow, sum <= Int64.max - 2 else { return [] }
            totalOriginalCents = sum
        }

        var candidates: [(id: String, title: String, cents: Int64)] = []

        // 1. Most recent historical refund amount (single original expense only — ideal for daily cashback).
        if valid.count == 1, let summary = valid[0].refundSummary, summary.remainingRefundableCents != nil,
           let details = valid[0].refundDetails, details.count == summary.refundCount {
            let latest = details.enumerated().max { lhs, rhs in
                if lhs.element.date != rhs.element.date {
                    return lhs.element.date < rhs.element.date
                }
                return lhs.offset < rhs.offset
            }?.element
            if let lastCents = latest?.originalAmount, lastCents > 0 {
                candidates.append(("last", "上次", lastCents))
            }
        }

        // 2. Remaining refundable amount when partially refunded.
        if let remaining = remainingCents(for: valid, total: totalOriginalCents),
           remaining > 0, remaining < totalOriginalCents {
            candidates.append(("remaining", "剩余", remaining))
        }

        // 3. Full amount & standard exact integer-cent fractions (rounded to nearest cent).
        candidates.append(("full", "全额", totalOriginalCents))
        candidates.append(("half", "1/2", (totalOriginalCents + 1) / 2))
        candidates.append(("third", "1/3", (totalOriginalCents + 1) / 3))
        candidates.append(("quarter", "1/4", (totalOriginalCents + 2) / 4))

        var seenCents = Set<Int64>()
        var result: [RefundQuickAmountOption] = []
        for candidate in candidates {
            guard candidate.cents > 0, candidate.cents <= 9_007_199_254_740_991,
                  seenCents.insert(candidate.cents).inserted else { continue }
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
