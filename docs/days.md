# What People leaves for Days

[Days](https://github.com/j23n/localcal), the calendar app, can show who your guests are. While "Share people with Days" is on in People's settings, People leaves encrypted files for it on the same device. `Sources/PeopleKit/Days.swift` and `DaysPhotos.swift` write them. What Days leaves for People is described there, in docs/PEOPLE.md, and `DaysEvents.swift` reads it.

## The files

All are in the folder `Shared` of an App Group that only these two apps are in.

| File | What it is |
| --- | --- |
| `people-1.sealed` | Everyone with a name who is alive, as JSON |
| `photos/<32 hexadecimal digits>.sealed` | A picture of one of them |

- App Group: `group.com.j23n.people`
- Keychain access group: `<team>.com.j23n.people.shared`
- Key: one for all of these files. 32 random bytes, a generic password with the service `days` and the account `key`, in the data protection Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. People makes it, and Days only reads it.
- Seal: AES-GCM with the 256-bit key. A file holds the nonce, the ciphertext and the tag, as CryptoKit's `combined` does. The authenticated data is the file's name in UTF-8, without the folder.
- On iPhone and iPad, a file is written with `completeFileProtectionUntilFirstUserAuthentication`. It is replaced as a whole, and isn't in backups.
- Days never writes to these files. Without them, nobody is shared.

## `people-1.sealed`

```json
{
  "version": 1,
  "madeAt": "2026-12-31T11:00:00Z",
  "people": [
    {
      "id": "person:3f0c1c1e-6a0b-4a53-9d0e-0d9a5b3f7c21",
      "name": "Ines Cardoso",
      "emails": ["ines@cardoso.example"],
      "detail": "Choir",
      "birthday": { "year": 1986, "month": 2, "day": 14 },
      "circle": "Close",
      "lastContact": "2026-12-01T09:00:00Z",
      "dueSince": "2026-12-20T23:00:00Z",
      "note": "Allergic to nuts",
      "photo": "0f8e2c5ab1d94736a2c07be4915d3f68.sealed"
    }
  ]
}
```

| Field | What it is |
| --- | --- |
| `id` | `person:` and a UUID in lowercase. It's the same on all devices |
| `name`, `emails` | As in People. `emails` can be empty |
| `detail` | A few words that tell two people with one name apart |
| `birthday` | `year` is left out when it isn't known |
| `circle` | Such as `Close` |
| `lastContact` | When you were last in touch |
| `dueSince` | Since when it's time to be in touch again. Left out until then |
| `note` | The latest note. Only while "Include notes" is on |
| `photo` | The name of the file with their picture, in `photos` |

Everything but `id`, `name` and `emails` is left out when there is none. Dates are ISO 8601 in UTC, without fractions of a second. `version` is 1. Days leaves a file with another version alone, and ignores a field that it doesn't know, so a new field needs no new version.

## `photos/….sealed`

The picture that People shows for someone. It's in a file of its own, so that a change to someone doesn't write all pictures again.

- **Picture:** a square JPEG in sRGB, the right way up, 128 pixels wide. It is smaller only when the picture itself is. It has no metadata, so no place or date either.
- **Which one:** the first that People has, wherever it came from: chosen in People, chosen in Pellicola, from Contacts, Signal or LinkedIn, or picked by Pellicola. Nobody has one while "Use photos" is off in People. When it goes away in People, the next one takes its place, or `photo` is left out.
- **Name:** it changes when the picture does, and a file never changes. File names aren't encrypted, so the name is a code (HMAC-SHA-256) that only someone with the key can tell from random digits. Days doesn't have to know how it's made. An earlier name can come back with its earlier picture.
- **Order:** People writes the new pictures, then `people-1.sealed`, and then deletes the pictures that nobody has any more. When sharing is turned off, `people-1.sealed` goes first, and then the pictures.
- **Reading:** a `photo` that isn't 32 lowercase hexadecimal digits and `.sealed` isn't a file name from People, and must not be opened. When the file isn't there or can't be read, Days shows the initials. It may have been replaced since Days read `people-1.sealed`.

## An example to test with

The key is the bytes 0 to 31: `000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f`. Both files are in Base64 here. `DaysPhotosTests` opens them too.

`people-1.sealed`, with Ines Cardoso, who has a picture, and Jonas Weber, who has none:

```
eHl6e3x9fn+AgYKDanSCv/hDtOQLymuChSMWe/axAVultaKGGR02b6mUZm/5Co4ZBRTgJMdWtmCP2ihZUWoMWNwuvi6yhXG4Dw9rG25SXj3YJJdnd/099oZ1
HUmTVFSB63sW/uc83nbVSmZuufNtUkAm3508AvUYJECV4AoqbzYXvfvOtkMVuPGyKzPz6RLgOaP6Q+WK4wxuRQo4b25bRjhmOUv9TivheWS/rZUKCaGqlhB5
FS455Thj/TY5TFV/Vdw7BlCLB6xZ9eljDJD/JbYEOe9hFzzMh69Yu1AQ7v7EcUQU/1UaC5ECPVU7uJIsMpbK6saXVO3wPeHWgnIAdzZbzYEU/uZfwSXX8quE
zuYpQrVQih7sfY6elVNwV5Nnx1t1xrXN7dv6b33RCam2AdMSi96vRS9WUqUH8T93nUWL9TjxIO00VaM=
```

`photos/0f8e2c5ab1d94736a2c07be4915d3f68.sealed`, an orange square of 128 by 128 pixels. The JPEG in it has 381 bytes, and its SHA-256 is `3177d1366871bc464a13a5e912f641b17581469d6e9a6bbe2581b3c42dae7f6a`:

```
ZGVmZ2hpamtsbW5vt8Mhhnn5HNh3JF/p22Vq/ELDBgp0t/Mxp8q+XOy3tFOD/1feUAm7LL/YUBrYapv1Jmvah3UvJXevrPe8lxgk4HkcqFWLzo6DG/FO6Lwh
VmbYsaWSYFwlbXsO7cQ4ElJPkFmxViVmkzAXlIOrBqkcTIaPJLtl3R2QFt03FX4QrGOWOzwMzZbmj23t8qEtJPgmMmNZ4vTvIjaVNdrpRLVaOpAgL1wQ3GHj
anqh9f11oN+XDgmpIrNTzngBEUjCgB/Oyi8G6qgVdAK9u2t3VTvyCEBIlgKHWAy98hgC1Ozl7i9OMqP6o4UrPhqsXNGoVYDRUNYHq/c7KcvT4RtrIj76m3dz
ioB9KZTWvQjWeyKmEhOpi087pi5wWtnjT0XvekRz0/QVa3hlvehgmFac8/fWqwcRW+lJBU7YGtluGtbQbCmgUe3xGwgR7ILYAzWaeWclt+gLP4UC7di01quG
L7bOFtqE1p5oFzj4sZG05VoF6XgGyaRXn8bvtwYX/Efhgp0IOghS11Xd9iv4XieWLQ==
```
