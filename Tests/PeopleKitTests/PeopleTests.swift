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

    @Test func readsWhatSomeoneTypes() {
        #expect(Identity(typed: " 0171 2345678 ", region: "DE") == phone("0171 2345678"))
        #expect(Identity(typed: "Mara@Example.com", region: "DE") == Identity(.email, "mara@example.com"))
        for text in ["", "1", "Mara", "mara@", "mara@example", "mara@example.", "@example.com", "mara lind@example.com", "a@b@example.com"] {
            #expect(Identity(typed: text, region: "DE") == nil, "\(text)")
        }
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
        try store.edit(id) { $0.set(Field.name, "Owen A.") }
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
        #expect(people.map(\.name) == ["Owen Achebe"])
        #expect(try store.unnamed(now: date(2026, 12, 22)).map(\.name) == [stranger.formatted])
        #expect(people.last?.lastContact?.headline == "Lunch in January?")
        let id = try #require(try store.graph().people.keys.first)
        #expect(try store.timeline(.person(id), now: date(2026, 12, 22)).entries.map(\.detail) == ["Missed call", "Hi all", "Lunch in January?", "Hello"])
        try store.ignore(stranger)
        #expect(try store.unnamed(now: date(2026, 12, 22)).isEmpty)
        try store.unignore(stranger)
        #expect(try store.unnamed(now: date(2026, 12, 22)).count == 1)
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
        try store.edit(id) { $0.set(Field.intervalDays, 42) }
        try store.history.save([text("1", owen, "Bye", at: date(2026, 5, 12))])
        store.didChange()
        let nudge = try #require(try store.digest(now: now, calendar: berlin).nudges.first)
        #expect(nudge.title == "Catch up with Elise")
        #expect(nudge.detail == "7 months since you talked")
        try store.recordOutreach(to: id, by: .message, at: now)
        let after = try store.digest(now: now, calendar: berlin)
        #expect(after.nudges.isEmpty)
        #expect(after.upcoming.map(\.text) == ["6 weeks since you talked"])
        #expect(after.upcoming.first.map { berlin.dateComponents([.month, .day], from: $0.date) } == DateComponents(month: 2, day: 2))
    }

    @Test func birthdaysAppearAheadOfTime() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Jonas Meier")
        try store.edit(id) { $0.set(Field.birthday, "1986-12-23") }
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
        try store.edit(id) { $0.set(Field.readsMessages, true) }
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        try await store.readSignals(with: FakeReader(isAvailable: false), now: now)
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        try await store.readSignals(with: FakeReader(), now: now)
        let nudge = try #require(try store.digest(now: now, calendar: berlin).nudges.first)
        #expect(nudge.title == "Plan lunch with Owen")
        #expect(nudge.detail == "Owen suggested January")
        try store.addReminder("Lunch with Owen", about: id, on: date(2027, 1, 12), source: "1")
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
        #expect(try store.digest(now: now, calendar: berlin).upcoming.map(\.text) == ["Lunch with Owen"])
    }

    @Test func everyRecentMessageIsJudgedOnce() async throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.edit(id) { $0.set(Field.readsMessages, true) }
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
        #expect(try store.digest(now: now, calendar: berlin).nudges.map { [$0.title, $0.detail] } == [["Add a note about Tobias", "Budget review, yesterday"]])
        let early = try store.addNote("Has a new boss", about: id, on: date(2026, 12, 20, 18))
        #expect(try store.digest(now: now, calendar: berlin).nudges.count == 1)
        try store.delete(early)
        // Written for the day of the meeting, with any time.
        try store.addNote("Wants numbers by March", about: id, on: date(2026, 12, 21, 8))
        #expect(try store.digest(now: now, calendar: berlin).nudges.isEmpty)
    }

    @Test func outreachDisappearsOnceImported() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.recordOutreach(to: id, by: .message, at: now)
        #expect(try store.timeline(.person(id), now: now).entries.map(\.amount) == ["Message sent"])
        try store.history.save([text("1", owen, "See you at one", at: now.addingTimeInterval(20), outgoing: true)])
        #expect(try store.timeline(.person(id), now: now.addingTimeInterval(60)).entries.map(\.detail) == ["See you at one"])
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
        #expect([14, 60, 90].map { phrases.shortDuration($0 * 60) } == ["14 min", "1 h", "1 h 30 min"])
        #expect([date(2026, 12, 21), date(2026, 12, 1), date(2025, 12, 1)].map(phrases.day) == ["Yesterday", "Tuesday 1 December", "Monday 1 December 2025"])
        #expect([date(2026, 12, 21), date(2026, 12, 1), date(2025, 12, 1)].map(phrases.shortDay) == ["Yesterday", "Tue 1 Dec", "Mon 1 Dec 2025"])
        #expect([date(2026, 12, 23), date(2026, 12, 24), date(2027, 2, 14)].map(phrases.ahead) == ["Tomorrow", "Thursday", "14 February"])
    }
}

struct GroupTests {
    @Test func groupsFollowTheirPeople() throws {
        let store = try makeStore()
        let owen = try store.addPerson(named: "Owen Achebe"), hanna = try store.addPerson(named: "Hanna Virtanen"), mara = try store.addPerson(named: "Mara Lindqvist")
        // What an earlier version wrote for its Personal switch.
        try store.edit(mara) { $0.set(Field.tag("personal"), true) }
        try store.setGroup(nil, title: " Climbing ", members: [owen, hanna])
        #expect(try store.graph().groups == ["Climbing", "personal"])
        #expect(PeopleGraph.title(ofGroup: "personal") == "Personal")
        try store.setGroup("personal", title: "Personal", members: [mara, owen])
        #expect(try store.graph().members(ofGroup: "personal") == [mara, owen])
        try store.setGroup("personal", title: "Friends", members: [mara])
        #expect(try store.graph().groups == ["Climbing", "Friends"])
        #expect(try store.people().first { $0.id == .person(owen) }?.groups == ["Climbing"])
        // Another group's name joins the two.
        try store.setGroup("Friends", title: "climbing", members: [mara])
        #expect(try store.graph().groups == ["Climbing"] && store.graph().members(ofGroup: "Climbing").count == 3)
        try store.setMember(owen, of: "Climbing", to: false)
        try store.setGroup("Climbing", title: "Climbing", members: [])
        #expect(try store.graph().groups.isEmpty)
    }

    @Test func leavingAGroupAfterAMerge() throws {
        let store = try makeStore()
        let one = try store.addPerson(named: "Clara Novak"), two = try store.addPerson(named: "Clara Nováková")
        try store.setGroup(nil, title: "Choir", members: [two])
        try store.merge(two, into: one)
        #expect(try store.graph().members(ofGroup: "Choir") == [one])
        try store.setMember(one, of: "Choir", to: false)
        #expect(try store.graph().groups.isEmpty)
    }
}

struct AgendaTests {
    private let now = date(2026, 12, 22, 10), ines = phone("0171 2345678")

    private func meeting(_ id: String, _ title: String, at date: Date, with people: [Identity], place: String? = nil, minutes: Double? = 60) -> HistoryItem {
        HistoryItem(id: id, channel: .meeting, direction: .none, date: date, participants: people, title: title, text: place, duration: minutes.map { $0 * 60 })
    }

    @Test func eventsAheadAreNotContactYet() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Ines Cardoso", identities: [ines])
        try store.addNote("Starts a new job in March", about: id, on: date(2026, 12, 16))
        try store.history.save([
            HistoryItem(id: "call", channel: .phone, direction: .incoming, date: date(2026, 12, 18), participants: [ines], duration: 60),
            meeting("lunch", "Lunch with Ines", at: date(2026, 12, 22, 12, 30), with: [ines], place: "Café Linde"),
            meeting("dentist", "Dentist", at: date(2026, 12, 24, 9), with: [], minutes: nil),
            meeting("later", "Skiing", at: date(2026, 12, 29, 9), with: [ines]),
        ])
        store.didChange()
        let events = try store.agenda(now: now, calendar: berlin).events
        #expect(events.map(\.title) == ["Lunch with Ines", "Dentist"])
        #expect(events[0].people == [id] && events[0].place == "Café Linde" && events[0].note == "Starts a new job in March")
        #expect(events[0].lastContact.map(Phrases(now: now, calendar: berlin).contact) == "Called 4 days ago")
        #expect(events[1].isAllDay && events[1].people.isEmpty)
        #expect(try store.people(now: now).first?.lastContact?.channel == .phone)
        #expect(try store.timeline(.person(id), now: now, calendar: berlin).entries.map(\.detail) == ["Phone call", "Starts a new job in March"])
    }

    @Test func searchFindsEventsByPlaceAndTitle() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Ines Cardoso", identities: [ines])
        try store.history.save([
            meeting("lunch", "Lunch", at: date(2026, 12, 21, 12), with: [ines], place: "Harbour café"),
            text("1", ines, "See you at the harbour", at: date(2026, 12, 20)),
        ])
        store.didChange()
        let found = try store.search("harbour")
        #expect(found.events.map(\.id) == ["lunch"] && found.messages.map(\.id) == ["1"])
        #expect(found.events.first?.person == .person(id) && found.events.first?.name == "Lunch" && found.events.first?.text == "Harbour café, Ines Cardoso")
        #expect(try store.search("lunch").events.count == 1 && store.search("lunch").messages.isEmpty)
    }

    @Test func searchFindsPeopleApartFromWhatTheyWrote() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Inés Cardoso", identities: [ines]), jonas = try store.addPerson(named: "Jonas Meier")
        try store.edit(jonas) { $0.set(Field.organisation, "Cardoso Boats") }
        try store.history.save([text("1", ines, "Is Cardoso with one s?", at: date(2026, 12, 20))])
        store.didChange()
        let now = date(2026, 12, 22), graph = try store.graph(), everyone = try store.people(now: now)
        // Nothing but what was read before.
        #expect(graph.summaries(matching: " cardoso ", among: everyone).map(\.id) == [.person(id), .person(jonas)])
        #expect(graph.summaries(matching: "ines", among: everyone).map(\.id) == [.person(id)])
        #expect(graph.summaries(matching: String(ines.value.suffix(5)), among: everyone).map(\.id) == [.person(id)])
        #expect(graph.summaries(matching: " ", among: everyone).isEmpty)
        // The rest comes without them, and a whole search has both.
        let rest = try store.searchContents("cardoso", now: now), all = try store.search("cardoso", now: now)
        #expect(rest.people.isEmpty && rest.messages.map(\.id) == ["1"])
        #expect(all.people.map(\.id) == [.person(id), .person(jonas)] && all.messages == rest.messages)
    }

    @Test func birthdaysAndRecentContact() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Ines Cardoso", identities: [ines]), jonas = try store.addPerson(named: "Jonas Meier")
        try store.edit(id) { $0.set(Field.birthday, "--04-19") }
        try store.edit(jonas) { $0.set(Field.birthday, "1986-12-23") }
        try store.history.save([text("1", ines, "Old", at: date(2026, 12, 20)), text("2", ines, "New", at: date(2026, 12, 21))])
        let agenda = try store.agenda(now: now, calendar: berlin)
        #expect(agenda.birthdays.map(\.name) == ["Jonas Meier", "Ines Cardoso"] && agenda.birthdays.map(\.age) == [40, nil])
        #expect(agenda.recent.map(\.detail) == ["New"])
    }
}
