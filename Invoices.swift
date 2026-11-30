// Billable Timer — invoicing
// Business profile + template, client details and rates, invoice drafts from the time log,
// PDF rendering (with optional timesheet), invoice history.

import Cocoa
import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// MARK: - Data

struct BusinessProfile: Codable {
    var name = ""
    var address = ""
    var email = ""
    var phone = ""
    var kvk = ""
    var vatNumber = ""
    var iban = ""
    var bic = ""
    var colorHex = "#0F6E56"
    var layout = "Clean"       // Clean | Band
    var font = "Modern"        // Modern | Classic
    var language = "en"        // en | nl
    var paymentDays = 30
    var footer = ""
    var showTimesheet = true
    var nextNumber = 1
    var numberYear = 0
}

struct ClientInfo: Codable {
    var address = ""
    var email = ""
    var vatNumber = ""
    var rate: Double = 0
    var meetingRate: Double = 0      // 0 = same as hourly rate
    var brainstormRate: Double = 0   // 0 = same as hourly rate
    var vatMode = "21"               // 21 | 9 | 0 | reverse
}

struct InvoiceLine: Codable {
    var description: String
    var hours: Double
    var rate: Double
    var amount: Double { (hours * rate * 100).rounded() / 100 }
}

struct InvoiceRecord: Codable, Identifiable {
    var id: String { number }
    var number: String
    var client: String
    var date: Date
    var due: Date
    var periodStart: Date
    var periodEnd: Date
    var subtotal: Double
    var vat: Double
    var total: Double
    var paid: Bool
    var pdfFile: String
    var entryKeys: [String]
}

struct BillingData: Codable {
    var profile = BusinessProfile()
    var clients: [String: ClientInfo] = [:]
    var invoices: [InvoiceRecord] = []
}

struct InvoiceDraft {
    var number: String
    var client: String
    var info: ClientInfo
    var date: Date
    var due: Date
    var periodStart: Date
    var periodEnd: Date
    var lines: [InvoiceLine]
    var timesheet: [LogEntry]
    var entryKeys: [String]

    var subtotal: Double { lines.reduce(0) { $0 + $1.amount } }
    var vatRate: Double {
        switch info.vatMode {
        case "21": return 0.21
        case "9": return 0.09
        default: return 0
        }
    }
    var vat: Double { (subtotal * vatRate * 100).rounded() / 100 }
    var total: Double { subtotal + vat }
}

// MARK: - Text, numbers, colours

let invoiceStrings: [String: [String: String]] = [
    "en": [
        "invoice": "Invoice", "number": "Invoice no.", "date": "Date", "due": "Due date",
        "billTo": "Bill to", "period": "Period", "description": "Description", "hours": "Hours",
        "rate": "Rate", "amount": "Amount", "subtotal": "Subtotal", "vat": "VAT", "total": "Total",
        "reverse": "VAT reverse-charged",
        "reverseNote": "VAT reverse-charged: the customer accounts for VAT (Article 196, EU VAT Directive 2006/112/EC).",
        "payment": "Please pay %@ within %d days to %@, quoting invoice number %@.",
        "timesheet": "Timesheet", "time": "Time", "duration": "Duration", "type": "Type",
        "work": "Work", "meeting": "Meetings", "brainstorm": "Brainstorming",
        "vatNo": "VAT no.", "kvk": "CoC", "iban": "IBAN", "bic": "BIC", "totalHours": "Total hours",
    ],
    "nl": [
        "invoice": "Factuur", "number": "Factuurnummer", "date": "Factuurdatum", "due": "Vervaldatum",
        "billTo": "Factuur aan", "period": "Periode", "description": "Omschrijving", "hours": "Uren",
        "rate": "Tarief", "amount": "Bedrag", "subtotal": "Subtotaal", "vat": "BTW", "total": "Totaal",
        "reverse": "BTW verlegd",
        "reverseNote": "BTW verlegd naar de afnemer (artikel 196, BTW-richtlijn 2006/112/EG).",
        "payment": "Graag %@ binnen %d dagen overmaken naar %@ o.v.v. factuurnummer %@.",
        "timesheet": "Urenoverzicht", "time": "Tijd", "duration": "Duur", "type": "Soort",
        "work": "Werkzaamheden", "meeting": "Overleg", "brainstorm": "Brainstorm",
        "vatNo": "BTW-nr.", "kvk": "KvK", "iban": "IBAN", "bic": "BIC", "totalHours": "Totaal uren",
    ],
]

func tr(_ key: String, _ lang: String) -> String {
    invoiceStrings[lang]?[key] ?? invoiceStrings["en"]?[key] ?? key
}

func typeName(_ t: ActivityType, _ lang: String) -> String {
    switch t {
    case .work: return tr("work", lang)
    case .meeting: return tr("meeting", lang)
    case .brainstorm: return tr("brainstorm", lang)
    }
}

func money(_ v: Double, _ lang: String) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = "EUR"
    f.locale = Locale(identifier: lang == "nl" ? "nl_NL" : "en_IE")
    return f.string(from: NSNumber(value: v)) ?? String(format: "€ %.2f", v)
}

func hoursText(_ h: Double, _ lang: String) -> String {
    let f = NumberFormatter()
    f.minimumFractionDigits = 1
    f.maximumFractionDigits = 1
    f.locale = Locale(identifier: lang == "nl" ? "nl_NL" : "en_IE")
    return f.string(from: NSNumber(value: h)) ?? String(format: "%.1f", h)
}

func invoiceDate(_ d: Date, _ lang: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: lang == "nl" ? "nl_NL" : "en_GB")
    f.dateFormat = "d MMM yyyy"
    return f.string(from: d)
}

func shortDay(_ d: Date, _ lang: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: lang == "nl" ? "nl_NL" : "en_GB")
    f.dateFormat = "EEE d MMM"
    return f.string(from: d)
}

/// Hours rounded up to 6-minute units (0.1 h)
func billedHours(_ seconds: TimeInterval) -> Double {
    guard seconds > 0 else { return 0 }
    return (seconds / 360).rounded(.up) / 10
}

func nsColor(hex: String) -> NSColor {
    let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return .black }
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                   blue: CGFloat(v & 0xff) / 255, alpha: 1)
}

func hexString(_ c: NSColor) -> String {
    guard let s = c.usingColorSpace(.sRGB) else { return "#000000" }
    return String(format: "#%02X%02X%02X", Int((s.redComponent * 255).rounded()),
                  Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
}

// MARK: - PDF drawing

final class PDFPainter {
    let pageW: CGFloat = 595.28
    let pageH: CGFloat = 841.89
    let margin: CGFloat = 48
    private let data = NSMutableData()
    private var ctx: CGContext?
    private var pageOpen = false
    var footer: (() -> Void)?

    init() {
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        if let consumer = CGDataConsumer(data: data as CFMutableData) {
            ctx = CGContext(consumer: consumer, mediaBox: &box, nil)
        }
    }

    func newPage() {
        if pageOpen { endPage() }
        guard let ctx = ctx else { return }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: pageH)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        pageOpen = true
    }

    private func endPage() {
        footer?()
        NSGraphicsContext.restoreGraphicsState()
        ctx?.restoreGState()
        ctx?.endPDFPage()
        pageOpen = false
    }

    func finish() -> Data {
        if pageOpen { endPage() }
        ctx?.closePDF()
        return data as Data
    }

    func measure(_ s: String, w: CGFloat, font: NSFont) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let a = NSAttributedString(string: s, attributes: [.font: font])
        let r = a.boundingRect(with: NSSize(width: w, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(r.height)
    }

    @discardableResult
    func text(_ s: String, x: CGFloat, y: CGFloat, w: CGFloat, font: NSFont, color: NSColor,
              align: NSTextAlignment = .left) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byWordWrapping
        p.lineSpacing = 1.5
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
        let r = a.boundingRect(with: NSSize(width: w, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let h = ceil(r.height)
        a.draw(with: NSRect(x: x, y: y, width: w, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return h
    }

    func fill(_ r: CGRect, _ color: NSColor) {
        color.setFill()
        r.fill()
    }

    func hline(x: CGFloat, w: CGFloat, y: CGFloat, color: NSColor, width: CGFloat = 0.5) {
        fill(CGRect(x: x, y: y, width: w, height: width), color)
    }

    func image(_ img: NSImage, maxW: CGFloat, maxH: CGFloat, x: CGFloat, y: CGFloat) -> CGSize {
        let s = img.size
        guard s.width > 0, s.height > 0 else { return .zero }
        let k = min(maxW / s.width, maxH / s.height)
        let size = CGSize(width: s.width * k, height: s.height * k)
        img.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height), from: .zero,
                 operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return size
    }
}

enum InvoiceRenderer {
    static func render(_ d: InvoiceDraft, profile p: BusinessProfile, logo: NSImage?) -> Data {
        let lang = p.language
        func t(_ k: String) -> String { tr(k, lang) }
        let accent = nsColor(hex: p.colorHex)
        let classic = p.font == "Classic"
        func font(_ size: CGFloat, _ bold: Bool = false) -> NSFont {
            if classic, let f = NSFont(name: bold ? "Georgia-Bold" : "Georgia", size: size) { return f }
            return NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        }
        let ink = NSColor(srgbRed: 0.17, green: 0.17, blue: 0.16, alpha: 1)
        let grey = NSColor(srgbRed: 0.40, green: 0.40, blue: 0.38, alpha: 1)
        let rule = NSColor(srgbRed: 0.85, green: 0.84, blue: 0.80, alpha: 1)

        let pp = PDFPainter()
        let M = pp.margin
        let W = pp.pageW - 2 * M
        let bottom = pp.pageH - M - 40

        let footerParts = [p.name, p.email, p.phone,
                           p.kvk.isEmpty ? "" : "\(t("kvk")) \(p.kvk)",
                           p.vatNumber.isEmpty ? "" : "\(t("vatNo")) \(p.vatNumber)"].filter { !$0.isEmpty }
        pp.footer = {
            pp.hline(x: M, w: W, y: pp.pageH - M - 18, color: rule)
            pp.text(footerParts.joined(separator: "  ·  "), x: M, y: pp.pageH - M - 10, w: W,
                    font: font(7.5), color: grey, align: .center)
        }

        pp.newPage()
        var y = M
        let businessName = p.name.isEmpty ? "Your business name" : p.name
        var detailLines: [String] = []
        if !p.address.isEmpty { detailLines.append(p.address) }
        if !p.kvk.isEmpty { detailLines.append("\(t("kvk")) \(p.kvk)") }
        if !p.vatNumber.isEmpty { detailLines.append("\(t("vatNo")) \(p.vatNumber)") }
        if !p.email.isEmpty { detailLines.append(p.email) }
        let details = detailLines.joined(separator: "\n")
        let meta = "\(t("number")): \(d.number)\n\(t("date")): \(invoiceDate(d.date, lang))\n\(t("due")): \(invoiceDate(d.due, lang))"

        // Header
        if p.layout == "Band" {
            let bandH: CGFloat = 112
            pp.fill(CGRect(x: 0, y: 0, width: pp.pageW, height: bandH), accent)
            var x = M
            if let logo = logo {
                let s = pp.image(logo, maxW: 56, maxH: 56, x: M, y: (bandH - 56) / 2)
                x += s.width + 14
            }
            pp.text(businessName, x: x, y: bandH / 2 - 9, w: W * 0.5, font: font(14, true), color: .white)
            pp.text(t("invoice").uppercased(), x: M + W * 0.5, y: bandH / 2 - 16, w: W * 0.5,
                    font: font(26, true), color: .white, align: .right)
            y = bandH + 22
            let lh = pp.text(details, x: M, y: y, w: W * 0.55, font: font(8.5), color: grey)
            let rh = pp.text(meta, x: M + W * 0.5, y: y, w: W * 0.5, font: font(9.5), color: ink, align: .right)
            y += max(lh, rh) + 22
        } else {
            var ly = y
            if let logo = logo {
                let s = pp.image(logo, maxW: 120, maxH: 52, x: M, y: y)
                ly += s.height + 10
            }
            ly += pp.text(businessName, x: M, y: ly, w: W * 0.55, font: font(12, true), color: ink) + 3
            ly += pp.text(details, x: M, y: ly, w: W * 0.55, font: font(8.5), color: grey)
            var ry = y
            ry += pp.text(t("invoice"), x: M + W * 0.45, y: ry, w: W * 0.55, font: font(28, true),
                          color: accent, align: .right) + 6
            ry += pp.text(meta, x: M + W * 0.45, y: ry, w: W * 0.55, font: font(9.5), color: ink, align: .right)
            y = max(ly, ry) + 26
        }

        // Bill to + period
        var by = y
        by += pp.text(t("billTo").uppercased(), x: M, y: by, w: W * 0.5, font: font(7.5, true), color: grey) + 3
        by += pp.text(d.client, x: M, y: by, w: W * 0.5, font: font(11, true), color: ink) + 2
        var clientLines: [String] = []
        if !d.info.address.isEmpty { clientLines.append(d.info.address) }
        if !d.info.vatNumber.isEmpty { clientLines.append("\(t("vatNo")) \(d.info.vatNumber)") }
        by += pp.text(clientLines.joined(separator: "\n"), x: M, y: by, w: W * 0.5, font: font(9), color: grey)
        var py = y
        py += pp.text(t("period").uppercased(), x: M + W * 0.5, y: py, w: W * 0.5, font: font(7.5, true),
                      color: grey, align: .right) + 3
        py += pp.text("\(invoiceDate(d.periodStart, lang)) – \(invoiceDate(d.periodEnd, lang))", x: M + W * 0.5, y: py,
                      w: W * 0.5, font: font(9.5), color: ink, align: .right)
        y = max(by, py) + 24

        // Lines table
        let amountW: CGFloat = 86, rateW: CGFloat = 76, hoursW: CGFloat = 54
        let amountX = M + W - amountW
        let rateX = amountX - rateW
        let hoursX = rateX - hoursW
        let descW = hoursX - M - 12

        func tableHeader() {
            let f = font(8.5, true)
            pp.text(t("description"), x: M, y: y, w: descW, font: f, color: accent)
            pp.text(t("hours"), x: hoursX, y: y, w: hoursW, font: f, color: accent, align: .right)
            pp.text(t("rate"), x: rateX, y: y, w: rateW, font: f, color: accent, align: .right)
            pp.text(t("amount"), x: amountX, y: y, w: amountW, font: f, color: accent, align: .right)
            y += 15
            pp.hline(x: M, w: W, y: y, color: accent, width: 1.2)
            y += 7
        }
        tableHeader()
        for line in d.lines {
            let f = font(9.5)
            let h = max(pp.measure(line.description, w: descW, font: f), 12) + 9
            if y + h > bottom {
                pp.newPage()
                y = M
                tableHeader()
            }
            pp.text(line.description, x: M, y: y, w: descW, font: f, color: ink)
            pp.text(hoursText(line.hours, lang), x: hoursX, y: y, w: hoursW, font: f, color: ink, align: .right)
            pp.text(money(line.rate, lang), x: rateX, y: y, w: rateW, font: f, color: ink, align: .right)
            pp.text(money(line.amount, lang), x: amountX, y: y, w: amountW, font: f, color: ink, align: .right)
            y += h
            pp.hline(x: M, w: W, y: y - 4, color: rule)
        }

        // Totals
        if y + 140 > bottom {
            pp.newPage()
            y = M
        }
        y += 8
        let labelX = hoursX - 40
        let labelW = rateX + rateW - labelX
        let totalHours = d.lines.reduce(0) { $0 + $1.hours }
        func totalRow(_ label: String, _ value: String, bold: Bool = false) {
            let f = font(bold ? 11 : 9.5, bold)
            pp.text(label, x: labelX, y: y, w: labelW, font: f, color: bold ? ink : grey)
            pp.text(value, x: amountX, y: y, w: amountW, font: f, color: ink, align: .right)
            y += bold ? 18 : 15
        }
        totalRow(t("totalHours"), hoursText(totalHours, lang))
        totalRow(t("subtotal"), money(d.subtotal, lang))
        let vatLabel = d.info.vatMode == "reverse" ? t("reverse") : "\(t("vat")) \(d.info.vatMode)%"
        totalRow(vatLabel, money(d.vat, lang))
        pp.hline(x: labelX, w: M + W - labelX, y: y, color: accent, width: 1.2)
        y += 6
        totalRow(t("total"), money(d.total, lang), bold: true)
        y += 18

        if d.info.vatMode == "reverse" {
            y += pp.text(t("reverseNote"), x: M, y: y, w: W, font: font(8.5), color: grey) + 10
        }
        var bank = p.iban.isEmpty ? "—" : p.iban
        if !p.bic.isEmpty { bank += " (\(t("bic")) \(p.bic))" }
        if !p.name.isEmpty { bank += ", \(p.name)" }
        let payment = String(format: t("payment"), money(d.total, lang), p.paymentDays, bank, d.number)
        y += pp.text(payment, x: M, y: y, w: W, font: font(9.5), color: ink) + 8
        if !p.footer.isEmpty {
            pp.text(p.footer, x: M, y: y, w: W, font: font(9), color: grey)
        }

        // Timesheet
        if !d.timesheet.isEmpty {
            pp.newPage()
            y = M
            y += pp.text(t("timesheet"), x: M, y: y, w: W, font: font(18, true), color: accent) + 4
            y += pp.text("\(d.client)  ·  \(invoiceDate(d.periodStart, lang)) – \(invoiceDate(d.periodEnd, lang))  ·  \(t("number")) \(d.number)",
                         x: M, y: y, w: W, font: font(9), color: grey) + 16
            let cDate: CGFloat = 78, cTime: CGFloat = 78, cDur: CGFloat = 52, cType: CGFloat = 86
            let xTime = M + cDate, xDur = xTime + cTime, xType = xDur + cDur + 10, xDesc = xType + cType
            let wDesc = M + W - xDesc
            func sheetHeader() {
                let f = font(8, true)
                pp.text(t("date"), x: M, y: y, w: cDate, font: f, color: accent)
                pp.text(t("time"), x: xTime, y: y, w: cTime, font: f, color: accent)
                pp.text(t("duration"), x: xDur, y: y, w: cDur, font: f, color: accent, align: .right)
                pp.text(t("type"), x: xType, y: y, w: cType, font: f, color: accent)
                pp.text(t("description"), x: xDesc, y: y, w: wDesc, font: f, color: accent)
                y += 13
                pp.hline(x: M, w: W, y: y, color: accent, width: 1)
                y += 5
            }
            sheetHeader()
            var total: TimeInterval = 0
            for e in d.timesheet {
                let f = font(8.5)
                let desc = e.detail
                let h = max(pp.measure(desc, w: wDesc, font: f), 11) + 6
                if y + h > bottom {
                    pp.newPage()
                    y = M
                    sheetHeader()
                }
                pp.text(shortDay(e.start, lang), x: M, y: y, w: cDate, font: f, color: ink)
                pp.text("\(hhmm(e.start))–\(hhmm(e.end))", x: xTime, y: y, w: cTime, font: f, color: ink)
                pp.text(fmtClock(e.seconds), x: xDur, y: y, w: cDur, font: f, color: ink, align: .right)
                pp.text(typeName(e.type, lang), x: xType, y: y, w: cType, font: f, color: ink)
                pp.text(desc, x: xDesc, y: y, w: wDesc, font: f, color: grey)
                y += h
                total += e.seconds
            }
            pp.hline(x: M, w: W, y: y, color: rule)
            y += 6
            pp.text("\(t("total")): \(fmtClock(total))", x: M, y: y, w: W, font: font(9, true), color: ink)
        }

        return pp.finish()
    }
}

// MARK: - Store

final class BillingStore: ObservableObject {
    weak var app: AppDelegate?
    let folder: URL
    let file: URL
    let invoiceFolder: URL
    var logoURL: URL { folder.appendingPathComponent("logo.png") }

    @Published var data = BillingData() {
        didSet { save() }
    }
    @Published var logoVersion = 0

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BillableTimer", isDirectory: true)
        file = folder.appendingPathComponent("billing.json")
        invoiceFolder = folder.appendingPathComponent("Invoices", isDirectory: true)
        try? FileManager.default.createDirectory(at: invoiceFolder, withIntermediateDirectories: true)
        if let raw = try? Data(contentsOf: file) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let d = try? dec.decode(BillingData.self, from: raw) {
                data = d
            } else {
                // Keep an unreadable file instead of overwriting it
                try? FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("billing-backup-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
    }

    func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let raw = try? enc.encode(data) { try? raw.write(to: file, options: .atomic) }
    }

    var logo: NSImage? {
        FileManager.default.fileExists(atPath: logoURL.path) ? NSImage(contentsOf: logoURL) : nil
    }

    var invoicedKeys: Set<String> { Set(data.invoices.flatMap { $0.entryKeys }) }

    var clientNames: [String] {
        UserDefaults.standard.stringArray(forKey: "clients") ?? ["Unassigned"]
    }

    func info(_ client: String) -> ClientInfo { data.clients[client] ?? ClientInfo() }

    func rate(_ type: ActivityType, _ info: ClientInfo) -> Double {
        switch type {
        case .work: return info.rate
        case .meeting: return info.meetingRate > 0 ? info.meetingRate : info.rate
        case .brainstorm: return info.brainstormRate > 0 ? info.brainstormRate : info.rate
        }
    }

    func peekNumber(for date: Date) -> String {
        let year = Calendar.current.component(.year, from: date)
        let n = data.profile.numberYear == year ? data.profile.nextNumber : 1
        return String(format: "%d-%03d", year, n)
    }

    func makeDraft(client: String, start: Date, end: Date, byDay: Bool, timesheet: Bool, date: Date) -> InvoiceDraft {
        let lang = data.profile.language
        let info = self.info(client)
        let cal = Calendar.current
        let s = cal.startOfDay(for: start)
        let e = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: end)) ?? end
        let done = invoicedKeys
        let entries = (app?.log.allEntries() ?? [])
            .filter { $0.client == client && $0.start >= s && $0.start < e && !done.contains($0.key) }
            .sorted { $0.start < $1.start }

        var lines: [InvoiceLine] = []
        if byDay {
            var groups: [(Date, ActivityType)] = []
            var secs: [String: TimeInterval] = [:]
            var notes: [String: [String]] = [:]
            for entry in entries {
                let day = cal.startOfDay(for: entry.start)
                let k = "\(day.timeIntervalSince1970)-\(entry.type.rawValue)"
                if secs[k] == nil { groups.append((day, entry.type)) }
                secs[k, default: 0] += entry.seconds
                let detail = entry.detail
                if !detail.isEmpty && detail != entry.type.rawValue && !(notes[k]?.contains(detail) ?? false) {
                    notes[k, default: []].append(detail)
                }
            }
            for (day, type) in groups {
                let k = "\(day.timeIntervalSince1970)-\(type.rawValue)"
                var desc = "\(shortDay(day, lang)) · \(typeName(type, lang))"
                let n = (notes[k] ?? []).prefix(3)
                if !n.isEmpty { desc += " – " + n.joined(separator: ", ") }
                lines.append(InvoiceLine(description: desc, hours: billedHours(secs[k] ?? 0), rate: rate(type, info)))
            }
        } else {
            let period = "\(invoiceDate(s, lang)) – \(invoiceDate(end, lang))"
            for type in ActivityType.allCases {
                let total = entries.filter { $0.type == type }.reduce(0) { $0 + $1.seconds }
                if total > 0 {
                    lines.append(InvoiceLine(description: "\(typeName(type, lang)) · \(period)",
                                             hours: billedHours(total), rate: rate(type, info)))
                }
            }
        }

        return InvoiceDraft(number: peekNumber(for: date), client: client, info: info, date: date,
                            due: cal.date(byAdding: .day, value: data.profile.paymentDays, to: date) ?? date,
                            periodStart: s, periodEnd: end, lines: lines,
                            timesheet: timesheet ? entries : [], entryKeys: entries.map { $0.key })
    }

    func sampleDraft() -> InvoiceDraft {
        let cal = Calendar.current
        let now = Date()
        let start = cal.date(byAdding: .day, value: -29, to: now) ?? now
        var info = ClientInfo()
        info.address = "Herengracht 200\n1016 BS Amsterdam"
        info.rate = 95
        let lang = data.profile.language
        let lines = [
            InvoiceLine(description: "\(typeName(.work, lang)) · design and build", hours: 31.4, rate: 95),
            InvoiceLine(description: "\(typeName(.meeting, lang)) · kickoff and weekly check-ins", hours: 6.5, rate: 95),
            InvoiceLine(description: "\(typeName(.brainstorm, lang)) · campaign ideas", hours: 3.2, rate: 85),
        ]
        return InvoiceDraft(number: peekNumber(for: now), client: "Sample Client BV", info: info, date: now,
                            due: cal.date(byAdding: .day, value: data.profile.paymentDays, to: now) ?? now,
                            periodStart: start, periodEnd: now, lines: lines, timesheet: [], entryKeys: [])
    }

    func render(_ d: InvoiceDraft) -> Data {
        InvoiceRenderer.render(d, profile: data.profile, logo: logo)
    }

    /// Saves the invoice, uses up its number, marks the hours as invoiced and lets you save a copy.
    func export(_ d: InvoiceDraft, markInvoiced: Bool) {
        let pdf = render(d)
        let stored = invoiceFolder.appendingPathComponent("\(d.number) \(d.client).pdf")
        try? pdf.write(to: stored, options: .atomic)

        let year = Calendar.current.component(.year, from: d.date)
        var newData = data
        let n = newData.profile.numberYear == year ? newData.profile.nextNumber : 1
        newData.profile.numberYear = year
        newData.profile.nextNumber = n + 1
        newData.invoices.append(InvoiceRecord(number: d.number, client: d.client, date: d.date, due: d.due,
                                              periodStart: d.periodStart, periodEnd: d.periodEnd,
                                              subtotal: d.subtotal, vat: d.vat, total: d.total, paid: false,
                                              pdfFile: stored.lastPathComponent,
                                              entryKeys: markInvoiced ? d.entryKeys : []))
        data = newData
        app?.reloadEntries()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.pdf]
        panel.nameFieldStringValue = "\(tr("invoice", data.profile.language)) \(d.number) \(d.client).pdf"
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.copyItem(at: stored, to: url)
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(stored)
        }
    }

    func pdfURL(_ r: InvoiceRecord) -> URL { invoiceFolder.appendingPathComponent(r.pdfFile) }

    func setPaid(_ r: InvoiceRecord, _ paid: Bool) {
        var newData = data
        if let i = newData.invoices.firstIndex(where: { $0.number == r.number }) {
            newData.invoices[i].paid = paid
            data = newData
        }
    }

    func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.png, UTType.jpeg, UTType.tiff, UTType.heic]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url),
              let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: logoURL, options: .atomic)
        logoVersion += 1
    }

    func removeLogo() {
        try? FileManager.default.removeItem(at: logoURL)
        logoVersion += 1
    }
}

// MARK: - Views

struct PDFPreview: NSViewRepresentable {
    let data: Data

    final class Coordinator { var last: Data? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = NSColor.windowBackgroundColor
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        guard context.coordinator.last != data else { return }
        context.coordinator.last = data
        v.document = PDFDocument(data: data)
        v.autoScales = true
    }
}

struct InvoicesView: View {
    @ObservedObject var store: BillingStore

    var body: some View {
        TabView {
            NewInvoiceView(store: store).tabItem { Text("New invoice") }
            InvoiceListView(store: store).tabItem { Text("Invoices") }
            ClientsView(store: store).tabItem { Text("Clients & rates") }
            TemplateView(store: store).tabItem { Text("Business & template") }
        }
        .padding(14)
        .frame(minWidth: 1040, minHeight: 720)
    }
}

struct Field<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            content
        }
    }
}

struct NewInvoiceView: View {
    @ObservedObject var store: BillingStore
    @State private var client = ""
    @State private var period = "last"
    @State private var start = Date()
    @State private var end = Date()
    @State private var byDay = false
    @State private var timesheet = true
    @State private var markInvoiced = true
    @State private var date = Date()

    func range() -> (Date, Date) {
        let cal = Calendar.current
        let now = Date()
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
        switch period {
        case "this":
            return (thisMonth, now)
        case "last":
            let s = cal.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
            let e = cal.date(byAdding: .day, value: -1, to: thisMonth) ?? thisMonth
            return (s, e)
        default:
            return (start, end)
        }
    }

    var body: some View {
        let names = store.clientNames
        let chosen = client.isEmpty ? (names.first(where: { $0 != "Unassigned" }) ?? names.first ?? "") : client
        let r = range()
        let draft = store.makeDraft(client: chosen, start: r.0, end: r.1, byDay: byDay, timesheet: timesheet, date: date)
        let info = store.info(chosen)
        let _ = store.logoVersion

        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Field("Client") {
                        Picker("", selection: Binding(get: { chosen }, set: { client = $0 })) {
                            ForEach(names, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    Field("Period") {
                        Picker("", selection: $period) {
                            Text("Last month").tag("last")
                            Text("This month").tag("this")
                            Text("Custom").tag("custom")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        if period == "custom" {
                            DatePicker("From", selection: $start, displayedComponents: [.date])
                            DatePicker("To", selection: $end, displayedComponents: [.date])
                        }
                    }
                    Field("Invoice date") {
                        DatePicker("", selection: $date, displayedComponents: [.date]).labelsHidden()
                    }
                    Field("Lines") {
                        Picker("", selection: $byDay) {
                            Text("One per type").tag(false)
                            Text("One per day").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Toggle("Attach timesheet", isOn: $timesheet)
                    Toggle("Mark these hours as invoiced", isOn: $markInvoiced)
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(draft.lines.count) lines · \(hoursText(draft.lines.reduce(0) { $0 + $1.hours }, "en")) h")
                            .foregroundColor(.secondary)
                        Text("Total \(money(draft.total, store.data.profile.language))").font(.title3).fontWeight(.medium)
                    }
                    if store.data.profile.name.isEmpty || store.data.profile.iban.isEmpty {
                        Label("Add your business name and IBAN under Business & template.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if info.rate <= 0 {
                        Label("Set an hourly rate for \(chosen) under Clients & rates.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if draft.lines.isEmpty {
                        Label("No unbilled hours for \(chosen) in this period.", systemImage: "info.circle")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Button(action: { store.export(draft, markInvoiced: markInvoiced) }) {
                        Label("Create invoice \(draft.number)", systemImage: "doc.richtext")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.lines.isEmpty)
                    Text("Creates the PDF, uses up this invoice number and saves it under Invoices.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(.trailing, 6)
            }
            .frame(width: 290)
            PDFPreview(data: store.render(draft))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(.top, 8)
        .onAppear { timesheet = store.data.profile.showTimesheet }
    }
}

struct InvoiceListView: View {
    @ObservedObject var store: BillingStore

    var body: some View {
        let invoices = store.data.invoices.sorted { $0.number > $1.number }
        let open = invoices.filter { !$0.paid }.reduce(0) { $0 + $1.total }
        let lang = store.data.profile.language
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Outstanding: \(money(open, lang))").font(.title3).fontWeight(.medium)
                Spacer()
                Button("Show folder") { NSWorkspace.shared.open(store.invoiceFolder) }
            }
            if invoices.isEmpty {
                Text("No invoices yet. Create one under New invoice.").foregroundColor(.secondary)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(invoices) { r in
                        let overdue = !r.paid && r.due < Date()
                        HStack(spacing: 14) {
                            Text(r.number).font(.system(.body, design: .monospaced)).frame(width: 90, alignment: .leading)
                            Text(invoiceDate(r.date, lang)).frame(width: 100, alignment: .leading)
                            Text(r.client).frame(width: 200, alignment: .leading).lineLimit(1)
                            Text(money(r.total, lang)).monospacedDigit().frame(width: 110, alignment: .trailing)
                            Text(r.paid ? "Paid" : (overdue ? "Overdue" : "Open"))
                                .font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill((r.paid ? Color.green : (overdue ? Color.red : Color.orange)).opacity(0.15)))
                                .foregroundColor(r.paid ? .green : (overdue ? .red : .orange))
                                .frame(width: 80)
                            Spacer()
                            Button("Open") { NSWorkspace.shared.open(store.pdfURL(r)) }
                            Button(r.paid ? "Mark unpaid" : "Mark paid") { store.setPaid(r, !r.paid) }
                        }
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
            }
        }
        .padding(.top, 8)
    }
}

struct ClientsView: View {
    @ObservedObject var store: BillingStore
    @State private var selected = ""

    func binding<T>(_ client: String, _ path: WritableKeyPath<ClientInfo, T>) -> Binding<T> {
        Binding(get: { store.info(client)[keyPath: path] },
                set: { v in
                    var d = store.data
                    var i = d.clients[client] ?? ClientInfo()
                    i[keyPath: path] = v
                    d.clients[client] = i
                    store.data = d
                })
    }

    var body: some View {
        let names = store.clientNames
        let current = selected.isEmpty ? (names.first(where: { $0 != "Unassigned" }) ?? names.first ?? "") : selected
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(names, id: \.self) { n in
                            Button(action: { selected = n }) {
                                HStack {
                                    Text(n).lineLimit(1)
                                    Spacer()
                                    let r = store.info(n).rate
                                    if r > 0 { Text(money(r, "nl") + "/h").font(.caption).foregroundColor(.secondary) }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 6).fill(n == current ? Color.accentColor.opacity(0.15) : Color.clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("New client…") { store.app?.addClient(); store.objectWillChange.send() }
            }
            .frame(width: 240)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(current).font(.title2).fontWeight(.medium)
                    Field("Address") {
                        TextEditor(text: binding(current, \.address))
                            .font(.body).frame(height: 64)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
                    }
                    HStack(spacing: 12) {
                        Field("Email") { TextField("billing@client.nl", text: binding(current, \.email)) }
                        Field("Client VAT number") { TextField("NL001234567B01", text: binding(current, \.vatNumber)) }
                    }
                    Divider()
                    Text("Hourly rates (excl. VAT)").fontWeight(.medium)
                    HStack(spacing: 12) {
                        Field("Work") { TextField("95", value: binding(current, \.rate), format: .number) }
                        Field("Meetings (0 = same)") { TextField("0", value: binding(current, \.meetingRate), format: .number) }
                        Field("Brainstorm (0 = same)") { TextField("0", value: binding(current, \.brainstormRate), format: .number) }
                    }
                    Field("VAT") {
                        Picker("", selection: binding(current, \.vatMode)) {
                            Text("21%").tag("21")
                            Text("9%").tag("9")
                            Text("0%").tag("0")
                            Text("Reverse charge (EU business)").tag("reverse")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Text("Reverse charge is for business customers in another EU country. Add their VAT number above; the invoice then says “BTW verlegd”. Check your VAT setup with your accountant.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(.trailing, 8)
            }
        }
        .padding(.top, 8)
    }
}

struct TemplateView: View {
    @ObservedObject var store: BillingStore
    let swatches = ["#0F6E56", "#534AB7", "#185FA5", "#993C1D", "#2C2C2A"]

    func b<T>(_ path: WritableKeyPath<BusinessProfile, T>) -> Binding<T> {
        Binding(get: { store.data.profile[keyPath: path] },
                set: { v in
                    var d = store.data
                    d.profile[keyPath: path] = v
                    store.data = d
                })
    }

    var body: some View {
        let _ = store.logoVersion
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Your business").fontWeight(.medium)
                    Field("Business name") { TextField("Travolta Ogbee Studio", text: b(\.name)) }
                    Field("Address") {
                        TextEditor(text: b(\.address))
                            .font(.body).frame(height: 56)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
                    }
                    HStack(spacing: 10) {
                        Field("KvK number") { TextField("12345678", text: b(\.kvk)) }
                        Field("VAT (BTW) number") { TextField("NL001234567B01", text: b(\.vatNumber)) }
                    }
                    HStack(spacing: 10) {
                        Field("IBAN") { TextField("NL00 BANK 0123 4567 89", text: b(\.iban)) }
                        Field("BIC") { TextField("BANKNL2A", text: b(\.bic)) }
                    }
                    HStack(spacing: 10) {
                        Field("Email") { TextField("you@studio.nl", text: b(\.email)) }
                        Field("Phone") { TextField("+31 6 1234 5678", text: b(\.phone)) }
                    }
                    Divider()
                    Text("Template").fontWeight(.medium)
                    Field("Logo") {
                        HStack {
                            Button(store.logo == nil ? "Choose logo…" : "Change logo…") { store.chooseLogo() }
                            if store.logo != nil { Button("Remove") { store.removeLogo() } }
                        }
                    }
                    Field("Colour") {
                        HStack(spacing: 8) {
                            ForEach(swatches, id: \.self) { hex in
                                Button(action: { b(\.colorHex).wrappedValue = hex }) {
                                    Circle().fill(Color(nsColor: nsColor(hex: hex)))
                                        .frame(width: 22, height: 22)
                                        .overlay(Circle().stroke(Color.primary, lineWidth: store.data.profile.colorHex == hex ? 2 : 0))
                                }
                                .buttonStyle(.plain)
                            }
                            ColorPicker("", selection: Binding(get: { Color(nsColor: nsColor(hex: store.data.profile.colorHex)) },
                                                               set: { b(\.colorHex).wrappedValue = hexString(NSColor($0)) }))
                                .labelsHidden()
                        }
                    }
                    Field("Layout") {
                        Picker("", selection: b(\.layout)) {
                            Text("Clean").tag("Clean")
                            Text("Colour band").tag("Band")
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    }
                    Field("Font") {
                        Picker("", selection: b(\.font)) {
                            Text("Modern").tag("Modern")
                            Text("Classic").tag("Classic")
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    }
                    Field("Language") {
                        Picker("", selection: b(\.language)) {
                            Text("English").tag("en")
                            Text("Nederlands").tag("nl")
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    }
                    Stepper("Payment term: \(store.data.profile.paymentDays) days", value: b(\.paymentDays), in: 7...90, step: 7)
                    Toggle("Attach timesheet by default", isOn: b(\.showTimesheet))
                    Field("Extra text at the bottom (optional)") {
                        TextEditor(text: b(\.footer))
                            .font(.body).frame(height: 48)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
                    }
                    Stepper("Next invoice number: \(store.peekNumber(for: Date()))",
                            onIncrement: { bump(1) }, onDecrement: { bump(-1) })
                }
                .padding(.trailing, 8)
            }
            .frame(width: 340)
            VStack(alignment: .leading, spacing: 6) {
                Text("Preview with sample data").font(.caption).foregroundColor(.secondary)
                PDFPreview(data: store.render(store.sampleDraft()))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.top, 8)
    }

    func bump(_ by: Int) {
        var d = store.data
        let year = Calendar.current.component(.year, from: Date())
        if d.profile.numberYear != year {
            d.profile.numberYear = year
            d.profile.nextNumber = 1
        }
        d.profile.nextNumber = max(1, d.profile.nextNumber + by)
        store.data = d
    }
}
