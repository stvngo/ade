import SwiftUI

/// Build controls shown on a PDF: Build, Auto, and the command / output menu.
struct BuildBar: View {
    @EnvironmentObject var store: AppStore
    let pdf: String
    let workspaceId: UUID
    @State private var showMenu = false

    var body: some View {
        let status = store.builds.status(pdf)
        let auto = store.builds.config(pdf).autoBuild
        HStack(spacing: 2) {
            Button { store.buildPDF(pdf, wsId: workspaceId) } label: {
                HStack(spacing: 5) {
                    icon(status)
                    label(status)
                }
            }
            .help("Build this PDF (⌘B)")
            .keyboardShortcut("b", modifiers: .command)
            .disabled(status.phase == .building)

            Button { store.setAutoBuild(!auto, pdf: pdf, wsId: workspaceId) } label: {
                Text("Auto")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(auto ? Theme.green : .white.opacity(0.6))
            }
            .help(auto ? "Auto-build is on: rebuilds when source files change" : "Rebuild automatically when source files change")

            Button { showMenu.toggle() } label: { Image(systemName: "ellipsis") }
                .help("Build command and output")
                .popover(isPresented: $showMenu, arrowEdge: .bottom) {
                    BuildMenu(pdf: pdf, workspaceId: workspaceId).environmentObject(store)
                }
        }
        .buttonStyle(HoverButtonStyle(padding: 4))
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.85)))
        .overlay(Capsule().stroke(Color.white.opacity(0.08)))
    }

    @ViewBuilder private func icon(_ s: BuildStatus) -> some View {
        switch s.phase {
        case .building: Spinner(color: Theme.blue, size: 11)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.red)
        case .idle: Image(systemName: "hammer")
        }
    }

    @ViewBuilder private func label(_ s: BuildStatus) -> some View {
        switch s.phase {
        case .building:
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text("Building \(Int(Date().timeIntervalSince(s.startedAt ?? Date())))s")
            }
        case .succeeded:
            let warnings = s.result?.warnings.count ?? 0
            Text("Built \(String(format: "%.1f", s.result?.duration ?? 0))s" + (warnings > 0 ? " · \(warnings) warning\(warnings == 1 ? "" : "s")" : ""))
        case .failed:
            let n = s.result?.errors.count ?? 0
            Text("\(n) error\(n == 1 ? "" : "s")").foregroundStyle(Theme.red)
        case .idle:
            Text("Build")
        }
    }
}

/// Popover: the command that will run (auto-detected or custom) and the last output.
private struct BuildMenu: View {
    @EnvironmentObject var store: AppStore
    let pdf: String
    let workspaceId: UUID
    @State private var command = ""
    @State private var showOutput = false

    var body: some View {
        let root = store.buildRoot(for: pdf, wsId: workspaceId) ?? ""
        let detected = DocumentBuild.detect(pdf: pdf, root: root)
        VStack(alignment: .leading, spacing: 10) {
            Text("Build command").font(.system(size: 12, weight: .semibold))
            TextField(detected?.command ?? "e.g. make, latexmk -pdf main.tex", text: $command)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
                .onSubmit { store.builds.setCommand(command, pdf: pdf) }
            Group {
                if let d = detected {
                    Text("Detected: `\(d.command)` in \(d.directory.abbreviatingHome)")
                } else {
                    Text("No build detected. Enter a command (runs in the project folder).")
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Use Detected") {
                    command = ""
                    store.builds.setCommand(nil, pdf: pdf)
                }
                .disabled(store.builds.config(pdf).command == nil)
                Spacer()
                Button("Save") { store.builds.setCommand(command, pdf: pdf) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            if let output = store.builds.status(pdf).result?.output, !output.isEmpty {
                Divider()
                DisclosureGroup("Last output", isExpanded: $showOutput) {
                    ScrollView {
                        Text(String(output.suffix(20_000)))
                            .font(.system(size: 10.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 220)
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(14)
        .frame(width: 440)
        .onAppear { command = store.builds.config(pdf).command ?? "" }
    }
}

/// Errors (and warnings) from the last build, pinned to the bottom of the PDF.
struct BuildIssuesPanel: View {
    @EnvironmentObject var store: AppStore
    let pdf: String
    let workspaceId: UUID
    @State private var expanded: UUID?
    @State private var collapsed = false

    var body: some View {
        let status = store.builds.status(pdf)
        if let result = status.result, status.phase == .failed, !result.errors.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                // Full labels when there's room, shorter ones in a narrow pane; never wraps.
                ViewThatFits(in: .horizontal) {
                    header(result, title: "Build failed · \(errorCount(result))", fix: "Fix with Claude")
                    header(result, title: errorCount(result), fix: "Fix")
                    header(result, title: "\(result.errors.count)", fix: nil)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                if !collapsed {
                    Divider().opacity(0.3)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(result.errors) { issue in row(issue) }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 260)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.11).opacity(0.96)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.red.opacity(0.35)))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        }
    }

    private func errorCount(_ result: BuildResult) -> String {
        "\(result.errors.count) error\(result.errors.count == 1 ? "" : "s")"
    }

    private func header(_ result: BuildResult, title: String, fix: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.red)
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            Spacer(minLength: 6)
            Button {
                store.sendBuildErrorsToClaude(pdf: pdf, wsId: workspaceId)
            } label: {
                if let fix {
                    Label(fix, systemImage: "sparkles").font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                } else {
                    Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.violet)
            .controlSize(.small)
            .help("Send the errors to Claude to fix")
            Button { withAnimation(.easeOut(duration: 0.15)) { collapsed.toggle() } } label: {
                Image(systemName: collapsed ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
        }
    }

    private func row(_ issue: BuildIssue) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let loc = issue.location {
                    Text(loc).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.orange)
                }
                Text(issue.message).font(.system(size: 11.5)).lineLimit(expanded == issue.id ? nil : 2)
                Spacer(minLength: 0)
            }
            if expanded == issue.id, let file = issue.file, let line = issue.line {
                SourceSnippet(file: file, line: line, onOpen: {
                    store.openSource(file, line: line, wsId: workspaceId)
                })
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(expanded == issue.id ? Color.white.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { expanded = expanded == issue.id ? nil : issue.id }
    }
}

/// A few lines of source around a line, with "Open in editor".
struct SourceSnippet: View {
    let file: String
    let line: Int
    /// Opens the file at this line in ADE's editor.
    var onOpen: () -> Void
    var onComment: (() -> Void)? = nil

    var body: some View {
        let lines = DocumentBuild.snippet(file: file, line: line)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text("\(file.lastPathComponent):\(line)").font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                Spacer()
                if let onComment {
                    Button("Comment…", action: onComment).controlSize(.small)
                }
                Button("Open in ADE", action: onOpen)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.violet)
                    .controlSize(.small)
            }
            if lines.isEmpty {
                Text("Can't read \(file.abbreviatingHome)").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines, id: \.number) { l in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(l.number)").foregroundStyle(.tertiary).frame(width: 34, alignment: .trailing)
                            Text(l.text.isEmpty ? " " : l.text).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.vertical, 1)
                        .background(l.number == line ? Theme.orange.opacity(0.18) : .clear)
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))
            }
        }
    }
}
