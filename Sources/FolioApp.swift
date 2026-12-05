// Folio — a read-only macOS dashboard for an archive of finished Claude deliverables.
// Reads deliverables.json from the archive folder (or from its "00 Register" subfolder).
// It never changes your files; it only stores its own settings and "Mark done" ticks.
import SwiftUI
import Charts
import AppKit
import Combine

// MARK: - Model

struct LinkItem: Codable, Hashable {
    let title: String
    let url: String
}

struct Work: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let fullTitle: String
    let category: String
    let type: String
    let status: String
    let finalDate: String
    let zip: String
    let sizeMB: Double
    let files: Int
    let links: [LinkItem]
    let chats: [LinkItem]
    let notes: String
    let missing: [String]

    var date: Date { Fmt.parse(finalDate) }
    var isOngoing: Bool { status == "Ongoing" }
}

struct AddItem: Codable, Identifiable, Hashable {
    let id: String
    let category: String
    let item: String
    let type: String
    let date: String
    let chatTitle: String
    let chatUrl: String
    let needsFolder: Bool
}

struct Archive: Codable {
    let schema: Int
    let generated: String
    let products: [Work]
    let toAdd: [AddItem]
    /// Optional: category name -> hex colour ("#0071E3"). Categories without one get a colour from the palette.
    let categoryColors: [String: String]?
    /// Optional: ISO currency code used until you pick one in Settings ("INR", "USD", …).
    let currency: String?
}

struct MonthPoint: Identifiable {
    let id: String
    let month: Date
    let category: String
    let count: Int
}

struct CatCount: Identifiable {
    let id: String
    let count: Int
}

// MARK: - Formatting and colours

enum Fmt {
    static let isoParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func parse(_ s: String) -> Date { isoParser.date(from: s) ?? Date.distantPast }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated)) }
    static func dayYear(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated).year()) }
    static func size(_ mb: Double) -> String {
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.0f KB", max(mb * 1000, 1))
    }
    static func pct(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }
    static func money(_ v: Double, _ code: String) -> String {
        v.formatted(.currency(code: code).precision(.fractionLength(0)))
    }
    static func moneySymbol(_ code: String) -> String {
        switch code {
        case "INR": return "indianrupeesign.circle.fill"
        case "USD", "AUD", "CAD", "SGD", "NZD", "HKD": return "dollarsign.circle.fill"
        case "EUR": return "eurosign.circle.fill"
        case "GBP": return "sterlingsign.circle.fill"
        case "JPY", "CNY": return "yensign.circle.fill"
        default: return "banknote.fill"
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension NSColor {
    /// A colour with separate light and dark appearances.
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]) != nil ? dark : light
        }
    }
}

enum Surface {
    /// Page behind the cards (like Health's grouped background).
    static let page = Color(nsColor: .adaptive(light: NSColor(srgbRed: 0.949, green: 0.949, blue: 0.969, alpha: 1),
                                               dark: NSColor(srgbRed: 0.110, green: 0.110, blue: 0.118, alpha: 1)))
    /// Cards and tiles.
    static let card = Color(nsColor: .adaptive(light: .white,
                                               dark: NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1)))
}

extension Color {
    /// "#0071E3" or "0071E3"
    init?(hexString: String) {
        let t = hexString.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// Category colours. Biggest category first; colours come from deliverables.json when given,
/// otherwise from a fixed palette in that order.
enum Palette {
    static let base: [Color] = [
        Color(hex: 0x0071E3), Color(hex: 0xE8833A), Color(hex: 0x5E3DB3), Color(hex: 0x1F9E7A),
        Color(hex: 0xC69C2E), Color(hex: 0xD6455D), Color(hex: 0x2BA3B8), Color(hex: 0x8E8E93),
        Color(hex: 0x48484A)
    ]
    static var order: [String] = []
    static var colors: [String: Color] = [:]

    static func assign(categories counts: [String: Int], custom: [String: String]) {
        order = counts.keys.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
        var map: [String: Color] = [:]
        for (i, c) in order.enumerated() {
            map[c] = custom[c].flatMap { Color(hexString: $0) } ?? base[i % base.count]
        }
        colors = map
    }
    static func color(_ c: String) -> Color { colors[c] ?? Color.gray }
    static func rank(_ c: String) -> Int { order.firstIndex(of: c) ?? 99 }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published private(set) var works: [Work] = []
    @Published private(set) var toAdd: [AddItem] = []
    @Published private(set) var liveSizes: [String: Double] = [:]
    @Published private(set) var driveOnline = false
    @Published private(set) var usingCache = false
    @Published private(set) var loadError: String?
    @Published private(set) var generated = ""
    @Published var doneIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(doneIDs), forKey: "doneIDs") }
    }
    @Published var monthlyCost: Double {
        didSet { UserDefaults.standard.set(monthlyCost, forKey: "monthlyCost") }
    }
    @Published var currency: String {
        didSet { UserDefaults.standard.set(currency, forKey: "currency") }
    }
    /// Benchmark: works a month you aim for. 0 = use your best month so far.
    @Published var target: Double {
        didSet { UserDefaults.standard.set(target, forKey: "target") }
    }
    @Published var rootPath: String {
        didSet {
            UserDefaults.standard.set(rootPath, forKey: "rootPath")
            load()
        }
    }

    /// First launch: look for "Claude Deliverables" in the home folder, then on every mounted drive.
    static func findArchive() -> String {
        let fm = FileManager.default
        var candidates = [NSHomeDirectory() + "/Claude Deliverables", NSHomeDirectory() + "/Documents/Claude Deliverables"]
        if let vols = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            candidates += vols.map { "/Volumes/\($0)/Claude Deliverables" }
        }
        for c in candidates {
            if fm.fileExists(atPath: c + "/deliverables.json") || fm.fileExists(atPath: c + "/00 Register/deliverables.json") {
                return c
            }
        }
        return ""
    }

    init() {
        let d = UserDefaults.standard
        doneIDs = Set(d.stringArray(forKey: "doneIDs") ?? [])
        monthlyCost = d.double(forKey: "monthlyCost")
        target = d.double(forKey: "target")
        currency = d.string(forKey: "currency") ?? (Locale.current.currency?.identifier ?? "USD")
        rootPath = d.string(forKey: "rootPath") ?? Store.findArchive()
        load()
    }

    var rootURL: URL { URL(fileURLWithPath: rootPath, isDirectory: true) }
    /// deliverables.json in the archive folder, or in its "00 Register" subfolder.
    var dataURL: URL {
        let direct = rootURL.appendingPathComponent("deliverables.json")
        let register = rootURL.appendingPathComponent("00 Register/deliverables.json")
        return FileManager.default.fileExists(atPath: register.path) ? register : direct
    }
    var inboxURL: URL { dataURL.deletingLastPathComponent().appendingPathComponent("Inbox", isDirectory: true) }
    /// Name of the drive the archive is on ("Macintosh HD", an external drive, …).
    var volumeName: String {
        (try? rootURL.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? rootURL.lastPathComponent
    }

    private var cacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Folio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("deliverables.json")
    }

    func zipURL(_ w: Work) -> URL { rootURL.appendingPathComponent(w.zip) }

    func load() {
        let fm = FileManager.default
        if rootPath.isEmpty {
            driveOnline = false
            usingCache = false
            loadError = "Choose the folder that holds your deliverables.json."
            works = []
            toAdd = []
            return
        }
        driveOnline = fm.fileExists(atPath: dataURL.path)
        do {
            let data: Data
            if driveOnline {
                data = try Data(contentsOf: dataURL)
                usingCache = false
            } else {
                data = try Data(contentsOf: cacheURL)
                usingCache = true
            }
            let archive = try JSONDecoder().decode(Archive.self, from: data)
            if driveOnline { try? data.write(to: cacheURL, options: .atomic) }
            var counts: [String: Int] = [:]
            for p in archive.products { counts[p.category, default: 0] += 1 }
            Palette.assign(categories: counts, custom: archive.categoryColors ?? [:])
            if UserDefaults.standard.string(forKey: "currency") == nil, let c = archive.currency, c.count == 3 {
                currency = c
            }
            works = archive.products.sorted { $0.finalDate > $1.finalDate }
            toAdd = archive.toAdd
            generated = archive.generated
            loadError = nil
        } catch {
            if driveOnline {
                loadError = "Couldn't read deliverables.json: \(error.localizedDescription)"
            } else {
                loadError = "The archive folder can't be reached and there is no saved copy yet. Connect the drive or choose the folder again."
            }
        }
        var sizes: [String: Double] = [:]
        if driveOnline {
            for w in works {
                if let attrs = try? fm.attributesOfItem(atPath: zipURL(w).path),
                   let n = attrs[.size] as? NSNumber {
                    sizes[w.id] = n.doubleValue / 1_000_000
                }
            }
        }
        liveSizes = sizes
    }

    // Sizes
    func size(of w: Work) -> Double { liveSizes[w.id] ?? w.sizeMB }
    func zipExists(_ w: Work) -> Bool { !driveOnline || liveSizes[w.id] != nil }
    var totalMB: Double { works.reduce(0) { $0 + size(of: $1) } }

    // Status
    var completedWorks: [Work] { works.filter { !$0.isOngoing } }
    var completed: Int { completedWorks.count }
    var ongoing: Int { works.filter { $0.isOngoing }.count }

    /// Completed works whose final date falls in (today - fromDays, today - toDays].
    func finished(fromDays: Int, toDays: Int) -> [Work] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let start = cal.date(byAdding: .day, value: -fromDays, to: today),
              let end = cal.date(byAdding: .day, value: -toDays + 1, to: today) else { return [] }
        return completedWorks.filter { $0.date > start && $0.date < end }
    }

    // Charts
    var categoriesInUse: [String] {
        Array(Set(works.map { $0.category })).sorted { (Palette.rank($0), $0) < (Palette.rank($1), $1) }
    }

    func monthStart(_ d: Date) -> Date {
        let cal = Calendar.current
        return cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d
    }

    /// First month shown in the chart: the earliest finished month, at most 11 months before this one.
    var chartStart: Date {
        let cal = Calendar.current
        let thisMonth = monthStart(Date())
        let floor = cal.date(byAdding: .month, value: -11, to: thisMonth) ?? thisMonth
        let first = completedWorks.map { $0.date }.filter { $0 != Date.distantPast }.min().map { monthStart($0) } ?? thisMonth
        return max(first, floor)
    }

    var chartEnd: Date {
        Calendar.current.date(byAdding: .month, value: 1, to: monthStart(Date())) ?? Date()
    }

    var monthly: [MonthPoint] {
        var counts: [Date: [String: Int]] = [:]
        let start = chartStart
        for w in completedWorks where w.date >= start {
            counts[monthStart(w.date), default: [:]][w.category, default: 0] += 1
        }
        var pts: [MonthPoint] = []
        for (m, cats) in counts {
            for (c, n) in cats {
                pts.append(MonthPoint(id: "\(m.timeIntervalSince1970)-\(c)", month: m, category: c, count: n))
            }
        }
        return pts.sorted { ($0.month, Palette.rank($0.category)) < ($1.month, Palette.rank($1.category)) }
    }

    /// Completed works per month, averaged over every month from the chart's first month to this one.
    var averagePerMonth: Double {
        let cal = Calendar.current
        let months = (cal.dateComponents([.month], from: chartStart, to: monthStart(Date())).month ?? 0) + 1
        let n = completedWorks.filter { $0.date >= chartStart }.count
        return months <= 0 ? 0 : Double(n) / Double(months)
    }

    var categoryCounts: [CatCount] {
        categoriesInUse.map { c in CatCount(id: c, count: works.filter { $0.category == c }.count) }
            .filter { $0.count > 0 }
    }

    // Needs attention
    var openToAdd: [AddItem] { toAdd.filter { !doneIDs.contains($0.id) } }
    var doneToAdd: [AddItem] { toAdd.filter { doneIDs.contains($0.id) } }
    var worksWithGaps: [Work] { works.filter { !$0.missing.isEmpty } }
    var attentionCount: Int { openToAdd.count + worksWithGaps.count }

    /// Works for a list: optional category, then a status/date filter.
    func list(_ f: WorkFilter, category: String?) -> [Work] {
        var list = works
        if let c = category { list = list.filter { $0.category == c } }
        switch f {
        case .all:
            break
        case .completed:
            list = list.filter { !$0.isOngoing }
        case .ongoing:
            list = list.filter { $0.isOngoing }
        case .last30:
            let ids = Set(finished(fromDays: 30, toDays: 0).map { $0.id })
            list = list.filter { ids.contains($0.id) }
        }
        return list
    }

    func count(in category: String) -> Int { works.filter { $0.category == category }.count }

    // Actions
    func toggleDone(_ id: String) {
        if doneIDs.contains(id) { doneIDs.remove(id) } else { doneIDs.insert(id) }
    }
    func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
    func reveal(_ w: Work) {
        NSWorkspace.shared.activateFileViewerSelecting([zipURL(w)])
    }
    func openInbox() {
        try? FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(inboxURL)
    }
    func showDataFile() {
        NSWorkspace.shared.activateFileViewerSelecting([dataURL])
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds deliverables.json"
        if !rootPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: rootPath) }
        if panel.runModal() == .OK, let url = panel.url {
            rootPath = url.path
        }
    }
}

// MARK: - Dashboard scope

struct MonthStat: Identifiable {
    let id: Date        // first day of the month
    let done: Int
    let share: Double   // done ÷ benchmark
}

/// Every number on the Overview for one combination of filters (category and/or month).
struct Scope {
    let category: String?
    let month: Date?
    let done: Int
    let ongoing: Int
    let periodTitle: String
    let prevTitle: String
    let periodDone: [Work]
    let prevDone: Int
    let costPerWork: Double?
    let spend: Double?
    let benchmark: Int
    let productivity: Double
    let prevProductivity: Double
    let monthly: [MonthPoint]
    let months: [MonthStat]
    let categoryCounts: [CatCount]
    let recent: [Work]
}

extension Store {
    /// Productivity = works finished in the period ÷ benchmark.
    /// Benchmark = your monthly target (Settings) or, if none, your best month so far
    /// (for a category: that category's best month).
    func scope(category: String?, month: Date?) -> Scope {
        let cal = Calendar.current
        let inCat = category == nil ? works : works.filter { $0.category == category }
        let doneCat = inCat.filter { !$0.isOngoing }

        func inMonth(_ list: [Work], _ m: Date) -> [Work] {
            list.filter { !$0.isOngoing && cal.isDate($0.date, equalTo: m, toGranularity: .month) }
        }

        // The period: a chosen month, or the last 30 days.
        let period: [Work]
        let prev: Int
        let allPeriod: Int
        let title: String
        let prevTitle: String
        if let m = month {
            let pm = cal.date(byAdding: .month, value: -1, to: m) ?? m
            period = inMonth(doneCat, m)
            prev = inMonth(doneCat, pm).count
            allPeriod = inMonth(completedWorks, m).count
            title = m.formatted(.dateTime.month(.wide))
            prevTitle = pm.formatted(.dateTime.month(.wide))
        } else {
            let ids = Set(doneCat.map { $0.id })
            period = finished(fromDays: 30, toDays: 0).filter { ids.contains($0.id) }
            prev = finished(fromDays: 60, toDays: 30).filter { ids.contains($0.id) }.count
            allPeriod = finished(fromDays: 30, toDays: 0).count
            title = "Last 30 days"
            prevTitle = "prior 30 days"
        }

        // Months shown in the chart, oldest first.
        var monthList: [Date] = []
        var cursor = chartStart
        let thisMonth = monthStart(Date())
        while cursor <= thisMonth {
            monthList.append(cursor)
            guard let next = cal.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
        }
        let counts = monthList.map { inMonth(doneCat, $0).count }
        let best = max(counts.max() ?? 0, 1)
        let bench = (category == nil && target > 0) ? max(Int(target.rounded()), 1) : best
        let b = Double(bench)
        var months: [MonthStat] = []
        for (i, m) in monthList.enumerated() {
            months.append(MonthStat(id: m, done: counts[i], share: Double(counts[i]) / b))
        }

        // Money: the plan cost is shared by every work finished in the period, whatever its category.
        let cost: Double? = (monthlyCost > 0 && allPeriod > 0) ? monthlyCost / Double(allPeriod) : nil
        let spend: Double? = (monthlyCost > 0 && category != nil && allPeriod > 0)
            ? monthlyCost * Double(period.count) / Double(allPeriod) : nil

        // Category ring: all works, or the works finished in the chosen month.
        let base: [Work]
        if let m = month { base = inMonth(completedWorks, m) } else { base = works }
        let cats = categoriesInUse
            .map { c in CatCount(id: c, count: base.filter { $0.category == c }.count) }
            .filter { $0.count > 0 }

        // Chart bars for the chosen category.
        var grouped: [Date: [String: Int]] = [:]
        for w in doneCat where w.date >= chartStart {
            grouped[monthStart(w.date), default: [:]][w.category, default: 0] += 1
        }
        var pts: [MonthPoint] = []
        for (m, byCat) in grouped {
            for (c, n) in byCat {
                pts.append(MonthPoint(id: "\(m.timeIntervalSince1970)-\(c)", month: m, category: c, count: n))
            }
        }
        pts.sort { ($0.month, Palette.rank($0.category)) < ($1.month, Palette.rank($1.category)) }

        let recent = Array((month == nil ? doneCat : period).prefix(5))

        return Scope(category: category, month: month,
                     done: doneCat.count, ongoing: inCat.count - doneCat.count,
                     periodTitle: title, prevTitle: prevTitle,
                     periodDone: period, prevDone: prev,
                     costPerWork: cost, spend: spend,
                     benchmark: bench,
                     productivity: Double(period.count) / b,
                     prevProductivity: Double(prev) / b,
                     monthly: pts, months: months, categoryCounts: cats, recent: recent)
    }
}

// MARK: - Design system

/// One spacing scale for the whole app (8-point grid).
enum Metrics {
    static let page: CGFloat = 28      // outer margin of a page
    static let gap: CGFloat = 16       // between cards
    static let pad: CGFloat = 20       // inside a card
    static let radius: CGFloat = 16    // card corners (continuous)
    static let row: CGFloat = 46       // list row height (every list)
    static let icon: CGFloat = 30      // file-type icon in rows
}

/// SF Symbol for each kind of work or file.
enum Kind {
    static func symbol(_ type: String) -> String {
        switch type {
        case "Website": return "globe"
        case "Deck", "PowerPoint": return "rectangle.on.rectangle"
        case "Document", "Word": return "doc.text"
        case "Code": return "chevron.left.forwardslash.chevron.right"
        case "Design": return "paintpalette"
        case "Excel": return "tablecells"
        case "Web page": return "safari"
        case "Video": return "film"
        case "App": return "macwindow"
        case "Power BI": return "chart.bar.xaxis"
        case "Power BI visual": return "chart.bar.doc.horizontal"
        case "Images": return "photo.on.rectangle"
        case "Folder": return "folder"
        case "Folder (zip)": return "doc.zipper"
        case "Excel + Word": return "doc.on.doc"
        default: return "doc"
        }
    }
}

// MARK: - Navigation and filters

enum Dest: Hashable {
    case overview
    case works
    case attention
}

/// Status filter for the All works list.
enum WorkFilter: Hashable {
    case all
    case completed
    case ongoing
    case last30
}

/// Which page is open and what is selected in the All works list.
/// (View state lives in ObservableObjects held by @StateObject: @State is a compiler macro since
/// macOS 27 and needs Xcode's macro plugin, which Apple's Command Line Tools don't ship.)
final class Nav: ObservableObject {
    @Published var dest: Dest? = .overview
    @Published var filter: WorkFilter = .all
    @Published var category: String?
    @Published var selectedID: Work.ID? {
        didSet { if selectedID != nil { showInspector = true } }
    }
    @Published var showInspector = false

    func open(_ w: Work) {
        filter = .all
        category = nil
        dest = .works
        selectedID = w.id
        showInspector = true
    }
}

/// Cross-filters on the Overview, like slicers in Power BI: a month and/or a category.
final class Dash: ObservableObject {
    @Published var month: Date?
    @Published var category: String?
    @Published var detailID: Work.ID?

    var isFiltered: Bool { month != nil || category != nil }

    func toggle(month m: Date) { month = (month == m) ? nil : m }
    func toggle(category c: String) { category = (category == c) ? nil : c }
    func clear() {
        month = nil
        category = nil
    }
}

final class HoverState: ObservableObject {
    @Published var on = false
}

final class HoverIndex: ObservableObject {
    @Published var index: Int?
}

final class ChartUI: ObservableObject {
    @Published var hovered: Date?
}

final class WorksUI: ObservableObject {
    @Published var search = ""
    @Published var sortOrder = [KeyPathComparator(\Work.finalDate, order: .reverse)]
}

final class AttentionUI: ObservableObject {
    @Published var showDone = false
}

// MARK: - App

@main
struct FolioApp: App {
    @StateObject private var store = Store()
    @StateObject private var nav = Nav()
    @StateObject private var dash = Dash()

    var body: some Scene {
        Window("Folio", id: "main") {
            ContentView()
                .environmentObject(store)
                .environmentObject(nav)
                .environmentObject(dash)
                .frame(minWidth: 1100, minHeight: 720)
        }
        .defaultSize(width: 1320, height: 900)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { store.load() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Clear Filters") { dash.clear() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(!dash.isFiltered)
            }
        }

        Settings {
            SettingsView().environmentObject(store)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            Group {
                if let err = store.loadError, store.works.isEmpty {
                    ContentUnavailableView {
                        Label("No data yet", systemImage: "externaldrive.badge.xmark")
                    } description: {
                        Text(err)
                    } actions: {
                        Button("Choose Folder…") { store.chooseFolder() }
                    }
                } else {
                    switch nav.dest ?? .overview {
                    case .overview:
                        OverviewView()
                    case .works:
                        WorksView()
                    case .attention:
                        AttentionView()
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        store.load()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Reload the archive (⌘R)")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.load()
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        List(selection: $nav.dest) {
            Label("Overview", systemImage: "square.grid.2x2")
                .tag(Dest.overview)
            Label("All works", systemImage: "square.stack.3d.up")
                .badge(store.works.count)
                .tag(Dest.works)
            Label("Needs attention", systemImage: "exclamationmark.circle")
                .badge(store.attentionCount)
                .tag(Dest.attention)
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        .safeAreaInset(edge: .bottom) {
            DriveStatus().padding(14)
        }
    }
}

struct DriveStatus: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: store.driveOnline ? "externaldrive.fill" : "externaldrive.badge.xmark")
                .foregroundStyle(store.driveOnline ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.driveOnline ? store.volumeName : "\(store.volumeName) offline")
                    .font(.caption.weight(.semibold))
                Text(updatedText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    var updatedText: String {
        let d = Fmt.parse(store.generated)
        let when = d == Date.distantPast ? store.generated : Fmt.day(d)
        return store.usingCache ? "Saved copy · \(when)" : "Updated \(when)"
    }
}

// MARK: - Building blocks

struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
            .fill(Surface.card)
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
            .shadow(color: Color.black.opacity(0.06), radius: 4, x: 0, y: 1)
    }
}

/// Puts its children side by side in columns of equal unit width and makes them all the same height.
struct SpanRow: Layout {
    var spans: [Int]
    var spacing: CGFloat = Metrics.gap

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        let units = (0..<count).reduce(0) { $0 + (($1 < spans.count) ? spans[$1] : 1) }
        let free = max(total - spacing * CGFloat(max(count - 1, 0)), 0)
        return (0..<count).map { i in
            free * CGFloat(i < spans.count ? spans[i] : 1) / CGFloat(max(units, 1))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1000
        let ws = widths(width, count: subviews.count)
        var height: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            height = max(height, s.sizeThatFits(ProposedViewSize(width: ws[i], height: nil)).height)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ws = widths(bounds.width, count: subviews.count)
        var x = bounds.minX
        for (i, s) in subviews.enumerated() {
            s.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: ws[i], height: bounds.height))
            x += ws[i] + spacing
        }
    }
}

/// Soft highlight under the pointer and a slight press, like Apple's own cards and links.
/// Tiles draw the highlight over their (opaque) card; small links draw it underneath.
struct Hoverable<Content: View>: View {
    let radius: CGFloat
    let pressed: Bool
    let isTile: Bool
    let content: Content
    @StateObject private var hover = HoverState()

    init(radius: CGFloat, pressed: Bool, isTile: Bool, @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.pressed = pressed
        self.isTile = isTile
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(!isTile && hover.on ? 0.07 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(isTile && hover.on ? 0.035 : 0))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isTile && hover.on ? 0.10 : 0))
                    )
                    .allowsHitTesting(false)
            )
            .scaleEffect(isTile && pressed ? 0.985 : 1)
            .opacity(pressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: hover.on)
            .animation(.easeOut(duration: 0.08), value: pressed)
            .onHover { hover.on = $0 }
    }
}

/// Small links and the category list: own rounded highlight.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hoverable(radius: 8, pressed: configuration.isPressed, isTile: false) {
            configuration.label
        }
    }
}

/// Rows inside `Rows`: the list draws the highlight, the button only dims while pressed.
struct PressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hoverable(radius: Metrics.radius, pressed: configuration.isPressed, isTile: true) {
            configuration.label
        }
    }
}

/// Card with a coloured symbol + title, optional grey detail or a "Show all ›" link on the right.
struct Card<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    let detail: String?
    let actionTitle: String?
    let action: (() -> Void)?
    let content: Content

    init(_ title: String, symbol: String, tint: Color, detail: String? = nil,
         actionTitle: String? = nil, action: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.detail = detail
        self.actionTitle = actionTitle
        self.action = action
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Text(title)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let action, let actionTitle {
                    Button(action: action) {
                        HStack(spacing: 3) {
                            Text(actionTitle)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
            .font(.headline)
            content
        }
        .padding(Metrics.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }
}

/// Coloured rounded square with the file-type symbol (colour = category).
struct TypeIcon: View {
    let type: String
    let tint: Color
    var size: CGFloat = Metrics.icon

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: Kind.symbol(type))
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(Color.white)
            )
    }
}

struct StatusPill: View {
    let ongoing: Bool
    var body: some View {
        Text(ongoing ? "Ongoing" : "Done")
            .font(.caption.weight(.semibold))
            .foregroundStyle(ongoing ? Color.orange : Color.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill((ongoing ? Color.orange : Color.green).opacity(0.15)))
            .fixedSize()
    }
}

struct BigNumber: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 34, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// Rows with hairline separators that start after the icon, like Apple's grouped lists.
/// The row under the pointer gets a rounded highlight and the two separators touching it fade out,
/// so the highlight never runs into a line.
struct Rows<Item: Identifiable, RowView: View>: View {
    let items: [Item]
    let dividerInset: CGFloat
    let row: (Item) -> RowView
    @StateObject private var hover = HoverIndex()

    init(_ items: [Item], dividerInset: CGFloat = Metrics.icon + 20, @ViewBuilder row: @escaping (Item) -> RowView) {
        self.items = items
        self.dividerInset = dividerInset
        self.row = row
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                let i = pair.offset
                row(pair.element)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(hover.index == i ? 0.07 : 0))
                    )
                    .onHover { inside in
                        if inside {
                            hover.index = i
                        } else if hover.index == i {
                            hover.index = nil
                        }
                    }
                if i < items.count - 1 {
                    Divider()
                        .padding(.leading, dividerInset + 8)
                        .padding(.trailing, 8)
                        .opacity(hover.index == i || hover.index == i + 1 ? 0 : 1)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: hover.index)
        .padding(.horizontal, -8)
    }
}

/// Reminders-style round "done" button.
struct DoneToggle: View {
    let done: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(done ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(done ? "Mark as not done" : "Mark done")
    }
}

struct WorkRow: View {
    let work: Work
    var body: some View {
        HStack(spacing: 12) {
            TypeIcon(type: work.type, tint: Palette.color(work.category))
            Text(work.title)
                .font(.body.weight(.medium))
                .lineLimit(1)
            if work.isOngoing {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                    .help("Ongoing")
            }
            Spacer(minLength: 8)
            Text(Fmt.day(work.date))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .frame(height: Metrics.row)
        .contentShape(Rectangle())
    }
}

struct AddRow: View {
    @EnvironmentObject var store: Store
    let item: AddItem
    var showCheck = false

    var body: some View {
        let done = store.doneIDs.contains(item.id)
        HStack(spacing: 10) {
            if showCheck {
                DoneToggle(done: done) {
                    withAnimation(.easeOut(duration: 0.2)) { store.toggleDone(item.id) }
                }
                .padding(.leading, 6)
            }
            Button {
                if item.needsFolder { store.openInbox() } else { store.open(item.chatUrl) }
            } label: {
                HStack(spacing: 12) {
                    TypeIcon(type: item.type, tint: Palette.color(item.category))
                        .opacity(done ? 0.45 : 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.item)
                            .font(.body.weight(.medium))
                            .strikethrough(done)
                            .foregroundStyle(done ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        Text(item.type)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: item.needsFolder ? "folder" : "arrow.up.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .frame(height: Metrics.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .help(item.needsFolder ? "It's on your Mac: copy its folder into the Inbox" : "Open the chat in Claude")
        }
    }
}

struct GapRow: View {
    @EnvironmentObject var nav: Nav
    let work: Work
    var body: some View {
        Button {
            nav.open(work)
        } label: {
            HStack(spacing: 12) {
                TypeIcon(type: work.type, tint: Palette.color(work.category))
                VStack(alignment: .leading, spacing: 1) {
                    Text(work.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text(work.missing.first ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: Metrics.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
    }
}

// MARK: - Overview

/// Colour for a productivity share: green at 80 % of the benchmark or more, orange from 50 %, red below.
enum Level {
    static func color(_ share: Double) -> Color {
        if share >= 0.8 { return Color.green }
        if share >= 0.5 { return Color.orange }
        return Color.red
    }
}

/// Number tile (not clickable): symbol + title on top, number and one caption line at the bottom,
/// an optional small visual on the right.
struct StatTile<Content: View, Visual: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    let help: String
    let content: Content
    let visual: Visual

    init(_ title: String, symbol: String, tint: Color, help: String = "",
         @ViewBuilder content: () -> Content, @ViewBuilder visual: () -> Visual) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.help = help
        self.content = content()
        self.visual = visual()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Text(title)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            Spacer(minLength: 14)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    content
                }
                Spacer(minLength: 0)
                visual
            }
        }
        .padding(Metrics.pad)
        .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .help(help)
    }
}

extension StatTile where Visual == EmptyView {
    init(_ title: String, symbol: String, tint: Color, help: String = "",
         @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, tint: tint, help: help, content: content, visual: { EmptyView() })
    }
}

struct Ring: View {
    let value: Double
    let color: Color
    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.1), lineWidth: 7)
            Circle()
                .trim(from: 0, to: min(max(value, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 44, height: 44)
        .padding(4)
    }
}

struct StatusRing: View {
    let done: Int
    let ongoing: Int
    var body: some View {
        let total = Double(max(done + ongoing, 1))
        let share = Double(done) / total
        ZStack {
            Circle()
                .stroke(ongoing > 0 ? Color.orange : Color.primary.opacity(0.1), lineWidth: 7)
            Circle()
                .trim(from: 0, to: share)
                .stroke(Color.green, style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 44, height: 44)
        .padding(4)
    }
}

struct DotLabel: View {
    let color: Color
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// "↗ 3 vs October" in green, "↘ 2 vs October" in orange.
struct DeltaLine: View {
    let delta: Int
    let suffix: String
    let against: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: delta > 0 ? "arrow.up.right" : (delta < 0 ? "arrow.down.right" : "equal"))
            Text(delta == 0 ? "Same as \(against)" : "\(abs(delta))\(suffix) vs \(against)")
        }
        .font(.subheadline)
        .foregroundStyle(delta > 0 ? Color.green : (delta < 0 ? Color.orange : Color.secondary))
        .lineLimit(1)
    }
}

struct OverviewView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var dash: Dash

    var body: some View {
        let sc = store.scope(category: dash.category, month: dash.month)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                SpanRow(spans: [1, 1, 1, 1]) {
                    WorksTile(sc: sc)
                    PeriodTile(sc: sc)
                    CostTile(sc: sc)
                    ProductivityTile(sc: sc)
                }
                SpanRow(spans: [2, 1]) {
                    MonthlyCard(sc: sc)
                    CategoryCard(sc: sc)
                }
                SpanRow(spans: [1, 1]) {
                    RecentCard(sc: sc)
                    ProductivityCard(sc: sc)
                }
            }
            .padding(Metrics.page)
        }
        .background(Surface.page)
        .navigationTitle("Overview")
    }
}

struct WorksTile: View {
    let sc: Scope
    var body: some View {
        StatTile("Works", symbol: "square.stack.3d.up.fill", tint: Color.blue,
                 help: "Works in the archive, done and ongoing") {
            BigNumber(text: "\(sc.done + sc.ongoing)")
            HStack(spacing: 10) {
                DotLabel(color: Color.green, text: "\(sc.done) done")
                DotLabel(color: Color.orange, text: "\(sc.ongoing) ongoing")
            }
        } visual: {
            StatusRing(done: sc.done, ongoing: sc.ongoing)
        }
    }
}

struct PeriodTile: View {
    let sc: Scope
    var body: some View {
        StatTile(sc.periodTitle, symbol: "calendar", tint: Color.indigo,
                 help: "Works finished in this period") {
            BigNumber(text: "\(sc.periodDone.count)")
            DeltaLine(delta: sc.periodDone.count - sc.prevDone, suffix: "", against: sc.prevTitle)
        }
    }
}

struct CostTile: View {
    @EnvironmentObject var store: Store
    @Environment(\.openSettings) private var openSettings
    let sc: Scope

    var caption: String {
        if let spend = sc.spend, sc.category != nil {
            return "\(Fmt.money(spend, store.currency)) of \(Fmt.money(store.monthlyCost, store.currency)) here"
        }
        return "\(Fmt.money(store.monthlyCost, store.currency)) a month"
    }

    var body: some View {
        StatTile("Cost per work", symbol: Fmt.moneySymbol(store.currency), tint: Color.purple,
                 help: "Your monthly Claude cost ÷ works finished in this period") {
            if store.monthlyCost <= 0 {
                BigNumber(text: "–")
                Button("Add your plan cost") { openSettings() }
                    .buttonStyle(.link)
                    .font(.subheadline)
            } else if let cost = sc.costPerWork {
                BigNumber(text: Fmt.money(cost, store.currency))
                Text(caption)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                BigNumber(text: "–")
                Text("Nothing finished yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct ProductivityTile: View {
    let sc: Scope
    var body: some View {
        let color = Level.color(sc.productivity)
        let delta = Int(((sc.productivity - sc.prevProductivity) * 100).rounded())
        StatTile("Productivity", symbol: "gauge.with.needle.fill", tint: color,
                 help: "Works finished ÷ benchmark of \(sc.benchmark) a month. 80 % or more is green.") {
            BigNumber(text: Fmt.pct(sc.productivity))
            DeltaLine(delta: delta, suffix: " pts", against: sc.prevTitle)
        } visual: {
            Ring(value: sc.productivity, color: color)
        }
    }
}

struct MonthlyCard: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var dash: Dash
    @StateObject private var ui = ChartUI()
    let sc: Scope

    var body: some View {
        let cats = store.categoriesInUse
        let focus = ui.hovered ?? dash.month
        Card("Finished per month", symbol: "chart.bar.fill", tint: Color.blue, detail: headerDetail) {
            if sc.monthly.isEmpty {
                EmptyNote(text: "Nothing finished yet")
            } else {
                monthlyChart(cats: cats, focus: focus)
            }
        }
    }

    // Charts are redrawn without animation: Swift Charts can stop the app while
    // animating between very different data sets (for example 7 slices to none).
    func monthlyChart(cats: [String], focus: Date?) -> some View {
            Chart {
                ForEach(sc.monthly) { p in
                    BarMark(
                        x: .value("Month", p.month, unit: .month),
                        y: .value("Works", p.count),
                        width: .ratio(0.55)
                    )
                    .foregroundStyle(by: .value("Category", p.category))
                    .cornerRadius(3)
                    .opacity(focus == nil || focus == p.month ? 1 : 0.3)
                }
                RuleMark(y: .value("Benchmark", sc.benchmark))
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("Benchmark \(sc.benchmark)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
            }
            .chartForegroundStyleScale(domain: cats, range: cats.map { Palette.color($0) })
            .chartLegend(.hidden)
            .chartXScale(domain: store.chartStart ... store.chartEnd)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                ui.hovered = month(at: point, proxy: proxy, geo: geo)
                            case .ended:
                                ui.hovered = nil
                            }
                        }
                        .onTapGesture { point in
                            if let m = month(at: point, proxy: proxy, geo: geo) {
                                dash.toggle(month: m)
                            }
                        }
                }
            }
            .frame(minHeight: 190, maxHeight: .infinity)
            .transaction { $0.animation = nil }
    }

    var headerDetail: String {
        if let h = ui.hovered {
            let n = sc.monthly.filter { $0.month == h }.reduce(0) { $0 + $1.count }
            return "\(h.formatted(.dateTime.month(.wide))) · \(n) finished"
        }
        return dash.month == nil ? "Click a month to filter" : "Click it again to clear"
    }

    func month(at point: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> Date? {
        guard let plot = proxy.plotFrame else { return nil }
        let origin = geo[plot].origin
        guard let d: Date = proxy.value(atX: point.x - origin.x) else { return nil }
        let m = store.monthStart(d)
        return sc.monthly.contains { $0.month == m } ? m : nil
    }
}

struct CategoryCard: View {
    @EnvironmentObject var dash: Dash
    let sc: Scope

    var body: some View {
        let cats = sc.categoryCounts
        let total = cats.reduce(0) { $0 + $1.count }
        Card("By category", symbol: "circle.grid.2x2.fill", tint: Color.teal,
             detail: dash.month.map { $0.formatted(.dateTime.month(.wide)) }) {
            if cats.isEmpty {
                EmptyNote(text: "Nothing finished in this month")
            } else {
            HStack(alignment: .center, spacing: 16) {
                Chart(cats) { c in
                    SectorMark(angle: .value("Works", c.count), innerRadius: .ratio(0.64), angularInset: 1.5)
                        .cornerRadius(3)
                        .foregroundStyle(Palette.color(c.id))
                        .opacity(dash.category == nil || dash.category == c.id ? 1 : 0.25)
                }
                .chartLegend(.hidden)
                .frame(width: 124, height: 124)
                .transaction { $0.animation = nil }
                .overlay {
                    Text("\(total)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                VStack(spacing: 0) {
                    ForEach(cats) { c in
                        let selected = dash.category == c.id
                        Button {
                            dash.toggle(category: c.id)
                        } label: {
                            HStack(spacing: 8) {
                                Circle().fill(Palette.color(c.id)).frame(width: 8, height: 8)
                                Text(c.id)
                                    .fontWeight(selected ? .semibold : .regular)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(c.count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 6)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Palette.color(c.id).opacity(selected ? 0.18 : 0))
                            )
                            .opacity(dash.category == nil || selected ? 1 : 0.45)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .help(selected ? "Click again to clear" : "Filter the dashboard to \(c.id)")
                    }
                }
                .padding(.horizontal, -6)
            }
            .frame(maxHeight: .infinity)
            }
        }
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity)
    }
}

struct RecentCard: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var dash: Dash
    let sc: Scope

    var body: some View {
        Card("Recently finished", symbol: "checkmark.circle.fill", tint: Color.green) {
            if sc.recent.isEmpty {
                Text("Nothing finished here yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Rows(sc.recent) { w in
                    Button {
                        dash.detailID = w.id
                    } label: {
                        WorkRow(work: w)
                    }
                    .buttonStyle(PressButtonStyle())
                    .popover(isPresented: Binding(
                        get: { dash.detailID == w.id },
                        set: { shown in if !shown { dash.detailID = nil } }
                    ), arrowEdge: .trailing) {
                        WorkInspector(work: w)
                            .environmentObject(store)
                            .frame(width: 340, height: 480)
                    }
                }
            }
        }
    }
}

struct ProductivityCard: View {
    @EnvironmentObject var dash: Dash
    let sc: Scope

    var body: some View {
        let rows = Array(sc.months.suffix(5).reversed())
        let thisMonth = rows.first?.id
        Card("Productivity by month", symbol: "gauge.with.needle.fill", tint: Color.green,
             detail: "Benchmark \(sc.benchmark) a month") {
            Rows(rows, dividerInset: 0) { m in
                let selected = dash.month == m.id
                let color = m.id == thisMonth ? Color.secondary : Level.color(m.share)
                Button {
                    dash.toggle(month: m.id)
                } label: {
                    HStack(spacing: 12) {
                        Text(m.id.formatted(.dateTime.month(.abbreviated)))
                            .font(.body.weight(selected ? .semibold : .medium))
                            .frame(width: 40, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(color.gradient)
                                    .frame(width: m.done > 0 ? max(g.size.width * min(m.share, 1), 8) : 0)
                            }
                        }
                        .frame(height: 8)
                        Text(Fmt.pct(m.share))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(m.id == thisMonth ? Color.secondary : Color.primary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: Metrics.row)
                    .opacity(dash.month == nil || selected ? 1 : 0.4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressButtonStyle())
                .help(m.id == thisMonth ? "\(m.done) finished so far this month" : "\(m.done) finished")
            }
        }
    }
}

// MARK: - Works library

/// Clickable summary card above the All works list; the selected one filters the list.
struct FilterCard: View {
    let title: String
    let symbol: String
    let tint: Color
    let value: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.gradient)
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white)
                    )
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("\(value)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(tint)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground())
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                    .strokeBorder(selected ? tint : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
        .help(selected ? "Showing \(title.lowercased())" : "Show \(title.lowercased())")
    }
}

struct WorksView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @StateObject private var ui = WorksUI()

    var rows: [Work] {
        let base = store.list(nav.filter, category: nav.category)
        let q = ui.search
        let found = q.isEmpty ? base : base.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.fullTitle.localizedCaseInsensitiveContains(q)
                || $0.category.localizedCaseInsensitiveContains(q)
                || $0.type.localizedCaseInsensitiveContains(q)
        }
        return found.sorted(using: ui.sortOrder)
    }

    var selectedWork: Work? {
        guard let id = nav.selectedID else { return nil }
        return store.works.first { $0.id == id }
    }

    func count(_ f: WorkFilter) -> Int { store.list(f, category: nav.category).count }

    func pick(_ f: WorkFilter) {
        withAnimation(.easeInOut(duration: 0.2)) {
            nav.filter = (nav.filter == f && f != .all) ? .all : f
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SpanRow(spans: [1, 1, 1, 1], spacing: 12) {
                FilterCard(title: "All works", symbol: "square.stack.3d.up.fill", tint: Color.blue,
                           value: count(.all), selected: nav.filter == .all) { pick(.all) }
                FilterCard(title: "Done", symbol: "checkmark", tint: Color.green,
                           value: count(.completed), selected: nav.filter == .completed) { pick(.completed) }
                FilterCard(title: "Ongoing", symbol: "clock.fill", tint: Color.orange,
                           value: count(.ongoing), selected: nav.filter == .ongoing) { pick(.ongoing) }
                FilterCard(title: "Last 30 days", symbol: "calendar", tint: Color.indigo,
                           value: count(.last30), selected: nav.filter == .last30) { pick(.last30) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)
            Divider()
            Table(rows, selection: $nav.selectedID, sortOrder: $ui.sortOrder) {
                TableColumn("Work", value: \.title) { w in
                    HStack(spacing: 10) {
                        TypeIcon(type: w.type, tint: Palette.color(w.category), size: 22)
                        Text(w.title)
                        if !w.missing.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.yellow)
                                .help("A file is missing from this zip")
                        }
                    }
                    .padding(.vertical, 3)
                }
                .width(min: 240, ideal: 340)
                TableColumn("Category", value: \.category) { w in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.color(w.category)).frame(width: 7, height: 7)
                        Text(w.category).lineLimit(1)
                    }
                }
                .width(min: 140, ideal: 160)
                TableColumn("Status", value: \.status) { w in
                    StatusPill(ongoing: w.isOngoing)
                }
                .width(90)
                TableColumn("Finished", value: \.finalDate) { w in
                    Text(Fmt.dayYear(w.date)).monospacedDigit()
                }
                .width(110)
                TableColumn("Size", value: \.sizeMB) { w in
                    Text(Fmt.size(store.size(of: w)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(80)
            }
            .contextMenu(forSelectionType: Work.ID.self) { ids in
                if let id = ids.first, let w = store.works.first(where: { $0.id == id }) {
                    Button("Show in Finder") { store.reveal(w) }
                        .disabled(!store.driveOnline)
                }
            } primaryAction: { ids in
                if let id = ids.first, let w = store.works.first(where: { $0.id == id }) {
                    store.reveal(w)
                }
            }
        }
        .background(Surface.page)
        .searchable(text: $ui.search, placement: .toolbar, prompt: "Search")
        .navigationTitle("All works")
        .navigationSubtitle(nav.category ?? "All categories")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Picker("Category", selection: $nav.category) {
                    Text("All categories").tag(String?.none)
                    Divider()
                    ForEach(store.categoriesInUse, id: \.self) { c in
                        Text(c).tag(Optional(c))
                    }
                }
                .pickerStyle(.menu)
                .help("Show one category")
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    nav.showInspector.toggle()
                } label: {
                    Label("Details", systemImage: "sidebar.trailing")
                }
                .help("Show or hide details")
            }
        }
        .inspector(isPresented: $nav.showInspector) {
            Group {
                if let w = selectedWork {
                    WorkInspector(work: w)
                } else {
                    ContentUnavailableView("No work selected", systemImage: "square.stack.3d.up",
                                           description: Text("Click a work to see it here."))
                }
            }
            .inspectorColumnWidth(min: 290, ideal: 330, max: 440)
        }
    }
}

struct Fact: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }
}

struct WorkInspector: View {
    @EnvironmentObject var store: Store
    let work: Work

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    TypeIcon(type: work.type, tint: Palette.color(work.category), size: 52)
                    Spacer()
                    StatusPill(ongoing: work.isOngoing)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(work.title)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(work.category).foregroundStyle(Palette.color(work.category))
                        Text("·").foregroundStyle(.tertiary)
                        Text(work.type).foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.medium))
                }
                HStack(spacing: 12) {
                    Fact(label: work.isOngoing ? "Updated" : "Finished", value: Fmt.day(work.date))
                    Fact(label: "Size", value: Fmt.size(store.size(of: work)))
                    Fact(label: "Files", value: "\(work.files)")
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

                if !work.missing.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Missing from the zip", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.orange)
                        ForEach(work.missing, id: \.self) { m in
                            Text(m)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.1)))
                }

                VStack(spacing: 0) {
                    if store.driveOnline && store.zipExists(work) {
                        ActionRow(title: "Show in Finder", symbol: "folder") { store.reveal(work) }
                    }
                    ForEach(work.links, id: \.url) { l in
                        ActionRow(title: l.title, symbol: "safari") { store.open(l.url) }
                    }
                    ForEach(work.chats, id: \.url) { c in
                        ActionRow(title: c.title, symbol: "bubble.left") { store.open(c.url) }
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

                if !work.notes.isEmpty {
                    Text(work.notes)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Metrics.pad)
        }
    }
}

// MARK: - Needs attention

struct AttentionView: View {
    @EnvironmentObject var store: Store
    @StateObject private var ui = AttentionUI()

    var body: some View {
        let open = store.openToAdd
        let gaps = store.worksWithGaps
        let done = store.doneToAdd
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                Text("Save each file into the Inbox folder next to deliverables.json; your weekly refresh files it away.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !open.isEmpty {
                    Card("Only in chats", symbol: "bubble.left.and.bubble.right.fill", tint: Color.orange,
                         detail: "\(open.count)") {
                        Rows(open) { item in
                            AddRow(item: item, showCheck: true)
                        }
                    }
                }
                if !gaps.isEmpty {
                    Card("Missing from zips", symbol: "exclamationmark.triangle.fill", tint: Color.yellow,
                         detail: "\(gaps.count)") {
                        Rows(gaps) { w in
                            GapRow(work: w)
                        }
                    }
                }
                if !done.isEmpty {
                    Card("Marked done", symbol: "checkmark.circle.fill", tint: Color.green,
                         detail: "\(done.count)") {
                        DisclosureGroup(isExpanded: $ui.showDone) {
                            Rows(done) { item in
                                AddRow(item: item, showCheck: true)
                            }
                            .padding(.top, 6)
                        } label: {
                            Text(ui.showDone ? "Hide" : "Show")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if open.isEmpty && gaps.isEmpty {
                    ContentUnavailableView("All saved", systemImage: "checkmark.seal.fill",
                                           description: Text("Nothing is waiting in chats and no zip is missing a file."))
                }
            }
            .padding(Metrics.page)
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
        }
        .background(Surface.page)
        .navigationTitle("Needs attention")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    store.openInbox()
                } label: {
                    Label("Open Inbox", systemImage: "tray.and.arrow.down")
                }
                .disabled(!store.driveOnline)
                .help("Open the Inbox folder in Finder")
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: Store
    static let currencies = ["INR", "USD", "EUR", "GBP", "AED", "SGD", "AUD", "CAD", "JPY"]

    var body: some View {
        Form {
            Section("Cost") {
                TextField("Monthly Claude cost", value: $store.monthlyCost, format: .number)
                Picker("Currency", selection: $store.currency) {
                    ForEach(Self.currencies, id: \.self) { Text($0).tag($0) }
                    if !Self.currencies.contains(store.currency) {
                        Text(store.currency).tag(store.currency)
                    }
                }
                Text("Cost per work = this amount ÷ works finished in the last 30 days.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Productivity") {
                TextField("Benchmark (works a month)", value: $store.target, format: .number)
                Text("Productivity = works finished ÷ this benchmark. Leave it at 0 to use your best month so far.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Data") {
                HStack {
                    TextField("Archive folder", text: $store.rootPath)
                    Button("Choose…") { store.chooseFolder() }
                }
                HStack {
                    Text("Folio reads deliverables.json here and never changes your files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show data file") { store.showDataFile() }
                        .disabled(!store.driveOnline)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 460)
    }
}
