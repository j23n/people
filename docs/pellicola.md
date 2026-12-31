# What People and Pellicola share

[Pellicola](https://github.com/j23n/localgallery), the photo library, can name faces after the people in People, and People can open someone's photos there. People can also use the pictures that Pellicola shows for them. On each device, the apps leave encrypted files for each other. `Sources/PeopleKit/Pellicola.swift` is People's side of it.

Sharing is off until you turn on "Share people with Pellicola" in People's settings. Pellicola has a switch of its own, also off at first. Without it, Pellicola reads nothing and leaves no file.

## The files

All are in the folder `Shared` of an App Group. Each app has a key for its files in a Keychain access group. Only People and Pellicola are in these groups. Days has others, so neither app can read what is meant for the other.

| | From People | From Pellicola |
| --- | --- | --- |
| Files | `names-1.sealed` | `photos-1.sealed`, `portrait-<version>.sealed` |
| `kSecAttrService` of their key | `pellicola` | `people` |

- App Group: `group.com.j23n.people.pellicola`
- Keychain access group: `<team>.com.j23n.people.pellicola`. It comes after the app's own group in the entitlements, so the app's other keys stay where they are.
- Key: 32 random bytes, a generic password with the account `key`, in the data protection Keychain (`kSecUseDataProtectionKeychain`), `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The app that writes the files makes their key, and the other one only reads it.
- Content: JSON in UTF-8, or a JPEG in a portrait, sealed with AES-GCM with a 256-bit key. A file holds the nonce, the ciphertext and the tag, as CryptoKit's `combined` does. The authenticated data is the file's name in UTF-8.
- On iPhone and iPad, a file is written with `completeFileProtectionUntilFirstUserAuthentication`. It is replaced as a whole, and isn't in backups.
- Dates are ISO 8601 in UTC, without fractions of a second.
- `version` is 1. An app leaves a file with another version alone. A new field doesn't need a new version: an app ignores the ones it doesn't know, and leaves out one that has no value.

A file that is there but can't be read says nothing. Before the first unlock after a restart, neither the files nor the keys can be read. Only a file that isn't there means that the other app doesn't share.

## `names-1.sealed`

Everyone in People who has a name, also those who died.

```json
{
  "version": 1,
  "madeAt": "2026-12-31T11:00:00Z",
  "people": [
    {
      "id": "person:3f0c1c1e-6a0b-4a53-9d0e-0d9a5b3f7c21",
      "joined": ["person:b7d2f6a4-1c55-4e0f-8a37-52f1c9e0ab10"],
      "name": "Ines Cardoso",
      "contactNames": ["Inês Cardoso"]
    }
  ],
  "portraits": true
}
```

| Field | What it is |
| --- | --- |
| `id` | `person:` and a UUID in lowercase. It's the same on all devices |
| `joined` | The IDs of those who were joined into this person. Empty for most |
| `name` | The name in People |
| `contactNames` | The names of their cards in Apple Contacts, as `CNContactFormatter` writes the full name. Empty for someone who isn't there |
| `detail` | A few words that tell two people with one name apart. Optional, and People doesn't write it: it shares only names |

`portraits`, next to `people`, says that People wants the pictures. It's left out while "Use photos from Pellicola" is off, which it is at first. This is the only switch for them, so Pellicola needs none of its own.

People writes the file when anyone changes and at every launch, and deletes it when sharing is turned off.

## `photos-1.sealed`

The people in People who are matched to someone in Pellicola.

```json
{
  "version": 1,
  "madeAt": "2026-12-31T11:05:00Z",
  "people": [
    {
      "id": "person:3f0c1c1e-6a0b-4a53-9d0e-0d9a5b3f7c21",
      "photos": 128,
      "link": "com.j23n.localgallery.next://person?people=person:3f0c1c1e-6a0b-4a53-9d0e-0d9a5b3f7c21",
      "portrait": "5f0a3c9d1b7e42688c1d0e9f3a7b2c46",
      "chosen": true
    }
  ]
}
```

| Field | What it is |
| --- | --- |
| `id` | The person's `id` in `names-1.sealed`, not one of `joined` |
| `photos` | How many photos they are on. A photo with two people who are both this person counts once |
| `link` | What People opens. Its scheme starts with `com.j23n.` |
| `portrait` | The version of their picture. Optional |
| `chosen` | True when the person chose that picture in Pellicola, and it didn't pick one by itself. Otherwise left out |
| `source` | Pellicola's own note about the picture. People ignores it |

Pellicola writes it when a match or a number changes and at every launch, and deletes it when its switch is turned off or `names-1.sealed` isn't there. It leaves out hidden people, and people without photos. People ignores the file while sharing is off, and shows a number that may be old until Pellicola runs again.

## `portrait-<version>.sealed`

The picture that Pellicola shows for someone, in a file of its own, so that a new number doesn't write the pictures again. Pellicola writes them only while `names-1.sealed` says `portraits`.

- **Picture:** a square JPEG in sRGB of the face with some room around it, the right way up, 512 pixels wide or less, never enlarged, and at most 1 MB. It has no metadata, so no place either.
- **Which one:** the one that was chosen in Pellicola, if their face is marked on it, or else the newest photo with their face, as it was edited. Never from a hidden or deleted photo, or from a face that Pellicola only guessed. Someone without a marked face has none. If several people in Pellicola have the same ID, a chosen one goes first, and then the one with the most photos.
- **Version:** the first 16 bytes of the JPEG's SHA-256, as 32 lowercase hexadecimal digits. A file never changes: another picture has another version, and that is how People notices it.
- **Order:** Pellicola writes the new portraits, then `photos-1.sealed`, and then deletes the portraits that it no longer names. It deletes all of them when it deletes `photos-1.sealed`, or when `portraits` is gone.

People copies each into its encrypted database, once for each version. A photo that was chosen in People always goes first. Then comes a picture that was `chosen` in Pellicola, and then the ones from Contacts, Signal and LinkedIn. A picture that Pellicola picked by itself changes as photos come in, so it's only for someone who has no other. The copy stays on the device: it isn't synced, exported or saved to Contacts. While People also shares with Days, Days gets a small version of the picture that People shows, so also of one from here ([days.md](days.md)). It goes, and the photo from before shows again, when the option or sharing is turned off, when Pellicola no longer names it, or when `photos-1.sealed` isn't there. A portrait that can't be read changes nothing.

## The match

Pellicola makes and keeps it. It saves the `id` that someone was matched with and syncs it.

- **A name alone never makes a match.** Pellicola suggests whoever has the same name, and the person confirms it.
- **Joined in People:** Pellicola keeps the ID it saved and looks for it in `id` and `joined` each time. Undoing the join then gives each their own photos again.
- **Joined in Pellicola:** the ID of the one who is kept stays. If they have none, they get the other's.
- **An ID that isn't in the file:** Pellicola keeps the match and shows nothing. The person may not have synced to this device yet, or was deleted and can still come back.

## The links

| Link | What it opens |
| --- | --- |
| `com.j23n.localgallery.next://person?people=<id>` | Their photos in Pellicola. It lets the person choose if several people there have this ID, and shows all people if nobody does or they are hidden |
| `com.j23n.people://person?id=<id>` | Their page in People. The ID of someone who was joined into another opens that one |

The colon in an ID may be written as `%3A`.
