import SwiftUI
import Photos
import PhotosUI

struct TripDetailView: View {
    let tripID: UUID
    @Environment(TripStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.album
    @State private var scan = ScanResult()
    @State private var access = PhotoScanner.status
    @State private var reviewing = false
    @State private var editing = false
    /// Set when you left or deleted the trip in the edit sheet; done once the sheet closes.
    @State private var pendingExit: EditTripView.Exit?
    /// The trip as last seen, so the screen still has something to show while it closes
    /// after the trip is left or deleted.
    @State private var lastSeen: Trip?
    /// Photos just picked from the library with the + button, waiting to be added.
    @State private var picked: [PhotosPickerItem] = []

    enum Tab: String, CaseIterable {
        case album = "Album"
        case map = "Map"
        case recap = "Recap"
    }

    var body: some View {
        if let trip = store.trip(tripID) ?? lastSeen, let me = store.me {
            let stops = StopClusterer.stops(from: trip.photos)
            // Someone else's shared trip is view-only: nothing of yours is scanned or added.
            let sharer = store.sharer(of: trip)
            // Photos you already reviewed and skipped don't count as new.
            let newCount = scan.all.filter { !trip.skipped.contains($0.ref) }.count
            VStack(spacing: 0) {
                TripHero(trip: trip)

                HStack(spacing: 8) {
                    ForEach(Tab.allCases, id: \.self) { option in
                        Pill(title: option.rawValue, isOn: tab == option) { tab = option }
                    }
                    Spacer(minLength: 0)
                    // Only the owner edits; everyone else sees the info read-only, and can leave.
                    TripInfoButton(canEdit: store.isOwner(of: trip)) { editing = true }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)

                if sharer == nil {
                    notice(for: trip, newCount: newCount)
                }

                switch tab {
                case .album:
                    AlbumView(trip: trip, sharer: sharer) {
                        await refresh(trip, me: me, sharer: sharer)
                    }
                case .map: TripMapView(trip: trip, stops: stops)
                case .recap: RecapView(trip: trip, stops: stops)
                }
            }
            // The hero runs up under the status and navigation bars, so the tabs sit right below it.
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .bottomTrailing) {
                // Add any photo from your library, whatever its date or place, on any trip (yours,
                // shared with you, over or not). Album tab only, so it doesn't sit over the map.
                if tab == .album {
                    PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                        AddPhotosLabel()
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Add photos from your library")
                    .padding(20)
                }
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                Task { await addPicked(items, to: trip, me: me) }
            }
            .onChange(of: store.trip(tripID), initial: true) { _, live in
                if let live { lastSeen = live }
            }
            .background(Theme.paper)
            // The hero's title stands in for the navigation title; the bar floats over the photo.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            // White bar buttons over the dark photo.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if !scan.all.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Review my photos", systemImage: "photo.badge.plus") { reviewing = true }
                            .tint(.white)
                    }
                }
                if sharer == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: "Join \"\(trip.name)\" on \(AppInfo.name): \(trip.inviteURL.absoluteString)\nOr enter the code \(trip.inviteCode) in the app.") {
                            Label("Invite", systemImage: "person.badge.plus")
                        }
                        .tint(.white)
                    }
                }
            }
            // Catch-up scan: when the trip opens, when the app comes back to the
            // foreground, and after photos are added.
            .task(id: "\(scenePhase)-\(trip.photos.count)") {
                guard scenePhase == .active, sharer == nil else { return }
                access = PhotoScanner.status
                scan = await PhotoScanner.scan(trip: trip, me: me)
            }
            // Friends' latest photos, whenever the trip opens or the app comes back.
            .task(id: scenePhase) {
                guard scenePhase == .active, sharer == nil else { return }
                await store.refresh(tripID: trip.id)
            }
            .task(id: stops.map(\.nameKey)) {
                await store.resolveNames(for: stops)
            }
            .sheet(isPresented: $editing, onDismiss: finishExit) {
                EditTripView(trip: trip) { pendingExit = $0 }
            }
            .sheet(isPresented: $reviewing) {
                ReviewPhotosView(trip: trip, scan: scan) { added, skipped in
                    store.finishReview(tripID: trip.id, added: added, skipped: skipped)
                    scan = ScanResult()
                }
            }
        } else {
            ContentUnavailableView("Trip not found", systemImage: "questionmark.folder")
        }
    }

    @ViewBuilder
    private func notice(for trip: Trip, newCount: Int) -> some View {
        let waiting = store.pendingUploads(in: trip.id)
        if waiting > 0 && store.uploading > 0 {
            NoticeSlip(
                text: waiting == 1
                    ? "Uploading 1 photo to the shared album…"
                    : "Uploading \(waiting) photos to the shared album…",
                action: nil
            ) {}
        } else if waiting > 0 {
            NoticeSlip(
                text: store.syncProblem
                    ?? (waiting == 1
                        ? "1 photo hasn't reached the shared album yet."
                        : "\(waiting) photos haven't reached the shared album yet."),
                action: "Retry"
            ) { Task { await store.uploadPending() } }
        } else if newCount > 0 {
            NoticeSlip(
                text: newCount == 1
                    ? "1 new photo of yours matches this trip."
                    : "\(newCount) new photos of yours match this trip.",
                action: "Review"
            ) { reviewing = true }
        } else if !trip.isDemo {
            switch access {
            case .notDetermined:
                NoticeSlip(
                    text: "Let \(AppInfo.name) look through your photos for this trip. Nothing is added until you review it.",
                    action: "Allow"
                ) {
                    Task {
                        access = await PhotoScanner.requestAccess()
                        if let trip = store.trip(tripID) ?? lastSeen, let me = store.me {
                            scan = await PhotoScanner.scan(trip: trip, me: me)
                        }
                    }
                }
            case .denied, .restricted:
                NoticeSlip(
                    text: "Photo access is off, so your trip photos can't be found.",
                    action: "Open Settings"
                ) { openSettings() }
            case .limited:
                NoticeSlip(
                    text: "\(AppInfo.name) can only see the photos you picked. Allow all photos to catch new ones.",
                    action: "Open Settings"
                ) { openSettings() }
            default:
                EmptyView()
            }
        }
    }

    /// Pull to refresh: friends' latest photos, then your camera roll again.
    private func refresh(_ trip: Trip, me: Member, sharer: Member?) async {
        guard sharer == nil else { return }
        await store.refresh(tripID: trip.id)
        access = PhotoScanner.status
        if let live = store.trip(tripID) {
            scan = await PhotoScanner.scan(trip: live, me: me)
        }
    }

    /// Adds photos picked with the + button. They skip review: you chose each one.
    private func addPicked(_ items: [PhotosPickerItem], to trip: Trip, me: Member) async {
        picked = []
        // Reading a photo's time and place needs library access, even for picked photos.
        if PhotoScanner.status == .notDetermined {
            access = await PhotoScanner.requestAccess()
        }
        let ids = items.compactMap(\.itemIdentifier)
        let result = PhotoScanner.picked(ids, trip: store.trip(tripID) ?? trip, ownerID: me.id)
        if !result.photos.isEmpty {
            store.finishReview(tripID: trip.id, added: result.photos, skipped: [])
        }
        if result.unreadable > 0 {
            store.actionProblem = result.unreadable == 1
                ? "1 photo couldn't be added because \(AppInfo.name) can't see it. Allow access to all photos in Settings, then try again."
                : "\(result.unreadable) photos couldn't be added because \(AppInfo.name) can't see them. Allow access to all photos in Settings, then try again."
        }
    }

    /// Leaves or deletes the trip after the edit sheet has closed, then goes back home.
    private func finishExit() {
        guard let exit = pendingExit else { return }
        pendingExit = nil
        Task {
            let done: Bool
            switch exit {
            case .left: done = await store.leaveTrip(tripID)
            case .deleted: done = await store.deleteTrip(tripID)
            }
            if done { dismiss() }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The top of a trip: its cover edge to edge, under the navigation bar, with its name big
/// across the bottom. Long names wrap, then shrink, rather than being cut off.
private struct TripHero: View {
    let trip: Trip

    var body: some View {
        Color.black
            .frame(height: 270)
            .overlay { TripCover(trip: trip) }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.35), location: 0),
                        .init(color: .clear, location: 0.3),
                        .init(color: .clear, location: 0.45),
                        .init(color: .black.opacity(0.6), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    Text(trip.name)
                        .font(Theme.title(44))
                        .tracking(-1.2)
                        .lineLimit(3)
                        .minimumScaleFactor(0.5)
                    Text(trip.placesText)
                        .font(Theme.title(24))
                        .tracking(-0.5)
                        .lineLimit(1)
                        .opacity(0.65)
                    Text(trip.dateRangeText)
                        .font(.footnote.weight(.medium))
                        .opacity(0.8)
                        .padding(.top, 4)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.top, 100)
                .padding(.bottom, 22)
            }
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous))
    }
}

/// The small round button beside the tabs that opens the trip's info, editable or not.
private struct TripInfoButton: View {
    var canEdit: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: canEdit ? "pencil" : "info")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 38, height: 38)
                .background(Theme.card, in: Circle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(canEdit ? "Edit trip info" : "Trip info")
    }
}

/// The round + in the bottom-right corner.
private struct AddPhotosLabel: View {
    var body: some View {
        Image(systemName: "plus")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(Theme.ink, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

/// A full-width canary slip for the one thing that needs your attention on a trip.
private struct NoticeSlip: View {
    let text: String
    /// The button's label. `nil` shows the slip with no button, for something that is just in progress.
    let action: String?
    var perform: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action {
                Button {
                    perform()
                } label: {
                    Text(action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Theme.ink, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

/// The shared album: every pooled photo, grouped by day of the trip.
struct AlbumView: View {
    let trip: Trip
    /// Set when this is someone else's trip that they shared with you.
    var sharer: Member?
    /// Pull to refresh.
    var onRefresh: () async -> Void = {}
    @Environment(TripStore.self) private var store
    @State private var viewing: TripPhoto?
    /// A person picked from the fanned-out circles: only their photos show.
    @State private var person: UUID?
    /// The circles are fanned out; the invite code shrinks to a small circle to make room.
    @State private var fanned = false
    /// Briefly true after the invite code is copied, to say so.
    @State private var copied = false

    private var shown: [TripPhoto] {
        guard let person else { return trip.photos }
        return trip.photos.filter { $0.ownerID == person }
    }

    private var days: [(day: Int, photos: [TripPhoto])] {
        // Everything before the trip is one group (day 0), everything after it another.
        let last = trip.dayNumber(for: trip.endDate)
        return Dictionary(grouping: shown) { min(max(trip.dayNumber(for: $0.takenAt), 0), last + 1) }
            .map { (day: $0.key, photos: $0.value.sorted { $0.takenAt < $1.takenAt }) }
            .sorted { $0.day < $1.day }
    }

    /// Photos added by hand can fall outside the trip's dates.
    private func dayTitle(_ day: Int) -> String {
        if day < 1 { return "Before the trip" }
        if day > trip.dayNumber(for: trip.endDate) { return "After the trip" }
        return "Day \(day)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 10) {
                    PeopleFan(members: trip.members, selected: $person, open: $fanned)
                    Spacer(minLength: 8)
                    if let sharer {
                        if !fanned {
                            Text("Shared by \(sharer.firstName)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    } else {
                        // Slides down to a small circle while the people are fanned out; tap it
                        // to fold them back up and see the code.
                        Button {
                            if fanned {
                                fanned = false
                                person = nil
                            } else {
                                UIPasteboard.general.string = trip.inviteCode
                                copied = true
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if fanned {
                                    Image(systemName: "envelope.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(width: 24, height: 24)
                                } else {
                                    if copied {
                                        Label("Copied", systemImage: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                    } else {
                                        Text("Invite code")
                                            .font(.caption)
                                            .opacity(0.55)
                                        Text(trip.inviteCode)
                                            .font(.subheadline.weight(.semibold))
                                            .tracking(1)
                                    }
                                }
                            }
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, fanned ? 8 : 14)
                            .padding(.vertical, 8)
                            .background(Theme.card, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(fanned ? "Show invite code" : "Copy invite code \(trip.inviteCode)")
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                .animation(.smooth(duration: 0.3), value: fanned)
                .padding(.horizontal)

                if let who = person.flatMap(trip.member) {
                    let mine = who.id == store.me?.id
                    Text(mine ? "Your photos · \(shown.count)" : "\(who.name)'s photos · \(shown.count)")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal)
                }

                if let who = person.flatMap(trip.member), shown.isEmpty {
                    ContentUnavailableView(
                        who.id == store.me?.id ? "Nothing from you yet" : "Nothing from \(who.name) yet",
                        systemImage: "person.crop.rectangle.stack",
                        description: Text("Photos added to this trip will show up here.")
                    )
                    .padding(.top, 40)
                } else if trip.photos.isEmpty {
                    ContentUnavailableView(
                        "No photos yet",
                        systemImage: "photo.on.rectangle",
                        description: Text("Tap + to add photos from your library. Friends' photos show up here too.")
                    )
                    .padding(.top, 40)
                }

                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(dayTitle(group.day))
                                .font(Theme.title(26))
                                .tracking(-0.6)
                            Spacer()
                            Text(trip.text(group.photos[0].takenAt, .dateTime.weekday(.wide).month().day()))
                                .font(.subheadline)
                                .opacity(0.55)
                        }
                        .padding(.horizontal)
                        PhotoGrid(photos: group.photos, trip: trip, onTap: { viewing = $0 }) { photo in
                            if let owner = trip.member(photo.ownerID) {
                                Avatar(member: owner, size: 22)
                                    .padding(5)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable { await onRefresh() }
        // Room for the + button in the bottom-right corner.
        .contentMargins(.bottom, 80, for: .scrollContent)
        .sheet(item: $viewing) { PhotoViewer(photos: days.flatMap(\.photos), startingAt: $0, trip: trip) }
        // If the picked person leaves the trip, go back to everyone.
        .onChange(of: trip.members) { _, members in
            if let person, !members.contains(where: { $0.id == person }) { self.person = nil }
        }
    }
}
