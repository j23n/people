import Foundation
import PeopleImport
import PeopleKit

/// What Apple Contacts on this device lacks, and saving it there.
@Observable
final class ContactsModel {
    /// What happens when something about a person is added or changed in the app.
    enum Saving: String, CaseIterable {
        case ask, always, never

        var title: String {
            switch self { case .ask: "Ask each time"; case .always: "Always"; case .never: "Never" }
        }
    }

    private static let savingKey = "contacts.saving"
    private let store: PeopleStore
    private let access: any ContactsAccess
    private let saver: ContactSaver?
    /// The demo has made-up contacts, which nobody needs to allow.
    private let isPretend: Bool

    private(set) var permission = AppleContactsAccess.Permission.notAsked
    private(set) var changes: [ContactChange] = []
    /// What is on contacts from accounts that turned out to be someone else's.
    private(set) var leftovers: [EntityID: ContactLeftover] = [:]
    /// Whether nothing goes to Contacts, and nobody is asked either.
    var isOff: Bool { saving == .never || permission == .denied }
    private(set) var isSaving = false
    /// What the list saved last, until that is undone.
    private(set) var lastSaved: [EntityID: SavedContact] = [:]
    /// Why some of it couldn't be saved.
    private(set) var problems: [EntityID: SaveProblem] = [:]
    /// All contacts as they were before the app first added to them.
    private(set) var copy: URL?
    var saving: Saving { didSet { try? store.setSetting(Self.savingKey, to: saving.rawValue) } }

    private var book: AddressBook?
    private var comparisons = 0

    /// Without `folder` nothing is ever saved to the real contacts.
    init(store: PeopleStore, folder: URL?, pretend: PretendContacts? = nil) {
        let access: any ContactsAccess = pretend ?? AppleContactsAccess()
        let place = folder ?? (pretend == nil ? nil : URL.temporaryDirectory)
        let saver = place.map { ContactSaver(store: store, access: access, folder: $0) }
        (self.store, self.access, self.saver, isPretend) = (store, access, saver, pretend != nil)
        copy = pretend == nil ? saver?.copy : nil
        saving = (try? store.setting(Self.savingKey, as: String.self)).flatMap(Saving.init) ?? .ask
    }

    /// Keeps up with changes made in Contacts. Runs until it is cancelled.
    func follow() async {
        await refresh()
        for await _ in AppleContactsAccess.changes {
            // Changes often come in groups.
            try? await Task.sleep(for: .seconds(1))
            await refresh()
        }
    }

    /// Reads the contacts again, if the app may.
    func refresh() async {
        permission = isPretend ? .allowed : AppleContactsAccess.permission
        guard permission == .allowed else {
            book = nil
            changes = []
            leftovers = [:]
            return
        }
        let access = access
        if let book = await Task.detached(operation: { (try? access.entries()).map { AddressBook($0) } }).value { self.book = book }
        await compare()
    }

    /// Looks again at what is missing, after someone or something changed.
    func compare() async {
        guard let book else { return }
        comparisons += 1
        let this = comparisons, store = store
        let found = await Task.detached { (try? store.graph()).map { (changes: book.changes(for: $0), leftovers: book.leftovers(for: $0)) } }.value
        // A later one may have finished first.
        if this == comparisons { (changes, leftovers) = (found?.changes ?? [], found?.leftovers ?? [:]) }
    }

    /// Asks for access the first time. Later only the system's settings help.
    func allow() async {
        if !isPretend, AppleContactsAccess.permission == .notAsked { await AppleContactsAccess.askForPermission() }
        await refresh()
    }

    /// What to do in Contacts about something that was just added, changed or
    /// taken out.
    func change(for person: EntityID, adding added: ContactDetails) async -> ContactChange? {
        // The first reading may still be going on.
        if book == nil { await refresh() }
        guard let book else { return nil }
        let store = store
        return await Task.detached {
            guard let graph = try? store.graph(), let person = graph.person(person) else { return nil }
            return book.change(for: person, in: graph, adding: added)
        }.value
    }

    /// Throws when nothing could be saved at all.
    func save(_ items: [ContactSaver.Item]) async throws -> ContactSaver.Report {
        guard let saver else { throw SaveProblem.notAllowed }
        isSaving = true
        defer { isSaving = false }
        let report = try await Task.detached { try saver.save(items) }.value
        if !isPretend { copy = saver.copy }
        await refresh()
        return report
    }

    func undo(_ saved: [EntityID: SavedContact]) async -> ContactSaver.Report {
        guard let saver else { return ContactSaver.Report() }
        isSaving = true
        defer { isSaving = false }
        let report = await Task.detached { saver.undo(saved) }.value
        await refresh()
        return report
    }

    func remove(_ leftover: ContactLeftover) async throws {
        guard let saver else { throw SaveProblem.notAllowed }
        isSaving = true
        defer { isSaving = false }
        try await Task.detached { try saver.remove(leftover) }.value
        await refresh()
    }

    // MARK: The list

    func saveFromList(_ items: [ContactSaver.Item]) async throws {
        problems = [:]
        let report = try await save(items)
        (lastSaved, problems) = (report.saved, report.problems)
    }

    func undoList() async {
        let report = await undo(lastSaved)
        (lastSaved, problems) = (report.saved, report.problems)
    }

    static func explain(_ problem: any Error) -> String {
        switch problem as? SaveProblem {
        case .notAllowed: "No access to Contacts."
        case .gone: "The contact isn’t in Contacts any more."
        case .changed: "The contact has changed since. You can delete it in Contacts."
        case .hasNote: "Apple doesn’t let this app change a contact that has a note. Change it in Contacts yourself."
        case let .refused(reason): "Contacts refused it. \(reason)"
        case nil: "Couldn’t copy your contacts first, so nothing was saved. \(problem.localizedDescription)"
        }
    }
}
