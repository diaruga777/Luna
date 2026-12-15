import SwiftUI

struct WallpaperAutomationGuide: View {
    let lockScreen: Bool
    let install: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var expanded = false
    @State private var enabled = false
    @State private var tap: Target?
    @State private var ready = false

    private enum Target { case arrow, automation }
    private var staticPreview: Bool { reduceMotion || voiceOver }

    private var canInstall: Bool { ready || staticPreview }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if lockScreen {
                        Text("After adding the shortcut, you can customize your lock screen quick actions to let you quickly add or check off reminders")
                            .fixedSize(horizontal: false, vertical: true)
                        LockScreenGuide(staticPreview: staticPreview, ready: $ready)
                            .allowsHitTesting(false)
                    } else {
                        Text("After adding the shortcut, turn on automations. Luna uses silent notifications when info changes and your shortcut has to be active to update.")
                            .fixedSize(horizontal: false, vertical: true)
                        preview
                            .dynamicTypeSize(...DynamicTypeSize.large)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .frame(minHeight: 224)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(action: install) {
                    Text("Add Shortcut")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(canInstall ? Color(uiColor: .init {
                            $0.userInterfaceStyle == .dark ? RemindersStyle.night : .white
                        }) : .secondary)
                        .background(Color(uiColor: canInstall ? RemindersStyle.accent : .tertiarySystemFill),
                                    in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canInstall)
                .accessibilityIdentifier(lockScreen ? "wallpaper-lock-screen-add" : "wallpaper-automation-add")
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
            }
            .navigationTitle(lockScreen ? "Add to lock screen" : "Turn on Auto-Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task(id: staticPreview) {
            guard !lockScreen, !staticPreview else { return }
            try? await play()
        }
    }

    private var preview: some View {
        let open = expanded || staticPreview
        let on = enabled || staticPreview
        return VStack(alignment: .leading, spacing: 9) {
            if !on {
                Label("Automation is turned off", systemImage: "clock.badge.xmark")
                    .font(.footnote)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: Capsule())
            }
            Label {
                VStack(alignment: .leading, spacing: 6) {
                    Text("When I receive a notification from")
                    HStack(spacing: 8) {
                        Text("Luna Wallpaper")
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        Image(systemName: "plus")
                        Image(systemName: "chevron.right.circle")
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .overlay { pulse(.arrow) }
                    }
                    .foregroundStyle(.blue)
                }
            } icon: {
                Image(systemName: "bell.fill").foregroundStyle(on ? Color.red : .secondary)
            }
            .font(.headline)
            Divider()
            Label("Add Filter", systemImage: "plus.circle").foregroundStyle(.blue)
            if open {
                Divider()
                Toggle("Automation", isOn: .constant(on))
                    .overlay(alignment: .trailing) { pulse(.automation).offset(x: -4) }
            }
            if on {
                Divider()
                Toggle("Notify", isOn: .constant(false))
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(on ? 1 : 0),
                    in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(.secondary.opacity(on ? 0.2 : 0.55), style: StrokeStyle(lineWidth: 1, dash: on ? [] : [5, 4]))
        }
        .animation(staticPreview ? nil : .easeInOut(duration: 0.28), value: expanded)
        .animation(staticPreview ? nil : .easeInOut(duration: 0.28), value: enabled)
    }

    private func pulse(_ target: Target) -> some View {
        Circle().fill(.blue.opacity(0.2))
            .stroke(.blue, lineWidth: 2)
            .frame(width: 40, height: 40)
            .scaleEffect(tap == target ? 1 : 0.55)
            .opacity(tap == target ? 1 : 0)
            .animation(staticPreview ? nil : .easeInOut(duration: 0.24), value: tap)
    }

    private func play() async throws {
        while !Task.isCancelled {
            tap = nil
            enabled = false
            expanded = false
            try await Task.sleep(for: .milliseconds(650))
            tap = .arrow
            try await Task.sleep(for: .milliseconds(600))
            expanded = true
            tap = nil
            try await Task.sleep(for: .milliseconds(750))
            tap = .automation
            try await Task.sleep(for: .milliseconds(600))
            enabled = true
            tap = nil
            try await Task.sleep(for: .milliseconds(500))
            ready = true
            try await Task.sleep(for: .seconds(2))
        }
    }
}

private struct LockScreenGuide: View {
    let staticPreview: Bool
    @Binding var ready: Bool

    private enum Step: CaseIterable {
        case hold, gallery, remove, add, controls, choose, shortcuts, selected, done, finished
    }

    @State private var current = Step.hold
    @State private var touching = false
    private var step: Step { staticPreview ? .finished : current }
    private static let wallpaper = ReminderWallpaper.sample(.reminders)

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                phone
                    .scaleEffect(step == .gallery ? 0.76 : 1)
                    .offset(y: step == .gallery ? -16 : 0)
                if step == .gallery {
                    Text("Customize").font(.subheadline.bold())
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .overlay { pulse(.gallery) }
                        .offset(y: 150)
                }
                if step == .controls || step == .shortcuts {
                    picker.transition(.move(edge: .bottom).combined(with: .opacity))
                } else if step == .choose || step == .selected {
                    shortcutCard.transition(.scale.combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 356)
            .dynamicTypeSize(.large)
            .clipped()
            .accessibilityHidden(true)
            if staticPreview {
                Text("Hold the Lock Screen and tap Customize. Remove a control, tap +, then select Run Shortcut. Tap Choose, pick New Quick Reminder, close the card and tap Done.")
                    .font(.footnote)
            }
        }
        .task(id: staticPreview) {
            guard !staticPreview else { return }
            do {
                while !Task.isCancelled {
                    for next in Step.allCases {
                        withAnimation(.easeInOut(duration: 0.28)) { current = next }
                        if next == .finished {
                            ready = true
                            try await Task.sleep(for: .seconds(2))
                        } else {
                            try await Task.sleep(for: .milliseconds(720))
                            touching = true
                            try await Task.sleep(for: .milliseconds(next == .hold ? 950 : 500))
                            touching = false
                        }
                    }
                }
            } catch { return }
        }
    }

    private var phone: some View {
        ZStack {
            if let wallpaper = Self.wallpaper {
                Image(uiImage: wallpaper).resizable()
            }
            if step == .hold { pulse(.hold) }
            if step == .remove || step == .add || step == .done {
                VStack {
                    HStack {
                        Text("Cancel")
                        Spacer()
                        Text("Done").padding(5).background(.blue, in: Capsule()).overlay { pulse(.done) }
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        if step == .remove {
                            Image(systemName: "minus.circle.fill")
                                .overlay { pulse(.remove) }.offset(x: -10, y: -10)
                        } else if step == .add {
                            Image(systemName: "plus").frame(width: 26, height: 26)
                                .background(.black.opacity(0.9), in: Circle()).overlay { pulse(.add) }
                        }
                    }
                    .padding(.trailing, 3)
                }
                .font(.system(size: 11, weight: .bold))
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 14)
                .foregroundStyle(.white)
            }
            if [.choose, .shortcuts, .selected, .done, .finished].contains(step) {
                appIcon.frame(width: 26, height: 26).position(x: 140, y: 328)
            }
            if step == .selected { pulse(.selected).offset(y: 108) }
        }
        .frame(width: 164, height: 356)
        .clipShape(RoundedRectangle(cornerRadius: 25))
    }

    private var appIcon: some View {
        Image(uiImage: WallpaperShortcutTile.appIcon ?? UIImage())
            .resizable().clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var picker: some View {
        VStack(spacing: 18) {
            Capsule().fill(.secondary).frame(width: 34, height: 4)
            Label(step == .controls ? "Search Controls" : "Search Shortcuts", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(8)
                .background(.quaternary, in: Capsule())
            if step == .controls {
                HStack(alignment: .top, spacing: 16) {
                    control("timer", "Timer")
                    control("square.stack.3d.up.fill", "Run Shortcut").overlay { pulse(.controls) }
                    control("camera.fill", "Camera")
                }
            } else {
                Text("My Shortcuts").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    VStack(alignment: .leading) {
                        appIcon.frame(width: 28, height: 28)
                        Text("New Quick Reminder").font(.caption.bold())
                    }
                    .padding(12).background(.blue, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.white).overlay { pulse(.shortcuts) }
                    Spacer()
                }
            }
            Spacer()
        }
        .padding(16).frame(maxWidth: 280).frame(height: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .offset(y: 28)
    }

    private func control(_ symbol: String, _ name: LocalizedStringKey) -> some View {
        VStack {
            Image(systemName: symbol).frame(width: 42, height: 42).background(.quaternary, in: Circle())
            Text(name).font(.caption)
        }
    }

    private var shortcutCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if let icon = WallpaperShortcutsViewController.icon {
                    Image(uiImage: icon).resizable().frame(width: 28, height: 28)
                }
                Text("Run Shortcut").font(.headline)
            }
            HStack {
                Text("Shortcut")
                Spacer()
                Text(step == .choose ? "Choose" : "New Quick Reminder")
                    .foregroundStyle(.blue).overlay { pulse(.choose) }
            }
            .font(.subheadline).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(16).frame(maxWidth: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private func pulse(_ target: Step) -> some View {
        let visible = touching && step == target
        return Circle().fill(.blue.opacity(0.2)).stroke(.blue, lineWidth: 2)
            .frame(width: 36, height: 36)
            .scaleEffect(visible ? 1 : 0.55)
            .opacity(visible ? 1 : 0)
            .animation(staticPreview ? nil : .easeInOut(duration: 0.24), value: visible)
    }
}
