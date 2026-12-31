import AgentBarCore
import SwiftUI

/// One account in Settings: provider-prefixed name (rename in place) over the
/// folder path, a state flag beside the name when degraded, then pin, show/hide, and remove.
/// Controls stay visible so the row never shifts; hidden accounts render
/// dimmed and restore to full strength while hovered.
struct SettingsAccountRow: View {
    let row: AccountRow
    let store: UsageStoreSettingsAdapter

    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var isPrimary: Bool { store.store.config.pinnedAccountID == row.account.id }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                nameLine
                Text(caption)
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            controls
        }
        .opacity(row.account.hidden && !hovering ? 0.45 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: row.account.hidden)
        .onHover { hovering = $0 }
        .help(row.account.path)
        .contextMenu {
            Button("Rename") { beginRename() }
            Button(isPrimary ? "Clear primary" : "Set as primary") { store.togglePinned(row.account) }
        }
    }

    private var caption: String {
        row.account.hidden
            ? "hidden from the menu and totals"
            : (row.account.path as NSString).abbreviatingWithTildeInPath
    }

    private var nameLine: some View {
        HStack(spacing: 4) {
            if let prefix = PrimaryPresentation.providerPrefix(for: row.account) {
                Text("\(prefix) ·").foregroundStyle(.secondary)
            }
            if editing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .fontWeight(.medium)
                    .focused($nameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { editing = false } // Esc cancels: the guard in commitRename skips the focus-loss commit
                    .onChange(of: nameFocused) { _, focused in
                        if !focused { commitRename() }
                    }
            } else {
                Text(row.account.label)
                    .fontWeight(.medium)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { beginRename() }
                    .help("Double-click to rename")
            }
            if let flag = stateFlagWord {
                StateFlag(word: flag)
            }
        }
        .lineLimit(1)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { store.togglePinned(row.account) } label: {
                Image(systemName: isPrimary ? "pin.fill" : "pin")
            }
            .foregroundStyle(isPrimary ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .help(isPrimary ? "Primary — click to clear" : "Set as primary: shown in the menu bar and first in the menu")
            Button { store.toggleHidden(row.account) } label: {
                Image(systemName: row.account.hidden ? "eye.slash" : "eye")
            }
            .foregroundStyle(.secondary)
            .help(row.account.hidden ? "Show in the menu" : "Hide from the menu and totals")
            // The remove slot is always reserved so pin and eye line up as
            // columns across manual and discovered accounts.
            Button { store.removeManualFolder(row.account) } label: {
                Image(systemName: "xmark")
            }
            .foregroundStyle(.secondary)
            .help("Remove this folder from AgentBar")
            .opacity(store.isManual(row.account) ? 1 : 0)
            .disabled(!store.isManual(row.account))
            .accessibilityHidden(!store.isManual(row.account))
        }
        .font(.system(size: 11))
        .buttonStyle(.borderless)
    }

    private var stateFlagWord: String? {
        switch row.state {
        case .stale: "HOLD"
        case .error: "NO SIGNAL"
        case .offline: "OFFLINE"
        case .signedOut: "SIGNED OUT"
        case .ok, .loading: nil
        }
    }

    private func beginRename() {
        draft = row.account.label
        editing = true
        nameFocused = true
    }

    private func commitRename() {
        guard editing else { return }
        editing = false
        store.commitLabel(draft, for: row.account)
    }
}
