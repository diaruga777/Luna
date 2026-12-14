import SwiftUI

struct WallpaperAutomationGuide: View {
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
                    Text("After saving, open the shortcut in Shortcuts. Tap the arrow next to Luna Wallpaper, then turn on Automation.")
                        .fixedSize(horizontal: false, vertical: true)
                    preview
                        .dynamicTypeSize(...DynamicTypeSize.large)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .frame(minHeight: 224)
                    Text("To run only on wallpaper updates, filter by title “\(ReminderChangeNotifications.title)”.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                .accessibilityIdentifier("wallpaper-automation-add")
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
            }
            .navigationTitle("Turn on Auto-Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task(id: staticPreview) {
            guard !staticPreview else { return }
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
