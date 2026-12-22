import SwiftUI

/// The popover: one headline, then one row per account in the order set in Settings.
struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var onOpenSettings: (SettingsDestination) -> Void

    static let width: CGFloat = 340
    /// Past this many accounts the list scrolls under a fixed header.
    private static let rowsBeforeScrolling = 8
    private static let scrollingHeight: CGFloat = 560

    /// What the owner last did to the rows; nil until then.
    @State private var opened: Opened?

    enum Opened: Equatable {
        case none
        case row(String)
    }

    init(store: UsageStore, opened: Opened? = nil,
         onOpenSettings: @escaping (SettingsDestination) -> Void) {
        self.store = store
        self.onOpenSettings = onOpenSettings
        _opened = State(initialValue: opened)
    }

    var body: some View {
        let rows = store.rows
        VStack(spacing: 0) {
            HeadlineView(
                headline: Headline(rows: rows, blockingError: store.blockingError,
                                   hasConfig: store.config != nil),
                isPolling: store.isPolling,
                onRefresh: { store.refresh(fresh: true) },
                onSettings: { onOpenSettings(.lastPane) })
            if store.blockingError != nil {
                callToAction(
                    store.blockingError?.kind == .config
                        ? "No numbers are shown until the file is fixed." : "No numbers can be read.",
                    button: "Open Settings", destination: .general)
            } else if rows.isEmpty, store.config != nil {
                callToAction("Add a Claude Code or Codex login to see its pace here.",
                             button: "Add account…", destination: .accounts(nil))
            } else if rows.count > Self.rowsBeforeScrolling {
                ScrollView { list(rows) }.frame(height: Self.scrollingHeight)
            } else {
                list(rows)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(width: Self.width)
        .font(Theme.body)
        .foregroundStyle(.token(Theme.text))
        .background(.token(Theme.surface))
    }

    private func list(_ rows: [AccountRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                AccountRowView(
                    row: row, budget: store.budget(for: row.id), now: store.now,
                    isPolling: store.isPolling, isOpen: isOpen(row, among: rows),
                    onToggle: { opened = isOpen(row, among: rows) ? Opened.none : .row(row.id) },
                    onRefresh: { store.refresh(row.account) },
                    onFix: { onOpenSettings(.accounts(row.id)) })
            }
        }
    }

    /// One row is open at a time. A lone account opens by itself, since there is room to spare.
    private func isOpen(_ row: AccountRow, among rows: [AccountRow]) -> Bool {
        guard row.numbers != nil else { return false }
        return opened == .row(row.id) || (opened == nil && rows.count == 1)
    }

    private func callToAction(
        _ text: String, button: String, destination: SettingsDestination
    ) -> some View {
        VStack(spacing: 12) {
            Text(text)
                .foregroundStyle(.token(Theme.text2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(button) { onOpenSettings(destination) }
                .buttonStyle(.borderedProminent)
                .tint(.token(Theme.accent))
        }
        .padding(EdgeInsets(top: 20, leading: 16, bottom: 16, trailing: 16))
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { Hairline() }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(.token(Theme.strokeSubtle)).frame(height: 1) }
}

// MARK: - Headline

private struct HeadlineView: View {
    let headline: Headline
    let isPolling: Bool
    let onRefresh: () -> Void
    let onSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if let pace = headline.pace {
                        Circle().fill(.token(Theme.pace(pace))).frame(width: 8, height: 8)
                    }
                    Text(headline.text).font(Theme.title)
                }
                if let detail = headline.detail {
                    Text(detail)
                        .font(Theme.caption)
                        .foregroundStyle(.token(Theme.text2))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(isPolling)
                    .help("Refresh all (⌘R)")
                    .accessibilityLabel(isPolling ? "Refreshing" : "Refresh all accounts")
                Button(action: onSettings) { Image(systemName: "gearshape") }
                    .buttonStyle(IconButtonStyle())
                    .keyboardShortcut(",", modifiers: .command)
                    .help("Settings (⌘,)")
                    .accessibilityLabel("Settings")
            }
        }
        .padding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 12))
    }
}

private struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.token(hovering ? Theme.text : Theme.text2))
            .frame(width: 26, height: 26)
            .background(hovering || configuration.isPressed ? Color(nsColor: Theme.controlHover) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }
}

// MARK: - Row

private struct AccountRowView: View {
    let row: AccountRow
    let budget: (days: Int, perDay: Double)
    let now: Date
    let isPolling: Bool
    let isOpen: Bool
    let onToggle: () -> Void
    let onRefresh: () -> Void
    let onFix: () -> Void

    @State private var hovering = false

    /// Left edge of everything under the account's name.
    private static let indent: CGFloat = 16 + 18 + 8

    private var tone: PaceColor? { row.live?.tone }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            if row.numbers != nil {
                Button(action: onToggle) { summary }
                    .buttonStyle(.plain)
                    .background(hovering ? Color(nsColor: Theme.surfaceSubtle) : .clear)
                    .onHover { hovering = $0 }
                    .accessibilityHint(isOpen ? "Hides details" : "Shows details")
            } else {
                summary
            }
            if let note = RowNote(row, now: now, isPolling: isPolling) {
                noteLine(note)
            }
            if isOpen, let reading = row.numbers {
                DetailView(row: row, reading: reading, budget: budget, now: now, onRefresh: onRefresh)
                    .padding(EdgeInsets(top: 0, leading: Self.indent, bottom: 12, trailing: 12))
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                AgentGlyphView(glyph: row.account.glyph, color: Theme.pace(tone), size: 18)
                Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                verdict.layoutPriority(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.token(Theme.text3))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 10)
                    .opacity(row.numbers == nil ? 0 : 1)
                    .accessibilityHidden(true)
            }
            if let reading = row.numbers {
                Group {
                    PaceMeter(reading: reading, workDays: budget.days, tone: tone)
                    HStack(spacing: 8) {
                        Text(reading.usedFacts)
                        Spacer(minLength: 0)
                        if let reset = reading.week?.resetsAt {
                            Text(Format.reset(reset, now: now))
                        }
                    }
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.token(Theme.text2))
                    .lineLimit(1)
                }
                .padding(.leading, 26)
            } else if row.state == .loading {
                LoadingPlaceholder().padding(.leading, 26)
            }
        }
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
        .contentShape(Rectangle())
    }

    private var verdict: some View {
        let verdict = RowVerdict(row)
        return (Text(verdict.figure).font(.system(size: 15, weight: .bold))
            + Text(verdict.figure.isEmpty || verdict.words.isEmpty ? verdict.words : " " + verdict.words)
            .fontWeight(.semibold))
            .monospacedDigit()
            .foregroundColor(.token(verdict.isMuted ? Theme.text2 : Theme.pace(tone)))
            .lineLimit(1)
    }

    private func noteLine(_ note: RowNote) -> some View {
        HStack(spacing: 6) {
            switch note.kind {
            case .warning:
                Circle().fill(.token(Theme.red)).frame(width: 6, height: 6).padding(.horizontal, 3)
            case .clock:
                Image(systemName: "clock").frame(width: 12)
            case .lock:
                Image(systemName: "lock").frame(width: 12)
            case .problem:
                Image(systemName: "exclamationmark.triangle").frame(width: 12)
            }
            Text(note.text)
                .fontWeight(note.kind == .warning ? .semibold : .regular)
                .lineLimit(note.kind == .problem ? 3 : 1)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            switch note.action {
            case .refresh:
                Button("Refresh", action: onRefresh)
                    .buttonStyle(MiniButtonStyle())
                    .disabled(row.isRefreshing)
                    .accessibilityLabel("Refresh \(row.label)")
            case .fixInSettings:
                Button("Fix in Settings", action: onFix).buttonStyle(MiniButtonStyle())
            case nil:
                EmptyView()
            }
        }
        .font(Theme.caption)
        .foregroundStyle(.token(note.kind == .warning ? Theme.red : Theme.text2))
        .padding(EdgeInsets(top: -2, leading: Self.indent, bottom: 8, trailing: 12))
    }
}

/// The week as a bar split into work days. The fill is what was used; the upright line is where
/// today's pace sits. A cached reading has no pace, so it gets the fill alone.
private struct PaceMeter: View {
    let reading: Reading
    let workDays: Int
    let tone: PaceColor?

    private var used: Double { min(max(reading.week?.usedPct ?? 0, 0), 100) }
    private var paceLine: Double? {
        reading.today.map { min(max((reading.week?.usedPct ?? 0) + $0.leftPct, 0), 100) }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let color = Theme.pace(tone)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.token(Theme.track))
                    if let paceLine, paceLine > used {
                        Rectangle().fill(Color(color, opacity: 0.14))
                            .frame(width: width * (paceLine - used) / 100)
                            .offset(x: width * used / 100)
                    }
                    Rectangle().fill(.token(color)).frame(width: width * used / 100)
                    ForEach(Array(1..<max(workDays, 2)), id: \.self) { day in
                        if day < workDays {
                            Rectangle().fill(.token(Theme.surface)).frame(width: 1)
                                .offset(x: width * Double(day) / Double(workDays) - 1)
                        }
                    }
                }
                .frame(height: 6)
                .clipShape(Capsule())
                if let paceLine {
                    Capsule().fill(.token(Theme.text)).frame(width: 2, height: 12)
                        .offset(x: min(max(width * paceLine / 100 - 1, 0), width - 2))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let week = "\(Format.percent(used)) of the week used."
        return paceLine.map { "\(week) Today's pace line is at \(Format.percent($0))." } ?? week
    }
}

private struct LoadingPlaceholder: View {
    @State private var bright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Capsule().fill(.token(Theme.control)).frame(height: 6)
            Capsule().fill(.token(Theme.control)).frame(width: 176, height: 9)
        }
        .opacity(bright || reduceMotion ? 1 : 0.6)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { bright = true }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Details

private struct DetailView: View {
    let row: AccountRow
    let reading: Reading
    let budget: (days: Int, perDay: Double)
    let now: Date
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 3) {
                ForEach(facts, id: \.name) { fact in
                    GridRow {
                        Text(fact.name)
                            .foregroundStyle(.token(Theme.text2))
                            .frame(width: 52, alignment: .leading)
                        Text(fact.value)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .monospacedDigit()
            Hairline()
            HStack {
                Text("agent-usage \(row.account.name)")
                    .font(Theme.mono)
                    .foregroundStyle(.token(Theme.text2))
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(action: onRefresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(MiniButtonStyle())
                    .disabled(row.isRefreshing || reading.isRateLimited)
                    .accessibilityLabel("Refresh \(row.label)")
            }
        }
        .font(Theme.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.token(Theme.surfaceSubtle), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.token(Theme.strokeSubtle)))
    }

    private var facts: [(name: String, value: String)] {
        var facts: [(name: String, value: String)] = []
        if let today = reading.today {
            let points = Format.percent(abs(today.leftPct))
            let side = today.leftPct < 0 && points != "0%" ? "over" : "left"
            facts.append(("Today", "\(points) \(side) · day \(today.day) of \(budget.days) · "
                    + "\(Format.percent(budget.perDay)) a day"))
        } else {
            facts.append(("Today", "Unknown until it refreshes"))
        }
        if let week = reading.week {
            facts.append(("Week", "\(Format.percent(week.usedPct)) used · "
                    + "\(Format.percent(max(100 - week.usedPct, 0))) left"))
        }
        if let near = reading.near, let label = reading.nearLabel {
            let burn = reading.burn?.pctPerDay.map { " · burning \(Format.percent($0)) a day" } ?? ""
            facts.append((label.prefix(1).uppercased() + label.dropFirst(),
                          "\(Format.percent(near.usedPct)) used\(burn)"))
        }
        if let reset = reading.week?.resetsAt {
            let distance = reset > now ? "in \(Format.countdown(to: reset, from: now))" : "passed"
            facts.append(("Resets", "\(Format.moment(reset)) · \(distance)"))
        }
        if let readAt = reading.readAt {
            facts.append(("Read", "\(Format.readTime(readAt, now: now)) · "
                    + (row.live == nil ? "cached" : "live")))
        }
        return facts
    }
}
