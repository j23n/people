import Foundation
import Testing
@testable import PeopleKit

struct AddressBookTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    init() throws { store = try makeStore() }

    private func summary(_ name: String, _ circle: SocialCircle? = nil) -> PersonSummary {
        PersonSummary(id: .person(EntityID(.person, name)), name: name, initials: "", groups: [], lastContact: nil, circle: circle)
    }

    @Test func namesAreInOrderWithALetterForTheFirst() {
        let sorted = PersonSummary.byName(["zoe", "Élise", "Emil", "+49 171", "Øyvind", "Olga", "Oskar", "Adam"].map { summary($0) })
        let sections = AddressBookSection.sections(sorted, byCircle: false)
        #expect(sections.map(\.kind) == [.everyone])
        #expect(sections[0].rows.map(\.person.name).first == "Adam" && sections[0].rows.map(\.person.name).suffix(2) == ["zoe", "+49 171"])
        let letters = sections[0].rows.compactMap(\.letter)
        #expect(letters.first == "A" && letters.suffix(2) == ["Z", "#"] && letters.filter { $0 == "E" }.count == 1 && letters.filter { $0 == "O" }.count == 1)
        #expect(Set(letters).count == letters.count)
        #expect(AddressBookSection.sections([], byCircle: false).isEmpty)
    }

    @Test func circlesHoldTheirPeopleByName() {
        let sorted = PersonSummary.byName([summary("Cleo", .wider), summary("Ben"), summary("Dan", .inner), summary("Ann", .inner)])
        let sections = AddressBookSection.sections(sorted, byCircle: true)
        #expect(sections.map(\.kind) == [.circle(.inner), .circle(.wider), .circle(nil)])
        #expect(sections.map { $0.rows.map(\.person.name) } == [["Ann", "Dan"], ["Cleo"], ["Ben"]])
        #expect(sections[0].rows.map(\.letter) == ["A", "D"])
    }

    @Test func searchFindsNamesGroupsAndWork() throws {
        let ines = try store.addPerson(named: "Ines Cardoso"), samir = try store.addPerson(named: "Samir Haddad"), mara = try store.addPerson(named: "Mara Smith-Jones")
        try store.edit(samir) { $0.set(Field.organisation, "Haddad Legal") }
        _ = try store.setMembers([ines, mara], of: "Hiking group", to: true)
        let graph = try store.graph()
        #expect(graph.people(matching: "hik") == [ines, mara])
        #expect(graph.people(matching: "jones hiking") == [mara])
        #expect(graph.people(matching: "LEGAL") == [samir])
        #expect(graph.people(matching: "ardoso").isEmpty)
    }

    @Test func aCircleForSeveralCanBeUndone() throws {
        let ines = try store.addPerson(named: "Ines"), owen = try store.addPerson(named: "Owen"), mara = try store.addPerson(named: "Mara")
        try store.setCircle(.inner, of: ines)
        try store.setInterval(30, of: ines)
        let made = try store.setCircle(.close, of: [ines, owen])
        #expect(try [ines, owen, mara].map { try store.graph().person($0)?.intervalDays } == [60, 60, nil])
        // Changed again since, so it stays.
        try store.setCircle(.wider, of: owen)
        try store.undo(made)
        let graph = try store.graph()
        #expect(graph.person(ines)?.circle == .inner && graph.person(ines)?.intervalDays == 30)
        #expect(graph.person(owen)?.circle == .wider && graph.person(owen)?.intervalDays == 182)
    }

    @Test func undoLeavesNobodyPlacedWhoWasNot() throws {
        let owen = try store.addPerson(named: "Owen")
        try store.undo(try store.setCircle(nil, of: [owen]))
        #expect(try store.graph().person(owen)?.isPlaced == false)
    }

    @Test func anIntervalKeepsTheCircle() throws {
        let ines = try store.addPerson(named: "Ines"), owen = try store.addPerson(named: "Owen")
        try store.setCircle(.wider, of: ines)
        _ = try store.setInterval(14, of: [ines, owen])
        let graph = try store.graph()
        #expect(graph.person(ines)?.circle == .wider && graph.person(ines)?.intervalDays == 14)
        #expect(graph.person(owen)?.circle == .inner && graph.person(owen)?.intervalDays == 14)
    }

    @Test func groupsAndWorkCanBeUndone() throws {
        let ines = try store.addPerson(named: "Ines"), other = try store.addPerson(named: "Ines C."), owen = try store.addPerson(named: "Owen")
        _ = try store.setMembers([ines, other], of: "Choir", to: true)
        try store.merge(other, into: ines)
        // Both records of a merged person have the group.
        let removed = try store.setMembers([ines], of: "Choir", to: false)
        #expect(try store.graph().groups.isEmpty)
        try store.undo(removed)
        #expect(try store.graph().members(ofGroup: "Choir") == [ines])
        let work = try store.setIsWork(true, of: [ines, owen])
        #expect(try store.graph().people.values.allSatisfy(\.isWork))
        try store.undo(work)
        #expect(try store.graph().people.values.allSatisfy { !$0.isWork })
        // Owen joins, and only that is taken back.
        try store.undo(try store.setMembers([ines, owen], of: "Choir", to: true))
        #expect(try store.graph().members(ofGroup: "Choir") == [ines])
    }

    @Test func severalAreDeletedAtOnce() throws {
        let ines = try store.addPerson(named: "Ines"), owen = try store.addPerson(named: "Owen"), mara = try store.addPerson(named: "Mara")
        try store.addNote("Lunch with Ines and Owen", about: ines, also: [owen: true])
        let kept = try store.addNote("Choir with everyone", about: ines, also: [owen: true, mara: true])
        try store.addReminder("Call", about: owen, on: now)
        try store.deletePeople([ines, owen])
        #expect(try store.people(now: now).map(\.name) == ["Mara"])
        #expect(try store.graph().allNotes.map(\.id) == [kept])
        #expect(try store.graph().allNotes.first?.people == [mara])
        #expect(try store.entities.records(.reminder).isEmpty)
    }
}
