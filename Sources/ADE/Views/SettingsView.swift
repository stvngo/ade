import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var calendar: CalendarService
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
        .frame(width: 560, height: 520)
        .onAppear { rootsText = store.settings.workspaceRoots.joined(separator: "\n") }
    }
}
