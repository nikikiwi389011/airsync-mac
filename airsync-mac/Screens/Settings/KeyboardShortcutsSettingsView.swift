import SwiftUI

struct KeyboardShortcutsSettingsView: View {
    @ObservedObject var appState = AppState.shared
    @State private var canUseMediaKeys = MacRemoteManager.shared.isAccessibilityTrusted()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsHeaderView(title: "Keyboard Shortcuts", icon: "keyboard")

                VStack(spacing: 12) {
                    ForEach(AppShortcuts.all) { definition in
                        shortcutRow(definition)
                    }
                }
                .padding()
                .glassBoxIfAvailable(radius: 18)

                if !canUseMediaKeys {
                    HStack {
                        Text("F7 to F12 are media keys on most Mac keyboards. Hold Fn with the phone shortcuts, or allow Accessibility to use them without Fn.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        GlassButtonView(label: "Allow", systemImage: "accessibility", action: {
                            MacRemoteManager.shared.requestAccessibilityPermission()
                        })
                    }
                }

                Text("Global shortcuts work anywhere on your Mac, even while AirSync isn't focused. In-App shortcuts only work while AirSync is the active app.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canUseMediaKeys = MacRemoteManager.shared.isAccessibilityTrusted()
        }
    }

    @ViewBuilder
    private func shortcutRow(_ definition: AppShortcutDefinition) -> some View {
        HStack {
            Label(definition.name, systemImage: definition.icon)

            Spacer()

            Text(definition.displayString)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassBoxIfAvailable(radius: 6)

            Picker("", selection: Binding(
                get: { appState.scope(for: definition.id) },
                set: { appState.setScope($0, for: definition) }
            )) {
                Text(definition.globalOnly ? "Off" : "In-App").tag(ShortcutScope.inApp)
                Text("Global").tag(ShortcutScope.global)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
        }
    }
}
