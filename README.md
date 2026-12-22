# People

A local-first app for Mac and iPhone that keeps track of the people in your life: who they are, when you last spoke, and when to get in touch.

The Mac app reads Contacts, Messages, calls and calendar on that Mac, and who wrote to whom from your mailboxes. The iPhone app gets everything through encrypted sync, because iOS doesn't let apps read messages. Both show the same people, one timeline per person, search across chats and notes, and reminders that clear themselves once you have been in touch.

The app never writes a message for you. It opens the right place with only the recipient filled in.

## Try it with made-up people

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen). You need Xcode 26 or later.

```sh
brew install xcodegen
xcodegen --spec App/project.yml
open App/People.xcodeproj
```

Generate it again after pulling changes. Then, under Product › Scheme › Edit Scheme › Arguments, tick `-demo`, and run it on My Mac or an iPhone simulator.

## Check your own Mac

The app is only useful if your history matches your contacts. This prints everyone with the date you last spoke, and how many of your one-to-one messages from the last 90 days match someone and are readable. The goal is 90%.

```sh
swift run people-scan
```

It needs Full Disk Access for the terminal you run it from: System Settings › Privacy & Security › Full Disk Access.

## Run it for real

Create `App/Config/Local.xcconfig`, which git ignores:

```
DEVELOPMENT_TEAM = ABCDE12345
PEOPLE_BUNDLE_ID = com.example.people
PEOPLE_CLOUD = YES
```

- `DEVELOPMENT_TEAM` is the ten characters under Membership on developer.apple.com.
- `PEOPLE_CLOUD = YES` turns on sync through your own iCloud. It needs a paid developer account. Leave it out and everything else works on one device.

With iCloud on, let Xcode create the container under Signing & Capabilities the first time.

1. Run the app on the Mac, allow Contacts and Calendar, then turn on Full Disk Access for it and reopen it.
2. Open Sync, save the recovery code on paper, and start syncing.
3. Run the app on the iPhone, choose Scan a code, and approve the phone on the Mac under Add a device.

Without a paid account you can still try sync: debug builds of the Mac app and an iPhone simulator on the same Mac exchange encrypted files through `/Users/Shared/PeopleSyncTest`.

### Email

Under Accounts, choose Add email and sign in with the IMAP server and a password. Gmail and iCloud need an app password. The server has to offer encrypted IMAP, usually on port 993.

The app reads the sender, recipients, date and subject of the last four years, never what an email says. It leaves out newsletters, automatic emails, drafts, spam and the trash. It opens the mailbox read-only. Passwords stay in the Keychain on that Mac.

## Code

| Folder | What is in it |
| --- | --- |
| `Sources/PeopleKit` | People, nudges, search, the encrypted database and sync |
| `Sources/PeopleImport` | Readers for Contacts, Messages, calls, calendar and email |
| `Sources/people-scan` | The command line check above |
| `App` | The Mac and iPhone app |

Spotting questions and plans, and saying what a conversation was about, uses Apple's model on the device. Without Apple Intelligence both are off.

`Scripts/build.sh` generates the project and builds both apps without signing. It keeps the full output in `logs/`.

`swift test` runs the tests on a Mac. On Linux, run `Scripts/setup-linux.sh` once first; it needs Rust.

[docs/sync.md](docs/sync.md) explains how sync and its encryption work.

## Not here yet

Signal and LinkedIn history, replying to emails in the app, Outlook accounts, and writing changes back to Apple Contacts.
