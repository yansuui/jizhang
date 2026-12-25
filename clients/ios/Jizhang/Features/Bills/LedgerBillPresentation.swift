import SwiftUI

extension View {
    /// A native presentation owns the entire screen, including navigation and the tab bar.
    /// The source view remains mounted so its query, loaded pages and scroll position survive.
    @MainActor
    func ledgerBillDetail(api: APIClient, selection: Binding<LedgerBillSelection?>,
                          metadata: LedgerMetadata) -> some View {
        modifier(LedgerBillPresentation(api: api, selection: selection, metadata: metadata))
    }
}

@MainActor private struct LedgerBillPresentation: ViewModifier {
    let api: APIClient
    @Binding var selection: LedgerBillSelection?
    let metadata: LedgerMetadata

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selection) { bill in
            LedgerBillDetailOverlay(api: api, transactionID: bill.id, metadata: metadata,
                                    onDismiss: { selection = nil })
                // The dimming belongs to the native presentation, not a black view which slides
                // upwards with the card. Keep the originating screen mounted underneath it.
                .presentationBackground(Color.black.opacity(0.35))
                .presentationBackgroundInteraction(.disabled)
                .interactiveDismissDisabled()
                .accessibilityAction(.escape) { selection = nil }
        }
        .transaction(value: selection?.id) { transaction in
            // UIKit's default fullScreenCover slide also animates a transparent/black host layer.
            // Suppress just visibility transitions, not later card updates or source scroll motion.
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}
