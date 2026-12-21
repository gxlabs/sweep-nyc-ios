import SwiftUI

/// Upcoming street cleaning days for one block side, with a way to put them in the calendar.
struct ScheduleView: View {
    let option: CurbOption
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var calendarYears: [Int] { SuspensionCalendar.subscribableYears }

    private var occurrences: [CleaningOccurrence] {
        Schedule.occurrences(for: option.rule, after: .now, suspensions: store.suspensions, count: 10)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(occurrences, id: \.start) { occurrence in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(NYC.formatter("EEEE, MMM d").string(from: occurrence.start))
                                    .strikethrough(occurrence.isSuspended)
                                    .foregroundStyle(occurrence.isSuspended ? .secondary : .primary)
                                if let reason = occurrence.suspendedReason {
                                    Text("Suspended: \(reason)")
                                        .font(.footnote)
                                        .foregroundStyle(.green)
                                }
                            }
                            Spacer()
                            Text("\(NYC.timeText(occurrence.start)) – \(NYC.timeText(occurrence.end))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .strikethrough(occurrence.isSuspended)
                        }
                    }
                } header: {
                    Text("\(option.street), \(option.sideText.lowercased())")
                } footer: {
                    Text("Suspensions come from the city's alternate side parking calendar and can change at short notice.")
                }

                Section {
                    ForEach(calendarYears, id: \.self) { year in
                        Button {
                            openURL(SuspensionCalendar.subscribeURL(year: year))
                        } label: {
                            Label("Add \(String(year)) suspensions to Calendar", systemImage: "calendar.badge.plus")
                        }
                    }
                } footer: {
                    Text("Subscribes your Calendar app to the city's alternate side parking suspension calendar. It isn't tied to this block or to where you parked.")
                }
            }
            .navigationTitle("Cleaning schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
