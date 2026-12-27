import SwiftUI

struct LibraryView: View {
    @State private var library = Library.shared
    @State private var section = 0
    var body: some View {
        let items = (section == 0 ? library.saved : library.history).map(\.meta)
        ScrollView {
            Picker("Show", selection: $section) { Text("Saved").tag(0); Text("Watched").tag(1) }
                .pickerStyle(.segmented).padding(.horizontal)
            if items.isEmpty {
                Message(title: section == 0 ? "Nothing saved" : "Nothing watched", icon: "bookmark",
                        text: section == 0 ? "Titles you add to your library show up here." : "Titles you play show up here.")
                    .padding(.top, 60)
            }
            PosterGrid(items: items)
        }
        .backdrop()
        .navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
        .toolbar { NavigationLink(value: Route.calendar) { Label("Calendar", systemImage: "calendar") } }
        .refreshable { try? await StremioAccount.shared.sync(force: true); await HarborSync.shared.sync(force: true) }
    }
}

struct CalendarView: View {
    struct Item: Identifiable { var meta: Meta; var video: Video; var date: Date; var id: String { video.id } }
    @State private var days: [(day: Date, items: [Item])] = []
    @State private var isLoading = true

    var body: some View {
        List {
            ForEach(days, id: \.day) { d in
                Section(d.day.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                    ForEach(d.items) { i in
                        NavigationLink(value: i.meta) {
                            HStack(spacing: 12) {
                                RemoteImage(i.meta.poster, side: 66).frame(width: 44, height: 66).clipShape(.rect(cornerRadius: Theme.radius(6)))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(i.meta.name).font(.subheadline.weight(.semibold))
                                    Text([i.video.code, i.video.title].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                        .listRowBackground(Theme.surface)
                    }
                }
            }
        }
        .harborList()
        .overlay {
            if isLoading { ProgressView() }
            else if days.isEmpty { Message(title: "Nothing coming up", icon: "calendar", text: "New episodes of shows in your library appear here.") }
        }
        .navigationTitle("Calendar").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        let ids = Library.shared.entries.values.filter { $0.type != "movie" && $0.id.hasPrefix("tt") && ($0.saved || $0.lastWatched != nil) }.map(\.id).sorted()
        var metas: [Meta] = []
        for start in stride(from: 0, to: ids.count, by: 80) {
            let part = ids[start..<min(start + 80, ids.count)].joined(separator: ",")
            metas += (try? await AddonClient.catalog(AddonClient.cinemeta, type: "series", id: "calendar-videos",
                                                     extras: [("calendarVideosIds", part)], maxAge: 6 * 3600)) ?? []
        }
        let cal = Calendar.current
        let from = cal.startOfDay(for: .now).addingTimeInterval(-7 * 86_400)
        let items = metas.flatMap { m in
            (m.videos ?? []).compactMap { v in v.released.flatMap { $0 >= from ? Item(meta: m, video: v, date: $0) : nil } }
        }
        days = Dictionary(grouping: items) { cal.startOfDay(for: $0.date) }.map { ($0.key, $0.value.sorted { $0.date < $1.date }) }
            .sorted { $0.0 < $1.0 }
        isLoading = false
    }
}
