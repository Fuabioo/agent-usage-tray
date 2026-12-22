import SwiftUI

/// One list, one detail. The order of the list is the order of the popover and the menu bar.
struct AccountsPane: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var navigation: SettingsNavigation

    enum Sheet: Identifiable {
        case add
        case stopTracking(TrackedAccount)

        var id: String {
            switch self {
            case .add: return "add"
            case .stopTracking(let account): return account.id
            }
        }
    }

    @State private var sheet: Sheet?
    @State private var listProblem: String?

    private var rows: [AccountRow] { store.rows }
    private var selected: AccountRow? {
        rows.first { $0.id == navigation.selectedAccount } ?? rows.first
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            sidebar.frame(width: 168)
            detail
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                AddAccountSheet(store: store) { navigation.selectedAccount = $0 }
            case .stopTracking(let account):
                StopTrackingSheet(store: store, account: account)
            }
        }
    }

    // MARK: - List

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { selected?.id }, set: { navigation.selectedAccount = $0 })) {
                ForEach(rows) { row in
                    AccountListRow(row: row, isInMenuBar: settings.isInMenuBar(row.account),
                                   isSelected: row.id == selected?.id)
                        .tag(row.id)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .background(HidesSystemSelection())
                }
                .onMove(perform: move)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, AccountListRow.height)
            .padding(.vertical, 4)
            .background { reorderShortcuts }
            if let listProblem {
                Text(listProblem).font(Theme.caption).fontWeight(.semibold).padding(8)
            }
            Hairline()
            HStack(spacing: 1) {
                footerButton("plus", label: "Add account") { sheet = .add }
                footerButton("minus", label: "Stop tracking the selected account") {
                    if let selected { sheet = .stopTracking(selected.account) }
                }
                .disabled(selected == nil)
                Spacer()
                Text("Drag to reorder").font(Theme.caption).foregroundStyle(.token(Theme.text2))
                    .padding(.trailing, 4)
            }
            .padding(4)
        }
        .panel()
    }

    private func footerButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Option with an arrow key moves the selected account, for those who do not drag.
    private var reorderShortcuts: some View {
        Group {
            Button("Move up") { step(-1) }.keyboardShortcut(.upArrow, modifiers: .option)
            Button("Move down") { step(1) }.keyboardShortcut(.downArrow, modifiers: .option)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func step(_ offset: Int) {
        guard let from = rows.firstIndex(where: { $0.id == selected?.id }),
              rows.indices.contains(from + offset) else { return }
        navigation.selectedAccount = rows[from].id
        move(IndexSet(integer: from), to: offset > 0 ? from + 2 : from - 1)
    }

    private func move(_ source: IndexSet, to destination: Int) {
        var accounts = rows.map(\.account)
        let before = accounts
        accounts.move(fromOffsets: source, toOffset: destination)
        guard accounts != before else { return }
        store.reorder(accounts) { listProblem = $0?.message }
    }

    // MARK: - Detail

    @ViewBuilder private var detail: some View {
        if let selected {
            AccountDetail(store: store, settings: settings, row: selected) {
                sheet = .stopTracking(selected.account)
            }
            .id(selected.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .panel()
        } else {
            Text(store.blockingError != nil ? "Accounts cannot be read."
                : store.config == nil ? "Reading accounts…" : "No accounts tracked.\nPress + to add one.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.token(Theme.text2))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel()
        }
    }
}

/// Turns off the table's own highlight, so the row's is the only one. The table still handles
/// selection and the arrow keys.
private struct HidesSystemSelection: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view: NSView? = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            (view as? NSTableView)?.selectionHighlightStyle = .none
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// An account in the list: its icon and name, with a mark when it needs a look.
struct AccountListRow: View {
    static let height: CGFloat = 32

    let row: AccountRow
    let isInMenuBar: Bool
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 8))
                .foregroundStyle(.token(Theme.text3))
                .frame(width: 8)
                .accessibilityHidden(true)
            AgentGlyphView(glyph: row.account.glyph, color: Theme.text, size: 16)
            Text(row.label).fontWeight(.medium).foregroundStyle(.token(Theme.text)).lineLimit(1)
            Spacer(minLength: 0)
            if let mark {
                Image(systemName: mark.symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(.token(Theme.text))
                    .help(mark.label)
                    .accessibilityLabel(mark.label)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(isSelected ? Color(nsColor: Theme.controlHover) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var mark: (symbol: String, label: String)? {
        switch row.state {
        case .signedOut: return ("exclamationmark.triangle", "Signed out")
        case .failed: return ("exclamationmark.triangle", "No reading")
        case .loading, .cached, .live:
            if !isInMenuBar { return ("eye.slash", "Not in the menu bar") }
            if row.state == .loading { return ("clock", "Reading for the first time") }
            return row.live == nil ? ("clock", "Stale") : nil
        }
    }
}

/// Edits one account. Text is committed on Return or when the field loses focus; the CLI decides
/// whether it is acceptable and its words are shown as they are.
struct AccountDetail: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    let row: AccountRow
    let onStopTracking: () -> Void

    private enum Field: Hashable { case label, name }

    @State private var label = ""
    @State private var name = ""
    @State private var labelProblem: String?
    @State private var nameProblem: String?
    @FocusState private var focus: Field?

    init(store: UsageStore, settings: AppSettings, row: AccountRow, nameProblem: String? = nil,
         onStopTracking: @escaping () -> Void) {
        self.store = store
        self.settings = settings
        self.row = row
        self.onStopTracking = onStopTracking
        _label = State(initialValue: row.label)
        _name = State(initialValue: row.account.name)
        _nameProblem = State(initialValue: nameProblem)
    }

    var body: some View {
        ScrollIfNeeded { form }
            .onChange(of: focus) { [focus] _ in
                if focus == .label { commitLabel() }
                if focus == .name { commitName() }
            }
            .onChange(of: row.account) { account in
                if labelProblem == nil { label = account.displayLabel }
                if nameProblem == nil { name = account.name }
            }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 9) {
            FormRow(label: "Name") {
                TextField("Name", text: $label)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .label)
                    .onSubmit(commitLabel)
                    .onExitCommand { label = row.label; labelProblem = nil }
                if let labelProblem { ProblemText(labelProblem) }
            }
            FormRow(label: "Short name") {
                ShortNameField(name: $name, problem: nameProblem, committed: row.account.name)
                    .focused($focus, equals: .name)
                    .onSubmit(commitName)
                    .onExitCommand { name = row.account.name; nameProblem = nil }
            }
            FormRow(label: "Login") {
                HStack(spacing: 6) {
                    AgentGlyphView(glyph: row.account.glyph, color: Theme.text)
                    Text(row.account.agentLabel).fixedSize()
                    Text(row.account.displayDir).font(Theme.mono).foregroundStyle(.token(Theme.text2))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            FormRow(label: "Status") {
                HStack(alignment: .top, spacing: 8) {
                    health
                    Spacer(minLength: 0)
                    if canRetry {
                        Button(isRetrying ? "Retrying…" : "Retry", action: retry)
                            .controlSize(.small)
                            .disabled(isRetrying)
                    }
                }
            }
            if let command = signInCommand { CommandBox(command: command) }
            FormRow(label: "Menu bar") {
                LabeledSwitch("Show this account", isOn: Binding(
                    get: { settings.isInMenuBar(row.account) },
                    set: { settings.setInMenuBar($0, row.account) }))
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Stop tracking…", action: onStopTracking)
            }
        }
        .padding(EdgeInsets(top: 16, leading: 12, bottom: 12, trailing: 12))
    }

    private var health: StatusLine {
        let read = row.numbers?.readAt.map { "Read \(Format.readTime($0, now: store.now))." }
        switch row.state {
        case .live:
            return StatusLine(symbol: "checkmark.circle", title: Text("Signed in"), detail: read.map { Text($0) })
        case .cached(let reading):
            let age = reading.readAt.map { " · \(Self.age(of: $0, now: store.now)) old" } ?? ""
            let retry = reading.problem?.retryAt.map { " Next try \(Format.clock($0))." } ?? ""
            return StatusLine(symbol: "clock", title: Text("Stale" + age),
                              detail: Text(reading.isRateLimited
                                  ? "Too many requests." + retry : "The last refresh failed."))
        case .loading:
            return StatusLine(symbol: "clock", title: Text("Reading…"), detail: nil)
        case .signedOut(let reading):
            return StatusLine(symbol: "exclamationmark.triangle", title: Text("Signed out"),
                              detail: Text(reading.signIn == nil
                                  ? "Sign in again, then retry." : "Run this, then retry:"))
        case .failed(let message):
            return StatusLine(symbol: "exclamationmark.triangle", title: Text("No reading"),
                              detail: Text(message))
        }
    }

    /// "5 min", "16h", "3d": how long ago a reading was taken.
    static func age(of date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 60 { return "\(max(minutes, 1)) min" }
        if minutes < 48 * 60 { return "\(minutes / 60)h" }
        return "\(minutes / (24 * 60))d"
    }

    /// Asking again helps once the cause may be gone: after signing in, or after a failure. During
    /// a rate limit no request goes out, and a live or first reading needs none.
    private var canRetry: Bool {
        switch row.state {
        case .live, .loading: return false
        case .cached(let reading): return !reading.isRateLimited
        case .signedOut, .failed: return true
        }
    }

    private var isRetrying: Bool { row.isRefreshing || store.isPolling }

    /// One account is asked alone. A failed one may owe that to the whole poll, so then every
    /// account is read again.
    private func retry() {
        if case .failed = row.state { store.refresh(fresh: true) } else { store.refresh(row.account) }
    }

    private var signInCommand: String? {
        guard case .signedOut(let reading) = row.state else { return nil }
        return reading.signIn
    }

    private func commitLabel() {
        let typed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, typed != row.label else {
            label = row.label
            labelProblem = nil
            return
        }
        labelProblem = nil
        store.rename(row.account, to: row.account.name, label: typed) { labelProblem = $0?.message }
    }

    private func commitName() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != row.account.name else {
            name = row.account.name
            nameProblem = nil
            return
        }
        nameProblem = nil
        store.rename(row.account, to: typed, label: row.label) { nameProblem = $0?.message }
    }
}

/// The name typed in the terminal, with the command it makes or the CLI's reason to refuse it.
struct ShortNameField: View {
    @Binding var name: String
    let problem: String?
    /// The name in force when it can differ from the text; nil shows the text itself.
    var committed: String?

    var body: some View {
        TextField("Short name", text: $name)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 13, design: .monospaced))
            .autocorrectionDisabled()
            .overlay {
                if problem != nil {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.token(Theme.text), lineWidth: 2)
                }
            }
        if let problem {
            ProblemText(problem)
        } else {
            (Text("In the terminal: ") + Text("agent-usage \(committed ?? name)").font(Theme.mono))
                .font(Theme.caption)
                .foregroundColor(.token(Theme.text2))
                .lineLimit(1)
        }
    }
}

struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.token(Theme.text))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Problem: \(text)")
    }
}

// MARK: - Sheets

struct AddAccountSheet: View {
    let store: UsageStore
    /// Gets the `TrackedAccount.id` of the login that was added.
    let onAdded: (String) -> Void

    /// A login to offer: found by the CLI, or a folder the owner picked.
    struct Candidate: Identifiable, Equatable {
        /// Unknown for a picked folder; the CLI reads it from the folder on Add.
        var agent: String?
        var dir: String
        var suggestedName: String
        var isSignedIn: Bool?

        var id: String { "\(agent ?? "?")|\(Paths.expand(dir))" }

        init(_ found: FoundLogin) {
            agent = found.agent
            dir = found.dir
            suggestedName = found.name ?? Self.name(forFolder: found.dir)
            isSignedIn = found.signedIn
        }

        init(folder: String) {
            dir = Paths.abbreviate(folder)
            suggestedName = Self.name(forFolder: folder)
        }

        /// `~/.claude-work` suggests `work`, `~/clients/acme/.claude` suggests `acme`. Only a
        /// suggestion: the CLI judges whatever is submitted.
        static func name(forFolder path: String) -> String {
            let parts = Paths.expand(path).split(separator: "/").map(String.init)
            guard var last = parts.last else { return "" }
            if [".claude", ".codex"].contains(last), parts.count > 1 { last = parts[parts.count - 2] }
            for prefix in [".claude-", ".codex-", "."] where last.hasPrefix(prefix) {
                last = String(last.dropFirst(prefix.count))
                break
            }
            let kept = last.lowercased().map { character -> Character in
                character.isASCII && (character.isLetter || character.isNumber) ? character : "-"
            }
            return String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }

        var suggestedLabel: String {
            suggestedName.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
    }

    enum Search: Equatable {
        case looking
        case done([Candidate])
        case failed(String)
    }

    @State private var search: Search
    @State private var selectedID: String?
    @State private var label: String
    @State private var name: String
    @State private var problem: String?
    @State private var isAdding = false
    @Environment(\.dismiss) private var dismiss

    init(store: UsageStore, search: Search = .looking, problem: String? = nil,
         onAdded: @escaping (String) -> Void) {
        self.store = store
        self.onAdded = onAdded
        var first: Candidate?
        if case .done(let candidates) = search { first = candidates.first }
        _search = State(initialValue: search)
        _selectedID = State(initialValue: first?.id)
        _label = State(initialValue: first?.suggestedLabel ?? "")
        _name = State(initialValue: first?.suggestedName ?? "")
        _problem = State(initialValue: problem)
    }

    private var candidates: [Candidate] {
        if case .done(let candidates) = search { return candidates }
        return []
    }

    private var selected: Candidate? { candidates.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add account").fontWeight(.semibold)
            switch search {
            case .looking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for logins…").foregroundStyle(.token(Theme.text2))
                }
            case .failed(let message):
                ProblemText(message)
            case .done(let candidates) where candidates.isEmpty:
                nothingFound
            case .done(let candidates):
                form(candidates)
            }
            footer
        }
        .padding(16)
        .frame(width: 380)
        .font(Theme.body)
        .foregroundStyle(.token(Theme.text))
        .tint(.token(Theme.accent))
        .onAppear { if search == .looking { look() } }
    }

    private var nothingFound: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No other logins found").fontWeight(.semibold)
            (Text("Looked for ") + Text("~/.claude*").font(Theme.mono) + Text(" and ")
                + Text("~/.codex*").font(Theme.mono)
                + Text(". To make a second Claude Code login, sign in once with its own folder:"))
                .font(Theme.caption)
                .foregroundColor(.token(Theme.text2))
                .fixedSize(horizontal: false, vertical: true)
            CommandBox(command: "CLAUDE_CONFIG_DIR=~/.claude-personal claude")
        }
    }

    @ViewBuilder private func form(_ candidates: [Candidate]) -> some View {
        if candidates.contains(where: { $0.isSignedIn != nil }) {
            Text("Found \(candidates.count) login\(candidates.count == 1 ? "" : "s") "
                + (candidates.count == 1 ? "that is" : "that are") + " not tracked yet.")
                .font(Theme.caption)
                .foregroundStyle(.token(Theme.text2))
        }
        if candidates.count > 4 {
            ScrollView { list(candidates) }.frame(height: 176).panel()
        } else {
            list(candidates).panel()
        }
        VStack(spacing: 8) {
            FormRow(label: "Name") {
                TextField("Name", text: $label).labelsHidden().textFieldStyle(.roundedBorder)
                    .onSubmit(add)
            }
            FormRow(label: "Short name") {
                ShortNameField(name: $name, problem: problem).onSubmit(add)
                    .onChange(of: name) { _ in problem = nil }
            }
        }
    }

    private func list(_ candidates: [Candidate]) -> some View {
        VStack(spacing: 1) {
            ForEach(candidates) { candidate in
                CandidateRow(candidate: candidate, isSelected: candidate.id == selectedID) {
                    choose(candidate)
                }
            }
        }
        .padding(4)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Choose folder…", action: chooseFolder)
            Spacer()
            if search != .looking, candidates.isEmpty { Button("Look again", action: look) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if !candidates.isEmpty {
                Button("Add", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isAdding || selected == nil)
            }
        }
    }

    private func look() {
        search = .looking
        store.findLogins { result in
            switch result {
            case .success(let found):
                let candidates = found.map(Candidate.init)
                search = .done(candidates)
                candidates.first.map(choose)
            case .failure(let error):
                search = .failed(error.message)
            }
        }
    }

    private func choose(_ candidate: Candidate) {
        selectedID = candidate.id
        label = candidate.suggestedLabel
        name = candidate.suggestedName
        problem = nil
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = "Choose the config folder of a Claude Code or Codex login."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let picked = Candidate(folder: url.path)
        let known = candidates.first { Paths.expand($0.dir) == Paths.expand(picked.dir) }
        search = .done([known ?? picked])
        choose(known ?? picked)
    }

    private func add() {
        guard let selected, !isAdding else { return }
        isAdding = true
        problem = nil
        store.add(name: name.trimmingCharacters(in: .whitespacesAndNewlines), dir: selected.dir,
                  label: label.trimmingCharacters(in: .whitespacesAndNewlines)) { error in
            isAdding = false
            if let error {
                problem = error.message
                return
            }
            let folder = Paths.expand(selected.dir)
            if let added = store.config?.accounts.first(where: {
                AccountIdentity.folder(agent: $0.agent, dir: $0.dir) == folder
            }) { onAdded(added.id) }
            dismiss()
        }
    }
}

private struct CandidateRow: View {
    let candidate: AddAccountSheet.Candidate
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(.token(isSelected ? Theme.accentText : Theme.text2))
                if let agent = candidate.agent {
                    AgentGlyphView(glyph: AgentGlyph(agent: agent, dir: candidate.dir), color: Theme.text)
                } else {
                    Image(systemName: "folder").frame(width: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.agent.map(AccountIdentity.agentLabel) ?? "Chosen folder")
                        .fontWeight(.semibold)
                    Text(candidate.dir).font(Theme.mono).foregroundStyle(.token(Theme.text2))
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(candidate.isSignedIn.map { $0 ? "Signed in" : "Signed out" } ?? "Checked on Add")
                    .font(Theme.caption)
                    .foregroundStyle(.token(Theme.text2))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? Color(nsColor: Theme.control) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Confirms that an account leaves the list, and says that its login stays.
struct StopTrackingSheet: View {
    let store: UsageStore
    let account: TrackedAccount

    @State private var problem: String?
    @State private var isRemoving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stop tracking \(account.displayLabel)?").fontWeight(.semibold)
            (Text("Agent Usage will stop reading this account and forget its numbers. The login in ")
                + Text(account.displayDir).font(Theme.mono)
                + Text(" is not touched: it stays signed in, and you can add it back at any time."))
                .font(Theme.caption)
                .foregroundColor(.token(Theme.text2))
                .fixedSize(horizontal: false, vertical: true)
            if let problem { ProblemText(problem) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Stop tracking", action: remove)
                    .buttonStyle(.borderedProminent)
                    .disabled(isRemoving)
            }
        }
        .padding(16)
        .frame(width: 380)
        .font(Theme.body)
        .foregroundStyle(.token(Theme.text))
        .tint(.token(Theme.accent))
    }

    private func remove() {
        isRemoving = true
        store.stopTracking(account) { error in
            isRemoving = false
            if let error { problem = error.message } else { dismiss() }
        }
    }
}
