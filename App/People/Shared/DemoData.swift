#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import PeopleImport
@testable import PeopleKit

/// Made-up people for trying the app and taking screenshots. Start the app
/// with `-demo`. Nothing is read, saved or sent.
enum DemoData {
    nonisolated static let now = date(2026, 12, 22, 10, 6)

    private nonisolated static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    // These ids give everyone the colour they have in the design.
    static let owen = EntityID(.person, "owen-10"), mara = EntityID(.person, "mara-2000"), tobias = EntityID(.person, "tobias-3000")
    static let ines = EntityID(.person, "ines-1000"), priya = EntityID(.person, "priya"), hanna = EntityID(.person, "hanna")
    static let samir = EntityID(.person, "samir-3000"), elise = EntityID(.person, "elise-9000"), jonas = EntityID(.person, "jonas-10")
    /// Only what has a random name can come back after it was deleted.
    static let note = EntityID(.note, "5d0a2c1e-7f43-4b7e-9a51-3c8e6f20b914")
    /// Only there with `-remember YES`.
    static let ida = EntityID(.person, "ida-30")
    static let otherHanna = EntityID(.person, "hanna-2")

    private static func phone(_ number: Int) -> Identity { Identity(.phone, "+12025550\(number)") }

    static func model() throws -> AppModel {
        let folder = URL.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let here = try PeopleStore(path: folder.appending(path: "here.db").path, key: nil)
        let other = try PeopleStore(path: folder.appending(path: "other.db").path, key: nil)
        try addPeople(to: here)
        try addHistory(to: here)
        // Then changing them asks about their contacts, and one changed already.
        for (id, name) in [(owen, "Owen Achebe"), (ines, "Ines Cardoso")] {
            guard let contact = contacts().entries().first(where: { $0.name == name })?.contact else { continue }
            try here.edit(id) { for detail in ContactEdit.Detail.allCases { $0.set(Field.contacts(detail.rawValue), contact[detail]) } }
            for (identity, _) in contact.identities { try here.edit(identity.linkID) { $0.set(Field.fromContacts, true) } }
        }
        try here.setDetails([.address: "5 Mill Lane"], of: ines)

        let synced = date(2026, 12, 22, 10, 2), isMac = AppModel.isMac, objects = FolderObjectStore(folder: folder.appending(path: "store"))
        func sync(_ store: PeopleStore, _ name: String) throws -> PeopleSync {
            try PeopleSync(store: store, folder: folder.appending(path: name), place: .other(objects), secrets: DemoSecrets(), deviceName: name, deviceKind: name.lowercased(),
                           usesEnclave: false, clock: { synced })
        }
        let mine = try sync(here, AppModel.device), others = try sync(other, isMac ? "iPhone" : "Mac")
        let suite = "demo", defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let model = AppModel(store: here, sync: mine, defaults: defaults, pretendContacts: contacts(), isDemo: true)
        Task {
            do {
                try await disagree(here, mine, other, others)
                await model.showDemo(syncedAt: synced)
                // Tells Scripts/screenshots.sh that everything is there.
                if let file = UserDefaults.standard.string(forKey: "ready") { try Data().write(to: URL(filePath: file)) }
            } catch { model.problem = "\(error)" }
        }
        model.mail.showDemo(MailAccount(address: "me@example.com", server: "imap.example.com", username: "me@example.com"), MailSummary(count: 940, oldest: date(2023, 3, 3), updatedAt: synced))
        #if os(macOS)
        model.signal.showDemo(SignalAccount(number: "+12025550100", aci: nil), SignalSummary(count: 1206, calls: 18, oldest: date(2021, 5, 8), linkedAt: date(2026, 12, 20), updatedAt: synced))
        model.linkedIn.showDemo(LinkedInSummary(name: "Alex Example", messages: 312, connections: 187, oldest: date(2019, 9, 2), connectedAt: date(2026, 12, 21), updatedAt: synced))
        #endif
        return model
    }

    static let pellicolaPhotos = PellicolaPhotos([(owen, 128, "6"), (ines, 64, "4")].compactMap { person, photos, portrait in
        URL(string: "com.j23n.localgallery.next://person?people=\(person)").map { .init(id: person, photos: photos, link: $0, portrait: portrait, chosen: true) }
    })
    static func portrait(_ version: String) -> Data? { Int(version).flatMap(DemoPicture.data) }

    /// What is being written after a call.
    static let callNote = "The bakery has been open since September 4. Up at 3, and loves it.\n\nTwo people work there now. Wants us to come by in spring."
    static let lunchNote = "Lunch with Ines. The contract is fine, **except for the notice period**. She asks them to change it.\n\nFor Jonas, from both of us:\n- the sea chart, pick it up tomorrow at noon\n- a frame"

    /// Most of these people, so that a few are missing in Contacts.
    private static func contacts() -> PretendContacts {
        func entry(_ name: String, _ number: Int, birthday: Birthday? = nil, address: String? = nil, more: [Identity] = [], hasPhoto: Bool = false) -> AddressBookEntry {
            AddressBookEntry(id: "\(name) \(number)", contact: ImportedContact(name: name, birthday: birthday, address: address, identities: ([phone(number)] + more).map { ($0, nil) }, hasPhoto: hasPhoto))
        }
        return PretendContacts([
            entry("Owen Achebe", 116, birthday: Birthday(month: 2, day: 14), address: "3 Harbor Street"),
            entry("Mara Lindqvist", 101, birthday: Birthday(year: 1990, month: 12, day: 27), more: [Identity(.email, "mara@example.com")], hasPhoto: true),
            entry("Tobias Renner", 102),
            entry("Ines Cardoso", 103, birthday: Birthday(month: 1, day: 3), address: "12 Quay Road"),
            entry("Priya Raman", 104),
            entry("Hanna Virtanen", 105, birthday: Birthday(year: 1988, month: 11, day: 9)),
            entry("Samir Haddad", 161), entry("Samir Haddad", 162),
        ])
    }

    private static func addPeople(to store: PeopleStore) throws {
        func add(_ id: EntityID, _ name: String, _ number: Int, _ tags: [String], _ circle: SocialCircle? = nil, birthday: String? = nil, more: [Identity] = [], _ extra: (EntityStore.Draft) throws -> Void = { _ in }) throws {
            try store.edit(id) {
                $0.set(Field.name, name)
                for tag in tags { $0.set(Field.tag(tag), true) }
                if let circle {
                    $0.set(Field.circle, circle.rawValue)
                    $0.set(Field.intervalDays, circle.intervalDays)
                }
                $0.set(Field.birthday, birthday)
                try extra($0)
            }
            for identity in [phone(number)] + more { try store.link(identity, to: id) }
        }
        try add(owen, "Owen Achebe", 116, ["Hiking group", "Old flat"], .close, birthday: "--02-14",
                more: [Identity(.email, "owen@example.com"), Identity(.linkedin, "owen-achebe")]) {
            $0.set(Field.howMet, "Hiking group")
            $0.set(Field.metThrough, hanna)
            $0.set(Field.address, "3 Harbor Street")
            $0.set(Field.readsMessages, true)
            $0.setText(Field.goodToKnow, "Vegetarian since the summer. Bad left knee.")
        }
        try add(mara, "Mara Lindqvist", 101, ["Hiking group"], .inner, birthday: "1990-12-27", more: [Identity(.email, "mara@example.com")])
        // Mara's is in Contacts, and the others come from accounts.
        let pictures: [(source: Photo.Source, identity: Identity)] = [
            (.contacts, Identity(person: mara)), (.linkedin, Identity(.linkedin, "owen-achebe")), (.signal, phone(105)), (.linkedin, Identity(.linkedin, "tobias-renner")),
            (.contacts, Identity(person: elise)), (.contacts, Identity(person: priya)), (.contacts, Identity(person: jonas)), (.contacts, Identity(person: ines)),
        ]
        for (index, (source, identity)) in pictures.enumerated() {
            try store.photos.save(source, of: identity, version: "demo") { DemoPicture.data(index) }
        }
        for person in [mara, elise, priya, jonas, ines] { try store.edit(person) { $0.set(Field.contacts(Field.hasPhoto), true) } }
        try add(tobias, "Tobias Renner", 102, ["Client project"], .wider, more: [Identity(.email, "tobias@example.com")]) {
            $0.set(Field.organisation, "Renner & Co")
            $0.set(Field.isWork, true)
        }
        try add(ines, "Ines Cardoso", 103, ["Old flat"], .inner, birthday: "--01-03")
        try add(priya, "Priya Raman", 104, ["Client project"], .close, birthday: "1991-01-30", more: [Identity(.linkedin, "priya-raman")]) {
            $0.set(Field.organisation, "Kestrel Studio")
            $0.set(Field.jobTitle, "Design lead")
            $0.set(Field.isWork, true)
        }
        try add(hanna, "Hanna Virtanen", 105, ["Hiking group"], .close, birthday: "1988-11-09")
        try add(otherHanna, "Hanna Keller", 109, ["Client project"])
        try add(samir, "Samir Haddad", 106, ["Client project"]) { $0.set(Field.organisation, "Haddad Legal") }
        try add(elise, "Elise Fontaine", 107, [], .close, birthday: "--01-19") {
            $0.set(Field.howMet, "Friend, from the agency")
            $0.setText(Field.goodToKnow, "Left the agency to open a bakery. Her sister Camille lives two streets away.")
        }
        try add(jonas, "Jonas Meier", 108, ["Old flat"], .inner, birthday: "1986-12-23")
        if UserDefaults.standard.bool(forKey: "remember") {
            try add(ida, "Ida Lindholm", 110, ["Neighbors"], .close, birthday: "1948-06-02") {
                $0.set(Field.deathday, "2023-12-22")
                $0.set(Field.howMet, "Lived next door")
                $0.set(Field.metThrough, hanna)
            }
            try store.addNote("Taught me to bake her plum cake. The recipe is in the blue tin.", about: ida, also: [mara: true], on: date(2023, 9, 10), channel: .inPerson)
        }
        let more: [(name: String, tags: [String], circle: SocialCircle?, from: String?, note: String?, ago: Int)] = [
            ("Lena Vogt", [], .inner, "Sister", "Mom’s 70th is on March 13. Lena books the place, I do the music.", 7),
            ("David Okoro", ["Hiking group"], .close, nil, "Half marathon in April. Said yes to training together on Thursdays.", 5),
            ("Nadia Rahimi", [], .close, "City library", "The map exhibition opens in March. She can get us in early.", 28),
            ("Yuki Tanabe", ["Neighbors"], .close, nil, "In Kyoto until March. I water the plants, the fern on Wednesdays.", 35),
            ("Aisha Bello", ["Hiking group"], .close, nil, "Second child due in May.", 49),
            ("Ingrid Solberg", [], .wider, "First boss", "Retires in June.", 243),
            ("Felix Arnault", ["Old flat"], .wider, nil, "Learning the cello. Threatens us with a concert in summer.", 36),
            ("Sofia Marin", [], .wider, "Friend of Ines", "Lisbon until summer.", 64),
            ("Clara Nyman", ["Neighbors"], .wider, nil, nil, 71),
            ("Marcus Weil", ["Client project"], nil, "Freelance", "Free from February.", 41),
            ("Greta Lindholm", ["Neighbors"], nil, nil, nil, 13),
        ]
        for (index, one) in more.enumerated() {
            let id = EntityID(.person, one.name.lowercased().replacingOccurrences(of: " ", with: "-"))
            try add(id, one.name, 120 + index, one.tags, one.circle) { $0.set(Field.howMet, one.from) }
            if let note = one.note { try store.addNote(note, about: id, on: now.addingTimeInterval(Double(-one.ago) * 86400), channel: one.ago < 20 ? .inPerson : nil) }
        }
        try store.addNote("# New flat\n- ideally **by the canal**\n- a room for the bikes\n- two viewings this week", about: owen, on: date(2026, 11, 28, 15), channel: .inPerson)
        try store.addNote("Slipped on the way down and hurt his left knee. Cooked for all of us in the evening: no meat any more. Hanna and Mara were there too.", about: owen, also: [hanna: true, mara: true], on: date(2026, 9, 6, 18), channel: .inPerson)
        try store.addNote("Opens her bakery in September. Nervous about the early mornings.", about: elise, on: date(2026, 5, 12, 21))
        try store.addNote("Starts the new job in February. Wants a second opinion on the contract.", about: ines, on: date(2026, 11, 20, 19))
        try store.addNote("Booked Café Linde for Tuesday. Bringing the contract.", about: ines, on: date(2026, 12, 18, 18, 20))
        try store.addNote("Would like the big lighthouse book, the one with the maps.", about: mara, on: date(2026, 12, 14, 12))
        try store.addNote("Wants to go freelance next year. Would like to keep working with us.", about: priya, on: date(2026, 12, 13, 17))
        try store.addNote("Prefers a call to an email.", about: samir, on: date(2026, 9, 18, 13))
        try store.addNote("Collects old sea charts. Found one for him at the market with Ines.", about: jonas, also: [ines: false], on: date(2026, 11, 7, 12))
        /// As if it was made the day before, or it would only be up tomorrow.
        func remindToday(_ title: String, about person: EntityID) throws {
            let reminder = try store.addReminder(title, about: person, on: date(2026, 12, 22, 0))
            try store.edit(reminder) { $0.set(Field.createdAt, date(2026, 12, 21)) }
        }
        try remindToday("Send Samir’s number", about: priya)
        if UserDefaults.standard.bool(forKey: "busy") {
            // More than three people on one day.
            for (name, title) in [("nadia-rahimi", "Ask Nadia about the map exhibition"), ("yuki-tanabe", "Water Yuki’s plants"), ("david-okoro", "Pick a day to run with David")] {
                try remindToday(title, about: EntityID(.person, name))
            }
        }
        try store.addNote("Wants to try the via ferrata in May. *Ask about his knee first.*", about: owen, on: date(2026, 12, 21, 20, 15))
        try store.edit(note) {
            $0.set(Field.person, hanna)
            $0.setText(Field.text, "Allergic to nuts.")
            $0.set(Field.date, date(2026, 10, 3))
        }
        try store.remind(of: owen, "Ask how the viewings went", on: date(2027, 1, 8))
        try store.addReminder("Return Hanna’s book", about: hanna, on: date(2026, 12, 24, 0))
    }

    private static func addHistory(to store: PeopleStore) throws {
        var items: [HistoryItem] = []
        func add(_ who: Identity, _ channel: Channel, _ direction: HistoryItem.Direction, _ at: Date, _ text: String? = nil, title: String? = nil, minutes: Double? = nil) {
            items.append(HistoryItem(id: "demo-\(items.count)", channel: channel, direction: direction, date: at, participants: [who], title: title, text: text, duration: minutes.map { $0 * 60 }))
        }
        add(phone(101), .message, .incoming, date(2026, 12, 22, 9), "See you at the station at 6")
        add(phone(101), .message, .outgoing, date(2026, 12, 21, 20), "The train gets in at 17:52")
        add(phone(102), .meeting, .none, date(2026, 12, 21, 14), title: "Budget review", minutes: 45)
        add(phone(142), .message, .incoming, date(2026, 12, 20, 11), "Parcel is with your neighbor")
        add(phone(103), .phone, .incoming, date(2026, 12, 18, 18), minutes: 9)
        add(phone(104), .message, .incoming, date(2026, 12, 13, 16), "Thanks, the intro worked!")
        add(phone(108), .message, .outgoing, date(2026, 12, 5, 19), "Are you around over the holidays?")
        add(phone(116), .message, .incoming, date(2026, 12, 1, 18), "Lunch in January?")
        add(phone(116), .message, .outgoing, date(2026, 11, 30, 10), "Good to see you on Saturday")
        add(Identity(.email, "owen@example.com"), .email, .incoming, date(2026, 10, 12, 21), "Here are the ones from the summit. The last one is my favorite.", title: "Photos from the hike")
        add(phone(116), .phone, .outgoing, date(2026, 8, 8, 17), minutes: 14)
        add(phone(187), .message, .incoming, date(2026, 11, 15, 22), "It was lovely meeting you both")
        add(phone(105), .message, .outgoing, date(2026, 11, 9, 9), "Happy birthday!")
        add(phone(106), .meeting, .none, date(2026, 9, 18, 11), title: "Contract handover", minutes: 60)
        add(phone(106), .phone, .outgoing, date(2026, 4, 22, 10), minutes: 12)
        add(phone(106), .email, .incoming, date(2026, 1, 9, 10), title: "Draft of the contract")
        // The others, whom nobody edited here, wrote now and then.
        for (index, days) in [7, 5, 28, 35, 49, 243, 36, 64, 71, 41, 13].enumerated() {
            for time in 0..<3 { add(phone(120 + index), index.isMultiple(of: 3) ? .phone : .message, time == 1 ? .outgoing : .incoming, now.addingTimeInterval(Double(-days - time * (days / 2 + 20)) * 86400), index.isMultiple(of: 3) ? nil : "See you soon", minutes: index.isMultiple(of: 3) ? 12 : nil) }
        }
        for (month, day) in [(1, 25), (3, 3), (4, 28)] { add(phone(107), .message, .incoming, date(2026, month, day, 18), "A name for the bakery") }
        add(phone(107), .facetime, .incoming, date(2026, 5, 12, 20), minutes: 31)
        add(phone(101), .signal, .incoming, date(2026, 12, 10, 19), "Found two seats by the window")
        /// Who is there isn't in the calendar.
        func event(_ id: String, _ title: String, _ at: Date, _ place: String? = nil, minutes: Double, with people: [Identity] = [], _ recurrence: Recurrence? = nil) {
            items.append(HistoryItem(id: id, channel: .meeting, direction: .none, date: at, participants: people, title: title, text: place, duration: minutes * 60,
                                     series: String(id.prefix { $0 != "-" }), recurrence: recurrence))
        }
        event("dinner", "Dinner", date(2026, 12, 19, 19, 30), "Trattoria Sole", minutes: 150)
        event("priya", "Call with Priya", date(2026, 12, 18, 10), minutes: 30)
        event("choir-16", "Choir", date(2026, 12, 16, 17), "Town hall", minutes: 90, .weekday)
        event("interview", "Interview", date(2026, 12, 17, 11), minutes: 45, with: [Identity(.email, "k.brandt@example.org")])
        // Still to come.
        if !UserDefaults.standard.bool(forKey: "free") {
            event("coffee", "Coffee with Hanna", date(2026, 12, 22, 15, 30), "Harbor café", minutes: 45)
            add(phone(103), .meeting, .none, date(2026, 12, 22, 12, 30), "Café Linde", title: "Lunch with Ines", minutes: 60)
            add(phone(101), .meeting, .none, date(2026, 12, 22, 18), "Central station", title: "Train with Mara", minutes: 90)
        }
        event("choir-23", "Choir", date(2026, 12, 23, 17), "Town hall", minutes: 90, .weekday)
        event("walk", "Walk with Elise", date(2026, 12, 26, 11), "City park", minutes: 90)
        add(phone(108), .meeting, .none, date(2026, 12, 23, 19), "14 Garden Row", title: "Dinner at Jonas’s", minutes: 180)
        add(phone(105), .meeting, .none, date(2026, 12, 24, 15), title: "Call Hanna", minutes: 30)
        add(phone(102), .meeting, .none, date(2026, 12, 28, 9, 30), title: "Planning", minutes: 60)
        add(phone(104), .meeting, .none, date(2026, 12, 28, 14), title: "Review", minutes: 45)
        let talk = ["Did you two get home alright?", "Yes, just in time for dinner", "My legs hurt", "Mine too. Next time the short loop", "Any news on the flat?", "Two viewings this week, one by the canal", "Fingers crossed"]
        for (index, line) in talk.enumerated() { add(phone(116), .message, index.isMultiple(of: 2) ? .outgoing : .incoming, date(2026, 11, 30, 9, index * 4), line) }
        _ = try store.history.save(items)
        try store.history.saveNames([Identity(.email, "k.brandt@example.org"): "Katrin Brandt", Identity(.linkedin, "tobias-renner"): "Tobias Renner"])
        // The on-device model would find this.
        if let lunch = items.first(where: { $0.text == "Lunch in January?" }) {
            try store.saveSignal(MessageSignal(asksForAnswer: true, plan: .init(activity: "lunch", time: "January")), for: lunch.id)
        }
    }

    /// Adds the other device, and has both edit what neither knew about.
    private static func disagree(_ here: PeopleStore, _ mine: PeopleSync, _ other: PeopleStore, _ others: PeopleSync) async throws {
        try await mine.start(savedCode: RecoveryCode())
        try await mine.sync()
        let code = PairingCode(app: PeopleSync.app.id), offered = date(2026, 12, 22, 10, 2)
        try await others.requestToJoin(with: code, keepingWhatIsHere: false)
        _ = try await others.continueJoining(with: code)
        _ = try await mine.engine.joinRequest(for: code, offeredAt: offered)
        _ = try await others.continueJoining(with: code)
        guard let request = try await mine.engine.joinRequest(for: code, offeredAt: offered) else { return }
        try await mine.engine.approve(request, for: code, offeredAt: offered)
        try await others.engine.confirmJoining(with: code)
        _ = try await others.continueJoining(with: code)
        for device in [others, mine, others] { try await device.sync() }

        try here.link(phone(187), to: owen)
        try other.link(phone(187), to: samir)
        try other.edit(owen) { $0.set(Field.address, "8 Mill Lane") }
        try here.edit(owen) { $0.set(Field.address, "12 Quay Road") }
        try here.setNote(note, text: "Allergic to nuts. Moving to Turku in spring.")
        try other.delete(note)
        for device in [others, mine, others, mine] { try await device.sync() }
    }
}

/// Drawn faces, so that no picture is of anyone.
extension DemoData {
    /// One to choose for someone.
    static func picture() -> ChosenPicture? { DemoPicture.data(5).flatMap { PhotoImage.read($0, side: 400) }.map(ChosenPicture.init) }
}

private nonisolated enum DemoPicture {
    static func data(_ index: Int) -> Data? {
        let looks: [(back: Int, skin: Int, hair: Int, shirt: Int)] = [(0xBFD9E8, 0xF2CDB0, 0x8A4B2A, 0x2F6F62), (0xF3D9A4, 0x8D5B3E, 0x2B211D, 0x3B4F8C), (0xD8E5C4, 0xF6D7C0, 0xE2B65C, 0xA2423D),
                                                                      (0xD9D2E9, 0xEBC2A2, 0x5B5450, 0x33373F),
                                                                      (0xFBDF90, 0xF2CDB0, 0x7A3F24, 0x2F6F62), (0xB1E0EF, 0x9A6440, 0x1E1715, 0x6E2F63), (0xB5E6CF, 0xF0C6A4, 0x7D4A2C, 0x33373F), (0xD5E699, 0xEDBE9C, 0x2F2220, 0xD37A2C)]
        let look = looks[index % looks.count], side = 400
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        func fill(_ color: Int) { context.setFillColor(red: Double(color >> 16 & 255) / 255, green: Double(color >> 8 & 255) / 255, blue: Double(color & 255) / 255, alpha: 1) }
        func oval(_ color: Int, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
            fill(color)
            context.fillEllipse(in: CGRect(x: x, y: y, width: width, height: height))
        }
        fill(look.back)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        oval(look.hair, 105, index.isMultiple(of: 2) ? 95 : 165, 190, index.isMultiple(of: 2) ? 260 : 190)
        oval(look.shirt, 50, -150, 300, 270)
        oval(look.skin, 165, 85, 70, 90)
        oval(look.skin, 125, 115, 150, 195)
        oval(look.hair, 120, 255, 160, 80)
        for x in [165.0, 220] { oval(0x2B211D, x, 210, 15, 17) }
        context.setStrokeColor(red: 0.45, green: 0.2, blue: 0.17, alpha: 1)
        context.setLineWidth(6)
        context.setLineCap(.round)
        context.addArc(center: CGPoint(x: 200, y: 178), radius: 28, startAngle: .pi * 1.2, endAngle: .pi * 1.8, clockwise: false)
        context.strokePath()
        let result = NSMutableData()
        guard let image = context.makeImage(), let target = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}

/// Keeps the keys in memory.
private nonisolated final class DemoSecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { values[name] } }
    func write(_ name: String, _ data: Data) throws { lock.withLock { values[name] = data } }
    func remove(_ name: String) throws { lock.withLock { values[name] = nil } }
}
#endif
