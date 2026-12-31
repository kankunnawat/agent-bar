import AgentBarCore
import ServiceManagement
import SwiftUI

/// Settings in the menu's own language: flat sections split by hairlines,
/// the 13/11 type scale, no grouped cards. The primary account is pinned in
/// its own row, and the alert marks are set on the same meter the menu draws.
struct SettingsView: View {
    @Bindable var store: UsageStoreSettingsAdapter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            section("Accounts") { accounts }
            Divider()
            section("General") { general }
            Divider()
            section("Alerts") { alerts }
            Divider()
            section("Service status") { serviceStatus }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private var accounts: some View {
        if store.store.rows.isEmpty {
            Text("No accounts found. AgentBar looks for Claude, Codex, Cursor, and Antigravity sign-ins.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(store.store.displayedRows) { row in
            SettingsAccountRow(row: row, store: store)
        }
        HStack {
            Button { store.addAccountFolder() } label: {
                Label("Add account folder…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            Spacer()
            if store.store.config.pinnedAccountID == nil {
                Text("no pin: the icon shows the highest usage")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private var general: some View {
        HStack {
            Text("Refresh every")
            Spacer()
            Picker("Refresh every", selection: store.refreshIntervalBinding) {
                Text("1 min").tag(60)
                Text("2 min").tag(120)
                Text("5 min").tag(300)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        switchRow("Launch at login", isOn: store.launchAtLoginBinding)
    }

    @ViewBuilder private var alerts: some View {
        switchRow("Notify when an account nears a limit", isOn: store.alertsEnabledBinding)
        if store.store.config.alerts.enabled {
            ThresholdSlider(title: "Session (5h / Cursor mo)", value: store.thresholdBinding, range: 50...95)
            ThresholdSlider(title: "Weekly", value: store.weeklyThresholdBinding, range: 50...100)
        }
    }

    private var serviceStatus: some View {
        VStack(spacing: 5) {
            ForEach(Provider.allCases.filter { StatusFetcher.url(for: $0) != nil }, id: \.rawValue) { provider in
                let status = store.store.statuses[provider]
                HStack(alignment: .firstTextBaseline) {
                    Text(provider.statusName).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(statusDescription(status))
                        .fontWeight(status?.indicator.incidentDescription == nil ? .regular : .semibold)
                        .foregroundStyle(statusStyle(status))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 11))
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func statusDescription(_ status: ProviderStatus?) -> String {
        guard let status, status.indicator != .unknown else { return "Status unavailable" }
        return status.description
    }

    /// Words carry the state; hue only joins them for a live incident.
    private func statusStyle(_ status: ProviderStatus?) -> AnyShapeStyle {
        guard let status, status.indicator.incidentDescription != nil else { return AnyShapeStyle(.tertiary) }
        return AnyShapeStyle(status.indicator == .critical ? Color.red : Color.orange)
    }
}

/// Bridges UsageStore.updateConfig into SwiftUI bindings.
@MainActor
@Observable
final class UsageStoreSettingsAdapter {
    let store: UsageStore
    init(store: UsageStore) { self.store = store }

    func commitLabel(_ newValue: String, for account: Account) {
        let current = store.config.accounts[account.id]?.label ?? account.label
        guard newValue != current, !newValue.isEmpty else { return }
        store.updateConfig { cfg in
            var override = cfg.accounts[account.id] ?? AccountOverride()
            override.label = newValue
            cfg.accounts[account.id] = override
        }
    }

    /// Pins the account as primary (shown in the menu bar and first in the
    /// dropdown); pinning the current primary clears it, so the icon falls
    /// back to the worst binding window across accounts.
    func togglePinned(_ account: Account) {
        store.setPinned(id: store.config.pinnedAccountID == account.id ? nil : account.id)
    }

    func toggleHidden(_ account: Account) {
        store.updateConfig { cfg in
            var override = cfg.accounts[account.id] ?? AccountOverride()
            override.hidden = !account.hidden
            cfg.accounts[account.id] = override
        }
    }

    func isManual(_ account: Account) -> Bool {
        store.config.manualPaths.contains { $0.path == account.path }
    }

    func removeManualFolder(_ account: Account) {
        store.updateConfig { cfg in
            cfg.manualPaths.removeAll { $0.path == account.path }
        }
    }

    var refreshIntervalBinding: Binding<Int> {
        Binding(
            get: { self.store.config.refreshIntervalSeconds },
            set: { v in self.store.updateConfig { $0.refreshIntervalSeconds = v } })
    }

    var alertsEnabledBinding: Binding<Bool> {
        Binding(
            get: { self.store.config.alerts.enabled },
            set: { v in
                self.store.updateConfig { $0.alerts.enabled = v }
                if v { Notifier.requestAuthorization() }
            })
    }

    var thresholdBinding: Binding<Double> {
        Binding(
            get: { self.store.config.alerts.sessionThresholdPercent },
            set: { v in self.store.updateConfig { $0.alerts.sessionThresholdPercent = v } })
    }

    var weeklyThresholdBinding: Binding<Double> {
        Binding(
            get: { self.store.config.alerts.weeklyThresholdPercent },
            set: { v in self.store.updateConfig { $0.alerts.weeklyThresholdPercent = v } })
    }

    var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { SMAppService.mainApp.status == .enabled },
            set: { enable in
                do {
                    if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    // Registration only works from a bundled .app; ignore when run bare.
                }
            })
    }

    func addAccountFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.prompt = "Add"
        panel.message = "Choose an account folder — a Claude config dir (like ~/.claude) or a Codex home (like ~/.codex)"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let provider: Provider =
            FileManager.default.fileExists(atPath: url.appendingPathComponent("auth.json").path)
            ? .codex : .claude
        store.updateConfig { cfg in
            let manual = ManualPath(provider: provider, path: url.path)
            if !cfg.manualPaths.contains(manual) { cfg.manualPaths.append(manual) }
        }
    }
}
