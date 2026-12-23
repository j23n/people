# Sync and encryption

Every device has a full copy and works offline. iCloud holds only encrypted objects with random names. [SyncKit](https://github.com/j23n/synckit) does the sync and all of the encryption: its [FORMAT.md](https://github.com/j23n/synckit/blob/main/docs/FORMAT.md) says what is in iCloud, who can learn what, and how devices are added and removed. This page says what People puts into it.

Nobody has reviewed the design from outside yet. Someone should before anyone but its author trusts it.

## Two databases

People keeps what the screens show in its own encrypted database (`PeopleStore`). SyncKit has another one with the mergeable documents and the encrypted files. `PeopleSync` passes changes between them:

1. An edit changes the store at once and is kept in a queue there.
2. `handOver()` has SyncKit make the edits in its documents. That works offline, and also before sync is on.
3. `sync()` sends them, and fetches what other devices did.
4. What came is written to the store, with edits that SyncKit doesn't have yet on top.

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

## Conflicts

Each entity is its own small Automerge document.

- Edits to different fields both count.
- Edits to the same note are merged word by word.
- Edits to the same field at the same time: every device shows the same one, and offers the other on the person's page. For a note's date and kind, it doesn't offer the other.
- One number linked to two people, or something deleted on one device and edited on another: kept, and put on the review list for you to decide.

Joining two people adds a link instead of moving data, so it can always be undone.

History belongs to a number, an address or an account, and its link says whose that is. Unlinking one changes only the link. The link stays, with nobody in `person` and a field `not.<person>` for whoever it was taken off, so no device links it to them again by itself or asks whether it's theirs.

## Imported history

One Mac imports. The first one does, and another takes over when you choose it under Sync or when the first one was removed.

It writes the history to packs of up to 4 MB, each with items of one month, newest first. A pack never changes. When one of its items does, the Mac writes the others to a new pack and deletes the old one. New messages travel in small packs, which become one once the month is over or has 30 of them.

The other devices load the packs newest month first. They delete what is in no pack any more, once everything that may have taken its place has arrived. Excluded people and groups are left out on every device.

The names that sources gave to numbers and addresses are a pack of their own.

A message disappears here when you delete or unsend it, but not when macOS cleans up old messages by itself.

## What the app asks

SyncKit reports what it can't decide, and `SyncOverview.questions` turns that into questions on the sync page: a removed device that is still there, devices that disagree, two devices that set up sync at once, one that hasn't synced for 90 days, and a recovery code that changed.

Devices disagree when two of them removed each other, or when the recovery code was changed on two at once. SyncKit doesn't tell which it is, so the app asks:

- *They removed each other.* The recovery code settles which devices stay.
- *Both changed the code.* The person picks the code of one device, adds the devices with the other code there again, and removes their old entries. "Keep this code" gives up what is left of the other side (`PeopleSync.keepThisCode()`).

## Photos

The Mac that imports also writes the photos, each as an entity of its own. A photo never changes. When someone has a new one, the Mac writes that and deletes the old one. It belongs to an account, or to a person if it came from Contacts, and links say who has that account. So unlinking an account moves its photo without changing it.

What the app puts on a contact is noted on the person: a photo by its look and its account, a LinkedIn profile by its name. When Contacts is read again, the app knows its own photo by that and doesn't take it for the person's own.

## Another iCloud account

When someone signs in to another iCloud account on the device, sync stops and nothing goes into that account. Sync goes on by itself once the old account is back. "Use this account" puts everything into the new one instead. The other devices then need that account too. A device that isn't in sync has nothing in the old account, so it uses the new one without asking.

## A copy that can't be read

SyncKit's database can be damaged, lack its key, or be from a format that it no longer reads. The app then says so when it opens, and offers to go on without that copy. What the screens show is in the app's own database. It becomes new edits, and the history gets new packs. The device is out of sync afterwards and can be added again. The old copy stays next to the new one, in a folder named `sync-unreadable-` and the time.

## A lost recovery code

Changing the code needs the current one. Without it, "Set up sync again" on the recovery code's page gives this device a new vault, with a new code and everything the device has. It removes the other devices from the old one first. They say so, and are added again like new ones, with what they have. The old vault stays in iCloud, encrypted.

## Coming from the app's own sync

Earlier versions had a sync of their own. The first time this version opens such a database, everything in it becomes new edits for SyncKit, and nothing is lost. The database as it was before stays next to it, in the folder `before-synckit`. Sync has to be set up again, with a new recovery code. What the old version left in iCloud stays there, encrypted, in the zone `Vault`. You can delete it in iCloud's settings before you set sync up again.
