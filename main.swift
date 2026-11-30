// Billable Timer — v0.6
// A macOS menu bar app that tracks billable time.
//  • Work: counts automatically while you use the keyboard/mouse, stops when idle.
//  • Meeting / Brainstorm: switched on by you; keeps counting without typing.
//  • Suggests logging a meeting when your microphone is in use (never listens).
//  • Dashboard: live timer, totals per type and client, day timeline, editable log,
//    and "Add time" for anything you forgot to track.
//  • Checks GitHub for new versions and installs them with one click.
//
// Privacy: never records keystrokes or audio. It only reads "seconds since last input",
// "which app is in front" and "is the microphone in use".

import Cocoa
import SwiftUI
import ServiceManagement
import CoreAudio

// MARK: - Types & helpers

enum ActivityType: String, CaseIterable, Identifiable {
    case work = "Work"
    case meeting = "Meeting"
    case brainstorm = "Brainstorm"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .work: return Color(red: 0.11, green: 0.62, blue: 0.46)
        case .meeting: return Color(red: 0.50, green: 0.47, blue: 0.87)
        case .brainstorm: return Color(red: 0.94, green: 0.62, blue: 0.15)
        }
    }
    var symbol: String {
        switch self {
        case .work: return "keyboard"
        case .meeting: return "person.2"
        case .brainstorm: return "lightbulb"
        }
    }
    var menuIcon: String {
        switch self {
        case .work: return "⏱"
        case .meeting: return "👥"
        case .brainstorm: return "💡"
        }
    }
    var lower: String { rawValue.lowercased() }
    var plural: String {
        switch self {
        case .work: return "Work"
        case .meeting: return "Meetings"
        case .brainstorm: return "Brainstorm"
        }
    }
}

struct Segment {
    var start: Date
    var end: Date
    var client: String
    var app: String
    var type: ActivityType = .work
    var note: String = ""
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

struct LogEntry: Identifiable {
    let id: Int              // line number in the CSV (-1 = live block)
    let start: Date
    let end: Date
    let seconds: TimeInterval
    let client: String
    let app: String
    let type: ActivityType
    let note: String
    var isLive: Bool = false
    var key: String = ""     // stable id: "date start client", used to mark hours as invoiced
    var detail: String { note.isEmpty ? app : note }
}

struct ClientTotal: Identifiable {
    var id: String { client }
    let client: String
    let seconds: TimeInterval
}

func csvEscape(_ s: String) -> String {
    if s.contains(",") || s.contains("\"") || s.contains("\n") {
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    return s
}

func parseCSVLine(_ line: String) -> [String] {
    var fields: [String] = []
    var cur = ""
    var inQuotes = false
    let chars = Array(line)
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if inQuotes {
            if c == "\"" {
                if i + 1 < chars.count && chars[i + 1] == "\"" { cur.append("\""); i += 1 } else { inQuotes = false }
            } else { cur.append(c) }
        } else {
            if c == "\"" { inQuotes = true }
            else if c == "," { fields.append(cur); cur = "" }
            else { cur.append(c) }
        }
        i += 1
    }
    fields.append(cur)
    return fields
}

func fmtClock(_ t: TimeInterval) -> String {
    let m = max(0, Int(t)) / 60
    return String(format: "%d:%02d", m / 60, m % 60)
}
func fmtHMS(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
}
func fmtMS(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    return String(format: "%d:%02d", s / 60, s % 60)
}
func fmtLong(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    if s < 60 { return "\(s)s" }
    let m = s / 60
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}
/// Billable hours rounded UP to 0.1 h (6-minute units)
func billableHours(_ t: TimeInterval) -> String {
    guard t > 0 else { return "0.0 h" }
    return String(format: "%.1f h", (t / 360).rounded(.up) / 10)
}

let hhmmFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
func hhmm(_ d: Date) -> String { hhmmFmt.string(from: d) }

func dayTitle(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    let f = DateFormatter(); f.dateFormat = "EEEE d MMMM"
    return f.string(from: d)
}

func clientColor(_ name: String) -> Color {
    if name == "Unassigned" { return .gray }
    let palette: [Color] = [.blue, .teal, .purple, .pink, .indigo, .orange, .mint, .brown, .red, .green]
    let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
    return palette[abs(sum) % palette.count]
}

/// True while any app is using the default microphone. Reads a status flag only — no audio.
func micInUse() -> Bool {
    var deviceID = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
          deviceID != 0 else { return false }
    var running: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
    guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &running) == noErr else { return false }
    return running != 0
}

struct ReleaseInfo {
    let build: Int
    let version: String
    let notes: String
    let dmgURL: URL
}

let releasesAPI = URL(string: "https://api.github.com/repos/IamTravolta/billable-timer/releases/latest")!

// MARK: - Time log (CSV in ~/Library/Application Support/BillableTimer)

final class TimeLog {
    static let header = "date,start,end,minutes,client,app,type,note"
    let folder: URL
    let file: URL
    private let dayFmt: DateFormatter
    private let timeFmt: DateFormatter
    private let fullFmt: DateFormatter

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BillableTimer", isDirectory: true)
        file = folder.appendingPathComponent("timelog.csv")
        dayFmt = DateFormatter(); dayFmt.dateFormat = "yyyy-MM-dd"
        timeFmt = DateFormatter(); timeFmt.dateFormat = "HH:mm:ss"
        fullFmt = DateFormatter(); fullFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? (TimeLog.header + "\n").write(to: file, atomically: true, encoding: .utf8)
        } else {
            // Upgrade the header of a v0.1/v0.2 log (older rows count as Work)
            var all = lines()
            if let first = all.first, first != TimeLog.header {
                all[0] = TimeLog.header
                try? all.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }

    func dayKey(_ d: Date) -> String { dayFmt.string(from: d) }

    func append(_ s: Segment) {
        guard s.duration >= 1 else { return }
        let line = [
            dayFmt.string(from: s.start),
            timeFmt.string(from: s.start),
            timeFmt.string(from: s.end),
            String(format: "%.2f", s.duration / 60),
            csvEscape(s.client),
            csvEscape(s.app),
            s.type.rawValue,
            csvEscape(s.note),
        ].joined(separator: ",") + "\n"
        guard let data = line.data(using: .utf8), let h = try? FileHandle(forWritingTo: file) else { return }
        h.seekToEndOfFile()
        h.write(data)
        h.closeFile()
    }

    private func lines() -> [String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n")
    }

    private func parse(day: String?) -> [LogEntry] {
        var out: [LogEntry] = []
        for (idx, line) in lines().enumerated() where idx > 0 && !line.isEmpty {
            let f = parseCSVLine(line)
            guard f.count >= 6 else { continue }
            if let day = day, f[0] != day { continue }
            guard let mins = Double(f[3]), let start = fullFmt.date(from: "\(f[0]) \(f[1])") else { continue }
            let secs = mins * 60
            let type = f.count > 6 ? (ActivityType(rawValue: f[6]) ?? .work) : .work
            let note = f.count > 7 ? f[7] : ""
            out.append(LogEntry(id: idx, start: start, end: start.addingTimeInterval(secs),
                                seconds: secs, client: f[4], app: f[5], type: type, note: note,
                                key: "\(f[0]) \(f[1]) \(f[4])"))
        }
        return out.sorted { $0.start < $1.start }
    }

    func entries(on day: Date) -> [LogEntry] { parse(day: dayKey(day)) }

    func allEntries() -> [LogEntry] { parse(day: nil) }

    func totals(on day: Date) -> [String: TimeInterval] {
        var out: [String: TimeInterval] = [:]
        for e in entries(on: day) { out[e.client, default: 0] += e.seconds }
        return out
    }

    /// Change (return new fields) or delete (return nil) one line of the CSV.
    func modify(lineIndex: Int, _ change: ([String]) -> [String]?) {
        var all = lines()
        guard lineIndex > 0, lineIndex < all.count else { return }
        var fields = parseCSVLine(all[lineIndex])
        while fields.count < 8 { fields.append(fields.count == 6 ? "Work" : "") }
        if let newFields = change(fields) {
            all[lineIndex] = newFields.map(csvEscape).joined(separator: ",")
        } else {
            all.remove(at: lineIndex)
        }
        try? all.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

// MARK: - Dashboard model

final class DashboardModel: ObservableObject {
    enum State { case tracking, idle, paused }

    weak var app: AppDelegate?

    @Published var state: State = .idle
    @Published var mode: ActivityType = .work
    @Published var modeEnds: Date?
    @Published var modeFromMic = false
    @Published var currentClient = ""
    @Published var currentDetail = ""
    @Published var blockSeconds: TimeInterval = 0
    @Published var idleSeconds: TimeInterval = 0
    @Published var idleThreshold: TimeInterval = 300
    @Published var todayTotal: TimeInterval = 0
    @Published var entries: [LogEntry] = []
    @Published var liveEntry: LogEntry?
    @Published var selectedDay = Date()
    @Published var clients: [String] = []
    @Published var selectedClient = ""
    @Published var showAdd = false
    @Published var updateVersion: String?
    @Published var updateNotes = ""
    @Published var updateStatus: String?
    @Published var invoicedKeys: Set<String> = []

    var rows: [LogEntry] {
        if let l = liveEntry { return entries + [l] }
        return entries
    }
    var clientTotals: [ClientTotal] {
        var t: [String: TimeInterval] = [:]
        for e in rows { t[e.client, default: 0] += e.seconds }
        return t.map { ClientTotal(client: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }
    func typeTotal(_ type: ActivityType) -> TimeInterval {
        rows.filter { $0.type == type }.reduce(0) { $0 + $1.seconds }
    }
    var dayTotal: TimeInterval { rows.reduce(0) { $0 + $1.seconds } }
}

// MARK: - Dashboard views

struct Card<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct TypeTag: View {
    let type: ActivityType
    var body: some View {
        Text(type.rawValue)
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(type.color.opacity(0.16)))
            .foregroundColor(type.color)
    }
}

struct DashboardView: View {
    @ObservedObject var m: DashboardModel

    var body: some View {
        VStack(spacing: 14) {
            if let v = m.updateVersion { UpdateBanner(m: m, version: v) }
            NowCard(m: m)
            HStack(spacing: 12) {
                ForEach(ActivityType.allCases) { t in
                    Card {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(t.plural, systemImage: t.symbol)
                                .font(.subheadline).foregroundColor(.secondary)
                            Text(billableHours(m.typeTotal(t))).font(.title2).fontWeight(.medium)
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                DayCard(m: m)
                ClientCard(m: m).frame(width: 230)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $m.showAdd) { AddTimeSheet(m: m) }
    }
}

struct UpdateBanner: View {
    @ObservedObject var m: DashboardModel
    let version: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundColor(.accentColor).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Billable Timer \(version) is available").fontWeight(.medium)
                if !m.updateNotes.isEmpty {
                    Text(m.updateNotes).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if let status = m.updateStatus {
                ProgressView().controlSize(.small)
                Text(status).foregroundColor(.secondary)
            } else {
                Button("Install update") { m.app?.installUpdate() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.25), lineWidth: 1))
    }
}

/// The bar under the timer: drains while you're idle (Work), or counts down to a meeting's end time.
struct CountdownBar: View {
    @ObservedObject var m: DashboardModel

    var body: some View {
        let info = barInfo()
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(info.color)
                        .frame(width: max(info.fraction > 0 ? 8 : 0, geo.size.width * info.fraction))
                        .shadow(color: info.color.opacity(info.fraction > 0 ? 0.55 : 0), radius: 5)
                        .animation(.linear(duration: 0.9), value: info.fraction)
                }
            }
            .frame(height: 8)
            Text(info.label).font(.caption).foregroundColor(.secondary)
        }
    }

    func barInfo() -> (fraction: Double, color: Color, label: String) {
        if m.state == .paused {
            return (0, .gray, "Tracking is off until you press Resume.")
        }
        if m.mode != .work {
            if let ends = m.modeEnds {
                let total = max(1, ends.timeIntervalSince(Date()) + m.blockSeconds)
                let left = max(0, ends.timeIntervalSinceNow)
                return (left / total, m.mode.color, "Keeps counting without typing · ends in \(fmtMS(left)) (at \(hhmm(ends)))")
            }
            let how = m.modeFromMic ? "ends when your call ends" : "until you end it"
            return (1, m.mode.color, "Keeps counting without typing · \(how)")
        }
        if m.state == .tracking {
            let left = max(0, m.idleThreshold - m.idleSeconds)
            let f = left / max(1, m.idleThreshold)
            let color: Color = f > 0.5 ? ActivityType.work.color : (f > 0.2 ? .orange : .red)
            let label = m.idleSeconds < 3
                ? "Active · the bar drains while you're not typing or moving the mouse"
                : "No input for \(fmtMS(m.idleSeconds)) · stops counting in \(fmtMS(left))"
            return (f, color, label)
        }
        return (0, .orange, "Idle, not counting. Touch the keyboard or mouse to start, or switch to Meeting or Brainstorm.")
    }
}

struct NowCard: View {
    @ObservedObject var m: DashboardModel

    var statusColor: Color {
        if m.state == .paused { return .gray }
        if m.mode != .work { return m.mode.color }
        return m.state == .tracking ? ActivityType.work.color : .orange
    }
    var statusText: String {
        if m.state == .paused { return "Paused" }
        if m.mode != .work { return "\(m.mode.rawValue) in progress" }
        return m.state == .tracking ? "Tracking your activity" : "Idle, not counting"
    }
    var footnote: String {
        if m.state == .paused { return "Tracking is off until you press Resume." }
        if m.mode != .work {
            var s = "Keeps counting without typing"
            if let e = m.modeEnds { s += " · ends at \(hhmm(e))" }
            else if m.modeFromMic { s += " · ends when your call ends" }
            else { s += " · until you end it" }
            return s + "."
        }
        if m.state == .tracking {
            return "No input for \(fmtMS(m.idleSeconds)) · stops counting at \(fmtMS(m.idleThreshold))."
        }
        return "Touch the keyboard or mouse to start, or switch to Meeting or Brainstorm."
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("", selection: Binding(get: { m.mode }, set: { m.app?.requestMode($0) })) {
                        ForEach(ActivityType.allCases) { t in Text(t.rawValue).tag(t) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 320)
                    Spacer()
                    Text("Today \(fmtClock(m.todayTotal)) · \(billableHours(m.todayTotal)) billable")
                        .foregroundColor(.secondary)
                    Button(action: { m.app?.openInvoices() }) { Label("Invoices", systemImage: "doc.text") }
                }
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle().fill(statusColor).frame(width: 9, height: 9)
                            Text(statusText).foregroundColor(statusColor)
                        }
                        Text(fmtHMS(m.blockSeconds))
                            .font(.system(size: 46, weight: .medium, design: .monospaced))
                        Text(m.state == .idle && m.mode == .work ? "Waiting for activity" : "\(m.currentClient) · \(m.currentDetail)")
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(get: { m.selectedClient }, set: { m.app?.selectClient($0) })) {
                            ForEach(m.clients, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Button("New client…") { m.app?.addClient() }
                        if m.mode != .work && m.state != .paused {
                            Button("End \(m.mode.lower)") { m.app?.stopMode(at: Date()) }
                                .buttonStyle(.borderedProminent)
                                .tint(m.mode.color)
                        } else {
                            Button(m.state == .paused ? "Resume" : "Pause") { m.app?.togglePause() }
                        }
                    }
                }
                CountdownBar(m: m)
            }
        }
    }
}

struct DayStrip: View {
    let entries: [LogEntry]

    func secondsIntoDay(_ d: Date) -> Double {
        d.timeIntervalSince(Calendar.current.startOfDay(for: d))
    }

    var body: some View {
        let cal = Calendar.current
        let firstHour = min(8, entries.map { cal.component(.hour, from: $0.start) }.min() ?? 8)
        let lastHour = min(24, max(19, (entries.map { cal.component(.hour, from: $0.end) + 1 }.max() ?? 19)))
        let span = Double(lastHour - firstHour) * 3600
        let hours = Array(stride(from: firstHour, through: lastHour, by: 2))

        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
                    ForEach(entries) { e in
                        let x = (secondsIntoDay(e.start) - Double(firstHour) * 3600) / span * geo.size.width
                        let w = max(2, e.seconds / span * geo.size.width)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(e.type.color)
                            .frame(width: w, height: geo.size.height)
                            .offset(x: x)
                            .help("\(hhmm(e.start))–\(e.isLive ? "now" : hhmm(e.end))  \(e.type.rawValue) · \(e.client) · \(e.detail)")
                    }
                }
            }
            .frame(height: 16)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(hours, id: \.self) { h in
                        Text(String(format: "%02d", h))
                            .font(.caption2).foregroundColor(.secondary)
                            .offset(x: Double(h - firstHour) * 3600 / span * geo.size.width - 6)
                    }
                }
            }
            .frame(height: 14)
        }
    }
}

struct DayCard: View {
    @ObservedObject var m: DashboardModel

    var body: some View {
        let rows = Array(m.rows.reversed())
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button(action: { m.app?.shiftDay(-1) }) { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                    Text(dayTitle(m.selectedDay)).font(.headline)
                    Button(action: { m.app?.shiftDay(1) }) { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                        .disabled(Calendar.current.isDateInToday(m.selectedDay))
                    Text("· \(fmtLong(m.dayTotal))").foregroundColor(.secondary)
                    Spacer()
                    Button(action: { m.showAdd = true }) { Label("Add time", systemImage: "plus") }
                }
                DayStrip(entries: m.rows)
                if rows.isEmpty {
                    Text("No time logged on this day yet.")
                        .foregroundColor(.secondary)
                        .padding(.vertical, 20)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { e in
                            VStack(spacing: 0) {
                                Divider()
                                HStack(spacing: 12) {
                                    Text("\(hhmm(e.start)) – \(e.isLive ? "now" : hhmm(e.end))")
                                        .font(.system(.body, design: .monospaced))
                                        .frame(width: 120, alignment: .leading)
                                    Text(fmtLong(e.seconds)).monospacedDigit()
                                        .frame(width: 60, alignment: .leading)
                                    TypeTag(type: e.type).frame(width: 90, alignment: .leading)
                                    Text("\(e.client) · \(e.detail)").foregroundColor(.secondary).lineLimit(1)
                                    Spacer()
                                    if m.invoicedKeys.contains(e.key) {
                                        Label("Invoiced", systemImage: "checkmark.seal").font(.caption).foregroundColor(.secondary)
                                    }
                                    if e.isLive { Text("live").font(.caption).foregroundColor(e.type.color) }
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .contextMenu {
                                    if !e.isLive {
                                        Menu("Change type") {
                                            ForEach(ActivityType.allCases) { t in
                                                Button(t.rawValue) { m.app?.setType(e, to: t) }
                                            }
                                        }
                                        Menu("Move to client") {
                                            ForEach(m.clients, id: \.self) { c in
                                                Button(c) { m.app?.moveEntry(e, to: c) }
                                            }
                                        }
                                        Button("Delete") { m.app?.deleteEntry(e) }
                                    }
                                }
                            }
                        }
                    }
                }
                Text("Right-click a row to change its type or client, or delete it.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct ClientCard: View {
    @ObservedObject var m: DashboardModel

    var body: some View {
        let totals = m.clientTotals
        let maxT = max(1, totals.first?.seconds ?? 1)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("By client").font(.headline)
                if totals.isEmpty {
                    Text("Nothing yet.").foregroundColor(.secondary)
                }
                ForEach(totals) { ct in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Circle().fill(clientColor(ct.client)).frame(width: 8, height: 8)
                            Text(ct.client).lineLimit(1)
                            Spacer()
                            Text(billableHours(ct.seconds)).monospacedDigit()
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.06))
                                Capsule().fill(clientColor(ct.client))
                                    .frame(width: max(4, geo.size.width * ct.seconds / maxT))
                            }
                        }
                        .frame(height: 5)
                    }
                }
                if !totals.isEmpty {
                    Divider()
                    HStack {
                        Text("Total").fontWeight(.medium)
                        Spacer()
                        Text(billableHours(m.dayTotal)).fontWeight(.medium).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct AddTimeSheet: View {
    @ObservedObject var m: DashboardModel
    @State private var type: ActivityType
    @State private var client: String
    @State private var start: Date
    @State private var end: Date
    @State private var note = ""
    @State private var error = ""

    init(m: DashboardModel) {
        self._m = ObservedObject(wrappedValue: m)
        let cal = Calendar.current
        var s: Date
        var e: Date
        if cal.isDateInToday(m.selectedDay) {
            let now = Date()
            let minute = cal.component(.minute, from: now)
            e = cal.date(byAdding: .minute, value: -(minute % 15), to: now) ?? now
            s = e.addingTimeInterval(-3600)
        } else {
            s = cal.date(bySettingHour: 10, minute: 0, second: 0, of: m.selectedDay) ?? m.selectedDay
            e = s.addingTimeInterval(3600)
        }
        _type = State(initialValue: .meeting)
        _client = State(initialValue: m.selectedClient)
        _start = State(initialValue: s)
        _end = State(initialValue: e)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add time").font(.title3).fontWeight(.medium)
            Text(dayTitle(m.selectedDay)).foregroundColor(.secondary)
            Picker("Type", selection: $type) {
                ForEach(ActivityType.allCases) { t in Text(t.rawValue).tag(t) }
            }
            .pickerStyle(.segmented)
            Picker("Client", selection: $client) {
                ForEach(m.clients, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                DatePicker("From", selection: $start, displayedComponents: [.hourAndMinute])
                DatePicker("to", selection: $end, displayedComponents: [.hourAndMinute])
            }
            TextField("What was it? For example: kickoff call", text: $note)
            if !error.isEmpty {
                Text(error).font(.caption).foregroundColor(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { m.showAdd = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard end > start else { error = "The end time has to be after the start time."; return }
                    m.app?.addManual(type: type, client: client, start: start, end: end, note: note)
                    m.showAdd = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onChange(of: start) { _ in error = "" }
        .onChange(of: end) { _ in error = "" }
    }
}

struct CallPrompt: View {
    let client: String
    let onYes: () -> Void
    let onNo: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").foregroundColor(ActivityType.meeting.color)
                Text("Looks like you're in a call").fontWeight(.medium)
            }
            Text("Log it as a meeting for \(client)? It stops by itself when the call ends.")
                .font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not a meeting", action: onNo)
                Button("Log as meeting", action: onYes)
                    .buttonStyle(.borderedProminent)
                    .tint(ActivityType.meeting.color)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let log = TimeLog()
    let defaults = UserDefaults.standard
    let model = DashboardModel()
    let billing = BillingStore()
    var invoicesWindow: NSWindow?
    var statusItem: NSStatusItem!
    var ticker: Timer?
    var window: NSWindow?
    var callPanel: NSPanel?

    var current: Segment?
    var awaySince: Date?
    var isPrompting = false
    var paused = false
    var lastApp = "Unknown"
    var lastIdle: TimeInterval = 0
    var todayKey = ""
    var closedToday: [String: TimeInterval] = [:]

    // Meeting / brainstorm mode
    var mode: ActivityType = .work
    var modeEnds: Date?
    var modeNote = ""
    var modeFromMic = false
    var lastStillCheck = Date()

    // Updates
    var availableUpdate: ReleaseInfo?
    var updateTimer: Timer?
    var currentBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0 }
    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    // Microphone
    var micOnSince: Date?
    var micOffSince: Date?
    var micPrompted = false

    // Settings
    var clients: [String] {
        get { defaults.stringArray(forKey: "clients") ?? ["Unassigned"] }
        set { defaults.set(newValue, forKey: "clients") }
    }
    var selectedClient: String {
        get { defaults.string(forKey: "client") ?? "Unassigned" }
        set { defaults.set(newValue, forKey: "client") }
    }
    var appRules: [String: String] {
        get { defaults.dictionary(forKey: "appRules") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "appRules") }
    }
    var idleThreshold: TimeInterval { TimeInterval(max(1, defaults.integer(forKey: "idleMinutes"))) * 60 }
    var micSuggest: Bool { defaults.bool(forKey: "micSuggest") }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["idleMinutes": 5, "clients": ["Unassigned"], "client": "Unassigned", "micSuggest": true])
        model.app = self
        billing.app = self

        // Only one copy may run: close any older copy that is still open
        let me = ProcessInfo.processInfo.processIdentifier
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where other.processIdentifier != me {
            other.terminate()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(self, selector: #selector(systemWentAway(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemWentAway(_:)),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)

        let t = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        tick()
        enableLoginItemOnFirstRun()
        openDashboard()

        // Check for a new version shortly after launch, then every 6 hours
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.checkForUpdates(manual: false) }
        let ut = Timer(timeInterval: 6 * 3600, target: self, selector: #selector(periodicUpdateCheck),
                       userInfo: nil, repeats: true)
        RunLoop.main.add(ut, forMode: .common)
        updateTimer = ut
    }

    func applicationWillTerminate(_ notification: Notification) {
        closeSegment(at: Date())
    }

    func enableLoginItemOnFirstRun() {
        guard !defaults.bool(forKey: "loginItemSetUp") else { return }
        guard Bundle.main.bundlePath.hasPrefix("/Applications") ||
              Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications") else { return }
        if #available(macOS 13.0, *) {
            try? SMAppService.mainApp.register()
        }
        defaults.set(true, forKey: "loginItemSetUp")
    }

    // MARK: Core loop (every second)

    @objc func tick() {
        if isPrompting { return }
        let now = Date()
        rolloverIfNewDay(now)

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastApp = front.localizedName ?? "Unknown"
        }
        lastIdle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        updateMic(now)

        if !paused {
            if mode == .work { tickWork(now) } else { tickMode(now) }
        }
        updateTitle()
        pushLive()
    }

    func tickWork(_ now: Date) {
        let idle = lastIdle
        let client = appRules[lastApp] ?? selectedClient

        if var seg = current {
            if idle >= idleThreshold {
                let lastActive = now.addingTimeInterval(-idle)
                closeSegment(at: max(lastActive, seg.start))
                awaySince = lastActive
            } else if seg.app != lastApp || seg.client != client {
                closeSegment(at: now)
                current = Segment(start: now, end: now, client: client, app: lastApp)
            } else {
                seg.end = now
                current = seg
            }
        } else if idle < 3 {
            let back = now.addingTimeInterval(-idle)
            if let away = awaySince {
                awaySince = nil
                if back.timeIntervalSince(away) >= idleThreshold {
                    askAboutAway(from: away, to: back, client: client)
                    if mode != .work { return }
                }
            }
            current = Segment(start: back, end: Date(), client: client, app: lastApp)
        }

        // Suggest a meeting when the microphone has been on for a while
        if micSuggest, !micPrompted, callPanel == nil, let on = micOnSince, now.timeIntervalSince(on) >= 45 {
            micPrompted = true
            showCallPanel()
        }
    }

    func tickMode(_ now: Date) {
        if let ends = modeEnds, now >= ends {
            modeTimeUp(at: ends)
            return
        }
        if now.timeIntervalSince(lastStillCheck) >= 2 * 3600 {
            askStillGoing()
            if mode == .work { return }
        }
        let label = modeNote.isEmpty ? mode.rawValue : modeNote
        if var seg = current {
            if seg.client != selectedClient || seg.type != mode {
                closeSegment(at: now)
                current = Segment(start: now, end: now, client: selectedClient, app: label, type: mode, note: modeNote)
            } else {
                seg.end = now
                current = seg
            }
        } else {
            current = Segment(start: now, end: now, client: selectedClient, app: label, type: mode, note: modeNote)
        }
    }

    func updateMic(_ now: Date) {
        if micInUse() {
            micOffSince = nil
            if micOnSince == nil { micOnSince = now }
        } else if micOnSince != nil {
            if micOffSince == nil { micOffSince = now }
            if let off = micOffSince, now.timeIntervalSince(off) >= 30 {
                micOnSince = nil
                micOffSince = nil
                micPrompted = false
                hideCallPanel()
                if mode == .meeting && modeFromMic { stopMode(at: off) }
            }
        }
    }

    @objc func systemWentAway(_ note: Notification) {
        // In Meeting/Brainstorm mode the clock keeps running (you may be away from the Mac on purpose)
        guard mode == .work else { return }
        if current != nil {
            closeSegment(at: Date())
            awaySince = Date()
        }
        updateTitle()
        pushLive()
    }

    func record(_ seg: Segment) {
        log.append(seg)
        if log.dayKey(seg.start) == todayKey {
            closedToday[seg.client, default: 0] += max(0, seg.duration)
        }
        reloadEntries()
    }

    func closeSegment(at t: Date) {
        guard var seg = current else { return }
        seg.end = max(seg.start, t)
        current = nil
        record(seg)
    }

    func rolloverIfNewDay(_ now: Date) {
        let key = log.dayKey(now)
        guard key != todayKey else { return }
        let wasViewingToday = todayKey.isEmpty || log.dayKey(model.selectedDay) == todayKey
        if let seg = current {
            let midnight = Calendar.current.startOfDay(for: now)
            if seg.start < midnight {
                closeSegment(at: midnight)
                var next = seg
                next.start = midnight
                next.end = now
                current = next
            }
        }
        todayKey = key
        closedToday = log.totals(on: now)
        if wasViewingToday { model.selectedDay = now }
        reloadEntries()
    }

    func todayTotals() -> [String: TimeInterval] {
        var t = closedToday
        if let s = current { t[s.client, default: 0] += max(0, s.duration) }
        return t
    }

    func updateTitle() {
        let all = todayTotals().values.reduce(0, +)
        let icon: String
        if paused { icon = "⏸" }
        else if mode != .work { icon = mode.menuIcon }
        else { icon = current != nil ? "⏱" : "💤" }
        let client = current?.client ?? (appRules[lastApp] ?? selectedClient)
        let badge = availableUpdate != nil ? " ⬆︎" : ""
        statusItem.button?.title = "\(icon) \(fmtClock(all)) · \(client)\(badge)"
    }

    // MARK: Modes

    func requestMode(_ t: ActivityType) {
        guard t != mode else { return }
        DispatchQueue.main.async {
            if t == .work { self.stopMode(at: Date()) } else { self.showStartDialog(t) }
        }
    }

    func showStartDialog(_ t: ActivityType) {
        isPrompting = true
        defer { isPrompting = false; tick() }
        NSApp.activate(ignoringOtherApps: true)

        let a = NSAlert()
        a.messageText = "Start \(t.lower)"
        a.informativeText = "The timer keeps running without typing until you end it."

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 124))
        let note = NSTextField(frame: NSRect(x: 0, y: 100, width: 300, height: 24))
        note.placeholderString = t == .meeting ? "What's it about? For example: kickoff call" : "Topic, for example: campaign ideas"
        let clientPop = NSPopUpButton(frame: NSRect(x: 0, y: 66, width: 300, height: 26), pullsDown: false)
        clientPop.addItems(withTitles: clients)
        clientPop.selectItem(withTitle: selectedClient)
        let startPop = NSPopUpButton(frame: NSRect(x: 0, y: 33, width: 300, height: 26), pullsDown: false)
        let startOptions = [0, 5, 10, 15, 30]
        startPop.addItems(withTitles: startOptions.map { $0 == 0 ? "Started now" : "Started \($0) min ago" })
        let endPop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        let endOptions = [0, 15, 30, 45, 60, 90, 120]
        endPop.addItems(withTitles: ["No end time, I'll end it", "Ends after 15 min", "Ends after 30 min",
                                     "Ends after 45 min", "Ends after 1 h", "Ends after 1.5 h", "Ends after 2 h"])
        box.addSubview(note); box.addSubview(clientPop); box.addSubview(startPop); box.addSubview(endPop)
        a.accessoryView = box
        a.addButton(withTitle: "Start \(t.lower)")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = note

        guard a.runModal() == .alertFirstButtonReturn else { return }
        let now = Date()
        let start = now.addingTimeInterval(-Double(startOptions[max(0, startPop.indexOfSelectedItem)]) * 60)
        let mins = endOptions[max(0, endPop.indexOfSelectedItem)]
        startMode(t, client: clientPop.titleOfSelectedItem ?? selectedClient,
                  note: note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                  start: start, ends: mins == 0 ? nil : start.addingTimeInterval(Double(mins) * 60), fromMic: false)
    }

    func startMode(_ t: ActivityType, client: String, note: String, start: Date, ends: Date?, fromMic: Bool) {
        if let seg = current { closeSegment(at: max(seg.start, start)) }
        paused = false
        awaySince = nil
        mode = t
        modeNote = note
        modeEnds = ends
        modeFromMic = fromMic
        lastStillCheck = Date()
        selectedClient = client
        let label = note.isEmpty ? t.rawValue : note
        current = Segment(start: start, end: Date(), client: client, app: label, type: t, note: note)
        hideCallPanel()
        updateTitle()
        pushLive()
    }

    func stopMode(at t: Date) {
        if mode != .work { closeSegment(at: t) }
        mode = .work
        modeEnds = nil
        modeNote = ""
        modeFromMic = false
        awaySince = nil
        updateTitle()
        pushLive()
    }

    func modeTimeUp(at ends: Date) {
        let finished = mode
        closeSegment(at: ends)
        isPrompting = true
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Your \(finished.lower) ended at \(hhmm(ends))"
        a.informativeText = "Still going? You can add more time."
        a.addButton(withTitle: "Done")
        a.addButton(withTitle: "Add 15 min")
        a.addButton(withTitle: "Keep going, no end time")
        let r = a.runModal()
        isPrompting = false
        switch r {
        case .alertSecondButtonReturn, .alertThirdButtonReturn:
            let label = modeNote.isEmpty ? finished.rawValue : modeNote
            current = Segment(start: ends, end: Date(), client: selectedClient, app: label, type: finished, note: modeNote)
            modeEnds = (r == .alertSecondButtonReturn) ? max(Date(), ends).addingTimeInterval(15 * 60) : nil
        default:
            mode = .work
            modeEnds = nil
            modeNote = ""
            modeFromMic = false
            awaySince = nil
        }
    }

    func askStillGoing() {
        lastStillCheck = Date()
        guard let seg = current else { return }
        isPrompting = true
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Still in your \(mode.lower)?"
        a.informativeText = "It started at \(hhmm(seg.start)) and has been running for \(fmtLong(seg.duration))."
        a.addButton(withTitle: "Yes, keep going")
        a.addButton(withTitle: "End it now")
        let lastActive = Date().addingTimeInterval(-lastIdle)
        if lastActive > seg.start {
            a.addButton(withTitle: "It ended at \(hhmm(lastActive))")
        }
        let r = a.runModal()
        isPrompting = false
        lastStillCheck = Date()
        if r == .alertSecondButtonReturn { stopMode(at: Date()) }
        else if r == .alertThirdButtonReturn { stopMode(at: lastActive) }
    }

    // MARK: Call suggestion panel

    func showCallPanel() {
        let view = CallPrompt(client: selectedClient, onYes: { [weak self] in
            guard let self = self else { return }
            self.startMode(.meeting, client: self.selectedClient, note: "Call",
                           start: self.micOnSince ?? Date(), ends: nil, fromMic: true)
        }, onNo: { [weak self] in
            self?.hideCallPanel()
        })
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 130),
                            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Billable Timer"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - panel.frame.width - 16, y: f.maxY - 16))
        }
        panel.orderFrontRegardless()
        callPanel = panel
    }

    func hideCallPanel() {
        callPanel?.orderOut(nil)
        callPanel = nil
    }

    // MARK: Updates

    @objc func periodicUpdateCheck() { checkForUpdates(manual: false) }

    @objc func checkForUpdatesFromMenu() { checkForUpdates(manual: true) }

    func checkForUpdates(manual: Bool) {
        var req = URLRequest(url: releasesAPI)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var info: ReleaseInfo?
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tag = json["tag_name"] as? String,
               let assets = json["assets"] as? [[String: Any]],
               let asset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
               let urlString = asset["browser_download_url"] as? String,
               let url = URL(string: urlString) {
                // Tags look like v0.4-build1004
                let parts = tag.components(separatedBy: "-build")
                let build = Int(parts.last ?? "") ?? 0
                let version = parts.first.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 } ?? tag
                let body = (json["body"] as? String ?? "")
                    .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .prefix(2).joined(separator: " ")
                info = ReleaseInfo(build: build, version: version, notes: body, dmgURL: url)
            }
            DispatchQueue.main.async { self.handleUpdateCheck(info, manual: manual, gotAnswer: data != nil) }
        }.resume()
    }

    func handleUpdateCheck(_ info: ReleaseInfo?, manual: Bool, gotAnswer: Bool) {
        if let info = info, info.build > currentBuild {
            availableUpdate = info
            model.updateVersion = info.version
            model.updateNotes = info.notes
            updateTitle()
            if manual { openDashboard() }
            return
        }
        guard manual else { return }
        let a = NSAlert()
        if info != nil || gotAnswer {
            a.messageText = "You're up to date"
            a.informativeText = "Billable Timer \(currentVersion) is the newest version."
        } else {
            a.messageText = "Couldn't check for updates"
            a.informativeText = "Check your internet connection and try again."
        }
        NSApp.activate(ignoringOtherApps: true)
        isPrompting = true
        a.runModal()
        isPrompting = false
    }

    @objc func installUpdate() {
        guard let rel = availableUpdate, model.updateStatus == nil else { return }
        openDashboard()
        model.updateStatus = "Downloading…"
        URLSession.shared.downloadTask(with: rel.dmgURL) { tmp, _, _ in
            var dmg: URL?
            if let tmp = tmp {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("BillableTimer-update.dmg")
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { dmg = dest }
            }
            DispatchQueue.main.async {
                if let dmg = dmg { self.applyUpdate(dmg: dmg) } else { self.updateFailed() }
            }
        }.resume()
    }

    func updateFailed() {
        model.updateStatus = nil
        let a = NSAlert()
        a.messageText = "The update couldn't be downloaded"
        a.informativeText = "Check your internet connection and try again."
        NSApp.activate(ignoringOtherApps: true)
        isPrompting = true
        a.runModal()
        isPrompting = false
    }

    /// Hands the swap to a small helper script: it waits for this app to quit,
    /// replaces the app with the new one from the disk image, and opens it again.
    func applyUpdate(dmg: URL) {
        model.updateStatus = "Installing…"
        let target = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        #!/bin/bash
        MNT=$(mktemp -d /tmp/billabletimer-mnt.XXXXXX)
        hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "\(dmg.path)" >/dev/null || exit 1
        while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done
        rm -rf "\(target).new"
        if ditto "$MNT/BillableTimer.app" "\(target).new"; then
          rm -rf "\(target)"
          mv "\(target).new" "\(target)"
        fi
        hdiutil detach "$MNT" >/dev/null 2>&1
        xattr -dr com.apple.quarantine "\(target)" 2>/dev/null
        open "\(target)"
        """
        let scriptURL = FileManager.default.temporaryDirectory.appendingPathComponent("billabletimer-update.sh")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", "nohup /bin/bash '\(scriptURL.path)' >/dev/null 2>&1 &"]
            try p.run()
        } catch {
            updateFailed()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }

    // MARK: Dashboard plumbing

    @objc func openDashboard() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Billable Timer"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: DashboardView(m: model))
            w.center()
            window = w
        }
        reloadEntries()
        pushLive()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func pushLive() {
        guard let w = window, w.isVisible else { return }
        model.state = paused ? .paused : (current != nil ? .tracking : .idle)
        model.mode = mode
        model.modeEnds = modeEnds
        model.modeFromMic = modeFromMic
        model.currentClient = current?.client ?? (appRules[lastApp] ?? selectedClient)
        model.currentDetail = current?.app ?? lastApp
        model.blockSeconds = current?.duration ?? 0
        model.idleSeconds = lastIdle
        model.idleThreshold = idleThreshold
        model.todayTotal = todayTotals().values.reduce(0, +)
        model.clients = clients
        model.selectedClient = selectedClient
        if let s = current, Calendar.current.isDate(model.selectedDay, inSameDayAs: Date()) {
            model.liveEntry = LogEntry(id: -1, start: s.start, end: s.end, seconds: max(0, s.duration),
                                       client: s.client, app: s.app, type: s.type, note: s.note, isLive: true)
        } else {
            model.liveEntry = nil
        }
    }

    func reloadEntries() {
        guard window != nil else { return }
        model.entries = log.entries(on: model.selectedDay)
        model.invoicedKeys = billing.invoicedKeys
    }

    @objc func openInvoices() {
        if invoicesWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Invoices"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: InvoicesView(store: billing))
            w.center()
            invoicesWindow = w
        }
        billing.objectWillChange.send()
        invoicesWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func afterEdit() {
        closedToday = log.totals(on: Date())
        reloadEntries()
        updateTitle()
        pushLive()
    }

    func shiftDay(_ n: Int) {
        guard let d = Calendar.current.date(byAdding: .day, value: n, to: model.selectedDay) else { return }
        if d > Date() && !Calendar.current.isDateInToday(d) { return }
        model.selectedDay = d
        reloadEntries()
        pushLive()
    }

    func selectClient(_ c: String) {
        selectedClient = c
        tick()
    }

    func addManual(type: ActivityType, client: String, start: Date, end: Date, note: String) {
        let label = note.isEmpty ? "Added by hand" : note
        record(Segment(start: start, end: end, client: client, app: label, type: type, note: note))
        afterEdit()
    }

    func moveEntry(_ e: LogEntry, to client: String) {
        log.modify(lineIndex: e.id) { f in var f = f; f[4] = client; return f }
        afterEdit()
    }

    func setType(_ e: LogEntry, to type: ActivityType) {
        log.modify(lineIndex: e.id) { f in var f = f; f[6] = type.rawValue; return f }
        afterEdit()
    }

    func deleteEntry(_ e: LogEntry) {
        let a = NSAlert()
        a.messageText = "Delete this block?"
        a.informativeText = "\(hhmm(e.start))–\(hhmm(e.end)), \(fmtLong(e.seconds)), \(e.type.rawValue) · \(e.client) · \(e.detail)"
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        isPrompting = true
        let r = a.runModal()
        isPrompting = false
        guard r == .alertFirstButtonReturn else { return }
        log.modify(lineIndex: e.id) { _ in nil }
        afterEdit()
    }

    // MARK: "Welcome back" prompt

    func askAboutAway(from: Date, to: Date, client: String) {
        isPrompting = true
        defer { isPrompting = false }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Welcome back. You were away \(fmtLong(to.timeIntervalSince(from)))"
        a.informativeText = "From \(hhmm(from)) to \(hhmm(to)). Was that billable time for \(client)?"
        a.addButton(withTitle: "It was a meeting")
        a.addButton(withTitle: "It was brainstorming")
        a.addButton(withTitle: "Other work")
        a.addButton(withTitle: "Not billable")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            record(Segment(start: from, end: to, client: client, app: "Meeting (away from Mac)", type: .meeting))
        case .alertSecondButtonReturn:
            record(Segment(start: from, end: to, client: client, app: "Brainstorm (away from Mac)", type: .brainstorm))
        case .alertThirdButtonReturn:
            record(Segment(start: from, end: to, client: client, app: "Work (away from Mac)", type: .work))
        default:
            break
        }
    }

    // MARK: Menu bar menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let totals = todayTotals()
        let all = totals.values.reduce(0, +)

        if let u = availableUpdate {
            menu.addItem(item("⬆︎ Install update (\(u.version))", #selector(installUpdate)))
            menu.addItem(.separator())
        }
        menu.addItem(item("Open Dashboard", #selector(openDashboard), key: "d"))
        menu.addItem(label("Today: \(fmtLong(all))  ·  billable \(billableHours(all))"))
        menu.addItem(.separator())

        if mode != .work {
            let running = current.map { fmtLong($0.duration) } ?? ""
            menu.addItem(label("\(mode.menuIcon) \(mode.rawValue) running \(running)"))
            menu.addItem(item("End \(mode.lower)", #selector(endModeFromMenu), key: "e"))
        } else {
            menu.addItem(item("👥 Start meeting…", #selector(startMeetingFromMenu), key: "m"))
            menu.addItem(item("💡 Start brainstorm…", #selector(startBrainstormFromMenu), key: "b"))
        }
        menu.addItem(item("Add time…", #selector(addTimeFromMenu)))
        menu.addItem(item("Invoices…", #selector(openInvoices), key: "i"))
        menu.addItem(.separator())

        let clientItem = NSMenuItem(title: "Bill to: \(selectedClient)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for c in clients {
            let i = item(c, #selector(pickClient(_:)))
            i.representedObject = c
            i.state = (c == selectedClient) ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(item("New client…", #selector(addClient)))
        if selectedClient != "Unassigned" {
            sub.addItem(item("Remove “\(selectedClient)”", #selector(removeClient)))
        }
        clientItem.submenu = sub
        menu.addItem(clientItem)

        if lastApp != "Unknown" {
            if let ruled = appRules[lastApp] {
                let i = item("Stop auto-billing \(lastApp) to \(ruled)", #selector(removeRule(_:)))
                i.representedObject = lastApp
                menu.addItem(i)
            } else if selectedClient != "Unassigned" {
                menu.addItem(item("Always bill \(lastApp) to \(selectedClient)", #selector(addRule)))
            }
        }
        if !appRules.isEmpty {
            let rulesItem = NSMenuItem(title: "App rules", action: nil, keyEquivalent: "")
            let rs = NSMenu()
            for (app, c) in appRules.sorted(by: { $0.key < $1.key }) {
                let i = item("\(app) → \(c)   (click to remove)", #selector(removeRule(_:)))
                i.representedObject = app
                rs.addItem(i)
            }
            rulesItem.submenu = rs
            menu.addItem(rulesItem)
        }
        menu.addItem(.separator())

        menu.addItem(item(paused ? "Resume tracking" : "Pause tracking", #selector(togglePause), key: "p"))

        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sm = NSMenu()
        let idleItem = NSMenuItem(title: "Stop work timer after idle for…", action: nil, keyEquivalent: "")
        let idleMenu = NSMenu()
        let currentIdle = defaults.integer(forKey: "idleMinutes")
        for m in [2, 5, 10, 15, 30] {
            let i = item("\(m) minutes", #selector(setIdle(_:)))
            i.tag = m
            i.state = (m == currentIdle) ? .on : .off
            idleMenu.addItem(i)
        }
        idleItem.submenu = idleMenu
        sm.addItem(idleItem)
        let mic = item("Suggest a meeting when the microphone is on", #selector(toggleMicSuggest))
        mic.state = micSuggest ? .on : .off
        sm.addItem(mic)
        if #available(macOS 13.0, *) {
            let i = item("Start at login", #selector(toggleLogin))
            i.state = SMAppService.mainApp.status == .enabled ? .on : .off
            sm.addItem(i)
        }
        sm.addItem(item("Check for updates now", #selector(checkForUpdatesFromMenu)))
        sm.addItem(label("Version \(currentVersion) (build \(currentBuild))"))
        sm.addItem(.separator())
        sm.addItem(item("Open time log (CSV)", #selector(openLog)))
        sm.addItem(item("Show log in Finder", #selector(revealLog)))
        settings.submenu = sm
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(item("Quit Billable Timer", #selector(quit), key: "q"))
    }

    func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    func label(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    // MARK: Actions

    @objc func startMeetingFromMenu() { showStartDialog(.meeting) }
    @objc func startBrainstormFromMenu() { showStartDialog(.brainstorm) }
    @objc func endModeFromMenu() { stopMode(at: Date()) }
    @objc func addTimeFromMenu() {
        openDashboard()
        model.showAdd = true
    }

    @objc func pickClient(_ sender: NSMenuItem) {
        if let c = sender.representedObject as? String { selectClient(c) }
    }

    @objc func addClient() {
        isPrompting = true
        defer { isPrompting = false }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "New client or project"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Acme BV – Website"
        a.accessoryView = field
        a.addButton(withTitle: "Add")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        if a.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                if !clients.contains(name) { clients = clients + [name] }
                selectedClient = name
            }
        }
        pushLive()
    }

    @objc func removeClient() {
        let c = selectedClient
        var list = clients.filter { $0 != c }
        if !list.contains("Unassigned") { list.insert("Unassigned", at: 0) }
        clients = list
        appRules = appRules.filter { $0.value != c }
        selectedClient = "Unassigned"
        pushLive()
    }

    @objc func addRule() {
        var r = appRules
        r[lastApp] = selectedClient
        appRules = r
    }

    @objc func removeRule(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? String else { return }
        var r = appRules
        r.removeValue(forKey: app)
        appRules = r
    }

    @objc func togglePause() {
        if paused {
            paused = false
            awaySince = nil
        } else {
            if mode != .work { stopMode(at: Date()) }
            closeSegment(at: Date())
            paused = true
        }
        updateTitle()
        pushLive()
    }

    @objc func setIdle(_ sender: NSMenuItem) {
        defaults.set(sender.tag, forKey: "idleMinutes")
    }

    @objc func toggleMicSuggest() {
        defaults.set(!micSuggest, forKey: "micSuggest")
        if !micSuggest { hideCallPanel() }
    }

    @objc func openLog() { NSWorkspace.shared.open(log.file) }

    @objc func revealLog() { NSWorkspace.shared.activateFileViewerSelecting([log.file]) }

    @objc func toggleLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change “Start at login”"
            a.informativeText = "Move BillableTimer.app into your Applications folder and try again.\n\n\(error.localizedDescription)"
            a.runModal()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
