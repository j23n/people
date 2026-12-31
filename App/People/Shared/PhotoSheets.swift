import CoreTransferable
import PeopleKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picture that was just chosen for someone, before it's their photo.
struct ChosenPicture: Hashable {
    private let id = UUID()
    let image: CGImage

    /// Pixels, which leaves enough of a small part of it.
    private static let side = 2400

    init(_ image: CGImage) { self.image = image }

    /// Nil when it isn't a picture.
    static func read(_ data: Data) async -> ChosenPicture? {
        let side = side
        return await Task.detached { PhotoImage.read(data, side: side) }.value.map(ChosenPicture.init)
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One that is dragged here from a folder or another app.
private nonisolated struct DroppedPicture: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation { DataRepresentation(importedContentType: .image) { DroppedPicture(data: $0) } }
}

/// The ways to give someone a photo, and to take it away again.
struct PhotoButtons: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Choose from Photos…", systemImage: "photo.on.rectangle") { sheet = .pickPhoto }
        Button("Choose a file…", systemImage: "folder") { sheet = .pickPhotoFile }
        if person.hasPickedPhoto { Button("Remove photo", systemImage: "trash", role: .destructive) { model.removePhoto(of: person) } }
    }
}

/// Someone's face at the top of their page. It opens the ways to change it.
struct FaceButton: View {
    let person: Person
    let size: CGFloat
    var track = Theme.line
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        let face = RingAvatar(person, in: model, size: size, track: track)
        if model.usesPhotos {
            Menu { PhotoButtons(person: person, sheet: $sheet) } label: { face.contentShape(.circle) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(person.photo == nil ? "Add photo" : "Change photo")
                .dropDestination(for: DroppedPicture.self) { dropped, _ in
                    guard let data = dropped.first?.data else { return false }
                    Task { await model.frame(data, in: $sheet) }
                    return true
                }
        } else { face }
    }
}

/// Lets the system show its pictures. The app only gets the one that is chosen,
/// so it needs no permission.
struct PhotoPicking: ViewModifier {
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @State private var picked: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: isShown(.pickPhoto), selection: $picked, matching: .images)
            .onChange(of: picked) {
                guard let item = picked else { return }
                picked = nil
                Task {
                    do { await model.frame(try await item.loadTransferable(type: Data.self), in: $sheet) } catch { model.problem = "Couldn’t get the picture. \(error.localizedDescription)" }
                }
            }
            .fileImporter(isPresented: isShown(.pickPhotoFile), allowedContentTypes: [.image]) { result in
                Task {
                    do {
                        let file = try result.get()
                        let data = try await Task.detached {
                            let isOpen = file.startAccessingSecurityScopedResource()
                            defer { if isOpen { file.stopAccessingSecurityScopedResource() } }
                            return try Data(contentsOf: file)
                        }.value
                        await model.frame(data, in: $sheet)
                    } catch { model.problem = "Couldn’t open the picture. \(error.localizedDescription)" }
                }
            }
    }

    private func isShown(_ which: PersonSheet) -> Binding<Bool> { .init(get: { sheet == which }, set: { if !$0, sheet == which { sheet = nil } }) }
}

/// Moves and zooms a picture until the right part of it is in the circle.
struct PhotoFraming: View {
    let person: Person
    let picture: ChosenPicture
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var frame: PhotoFrame
    /// How it was when the fingers came down.
    @GestureState private var start: PhotoFrame?
    @State private var height: CGFloat = 500

    private static let side: CGFloat = Theme.fit(300, iPad: 320, mac: 280)

    init(person: Person, picture: ChosenPicture) {
        (self.person, self.picture) = (person, picture)
        _frame = State(initialValue: PhotoFrame(CGSize(width: picture.image.width, height: picture.image.height)))
    }

    var body: some View {
        let hue = Theme.hue(person.id)
        VStack(spacing: Theme.fit(18, iPad: 18, mac: 14)) {
            Text("Photo of \(person.firstName)").font(.system(size: Theme.fit(26, iPad: 24, mac: 18), weight: .bold)).tracking(-0.2).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            image
            HStack(spacing: 10) {
                Image(systemName: "minus.magnifyingglass").accessibilityHidden(true)
                Slider(value: .init(get: { frame.zoom }, set: { frame.zoom(to: $0) }), in: 1...PhotoFrame.most).tint(hue.ink).labelsHidden().accessibilityLabel("Zoom")
                Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
            }.foregroundStyle(Theme.muted).frame(width: Self.side)
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
                Button("Use photo") {
                    if let photo = PhotoImage.prepare(picture.image, in: frame.square) { model.setPhoto(photo, of: person) } else { model.problem = "Couldn’t use the picture" }
                    dismiss()
                }.buttonStyle(.pill(.filled(hue), fills: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Theme.isDense ? Self.side + 60 : nil)
        // The sheet is as high as this.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationSizing(.fitted)
        .presentationBackground(Theme.page)
    }

    private var image: some View {
        let square = frame.square, scale = Self.side / square.width
        return Image(decorative: picture.image, scale: 1).resizable()
            .frame(width: frame.size.width * scale, height: frame.size.height * scale)
            .offset(x: (frame.size.width / 2 - square.midX) * scale, y: (frame.size.height / 2 - square.midY) * scale)
            .frame(width: Self.side, height: Self.side)
            .overlay { Outside().fill(.black.opacity(0.45), style: FillStyle(eoFill: true)) }
            .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
            .clipShape(.rect(cornerRadius: Theme.innerRadius))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).simultaneously(with: MagnifyGesture())
                .updating($start) { _, start, _ in start = start ?? frame }
                .onChanged { change in
                    var new = start ?? frame
                    new.zoom(to: new.zoom * (change.second?.magnification ?? 1))
                    let moved = change.first?.translation ?? .zero, pixels = new.square.width / Self.side
                    new.move(x: -moved.width * pixels, y: -moved.height * pixels)
                    frame = new
                })
    }

    /// Everything but the circle.
    private nonisolated struct Outside: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            path.addEllipse(in: rect)
            return path
        }
    }
}

/// Shows the photo that another device chose at the same time.
struct PhotoConflict: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var others: [(version: FieldVersion, photo: Photo)] = []

    private struct Key: Equatable { var versions: [FieldVersion]; var revision: Int }

    var body: some View {
        let versions = person.conflicts[Field.photo] ?? []
        VStack(spacing: 0) {
            ForEach(others, id: \.version) { version, photo in
                HStack(spacing: 12) {
                    Avatar(initials: person.initials, hue: Theme.hue(person.id), photo: photo)
                    TwoLines(title: "Another photo", detail: "On \(model.deviceName(version.device))")
                    Spacer(minLength: 0)
                    Button("Use this") { model.perform { try model.store.use(version, for: Field.photo, of: person.id) } }.buttonStyle(.pill(.tinted(Theme.hue(person.id))))
                }.padding(.horizontal, 16).padding(.vertical, Theme.row(10))
            }
        }
        // It may still be on its way.
        .task(id: Key(versions: versions, revision: model.revision)) {
            let store = model.store, id = person.id
            let found = await Task.detached { versions.dropFirst().compactMap { version in ((try? store.photo(version, of: id)) ?? nil).map { (version: version, photo: $0) } } }.value
            if !Task.isCancelled { others = found }
        }
    }
}

extension AppModel {
    /// Opens a picture that was just chosen, to pick the part that shows.
    func frame(_ data: Data?, in sheet: Binding<PersonSheet?>) async {
        if let data, let picture = await ChosenPicture.read(data) { sheet.wrappedValue = .framePhoto(picture) } else { problem = "Couldn’t read the picture" }
    }
}
