import SwiftUI

/// What every pane shares: the banners above it, and the lock while the config cannot be read.
struct SettingsPaneFrame<Content: View>: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 12) {
            if let error = store.blockingError {
                ConfigBanner(store: store, error: error)
            } else if !settings.notices.isEmpty {
                NoticeBanner(notices: settings.notices, onDismiss: settings.dismissNotices)
            }
            content()
                .disabled(store.blockingError != nil)
                .opacity(store.blockingError == nil ? 1 : 0.45)
        }
        .padding(16)
        .frame(width: SettingsWindowController.paneSize.width,
               height: SettingsWindowController.paneSize.height, alignment: .top)
        .font(Theme.body)
        .foregroundStyle(.token(Theme.text))
        .background(.token(Theme.surfaceSubtle))
        .tint(.token(Theme.accent))
    }
}

/// The app never writes a settings file it could not read, so it says where the problem is and locks.
private struct ConfigBanner: View {
    let store: UsageStore
    let error: CLIError

    var body: some View {
        Banner(symbol: "exclamationmark.triangle",
               title: error.kind == .config ? "The settings file cannot be read" : "Agent Usage cannot run",
               text: error.kind == .config
                   ? "\(error.sentence) Nothing was changed. Settings are locked until the file is fixed."
                   : error.message) {
            if let path = error.path {
                Button("Open file") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: Paths.expand(path)))
                }
            }
            Button("Retry") { store.refresh() }.disabled(store.isPolling)
        }
    }
}

struct NoticeBanner: View {
    let notices: [String]
    let onDismiss: () -> Void

    var body: some View {
        let notices = notices.map(Notice.init(stored:))
        Banner(symbol: "info.circle", title: Self.title(notices), text: Self.text(notices)) {
            Button("Dismiss", action: onDismiss)
        }
    }

    /// What happened, in the first notice's own words; more than one is counted.
    static func title(_ notices: [Notice]) -> String {
        guard let first = notices.first else { return "" }
        return notices.count == 1 ? first.title : "\(first.title), and \(notices.count - 1) more"
    }

    /// Why the first one happened, then the others in full, one a line.
    static func text(_ notices: [Notice]) -> String {
        let others = notices.dropFirst().map { notice in
            notice.detail.map { "\(notice.title). \($0)" } ?? notice.title
        }
        return ([notices.first?.detail].compactMap { $0 } + others).joined(separator: "\n")
    }
}

private struct Banner<Buttons: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                    if !text.isEmpty {
                        ScrollView {
                            Text(text)
                                .font(Theme.caption)
                                .foregroundStyle(.token(Theme.text2))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 56)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6, content: buttons).controlSize(.small)
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 10))
        .background(.token(Theme.surface), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.token(Theme.text)))
    }
}

/// A small icon with a bold line and an explanation: login health, the command line link.
struct StatusLine: View {
    let symbol: String
    let title: Text
    let detail: Text?
    /// Lines the explanation may take; a path longer than that is cut in the middle.
    var detailLines: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                title.fontWeight(.semibold)
                detail?.foregroundColor(.token(Theme.text2))
                    .lineLimit(detailLines)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.caption)
        .accessibilityElement(children: .combine)
    }
}

/// A label on the left, right-aligned to one column, with its control beside it.
struct FormRow<Content: View>: View {
    let label: String
    var labelWidth: CGFloat = 74
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.token(Theme.text2))
                .lineLimit(1)
                .frame(width: labelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A switch with its label on the right, where a form reads it as the value of its row.
struct LabeledSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
            Text(title).onTapGesture { isOn.toggle() }.accessibilityHidden(true)
        }
    }
}

/// Lets a pane scroll only when a banner leaves it too little room.
struct ScrollIfNeeded<Content: View>: View {
    /// Room beside the content that a scroller may stand in, so the content keeps its width.
    var margin: CGFloat = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView(content: content).padding(.trailing, -scrollerWidth)
        }
    }

    /// A scroller that is always shown takes its width from the content; one that overlays does not.
    private var scrollerWidth: CGFloat {
        guard NSScroller.preferredScrollerStyle == .legacy else { return 0 }
        return min(margin, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
    }
}

/// A command to run in the terminal, with a button that copies it.
struct CommandBox: View {
    let command: String

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(Theme.mono)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.token(Theme.terminalDim)))
        }
        .foregroundStyle(.token(Theme.terminalText))
        .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 4))
        .background(.token(Theme.terminal), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var loginItem: LoginItem
    @ObservedObject var commandLink: CommandLinkModel

    @State private var workDaysProblem: String?
    @State private var build: VersionDocument?

    private static let labelWidth: CGFloat = 94

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                FormRow(label: "Work week", labelWidth: Self.labelWidth) {
                    Stepper(value: workDays, in: 1...7) {
                        Text("\(store.workDays) day\(store.workDays == 1 ? "" : "s")").monospacedDigit()
                    }
                    caption(workDaysProblem ?? "A weekly limit is spread over these days: "
                        + "\(Format.percent(100 / Double(store.workDays))) a day.")
                }
                Hairline()
                FormRow(label: "Startup", labelWidth: Self.labelWidth) {
                    LabeledSwitch("Open Agent Usage at login", isOn: Binding(
                        get: { loginItem.isEnabled }, set: loginItem.setEnabled))
                    if let problem = loginItem.problem { caption(problem) }
                }
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .panel()

            VStack(spacing: 12) {
                FormRow(label: "Terminal", labelWidth: Self.labelWidth) {
                    CommandLinkRow(model: commandLink)
                }
                Hairline()
                FormRow(label: "Settings file", labelWidth: Self.labelWidth) {
                    HStack {
                        Text(Paths.abbreviate(Paths.expand(configPath)))
                            .font(Theme.mono).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Self.nearestExisting(configPath)])
                        }
                    }
                    caption("Holds your accounts and work week.")
                }
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .panel()

            if let build {
                Text("Agent Usage \(build.version)" + (build.commit.map { " (\($0))" } ?? ""))
                    .font(Theme.caption).foregroundStyle(.token(Theme.text2)).textSelection(.enabled)
            }
        }
        .onAppear {
            loginItem.reload()
            commandLink.check()
            store.version { build = $0 }
        }
    }

    /// The file, or the closest folder above it: there is no file until a setting is changed.
    private static func nearestExisting(_ path: String) -> URL {
        var url = URL(fileURLWithPath: Paths.expand(path))
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
            url.deleteLastPathComponent()
        }
        return url
    }

    private var configPath: String { store.config?.location ?? "~/.config/agent-usage/config.json" }

    private var workDays: Binding<Int> {
        Binding(get: { store.workDays }, set: { days in
            workDaysProblem = nil
            store.setWorkDays(days) { workDaysProblem = $0?.message }
        })
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Theme.caption).foregroundStyle(.token(Theme.text2))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Whether `agent-usage` can be typed in a terminal, and the one button that changes it.
private struct CommandLinkRow: View {
    @ObservedObject var model: CommandLinkModel

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                line
                    .help(path ?? "")
                if let problem = model.problem {
                    Text(problem).font(Theme.caption).fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            action
        }
    }

    /// The file the status is about, in full, for when the line has to cut it.
    private var path: String? {
        switch model.status {
        case .linked(let path, _), .broken(let path, _), .shadowed(let path): return path
        default: return nil
        }
    }

    private var line: StatusLine {
        var line = words
        line.detailLines = 2
        return line
    }

    private var words: StatusLine {
        let command = code("agent-usage")
        let ownPath = code("~/.local/bin/agent-usage")
        let untouched = Text(" Agent Usage did not put it there, so it leaves it alone.")
        switch model.status {
        case .checking:
            return StatusLine(symbol: "clock", title: Text("Checking…"), detail: nil)
        case .linked(let path, _):
            return StatusLine(symbol: "checkmark.circle", title: command + Text(" works in your terminal"),
                              detail: Text("Installed at ") + code(Paths.abbreviate(path)) + Text("."))
        case .notOnPath:
            return StatusLine(symbol: "exclamationmark.triangle",
                              title: command + Text(" is not in your terminal yet"),
                              detail: Text("Install puts it at ") + ownPath + Text("."))
        case .unknownPath:
            return StatusLine(symbol: "exclamationmark.triangle",
                              title: Text("Could not check your terminal"),
                              detail: Text("Install puts ") + command + Text(" at ") + ownPath + Text("."))
        case .linkedOffPath:
            return StatusLine(symbol: "exclamationmark.triangle",
                              title: Text("Your terminal cannot find ") + command,
                              detail: Text("Add ") + code("~/.local/bin") + Text(" to PATH in your shell profile."))
        case .broken(let path, let isOurs):
            return StatusLine(symbol: "exclamationmark.triangle",
                              title: command + Text(" stopped working"),
                              detail: code(Paths.abbreviate(path)) + (isOurs
                                  ? Text(" points to an app that moved.")
                                  : Text(" points to nothing.") + untouched))
        case .shadowed(let path):
            return StatusLine(symbol: "exclamationmark.triangle",
                              title: Text("Another ") + command + Text(" runs instead"),
                              detail: Text("It is at ") + code(Paths.abbreviate(path)) + Text(".") + untouched)
        case .unavailable:
            return StatusLine(symbol: "exclamationmark.triangle", title: Text("Nothing to install"),
                              detail: Text("This copy of the app came without ") + command + Text("."))
        }
    }

    @ViewBuilder private var action: some View {
        switch model.status {
        case .notOnPath, .unknownPath:
            Button("Install", action: model.install).buttonStyle(.borderedProminent)
        case .broken(_, isOurs: true):
            Button("Repair", action: model.install).buttonStyle(.borderedProminent)
        case .linked(_, isOurs: true), .linkedOffPath:
            Button("Remove", action: model.remove)
        default:
            EmptyView()
        }
    }

    private func code(_ text: String) -> Text { Text(text).font(Theme.mono) }
}

// MARK: - Menu bar

struct MenuBarPane: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            Text("Show in the menu bar")
                .font(Theme.caption)
                .foregroundStyle(.token(Theme.text2))
                .padding(.bottom, -6)
            HStack(alignment: .top, spacing: 8) {
                ForEach(MenuBarMode.allCases) { mode in
                    ModeCard(mode: mode, content: content(mode), isSelected: settings.menuBarMode == mode) {
                        settings.menuBarMode = mode
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Menu bar shows")
            legend
        }
    }

    private func content(_ mode: MenuBarMode) -> MenuBarContent {
        MenuBarContent(rows: store.menuBarRows, mode: mode, isBlocked: store.blockingError != nil)
    }

    /// One strip of menu bar, as tall as the real one, showing the chosen mode.
    private var preview: some View {
        HStack(spacing: 16) {
            Text("Preview").font(Theme.caption).foregroundStyle(.token(Theme.text2))
            Spacer(minLength: 0)
            MenuBarPreview(content: content(settings.menuBarMode))
            Text(clock).fontWeight(.medium).fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.token(Theme.menuBar))
        .background(.token(Theme.desktop))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var legend: some View {
        let examples = MenuBarLegend(content(.all))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    LegendRow(mark: .text(examples.left), meaning: MenuBarLegend.leftMeaning)
                    LegendRow(mark: .text(examples.over), meaning: MenuBarLegend.overMeaning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    LegendRow(mark: .symbol("clock"), meaning: MenuBarLegend.staleMeaning)
                    LegendRow(mark: .text("\u{2013}"), meaning: MenuBarLegend.missingMeaning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack(spacing: 12) {
                ForEach(MenuBarLegend.colors, id: \.meaning) { color in
                    HStack(spacing: 5) {
                        Circle().fill(.token(Theme.pace(color.pace))).frame(width: 7, height: 7)
                        Text(color.meaning)
                    }
                }
            }
            .font(Theme.caption)
            .foregroundStyle(.token(Theme.text2))
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    private var clock: String {
        "\(Format.day(store.now))  \(Format.clock(store.now))"
    }
}

/// One thing the menu bar can show beside an icon, with what it means.
private struct LegendRow: View {
    enum Mark {
        case text(String)
        case symbol(String)
    }

    let mark: Mark
    let meaning: String

    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch mark {
                case .text(let text): Text(text).font(.system(size: 12, weight: .medium)).monospacedDigit()
                case .symbol(let name): Image(systemName: name).font(.system(size: 11))
                }
            }
            .frame(width: 32, alignment: .trailing)
            Text(meaning).font(Theme.caption).foregroundStyle(.token(Theme.text2)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ModeCard: View {
    let mode: MenuBarMode
    let content: MenuBarContent
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                thumbnail
                Text(mode.title).fontWeight(.semibold).padding(.top, 2)
                Text(mode.detail)
                    .font(Theme.caption)
                    .foregroundStyle(.token(Theme.text2))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .panel()
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color(nsColor: Theme.accentText) : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Shrunk to fit: a long list of accounts must not widen its card.
    private var thumbnail: some View {
        GeometryReader { geometry in
            let width = MenuBarRenderer.image(content, appearance: .currentDrawing(), scale: 1).size.width
            MenuBarPreview(content: content, scale: min(0.82, (geometry.size.width - 8) / max(width, 1)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 32)
        .background(.token(Theme.control), in: RoundedRectangle(cornerRadius: 6))
    }
}
