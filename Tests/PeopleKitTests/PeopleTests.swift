import Foundation
import Testing
@testable import PeopleKit

struct IdentityTests {
    @Test func sameNumberWrittenDifferentlyIsOneIdentity() {
        let forms = ["0171 2345678", "+49 171 2345678", "+491712345678", "tel:+49-171-234-5678", "0049 171 2345678"]
        #expect(Set(forms.compactMap { Identity($0, region: "DE") }).count == 1)
        #expect(phone("0171 2345678").key == "phone:+491712345678")
    }

    @Test func emailsIgnoreCaseAndPrefix() {
        #expect(Identity("mailto:Owen@Example.com", region: "DE") == Identity("owen@example.com", region: "DE"))
    }

    @Test func sendersAndShortCodesAreKept() {
        #expect(Identity("DHL", region: "DE")?.kind == .sender)
        #expect(Identity("12345", region: "DE")?.kind == .phone)
        #expect(Identity("  ", region: "DE") == nil)
    }

    @Test func birthdaysWithAndWithoutYear() {
        #expect(Birthday("--02-14") == Birthday(month: 2, day: 14))
        #expect(Birthday("1986-12-23")?.text == "1986-12-23")
        #expect(Birthday(month: 2, day: 14).text == "--02-14")
        #expect(Birthday("nonsense") == nil)
        #expect(berlin.component(.day, from: Birthday(month: 2, day: 29).next(onOrAfter: date(2027, 1, 1), calendar: berlin)) == 1)
    }
}

struct ContactImportTests {
    let owen = ImportedContact(name: "Owen Achebe", birthday: Birthday(month: 2, day: 14), identities: [(phone("0171 2345678"), "mobile")])

    @Test func importingTwiceChangesNothing() throws {
        let store = try makeStore()
        try store.importContacts([owen])
        let edits = try store.entities.waitingEdits
        try store.importContacts([owen])
        #expect(try store.entities.waitingEdits == edits)
        #expect(try store.people().map(\.name) == ["Owen Achebe"])
    }

    @Test func renamedContactStaysTheSamePerson() throws {
        let store = try makeStore()
        try store.importContacts([owen])
        var renamed = owen
        renamed.name = "Owen Achebe-Smith"
        try store.importContacts([renamed])
        #expect(try store.people().map(\.name) == ["Owen Achebe-Smith"])
    }

    @Test func familySharingANumberStaysSeparate() throws {
        let store = try makeStore()
        let family = ["Anna Berg", "Ben Berg"].map { ImportedContact(name: $0, identities: [(phone("030 1234567"), "home")]) }
        try store.importContacts(family)
        try store.importContacts(family)
        #expect(try Set(store.people().map(\.name)) == ["Anna Berg", "Ben Berg"])
    }

    @Test func editsHereSurviveTheNextImport() throws {
        let store = try makeStore()
        try store.importContacts([owen])
        let id = try #require(try store.graph().people.keys.first)
        try store.edit(id) { try $0.set(Field.name, "Owen A.") }
        try store.importContacts([owen])
        #expect(try store.graph().person(id)?.name == "Owen A.")
    }

    @Test func numbersNamedByHandJoinTheContactThatAppearsLater() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen", identities: [phone("0171 2345678")])
        try store.importContacts([owen])
        #expect(try store.graph().people.keys.map(\.self) == [id])
        #expect(try store.graph().person(id)?.birthday?.month == 2)
    }

    @Test func anotherMacCreatesTheSamePeople() throws {
        let (a, b) = (try makeStore(), try makeStore())
        try a.importContacts([owen])
        try b.importContacts([owen])
        #expect(try a.graph().people.keys.map(\.self) == b.graph().people.keys.map(\.self))
    }

    @Test func deletedPeopleStayDeleted() throws {
        let store = try makeStore()
        try store.importContacts([owen])
        try store.delete(try #require(try store.graph().people.keys.first))
        try store.importContacts([owen])
        #expect(try store.graph().people.isEmpty)
    }
}

struct HistoryTests {
    @Test func listShowsLatestDirectContact() throws {
        let store = try makeStore()
        let owen = phone("0171 2345678"), stranger = phone("0171 9999999")
        try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.history.save([
            text("1", owen, "Hello", at: date(2026, 11, 1)),
            text("2", owen, "Lunch in January?", at: date(2026, 12, 1)),
            text("3", owen, "Hi all", at: date(2026, 12, 20), group: "hiking"),
            text("4", stranger, "Parcel is with your neighbour", at: date(2026, 12, 20)),
            HistoryItem(id: "5", channel: .phone, direction: .incoming, date: date(2026, 12, 21), participants: [owen], missed: true),
        ])
        store.didChange()
        let people = try store.people(now: date(2026, 12, 22))
        #expect(people.map(\.name) == [stranger.formatted, "Owen Achebe"])
        #expect(people.last?.lastContact?.headline == "Lunch in January?")
        let id = try #require(try store.graph().people.keys.first)
        #expect(try store.timeline(.person(id), now: date(2026, 12, 22)).entries.map(\.title) == ["Missed call", "Hi all", "Lunch in January?", "Hello"])
    }

    @Test func savingAgainAddsNothing() throws {
        let store = try makeStore()
        let item = text("1", phone("0171 2345678"), "Hello", at: date(2026, 1, 1))
        #expect(try store.history.save([item]) == 1)
        #expect(try store.history.save([item]) == 0)
        #expect(try store.history.count == 1)
    }

    @Test func searchFindsUnfinishedWordsWithoutAccents() throws {
        let store = try makeStore()
        try store.history.save([text("1", phone("0171 2345678"), "Frühstück am Samstag?", at: date(2026, 1, 1))])
        #expect(try store.history.search("fruhst").count == 1)
        #expect(try store.history.search("samstag fruhstuck").count == 1)
        #expect(try store.history.search("sonntag").isEmpty)
        #expect(try store.history.search("\" OR *").isEmpty)
        try store.history.delete(["1"])
        #expect(try store.history.search("fruhst").isEmpty)
    }

    @Test func editedMessageReplacesTheOldText() throws {
        let store = try makeStore()
        let owen = phone("0171 2345678")
        try store.history.save([text("1", owen, "Meet at six", at: date(2026, 1, 1))])
        try store.history.save([text("1", owen, "Meet at seven", at: date(2026, 1, 1))])
        #expect(try store.history.search("six").isEmpty)
        #expect(try store.history.search("seven").count == 1)
    }

    @Test func excludingErasesWhatWasKept() throws {
        let store = try makeStore()
        let owen = phone("0171 2345678")
        try store.history.save([text("1", owen, "Secret", at: date(2026, 1, 1))])
        try store.exclude(owen)
        #expect(try store.history.count == 0)
        #expect(try store.isExcluded(text("2", owen, "More", at: date(2026, 1, 2)), by: store.graph().exclusions))
    }
}

struct MergeTests {
    @Test func mergingCanBeUndone() throws {
        let store = try makeStore()
        let a = try store.addPerson(named: "Clara Novak", identities: [phone("0171 2345678")])
        let b = try store.addPerson(named: "Clara Nováková", identities: [Identity(.email, "clara@example.com")])
        try store.merge(b, into: a)
        #expect(try store.graph().people.count == 1)
        #expect(try store.graph().person(b)?.name == "Clara Novak")
        #expect(try store.graph().person(a)?.identities.count == 2)
        try store.separate(b)
        #expect(try store.graph().people.count == 2)
    }

    @Test func sameNameIsOnlySuggested() throws {
        let store = try makeStore()
        let a = try store.addPerson(named: "Jonas Meier"), b = try store.addPerson(named: "Meier, Jonas")
        try store.history.saveNames([Identity(.email, "j.meier@example.org"): "Jonas Meier"])
        store.didChange()
        #expect(try store.graph().people.count == 2)
        #expect(try store.reviewItems().count == 2)
        try store.markDistinct(b, a)
        #expect(try store.reviewItems().count == 1)
    }

    @Test func loopsResolveToOnePerson() {
        let (a, b, c) = (EntityID(.person, "a"), EntityID(.person, "b"), EntityID(.person, "c"))
        #expect(Set(PeopleGraph.roots([a: b, b: a, c: b]).values) == [a])
    }
}

struct NudgeTests {
    let owen = phone("0171 2345678")
    let now = date(2026, 12, 22, 9)

    @Test func keepInTouchClearsAfterContact() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine", identities: [owen])
        try store.edit(id) { try $0.set(Field.intervalDays, 42) }
        try store.history.save([text("1", owen, "Bye", at: date(2026, 5, 12))])
        store.didChange()
        let nudge = try #require(try store.digest(now: now, calendar: berlin).nudges.first)
        #expect(nudge.title == "Catch up with Elise")
        #expect(nudge.detail == "7 months since you spoke")
        try store.recordOutreach(to: id, by: .message, at: now)
        let after = try store.digest(now: now, calendar: berlin)
        #expect(after.nudges.isEmpty)
        #expect(after.upcoming.map(\.text) == ["Catch up with Elise"])
        #expect(after.upcoming.first.map { berlin.dateComponents([.month, .day], from: $0.date) } == DateComponents(month: 2, day: 2))
    }

    @Test func birthdaysAppearAheadOfTime() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Jonas Meier")
        try store.edit(id) { try $0.set(Field.birthday, "1986-12-23") }
        #expect(try store.digest(now: now, calendar: berlin).nudges.map(\.title) == ["Jonas turns 40 tomorrow"])
        #expect(try store.digest(now: date(2026, 12, 24), calendar: berlin).nudges.isEmpty)
    }

    /// Finds a plan in messages about lunch, and a question in ones with "?".
    private struct FakeReader: SignalReader {
        var isAvailable = true
        func read(_ messages: [ConversationMessage], with name: String) async -> MessageSignal? {
            guard isAvailable, let text = messages.last?.text else { return nil }
            return MessageSignal(asksForAnswer: text.contains("?"), plan: text.contains("Lunch") ? .init(activity: "lunch", time: "January") : nil)
        }
    }

    @Test func messagesAreOnlyReadWhereAllowed() async throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.history.save([text("1", owen, "Lunch in January?", at: date(2026, 12, 1))])
        try await store.readSignals(with: FakeReader(), now: now)
        try store.edit(id) { try $0.set(Field.readsMessages, true) }
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        try await store.readSignals(with: FakeReader(isAvailable: false), now: now)
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        try await store.readSignals(with: FakeReader(), now: now)
        let nudge = try #require(try store.digest(now: now, calendar: berlin).nudges.first)
        #expect(nudge.title == "Plan lunch with Owen")
        #expect(nudge.detail.hasPrefix("Owen suggested January on "))
        try store.addReminder("Lunch with Owen", about: id, on: date(2027, 1, 12), source: "1")
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        #expect(try store.digest(now: now, calendar: berlin).upcoming.map(\.text) == ["Lunch with Owen"])
    }

    @Test func everyRecentMessageIsJudgedOnce() async throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.edit(id) { try $0.set(Field.readsMessages, true) }
        try store.history.save((0..<50).map { text("\($0)", owen, $0 == 49 ? "Are you in?" : "ok", at: date(2026, 12, 15, 9, $0)) })
        try await store.readSignals(with: FakeReader(), now: now)
        #expect(try store.db.query("SELECT COUNT(*) FROM signals") { $0.int(0) } == [40])
        #expect(try store.digest(now: now, calendar: berlin).nudges.map(\.title) == ["Answer Owen"])
        try store.history.delete(["49"])
        store.didChange()
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
    }

    @Test func puttingOffHidesUntilTheDate() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Jonas Meier")
        try store.addReminder("Send photos", about: id, on: date(2026, 12, 22, 0))
        let nudge = try #require(try store.digest(now: now, calendar: berlin).nudges.first)
        try store.dismiss(nudge, until: date(2026, 12, 23, 0))
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        #expect(try store.digest(now: date(2026, 12, 23, 9), calendar: berlin).nudges.count == 1)
        try store.undismiss(nudge)
        #expect(try store.digest(now: now, calendar: berlin).nudges.count == 1)
        try store.dismiss(nudge, until: date(2026, 12, 23, 0))
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
    }

    @Test func meetingsAskForANoteOnce() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Tobias Renner", identities: [owen])
        try store.history.save([HistoryItem(id: "m", channel: .meeting, direction: .none, date: date(2026, 12, 21, 10), participants: [owen], title: "Budget review", duration: 3600)])
        store.didChange()
        #expect(try store.digest(now: now, calendar: berlin).nudges.map(\.title) == ["Note from Budget review?"])
        try store.addNote("Wants numbers by March", about: id, on: now)
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
    }

    @Test func outreachDisappearsOnceImported() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.recordOutreach(to: id, by: .message, at: now)
        #expect(try store.timeline(.person(id), now: now).entries.map(\.title) == ["Message sent"])
        try store.history.save([text("1", owen, "See you at one", at: now.addingTimeInterval(20), outgoing: true)])
        #expect(try store.timeline(.person(id), now: now.addingTimeInterval(60)).entries.map(\.title) == ["See you at one"])
    }
}

struct PhraseTests {
    let phrases = Phrases(now: date(2026, 12, 22), calendar: berlin, locale: Locale(identifier: "en_GB"))

    @Test func wording() {
        #expect(phrases.ago(date(2026, 12, 22, 1)) == "Today")
        #expect(phrases.ago(date(2026, 12, 21, 23)) == "Yesterday")
        #expect(phrases.ago(date(2026, 12, 13)) == "9 days ago")
        #expect(phrases.ago(date(2026, 12, 1)) == "3 weeks ago")
        #expect(phrases.ago(date(2026, 5, 20)) == "7 months ago")
        #expect(phrases.full(phrases.now) == "Tuesday 22 December")
        #expect(phrases.duration(14 * 60) == "14 minutes")
    }
}
