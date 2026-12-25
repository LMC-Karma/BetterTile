// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// A drawn, moving example of a feature that has no recording.
/// It shows invented windows only. It never reads the desktop.
struct SetupFeaturePicture: View {
    let feature: SetupFeature
    @State private var icons: [NSImage?] = []
    @State private var isCovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let stepSeconds = 1.8

    var body: some View {
        Color.clear
            .aspectRatio(SetupClip.aspectRatio, contentMode: .fit)
            .background { SwitchingBackdrop(teal: feature == .desktopBar || feature == .workspaces) }
            .overlay {
                if reduceMotion || isCovered {
                    example(step: 1)
                } else {
                    TimelineView(.periodic(from: .now, by: Self.stepSeconds)) { context in
                        example(step: Int(context.date.timeIntervalSinceReferenceDate / Self.stepSeconds))
                    }
                }
            }
            // The Desktop Bar example is the real bar. Its buttons do nothing here.
            .allowsHitTesting(false)
            .environment(\.colorScheme, .dark)
            .clipShape(.settings(SettingsRadius.inner))
            .overlay {
                RoundedRectangle.settings(SettingsRadius.inner).strokeBorder(SettingsColor.groupBorder, lineWidth: 0.5)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Example of \(feature.title)")
            .onAppear { if icons.isEmpty { icons = switchingSampleIcons() } }
            // SwiftUI keeps the timeline running behind other windows.
            // What’s New can replace an open Setup window, so the closed one must not count.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) {
                guard Self.isInside($0.object as? NSWindow) else { return }
                isCovered = !NSApp.windows.contains { Self.isInside($0) && $0.occlusionState.contains(.visible) }
            }
    }

    private static func isInside(_ window: NSWindow?) -> Bool {
        window?.contentViewController is NSHostingController<SetupAssistantView>
    }

    @ViewBuilder private func example(step: Int) -> some View {
        let turn = step % 3
        switch feature {
        case .switcher:
            switching(.switcher, highlight: turn, scale: 1.35)
        case .previews:
            VStack(spacing: 14) {
                WindowPreviewExample(icon: icons.first ?? nil).scaleEffect(1.2).padding(.bottom, 14)
                dock
            }
        case .desktopBar:
            VStack(spacing: 16) {
                DesktopDiagram(screen: SwitchingSamples.screen, frames: SwitchingSamples.items(selected: turn)[turn].frames, icons: icons)
                    .frame(width: 240, height: 160)
                    .padding(12).dockGlass(radius: 20)
                switching(.desktopBar, highlight: turn, scale: 1.1).frame(height: 62)
            }
        case .workspaces: workspaces(restored: step % 4)
        case .focus: focus(on: step % 2)
        case .glide: glide(step: turn)
        case .presets: presets(selected: turn)
        case .snap, .resize, .wheel, .keys, .saved, .repair: EmptyView()
        }
    }

    private func switching(_ page: SwitchingPage, highlight: Int, scale: CGFloat) -> some View {
        SwitchingExample(page: page, style: .numbers, switcher: .grid, axis: .horizontal, options: nil,
                         appearance: .init(), sampleIcons: icons, highlight: highlight, tourScale: scale)
            .animation(.snappy, value: highlight)
    }

    private var dock: some View {
        HStack(spacing: 10) {
            ForEach(icons.indices, id: \.self) { index in
                if let icon = icons[index] {
                    Image(nsImage: icon).resizable().frame(width: 38, height: 38)
                        .overlay(alignment: .bottomTrailing) {
                            if index == 0 {
                                Image(systemName: "cursorarrow").font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white).shadow(radius: 2).offset(x: 6, y: 8)
                            }
                        }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .dockGlass(radius: 18)
    }

    /// The windows return one desktop at a time.
    private func workspaces(restored: Int) -> some View {
        let items = SwitchingSamples.items(selected: 0)
        return HStack(spacing: 14) {
            ForEach(items.indices, id: \.self) { index in
                let isBack = index < restored || reduceMotion
                VStack(spacing: 8) {
                    DesktopDiagram(screen: SwitchingSamples.screen, frames: isBack ? items[index].frames : [], icons: icons,
                                   vacancies: isBack ? [] : items[index].frames)
                        .frame(width: 122, height: 82)
                    Label(SwitchingSamples.titles[index], systemImage: isBack ? "checkmark.circle.fill" : "circle.dotted")
                        .font(.callout.weight(.medium))
                }
                .padding(10).dockGlass(radius: 18)
            }
        }
        .animation(.snappy, value: restored)
    }

    private func focus(on index: Int) -> some View {
        HStack(spacing: 34) {
            ForEach(0..<2, id: \.self) { item in
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                window(item == 0 ? .indigo : .teal)
                    .frame(width: 196, height: 156)
                    .background {
                        shape.fill(Color(nsColor: FocusEffectColor.blue.nsColor)).padding(-5).blur(radius: 16)
                            .opacity(item == index ? 0.95 : 0)
                    }
                    .overlay {
                        shape.strokeBorder(Color(nsColor: FocusEffectColor.blue.nsColor), lineWidth: 3).padding(-3)
                            .opacity(item == index ? 1 : 0)
                    }
                    .overlay { shape.fill(.black.opacity(item == index ? 0 : 0.35)) }
            }
        }
        .animation(.easeInOut(duration: 0.45), value: index)
    }

    private func glide(step: Int) -> some View {
        GeometryReader { proxy in
            let inset: CGFloat = 12
            let half = CGSize(width: proxy.size.width / 2 - inset * 1.5, height: proxy.size.height - inset * 2)
            let frame: CGRect = switch step {
            case 0: CGRect(x: proxy.size.width * 0.3, y: proxy.size.height * 0.2, width: 210, height: 150)
            case 1: CGRect(x: inset, y: inset, width: half.width, height: half.height)
            default: CGRect(x: inset * 2 + half.width, y: inset, width: half.width, height: half.height)
            }
            window(.indigo)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .animation(.spring(response: 0.55, dampingFraction: 0.82), value: step)
        }
    }

    private func presets(selected: Int) -> some View {
        HStack(spacing: 22) {
            ForEach(Array(LayoutWheelPreset.builtIns.enumerated()), id: \.element.id) { index, preset in
                VStack(spacing: 10) {
                    LayoutWheelPictureView(picture: .init(preset.contents), side: 124)
                    Text(preset.name).font(.callout.weight(index == selected ? .semibold : .regular)).lineLimit(1)
                }
                .scaleEffect(index == selected ? 1.08 : 0.94)
                .opacity(index == selected ? 1 : 0.7)
            }
        }
        .animation(.snappy, value: selected)
    }

    private func window(_ tint: Color) -> some View {
        SampleWindowFill(tint: tint, cornerRadius: 12).shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}
