# Sync and encryption

Every device has a full copy and works offline. iCloud holds only encrypted objects with random or numbered names. Nobody has reviewed this design from outside yet. Someone should before anyone but its author trusts it.

## What it protects

| Someone with | Can learn |
| --- | --- |
| Your iCloud account, or Apple | How many devices and objects there are, how big, and when they were written |
| A recording of your iCloud data and a future quantum computer | The same |
| Your iCloud account and the recovery code | Everything |
| An unlocked device of yours | Everything on it |
| A device you removed | What it already had, and nothing written afterwards. Nothing it writes counts any more |

Someone who controls the iCloud account can delete the data or hold back new objects. Devices notice when the list of devices goes backwards and stop, and their own copies stay intact.

## Libraries

No cryptography is written here. It comes from Apple's CryptoKit, through [swift-crypto](https://github.com/apple/swift-crypto), and [SQLCipher](https://github.com/sqlcipher/SQLCipher.swift). Edits are merged by [Automerge](https://github.com/automerge/automerge-swift). How these are put together is our own, and is what a reviewer should look at.

## Keys

- A random **vault key** protects everything. Each object is encrypted with its own AES-256-GCM key, which is wrapped by a key derived from the vault key.
- Each **device** has an X-Wing key, which combines ML-KEM-768 and X25519, to receive the vault key. It signs what it writes with both ML-DSA-65 and P-256, so both would have to be broken to forge an object. The signing keys are in the Secure Enclave where there is one. The X-Wing key is in the Keychain and never leaves the device.
- The **recovery code** has 150 random bits. The same kinds of key are derived from it, and the vault key is encrypted to those too.
- The **keyring** lists the devices and holds the vault key encrypted to each. Every version is signed by a device in the version before, and contains that version's hash.
- The **local database** is encrypted with a random key in the Keychain.

## Adding a device

1. A device you already use shows a 12-character code, as a QR code and as text. It works once, for ten minutes.
2. The new device sends its public keys, protected with a key derived from the code.
3. You approve it by name, with Touch ID or Face ID. That writes a keyring version with the vault key encrypted to the new device.
4. The new device gets the hash of that version, protected with the code, and accepts no other.

The code never goes through iCloud. It is short, so someone who records the exchange could work it out in time, but would only find public keys and the device's name.

## Removing a device

The device that removes it makes a new vault key for everyone else and records the last log entry it accepts from the removed one. Older objects stay readable to the removed device, because it had a copy of them anyway.

The removed device still has its keys and may still reach the store, so its signature proves nothing from then on. Devices ignore its logs, snapshots and index. What it wrote before stays, because the others store it again under their own signature: its edits in a snapshot, and the list of history objects in a new index. The index has the hash of each history object, so those needn't be uploaded again.

## When a database goes back

A database can go back to an earlier state, for example when a disk is restored from a backup. The device would then use log numbers that others have already read, and they would never see what it writes. So a device looks in the store for logs and read markers of its own that it doesn't remember, and compares when a name is taken. If it went back, it takes a new ID and new keys, reads its old logs like any other device's, and sends all it has under the new ID. Nobody has to add it again.

## When iCloud loses something

Every device keeps a copy of every version of the keyring, and puts back those that iCloud lacks. Without all of them, the recovery code couldn't open the vault.

Someone can also delete all of the app's data in iCloud's settings. Then no device puts anything back. Each says that sync is off, and the first one where the person turns it on sets it up again with a new recovery code. The others are added to that one, and bring along what they have.

## Objects

| Name | Holds |
| --- | --- |
| `keys/<version>` | The keyring |
| `log/<device>/<number>` | Edits made on one device |
| `snap/<random>` | All edits so far, so logs can be deleted |
| `hist/<random>` | Up to a few megabytes of imported history from one month |
| `index/<number>` | Which history objects are current |
| `seen/<device>/<number>` | What a device has read, so nothing is erased too early |
| `pair/<place>/…` | The two messages used for adding a device |

An object is never changed, only created or deleted. Its name is part of what is authenticated, so the server can't swap two of them.

## Conflicts

Each person, note, reminder and link is its own small Automerge document.

- Edits to different fields both count.
- Edits to the same note are merged word by word.
- Edits to the same field at the same time: every device shows the same one, and offers the other on the person's page.
- One number linked to two people, or something deleted on one device and edited on another: kept, and put on the review list for you to decide.

Joining two people adds a link instead of moving data, so it can always be undone. When something is deleted, every device erases it, including its earlier versions, once all of them have seen the deletion. Its random name is kept, so that an old snapshot or a device that was away can't bring it back. After that, the deletion can't be undone, and editing it says so.

Imported history has no conflicts, because only one Mac imports it. Another Mac can take over under Sync.

## Differences from the plan

- CloudKit is used directly instead of through `CKSyncEngine`. That way a new iPhone can list the objects first and load the newest months before the rest.
- The X-Wing key is in the Keychain rather than the Secure Enclave.
- `index/` is new. It tells a device which months exist before it has loaded them.
- A message disappears here when you delete or unsend it, but not when macOS cleans up old messages by itself.
