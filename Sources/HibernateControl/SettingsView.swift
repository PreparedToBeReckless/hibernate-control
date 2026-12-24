import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = SettingsModel.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Keep the Mac awake for long encodes, cover the screen and lock keyboard plus trackpad, or hibernate on demand. Close this window and the app stays in the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GlowActionButton(
                    title: "Keep Awake",
                    subtitle: store.keepAwakeActive
                        ? "On — lid can close, encoding keeps running"
                        : "Off — Control + Option + Command + [",
                    systemImage: store.keepAwakeActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                    isActive: store.keepAwakeActive,
                    activeColor: Color.orange,
                    action: { store.toggleKeepAwake() }
                )

                Text(store.keepAwakeStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("If Keep Awake is on and the laptop is on battery, it hibernates at 10% battery no matter the other settings. This saves the current memory state so you can plug in power and resume.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GlowActionButton(
                    title: "Screen & Keyboard Lock",
                    subtitle: store.cleanModeActive
                        ? "On — black screen, display sleeps again after wake, press Control + Option + Command + ] to unlock"
                        : "Off — Control + Option + Command + ]",
                    systemImage: store.cleanModeActive ? "lock.fill" : "lock.open",
                    isActive: store.cleanModeActive,
                    activeColor: Color.cyan,
                    action: { store.toggleCleanMode() }
                )

                Text(store.cleanModeStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Screen Lock works with Keep Awake. Keep Awake can stay on during a lock, and unlocking does not turn it off.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if store.cleanModeNeedsAccessibility {
                    Text("Open System Settings → Privacy & Security → Accessibility and turn on Hibernate Control. If the switch is already on, turn it off and back on. If it is missing, click + and choose /Applications/Hibernate Control.app. Then quit and reopen the app.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(store.backgroundAgentRunning ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(store.backgroundAgentRunning
                         ? "Background service is running (menu bar + shortcuts)"
                         : "Background service is stopped")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart App") {
                        store.restartBackgroundAgent()
                    }
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(store.privilegedHelperReady ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(store.privilegedHelperReady
                         ? "Privileged helper installed — power changes won't ask for your password"
                         : "First power change will ask for your password once to install the helper")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Look for a small moon icon at the top-right of your screen. On MacBooks with a notch, it may be inside the menu bar \"•••\" overflow section.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Enable hibernate", isOn: $store.hibernateEnabled)
                    .onChange(of: store.hibernateEnabled) { _ in store.persist() }

                Toggle("Restore normal sleep (hibernatemode 3) after wake", isOn: $store.restoreAfterWake)
                    .onChange(of: store.restoreAfterWake) { _ in store.persist() }

                Toggle("Eject external drives before hibernate", isOn: $store.ejectDrivesBeforeHibernate)
                    .onChange(of: store.ejectDrivesBeforeHibernate) { _ in store.persist() }

                Text("Safely ejects USB, Thunderbolt, and SD card volumes before sleeping. Network drives are not affected.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Keep awake on power adapter", isOn: $store.keepAwakeOnPowerAdapter)
                    .onChange(of: store.keepAwakeOnPowerAdapter) { value in
                        store.setKeepAwakeOnPowerAdapter(value)
                    }

                Text("Prevents idle sleep while plugged in (pmset -c sleep 0). The Keep Awake button is stronger: it also survives a closed lid.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Start on login", isOn: $store.launchAtLogin)
                    .onChange(of: store.launchAtLogin) { value in
                        store.setLaunchAtLogin(value)
                    }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Keyboard shortcuts")
                        .font(.headline)

                    shortcutRow("Keep Awake", "Control + Option + Command + [")
                    shortcutRow("Hibernate", store.hotKeyDisplayString)
                    shortcutRow("Screen & Keyboard Lock", "Control + Option + Command + ]")

                    Button("Change Hibernate Shortcut…") {
                        store.beginHotKeyCapture()
                    }
                }

                HStack {
                    Button("View pmset in Terminal") {
                        store.showPowerSettingsInTerminal()
                    }
                    Spacer()
                    Button("Stop Background Service") {
                        store.stopBackgroundService()
                    }
                    Button("Quit App") {
                        store.quitApp()
                    }
                }

                HStack {
                    Spacer()
                    Button("Hibernate Now") {
                        store.hibernateNow()
                    }
                    .disabled(!store.hibernateEnabled)
                }

                Text("Quit the app before moving it to Applications. Keep Awake uses caffeinate and disables lid-close sleep until you turn it off or hibernate.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
        .frame(width: 520, height: 760)
        .onAppear {
            store.refreshBackgroundStatus()
        }
    }

    private func shortcutRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(.caption, design: .monospaced))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
        .cornerRadius(6)
    }
}

private struct GlowActionButton: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let isActive: Bool
    let activeColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(isActive ? activeColor : Color.primary)
                    .shadow(color: isActive ? activeColor.opacity(0.9) : .clear, radius: isActive ? 10 : 0)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Text(isActive ? "ON" : "OFF")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((isActive ? activeColor : Color.secondary).opacity(0.2))
                    .cornerRadius(6)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(isActive ? activeColor.opacity(0.20) : Color(nsColor: .quaternaryLabelColor).opacity(0.18))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isActive ? activeColor : Color.clear, lineWidth: 2)
            )
            .shadow(color: isActive ? activeColor.opacity(0.7) : .clear, radius: isActive ? 16 : 0)
        }
        .buttonStyle(.plain)
    }
}
