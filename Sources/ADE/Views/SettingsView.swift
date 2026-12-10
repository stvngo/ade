import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var calendar: CalendarService
    @EnvironmentObject var reminders: RemindersSync
    @State private var rootsText = ""

    var body: some View {
        Form {
            Section("Projects") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Folders searched by Open Project (one per line). New projects are created in the first one.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $rootsText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 70)
                        .onChange(of: rootsText) {
                            store.settings.workspaceRoots = rootsText.split(separator: "\n")
                                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }
                }
                Toggle("Open the newest PDF automatically for LaTeX / Marp projects", isOn: $store.settings.autoOpenPDFs)
                Toggle("Show images Claude reads in the viewer", isOn: $store.settings.showImagesClaudeReads)
            }
            Section("Claude") {
                TextField("Extra arguments", text: $store.settings.claudeExtraArgs,
                          prompt: Text("e.g. --permission-mode acceptEdits --model opus"))
                Text("Added to every `claude` launch. ADE also passes --session-id/--resume, status hooks (--settings) and a short system prompt describing the `ade` CLI.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Appearance") {
                HStack {
                    Text("Terminal font size")
                    Spacer()
                    Stepper("\(Int(store.settings.terminalFontSize)) pt", value: $store.settings.terminalFontSize, in: 9...28)
                }
                HStack {
                    Text("Window tint")
                    Slider(value: $store.settings.windowOpacity, in: 0.6...1.0)
                    Text("\(Int(store.settings.windowOpacity * 100))%").monospacedDigit().frame(width: 40)
                }
            }
            Section("Reminders") {
                Toggle("Sync to-dos with Apple Reminders", isOn: $store.settings.syncReminders)
                if store.settings.syncReminders && reminders.authorized {
                    Picker("List", selection: Binding(get: { store.settings.remindersListId ?? "" },
                                                      set: { reminders.switchList(to: $0) })) {
                        ForEach(reminders.lists) { list in Text(list.title).tag(list.id) }
                    }
                    Text(reminders.lastSync.map { "Last synced \($0.shortAgo). Changing the list copies your open to-dos into it." }
                         ?? "Syncing…")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("To-dos are synced both ways with a Reminders list (“ADE” by default), so they're on your phone too. Due dates sync as well.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = reminders.lastError {
                    Text(error).font(.caption).foregroundStyle(Theme.orange)
                }
            }
            Section("Calendar") {
                HStack {
                    Text(calendar.authorized ? "Connected to Apple Calendar" : calendar.denied ? "Access denied (System Settings › Privacy & Security › Calendars)" : "Not connected")
                        .foregroundStyle(calendar.authorized ? Theme.green : .secondary)
                    Spacer()
                    if !calendar.authorized && !calendar.denied {
                        Button("Connect") { calendar.requestAccess() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 640)
        .onAppear { rootsText = store.settings.workspaceRoots.joined(separator: "\n") }
    }
}
