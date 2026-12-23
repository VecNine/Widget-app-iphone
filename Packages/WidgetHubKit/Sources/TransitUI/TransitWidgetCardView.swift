import SwiftUI
import TransitDomain

/// Shared widget departure board card rendered identically in both the Main App live preview
/// and the WidgetKit `.systemMedium` extension.
///
/// Layout per stop row:
/// - Left: concise stop label + transport mode icon + direction hint.
/// - Right: 2–3 nearest upcoming departures in arrival order, with countdown minutes
///   (+ a red live dot when data comes from GTFS-RT) stacked above the line badge.
public struct TransitWidgetCardView<RefreshAccessory: View>: View {
    public let isModuleActive: Bool
    public let boards: [StopDepartureBoard]
    public let referenceDate: Date
    public let maxDeparturesPerStop: Int
    private let refreshAccessory: RefreshAccessory

    public init(
        isModuleActive: Bool,
        boards: [StopDepartureBoard],
        referenceDate: Date,
        maxDeparturesPerStop: Int = 3,
        @ViewBuilder refreshAccessory: () -> RefreshAccessory
    ) {
        self.isModuleActive = isModuleActive
        self.boards = boards
        self.referenceDate = referenceDate
        self.maxDeparturesPerStop = maxDeparturesPerStop
        self.refreshAccessory = refreshAccessory()
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            if isModuleActive && !boards.isEmpty {
                refreshAccessory
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !isModuleActive {
            emptyState(
                icon: "pause.circle",
                title: "Moduł „Przystanki” wyłączony",
                subtitle: "Włącz go w aplikacji WidgetNineHub."
            )
        } else if boards.isEmpty {
            emptyState(
                icon: "bus.fill",
                title: "Brak wybranych przystanków",
                subtitle: "Wybierz do 2 przystanków w panelu „Przystanki”."
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(boards.prefix(2).enumerated()), id: \.element.id) { index, board in
                    if index > 0 {
                        Divider()
                            .padding(.vertical, 6)
                    }
                    TransitStopRowView(
                        board: board,
                        referenceDate: referenceDate,
                        maxDepartures: maxDeparturesPerStop,
                        reserveTrailingSpaceForRefresh: RefreshAccessory.self != EmptyView.self
                    )
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func emptyState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
    }
}

public extension TransitWidgetCardView where RefreshAccessory == EmptyView {
    init(
        isModuleActive: Bool,
        boards: [StopDepartureBoard],
        referenceDate: Date,
        maxDeparturesPerStop: Int = 3
    ) {
        self.init(
            isModuleActive: isModuleActive,
            boards: boards,
            referenceDate: referenceDate,
            maxDeparturesPerStop: maxDeparturesPerStop
        ) {
            EmptyView()
        }
    }
}

/// Single stop row: short label on the left, up to 3 departures on the right.
private struct TransitStopRowView: View {
    let board: StopDepartureBoard
    let referenceDate: Date
    let maxDepartures: Int
    let reserveTrailingSpaceForRefresh: Bool

    var body: some View {
        let upcoming = board.upcomingDepartures(at: referenceDate, limit: maxDepartures)

        HStack(alignment: .center, spacing: 8) {
            // Left: short stop name + subtle transport mode & direction
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: board.slot.transportMode.systemImage)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(modeTint)
                    Text(board.slot.widgetLabel)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                if !board.slot.directionHint.isEmpty {
                    Text(board.slot.directionHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(minWidth: 72, maxWidth: .infinity, alignment: .leading)

            // Right: upcoming departures (minutes + live red dot ABOVE bus/tram number)
            Group {
                if board.slot.activeLines.isEmpty {
                    Text("Wybierz linie")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if upcoming.isEmpty {
                    Text("Brak kursów")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        ForEach(upcoming) { departure in
                            DepartureColumnView(
                                departure: departure,
                                referenceDate: referenceDate
                            )
                        }
                    }
                }
            }
            .layoutPriority(1)
            .padding(.trailing, reserveTrailingSpaceForRefresh ? 20 : 0)
        }
    }

    private var modeTint: Color {
        board.slot.transportMode == .tram ? .blue : .indigo
    }
}

/// One departure column: countdown minutes (+ red dot when LIVE) stacked above a uniform line badge.
private struct DepartureColumnView: View {
    let departure: TransitDeparture
    let referenceDate: Date

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 2.5) {
                if departure.isLive {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 5.5, height: 5.5)
                        .accessibilityLabel("Dane na żywo")
                }
                Text(departure.countdownLabel(from: referenceDate))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(departure.isLive ? .primary : .secondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Text(departure.lineCode)
                .font(.system(size: 12, weight: .heavy).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 42, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(badgeColor)
                )
        }
        .frame(width: 48)
        .accessibilityElement(children: .combine)
    }

    private var badgeColor: Color {
        departure.transportMode == .tram ? Color.blue : Color.indigo
    }
}
