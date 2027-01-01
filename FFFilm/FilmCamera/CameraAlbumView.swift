#if os(iOS)
import SwiftUI

extension CameraProject {
    /// The default project has no stored name, so it follows the app language.
    var albumTitle: String { name ?? AppText.key("camera.album.defaultProject") }
}

extension CameraAlbumPhoto {
    var albumTitle: String { look.name + " · " + position.label }

    /// Down to the second, as on the recovery sheet, so a quick series stays apart.
    var albumTime: String {
        let locale = AppLanguagePreference.shared.language.locale
        return date.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale))
    }

    var albumSpoken: String { [look.name, position.spoken, albumTime].joined(separator: ", ") }
}

enum CameraAlbumText {
    static func photos(_ count: Int) -> String {
        count == 1 ? AppText.key("camera.album.photos.one") : String(format: AppText.key("camera.album.photos"), count)
    }

    static func films(_ count: Int) -> String {
        count == 1 ? AppText.key("camera.album.films.one") : String(format: AppText.key("camera.album.films"), count)
    }

    /// Read beside the deck thumbnail: where new photos go, then what is there.
    static func summary(_ delivery: CameraDelivery) -> String {
        let title = delivery.currentProject.albumTitle
        guard delivery.albumReady else { return title }
        let count = delivery.album.count
        return title + ", " + (count == 0 ? AppText.key("camera.album.noPhotos") : photos(count))
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return AppText.key("camera.album.today") }
        if calendar.isDateInYesterday(date) { return AppText.key("camera.album.yesterday") }
        let locale = AppLanguagePreference.shared.language.locale
        let style: Date.FormatStyle = calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? .dateTime.month().day().weekday() : .dateTime.year().month().day().weekday()
        return date.formatted(style.locale(locale))
    }

    static func switched(to title: String) -> String {
        String(format: AppText.key("camera.album.switched"), title)
    }
}

/// Thumbnails stay cached while a grid scrolls past them and when the album
/// reopens from the deck. NSCache also gives them up under memory pressure.
enum CameraAlbumThumbnails {
    private static let cache: NSCache<NSUUID, CGImage> = {
        let cache = NSCache<NSUUID, CGImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func cached(_ photo: CameraAlbumPhoto) -> CGImage? {
        cache.object(forKey: photo.id as NSUUID)
    }

    static func forget(_ photo: CameraAlbumPhoto) {
        cache.removeObject(forKey: photo.id as NSUUID)
    }

    static func image(_ photo: CameraAlbumPhoto, delivery: CameraDelivery) async -> CGImage? {
        if let hit = cached(photo) { return hit }
        guard let image = await delivery.albumImage(photo, longEdge: 400), !Task.isCancelled else { return nil }
        cache.setObject(image, forKey: photo.id as NSUUID, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// The newest saved photo of the current project, at the lower left as in the
/// system camera. A user can always open the album before preview is ready.
struct CameraAlbumThumbnail: View {
    let delivery: CameraDelivery
    let feed: CameraFeed
    let cameraUnavailable: Bool
    /// A square this size looks as large as the 50 pt discs beside it.
    static let side: CGFloat = 44
    @State private var image: CGImage?
    @State private var shown: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let latest = delivery.album.first
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            Palette.surface
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .id(shown)
                    .transition(.opacity)
            } else {
                Image(systemName: "photo.stack").font(.body.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge).foregroundStyle(Palette.muted)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.line) }
        .frame(width: CameraDiscStyle.size, height: CameraDiscStyle.size)
        .contentShape(Rectangle())
        // Let the first frame reach the display before listing a potentially
        // large project. Opening the album itself always requests it at once.
        .task(id: feed.presented || cameraUnavailable) {
            if feed.presented || cameraUnavailable { await delivery.loadAlbum() }
        }
        .task(id: latest?.id) {
            guard let latest else {
                image = nil
                shown = nil
                return
            }
            // Keep the previous photo until the next has loaded, never an empty square.
            let next = await CameraAlbumThumbnails.image(latest, delivery: delivery)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                image = next
                shown = next == nil ? nil : latest.id
            }
        }
    }
}

/// The photos this app has saved, by project and newest first, read from the
/// delivery's own copies rather than Photos. It needs no live camera, so a tool
/// can host it as well. Place it in a NavigationStack: the project list and
/// the photo pages are pushed onto it.
struct CameraAlbumView: View {
    let delivery: CameraDelivery
    @State private var film: String?
    @State private var viewing: UUID?
    @State private var choosingProject = false
    @State private var creating = false
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct FilmCount: Hashable {
        let look: CameraLook
        let count: Int
    }

    /// The films in this project, most recently used first, with their counts.
    private static func stocks(_ photos: [CameraAlbumPhoto]) -> [FilmCount] {
        // A renamed LUT retains a single chip, using the latest shot's name.
        var order: [CameraLook] = []
        var counts: [String: Int] = [:]
        for photo in photos {
            if counts[photo.look.id] == nil { order.append(photo.look) }
            counts[photo.look.id, default: 0] += 1
        }
        return order.map { FilmCount(look: $0, count: counts[$0.id, default: 0]) }
    }

    var body: some View {
        let project = delivery.album
        let stocks = Self.stocks(project)
        let shown = film == nil ? project : project.filter { $0.look.id == film }
        ScrollView {
            VStack(spacing: 0) {
                CameraProjectHeader(delivery: delivery, filmCount: stocks.count,
                                    choose: { choosingProject = true }, create: { creating = true })
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
                // Photos still being saved are not in the album yet. Say so, and
                // keep the recovery actions for those that need a decision.
                DeliveryNotice(delivery: delivery)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
                content(shown, all: project)
            }
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Within reach of the thumb, like the controls of the camera.
            if stocks.count > 1 { filterBar(stocks, total: project.count) }
        }
        .background(Palette.background)
        .navigationTitle("camera.album")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $viewing) { id in
            CameraAlbumViewer(delivery: delivery, film: film, start: id)
        }
        .navigationDestination(isPresented: $choosingProject) { CameraProjectList(delivery: delivery) }
        .cameraProjectCreation(isPresented: $creating, delivery: delivery)
        .task { await delivery.loadAlbum() }
        // A filter from the previous project would hide the new one's photos.
        .onChange(of: delivery.currentProject.id) { film = nil }
        .onChange(of: stocks.map(\.look.id)) { _, present in
            if let film, !present.contains(film) { self.film = nil }
        }
        .sensoryFeedback(.success, trigger: delivery.currentProject.id)
        .sensoryFeedback(.selection, trigger: film)
        .tint(Palette.text)
        .preferredColorScheme(.dark)
    }

    /// Photos already listed stay in view while a later refresh fails.
    @ViewBuilder private func content(_ photos: [CameraAlbumPhoto], all: [CameraAlbumPhoto]) -> some View {
        if !all.isEmpty {
            grid(photos)
        } else if delivery.albumUnavailable {
            ContentUnavailableView {
                Label("camera.album.unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text("camera.album.unavailableHint")
            } actions: {
                Button("camera.retry") { Task { await delivery.loadAlbum() } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("camera-album-retry")
            }
            .frame(maxWidth: .infinity, minHeight: 300)
            .accessibilityIdentifier("camera-album-unavailable")
        } else if !delivery.albumReady {
            ProgressView { Text("camera.album.loading") }
                .frame(maxWidth: .infinity, minHeight: 240)
                .accessibilityIdentifier("camera-album-loading")
        } else {
            ContentUnavailableView {
                Label("camera.album.empty", systemImage: "photo.stack")
            } description: {
                Text("camera.album.emptyHint")
            }
            .frame(maxWidth: .infinity, minHeight: 300)
            .accessibilityIdentifier("camera-album-empty")
        }
    }

    private struct Day: Identifiable {
        let id: Date
        var photos: [CameraAlbumPhoto]
    }

    /// One section per calendar day, in the order of the list. A day that
    /// returns out of order (a clock change) joins its first section instead
    /// of repeating an identifier.
    private static func days(_ photos: [CameraAlbumPhoto]) -> [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        var index: [Date: Int] = [:]
        for photo in photos {
            let day = calendar.startOfDay(for: photo.date)
            if let existing = index[day] {
                days[existing].photos.append(photo)
            } else {
                index[day] = days.count
                days.append(Day(id: day, photos: [photo]))
            }
        }
        return days
    }

    private func grid(_ photos: [CameraAlbumPhoto]) -> some View {
        // A contact sheet: square crops, hairline gutters, larger at accessibility sizes.
        let columns = [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 160 : 110), spacing: 2)]
        return LazyVGrid(columns: columns, spacing: 2, pinnedViews: [.sectionHeaders]) {
            ForEach(Self.days(photos)) { day in
                Section {
                    ForEach(day.photos) { photo in
                        Button { viewing = photo.id } label: {
                            CameraAlbumCell(photo: photo, delivery: delivery)
                        }
                        .buttonStyle(SpringPressStyle(scale: 0.97))
                        .accessibilityLabel(Text(verbatim: photo.albumSpoken))
                        .accessibilityIdentifier("camera-album-photo")
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: CameraAlbumText.day(day.id)).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(verbatim: CameraAlbumText.photos(day.photos.count))
                            .font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Palette.background)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
        }
    }

    private func filterBar(_ stocks: [FilmCount], total: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(nil, count: total)
                ForEach(stocks, id: \.look.id) { chip($0.look, count: $0.count) }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .background(Palette.background.opacity(0.96))
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("camera.album.filter")
        .accessibilityIdentifier("camera-album-filter")
    }

    private func chip(_ look: CameraLook?, count: Int) -> some View {
        let selected = film == look?.id
        return Button { film = look?.id } label: {
            HStack(spacing: 6) {
                Text(verbatim: look?.name ?? AppText.key("camera.album.all"))
                Text(verbatim: "\(count)").monospacedDigit()
                    .foregroundStyle(selected ? Palette.background.opacity(0.7) : Palette.muted)
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 34)
            .foregroundStyle(selected ? Palette.background : Palette.text)
            .background(selected ? Palette.text : Palette.controlSurface, in: Capsule())
            .animation(reduceMotion ? nil : TouchMotion.select, value: selected)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SpringPressStyle())
        .accessibilityLabel(Text(verbatim: look?.spoken ?? AppText.key("camera.album.all")))
        .accessibilityValue(Text(verbatim: CameraAlbumText.photos(count)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("camera-album-filter-" + (look?.id ?? "all"))
    }
}

/// Keep the project selectable in one tap without pushing the first row
/// down the screen. The picker explains what changes before selection.
private struct CameraProjectHeader: View {
    let delivery: CameraDelivery
    let filmCount: Int
    let choose: () -> Void
    let create: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button(action: choose) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: delivery.currentProject.albumTitle)
                                .font(.title3.weight(.semibold))
                                .lineLimit(2)
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                        }
                        if delivery.albumReady {
                            Text(verbatim: summary).font(.caption.monospacedDigit())
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("camera.album.switchProject")
                .accessibilityValue(Text(verbatim: CameraAlbumText.summary(delivery)))
                .accessibilityHint("camera.album.receives")
                .accessibilityIdentifier("camera-album-switch-project")
                Button(action: create) {
                    ViewThatFits(in: .horizontal) {
                        Label("camera.album.newProject", systemImage: "plus")
                            .fixedSize().padding(.horizontal, 14)
                        Image(systemName: "folder.badge.plus").dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .frame(width: 44, height: 44)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Palette.controlSurface, in: Capsule())
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("camera.album.newProject")
                .accessibilityIdentifier("camera-album-new-project")
            }
            .buttonStyle(SpringPressStyle(scale: 0.97))
            .disabled(!delivery.canChangeProject)
            if delivery.reserving || delivery.waitingForStorage {
                Text("camera.album.locked").font(.caption).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summary: String {
        guard !delivery.album.isEmpty else { return AppText.key("camera.album.noPhotos") }
        return CameraAlbumText.photos(delivery.album.count) + " · " + CameraAlbumText.films(filmCount)
    }
}

private struct CameraAlbumCell: View {
    let photo: CameraAlbumPhoto
    let delivery: CameraDelivery
    @State private var image: CGImage?
    @State private var failed = false
    @State private var visible = true

    private struct Load: Equatable {
        let photo: UUID
        let visible: Bool
    }

    var body: some View {
        Rectangle().fill(Palette.surface)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: "film").foregroundStyle(Palette.mutedDeep)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            // Runs again when the cell scrolls back, which need not make it
            // reappear: a lazy grid keeps nearby cells alive.
            .task(id: Load(photo: photo.id, visible: visible)) {
                guard visible, image == nil else { return }
                let loaded = await CameraAlbumThumbnails.image(photo, delivery: delivery)
                guard !Task.isCancelled else { return }
                image = loaded
                failed = image == nil
            }
            // A lazy grid can keep the state of every cell it has created. Let
            // go of pixels scrolled fully out of view; returning from a photo
            // page keeps them, since that changes no scroll visibility.
            .onScrollVisibilityChange(threshold: 0.01) { now in
                visible = now
                if !now { image = nil }
            }
    }
}
#endif
