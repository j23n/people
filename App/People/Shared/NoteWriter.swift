import PeopleKit
import SwiftUI

/// Starts a note, above a list. The iPhone has a tab for it instead.
struct PenButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RoundButton("Write a note", symbol: "pencil") { model.write() }.help("Write a note")
            #if os(iOS)
            // The Mac has it in its menu.
            .keyboardShortcut("n")
            #endif
    }
}

/// Writes or changes a note, on top of everything else.
struct NoteWriter: View {
    @Bindable var draft: NoteDraft
    @Environment(AppModel.self) private var model
    @FocusState private var isWriting: Bool
    @State private var asksToDiscard = false
    @State private var foundHeight: CGFloat = 0
    @State private var isPickingDay = false

    private var isPhone: Bool { !Theme.isDense }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(leaving, action: leave).buttonStyle(.plain).font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.accent)
                    .frame(minHeight: Theme.fit(44, iPad: 38, mac: 28)).contentShape(.rect).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { model.save(draft) }.buttonStyle(.pill()).disabled(!draft.isReady).keyboardShortcut(.return, modifiers: .command)
            }.padding(.bottom, Theme.fit(8, iPad: 8, mac: 8))
            header.padding(.bottom, Theme.fit(10, iPad: 10, mac: 8))
            NoteText(draft: draft, prompt: prompt).focused($isWriting).frame(minHeight: 90, maxHeight: .infinity)
            ScrollView {
                FoundInNote(draft: draft).padding(.top, 12).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foundHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The text needs room above the iPhone's keyboard.
            .frame(height: min(foundHeight, isPhone && isWriting ? 176 : 320))
        }
        .padding(.horizontal, 20).padding(.top, Theme.fit(16, iPad: 18, mac: 16)).padding(.bottom, Theme.fit(12, iPad: 18, mac: 16))
        .foregroundStyle(Theme.ink)
        .background(Theme.card)
        #if os(macOS)
        .frame(width: 520, height: 540)
        #else
        .formSheet(.large)
        #endif
        .interactiveDismissDisabled(draft.hasSomethingToKeep)
        .confirmationDialog("Discard what you wrote?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive, action: close)
        }
        .onAppear { isWriting = !Self.isPicture }
    }

    /// Pictures show the whole page, without a keyboard.
    private static var isPicture: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "ready") != nil
        #else
        false
        #endif
    }

    private var isCall: Bool { if case .call = draft.occasion { true } else { false } }
    private var leaving: String { isCall ? "Skip" : "Cancel" }
    private var prompt: String { if case .none = draft.occasion { "Who did you see? What did they say?" } else { "What do you want to remember?" } }

    private func leave() {
        let isChanged = draft.note.map { $0.text != draft.text } ?? !draft.isEmpty
        if isChanged { asksToDiscard = true } else { close() }
    }

    /// The call itself still counts.
    private func close() { if isCall { model.save(draft, withoutText: true) } else { model.forget(draft) } }

    @ViewBuilder private var header: some View {
        switch draft.occasion {
        case .call, .meeting:
            if let person = model.graph.person(draft.pinned.first) {
                HStack(spacing: 14) {
                    RingAvatar(person, in: model, size: Theme.fit(72, iPad: 64, mac: 52))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(person)).font(.system(size: Theme.fit(24, iPad: 21, mac: 18), weight: .bold)).tracking(-0.2).lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                        Text(model.phrases.day(draft.date)).foregroundStyle(Theme.muted)
                    }
                }
            }
        case .none, .editing: day
        }
    }

    private func title(_ person: Person) -> String {
        if case let .meeting(title) = draft.occasion { return title }
        return "You called \(person.firstName)"
    }

    /// The day the note is about, which can be changed.
    private var day: some View {
        Button { isPickingDay = true } label: {
            HStack(spacing: 5) {
                Text(model.phrases.full(draft.date))
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
            }.font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.muted).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Changes the day")
        .popover(isPresented: $isPickingDay) {
            DatePicker("Day", selection: $draft.date, in: ...max(draft.date, model.now), displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                .frame(minWidth: Theme.fit(320, iPad: 320, mac: 220)).padding(12).presentationCompactAdaptation(.popover)
        }
    }
}

/// The field for a note's text. It reads along, and keeps what was written in
/// case the app is stopped.
struct NoteText: View {
    @Bindable var draft: NoteDraft
    let prompt: String
    @Environment(AppModel.self) private var model

    static let size: CGFloat = Theme.fit(19, iPad: 17, mac: 14)

    var body: some View {
        TextEditor(text: $draft.text).font(.system(size: Self.size)).lineSpacing(Theme.fit(4, iPad: 3, mac: 2)).scrollContentBackground(.hidden)
            // Some Macs always show a scroll bar, also next to nothing.
            .scrollIndicators(draft.text.isEmpty ? .never : .automatic)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(prompt).font(.system(size: Self.size)).foregroundStyle(Theme.muted)
                        // Where the editor starts its own text.
                        .padding(.leading, 5).padding(.top, AppModel.isMac ? 0 : 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // The page's edge, not the editor's own.
            .padding(.leading, -5)
            .accessibilityLabel(prompt)
            .onChange(of: draft.text, initial: true) { draft.read(with: model.noteReader) }
            .task(id: draft.changedAt) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { model.keepDrafts() }
            }
    }
}

/// What the app found in a note, and what it does with it.
struct FoundInNote: View {
    @Bindable var draft: NoteDraft
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var isPickingDay = false

    var body: some View {
        let guests = draft.guests
        VStack(alignment: .leading, spacing: 0) {
            if case .call = draft.occasion, let person = model.graph.person(draft.pinned.first) { talkAgain(person) }
            if guests.isEmpty { whoIsIt } else {
                title("In this note")
                VStack(alignment: .leading, spacing: Theme.fit(14, iPad: 11, mac: 9)) {
                    people(guests)
                    contact(guests)
                    ForEach(draft.offers) { offer in
                        let isAdded = draft.reminders.contains(offer.id)
                        row("calendar", offer.title, model.phrases.ahead(offer.date)) { toggle(isAdded, "Add") { draft.toggle(offer) } }
                    }
                }.padding(.horizontal, 14).padding(.vertical, Theme.fit(14, iPad: 11, mac: 10)).background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius + 4))
            }
        }
        .sheet(isPresented: $isAdding) { PersonPicker(title: "Who") { draft.add($0) } }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).padding(.horizontal, 2).padding(.bottom, SectionTitle.bottom).accessibilityAddTraits(.isHeader)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder end: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: Theme.fit(17, iPad: 16, mac: 13), weight: .medium)).foregroundStyle(Theme.accent).frame(width: Theme.fit(24, iPad: 22, mac: 18)).accessibilityHidden(true)
            TwoLines(title: title, detail: detail).font(.system(size: Theme.text)).lineLimit(2)
            Spacer(minLength: 0)
            end().fixedSize()
        }
    }

    private func toggle(_ isOn: Bool, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isOn { Label("Added", systemImage: "checkmark") } else { Text(title) }
        }.buttonStyle(.pill(isOn ? .clear : .quiet)).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Who

    private func people(_ guests: [NoteDraft.Guest]) -> some View {
        Flow(spacing: 6) {
            ForEach(guests) { guest in
                if let person = model.graph.person(guest.id) { chip(guest, person) }
            }
            Button("Someone else", systemImage: "plus") { isAdding = true }.labelStyle(.iconOnly).buttonStyle(PillStyle(weight: .quiet, padding: 10, height: Self.chip))
        }
    }

    private static let chip: CGFloat = Theme.fit(38, iPad: 34, mac: 26)

    private func chip(_ guest: NoteDraft.Guest, _ person: Person) -> some View {
        let hue = Theme.hue(person.id)
        return Menu {
            ForEach(guest.others.compactMap { model.graph.person($0) }) { other in Button(other.name) { draft.replace(guest.id, with: other.id) } }
            if draft.channel != nil {
                Button(guest.isThere ? "Wasn’t there" : "Was there", systemImage: guest.isThere ? "person.slash" : "person.2") { draft.setThere(guest.id, !guest.isThere) }
            }
            Button("Not about \(person.firstName)", systemImage: "xmark") { draft.remove(guest.id) }
        } label: {
            HStack(spacing: 7) {
                Avatar(person, size: Self.chip - 10)
                // The last name tells two people apart.
                Text(guest.others.isEmpty ? person.firstName : person.name).font(.system(size: Theme.text, weight: .semibold)).lineLimit(1)
                if !guest.others.isEmpty { Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).accessibilityHidden(true) }
            }
            .foregroundStyle(hue.ink).padding(.leading, 5).padding(.trailing, 12).frame(height: Self.chip).background(hue.tint, in: .capsule).contentShape(.capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private var whoIsIt: some View {
        title("Who is it about?")
        HStack(alignment: .top, spacing: 4) {
            ForEach(likely) { person in
                Button { draft.add(person.id) } label: {
                    VStack(spacing: 5) {
                        Avatar(person, size: Theme.fit(48, iPad: 46, mac: 38))
                        Text(person.firstName).font(.system(size: Theme.fit(13, iPad: 13, mac: 12), weight: .semibold)).lineLimit(1)
                    }.frame(maxWidth: .infinity).contentShape(.rect)
                }.buttonStyle(.plain)
            }
            Button { isAdding = true } label: {
                VStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: Theme.fit(18, iPad: 17, mac: 14), weight: .semibold)).foregroundStyle(Hue.plum.ink)
                        .frame(width: Theme.fit(48, iPad: 46, mac: 38), height: Theme.fit(48, iPad: 46, mac: 38)).background(Hue.plum.tint, in: .circle)
                    Text("Others").font(.system(size: Theme.fit(13, iPad: 13, mac: 12), weight: .semibold)).lineLimit(1)
                }.frame(maxWidth: .infinity).contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    /// Whoever you see today, and then whom you were in touch with last.
    private var likely: [Person] {
        var ids: [EntityID] = []
        for id in model.daily.seeing.flatMap(\.people) + model.people.prefix(6).compactMap({ if case let .person(id) = $0.id { id } else { nil } }) where !ids.contains(id) { ids.append(id) }
        return ids.prefix(5).compactMap { model.graph.person($0) }
    }

    // MARK: Being in touch

    private static let channels: [(Channel, String)] = [(.inPerson, "Met"), (.phone, "Talked"), (.message, "Wrote"), (.email, "Emailed")]

    @ViewBuilder private func contact(_ guests: [NoteDraft.Guest]) -> some View {
        if case let .call(channel) = draft.occasion, let first = guests.first {
            row(TimelineEntry.Kind(channel).symbol, draft.countsCall ? "You talked to \(names([first]))" : "No answer", draft.countsCall ? effect([first]) : "Doesn’t count") {
                toggle(draft.countsCall, "Add") { draft.countsCall.toggle() }
            }
        } else if draft.asksForContact {
            if let channel = draft.offeredChannel {
                let isAdded = draft.channel != nil, there = guests.filter(\.isThere)
                let who = there.isEmpty ? Array(guests.prefix(1)) : there
                HStack(spacing: 6) {
                    row(TimelineEntry.Kind(channel).symbol, "You \(verb(channel)) \(names(who))", effect(who)) { toggle(isAdded, "Add") { draft.setChannel(isAdded ? nil : channel) } }
                    if isAdded { kinds { Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 28, height: 28).contentShape(.rect) }.accessibilityLabel("How you were in touch") }
                }
            } else {
                row("person.2", "Were you in touch?", "Then their ring starts again") {
                    kinds { Text("Add").font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Hue.plum.ink).padding(.horizontal, PillStyle.normalPadding).frame(minHeight: Theme.fit(44, iPad: 38, mac: 28)).background(Hue.plum.tint, in: .capsule).contentShape(.capsule) }
                }
            }
        }
    }

    private func kinds(@ViewBuilder label: () -> some View) -> some View {
        Menu {
            ForEach(Self.channels, id: \.0) { channel, name in Button(name, systemImage: TimelineEntry.Kind(channel).symbol) { draft.setChannel(channel) } }
        } label: { label() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func names(_ guests: [NoteDraft.Guest]) -> String { guests.compactMap { model.graph.person($0.id)?.firstName }.formatted(.list(type: .and)) }

    private func verb(_ channel: Channel) -> String {
        switch TimelineEntry.Kind(channel) {
        case .call: "talked to"
        case .messages: "wrote to"
        case .email: "emailed"
        case .met, .note: "met"
        }
    }

    /// Only the latest contact starts someone's ring again.
    private func effect(_ guests: [NoteDraft.Guest]) -> String {
        let starts = guests.contains { guest in
            model.graph.person(guest.id)?.intervalDays != nil && model.phrases.days(from: model.summary(guest.id)?.lastContact?.date ?? .distantPast, to: draft.date) >= 0
        }
        return starts ? "The ring starts again" : model.phrases.day(draft.date)
    }

    // MARK: Talking again

    @ViewBuilder private func talkAgain(_ person: Person) -> some View {
        title("Talk again")
        HStack(spacing: 6) {
            choice(person.intervalDays.map { "In \(model.phrases.every(days: $0).replacingOccurrences(of: "every ", with: ""))" } ?? "No reminder", .usual)
            if let days = person.intervalDays, days > 7 { choice("Sooner", .sooner) }
            Button(pickedDay ?? "Pick a day") { isPickingDay = true }.buttonStyle(.pill(pickedDay == nil ? .quiet : .primary))
                .popover(isPresented: $isPickingDay) {
                    DatePicker("Day", selection: .init(get: { if case let .on(day) = draft.talkAgain { day } else { model.tomorrow } }, set: { draft.talkAgain = .on($0) }), in: model.tomorrow..., displayedComponents: .date)
                        .datePickerStyle(.graphical).labelsHidden().frame(minWidth: Theme.fit(320, iPad: 320, mac: 220)).padding(12).presentationCompactAdaptation(.popover)
                }
        }.padding(.bottom, Theme.fit(18, iPad: 14, mac: 12))
    }

    private var pickedDay: String? { if case let .on(day) = draft.talkAgain { model.phrases.ahead(day) } else { nil } }

    private func choice(_ title: String, _ value: NoteDraft.TalkAgain) -> some View {
        Button(title) { draft.talkAgain = value }.buttonStyle(.pill(draft.talkAgain == value ? .primary : .quiet)).accessibilityAddTraits(draft.talkAgain == value ? .isSelected : [])
    }
}

/// Writes about someone on their own page.
struct WriteBox: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @FocusState private var isWriting: Bool

    var body: some View {
        let draft = model.drafts[person.id]
        VStack(alignment: .leading, spacing: 10) {
            if let draft {
                if case .call = draft.occasion {
                    Text("You called \(person.firstName)").font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink)
                } else if case let .meeting(title) = draft.occasion {
                    Text(title).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink)
                }
                editor(draft)
                if !draft.isEmpty || isCall(draft) { FoundInNote(draft: draft) }
                HStack(spacing: 8) {
                    Spacer()
                    Button(isCall(draft) ? "Skip" : "Cancel") {
                        if isCall(draft) { model.save(draft, withoutText: true) } else { model.forget(draft) }
                    }.buttonStyle(.pill(.quiet))
                    Button("Save") { model.save(draft) }.buttonStyle(.pill(.filled(Theme.hue(person.id)))).disabled(!draft.isReady).keyboardShortcut(.return, modifiers: .command)
                }
            } else {
                Button {
                    model.drafts[person.id] = NoteDraft(about: [person.id], on: model.now)
                    isWriting = true
                } label: {
                    Text("Write about \(person.firstName)").font(.system(size: NoteText.size)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, minHeight: Theme.fit(52, iPad: 44, mac: 40), alignment: .topLeading).contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
        .padding(Theme.fit(18, iPad: 16, mac: 14))
        .onCard()
        .onAppear { model.pageWithRoom = person.id }
        .onDisappear { if model.pageWithRoom == person.id { model.pageWithRoom = nil } }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear {
            guard UserDefaults.standard.bool(forKey: "called"), model.drafts[person.id] == nil else { return }
            model.drafts[person.id] = NoteDraft(.call(.phone), about: [person.id], on: model.now, text: DemoData.callNote)
        }
        #endif
    }

    private func isCall(_ draft: NoteDraft) -> Bool { if case .call = draft.occasion { true } else { false } }

    private func editor(_ draft: NoteDraft) -> some View {
        // The box grows with the text.
        Text(draft.text + "\n ").font(.system(size: NoteText.size)).lineSpacing(Theme.fit(4, iPad: 3, mac: 2)).padding(.vertical, AppModel.isMac ? 0 : 8)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 260, alignment: .topLeading).fixedSize(horizontal: false, vertical: true).hidden()
            .overlay { NoteText(draft: draft, prompt: "Write about \(person.firstName)").focused($isWriting) }
    }
}

extension AppModel {
    /// A note's text with the names of everyone it is about in their color.
    func coloured(_ note: Note, without person: EntityID? = nil) -> AttributedString {
        var result = AttributedString(note.text)
        let people = Set(note.people)
        guard people.count > 1 || person == nil, let mentions = noteReader?.read(note.text).mentions else { return result }
        for mention in mentions {
            guard let who = mention.people.first(where: people.contains), who != person, let range = Range(mention.range, in: result) else { continue }
            result[range].foregroundColor = Theme.hue(who).ink
            result[range].font = .system(size: Theme.text, weight: .semibold)
        }
        return result
    }
}
