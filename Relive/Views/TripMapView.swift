import SwiftUI
import MapKit

/// The trip as pins in time order, joined by a path, one day at a time or all at once.
struct TripMapView: View {
    let trip: Trip
    let stops: [Stop]
    @Environment(TripStore.self) private var store
    /// `nil` shows the whole trip.
    @State private var day: Int?
    @State private var position: MapCameraPosition = .automatic
    @State private var openStop: Stop?
    /// How wide the map currently is, in km. `nil` until the map reports its first frame.
    @State private var viewWidthKm: Double?

    private var days: [Int] {
        Array(Set(stops.map(dayOf))).sorted()
    }

    private var visible: [Stop] {
        guard let day else { return stops }
        return stops.filter { dayOf($0) == day }
    }

    /// The stop's day, with photos added from before the trip as 0 and after it as the last day + 1.
    private func dayOf(_ stop: Stop) -> Int {
        min(max(trip.dayNumber(for: stop.start), 0), trip.dayNumber(for: trip.endDate) + 1)
    }

    /// Stops close together at this zoom, merged into one pin. Before the map has reported its
    /// size, the width of the trip itself stands in for it, which is what the map shows first.
    private var groups: [StopGroup] {
        let width = viewWidthKm ?? Self.extentKm(of: visible)
        return MapClusterer.groups(visible, mergeKm: width * MapClusterer.mergeShareOfView)
    }

    var body: some View {
        if stops.isEmpty {
            ContentUnavailableView(
                "Nothing on the map yet",
                systemImage: "map",
                description: Text("Photos that have a location show up here as stops.")
            )
            .frame(maxHeight: .infinity)
        } else {
            Map(position: $position) {
                let groups = groups
                let path = MapClusterer.path(through: groups, stops: visible)
                if path.count > 1 {
                    // Joins the photographed stops in time order. It is not a recorded GPS track.
                    MapPolyline(coordinates: path.map(\.coordinate))
                        .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [1, 6]))
                }
                ForEach(groups) { group in
                    Annotation(title(for: group), coordinate: group.coordinate) {
                        Button {
                            open(group)
                        } label: {
                            if group.isSingle {
                                StopPin(label: "\(group.id + 1)", photoCount: group.photoCount)
                            } else {
                                StopPin(label: Self.numbers(group), photoCount: group.photoCount, stacked: true)
                            }
                        }
                    }
                }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                let region = context.region
                viewWidthKm = region.span.longitudeDelta * 111.32 * cos(region.center.latitude * .pi / 180)
            }
            .safeAreaInset(edge: .top) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        dayChip("Whole trip", value: nil)
                        ForEach(days, id: \.self) { day in
                            let last = trip.dayNumber(for: trip.endDate)
                            dayChip(day == 0 ? "Before" : day > last ? "After" : "Day \(day)", value: day)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }
            }
            .sheet(item: $openStop) { stop in
                StopSheet(trip: trip, stop: stop, name: store.placeNames[stop.nameKey])
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func dayChip(_ title: String, value: Int?) -> some View {
        // Tapping a chip also re-frames its stops, so it doubles as "show everything again".
        Pill(title: title, isOn: day == value, raised: true) {
            day = value
            withAnimation { position = .automatic }
        }
    }

    /// A single stop opens its photos; a group zooms in until its stops come apart.
    private func open(_ group: StopGroup) {
        if group.isSingle {
            openStop = visible[group.id]
            return
        }
        let points = group.stopIndexes.map { MKMapPoint(visible[$0].coordinate) }
        var rect = points.dropFirst().reduce(MKMapRect(origin: points[0], size: MKMapSize(width: 0, height: 0))) {
            $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 0, height: 0)))
        }
        // Room around the edges so the outer pins aren't cut off.
        rect = rect.insetBy(dx: -rect.width * 0.3 - 300, dy: -rect.height * 0.3 - 300)
        withAnimation { position = .rect(rect) }
    }

    /// A stop's own name; for a group, the city most of its stops are in.
    private func title(for group: StopGroup) -> String {
        let names = group.stopIndexes.compactMap { store.placeNames[visible[$0].nameKey] }
        if group.isSingle { return names.first?.spot ?? "" }
        let cities = names.compactMap(\.city)
        return Dictionary(grouping: cities, by: { $0 }).max { $0.value.count < $1.value.count }?.key ?? ""
    }

    /// The stop numbers a group covers: "2–5" when they run in a row, otherwise "2 +3".
    private static func numbers(_ group: StopGroup) -> String {
        let first = group.stopIndexes[0] + 1, last = group.stopIndexes[group.stopIndexes.count - 1] + 1
        if last - first + 1 == group.stopIndexes.count { return "\(first)–\(last)" }
        return "\(first) +\(group.stopIndexes.count - 1)"
    }

    /// The widest distance across the stops, standing in for the map's width before it's drawn.
    private static func extentKm(of stops: [Stop]) -> Double {
        guard !stops.isEmpty else { return 0 }
        let lats = stops.map(\.latitude), lons = stops.map(\.longitude)
        return Geo.distanceKm(lats.min()!, lons.min()!, lats.max()!, lons.max()!) * 1.3
    }
}

extension StopGroup {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// A numbered stop, or several merged at this zoom (stacked, with their number range).
/// The canary tag is how many photos were taken there.
private struct StopPin: View {
    let label: String
    let photoCount: Int
    var stacked = false

    var body: some View {
        Text(label)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.thermal)
            .padding(.horizontal, stacked ? 9 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .background(Theme.ink, in: Capsule())
            .overlay(Capsule().stroke(Theme.thermal, lineWidth: 2))
            // A second outline behind reads as more than one stop.
            .background {
                if stacked {
                    Capsule().fill(Theme.ink).overlay(Capsule().stroke(Theme.thermal, lineWidth: 2)).offset(x: 3, y: 3)
                }
            }
            .overlay(alignment: .topTrailing) {
                Text("\(photoCount)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Theme.canary, in: Capsule())
                    .offset(x: 11, y: -7)
            }
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// One stop's photos, with a switcher to see it through each person's camera.
struct StopSheet: View {
    let trip: Trip
    let stop: Stop
    let name: PlaceName?
    /// `nil` shows everyone's photos.
    @State private var ownerID: UUID?
    @State private var viewing: TripPhoto?

    private var owners: [Member] {
        trip.members.filter { member in stop.photos.contains { $0.ownerID == member.id } }
    }

    private var shown: [TripPhoto] {
        guard let ownerID else { return stop.photos }
        return stop.photos.filter { $0.ownerID == ownerID }
    }

    private var subtitle: String {
        let when = "Day \(trip.dayNumber(for: stop.start)), \(trip.timeRangeText(for: stop))"
        guard let city = name?.city else { return when }
        return "\(city). \(when)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(name?.spot ?? "Unnamed stop")
                        .font(Theme.title(30))
                        .tracking(-0.7)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ownerChip("Everyone", count: stop.photos.count, member: nil)
                        ForEach(owners) { member in
                            ownerChip(
                                member.firstName,
                                count: stop.photos.filter { $0.ownerID == member.id }.count,
                                member: member
                            )
                        }
                    }
                    .padding(.horizontal)
                }

                PhotoGrid(photos: shown, trip: trip, onTap: { viewing = $0 }) { _ in EmptyView() }
            }
            .padding(.top, 24)
        }
        .sheet(item: $viewing) { PhotoViewer(photos: shown, startingAt: $0, trip: trip) }
    }

    private func ownerChip(_ title: String, count: Int, member: Member?) -> some View {
        let isOn = ownerID == member?.id
        return Button {
            ownerID = member?.id
        } label: {
            HStack(spacing: 6) {
                if let member { Avatar(member: member, size: 20) }
                Text(title).fontWeight(.semibold)
                Text("\(count)").opacity(0.6)
            }
            .font(.subheadline)
            .foregroundStyle(isOn ? Theme.thermal : Color.primary)
            .padding(.leading, member == nil ? 14 : 8)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background(isOn ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(Color(.secondarySystemFill)), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
