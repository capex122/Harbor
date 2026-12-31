import SwiftUI

/// The picture of a profile with a ring in its colour, or its initials.
struct ProfileFace: View {
    var name: String
    var avatar: String?
    var color: String?
    var size: CGFloat
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Theme.elevated
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Text(Self.initials(name)).font(.system(size: size * 0.36, weight: .semibold, design: .rounded)).foregroundStyle(Theme.ink) }
        }
        .frame(width: size, height: size).clipShape(.circle)
        .padding(size > 60 ? 4 : 3).overlay { Circle().stroke(Color(hex: color ?? ProfileDraft.colors[0]), lineWidth: size > 60 ? 3 : 2) }
        .task(id: avatar) { image = Self.picture(avatar) }
        .accessibilityHidden(true)
    }
    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }
    /// "/avatars/harbor_cat_01.webp" is a picture that every Harbor app brings along.
    static func picture(_ path: String?) -> UIImage? {
        guard let path, path.hasPrefix("/avatars/") || path.hasPrefix("/kids/avatars/"), let file = path.split(separator: "/").last?.split(separator: ".").first else { return nil }
        return Bundle.main.url(forResource: String(file), withExtension: "webp").flatMap { UIImage(contentsOfFile: $0.path) }
    }
    static let all: [String] = (Bundle.main.urls(forResourcesWithExtension: "webp", subdirectory: nil) ?? [])
        .map { $0.deletingPathExtension().lastPathComponent }.filter { !$0.hasPrefix("kid-") }.sorted().map { "/avatars/\($0).webp" }
    static let kids = (1...5).map { "/kids/avatars/kid-\($0).webp" }
}

struct ProfilePicker: View {
    private enum Screen: Equatable {
        case list, edit(HarborSync.Profile?)
        /// Asks for a PIN before it goes on to choose or edit a profile.
        case unlock(HarborSync.Profile, edit: Bool), parent(HarborSync.Profile)
    }
    @State private var gate = ProfileGate.shared
    @State private var sync = HarborSync.shared
    @State private var screen = Screen.list
    @State private var chosen: String?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            switch screen {
            case .list: list.transition(.opacity)
            case .edit(let p): ProfileEditor(profile: p) { screen = .list }.transition(.opacity)
            case .unlock(let p, let edit):
                PinPad(title: p.name, note: "Enter the PIN of this profile.", face: p, isRight: { ProfileLock.opens($0, .profile, p.id) }, back: { screen = .list }) { _ in
                    if edit { screen = .edit(p) } else { screen = .list; enter(p) }
                }
            case .parent(let p):
                PinPad(title: "Ask a grown-up", note: "Enter the parent PIN to leave this profile.", isRight: { pin in sync.profile.map { ProfileLock.opens(pin, .parent, $0.id) } ?? true }, back: { screen = .list }) { _ in
                    screen = .list
                    pick(p, isAllowed: true)
                }
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.25), value: screen)
        .onAppear {
            withAnimation(still ? nil : .easeOut(duration: 0.5)) { shown = true }
            #if DEBUG
            // scripts/photos.sh has no finger to get here.
            if Smoke.account == "editor" { screen = .edit(sync.profiles.last) }
            if Smoke.account == "pin", let p = sync.profiles.first(where: { ProfileLock.isSet(.profile, $0.id) }) { screen = .unlock(p, edit: false) }
            #endif
        }
    }

    private var isKid: Bool { sync.profile?.kid != nil }
    private var list: some View {
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 40) {
                    VStack(spacing: 10) {
                        Text("Who's watching?").font(.system(size: g.size.width > 500 ? 40 : 32, weight: .medium, design: Theme.look.heading)).accessibilityAddTraits(.isHeader)
                        Text("Pick a profile to continue.").font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    .opacity(chosen == nil ? 1 : 0)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 124, maximum: 150), spacing: 12, alignment: .top)], spacing: 30) {
                        ForEach(sync.profiles) { p in
                            tile(p).scaleEffect(chosen == p.id ? 1.14 : chosen == nil ? 1 : 0.9).opacity(chosen == nil || chosen == p.id ? 1 : 0)
                        }
                        if !isKid { add.opacity(chosen == nil ? 1 : 0) }
                    }
                    .frame(maxWidth: CGFloat(min(5, sync.profiles.count + (isKid ? 0 : 1))) * 162)
                    if chosen != nil, sync.isSyncing { ProgressView() }
                }
                .padding(.horizontal, 20).padding(.vertical, 40).frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .topTrailing) {
            if gate.canClose { ReaderIcon(name: "xmark", label: "Close") { gate.close() }.padding(.trailing, 12) }
        }
        .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 12)
        .allowsHitTesting(chosen == nil)
    }
    private func tile(_ p: HarborSync.Profile) -> some View {
        VStack(spacing: 10) {
            Button { pick(p) } label: { ProfileFace(name: p.name, avatar: p.avatar, color: p.color, size: 96).contentShape(.circle) }
                .buttonStyle(.plain).accessibilityLabel("Switch to \(p.name)")
                .overlay(alignment: .bottomTrailing) { if ProfileLock.isSet(.profile, p.id) { badge("lock.fill").accessibilityLabel("Locked") } }
                .overlay(alignment: .topTrailing) {
                    if !isKid {
                        Button { screen = ProfileLock.isSet(.profile, p.id) ? .unlock(p, edit: true) : .edit(p) } label: { badge("pencil").frame(width: 44, height: 44).contentShape(.rect) }
                            .buttonStyle(.plain).accessibilityLabel("Edit \(p.name)").offset(x: 12, y: -12)
                    }
                }
            VStack(spacing: 3) {
                Text(p.name).font(.subheadline.weight(.medium)).lineLimit(1)
                if p.isPrimary || p.kid != nil {
                    Text(p.isPrimary ? "Primary" : "Kids").font(.system(size: 10, weight: .bold)).textCase(.uppercase).kerning(1.8).foregroundStyle(Theme.muted)
                }
            }
        }
    }
    private func badge(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink).frame(width: 28, height: 28).background(Theme.surface, in: .circle).overlay { Circle().stroke(Theme.edge) }
    }
    private var add: some View {
        Button { screen = .edit(nil) } label: {
            VStack(spacing: 10) {
                Image(systemName: "plus").font(.title).foregroundStyle(Theme.muted).frame(width: 104, height: 104).overlay { Circle().stroke(Theme.edge, style: .init(lineWidth: 2, dash: [6, 6])) }
                Text("Add profile").font(.subheadline.weight(.medium)).foregroundStyle(Theme.muted)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func pick(_ p: HarborSync.Profile, isAllowed: Bool = false) {
        if !isAllowed, p.id != sync.profile?.id, isKid, let me = sync.profile, ProfileLock.isSet(.parent, me.id) { screen = .parent(p); return }
        if ProfileLock.isSet(.profile, p.id) { screen = .unlock(p, edit: false) } else { enter(p) }
    }
    private func enter(_ p: HarborSync.Profile) {
        withAnimation(still ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.44)) { chosen = p.id }
        Task {
            let isOther = p.id != sync.profile?.id
            async let shown: Void? = try? Task.sleep(for: .milliseconds(still ? 0 : 420))
            if isOther { await sync.choose(p) }
            _ = await shown
            if isOther { Navigator.shared.restart() }
            withAnimation(still ? nil : .easeOut(duration: 0.34)) { gate.close() }
            chosen = nil
            guard isOther else { return }
            await AddonStore.shared.start()
            await sync.sync(force: true)
            try? await StremioAccount.shared.sync()
        }
    }
}

/// Four digits, as on the desktop.
struct PinPad: View {
    var title: String
    var note: String
    var face: HarborSync.Profile?
    /// Nil to set a new PIN, which is entered twice.
    var isRight: ((String) -> Bool)?
    var back: (() -> Void)?
    var done: (String) -> Void
    @State private var pin = ""
    @State private var first: String?
    @State private var error: String?
    @State private var misses = 0
    @State private var waits = false
    @State private var shake = 0.0

    var body: some View {
        VStack(spacing: 22) {
            if let face { ProfileFace(name: face.name, avatar: face.avatar, color: face.color, size: 72) }
            VStack(spacing: 6) {
                Text(title).font(Theme.title(.title2).weight(.medium)).multilineTextAlignment(.center)
                Text(error ?? (first == nil ? note : "Enter it once more.")).font(.subheadline).foregroundStyle(error == nil ? Theme.muted : Theme.accent).multilineTextAlignment(.center)
            }
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(i < pin.count ? Theme.accent : .clear).frame(width: 14, height: 14).overlay { Circle().stroke(i < pin.count ? Theme.accent : Theme.muted, lineWidth: 1.5) }
                }
            }
            .modifier(Shake(amount: shake)).accessibilityElement().accessibilityLabel("\(pin.count) of 4 digits")
            Grid(horizontalSpacing: 18, verticalSpacing: 12) {
                ForEach([1, 4, 7], id: \.self) { n in GridRow { key(n); key(n + 1); key(n + 2) } }
                GridRow {
                    if let back { small("chevron.backward", "Back", back) } else { Color.clear.frame(width: 72, height: 72) }
                    key(0)
                    small("delete.backward", "Delete") { if !pin.isEmpty { pin.removeLast() } }
                }
            }
            .disabled(waits)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .sensoryFeedback(.error, trigger: misses)
    }
    private func key(_ n: Int) -> some View {
        Button { press(String(n)) } label: { Text("\(n)").font(.title.weight(.medium)).frame(width: 72, height: 72).background(Theme.ink.opacity(0.08), in: .circle).contentShape(.circle) }.buttonStyle(.plain)
    }
    private func small(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.title3).foregroundStyle(Theme.muted).frame(width: 72, height: 72).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(label)
    }
    private func press(_ d: String) {
        guard pin.count < 4 else { return }
        error = nil
        pin += d
        guard pin.count == 4 else { return }
        let entered = pin
        Task {
            // The last dot is seen before the next step.
            try? await Task.sleep(for: .milliseconds(120))
            pin = ""
            if let isRight {
                if isRight(entered) { done(entered) } else { miss("Wrong PIN") }
            } else if let f = first {
                if f == entered { done(entered) } else { first = nil; miss("The PINs didn't match. Start over.") }
            } else { first = entered }
        }
    }
    private func miss(_ text: String) {
        error = text
        misses += 1
        withAnimation(.linear(duration: 0.36)) { shake += 1 }
        guard isRight != nil, misses % 5 == 0 else { return }
        error = "Too many tries. Wait 30 seconds."
        waits = true
        Task { try? await Task.sleep(for: .seconds(30)); waits = false; error = nil }
    }
    private struct Shake: GeometryEffect {
        var amount: Double
        var animatableData: Double { get { amount } set { amount = newValue } }
        func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: 9 * sin(amount * .pi * 6), y: 0)) }
    }
}

private struct ProfileEditor: View {
    var profile: HarborSync.Profile?
    var close: () -> Void
    private enum Pin: Identifiable { case profile, parent; var id: Self { self } }
    @State private var draft = ProfileDraft(color: ProfileDraft.colors[0])
    @State private var newPin: String?
    @State private var newParent: String?
    @State private var clearsPin = false
    @State private var asking: Pin?
    @State private var choosing = false
    @State private var deleting = false
    @State private var busy = false
    @State private var error: String?

    private var hasPin: Bool { newPin != nil || (!clearsPin && profile.map { ProfileLock.isSet(.profile, $0.id) } ?? false) }
    private var hasParent: Bool { newParent != nil || profile.map { ProfileLock.isSet(.parent, $0.id) } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: close).frame(minHeight: 44)
                Spacer()
                Text(profile == nil ? "New profile" : "Edit profile").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if busy { ProgressView().frame(width: 50) } else {
                    Button("Save") { Task { await save() } }.fontWeight(.semibold).frame(minHeight: 44).disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 18)
            ScrollView {
                VStack(spacing: 28) {
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
                    Button { choosing = true } label: {
                        ProfileFace(name: draft.name, avatar: draft.avatar, color: draft.color, size: 110)
                            .overlay(alignment: .bottomTrailing) { Image(systemName: "photo").font(.footnote.bold()).frame(width: 34, height: 34).background(Theme.surface, in: .circle).overlay { Circle().stroke(Theme.edge) } }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Choose a picture")
                    TextField("Name", text: $draft.name).textContentType(.none).font(.title3).multilineTextAlignment(.center).padding(12)
                        .background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: Theme.radius(12)))
                    SettingGroup(title: "Color") {
                        Wrap(spacing: 10) {
                            ForEach(ProfileDraft.colors, id: \.self) { c in
                                Button { draft.color = c } label: { Circle().fill(Color(hex: c)).frame(width: 32, height: 32).padding(4).overlay { Circle().stroke(draft.color == c ? Theme.ink : .clear, lineWidth: 2) } }
                                    .buttonStyle(.plain).accessibilityLabel("Color \(c)").accessibilityAddTraits(draft.color == c ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if profile?.isPrimary != true { kids }
                    SettingGroup(title: "Lock") {
                        button(hasPin ? "Change PIN" : "Set a PIN", "lock") { asking = .profile }
                        if hasPin { button("Remove PIN", "lock.open") { newPin = nil; clearsPin = true } }
                        note("PINs are kept on this device only. Harbor does not send them to your account, so the one on your computer does not work here.")
                    }
                    SettingGroup(title: "Hidden sections") {
                        ForEach(ProfileDraft.tabs, id: \.0) { k, title in
                            SwitchRow(title: title, isOn: .init(get: { draft.hidden.contains(k) }, set: { if $0 { draft.hidden.insert(k) } else { draft.hidden.remove(k) } }))
                        }
                    }
                    if profile != nil, profile?.isPrimary != true { button("Delete profile", "trash") { deleting = true }.foregroundStyle(.red) }
                }
                .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { draft = profile.map(ProfileDraft.init) ?? ProfileDraft(color: ProfileDraft.nextColor(HarborSync.shared.profiles)) }
        .sheet(isPresented: $choosing) { AvatarSheet(isKid: draft.kid != nil, avatar: $draft.avatar).presentationBackground(Theme.surface).environment(\.colorScheme, Theme.scheme) }
        .sheet(item: $asking) { p in
            PinPad(title: p == .parent ? "Parent PIN" : "New PIN", note: p == .parent ? "Four digits a child does not know." : "Choose four digits.") { pin in
                if p == .parent { newParent = pin } else { newPin = pin; clearsPin = false }
                asking = nil
            }
            .presentationBackground(Theme.surface).environment(\.colorScheme, Theme.scheme)
        }
        .confirmationDialog("Delete \(profile?.name ?? "")?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete profile", role: .destructive) { Task { await remove() } }
        } message: { Text("The profile is removed from your Harbor account and from all your devices.") }
    }
    private var kids: some View {
        SettingGroup(title: "Kids") {
            SwitchRow(title: "Kids profile", note: "Only family titles, without live TV, add-ons, manga, books and music.", isOn: .init(get: { draft.kid != nil }, set: { draft.kid = $0 ? .init(age: 7) : nil }))
            if draft.kid != nil {
                OptionRow(options: [3, 5, 7, 9, 12].map { ($0, "\($0)") }, value: .init(get: { draft.kid?.age ?? 7 }, set: { draft.kid?.age = $0 }))
                note("Age")
                ChoiceMenu(title: "Watching time each day", options: [(0, "No limit"), (30, "30 min"), (60, "1 hour"), (90, "1½ hours"), (120, "2 hours"), (180, "3 hours")],
                           value: .init(get: { draft.kid?.curfewMinutes ?? 0 }, set: { draft.kid?.curfewMinutes = $0 == 0 ? nil : $0 }))
                button(hasParent ? "Change parent PIN" : "Set a parent PIN", "person.badge.key") { asking = .parent }
                note("Needed to leave the kids profile. Without it a child can switch to another profile.")
            }
        }
    }
    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading) }
    private func button(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 46).overlay { RoundedRectangle(cornerRadius: Theme.radius(12)).stroke(Theme.edge) }.contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func save() async {
        busy = true
        error = nil
        let id = profile?.id ?? "s_" + UUID().uuidString.lowercased(), draft = draft, was = profile.map(ProfileDraft.init), isNew = profile == nil
        do {
            if draft != was {
                let now = HarborSync.now
                try await HarborSync.shared.editProfiles { draft.written(to: $0, id: id, isNew: isNew, was: was, now: now) }
            }
            if let newPin { ProfileLock.set(newPin, .profile, id) } else if clearsPin { ProfileLock.set(nil, .profile, id) }
            if draft.kid == nil { ProfileLock.set(nil, .parent, id) } else if let newParent { ProfileLock.set(newParent, .parent, id) }
            close()
        } catch { self.error = error.localizedDescription }
        busy = false
    }
    private func remove() async {
        guard let p = profile else { return }
        busy = true
        error = nil
        let sync = HarborSync.shared
        do {
            if sync.profile?.id == p.id, let first = sync.profiles.first(where: \.isPrimary) {
                // Leaving the profile this way must not open one that is locked.
                guard !ProfileLock.isSet(.profile, first.id) else { throw HarborAccount.Refused(status: 0, code: "", message: "Switch to another profile first, then delete this one.") }
                await sync.choose(first)
                Navigator.shared.restart()
            }
            let now = HarborSync.now
            try await sync.editProfiles { ProfileDraft.deleted(p.id, from: $0, now: now) }
            ProfileLock.forget([p.id])
            close()
        } catch { self.error = error.localizedDescription }
        busy = false
    }
}

private struct AvatarSheet: View {
    var isKid: Bool
    @Binding var avatar: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ReaderPanel(title: "Picture") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 14)], spacing: 14) {
                Button { choose(nil) } label: { Image(systemName: "textformat").font(.title2).frame(width: 72, height: 72).background(Theme.elevated, in: .circle) }.buttonStyle(.plain).accessibilityLabel("Initials")
                ForEach(isKid ? ProfileFace.kids + ProfileFace.all : ProfileFace.all + ProfileFace.kids, id: \.self) { a in
                    Button { choose(a) } label: { ProfileFace(name: "", avatar: a, color: avatar == a ? "#ffffff" : "#808080", size: 64) }.buttonStyle(.plain)
                        .accessibilityLabel(a.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "")
                }
            }
        }
    }
    private func choose(_ a: String?) { avatar = a; dismiss() }
}

/// The child has watched for as long as today allows.
struct TimeUpView: View {
    @State private var gate = ProfileGate.shared
    @State private var asking = false
    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            if asking, let me = HarborSync.shared.profile {
                PinPad(title: "Parent PIN", note: "Allows watching until midnight.", isRight: { ProfileLock.opens($0, .parent, me.id) }, back: { asking = false }) { _ in gate.unlockToday(); asking = false }
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "moon.stars.fill").font(.system(size: 54)).foregroundStyle(Theme.accent)
                    Text("Time's up for today").font(Theme.title(.title).weight(.medium))
                    Text("You can watch again tomorrow.").foregroundStyle(Theme.muted)
                    HStack(spacing: 12) {
                        if let me = HarborSync.shared.profile, ProfileLock.isSet(.parent, me.id) { Button("Parent PIN") { asking = true }.buttonStyle(PillButton(kind: .main)) }
                        Button("Switch profile") { gate.open() }.buttonStyle(PillButton())
                    }
                    .padding(.top, 8)
                }
                .multilineTextAlignment(.center).padding(24)
            }
        }
    }
}
