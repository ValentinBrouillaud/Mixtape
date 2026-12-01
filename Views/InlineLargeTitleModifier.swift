//
//  InlineLargeTitleModifier.swift
//  Mixtape
//
//  Native large navigation titles and floating toolbar controls (iOS).
//


#if os(iOS)
import SwiftUI

@available(iOS 17.0, *)
struct InlineLargeTitleModifier<TrailingContent: View>: ViewModifier {
    let title: LocalizedStringKey
    let trailingContent: TrailingContent
    var showsTrailingContent = true

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { headerToolbar }
    }

    @ToolbarContentBuilder
    private var headerToolbar: some ToolbarContent {
        if showsTrailingContent {
            ToolbarItem(placement: .topBarTrailing) { trailingContent }
        }
    }

}

@available(iOS 17.0, *)
extension View {
    func inlineLargeTitle<TrailingContent: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder trailing: () -> TrailingContent
    ) -> some View {
        modifier(InlineLargeTitleModifier(
            title: title,
            trailingContent: trailing()
        ))
    }

    func inlineLargeTitle(_ title: LocalizedStringKey) -> some View {
        modifier(InlineLargeTitleModifier(
            title: title,
            trailingContent: EmptyView(),
            showsTrailingContent: false
        ))
    }
}
#endif
