@.apple-ci/claude/j23n.md
@.apple-ci/claude/apps.md
@.apple-ci/claude/synckit.md

# People

A local-first app for Mac, iPhone and iPad that keeps track of the people in someone's life. The README says what it does, and [docs/sync.md](docs/sync.md) how sync works.

## What differs from the shared rules

- **CI starts only by hand.** No workflow may start on a push, a pull request or a label, except `pages.yml`, which publishes `site/`. Build, test and take pictures on the owner's Mac with the `make` commands below. In a session without a Mac, say what wasn't built.
- **Not used here:** FeedbackKit, the TestFlight workflow, and Claude's workflows on GitHub.
- The bundle ID and iCloud are set in `App/Config/Shared.xcconfig`. The owner's `App/Config/Local.xcconfig` can override both. Never read or change it, or `Signing.xcconfig`.

## Where things go

| Folder | What is in it | May use |
| --- | --- | --- |
| `Sources/PeopleKit` | People, nudges, search, the encrypted database, sync | SyncKit and SyncKitUI, Automerge, SQLCipher, PhoneNumberKit |
| `Sources/PeopleImport` | Readers for each source, and saving to Contacts | PeopleKit |
| `Sources/people-scan` | A command line check of the importers | Both |
| `App` | The screens | Both |

- PeopleKit and PeopleImport build and test on Linux. Apple-only code goes inside `#if canImport(…)`.
- Only `Sources/PeopleKit/Sync` talks to SyncKit's engine or touches an Automerge document. The app uses `PeopleSync` and the names in `Names.swift`.
- The screens for sync are SyncKit's. `PeopleService` connects them to `PeopleSync`, and `SyncPage` adds what only People has. A problem in one of them is fixed in SyncKit, not worked around here.
- Dependencies are the ones in `Package.swift`. PhoneNumberKit is there because two ways to write a phone number have to match. Each needs its license in `App/People/Licenses` and a line in `Acknowledgments.swift`; a test checks it.

## Rules

- **The owner may have real data in the app.** A change to the database or to what goes into SyncKit has to open what earlier versions wrote.
- **SyncKit is pinned by commit,** the same one in all j23n apps. Before moving it, check whether its stored format changed, and handle every new error and report field. Never change SyncKit from here.
- An edit shows at once, and is safe when it's made. The app can stop after any step.
- Never delete what can't be read. Set it aside.
- Nothing personal on the disk in the clear, in logs, in tests or in pictures. Made-up people only.
- The app never writes to anyone, and changes in Contacts only what the person agreed to.
- What sync can't decide becomes a question on the sync page, never a guess: a card of SyncKit's, or a conflict (`ReviewItem`).
- Texts say the fact in few words. Colors come from `Theme` and `Hue`.

## Commands

```sh
make bootstrap                    # once, on a Mac
make test                         # Mac and Linux
make build                        # the app for iPhone, iPad and Mac, unsigned
make screenshots                  # every screen, with made-up people. Look at them after changing a view
Scripts/try-demo.sh Mac           # opens the app with made-up people
Scripts/try-sync.sh --fresh       # two test apps that sync through a folder
PEOPLE_SEEDS=100 swift test --filter InterruptionTests    # more random sessions, after a change to sync
```
