// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import SwiftUI

/// The results in the sidebar, grouped by page. The search field keeps the keyboard focus: Up and Down move
/// the selection from there, and Return opens it.
struct SettingsSearchResultsList: View {
    let search: SettingsSearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: SettingsSpacing.s3) {
                    ForEach(search.sections) { section in
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsSearchPageRow(section: section, search: search)
                                .id(SettingsSearchKey.page(section.page))
                            ForEach(section.results) { result in
                                SettingsSearchResultRow(result: result, search: search).id(result.key)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, SettingsSpacing.s1)
            }
            .onChange(of: search.selection) { _, selection in
                guard let selection else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { proxy.scrollTo(selection) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results")
    }
}

/// The page above its results. It is a result itself when its name matches.
private struct SettingsSearchPageRow: View {
    let section: SettingsSearchModel.Section
    let search: SettingsSearchModel

    var body: some View {
        let key = SettingsSearchKey.page(section.page)
        Button { search.choose(key) } label: {
            HStack(spacing: SettingsSpacing.s2) {
                SidebarGlyph(destination: section.page)
                SettingsSearchMarkedText(text: section.page.rawValue, ranges: section.pageResult?.titleRanges ?? [])
                    .font(SettingsFont.headline)
                    .foregroundStyle(SettingsColor.text1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: SettingsMetrics.sidebarRowHeight)
            .modifier(SettingsSearchResultChrome(isSelected: search.selection == key))
        }
        .buttonStyle(.plain)
    }
}

struct SettingsSearchResultRow: View {
    let result: SettingsSearchModel.Result
    let search: SettingsSearchModel
    /// Names the page too, for a list that is not grouped by page.
    var namesPage = false

    private var place: String? {
        namesPage ? [result.key.kind == .page ? nil : result.key.page.rawValue, result.place].compactMap { $0 }.joined(separator: " › ")
            : result.place
    }

    var body: some View {
        Button { search.choose(result.key) } label: {
            VStack(alignment: .leading, spacing: 1) {
                SettingsSearchMarkedText(text: result.key.title, ranges: result.titleRanges)
                    .font(SettingsFont.control)
                    .foregroundStyle(SettingsColor.text1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let place, !place.isEmpty {
                    Text(place)
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            // Results line up under the page name.
            .padding(.leading, namesPage ? 0 : SettingsMetrics.sidebarGlyph + SettingsSpacing.s2)
            .modifier(SettingsSearchResultChrome(isSelected: search.selection == result.key))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fullName)
        .settingsRowTestHook(fullName)
    }

    private var fullName: String {
        [result.key.title, result.place, result.key.kind == .page ? nil : result.key.page.rawValue]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

private struct SettingsSearchResultChrome: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle.settings(SettingsRadius.tile)
        content
            .padding(.horizontal, SettingsSpacing.s2)
            .background { if isHovered, !isSelected { shape.fill(SettingsColor.neutralChoice) } }
            .settingsSelection(.navigation, isSelected: isSelected, in: shape)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The page column when nothing matches: what was typed, the closest results, and a way back.
struct SettingsSearchEmptyState: View {
    let search: SettingsSearchModel

    var body: some View {
        VStack(spacing: SettingsSpacing.s4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(SettingsColor.text2)
                .accessibilityHidden(true)
            VStack(spacing: SettingsSpacing.s1) {
                Text("No results for “\(search.phrase)”")
                    .font(SettingsFont.itemTitle)
                    .foregroundStyle(SettingsColor.text1)
                Text(search.closest.isEmpty ? "Try another word, or pick a page in the sidebar." : "These settings come closest.")
                    .font(SettingsFont.control)
                    .foregroundStyle(SettingsColor.text2)
            }
            .multilineTextAlignment(.center)
            if !search.closest.isEmpty {
                VStack(spacing: 2) {
                    ForEach(search.closest) { SettingsSearchResultRow(result: $0, search: search, namesPage: true) }
                }
                .padding(SettingsRadius.group - SettingsRadius.tile)
                .frame(width: 320)
                .settingsGroupSurface(RoundedRectangle.settings(SettingsRadius.group))
            }
            Button("Clear Search") { search.phrase = "" }
                .buttonBorderShape(.capsule)
        }
        .padding(SettingsSpacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
