//
//  LiveSyncSettingsView.swift
//  SettingsFeature
//
//  Connects this device to the live sync relay, which keeps the planner and
//  the study timer the same on every device within a second or so.
//

import SwiftUI
import SyncFeature
import Theme

struct LiveSyncSettingsView: View {
    @Environment(\.palette) private var palette

    @State private var address = ""
    @State private var key = ""
    @State private var isOn = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var confirmTurnOff = false

    private var live: LiveSync { LiveSync.shared }

    var body: some View {
        SettingsPage {
            if isOn { connectedSections } else { setupSections }
        }
        .navigationTitle("Live Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        .confirmationDialog("Turn off Live Sync?", isPresented: $confirmTurnOff, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) {
                Task {
                    await live.turnOff()
                    load()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your plan stays on this device. The planner and timer then sync with your cards, as before.")
        }
    }

    // MARK: - Connected

    @ViewBuilder
    private var connectedSections: some View {
        SettingsSectionHeader(title: "Status")
        SettingsGroup {
            SettingsValueRow(
                title: "Connection",
                value: statusText,
                systemImage: live.isConnected ? "bolt.horizontal.fill" : "bolt.horizontal",
                tone: live.isConnected ? .review : .learning
            )
            SettingsSeparator()
            SettingsValueRow(
                title: "Last synced",
                value: live.lastSync?.formatted(date: .omitted, time: .standard) ?? "Not yet",
                systemImage: "clock",
                tone: .neutral
            )
            SettingsSeparator()
            SettingsValueRow(
                title: "Relay",
                value: address,
                systemImage: "link",
                tone: .info,
                truncation: .middle
            )
        }
        if let problem { SettingsFootnote(problem) }

        SettingsGroup {
            SettingsButtonRow(
                title: "Sync Now",
                systemImage: "arrow.triangle.2.circlepath",
                tone: .accent,
                isBusy: isBusy
            ) {
                Task {
                    isBusy = true
                    await live.refresh()
                    isBusy = false
                }
            }
            .disabled(isBusy)
            SettingsSeparator()
            SettingsButtonRow(
                title: "Turn Off…",
                systemImage: "bolt.horizontal",
                tone: .danger,
                isDestructive: true
            ) {
                confirmTurnOff = true
            }
        }
        .padding(.top, AmgiSpacing.lg)
        SettingsFootnote("The timer, tasks, and video and QBank progress sync here while Vitals is open. Cards and reviews still sync through your sync server.")
    }

    private var statusText: String {
        switch live.status {
        case .off: "Off"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .offline: "Offline"
        case .wrongKey: "Wrong key"
        case .keyNotSet: "Key not set"
        }
    }

    private var problem: String? {
        switch live.status {
        case .off, .connecting, .connected: nil
        case .offline: "Changes made now are kept and sent when the connection is back."
        case .wrongKey: "The relay didn't accept this key. Turn Live Sync off, then enter the same key as SYNC_KEY in Cloudflare."
        case .keyNotSet: "The relay has no key. Set SYNC_KEY in Cloudflare, 16 characters or longer."
        }
    }

    // MARK: - Setup

    @ViewBuilder
    private var setupSections: some View {
        SettingsSectionHeader(title: "Relay address")
        SettingsGroup {
            TextField(
                "Relay address",
                text: $address,
                prompt: Text("https://vitals-relay.yourname.workers.dev")
                    .foregroundStyle(palette.textTertiary)
            )
            .keyboardType(.URL)
            .modifier(LiveSyncFieldStyle())
        }
        SettingsSectionHeader(title: "Key")
        SettingsGroup {
            SecureField(
                "Key",
                text: $key,
                prompt: Text("The SYNC_KEY you chose").foregroundStyle(palette.textTertiary)
            )
            .modifier(LiveSyncFieldStyle())
        }
        SettingsFootnote(errorMessage ?? "Enter the same address and key on every device. The key needs at least \(LiveSyncConfig.minimumKeyLength) characters.")

        SettingsGroup {
            SettingsButtonRow(
                title: "Connect",
                systemImage: "bolt.horizontal",
                tone: .accent,
                isBusy: isBusy,
                action: connect
            )
            .disabled(isBusy || address.isEmpty || trimmedKey.count < LiveSyncConfig.minimumKeyLength)
        }
        .padding(.top, AmgiSpacing.lg)
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension LiveSyncSettingsView {
    func load() {
        let config = LiveSyncConfig.load()
        isOn = config != nil
        if let config { address = config.address }
        key = ""
    }

    func connect() {
        Task {
            isBusy = true
            errorMessage = nil
            do {
                try await live.turnOn(address: address, key: trimmedKey)
                load()
            } catch {
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
    }
}

private struct LiveSyncFieldStyle: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .amgiFont(.body)
            .foregroundStyle(palette.textPrimary)
            .labelsHidden()
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, AmgiSpacing.lg)
            .padding(.vertical, AmgiSpacing.md)
            .frame(minHeight: 44)
    }
}

#if DEBUG

// MARK: - Preview

#Preview {
    NavigationStack { LiveSyncSettingsView() }
}
#endif
