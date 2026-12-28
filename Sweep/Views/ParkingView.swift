import MapKit
import SwiftUI

struct ParkingView: View {
    @Environment(AppStore.self) private var store
    /// The latest request to move the map somewhere.
    @State private var focusRequest: MapFocus?
    /// Height of the short info panel, which covers the bottom of the map.
    @State private var panelHeight: CGFloat = 0
    @State private var center: CLLocationCoordinate2D?
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var confirmClear = false
    /// The pin is outside New York City.
    @State private var outsideCity = false
    /// The map has shown the city at least once. Before that it reports wherever MapKit starts out.
    @State private var seenCity = false
    /// Block sides near the pin, nearest first; nil until the first lookup finishes.
    @State private var preview: [CurbOption]?
    @State private var previewLoading = false
    @State private var previewTask: Task<Void, Never>?
    /// The block side whose ticket data is open, after tapping its line.
    @State private var tappedBlock: CurbOption?
    /// The info panel has been swiped up to show the block's full ticket data.
    @State private var expanded = false
    /// The block side whose cleaning schedule is open.
    @State private var scheduleBlock: CurbOption?

    /// The block side the info panel is describing.
    private var cardOption: CurbOption? {
        if let spot = store.spot, !exploring { return spot.option }
        return zoomedOut || showsOutsideCity ? nil : preview?.first
    }
    @State private var zoomedOut = false
    /// Zoomed out too far for the risk lines.
    @State private var riskHidden = false
    @AppStorage("showTicketRisk") private var showRisk = true
    /// Which tickets the lines show: 0 street cleaning, then RiskLayer's other types.
    @AppStorage("ticketRiskKind") private var riskKind = 0
    @AppStorage("ticketRiskAllYear") private var riskAllYear = false
    @State private var lastRegion: MKCoordinateRegion?
    /// The block the moving pin is resting on, waiting to be shown, and the wait itself.
    @State private var settlingOn: String?
    @State private var settleTask: Task<Void, Never>?

    /// True when the map has been moved away from the parked car to look around.
    private var exploring: Bool {
        guard let spot = store.spot, let center else { return false }
        return CLLocation(latitude: center.latitude, longitude: center.longitude)
            .distance(from: CLLocation(latitude: spot.latitude, longitude: spot.longitude)) > 25
    }

    /// Whether the pin would be live with the map centred here (used mid-pan, before `center` catches up).
    private func pinActiveWhileMoving(to coordinate: CLLocationCoordinate2D) -> Bool {
        guard let spot = store.spot else { return true }
        return CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: spot.latitude, longitude: spot.longitude)) > 25
    }

    /// The centre pin is live: with no car saved, or while looking around.
    private var pinActive: Bool { store.spot == nil || exploring }
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // The map fills the screen behind everything; the clear layer carries the controls.
        Color.clear
        .background {
            RiskMapView(
                focus: focusRequest, car: store.spot?.coordinate, highlight: highlightedLine, showsPin: pinActive,
                bottomInset: panelHeight,
                showRisk: showRisk, kind: riskKind <= RiskLayer.shared.allKind ? riskKind : 0, allYear: riskAllYear,
                dark: colorScheme == .dark,
                onMove: { region, ended in mapMoved(to: region, ended: ended) },
                onTap: { coordinate in Task { await openBlock(at: coordinate) } })
                .ignoresSafeArea()
        }
        .overlay(alignment: .topLeading) {
            RiskLegend(isOn: $showRisk, kind: $riskKind, allYear: $riskAllYear, zoomedOut: riskHidden, dark: colorScheme == .dark)
                .padding(.leading, 12)
                .padding(.top, 8)
        }
        .safeAreaInset(edge: .bottom) {
            // Reserves room for the short panel only, so the map keeps its place when the panel grows.
            panel(showingMore: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                .hidden()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            panel(showingMore: expanded)
        }
        .alert("Couldn't save your spot", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $tappedBlock) { option in
            BlockDetailView(option: option)
                .presentationDetents([.height(330)])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $scheduleBlock) { option in
            ScheduleView(option: option)
        }
        .confirmationDialog("Remove your parking spot and cancel its reminders?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove spot", role: .destructive) {
                Task {
                    await store.clearSpot()
                    if let center { updatePreview(at: center) }
                }
            }
        }
        .task {
            // Start on the driver's own block once location is allowed.
            guard store.spot == nil else { return }
            for _ in 0..<20 {
                if let location = try? await LocationProvider.shared.current() {
                    // Not if the map has already been moved somewhere to look around.
                    let start = CLLocation(latitude: NYC.defaultCenter.latitude, longitude: NYC.defaultCenter.longitude)
                    let moved = center.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: start) > 30 } ?? false
                    // Outside the city the map stays on New York.
                    if store.spot == nil, !moved, NYC.contains(location.coordinate) { focus(on: location.coordinate) }
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onAppear {
            LocationProvider.shared.requestAuthorization()
            if let spot = store.spot { focus(on: spot.coordinate) }
        }
        .onChange(of: store.spot) { _, spot in
            if let spot { focus(on: spot.coordinate) }
        }
    }

    /// The info panel; swiped up, it adds the block's full ticket data.
    private func panel(showingMore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if cardOption != nil {
                Capsule()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(expanded ? "Show less" : "Show more")
                    .accessibilityAddTraits(.isButton)
            }
            card
            if showingMore, let option = cardOption {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    BlockMore(option: option)
                    // The parked card has its own Schedule button, next to Remove spot.
                    if store.spot == nil || exploring {
                        Button {
                            scheduleBlock = option
                        } label: {
                            Label("Schedule", systemImage: "calendar")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, cardOption != nil ? 6 : 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        // Simultaneous, so a swipe that starts on one of the buttons still counts.
        .simultaneousGesture(
            DragGesture(minimumDistance: 12).onEnded { value in
                guard cardOption != nil, abs(value.translation.height) > abs(value.translation.width) else { return }
                withAnimation(.snappy) { expanded = value.translation.height < 0 }
            }
        )
        .onChange(of: cardOption?.id) { if cardOption == nil { expanded = false } }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func focus(on coordinate: CLLocationCoordinate2D) {
        focusRequest = MapFocus(coordinate: coordinate)
    }

    // MARK: Card

    /// The panel says the app is for New York City only, in place of a block's parking rules.
    private var showsOutsideCity: Bool { outsideCity && seenCity && pinActive }

    @ViewBuilder
    private var card: some View {
        if let spot = store.spot, !exploring {
            SpotCard(spot: spot, schedule: { scheduleBlock = $0 }, clear: { confirmClear = true })
        } else if showsOutsideCity {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Only available in New York City")
                        .font(.title3.weight(.semibold))
                    Text("Sweep NYC covers street parking in New York City only.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    focus(on: store.spot?.coordinate ?? NYC.defaultCenter)
                } label: {
                    Text(store.spot == nil ? "Back to New York City" : "Back to my car")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                PinPreview(options: preview, loading: previewLoading, zoomedOut: zoomedOut)
                HStack(spacing: 10) {
                    if let spot = store.spot {
                        // Looking around with a car already saved.
                        Button {
                            focus(on: spot.coordinate)
                        } label: {
                            Label("Back to my car", systemImage: "car.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button {
                        Task {
                            // Zoomed out, the pin is too coarse to place a car: go to the driver instead.
                            if zoomedOut { await goToMyLocation() } else { await parkHere() }
                        }
                    } label: {
                        HStack {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "Finding signs…" : (zoomedOut ? "Go to my location" : "Park here"))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
            }
        }
    }

    /// The block side to pick out in blue: the one under the pin, or the parked car's.
    private var highlightedLine: [CLLocationCoordinate2D]? {
        if pinActive { return preview?.first.flatMap { RiskLayer.shared.curbLine(for: $0) } }
        return store.spot?.option.flatMap { RiskLayer.shared.curbLine(for: $0) }
    }

    /// The map moved: `region` is centred on the pin.
    private func mapMoved(to region: MKCoordinateRegion, ended: Bool) {
        // Moving or zooming the map puts the extra ticket data away: it belongs to the block it was opened on.
        if expanded, let last = lastRegion {
            let moved = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
                .distance(from: CLLocation(latitude: last.center.latitude, longitude: last.center.longitude))
            let zoomed = abs(region.span.latitudeDelta / last.span.latitudeDelta - 1) > 0.05
            if moved > 5 || zoomed { withAnimation(.snappy) { expanded = false } }
        }
        if ended {
            center = region.center
            lastRegion = region
            outsideCity = !NYC.contains(region.center)
            if !outsideCity { seenCity = true }
            zoomedOut = region.span.latitudeDelta >= 0.016
            riskHidden = region.span.latitudeDelta >= RiskLayer.areaSpan
            updatePreview(at: region.center)
        } else if pinActiveWhileMoving(to: region.center), region.span.latitudeDelta < 0.016 {
            // Still moving: follow the pin live, from the bundled data.
            settlePreview(at: region.center)
        }
    }

    /// Opens the ticket data for the line nearest a tap, if the tap landed close to one.
    private func openBlock(at coordinate: CLLocationCoordinate2D) async {
        guard showRisk, !zoomedOut else { return }
        guard let options = try? await SignService.nearby(coordinate),
              let nearest = options.first, (nearest.curbDistanceFeet ?? .infinity) <= 45 else { return }
        tappedBlock = nearest
    }

    private func goToMyLocation() async {
        do {
            focus(on: try await LocationProvider.shared.current().coordinate)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Shows the rules for wherever the pin is: at once when that area's signs are already loaded,
    /// otherwise after fetching them.
    private func updatePreview(at coordinate: CLLocationCoordinate2D) {
        guard pinActive, !zoomedOut else {
            previewTask?.cancel()
            previewLoading = false
            return
        }
        if showLocalPreview(at: coordinate) {
            previewTask?.cancel()
            previewLoading = false
            return
        }
        previewTask?.cancel()
        previewLoading = true
        previewTask = Task {
            // Wait a moment in case the map is still moving.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if let options = try? await SignService.nearby(coordinate), !Task.isCancelled {
                preview = options
            }
            previewLoading = false
        }
    }

    /// While the map is moving: switch to the block under the pin once the pin has stayed on it for a
    /// moment, so a fast pan doesn't flash every block it crosses.
    private func settlePreview(at coordinate: CLLocationCoordinate2D) {
        guard let options = RiskLayer.shared.options(near: coordinate) else { return }
        let id = options.first?.id
        if id == preview?.first?.id {
            settleTask?.cancel()
            settlingOn = nil
            return
        }
        guard id != settlingOn || settleTask == nil else { return }
        settlingOn = id
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            preview = options
            settlingOn = nil
            settleTask = nil
        }
    }

    /// Updates the preview from signs already in memory. False when this area isn't loaded.
    private func showLocalPreview(at coordinate: CLLocationCoordinate2D) -> Bool {
        guard let options = RiskLayer.shared.options(near: coordinate) else { return false }
        settleTask?.cancel()
        settleTask = nil
        settlingOn = nil
        // Only touch the view when the answer changed: this runs many times a second while panning.
        if options.map(\.id) != preview?.map(\.id) { preview = options }
        return true
    }

    private func parkHere() async {
        busy = true
        defer { busy = false }
        do {
            let coordinate: CLLocationCoordinate2D
            if let center {
                coordinate = center
            } else {
                coordinate = try await LocationProvider.shared.current().coordinate
            }
            await Notifier.requestPermission()
            try await store.park(at: coordinate)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The saved spot: sign on the left, when to move and ticket risk on the right.
private struct SpotCard: View {
    @Environment(AppStore.self) private var store
    let spot: ParkedSpot
    let schedule: (CurbOption) -> Void
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let option = spot.option {
                HStack(alignment: .top, spacing: 12) {
                    ParkingSignView(rule: option.rule, width: 112)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(option.street) · \(option.shortSide)")
                            .font(.title3.bold())
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        MoveBy()
                        RiskLine(option: option)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Spot saved")
                    .font(.headline)
                Text("No street cleaning signs near here. Check the posted signs before you walk away.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let option = spot.option {
                    Button {
                        schedule(option)
                    } label: {
                        Label("Schedule", systemImage: "calendar")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button(action: clear) {
                    Text("Remove spot")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
    }
}

/// When the car next has to move, and any suspension before then.
private struct MoveBy: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 2) {
                if let next = store.nextCleaning {
                    if next.start <= context.date {
                        Text("Cleaning now, until \(NYC.timeText(next.end))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    } else {
                        Text("Move by \(NYC.formatter("EEE h:mm a").string(from: next.start))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(next.start.timeIntervalSince(context.date) < 12 * 3600 ? .orange : .primary)
                    }
                }
                if let suspended = store.nextSuspended, let reason = suspended.suspendedReason {
                    Text("\(NYC.formatter("EEE MMM d").string(from: suspended.start)) off: \(reason)")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the centre pin is pointing at: sign on the left, street and ticket risk on the right.
private struct PinPreview: View {
    let options: [CurbOption]?
    let loading: Bool
    let zoomedOut: Bool

    var body: some View {
        Group {
            if zoomedOut {
                message("Zoom in", "Move the map so the pin sits on a street.")
            } else if let nearest = options?.first {
                HStack(alignment: .top, spacing: 12) {
                    ParkingSignView(rule: nearest.rule, width: 112)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("\(nearest.street) · \(nearest.shortSide)")
                                .font(.title3.bold())
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if loading { ProgressView().controlSize(.mini) }
                        }
                        RiskLine(option: nearest)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if options != nil {
                message("No street cleaning here", "No street cleaning signs near the pin.")
            } else {
                message("Move the pin onto a street", "Its parking sign shows here.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.default, value: options?.first?.id)
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                if loading { ProgressView().controlSize(.mini) }
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Ticket history for a block side in one line, for whichever tickets the map is showing:
/// "Low risk · 1 ticket every 17 weeks", or "Fire hydrants · 0.4 tickets/week".
private struct RiskLine: View {
    let option: CurbOption
    @AppStorage("ticketRiskKind") private var kind = 0
    @AppStorage("ticketRiskAllYear") private var allYear = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let (level, text) = summary {
            HStack(spacing: 5) {
                RiskMeter(level: level, dark: colorScheme == .dark)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .combine)
        } else {
            // The city's records have nothing for this block: say so, never "no tickets".
            Text("No ticket data for this block")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var summary: (Int, String)? {
        let layer = RiskLayer.shared
        if kind >= 1, kind <= layer.typeNames.count {
            guard let rate = layer.typeRates(for: option)?[kind - 1] else { return nil }
            return (BlockRisk.level(rate, cuts: layer.typeCuts[kind - 1]),
                    "\(layer.typeNames[kind - 1]) · \(BlockRisk.briefWeeklyText(rate, daysPerWeek: 1))")
        }
        if kind == layer.allKind {
            guard let weekly = layer.weeklyTotal(for: option, season: allYear ? nil : .of(.now)) else { return nil }
            let level = BlockRisk.level(weekly, cuts: RiskLayer.allCuts)
            return (level, "\(BlockRisk.levelNames[level]) risk · \(BlockRisk.briefWeeklyText(weekly, daysPerWeek: 1))")
        }
        guard let risk = layer.risk(for: option) else { return nil }
        let rate = allYear ? risk.overall : risk.rate(in: .of(.now))
        let level = BlockRisk.level(rate, cuts: risk.cuts)
        return (level, "\(BlockRisk.levelNames[level]) risk · \(BlockRisk.briefWeeklyText(risk.weekly(in: allYear ? nil : .of(.now), daysPerWeek: option.rule.weekdays.count), daysPerWeek: 1))")
    }
}

/// Everything known about one block side's street cleaning tickets. Opened by tapping its line.
struct BlockDetailView: View {
    let option: CurbOption
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let season = Season.of(.now)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ParkingSignView(rule: option.rule, width: 120)
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.street)
                        .font(.title3.bold())
                    Text([option.sideText, option.betweenText].compactMap { $0 }.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            BlockMore(option: option)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Where the block is, its tickets by season, and when they get written.
private struct BlockMore: View {
    let option: CurbOption
    /// Shared with the map's legend: 0 street cleaning, the other types, then all together.
    @AppStorage("ticketRiskKind") private var kind = 0
    @Environment(\.colorScheme) private var colorScheme

    private var kindNames: [String] { ["Street cleaning"] + RiskLayer.shared.typeNames + ["All tickets"] }
    private var shownKind: Int { kind < kindNames.count ? kind : 0 }

    var body: some View {
        let season = Season.of(.now)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tickets per year")
                    .font(.headline)
                Spacer()
                // Which tickets to show, here and on the map.
                Picker("Tickets shown", selection: $kind) {
                    Text("All tickets").tag(kindNames.count - 1)
                    ForEach(Array(kindNames.dropLast().enumerated()), id: \.offset) { index, name in
                        Text(name).tag(index)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            if shownKind == 0 {
                if let risk = RiskLayer.shared.risk(for: option) {
                    SeasonBars(risk: risk, daysPerWeek: option.rule.weekdays.count, current: season, dark: colorScheme == .dark)
                    Text(([BlockRisk.weeklyText(risk.weekly(daysPerWeek: option.rule.weekdays.count), daysPerWeek: 1).capitalizedFirst + " across the year."]
                          + [risk.timingText(for: option.rule)].compactMap { $0 }).joined(separator: " "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    noData
                }
            } else if typeRows.allSatisfy({ $0.weekly == nil }) {
                noData
            } else {
                TypeBars(rows: typeRows, selected: shownKind == kindNames.count - 1 ? nil : shownKind, dark: colorScheme == .dark)
                Text("All year. Only street cleaning tickets are split by season.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Shown in place of the bars when the ticket records have nothing for this block.
    private var noData: some View {
        Text("No ticket data for this block. The city's ticket records couldn't be matched to it.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Tickets a week on this block side by kind, all year; nil where the city has no figure.
    private var typeRows: [(name: String, weekly: Double?)] {
        let layer = RiskLayer.shared
        let cleaning = layer.risk(for: option).map { $0.weekly(daysPerWeek: option.rule.weekdays.count) }
        let types = layer.typeRates(for: option) ?? Array(repeating: nil, count: layer.typeNames.count)
        return [("Street cleaning", cleaning)] + zip(layer.typeNames, types).map { ($0, $1) }
    }
}

/// One bar per ticket kind, each labelled with its tickets a week; `selected` picks one out.
private struct TypeBars: View {
    /// A count of tickets: whole numbers from 10 up, one decimal below.
    static func number(_ count: Double) -> String {
        if count == 0 { return "0" }
        if count < 0.05 { return "<0.1" }
        return String(format: count < 9.95 ? "%.1f" : "%.0f", count)
    }

    let rows: [(name: String, weekly: Double?)]
    /// Index into `rows` of the kind chosen in the legend; nil when all are shown together.
    let selected: Int?
    let dark: Bool

    var body: some View {
        let top = max(rows.compactMap(\.weekly).max() ?? 0, 0.1)
        // A grid, so the label column is as wide as the longest name and every row keeps one text size.
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 9) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let picked = selected == nil || selected == index
                GridRow {
                    Text(row.name)
                        .font(.subheadline.weight(selected == index ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(RiskLayer.color(level: 2, dark: dark))
                            .frame(width: (row.weekly ?? 0) > 0 ? max(3, proxy.size.width * (row.weekly ?? 0) / top) : 0)
                    }
                    .frame(height: 14)
                    Text(row.weekly.map { Self.number($0 * 52) } ?? "–")
                        .font(.subheadline.monospacedDigit())
                        .fixedSize()
                        .gridColumnAlignment(.trailing)
                }
                .opacity(picked ? 1 : 0.4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.weekly.map { "\(row.name): \(Self.number($0 * 52)) tickets a year" } ?? "\(row.name): no figure")
            }
            if selected == nil {
                let total = rows.compactMap(\.weekly).reduce(0, +)
                Text("Total: \(Self.number(total * 52)) tickets a year")
                    .font(.subheadline.weight(.semibold))
                    .gridCellColumns(3)
            }
        }
    }
}

/// One bar per season, each labelled with its value; the current season is marked.
private struct SeasonBars: View {
    let risk: BlockRisk
    /// Cleaning days a week on this block, to turn per-day rates into per-week ones.
    let daysPerWeek: Int
    let current: Season
    let dark: Bool

    var body: some View {
        let top = max(risk.seasonal.max() ?? 0, 0.1)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Season.allCases, id: \.rawValue) { season in
                let rate = risk.rate(in: season)
                let weekly = risk.weekly(in: season, daysPerWeek: daysPerWeek)
                HStack(spacing: 8) {
                    Text(season.name.capitalized + (season == current ? " (now)" : ""))
                        .font(.subheadline.weight(season == current ? .semibold : .regular))
                        .frame(width: 118, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(RiskLayer.color(level: risk.level(in: season), dark: dark))
                            .frame(width: max(3, proxy.size.width * rate / top))
                    }
                    .frame(height: 14)
                    // Tickets written in that season (13 weeks), so the four add up to the year.
                    Text(TypeBars.number(weekly * 13))
                        .font(.subheadline.monospacedDigit())
                        .frame(width: 46, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(season.name): \(TypeBars.number(weekly * 13)) tickets")
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Five bars, filled up to the block's level.
private struct RiskMeter: View {
    let level: Int
    let dark: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5, id: \.self) { step in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(step <= level ? RiskLayer.color(level: level, dark: dark) : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: 4 + CGFloat(step) * 1.8)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Map key and on/off switch for the ticket-risk layer.
private struct RiskLegend: View {
    @Binding var isOn: Bool
    /// 0 street cleaning, then RiskLayer's other ticket types.
    @Binding var kind: Int
    @Binding var allYear: Bool
    let zoomedOut: Bool
    let dark: Bool

    /// Indexed by kind: street cleaning, the other types, then all of them together.
    private var kindNames: [String] { ["Street cleaning"] + RiskLayer.shared.typeNames + ["All tickets"] }
    private var shownKind: Int { kind < kindNames.count ? kind : 0 }
    private var seasonName: String { Season.of(.now).name }
    private var caption: String {
        let when = allYear ? "all year" : seasonName
        if shownKind == 0 { return "Street cleaning tickets, \(when)" }
        if shownKind == kindNames.count - 1 { return "All tickets a week, \(when)" }
        return "\(kindNames[shownKind]): tickets a week"
    }

    var body: some View {
        Menu {
            Picker("Tickets shown", selection: $kind) {
                Text("All tickets").tag(kindNames.count - 1)
                ForEach(Array(kindNames.dropLast().enumerated()), id: \.offset) { index, name in
                    Text(name).tag(index)
                }
            }
            Picker("Season", selection: $allYear) {
                Text("\(seasonName.capitalized) only").tag(false)
                Text("All year").tag(true)
            }
            Divider()
            Button {
                isOn.toggle()
            } label: {
                Label(isOn ? "Hide lines" : "Show lines", systemImage: isOn ? "eye.slash" : "eye")
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: isOn ? "eye.fill" : "eye.slash")
                        .font(.caption2)
                    Text("Ticket risk")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if isOn {
                    if !RiskLayer.shared.isAvailable {
                        Text("Not available")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            Text("Low").font(.caption2).foregroundStyle(.secondary)
                            ForEach(0..<5, id: \.self) { level in
                                Capsule()
                                    .fill(RiskLayer.color(level: level, dark: dark))
                                    .frame(width: 16, height: RiskLayer.lineWidth(level: level))
                            }
                            Text("High").font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(caption)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if zoomedOut {
                            Text("Average by area. Zoom in for blocks.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                        HStack(spacing: 4) {
                            Capsule()
                                .fill(RiskLayer.color(level: -1, dark: dark))
                                .frame(width: 16, height: RiskLayer.lineWidth(level: -1))
                            Text(shownKind == 0 ? "No data" : "Almost none, or no data")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .accessibilityLabel("Ticket risk: \(kindNames[shownKind]). Choose which tickets the map shows.")
    }
}
