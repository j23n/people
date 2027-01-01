# Sync and encryption

Every device has a full copy and works offline. The place it syncs through, such as iCloud, holds only encrypted objects with random names. [SyncKit](https://github.com/j23n/synckit) does the sync and all of the encryption: its [FORMAT.md](https://github.com/j23n/synckit/blob/main/docs/FORMAT.md) says what is in there, who can learn what, and how devices are added and removed. This page says what People puts into it.

Nobody has reviewed the design from outside yet. Someone should before anyone but its author trusts it.

## Two databases

People keeps what the screens show in its own encrypted database (`PeopleStore`). SyncKit has another one with the mergeable documents and the encrypted files. `PeopleSync` passes changes between them:

1. An edit changes the store at once and is kept in a queue there.
2. `handOver()` has SyncKit make the edits in its documents. That works offline, and also before sync is on.
3. `sync()` sends them, and fetches what other devices did.
4. What came is written to the store, with edits that SyncKit doesn't have yet on top.
5. `transfer()` sends and fetches the imported history and all photos. It can take long the first time, and edits go on syncing meanwhile.

The app can stop after any step. A batch of edits stays the same until SyncKit has it, and making it twice changes nothing.

## Entities

| Entity | Name in SyncKit | Holds |
| --- | --- | --- |
| Person, note, reminder, connection | Its random UUID | Its fields |
| Link, exclusion, event and others with a predictable name | `k/` and a hash of the name | Its fields, and the name itself in `entity` |
| `setting:importer` | The same | The device that imports |
| `pack:<UUID>` | The same | A month, and history of that month as a blob |
| `photo:<UUID>` | The same | Which account a photo is of and where it came from, and the photo as a blob |

A predictable name lets two devices that make the same link while offline end up with one. It's hashed because SyncKit allows only a few characters in a name.

### Fields that need a word

- **How often to be in touch** is the person's `intervalDays`. 0 means never. `circle` is `inner`, `close`, `wider` or `none`, and is always written together with the days, because the reminders go by those, and versions from before the circles know only them. Without a circle, the days tell which one it is.
- **A note about several people** has one of them in `person`, and a field `also.<person>` for each of the others: true if they were there too, false if the note only mentions them. If it counts as contact (`channel`), that is with the first one and those who were there. Versions from before this show it with the first one only.
- **`text`** of a note is Markdown, as it was typed. Versions from before that show the marks.
- **`deathday`** on a person is written like `birthday`: `2023-12-24`, or `--12-24` without the year. Someone who has one keeps `intervalDays` and `circle`, but the app doesn't go by the days any more. Versions from before this ignore it and go on reminding. `birthdayLeadDays` counts for both days.
- **`blob.photo`** on a person is the photo that someone chose in the app, as a blob of SyncKit's (below, under Photos). Versions from before this ignore it.
- **`goodToKnow`** on a person is text that merges word by word, like a note.
- **A dismissal** of something that a note says is coming up has the name `news:<note>:<day>`, so it comes back once the note names another day. Versions from before this ignore it.
- **A dismissal** of a nudge has the nudge's name, and in `until` the day that someone was put off to, or the distant future. They come back on that day before those who have only waited long. `cameBack` is the earlier day when they were put off once more on it, so that Undo brings that one back. `reminder` is a reminder that was made with the dismissal, because the nudge itself is gone by that day, such as a birthday. Undo deletes it. Versions from before this ignore both fields.
- **A reminder to talk again** has `talk` as its `source`. Being in touch settles it. When someone says what it is about, the source goes and it stays until it's done.

## Conflicts

Each entity is its own small Automerge document.

- Edits to different fields both count.
- Edits to the same note, or to what is always good to know about someone, are merged word by word.
- Two devices can add different people to the same note at the same time.
- Edits to the same field at the same time: every device shows the same one, and offers the other on the person's page. For a note's date and kind, it doesn't offer the other.
- One number linked to two people, or something deleted on one device and edited on another: kept, and put on the review list for you to decide.

Joining two people adds a link instead of moving data, so it can always be undone.

History belongs to a number, an address or an account, and its link says whose that is. Unlinking one changes only the link. The link stays, with nobody in `person` and a field `not.<person>` for whoever it was taken off, so no device links it to them again by itself or asks whether it's theirs.

## Imported history

One Mac imports. The first one does, and another takes over when you choose it in Settings, under Sync, or when the first one was removed.

It writes the history to packs of up to 4 MB, each with items of one month, newest first. A pack never changes. When one of its items does, the Mac writes the others to a new pack and deletes the old one. New messages travel in small packs, which become one once the month is over or has 30 of them.

The other devices load the packs newest month first. They delete what is in no pack any more, once everything that may have taken its place has arrived. Excluded people and groups are left out on every device.

The names that sources gave to numbers and addresses are a pack of their own.

### Events from Days

Every device reads the events that Days shares there, not only the one that imports. They are history items whose ID is `days:` and what Days calls the event, so they are the same on all devices. The Mac that imports puts its own into the packs. The others keep theirs, and don't write them anywhere.

Days on one device may not have all that it has on another. So a device deletes an event only when it was in its own file before and now isn't. It goes on deleting it when a pack brings it back, until the Mac that imports knows too. A missing file means that Days doesn't share there: events still to come that only this device had are deleted, and the others stay.

`series` is made from the event's `UID`, as for Apple's calendar. On the same day, the one from Days replaces Apple's, and an answer to who was there counts for both.

A message disappears here when you delete or unsend it, but not when macOS cleans up old messages by itself.

## The screens

SyncKit has them, in its library `SyncKitUI`, and its [README](https://github.com/j23n/synckit#the-screens) says what each does: the first launch, turning on sync, adding a device, the recovery code, and a card for everything that only the person can decide about the devices. `PeopleService` connects them to `PeopleSync`.

- The first launch's screen comes only on a device without people, notes and history. The Mac starts importing after it.
- `SyncPage` adds what the devices disagree about, which Mac imports, and what was merged this week.
- What was deleted on one device and edited on another is a conflict of the app's own, not a card. The answer is an edit, so it counts on every device. The app never calls SyncKit's `keep(_:)`, which would answer for the person.
- The page says how much room the app takes on the device. Next to SyncKit's folder, that counts the app's own database, with the history and the photos, and the older copies that stay beside it. How much room the library needs in iCloud leaves the older copies out, because they never sync.
- `SyncStatusRow` says how sync is, in the Mac's sidebar and in Settings on the iPhone and iPad.
- Turning sync off keeps everything on the device. What is edited after that goes along when it joins again. A Mac that imported does so again then, although it comes back as a new device.
- When iOS wakes the app for a push, the app waits for the history and the photos before it says that it's done.
- A device that joins gets the people, notes and reminders first, then the history by month. Today shows how far it is until all of it was there once.

## Where it syncs

Through iCloud, unless the person chooses another place when they turn sync on: their account on a Nextcloud server, or a folder that they pick. SyncKit's `SyncPlaceStore` keeps which one it is, and [its README](https://github.com/j23n/synckit#using-it) says how each works. To move to another place, turn sync off and set it up again.

- **In a folder or an account,** the app has a folder of its own, named `People Sync`. Every device looks for that name, so it never changes.
- **Nextcloud** gives the app a password of its own, which is in the Keychain. It opens all of the person's files there, not only that folder.
- **Google Drive and OneDrive** aren't offered. Each needs an ID for the app, which goes into `PeopleSync.Place.make`.
- **Pushes** come only from iCloud. For the other places, the app looks every minute: on an iPhone or iPad while it's in front, and on a Mac while it's open.
- **A build with `PEOPLE_CLOUD = NO`** offers the other places, and never iCloud.

The test apps that `Scripts/try-sync.sh` builds always sync through one folder.

The keys are in the device's Keychain, under the app's bundle ID. A Mac build without iCloud may use only the older login keychain. A build with iCloud moves the keys from there into the device's Keychain the first time it reads them. A build without iCloud doesn't open the database after that.

An app from Xcode and one from TestFlight or the App Store don't see each other's data in iCloud. Before the first TestFlight build, sync once from Xcode with more than 200 KB of messages, then choose Deploy Schema Changes in the CloudKit Console.

## Photos

The Mac that imports also writes the photos, each as an entity of its own. A photo never changes. When someone has a new one, the Mac writes that and deletes the old one. It belongs to an account, or to a person if it came from Contacts, and links say who has that account. So unlinking an account moves its photo without changing it.

A photo that someone chose in the app is part of the person instead, because any device can choose one. SyncKit attaches it as `blob.photo` and deletes the one it replaces. It shows before any other, and no import changes it. The store shows it at once and keeps it in a queue of its own, which `handOver()` passes to SyncKit after the edits. If two devices choose one at the same time, both stay until the person picks one on the person's page.

The pictures from Pellicola aren't synced. Each device takes in those that Pellicola leaves there ([pellicola.md](pellicola.md)).

What the app puts on a contact is noted on the person: a photo by its look and its account, or the person if it was chosen here, and a LinkedIn profile by its name. When Contacts is read again, the app knows its own photo by that and doesn't take it for the person's own.

## Edits that Contacts lacks

What Contacts says is in `contacts.<field>`, and what was typed here in `<field>`. An edit also notes in `contacts.replaced.<field>` what Contacts said at the time. A contact is only changed while it still says that. The note goes once the contact was changed. An empty `<field>` with a note means that it was taken out here, so what Contacts says isn't shown.

A number or address that someone no longer uses stays linked to them, with the new one in `replacedBy`. If two devices replace two numbers by each other, the one that sorts first is used.

## Another iCloud account

When someone signs in to another iCloud account on the device, sync stops and nothing goes into that account. Sync goes on by itself once the old account is back. "Use This Account" puts everything into the new one instead. The other devices then need that account too. A device that isn't in sync has nothing in the old account, so it uses the new one without asking.

## A copy that can't be read

SyncKit's database can be damaged, lack its key, or be from a format that it no longer reads. SyncKit's `SyncOpeningFailureView` then says so when the app opens, and Set Up Sync Again goes on without that copy. What the screens show is in the app's own database. It becomes new edits, and the history gets new packs. The device is out of sync afterwards and can be added again. The old copy stays next to the new one, in a folder named `sync-unreadable-` and the time.

## A lost recovery code

Changing the code needs the current one. Without it, setting sync up again on the recovery code's page gives this device a new vault, with a new code and everything the device has. It removes the other devices from the old one first. They say so, and are added again like new ones, with what they have. The old vault stays where it was, encrypted.

## Coming from the app's own sync

Earlier versions had a sync of their own. The first time this version opens such a database, everything in it becomes new edits for SyncKit, and nothing is lost. The database as it was before stays next to it, in the folder `before-synckit`. Sync has to be set up again, with a new recovery code. What the old version left in iCloud stays there, encrypted, in the zone `Vault`. You can delete it in iCloud's settings before you set sync up again.
