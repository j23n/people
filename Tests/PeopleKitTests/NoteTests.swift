import Foundation
import Testing
@testable import PeopleKit

struct NoteReadingTests {
    private let now = date(2026, 12, 22, 14), store: PeopleStore, ines: EntityID, jonas: EntityID

    init() throws {
        store = try makeStore()
        ines = try store.addPerson(named: "Ines Cardoso")
        jonas = try store.addPerson(named: "Jonas Meier")
    }

    private func read(_ text: String) throws -> NoteReading { try store.noteReader(now: now, calendar: berlin).read(text) }
    private func days(_ text: String) throws -> [String] {
        try read(text).days.map { "\($0.title): " + $0.date.formatted(Date.ISO8601FormatStyle(timeZone: berlin.timeZone).year().month().day()) }
    }

    @Test func findsWhoItIsAbout() throws {
        let text = "Lunch with Ines. The contract is fine, except for the notice period. Starts on February 1. Jonas gets the sea chart from both of us. Pick it up tomorrow at noon."
        let reading = try read(text)
        #expect(reading.mentions.map(\.people) == [[ines], [jonas]])
        #expect(reading.mentions.map(\.isThere) == [true, false])
        #expect(reading.mentions.map { String(text[$0.range]) } == ["Ines", "Jonas"])
        #expect(reading.channel == .inPerson)
        #expect(try days(text) == ["Starts on February 1: 2027-02-01", "Pick it up: 2026-12-23"])
        #expect(reading.days.map(\.person) == [ines, jonas])
    }

    @Test(arguments: [
        ("Called Ines about the flat", Channel.phone, 1), ("Dinner with Ines and Jonas", .inPerson, 2), ("Mit Ines telefoniert", .phone, 1), ("Texted Jonas", .message, 1),
        // None of these is contact.
        ("Ines wants a second opinion", nil, 0), ("Lunch with Ines tomorrow", nil, 0), ("Moved in with Jonas", nil, 0), ("Should call Ines", nil, 0),
    ] as [(String, Channel?, Int)]) func tellsHowYouWereInTouch(text: String, channel: Channel?, count: Int) throws {
        let reading = try read(text)
        #expect(reading.channel == channel)
        #expect(reading.mentions.count(where: \.isThere) == count)
    }

    /// Contact without a name may be about anything, so it's a question of its own.
    @Test func contactWithoutANameIsOnlyPossible() throws {
        let reading = try read("Long call about the flat.")
        #expect(reading.channel == nil)
        #expect(reading.possibleChannel == .phone)
        #expect(try read("Should call about the flat").possibleChannel == nil)
    }

    @Test(arguments: [
        ("Wants us to come by in spring.", "Wants us to come by: 2027-03-20"),
        ("Moves to Turku in 3 weeks", "Moves to Turku: 2027-01-12"),
        ("Exam on Thursday, then home", "Exam, then home: 2026-12-24"),
        ("Half marathon in April", "Half marathon: 2027-04-01"),
        ("Mom’s 70th is on March 13", "Mom’s 70th is: 2027-03-13"),
        ("Zieht am 1. Februar um", "Zieht um: 2027-02-01"),
        ("Back on 3 May 2027 at 5:30 pm", "Back on 3 May 2027 at 5:30 pm: 2027-05-03"),
        ("Presents by 2027-01-03", "Presents by 2027-01-03: 2027-01-03"),
        ("Ruft nächste Woche an", "Ruft an: 2026-12-28"),
    ]) func findsDaysToCome(text: String, day: String) throws { #expect(try days(text) == [day]) }

    @Test(arguments: ["The bakery has been open since September 4", "You may call", "Is 40 now", "Last Friday was fun", "Seit Mai in Lyon", "Met on December 22", "Lives at May Street 3"])
    func leavesOtherDaysAlone(text: String) throws { #expect(try days(text).isEmpty) }

    @Test func fullNamesNeedNoGuess() throws {
        let other = try store.addPerson(named: "Ines Moreau")
        #expect(try read("Wrote to Ines Moreau").mentions.map(\.people) == [[other]])
        #expect(try Set(read("Wrote to Ines").mentions.first?.people ?? []) == [ines, other])
        let will = try store.addPerson(named: "Will Tan")
        #expect(try read("Will call back").mentions.isEmpty)
        #expect(try read("Coffee with Will").mentions.map(\.people) == [[will]])
    }
}

struct SharedNoteTests {
    private let now = date(2026, 12, 22, 14), store: PeopleStore, ines: EntityID, jonas: EntityID, mara: EntityID, id: EntityID

    init() throws {
        store = try makeStore()
        ines = try store.addPerson(named: "Ines Cardoso")
        jonas = try store.addPerson(named: "Jonas Meier")
        mara = try store.addPerson(named: "Mara Lindqvist")
        id = try store.addNote("Dinner with Ines and Mara. Jonas gets the sea chart.", about: ines, also: [mara: true, jonas: false], on: date(2026, 12, 20), channel: .inPerson)
    }

    private func note() throws -> Note { try #require(try store.graph().allNotes.first { $0.id == id }) }
    private func inTouch() throws -> Set<String> { Set(try store.people(now: now).filter { $0.lastContact != nil }.map(\.name)) }

    @Test func itIsOnEveryPageAndContactWithThoseWhoWereThere() throws {
        for person in [ines, jonas, mara] { #expect(try store.timeline(.person(person), now: now).entries.map(\.id) == [id.rawValue]) }
        #expect(try inTouch() == ["Ines Cardoso", "Mara Lindqvist"])
        #expect(try store.log(now: now).entries.count == 1)
        #expect(try store.search("sea chart", now: now).notes.count == 1)
    }

    @Test func itStaysWithTheOthers() throws {
        try store.deletePerson(ines)
        #expect(try note().person == mara && note().others == [jonas: false])
        #expect(try inTouch() == ["Mara Lindqvist"])
        try store.deletePerson(mara)
        // Nobody who was there is left.
        #expect(try note().person == jonas && note().channel == nil)
        #expect(try inTouch().isEmpty)
        try store.deletePerson(jonas)
        #expect(try store.graph().allNotes.isEmpty)
    }

    @Test func peopleCanChange() throws {
        try store.setNote(note(), text: note().text, on: note().date, channel: .inPerson, people: [(jonas, true), (ines, false)])
        #expect(try note().person == jonas && note().others == [ines: false])
        try store.merge(jonas, into: mara)
        #expect(try note().person == mara && note().others == [ines: false])
        try store.setNote(note(), text: "Only Ines", on: note().date, channel: nil, people: [(ines, true)])
        #expect(try note().people == [ines] && store.graph().notes[mara] == nil)
    }

    /// Two people it is about may turn out to be one.
    @Test func mergedPeopleAreThereOnce() throws {
        try store.merge(jonas, into: ines)
        #expect(try note().people == [ines, mara].sorted { $0 == ines ? $1 != ines : false })
        #expect(try store.timeline(.person(ines), now: now).entries.count == 1)
    }

    @Test func deletedNotesComeBackWithEveryone() throws {
        let record = try #require(try store.entities.record(id))
        try store.delete(id)
        try store.restore(record)
        #expect(try store.graph().allNotes.first?.others == [mara: true, jonas: false])
    }

    @Test func whatIsGoodToKnowIsKept() throws {
        try store.setGoodToKnow("Vegetarian.", from: "", of: ines)
        try store.setGoodToKnow("Bad left knee.", from: "", of: jonas)
        #expect(try store.graph().person(ines)?.goodToKnow == "Vegetarian.")
        try store.merge(jonas, into: ines)
        #expect(try store.graph().person(ines)?.goodToKnow == "Vegetarian.\nBad left knee.")
        try store.setGoodToKnow("Vegetarian.", from: "Vegetarian.\nBad left knee.", of: ines)
        #expect(try store.graph().person(ines)?.goodToKnow == "Vegetarian.")
        try store.setGoodToKnow("", from: "Vegetarian.", of: ines)
        #expect(try store.graph().person(ines)?.goodToKnow == nil)
    }
}
