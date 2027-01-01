import Foundation
import PeopleImport
import PeopleKit
import SwiftUI

/// What the screens show, kept up to date with the store.
@Observable
final class AppModel {
    /// What the app opens with.
    enum Opening {
        /// Looking whether this device is new.
        case deciding
        case welcome
        case app
    }

    let store: PeopleStore
    private let devicesSync: PeopleSync
    /// Runs sync, and has what SyncKit's screens show.
    let syncModel: SyncModel
    let mail: MailModel
    let contacts: ContactsModel
    #if os(macOS)
    let signal: SignalModel
    let linkedIn: LinkedInModel
    #endif
    let isDemo: Bool

    private(set) var graph = PeopleGraph()
    /// Everyone, by when you were last in touch.
    private(set) var people: [PersonSummary] = []
    /// The same people, by name.
    private(set) var peopleByName: [PersonSummary] = []
    /// The same people, by who they are.
    private var summaries: [EntityID: PersonSummary] = [:]
    private(set) var daily = Daily()
    /// What the Mac shows of the day.
    private(set) var plan = DayPlan()
    /// A note to have in mind for someone you see today.
    private(set) var recall: (event: Event, note: Note)?
    /// How many people could be put in a circle in one go.
    private(set) var toPlace = 0
    /// Whether those are being asked about.
    var isPlacing = false
    private(set) var noteReader: NoteReader?
    private var waysToReach: [EntityID: [Reaching.Option]] = [:]
    private var allUnnamed: [PersonSummary] = []
    /// Events that are over and still need to hear who was there.
    private(set) var openEvents: [Event] = []
    private var openReview: [ReviewItem] = [] { didSet { syncModel.appQuestions = conflicts.count } }
    var review: [ReviewItem] { reopened + openReview.filter { item in !reopened.contains { $0.id == item.id } } }
    /// Conflicts between devices are on the sync page, and everything else is under To review.
    var conflicts: [ReviewItem] { review.filter(\.isConflict) }
    var matches: [ReviewItem] { review.filter { !$0.isConflict } }
    /// Numbers and addresses without a person. Those with a likely one are in `matches`.
    var unnamed: [PersonSummary] {
        let guessed = Set(matches.compactMap { if case let .knownName(identity, _, _) = $0 { PersonSummary.Subject.unnamed(identity) } else { nil } })
        return allUnnamed.filter { !guessed.contains($0.id) }
    }
    /// The note that is being written, over everything else.
    var writing: NoteDraft?
    /// Notes that another one was opened over. They come back after it.
    @ObservationIgnored var underneath: [NoteDraft] = []
    /// On the iPhone, which has no tab for them.
    var showsSettings = false
    /// Whether the iPhone still has to be unlocked.
    private(set) var isLocked = false
    /// Whether the iPhone and iPad lock at all. Each device has its own answer.
    private(set) var usesLock: Bool
    private static let usesLockKey = "usesLock"
    /// Whether the system asks for Face ID or the passcode right now, which
    /// makes the app inactive.
    private(set) var isAskingOwner = false
    /// The notifications that the iPhone shows.
    private(set) var noticeKinds: Set<Notice.Kind>
    /// Whether the People page has a section for each circle.
    var groupsByCircle: Bool { didSet { defaults.set(groupsByCircle, forKey: Self.groupsByCircleKey) } }
    private static let groupsByCircleKey = "groupsByCircle"
    /// Whose page has room to write on it.
    @ObservationIgnored var pageWithRoom: EntityID?
    /// The notes that are being written there, by whose page it is.
    var drafts: [EntityID: NoteDraft] = [:]
    var toReview: Int { matches.count + unnamed.count + openEvents.count }
    private(set) var settled: [SettledChange] = []
    /// Goes up whenever anything above changes.
    private(set) var revision = 0

    private(set) var opening = Opening.deciding
    /// The devices, and which one imports.
    private(set) var overview = SyncOverview()
    var devices: [SyncDevice] { overview.devices }
    /// What the person has to decide on the sync page.
    var syncDecisions: Int { syncModel.badge }

    private(set) var importReport: ImportReport?
    private(set) var importedAt: Date?
    private(set) var importedSoFar: Int?
    /// How many messages the on-device model still has to judge. Nil when it
    /// isn't running.
    private(set) var signalsLeft: Int?
    private var readsAgain = false

    /// Set when an edit fails, and shown as an alert.
    var problem: String? {
        didSet {
            #if os(macOS)
            if problem != nil, oldValue == nil { problemIsInSettings = isInSettings }
            #endif
        }
    }
    #if os(macOS)
    var settingsTab = SettingsTab.general
    /// Whether the Settings window is the active one.
    @ObservationIgnored var isInSettings = false
    /// Which window shows the alert. Otherwise both would.
    private(set) var problemIsInSettings = false
    #endif
    /// Opened another app for this person, and waiting to hear if it worked.
    var opened: OpenedApp?

    struct OpenedApp: Equatable {
        var person: EntityID
        var channel: Channel
    }

    /// The person that a link from another app names, until a screen opens them.
    var linked: EntityID?

    private var reloading: Task<Void, Never>?
    private var sharing: Task<Void, Never>?
    private var sharingWithPellicola: Task<Void, Never>?
    private var loadedAt = Date.distantPast
    private let defaults: UserDefaults
    /// Set once the first launch's screen was answered, or wasn't needed.
    private static let hasOpened = "hasOpened"

    /// `folder` is where the app keeps its files.
    init(store: PeopleStore, sync: PeopleSync, defaults: UserDefaults, mail: MailImporter? = nil, linkedIn: LinkedInImporter? = nil, folder: URL? = nil, pretendContacts: PretendContacts? = nil, isDemo: Bool = false) {
        self.store = store
        devicesSync = sync
        #if DEBUG
        syncModel = SyncModel(sync, defaults: defaults) { isDemo ? DemoData.now : Date() }
        #else
        syncModel = SyncModel(sync, defaults: defaults)
        #endif
        self.defaults = defaults
        self.mail = MailModel(importer: mail)
        contacts = ContactsModel(store: store, folder: folder, pretend: pretendContacts)
        #if os(macOS)
        signal = SignalModel(importer: folder.map { SignalImporter(store: store, folder: $0) })
        self.linkedIn = LinkedInModel(importer: linkedIn)
        #endif
        self.isDemo = isDemo
        noticeKinds = Set(Notice.Kind.allCases.filter { defaults.object(forKey: Self.key($0)) as? Bool ?? true })
        groupsByCircle = defaults.bool(forKey: Self.groupsByCircleKey)
        usesLock = defaults.object(forKey: Self.usesLockKey) as? Bool ?? true
        sharesWithDays = defaults.bool(forKey: Self.sharesWithDaysKey)
        sharesNotesWithDays = defaults.bool(forKey: Self.sharesNotesWithDaysKey)
        sharesWithPellicola = defaults.bool(forKey: Self.sharesWithPellicolaKey)
        usesPellicolaPhotos = defaults.bool(forKey: Self.usesPellicolaPhotosKey)
        usesPhotos = (try? store.usesPhotos) ?? true
    }

    /// Where the settings keep whether these are on.
    private static func key(_ kind: Notice.Kind) -> String {
        switch kind {
        case .getInTouch: "notifiesGetInTouch"
        case .birthdays: "notifiesBirthdays"
        case .reminders: "notifiesReminders"
        case .meetings: "asksAfterMeetings"
        }
    }

    /// - Parameter withoutSyncCopy: goes on after SyncKit's copy couldn't be
    ///   read (``PeopleSync/setCopyAside(_:folder:now:)``).
    static func make(withoutSyncCopy: Bool = false) throws -> AppModel {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { return try DemoData.model() }
        #endif
        let bundle = Bundle.main.bundleIdentifier ?? "people"
        // Every build says that it can fall back, so that each knows where
        // the others keep the keys.
        let secrets = KeychainSecretStore(service: bundle, fallsBackToLoginKeychain: true)
        var folder = URL.applicationSupportDirectory.appending(path: bundle)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The database is useless on another device, so keep it out of backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try keepCopy(in: folder)
        let database = folder.appending(path: "people.db")
        let store = try PeopleStore(path: database.path, key: secrets.databaseKey(for: database))
        let syncFolder = folder.appending(path: "sync")
        if withoutSyncCopy { try PeopleSync.setCopyAside(store, folder: syncFolder) }
        let sync = try PeopleSync(store: store, folder: syncFolder, place: place(folder: folder, syncFolder: syncFolder, secrets: secrets), secrets: secrets, deviceName: deviceName, deviceKind: device.lowercased())
        return AppModel(store: store, sync: sync, defaults: .standard, mail: try MailImporter(store: store, secrets: secrets), linkedIn: try LinkedInImporter(store: store, secrets: secrets), folder: folder)
    }

    /// Copies the database as it was before SyncKit, once. Opening it changes
    /// it in a way that an earlier version of the app can't read.
    private static func keepCopy(in folder: URL) throws {
        let files = FileManager.default, sync = folder.appending(path: "sync"), unfinished = folder.appending(path: "before-synckit.part")
        guard !files.fileExists(atPath: sync.path) else { return }
        guard files.fileExists(atPath: folder.appending(path: "people.db").path) else { return try files.createDirectory(at: sync, withIntermediateDirectories: true) }
        let copy = folder.appending(path: "before-synckit")
        for old in [unfinished, copy] where files.fileExists(atPath: old.path) { try files.removeItem(at: old) }
        try files.createDirectory(at: unfinished, withIntermediateDirectories: true)
        for name in ["people.db", "people.db-wal", "people.db-shm"] where files.fileExists(atPath: folder.appending(path: name).path) {
            try files.copyItem(at: folder.appending(path: name), to: unfinished.appending(path: name))
        }
        try files.moveItem(at: unfinished, to: copy)
        try files.createDirectory(at: sync, withIntermediateDirectories: true)
    }

    /// iCloud, where the build has access to it, until the person chooses
    /// another place.
    private static func place(folder: URL, syncFolder: URL, secrets: KeychainSecretStore) -> PeopleSync.Place {
        let info = Bundle.main.infoDictionary ?? [:]
        var cloud: CloudKitObjectStore?
        if info["PeopleCloud"] as? String == "YES", let container = info["PeopleCloudContainer"] as? String {
            cloud = CloudKitObjectStore(container: container, folder: syncFolder, secrets: secrets)
        }
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        // Scripts/test-apps.sh names one that the Mac and the simulators reach.
        if cloud == nil, let path = info["PeopleSyncFolder"] as? String, !path.isEmpty { return .other(FolderObjectStore(folder: URL(filePath: path))) }
        #endif
        return .make(cloud: cloud, folder: folder.appending(path: "service"), secrets: secrets, deviceName: deviceName, defaults: .standard)
    }

    nonisolated static var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// "Mac", "iPhone" or "iPad"
    static var device: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    /// Starts everything that runs on its own.
    func begin() {
        store.observe { [weak self] in Task { @MainActor [weak self] in self?.storeChanged() } }
        reload()
        guard !isDemo else {
            opening = .app
            daysEvents = 214
            Task { await contacts.refresh() }
            return
        }
        openKeptDrafts()
        Task { await contacts.follow() }
        AppDelegate.onRemoteChange = { [weak self] in await self?.syncAfterPush() }
        #if os(iOS)
        AppDelegate.onAnswer = { [weak self] in await self?.answer($0) }
        #endif
        Task { await open() }
        Task {
            if (try? await devicesSync.hadOlderSync) == true {
                syncModel.libraryPlace = "This version of People syncs in a new way, so sync has to be turned on again. Your people, notes and chats are still on this \(Self.device). You’ll get a new recovery code, and the old one stops working."
            }
            await syncModel.start()
            try? await devicesSync.place.cloud?.subscribe()
        }
        // Pushes come only from iCloud.
        let hasPushes = devicesSync.place.cloud != nil
        #if os(macOS)
        if hasPushes { NSApplication.shared.registerForRemoteNotifications() }
        // It goes on while the window is closed.
        syncModel.setActive(true)
        #else
        if hasPushes { UIApplication.shared.registerForRemoteNotifications() }
        #endif
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                // A new day has other events, birthdays and reminders.
                if !Calendar.current.isDate(loadedAt, inSameDayAs: now) { reload() }
                if DaysShare.eventsChangedAt != daysEventsReadAt { await readDaysEvents() }
                if sharesWithPellicola, PellicolaShare.photosChangedAt != pellicolaPhotosReadAt { await readPellicolaPhotos() }
                #if os(iOS)
                await readSignals()
                #endif
            }
        }
    }

    /// Shows the first launch's screen on a device that has nothing yet.
    private func open() async {
        let isNew = !defaults.bool(forKey: Self.hasOpened) && (try? store.isEmpty) == true
        if isNew, await devicesSync.phase == .off { opening = .welcome } else { finishOpening() }
    }

    /// Shows the app, and starts importing.
    func finishOpening() {
        guard opening != .app else { return }
        opening = .app
        defaults.set(true, forKey: Self.hasOpened)
        Task { await readDaysEvents() }
        Task { await readPellicolaPhotos() }
        #if os(macOS)
        Task {
            await Importer.requestAccess()
            await contacts.refresh()
            while !Task.isCancelled { await importNow(); try? await Task.sleep(for: .seconds(15 * 60)) }
        }
        #endif
    }

    #if os(iOS)
    func planReminders() { DailyReminder.reschedule(store: store, kinds: noticeKinds) }

    func show(_ kind: Notice.Kind, _ isOn: Bool) {
        if isOn { noticeKinds.insert(kind) } else { noticeKinds.remove(kind) }
        defaults.set(isOn, forKey: Self.key(kind))
        if !isDemo { planReminders() }
    }

    /// Hides everything until ``unlock()``, unless the lock is off.
    func lock() { isLocked = usesLock && !isDemo }

    func unlock() async {
        guard isLocked else { return }
        if await confirmOwner("Unlock People") { isLocked = false }
    }

    /// Turns the lock on or off. Only the owner can turn it off, because the
    /// app stays open for a while after they put the device down.
    func setUsesLock(_ isOn: Bool) async {
        guard isOn != usesLock else { return }
        if !isOn, !isDemo { guard await confirmOwner("Turn off the lock") else { return } }
        usesLock = isOn
        defaults.set(isOn, forKey: Self.usesLockKey)
    }

    private func confirmOwner(_ reason: String) async -> Bool {
        guard !isAskingOwner else { return false }
        isAskingOwner = true
        defer { isAskingOwner = false }
        return await DeviceOwner.confirm(reason)
    }

    /// Syncs while the app is in front.
    func setActive(_ isActive: Bool) {
        guard !isDemo else { return }
        syncModel.setActive(isActive)
        if isActive {
            Task { await readDaysEvents() }
            Task { await readPellicolaPhotos() }
        }
    }
    #endif

    // MARK: Reading

    private func storeChanged() {
        reload()
        if (try? store.entities.waitingEdits) ?? 0 > 0, syncModel.isOn { syncModel.requestSync() }
    }

    private func reload() {
        guard reloading == nil else { return }
        reloading = Task {
            // Importing changes a lot at once. Wait a moment and read it once.
            try? await Task.sleep(for: .milliseconds(80))
            reloading = nil
            let store = store
            let now = now
            do {
                let result = try await Task.detached {
                    let people = try store.people(now: now)
                    let daily = try store.daily(now: now)
                    return Loaded(
                        graph: try store.graph(), people: people, byName: PersonSummary.byName(people), ways: try store.ways(now: now), unnamed: try store.unnamed(now: now), openEvents: try store.openEvents(now: now),
                        daily: daily, plan: Self.isMac ? try store.dayPlan(for: daily, now: now) : DayPlan(), recall: try store.noteToRecall(for: daily), toPlace: try store.toPlace(now: now).count,
                        reader: try store.noteReader(now: now), review: try store.reviewItems(), settled: try store.entities.settled(since: now.addingTimeInterval(-7 * 86400)))
                }.value
                show(result)
                loadedAt = now
                revision += 1
                shareWithDays()
                shareWithPellicola()
                await refreshDevices()
                await contacts.compare()
                #if os(iOS)
                if !isDemo { planReminders() }
                #endif
            } catch { problem = "\(error)" }
        }
    }

    /// Everything that is read at once.
    private struct Loaded: Sendable {
        var graph: PeopleGraph, people: [PersonSummary], byName: [PersonSummary], ways: [EntityID: [Reaching.Option]], unnamed: [PersonSummary], openEvents: [Event]
        var daily: Daily, plan: DayPlan, recall: (event: Event, note: Note)?, toPlace: Int
        var reader: NoteReader, review: [ReviewItem], settled: [SettledChange]
    }

    private func show(_ loaded: Loaded) {
        graph = loaded.graph
        people = loaded.people
        peopleByName = loaded.byName
        summaries = Dictionary(loaded.people.compactMap { summary in if case let .person(id) = summary.id { (id, summary) } else { nil } }, uniquingKeysWith: { a, _ in a })
        waysToReach = loaded.ways
        allUnnamed = loaded.unnamed
        openEvents = loaded.openEvents
        (daily, plan, recall, toPlace, noteReader) = (loaded.daily, loaded.plan, loaded.recall, loaded.toPlace, loaded.reader)
        openReview = loaded.review
        settled = loaded.settled
    }

    /// Someone as the lists show them.
    func summary(_ person: EntityID) -> PersonSummary? { graph.resolve(person).flatMap { summaries[$0] } }

    /// The demo always shows the same day.
    var now: Date {
        #if DEBUG
        if isDemo { return DemoData.now }
        #endif
        return Date()
    }
    var phrases: Phrases { Phrases(now: now) }

    /// The apps that reach someone. Empty for a number without a name.
    func ways(for person: PersonSummary) -> [Reaching.Option] {
        if case let .person(id) = person.id { waysToReach[id] ?? [] } else { [] }
    }

    /// Goes to another app, and remembers to ask how it went.
    func open(_ option: Reaching.Option, with openURL: OpenURLAction) {
        guard let person = graph.owner(of: option.identity), let link = option.link else { return }
        let opened = OpenedApp(person: person, channel: option.channel)
        // macOS answers on a background thread.
        openURL(link) { @Sendable accepted in
            Task { @MainActor in
                if accepted { self.hasOpened(opened) } else { self.problem = "Couldn’t open \(opened.channel.name)" }
            }
        }
    }

    /// A call leads to a note about it. For a message, the app only asks
    /// whether it was sent.
    private func hasOpened(_ app: OpenedApp) {
        guard TimelineEntry.Kind(app.channel) == .call else { opened = app; return }
        if pageWithRoom == app.person {
            if let draft = drafts[app.person] { draft.continueAfterCall(app.channel, on: now) } else { drafts[app.person] = NoteDraft(.call(app.channel), about: [app.person], on: now) }
        } else { open(NoteDraft(.call(app.channel), about: [app.person], on: now)) }
        keepDrafts()
    }

    func timeline(_ subject: PersonSummary.Subject, kind: TimelineEntry.Kind?, matching query: String, limit: Int) async -> Timeline {
        let store = store, now = now
        return await Task.detached { (try? store.timeline(subject, kind: kind, matching: query, now: now, limit: limit)) ?? Timeline() }.value
    }

    func log(_ kind: TimelineEntry.Kind?, limit: Int) async -> Timeline {
        let store = store, now = now
        return await Task.detached { (try? store.log(kind, now: now, limit: limit)) ?? Timeline() }.value
    }

    /// Nil once it's gone.
    func event(_ id: String) async throws -> Event? {
        let store = store, now = now
        return try await Task.detached { try store.event(id, now: now) }.value
    }

    func messages(in conversation: Conversation, matching query: String) async -> [ConversationMessage] {
        let store = store
        return await Task.detached { (try? store.messages(in: conversation, matching: query)) ?? [] }.value
    }

    func contactThisYear(_ subject: PersonSummary.Subject) async -> String {
        let store = store, now = now
        return await Task.detached { (try? store.contactThisYear(subject, now: now)) ?? "" }.value
    }

    /// What it was about, or nil without Apple Intelligence.
    func topics(of conversation: Conversation) async -> String? { try? await store.topics(of: conversation, with: ModelTopicReader()) }

    /// The latest between you, or nil without Apple Intelligence.
    func summary(of subject: PersonSummary.Subject) async -> String? { try? await store.summary(of: subject, with: ModelTopicReader(), now: now) }

    /// The people who match. Everyone is in memory, so this doesn't wait for
    /// the database, which an import or a slower search may be using.
    func searchPeople(_ text: String) async -> [PersonSummary] {
        let graph = graph, everyone = people + allUnnamed
        return await Task.detached { graph.summaries(matching: text, among: everyone) }.value
    }

    /// The notes, events and messages that match.
    func searchContents(_ text: String) async -> SearchResults {
        let store = store, now = now
        return await Task.detached { (try? store.searchContents(text, now: now)) ?? SearchResults() }.value
    }

    /// "This Mac", "your iPhone" or the device's own name.
    func deviceName(_ id: String) -> String {
        guard let device = overview.names[id] else { return "another device" }
        if device.isThisDevice { return "this \(Self.device)" }
        return ["Mac", "iPhone", "iPad"].contains(device.name) ? "your \(device.name)" : device.name
    }

    // MARK: Changing

    /// An answer given on the review list, kept so it can be taken back.
    struct Decision: Identifiable {
        let id = UUID()
        /// Nil when it was about an event, or someone without a name.
        let item: ReviewItem?
        let text: String
        /// The number or account it was about.
        var identity: Identity?
        /// What was added to someone, which Contacts may not have.
        var addition: Addition?
        /// The one that this only asks about in Contacts.
        var follows: UUID?
        /// Nil when there is nothing to save to Contacts.
        var contact: ContactStep?
        let undo: (() throws -> Void)?
        /// Changed details need no answer, except about Contacts.
        var isOnlyForContacts: Bool { item == nil && undo == nil }
    }

    /// What someone got, or what was changed or taken off them.
    struct Addition {
        let person: EntityID
        let details: ContactDetails
        /// The number that had no name, and when it was last in touch.
        var identity: Identity?
        var lastContact: Date?
    }

    /// How far saving to Contacts is.
    enum ContactStep {
        case looking
        /// Without a change, the app may not look into Contacts yet.
        case offered(ContactChange?)
        case saving
        case saved(SavedContact)
        case onlyHere

        /// Whether it is over, and only Undo is left.
        var isSettled: Bool {
            switch self { case .saved, .onlyHere: true; case .looking, .offered, .saving: false }
        }
        /// Whether Contacts was changed, or is about to be.
        var isSaved: Bool {
            switch self { case .saved, .saving: true; case .looking, .offered, .onlyHere: false }
        }
    }

    /// What to do about Contacts, when the user already said.
    enum ContactAnswer { case save, onlyHere }

    private(set) var decisions: [Decision] = []
    /// Without earlier answers about the same number or account. They no
    /// longer hold, until the later one is taken back.
    var standing: [Decision] {
        var seen: Set<Identity> = []
        return decisions.filter { $0.identity.map { seen.insert($0).inserted } ?? true }
    }
    /// Questions that were answered and asked again.
    private var reopened: [ReviewItem] = [] { didSet { syncModel.appQuestions = conflicts.count } }

    /// `adding` is what this gives a person, to save to Contacts as well.
    /// Returns the decision's identifier, unless there is nothing to take back.
    @discardableResult
    func decide(_ item: ReviewItem?, _ text: String, about identity: Identity? = nil, adding addition: Addition? = nil, answer: ContactAnswer? = nil, _ action: () throws -> Void, undo: (() throws -> Void)? = nil) -> UUID? {
        var made: UUID?
        perform {
            try action()
            reopened.removeAll { $0.id == item?.id }
            var decision = Decision(item: item, text: text, identity: identity, addition: addition, undo: undo)
            let saves = addition?.details.isEmpty == false && !contacts.isOff
            if saves { decision.contact = answer == .onlyHere ? .onlyHere : .looking }
            if !saves, decision.isOnlyForContacts { return }
            decisions.insert(decision, at: 0)
            made = decision.id
            if saves, answer != .onlyHere, let addition { Task { await offer(addition, for: decision.id, answer: answer) } }
        }
        return made
    }

    /// Says yes to whether an account belongs to someone.
    func link(_ identity: Identity, to person: Person, answering item: ReviewItem) {
        let addition = Addition(person: person.id, details: identity.contactDetails(in: graph))
        link(identity, answering: item, "\(graph.name(of: identity)) is \(person.name)", adding: addition)
    }

    /// Gives an account to the person in `addition`.
    func link(_ identity: Identity, answering item: ReviewItem? = nil, _ text: String, adding addition: Addition) {
        let store = store
        var linked: LinkChange?
        decide(item, text, about: identity, adding: addition) {
            linked = try store.link(identity, to: addition.person)
        } undo: {
            if let linked { try store.undo(linked) }
        }
    }

    /// Takes an account off someone it was linked to by mistake. `other` is
    /// whose it is, if that is known. Returns the decision's identifier.
    func unlink(_ identity: Identity, from person: Person, movingTo other: Person? = nil) -> UUID? {
        let name = graph.name(of: identity), store = store
        var unlinked: LinkChange?
        let made = decide(nil, other.map { "\(name) is \($0.name)" } ?? "\(name) isn’t \(person.name)", about: identity, adding: other.map { Addition(person: $0.id, details: identity.contactDetails(in: graph)) }) {
            unlinked = try store.unlink(identity, movingTo: other?.id)
        } undo: {
            if let unlinked { try store.undo(unlinked) }
        }
        // It may still be on their contact.
        if let made, [.phone, .email].contains(identity.kind), person.contactIdentities.contains(identity),
           let asked = decide(nil, person.name, adding: Addition(person: person.id, details: ContactDetails(edits: [.identity(identity, to: nil)])), {}),
           let index = decisions.firstIndex(where: { $0.id == asked }) {
            decisions[index].follows = made
        }
        return made
    }

    /// Gives someone a new number or address in place of an old one.
    func replace(_ old: Identity, with new: Identity, of person: Person) {
        let store = store
        var made: LinkChange?
        decide(nil, "\(old.formatted) is now \(new.formatted)", about: new, adding: Addition(person: person.id, details: ContactDetails(identities: [new], edits: [.identity(old, to: new)]))) {
            made = try store.replace(old, byNew: new)
        } undo: {
            if let made { try store.undo(made) }
        }
    }

    func useAgain(_ identity: Identity, of person: Person) {
        let store = store
        var made: LinkChange?
        decide(nil, "\(person.name) uses \(identity.formatted) again", about: identity, adding: Addition(person: person.id, details: ContactDetails(identities: [identity]))) {
            made = try store.useAgain(identity)
        } undo: {
            if let made { try store.undo(made) }
        }
    }

    /// Shows a photo that was just chosen, and asks whether it goes to Contacts.
    func setPhoto(_ photo: PreparedPhoto, of person: Person) {
        perform {
            try store.setPhoto(photo, of: person.id)
            forgetPhotoCards(for: person) { $0.contact?.isSaved != true }
            guard let chosen = try store.graph().person(person.id)?.photo else { return }
            decide(nil, person.name, adding: Addition(person: person.id, details: ContactDetails(photo: chosen))) {}
        }
    }

    func removePhoto(of person: Person) {
        perform {
            try store.removePhoto(of: person.id)
            // A new card asks about one that is in Contacts.
            forgetPhotoCards(for: person) { _ in true }
        }
    }

    /// Takes away cards about a photo that isn't shown any more.
    private func forgetPhotoCards(for person: Person, where isOver: (Decision) -> Bool) {
        decisions.removeAll { decision in
            guard let addition = decision.addition, person.members.contains(addition.person), addition.details.photo?.source == .picked else { return false }
            return isOver(decision)
        }
    }

    /// Deletes people from this app. Contacts keeps them.
    func delete(_ people: [Person]) {
        perform {
            try store.deletePeople(Set(people.map(\.id)))
            let members = Set(people.flatMap(\.members))
            decisions.removeAll { $0.addition.map { members.contains($0.person) } ?? false }
        }
    }

    func undo(_ decision: Decision) {
        guard case let .saved(saved) = decision.contact, let person = decision.addition?.person else {
            takeBack(decision)
            return
        }
        setStep(.saving, of: decision.id)
        Task {
            // First in Contacts, while the app still knows whose it is.
            if let problem = await contacts.undo([person: saved]).problems.values.first {
                self.problem = "Couldn’t undo it in Contacts. \(ContactsModel.explain(problem))"
                setStep(.saved(saved), of: decision.id)
            } else { takeBack(decision) }
        }
    }

    private func takeBack(_ decision: Decision) {
        perform {
            try decision.undo?()
            // Nobody needs an answer about Contacts any more.
            decisions.removeAll { $0.id == decision.id || $0.follows == decision.id && $0.contact?.isSaved == false }
            // Two devices no longer disagree, so the store won't ask again.
            if let item = decision.item, item.isConflict { reopened.append(item) }
        }
    }

    // MARK: Saving to Contacts

    private func setStep(_ step: ContactStep?, of decision: UUID) {
        guard let index = decisions.firstIndex(where: { $0.id == decision }) else { return }
        decisions[index].contact = step
        if step == nil, decisions[index].isOnlyForContacts { decisions.remove(at: index) }
    }

    private func offer(_ addition: Addition, for decision: UUID, answer: ContactAnswer?) async {
        if answer == .save, contacts.permission == .notAsked { await contacts.allow() }
        switch contacts.permission {
        case .denied: setStep(nil, of: decision)
        case .notAsked: setStep(.offered(nil), of: decision)
        case .allowed:
            guard let change = await contacts.change(for: addition.person, adding: addition.details) else { return setStep(nil, of: decision) }
            if case .unclear = change.target { return setStep(.offered(change), of: decision) }
            // Always is for adding and changing. Taking something out is asked.
            if answer == .save || contacts.saving == .always && !change.details.takesOut { await save(change, for: decision) } else { setStep(.offered(change), of: decision) }
        }
    }

    /// Says yes to an offer. `contact` is the one that was picked, if there
    /// were several.
    func saveToContacts(_ decision: Decision, contact: String? = nil, asNew: Bool = false) {
        guard case let .offered(change) = decision.contact, let addition = decision.addition else { return }
        setStep(.saving, of: decision.id)
        Task {
            guard let change else { return await offer(addition, for: decision.id, answer: .save) }
            if contact != nil || asNew { await save(change, to: contact, for: decision.id) } else { await save(change, for: decision.id) }
        }
    }

    /// Takes what came from someone else's account out of Contacts.
    func remove(_ leftover: ContactLeftover) async {
        do { try await contacts.remove(leftover) } catch { problem = "Couldn’t take it out of Contacts. \(ContactsModel.explain(error))" }
    }

    func keepOnlyHere(_ decision: Decision) { setStep(.onlyHere, of: decision.id) }

    private func save(_ change: ContactChange, for decision: UUID) async {
        if case let .existing(entry) = change.target { await save(change, to: entry.id, for: decision) } else { await save(change, to: nil, for: decision) }
    }

    private func save(_ change: ContactChange, to contact: String?, for decision: UUID) async {
        setStep(.saving, of: decision)
        do {
            let report = try await contacts.save([.init(change, to: contact)])
            if let problem = report.problems.values.first { throw problem }
            setStep(report.saved[change.person].map { .saved($0) }, of: decision)
        } catch {
            problem = "Couldn’t save \(change.name) to Contacts. \(ContactsModel.explain(error))"
            setStep(.offered(change), of: decision)
        }
    }

    /// Whether this device uses photos.
    var usesPhotos = true {
        didSet {
            guard usesPhotos != oldValue else { return }
            let isOn = usesPhotos
            perform { try store.setUsesPhotos(isOn) }
            // Nothing was read while they were off.
            if isOn { Task { await importNow() } }
            changePellicola()
        }
    }

    // MARK: Days

    /// Whether this build can share with Days. The demo only shows how.
    var canShareWithDays: Bool { isDemo || DaysShare.isAvailable }

    /// Whether Days gets the people. It's off at first, and turning it off
    /// takes away what Days got.
    var sharesWithDays = false {
        didSet {
            guard sharesWithDays != oldValue, !isDemo else { return }
            defaults.set(sharesWithDays, forKey: Self.sharesWithDaysKey)
            shareWithDays()
        }
    }
    private static let sharesWithDaysKey = "sharesWithDays"

    /// Whether it also gets the latest note about each of them.
    var sharesNotesWithDays = false {
        didSet {
            guard sharesNotesWithDays != oldValue, !isDemo else { return }
            defaults.set(sharesNotesWithDays, forKey: Self.sharesNotesWithDaysKey)
            shareWithDays()
        }
    }
    private static let sharesNotesWithDaysKey = "sharesNotesWithDays"

    /// Why Days doesn't have the latest, or still has what it shouldn't.
    private(set) var daysProblem: String?

    /// Writes the files for Days, or removes them. One at a time and in order,
    /// so they are never older than the settings. It also runs at every
    /// launch, because the app can stop before a file is gone.
    private func shareWithDays() {
        guard !isDemo, DaysShare.isAvailable else { return }
        let before = sharing
        sharing = Task {
            await before?.value
            let store = store, now = now, isOn = sharesWithDays, notes = sharesNotesWithDays
            do {
                try await Task.detached {
                    if isOn { try DaysShare.write(store.daysSnapshot(now: now, notes: notes), photos: store.daysPhotos(), reading: store.photos.data) } else { try DaysShare.remove() }
                }.value
                daysProblem = nil
            } catch {
                daysProblem = isOn ? "Couldn’t update what Days has. \(error)" : "Couldn’t take away what Days has. \(error)"
            }
        }
    }

    /// How many events Days shares with this app here. Nil while it shares none.
    private(set) var daysEvents: Int?
    /// Why the events from Days aren't up to date.
    private(set) var daysEventsProblem: String?
    private var readingDays: Task<Void, Never>?
    private var daysEventsReadAt: Date?

    /// Takes in what Days shares, one at a time and in order. What can't be read
    /// changes nothing here.
    private func readDaysEvents() async {
        guard !isDemo, opening == .app, DaysShare.isAvailable else { return }
        let before = readingDays
        let task = Task {
            await before?.value
            let store = store, now = now, changedAt = DaysShare.eventsChangedAt
            let importsHistory = (try? await devicesSync.importsHistory) ?? false
            do {
                daysEvents = try await Task.detached {
                    guard let events = try DaysShare.events() else {
                        try store.dropDaysEvents(after: now, importsHistory: importsHistory)
                        return nil
                    }
                    try store.take(events)
                    return events.count
                }.value
                (daysEventsReadAt, daysEventsProblem) = (changedAt, nil)
            } catch { daysEventsProblem = "Couldn’t read the events from Days. \(error)" }
        }
        readingDays = task
        await task.value
    }

    // MARK: Pellicola

    /// Whether this build can share with Pellicola. The demo only shows how.
    var canShareWithPellicola: Bool { isDemo || PellicolaShare.isAvailable }

    /// Whether Pellicola gets the names. It's off at first, and turning it off
    /// takes away what Pellicola got.
    var sharesWithPellicola = false {
        didSet {
            guard sharesWithPellicola != oldValue else { return }
            if !isDemo { defaults.set(sharesWithPellicola, forKey: Self.sharesWithPellicolaKey) }
            changePellicola()
        }
    }
    private static let sharesWithPellicolaKey = "sharesWithPellicola"

    /// Whether people get the pictures that Pellicola shows for them. It's off at
    /// first, and turning it off brings back the photos from before.
    var usesPellicolaPhotos = false {
        didSet {
            guard usesPellicolaPhotos != oldValue else { return }
            if !isDemo { defaults.set(usesPellicolaPhotos, forKey: Self.usesPellicolaPhotosKey) }
            changePellicola()
        }
    }
    private static let usesPellicolaPhotosKey = "usesPellicolaPhotos"

    private var wantsPortraits: Bool { sharesWithPellicola && usesPellicolaPhotos && usesPhotos }

    private func changePellicola() {
        shareWithPellicola()
        Task { await readPellicolaPhotos() }
    }

    /// Why Pellicola doesn't have the latest, or still has what it shouldn't.
    private(set) var pellicolaProblem: String?

    /// Writes the file for Pellicola, or removes it, as `shareWithDays` does.
    private func shareWithPellicola() {
        guard !isDemo, PellicolaShare.isAvailable else { return }
        let before = sharingWithPellicola
        sharingWithPellicola = Task {
            await before?.value
            let store = store, now = now, isOn = sharesWithPellicola, portraits = wantsPortraits
            do {
                try await Task.detached {
                    if isOn { try PellicolaShare.write(store.pellicolaNames(now: now, portraits: portraits)) } else { try PellicolaShare.remove() }
                }.value
                pellicolaProblem = nil
            } catch {
                pellicolaProblem = isOn ? "Couldn’t update what Pellicola has. \(error)" : "Couldn’t take away what Pellicola has. \(error)"
            }
        }
    }

    /// Whom Pellicola has photos of. Nil while it hasn't said so.
    private(set) var pellicolaPhotos: PellicolaPhotos?
    /// Why the photos from Pellicola aren't up to date.
    private(set) var pellicolaPhotosProblem: String?
    private var pellicolaPhotosReadAt: Date?
    private var readingPellicola: Task<Void, Never>?

    /// Reads whom Pellicola has photos of, and its pictures of them. One at a time
    /// and in order, so the settings always win. What can't be read changes
    /// nothing here.
    private func readPellicolaPhotos() async {
        let before = readingPellicola
        let task = Task {
            await before?.value
            guard opening == .app else { return }
            let store = store, isOn = sharesWithPellicola, portraits = wantsPortraits
            #if DEBUG
            if isDemo {
                pellicolaPhotos = isOn ? DemoData.pellicolaPhotos : nil
                perform { try store.takePortraits(portraits ? DemoData.pellicolaPhotos : nil, reading: DemoData.portrait) }
                return
            }
            #endif
            guard !isDemo else { return }
            // Pellicola removes its files only when it runs next.
            let changedAt = isOn ? PellicolaShare.photosChangedAt : nil
            do {
                let photos = try await Task.detached { isOn ? try PellicolaShare.photos() : nil }.value
                pellicolaPhotos = photos
                try await Task.detached { try store.takePortraits(portraits ? photos : nil, reading: PellicolaShare.portrait) }.value
                (pellicolaPhotosProblem, pellicolaPhotosReadAt) = (nil, changedAt)
            } catch { pellicolaPhotosProblem = "Couldn’t read the photos from Pellicola. \(error)" }
        }
        readingPellicola = task
        await task.value
    }

    func openPhotos(_ link: URL, with openURL: OpenURLAction) {
        #if os(macOS)
        // Without this, macOS shows a message of its own as well.
        guard NSWorkspace.shared.urlForApplication(toOpen: link) != nil else {
            problem = "Couldn’t open Pellicola"
            return
        }
        #endif
        // macOS answers on a background thread.
        openURL(link) { @Sendable accepted in
            Task { @MainActor in if !accepted { self.problem = "Couldn’t open Pellicola" } }
        }
    }

    /// Runs an edit, and shows a message if it fails.
    func perform(_ body: () throws -> Void) {
        do { try body() } catch { problem = "Couldn’t save. \(error)" }
    }

    // MARK: Importing

    /// Sources that stay empty until the person does something about it.
    var accountsNeedingYou: Int {
        let problems = importReport?.problems ?? [:]
        // One switch allows both messages and calls.
        let onThisMac = [[ImportSource.contacts], [.messages, .calls], [.calendar]].count { $0.contains { problems[$0] == .notAllowed } }
        #if os(macOS)
        return onThisMac + mail.accountsNeedingYou + (signal.need == nil ? 0 : 1) + (linkedIn.needsYou ? 1 : 0)
        #else
        return onThisMac + mail.accountsNeedingYou
        #endif
    }

    func lastUpdated(_ date: Date?) -> String {
        guard let date else { return "Not updated yet" }
        return "Last updated " + (phrases.days(from: date, to: now) == 0 ? phrases.time(date) : phrases.moment(date))
    }

    /// `isAsked` is for when someone is waiting for it.
    func importNow(isAsked: Bool = false) async {
        guard !isDemo, importedSoFar == nil else { return }
        // Another Mac may be the one that imports.
        if (try? await devicesSync.importsHistory) == false { return }
        importedSoFar = 0
        let importer = Importer(store: store)
        let report = await Task.detached {
            importer.run { count in Task { @MainActor in if self.importedSoFar != nil { self.importedSoFar = count } } }
        }.value
        importReport = report
        importedAt = Date()
        importedSoFar = nil
        #if os(macOS)
        await signal.update()
        #endif
        await readSignals()
        await sync()
        // LinkedIn and a mailbox can take minutes the first time.
        #if os(macOS)
        await linkedIn.update(isAsked: isAsked)
        #endif
        await mail.update()
        await sync()
    }

    /// Looks for questions and plans in messages that haven't been judged yet.
    func readSignals() async {
        // Someone may be turned on while others are still being read.
        guard signalsLeft == nil else { readsAgain = true; return }
        guard !isDemo, OnDeviceModel.problem == nil else { return }
        repeat {
            readsAgain = false
            signalsLeft = 0
            try? await store.readSignals(with: ModelSignalReader(), now: now) { left in
                Task { @MainActor in if self.signalsLeft != nil { self.signalsLeft = left } }
            }
        } while readsAgain
        signalsLeft = nil
    }

    // MARK: Syncing

    func sync() async {
        await syncModel.sync()
        // The history of another device may know less than Days does here.
        await readDaysEvents()
        #if os(iOS)
        await readSignals()
        #endif
    }

    /// In the background, iOS may stop the app as soon as this returns, so it
    /// waits for the history and the photos too.
    private func syncAfterPush() async {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .background else { return await sync() }
        await syncModel.syncWithFiles()
        await readDaysEvents()
        await readSignals()
        #else
        await sync()
        #endif
    }

    func refreshDevices() async {
        if let overview = try? await devicesSync.overview(), overview != self.overview { self.overview = overview }
    }

    /// Lets another Mac import from now on.
    func setImporter(_ device: String) {
        Task {
            do { try await devicesSync.makeImporter(device) } catch { problem = SyncText(app: .people).text(for: error) }
            await refreshDevices()
        }
    }

    #if DEBUG
    /// Fills in what the demo can't get from a real sync.
    func showDemo(syncedAt: Date) async {
        await syncModel.start()
        await refreshDevices()
        importedAt = syncedAt.addingTimeInterval(-1320)
    }

    /// Opens what Scripts/screenshots.sh asks for, once there is someone.
    func showDemoNote() async {
        while people.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        switch UserDefaults.standard.string(forKey: "write") {
        case "call": writing = NoteDraft(.call(.phone), about: [DemoData.elise], on: now, text: DemoData.callNote)
        case "note": writing = NoteDraft(on: now, text: DemoData.lunchNote)
        case "empty": writing = NoteDraft(on: now)
        case "meeting": if let nudge = missingNotes.first { writing = draft(about: nudge) }
        default: break
        }
        if UserDefaults.standard.bool(forKey: "placing") { isPlacing = true }
        if UserDefaults.standard.bool(forKey: "pellicola") { sharesWithPellicola = true }
        if UserDefaults.standard.bool(forKey: "portraits") { usesPellicolaPhotos = true }
        // One was called, and another put off.
        let picks = daily.picks
        switch UserDefaults.standard.string(forKey: "settled") {
        case "some" where picks.count > 1:
            perform { try store.recordOutreach(to: picks[0].id, by: .phone, at: now) }
            putOff(picks[1].nudge, until: tomorrow)
        case "all":
            for pick in picks { dismiss(pick.nudge) }
        default: break
        }
    }
    #endif
}
