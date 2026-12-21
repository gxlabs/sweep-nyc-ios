import SwiftUI

struct TicketsView: View {
    @Environment(AppStore.self) private var store
    @State private var showAdd = false
    @State private var loading = false
    @State private var errorMessage: String?

    private var totalDue: Double { store.tickets.reduce(0) { $0 + $1.amountDue } }
    private var openTows: [TowCase] { store.towCases.filter(\.isOpen) }

    var body: some View {
        NavigationStack {
            Group {
                if store.plates.isEmpty {
                    ContentUnavailableView {
                        Label("Watch a plate", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("Add your license plate and Sweep NYC will tell you when the city records a new ticket, boot or tow.")
                    } actions: {
                        Button("Add a plate") { showAdd = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Tickets")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add plate", systemImage: "plus") { showAdd = true }
                }
            }
            .sheet(isPresented: $showAdd) {
                AddPlateView { await refresh() }
                    .presentationDetents([.medium])
            }
            .task {
                if !store.plates.isEmpty, store.ticketsCheckedAt.map({ $0.timeIntervalSinceNow < -900 }) ?? true {
                    await refresh()
                }
            }
        }
    }

    private var list: some View {
        List {
            Section {
                LabeledContent("Amount due") {
                    Text(AppStore.money(totalDue))
                        .font(.title3.bold())
                        .foregroundStyle(totalDue > 0 ? .red : .green)
                }
                if totalDue > 0 {
                    Link(destination: TicketService.payURL) {
                        Label("Pay on the city's site", systemImage: "creditcard")
                    }
                }
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if let checked = store.ticketsCheckedAt {
                    Text("Checked \(checked.formatted(.relative(presentation: .named))). New tickets can take a few days to show up in city records.")
                }
            }

            if !openTows.isEmpty {
                Section("Boot and tow") {
                    ForEach(openTows) { tow in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(tow.towed ? "\(tow.plate) was towed" : "\(tow.plate) was booted", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline)
                                .foregroundStyle(.red)
                            Text("\(tow.status) · \(AppStore.money(tow.amountOwed)) owed")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            ForEach(store.plates) { plate in
                Section {
                    let tickets = store.tickets.filter { $0.plate == plate.number && $0.state == plate.state }
                    if tickets.isEmpty {
                        Text(loading ? "Checking…" : "No tickets on record.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(tickets) { ticket in
                        TicketRow(ticket: ticket)
                    }
                } header: {
                    HStack {
                        Text("\(plate.number) · \(plate.state)")
                        Spacer()
                        Button("Remove", role: .destructive) { store.removePlate(plate) }
                            .font(.caption)
                    }
                }
            }
        }
        .refreshable { await refresh() }
        .overlay(alignment: .top) {
            if loading { ProgressView().padding(.top, 8) }
        }
    }

    private func refresh() async {
        loading = true
        // A first lookup is a baseline, so nothing is announced; later ones announce new tickets.
        errorMessage = await store.refreshTickets(notify: false)
        loading = false
    }
}

private struct TicketRow: View {
    let ticket: Ticket

    var body: some View {
        let row = HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ticket.violation)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text([ticket.issueDate.map(NYC.dayText) ?? ticket.issueDateText, ticket.county, ticket.status]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(ticket.amountDue > 0 ? AppStore.money(ticket.amountDue) : "Paid")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ticket.amountDue > 0 ? .red : .secondary)
                if ticket.amountDue > 0, ticket.amountDue != ticket.fine {
                    Text("fine \(AppStore.money(ticket.fine))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            row
            if ticket.amountDue > 0 {
                Text("Summons \(ticket.summons)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                if ticket.amountDue > 0 {
                    Link("Pay", destination: TicketService.payURL)
                        .buttonStyle(.borderedProminent)
                    Link("Dispute", destination: TicketService.disputeURL)
                        .buttonStyle(.bordered)
                }
                if let url = ticket.imageURL {
                    Link("View ticket", destination: url)
                        .buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
        }
    }
}

private struct AddPlateView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var state = "NY"
    let added: () async -> Void

    private static let states = [
        "NY", "NJ", "CT", "PA", "MA", "FL", "AL", "AK", "AZ", "AR", "CA", "CO", "DE", "DC", "GA", "HI", "ID", "IL",
        "IN", "IA", "KS", "KY", "LA", "ME", "MD", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NM", "NC", "ND",
        "OH", "OK", "OR", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY",
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Plate number", text: $number)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.title3.monospaced())
                    Picker("State", selection: $state) {
                        ForEach(Self.states, id: \.self) { Text($0) }
                    }
                } footer: {
                    Text("Your plate is sent to NYC Open Data to look up tickets. It isn't stored anywhere else.")
                }
            }
            .navigationTitle("Add a plate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addPlate(number: number, state: state)
                        dismiss()
                        Task {
                            await Notifier.requestPermission()
                            await added()
                        }
                    }
                    .disabled(TicketService.normalize(number).count < 2)
                }
            }
        }
    }
}
