import Foundation
import PeopleImport
import PeopleKit
import SwiftUI

/// What the screens show, kept up to date with the store.
@Observable
final class AppModel {
    enum SyncStatus: Equatable {
        /// This build has no iCloud access and no test folder.
        case unavailable
        case checking
        /// No device in this account has sync yet.
        case off
        /// Another device has it, and this one can join.
        case found
        case on
        case offline(String)
        case problem(String)
        /// Someone deleted the app's data in iCloud's settings.
        case cleared
        /// Someone signed in to another iCloud account on this device.
        case accountChanged
        case removed

        var isJoined: Bool {
            switch self { case .on, .offline, .problem, .cleared, .accountChanged: true; default: false }
        }
    }

    let store: PeopleStore
    let devicesSync: PeopleSync?
    private let cloud: CloudKitObjectStore?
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
    private(set) var letters: [LetterSection] = []
    private var waysToReach: [EntityID: [Reaching.Option]] = [:]
    private(set) var digest = Digest()
    private(set) var agenda = Agenda()
    private var allUnnamed: [PersonSummary] = []
    /// Events that are over and still need to hear who was there.
    private(set) var openEvents: [Event] = []
    private var openReview: [ReviewItem] = []
    var review: [ReviewItem] { reopened + openReview.filter { item in !reopened.contains { $0.id == item.id } } }
    /// Conflicts between devices are under Sync, and everything else is under To review.
    var conflicts: [ReviewItem] { review.filter(\.isConflict) }
    var matches: [ReviewItem] { review.filter { !$0.isConflict } }
    /// Numbers and addresses without a person. Those with a likely one are in `matches`.
    var unnamed: [PersonSummary] {
        let guessed = Set(matches.compactMap { if case let .knownName(identity, _, _) = $0 { PersonSummary.Subject.unnamed(identity) } else { nil } })
        return allUnnamed.filter { !guessed.contains($0.id) }
    }
    var toReview: Int { matches.count + unnamed.count + openEvents.count }
    private(set) var settled: [SettledChange] = []
    private(set) var waitingEdits = 0
    /// Goes up whenever anything above changes.
    private(set) var revision = 0

    private(set) var syncStatus = SyncStatus.checking
    private(set) var isSyncing = false
    /// The devices, and what they have to ask.
    private(set) var overview = SyncOverview()
    /// Whether the app's own sync was on here, before SyncKit.
    private(set) var hadOlderSync = false
    var devices: [SyncDevice] { overview.devices }
    var history: HistoryProgress { overview.history }
    var lastSynced: Date? { overview.lastSynced }
    var recoverySavedAt: Date? { overview.recoveryCodeSavedAt }
    /// What the person has to decide on the sync page.
    var syncDecisions: Int { conflicts.count + overview.questions.count }

    private(set) var importReport: ImportReport?
    private(set) var importedAt: Date?
    private(set) var importedSoFar: Int?
    /// How many messages the on-device model still has to judge. Nil when it
    /// isn't running.
    private(set) var signalsLeft: Int?
    private var readsAgain = false

    /// Set when an edit fails, and shown as an alert.
    var problem: String?
    /// Opened another app for this person, and waiting to hear if it worked.
    var opened: OpenedApp?

    struct OpenedApp: Equatable {
        var person: EntityID
        var channel: Channel
    }

    private var reloading: Task<Void, Never>?
    private var loadedAt = Date.distantPast
    private var pendingSync: Task<Void, Never>?

    /// `folder` is where the app keeps its files.
    init(store: PeopleStore, sync: PeopleSync?, cloud: CloudKitObjectStore? = nil, mail: MailImporter? = nil, linkedIn: LinkedInImporter? = nil, folder: URL? = nil, pretendContacts: PretendContacts? = nil, isDemo: Bool = false) {
        self.store = store
        devicesSync = sync
        self.cloud = cloud
        self.mail = MailModel(importer: mail)
        contacts = ContactsModel(store: store, folder: folder, pretend: pretendContacts)
        #if os(macOS)
        signal = SignalModel(importer: folder.map { SignalImporter(store: store, folder: $0) })
        self.linkedIn = LinkedInModel(importer: linkedIn)
        #endif
        self.isDemo = isDemo
        usesPhotos = (try? store.usesPhotos) ?? true
    }

    /// - Parameter withoutSyncCopy: goes on after SyncKit's copy couldn't be
    ///   read (``PeopleSync/setCopyAside(_:folder:now:)``).
    static func make(withoutSyncCopy: Bool = false) throws -> AppModel {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { return try DemoData.model() }
        #endif
        let bundle = Bundle.main.bundleIdentifier ?? "people"
        let secrets = KeychainSecretStore(service: bundle)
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
        let cloud = cloudObjects(folder: syncFolder, secrets: secrets)
        let sync = try (cloud.map { $0 as any ObjectStore } ?? testObjects).map { objects in
            try PeopleSync(store: store, folder: syncFolder, objects: objects, secrets: secrets, deviceName: deviceName, deviceKind: device.lowercased())
        }
        return AppModel(store: store, sync: sync, cloud: cloud, mail: try MailImporter(store: store, secrets: secrets), linkedIn: try LinkedInImporter(store: store, secrets: secrets), folder: folder)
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

    /// iCloud, where the build has access to it.
    private static func cloudObjects(folder: URL, secrets: KeychainSecretStore) -> CloudKitObjectStore? {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["PeopleCloud"] as? String == "YES", let container = info["PeopleCloudContainer"] as? String else { return nil }
        return CloudKitObjectStore(container: container, folder: folder, secrets: secrets)
    }

    /// Debug builds without iCloud can use a folder both the Mac app and the
    /// Simulator can reach. Each bundle ID has its own.
    private static var testObjects: (any ObjectStore)? {
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        FolderObjectStore(folder: URL(filePath: "/Users/Shared/PeopleSyncTest").appending(path: Bundle.main.bundleIdentifier ?? "people"))
        #else
        nil
        #endif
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

    /// The SF Symbol for a kind of device.
    static func symbol(of device: String) -> String {
        switch device { case "Mac": "laptopcomputer"; case "iPad": "ipad"; default: "iphone" }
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
            Task { await contacts.refresh() }
            return
        }
        Task { await contacts.follow() }
        AppDelegate.onRemoteChange = { [weak self] in await self?.sync() }
        Task {
            await checkSync()
            try? await cloud?.subscribe()
        }
        #if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        Task {
            await Importer.requestAccess()
            await contacts.refresh()
            while !Task.isCancelled { await importNow(); try? await Task.sleep(for: .seconds(15 * 60)) }
        }
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
        // Notifications can be late or missing, so also look now and then.
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                // A new day has other events, birthdays and reminders.
                if !Calendar.current.isDate(loadedAt, inSameDayAs: now) { reload() }
                await sync()
            }
        }
    }

    // MARK: Reading

    private func storeChanged() {
        reload()
        // Send edits soon, but not after every keystroke.
        guard (try? store.entities.waitingEdits) ?? 0 > 0, syncStatus.isJoined else { return }
        pendingSync?.cancel()
        pendingSync = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { await sync() }
        }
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
                    return (try store.graph(), people, LetterSection.sections(people), try store.ways(now: now), try store.unnamed(now: now), try store.openEvents(now: now),
                            try store.digest(now: now), try store.agenda(now: now), try store.reviewItems(),
                            try store.entities.settled(since: now.addingTimeInterval(-7 * 86400)), try store.entities.waitingEdits)
                }.value
                (graph, people, letters, waysToReach, allUnnamed, openEvents, digest, agenda, openReview, settled, waitingEdits) = result
                loadedAt = now
                revision += 1
                await contacts.compare()
                #if os(iOS)
                if !isDemo { DailyReminder.reschedule(store: store) }
                #endif
            } catch { problem = "\(error)" }
        }
    }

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
                if accepted { self.opened = opened } else { self.problem = "Couldn’t open \(opened.channel.name)" }
            }
        }
    }

    func timeline(_ subject: PersonSummary.Subject, kind: TimelineEntry.Kind?, matching query: String, limit: Int) async -> Timeline {
        let store = store, now = now
        return await Task.detached { (try? store.timeline(subject, kind: kind, matching: query, now: now, limit: limit)) ?? Timeline() }.value
    }

    func log(_ kind: TimelineEntry.Kind?, limit: Int) async -> Timeline {
        let store = store, now = now
        return await Task.detached { (try? store.log(kind, now: now, limit: limit)) ?? Timeline() }.value
    }

    func event(_ id: String) async -> Event? {
        let store = store, now = now
        return await Task.detached { try? store.event(id, now: now) }.value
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

    func search(_ text: String) async -> SearchResults {
        let store = store, now = now
        return await Task.detached { (try? store.search(text, now: now)) ?? SearchResults() }.value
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
        /// Nil when there is nothing to save to Contacts.
        var contact: ContactStep?
        let undo: (() throws -> Void)?
        /// Changed details need no answer, except about Contacts.
        var isOnlyForContacts: Bool { item == nil && undo == nil }
    }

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
    private var reopened: [ReviewItem] = []

    /// `adding` is what this gives a person, to save to Contacts as well.
    /// Returns the decision's identifier, unless there is nothing to take back.
    @discardableResult
    func decide(_ item: ReviewItem?, _ text: String, about identity: Identity? = nil, adding addition: Addition? = nil, answer: ContactAnswer? = nil, _ action: () throws -> Void, undo: (() throws -> Void)? = nil) -> UUID? {
        var made: UUID?
        perform {
            try action()
            reopened.removeAll { $0.id == item?.id }
            var decision = Decision(item: item, text: text, identity: identity, addition: addition, undo: undo)
            let saves = addition?.details.isEmpty == false && contacts.saving != .never && contacts.permission != .denied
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
        return decide(nil, other.map { "\(name) is \($0.name)" } ?? "\(name) isn’t \(person.name)", about: identity, adding: other.map { Addition(person: $0.id, details: identity.contactDetails(in: graph)) }) {
            unlinked = try store.unlink(identity, movingTo: other?.id)
        } undo: {
            if let unlinked { try store.undo(unlinked) }
        }
    }

    /// Deletes someone from this app. Contacts keeps them.
    func delete(_ person: Person) {
        perform {
            try store.deletePerson(person.id)
            decisions.removeAll { $0.addition.map { person.members.contains($0.person) } ?? false }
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
            decisions.removeAll { $0.id == decision.id }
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
            if answer == .save || contacts.saving == .always { await save(change, for: decision) } else { setStep(.offered(change), of: decision) }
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
        if let devicesSync, (try? await devicesSync.importsHistory) == false { return }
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

    func checkSync() async {
        guard let devicesSync else { syncStatus = .unavailable; return }
        switch await devicesSync.phase {
        case .on, .catchingUp:
            syncStatus = .on
            await refreshSyncDetails()
            await sync()
        case .removed:
            syncStatus = .removed
            await followAccount()
        case .off:
            hadOlderSync = (try? await devicesSync.hadOlderSync) ?? false
            do { syncStatus = try await vaultExists(devicesSync) ? .found : .off } catch { syncStatus = Self.status(for: error, joined: false) }
        }
    }

    /// Whether another device has sync, in the account that is signed in now.
    /// This device has nothing in the old one, so there's nothing to ask.
    private func vaultExists(_ sync: PeopleSync) async throws -> Bool {
        do { return try await sync.vaultExists() } catch is CloudAccountChanged {
            try await startStoreAgain()
            return try await sync.vaultExists()
        }
    }

    /// Notices another account while this device isn't in sync, before the
    /// person adds it.
    private func followAccount() async {
        guard let devicesSync else { return }
        do { _ = try await devicesSync.vaultExists() } catch is CloudAccountChanged {
            guard (try? await startStoreAgain()) != nil else { return }
            if syncStatus == .found { await checkSync() }
        } catch {}
    }

    func sync() async {
        guard let devicesSync, !isDemo else { return }
        switch await devicesSync.phase {
        case .on, .catchingUp: break
        case .off, .removed:
            if syncStatus == .found || syncStatus == .removed { await followAccount() } else if !syncStatus.isJoined { await checkSync() }
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let report = try await devicesSync.sync { progress in Task { @MainActor in self.overview.history = progress } }
            syncStatus = Self.status(for: report)
        } catch { syncStatus = Self.status(for: error, joined: true) }
        await refreshSyncDetails()
        #if os(iOS)
        await readSignals()
        #endif
    }

    func refreshSyncDetails() async {
        guard let devicesSync, let overview = try? await devicesSync.overview() else { return }
        self.overview = overview
        waitingEdits = (try? store.entities.waitingEdits) ?? 0
    }

    private static func status(for report: SyncReport) -> SyncStatus {
        if report.needsNewerApp { return status(for: SyncError.needsNewerApp, joined: true) }
        if report.isLeftOut { return .problem("Another device changed the list of devices at the same moment. If this stays, add this device again.") }
        return report.rejected.isEmpty ? .on : .problem("Some synced data couldn’t be verified and was skipped.")
    }

    private static func status(for error: any Error, joined: Bool) -> SyncStatus {
        switch error {
        case let ObjectStoreError.unavailable(reason): .offline(reason)
        case is CloudDataCleared: .cleared
        case is CloudAccountChanged: .accountChanged
        case is CancellationError: joined ? .on : .checking
        case SyncError.removed: .removed
        case SyncError.keyringStalemate: .problem("Your edits wait on this device")
        case SyncError.needsNewerApp: .problem("Another device has a newer version of People. Update this one.")
        default: .problem(explain(error))
        }
    }

    /// Does something with the devices, and shows a message if it fails.
    /// Returns whether it worked.
    @discardableResult
    func manage(_ work: (PeopleSync) async throws -> Void) async -> Bool {
        guard let devicesSync else { return false }
        do {
            try await work(devicesSync)
            await refreshSyncDetails()
            return true
        } catch is CancellationError { return false } catch {
            problem = Self.explain(error)
            return false
        }
    }

    func turnOnSync(with code: RecoveryCode) async -> Bool {
        guard let devicesSync else { return false }
        do {
            try await devicesSync.start(savedCode: code)
        } catch SyncError.alreadySetUp {
            syncStatus = .found
            return false
        } catch {
            // It may be on all the same, and only the first sync failed. The
            // code counts then.
            guard await devicesSync.phase == .on else {
                problem = "Couldn’t start sync. \(Self.explain(error))"
                return false
            }
        }
        await joined()
        return true
    }

    /// Sets sync up again with a new code, because the old one is lost.
    func startOver(with code: RecoveryCode) async -> Bool {
        guard await manage({ try await $0.startOver(savedCode: code) }) else { return false }
        await sync()
        return true
    }

    /// Goes on after the app's data was deleted in iCloud's settings, or in the
    /// account that is signed in now. Everything goes up again.
    func turnOnAgain() async {
        await manage { _ in try await startStoreAgain() }
        await sync()
    }

    private func startStoreAgain() async throws {
        guard let cloud else { return }
        try await cloud.startAgain()
        // Notifications belong to the data that was deleted, or to the account.
        try? await cloud.subscribe()
    }

    static func explain(_ error: any Error) -> String {
        switch error {
        case let ObjectStoreError.unavailable(reason): reason + "."
        case SyncError.wrongCode: "Wrong recovery code."
        case SyncError.codeExpired: "The code has expired."
        case SyncError.notSetUp: "No sync data in this iCloud account."
        case SyncError.untrusted: "The reply didn’t come from your other device."
        case SyncError.notReady: "This device is still syncing. Try again in a moment."
        case SyncError.incomplete, SyncError.keyringIncomplete: "iCloud doesn’t show everything yet. Try again in a few minutes."
        case SyncError.needsNewerApp: "Another device has a newer version of People. Update this one."
        case SyncError.keyringStalemate: "Your devices disagree. Enter your recovery code under Sync."
        case SyncError.notOnEverySide: "Your devices changed meanwhile. Enter the code again."
        case SyncError.unreadableCopy: "The copy that sync keeps on this device can’t be read."
        case is CloudDataCleared: "People’s data was deleted in iCloud’s settings."
        case is CloudAccountChanged: "Another iCloud account is signed in on this device."
        default: "\(error)"
        }
    }

    func joined() async {
        syncStatus = .on
        await refreshSyncDetails()
        await sync()
    }

    #if DEBUG
    /// Fills in what the demo can't get from a real sync.
    func showDemo(syncedAt: Date) async {
        await refreshSyncDetails()
        // Pictures of what sync only asks when something is wrong.
        if UserDefaults.standard.string(forKey: "sync") == "questions", let other = devices.last {
            overview.questions = [.removedButThere(id: other.id, name: "Old iPhone"), .disagreement(stopsSync: true), .disagreement(stopsSync: false), .setUpTwice, .codeChanged(syncedAt),
                                  .quiet(id: other.id, name: "Old iPhone", since: syncedAt.addingTimeInterval(-99 * 86400))]
        }
        if UserDefaults.standard.string(forKey: "sync") == "codes" { overview.questions = [.disagreement(stopsSync: false)] }
        (importedAt, syncStatus) = (syncedAt.addingTimeInterval(-1320), UserDefaults.standard.string(forKey: "sync") == "account" ? .accountChanged : .on)
    }
    #endif
}
