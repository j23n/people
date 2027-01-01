# People

A local-first app for Mac, iPhone and iPad that keeps track of the people in your life: who they are, when you were last in touch, and when to be again.

The Mac app reads Contacts, Messages, calls and calendar on that Mac, the emails in your mailboxes, and your Signal and LinkedIn messages. The iPhone and the iPad get everything through encrypted sync, because Apple doesn't let apps read messages there. All have the same three pages:

- **Today**: whom to get in touch with, each with something to talk about, and the events, birthdays and reminders of the day and the days ahead. It picks up to three people. Everyone else with a reminder, a birthday or a death day comes up as well, and so does whoever you put off to today. The Mac shows the day in order: whom you see, and what you wrote about them. Beside it are the people to get in touch with, and what is coming up in everyone's lives. On the iPhone and iPad, each person is on a card. A swipe leads to the next card and changes nothing about anyone, and a wide iPad has a list of the whole day beside it. Someone clears once you have been in touch. Not today brings them back tomorrow, or on a later day that you choose.
- **People**: your address book, by name or by circle. Select several people to change them together. Search finds people as you type, and then notes, events and messages.
- **Notes**: what you wrote about people, day by day. Everything shows every message, call, meeting and email as well.

### Circles

A circle says how often you want to be in touch with someone: the inner circle every two weeks, close people every two months, and wider ones twice a year. People without a circle never come up on their own. Place people goes through everyone you have been in touch with, once, and suggests a circle for each. Someone's page can set another rhythm. The ring around their face there runs down as time passes since you were last in touch, and is dashed when it's time again.

### The address book

People lists everyone by name, with where you know them from. The View button groups them by circle, and shows only the personal ones, only those for work or, on the iPhone and the iPad, one group. The Mac has the groups in the sidebar.

The Select button lets you choose several people. Search by name, group or company to find them: whoever you selected before stays selected. The buttons at the bottom put them all in a circle, set how often to be in touch, add them to a group or take them out of one, or delete them. An interval leaves everyone in their circle, and puts those without one in the circle that fits. Undo takes the last change back, except for deleting.

### Birthdays and death days

On the Mac, Today finds days and months to come in your notes, such as "Half marathon in April", and shows them under Coming up for them until they have passed. Right-click one to stop showing it.

A birthday comes up on Today the day before, or as early as you choose under Reminders on someone's page.

When someone has died, turn on Died under Edit details and choose the day. The app no longer reminds you to be in touch with them, and their page has no buttons to write or call. Instead, Today shows their birthday and their death day every year, with the people who knew them, so you can write to those. The app picks them from who you met through whom, your notes and your groups.

### Notes

A note is one text field. Write what you want to remember, and the app finds the people and the days in it: "Lunch with Ines. Pick up the chart tomorrow at noon." It shows them below the text, with a reminder to add for each day. The bell sets one for any other day. Two people with the same name are a question, never a guess. A note can be about several people, and is on all of their pages.

Notes can have formats, written in Markdown: `**bold**`, `*italic*`, `~~struck~~`, `# heading`, `- list`, `1. list`, `- [ ] to do`, `> quote` and `[link](https://example.com)`. The buttons below the text add the most common ones. A note is saved as you typed it.

A note is part of the history like a call or a message. It counts as being in touch only if you say that you met, called or wrote. The app suggests that when the note says so.

When you come back from a call that you started in the app, it opens a note about that person. After a meeting with people you know, the iPhone asks what you want to remember. Settings can turn that off. A note you didn't finish is still there when you open the app again.

To be reminded of someone on a day you pick, choose the bell while you write a note, Remind me in the menu at the top of their page, or Add beside Reminders on it. Say what it is about, and it stays until you tick it off. Leave that empty, and it's done once you have been in touch. On its day the reminder is on Today, and the iPhone shows a notification for it in the morning. Tap one on someone's page to change it.

The iPhone has four kinds of notifications, and Settings turns each on or off. Get in touch is a single one in the morning, on days when someone new is up. Birthdays, which include death days, and Reminders show one for each, saying what it is about. Ask after meetings comes when a meeting ends.

Numbers and addresses without a name wait under To review.

If a number, an address, or a LinkedIn or Signal account is linked to the wrong person, open the menu beside it on their page. You can unlink it or say whose it is. Its messages go with it, nothing is deleted, and the app doesn't link it to them again by itself.

When someone has a new number or email address, choose Change in the same menu. The old one stays on their page with its messages, and the app no longer writes to it or calls it.

Edit details adds a phone number or an email address by hand. To delete someone, open the menu at the top of their page, or More at its end. Their notes, reminders and details go on all your devices. Messages and calls stay under Everything, the next import doesn't bring them back, and Apple Contacts stays as it is.

Events are linked to the people invited. For the others, the app suggests people whose names are in the title, and To review asks who was there once an event is over. An answer can count for every repeat of an event. All of this is kept in the app, and the calendar never changes.

The app never writes a message for you. It opens the right place with only the recipient filled in.

On the Mac, ⌘, opens Settings in a window of its own, with a tab for the accounts it reads and one for sync. The sidebar says how sync is, and shows Accounts only while it needs you. On the iPhone, the gear on Today opens Settings, and on the iPad it's a tab.

The iPhone and iPad ask for Face ID, Touch ID or the passcode when you open the app, and when you come back after more than a minute. To stop that on a device, turn off "Lock People" in its Settings.

The icons open Messages, Signal, Phone, FaceTime, email or LinkedIn. A phone number doesn't tell whether someone has Signal or FaceTime, so those two appear once you have used them with that person.

### Sharing with Days

[Days](https://github.com/j23n/localcal), a calendar app, can show a photo of each guest, your circles, who is due and your latest note about them, and open their page here. Turn on "Share people with Days" in Settings on each device. Days gets names, photos, emails, birthdays, circles, a group or company, when you were last in touch and who is due. The photos are small versions of the ones you see here. Notes need a switch of their own. The app then leaves encrypted files that only Days on that device can read, and removes them when you turn sharing off. [docs/days.md](docs/days.md) describes them.

The other way around, People can know about the events in Days: you see them here, someone you just met isn't due, and the app asks for a note afterwards. Turn on "Share your events with People" in Days' settings on each device. A guest that you picked in Days is the same person here. Others are found by their email address, and a name alone is a question under To review. An event that is also in Apple's calendar shows once. When you turn sharing off, events still to come go, and those that are over stay.

Both apps have to be signed by the same team, and People needs a build with iCloud.

### Sharing with Pellicola

[Pellicola](https://github.com/j23n/localgallery), a photo library, can offer the people here when you name a face. Turn on "Share people with Pellicola" in Settings on each device, and People in Pellicola's settings. Pellicola gets only names, also those in Contacts. Once you say there who someone is, their page here has a row with the number of their photos, which opens them in Pellicola.

"Use photos from Pellicola", off at first, also gives them the picture that Pellicola shows for them. One that you chose there goes before the photo from Contacts. One that Pellicola picked by itself shows only for someone without a photo. These pictures stay on the device and never go to Contacts. Days shows them too, if you share people with it. Turn the option off, and the photos from before are back.

As with Days, the files are encrypted, go when you turn sharing off, and need builds signed by the same team. Days can't read Pellicola's files, and Pellicola can't read what Days gets. [docs/pellicola.md](docs/pellicola.md) describes them.

## Build it

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). In a clone of this repository, the first time and after every pull:

```sh
git pull
xcodegen
open People.xcodeproj
```

Then build in Xcode.

## Try it with made-up people

In Xcode, under Product › Scheme › Edit Scheme › Arguments, tick `-demo`, and run the app on My Mac or a simulator.

Or run `Scripts/try-demo.sh`, which builds the app as People Test and opens it on the Mac, an iPhone and an iPad. Add `Mac`, `iPhone` or `iPad` to open only those.

## Check your own Mac

The app is only useful if your history matches your contacts. This prints everyone with the date you were last in touch, and how many of your one-to-one messages from the last 90 days match someone and are readable. The goal is 90%.

```sh
swift run people-scan
```

It needs Full Disk Access for the terminal you run it from: System Settings › Privacy & Security › Full Disk Access.

## Run it for real

The app is signed with the team in `J23N_TEAM`, the ten characters under Membership on developer.apple.com. Put `export J23N_TEAM=ABCDE12345` in your shell's profile once, and `xcodegen` uses it in every new clone.

The bundle ID `com.j23n.people` belongs to the author's team. With another team, create `App/Config/Local.xcconfig`, which git ignores, with an ID of your own:

```
PEOPLE_BUNDLE_ID = com.example.people
```

Sync goes through your own iCloud, or through another place that you choose: your account on a Nextcloud server, or a folder, such as one in iCloud Drive. Only iCloud needs a paid developer account. Let Xcode create the container under Signing & Capabilities the first time. Without a paid account, add `PEOPLE_CLOUD = NO` to that file, and sync offers the other places. You can turn iCloud on later. A library that syncs through another place stays there. Don't turn it off again on a Mac: a build without iCloud can't read the key that one with it saved, and doesn't open its database.

Then:

1. Run the app on the Mac, choose Get Started, allow Contacts and Calendar, then turn on Full Disk Access for it and reopen it.
2. Open Settings with ⌘, and choose Sync, then Turn On Sync, and save the recovery code on paper.
3. On the Mac, choose Add a Device. Run the app on the iPhone or iPad, choose Join Another Device, scan the code, and check that both show the same number.

To try sync without a paid account and without touching your own data, run `Scripts/try-sync.sh`. It opens a test version of the Mac app and one in an iPhone simulator, which exchange encrypted files through `/Users/Shared/PeopleSyncTest`. With `--ipad` it opens an iPad instead of the iPhone.

### Photos

To give someone a photo, tap their face at the top of their page and choose one from Photos or a file, or drag a picture onto it. Then move and zoom it until the right part is in the circle. The app gets only the picture that you choose, and keeps a small copy of it. Nothing that it reads later replaces it. Remove photo, in the same menu, takes it away again.

Without one, people have the photo from Contacts, or else the one from Signal, or else the one from LinkedIn. Without any, their initials show. A photo from an account goes with the account, so unlinking it takes the photo off the person too. Photos sync to your other devices, encrypted like everything else.

Settings can turn photos off on a device. Then it shows none, and a Mac reads none.

### Apple Contacts

When you say whose number or LinkedIn profile something is under To review, or add or change something about someone, the app asks whether to save it to Contacts too. Settings can make it always or never do that. Not in Contacts, on the same page, lists everything Contacts lacks, so you can save it in one go.

- It adds new contacts, phone numbers, email addresses, home addresses, birthdays, death days, LinkedIn profiles, and photos that you chose here or that are from Signal or LinkedIn. If a contact has another birthday, death day, address or LinkedIn profile, that one stays, unless you changed it here. A photo that a contact has always stays.
- It changes a phone number, an email address, a name, a company, a job title, an address, a birthday or a death day that you changed here, and keeps its label. If the contact has something else by now, that stays.
- Contacts has no field for a death day, so it's a date with the label "Died". The app also reads one that you added there yourself, with a label such as "Died", "Death day" or "Todestag".
- It takes out a detail you removed here, or a number or email address you unlinked, only after asking, also when Settings says Always. Not in Contacts never lists these.
- What you changed here before the app could change Contacts isn't listed either, because the app can't tell which one is newer.
- Undo takes back only what the app did, with the labels as they were. It won't delete a contact that has changed since.
- A number, an email address, a LinkedIn profile or a photo you take out of Contacts yourself isn't offered again.
- When you unlink an account whose photo or LinkedIn profile the app put on a contact, the person's page asks whether to take it out there too. It also asks when you remove a photo that the app put there.
- Merging people never changes Contacts.
- Before the first save, the app writes all your contacts to a vCard file, which isn't encrypted. Settings shows where it is. If that fails, nothing is saved. The file may lack notes. For a complete backup, choose File › Export › Contacts Archive in Contacts on the Mac first.
- macOS doesn't let an app change a contact that has a note, unless Apple allowed that app to read notes. The app says so for each contact this affects. Running from Xcode can hide this. New contacts work either way.
- The iPhone asks for access the first time you save. It needs full access, because with only some contacts the others would look missing.

### Email

In the Mac app's Settings, under Accounts, choose Add email and sign in with the IMAP server and a password. Gmail and iCloud need an app password. The server has to offer encrypted IMAP, usually on port 993. Encryption can stay on Automatic, or be set to SSL/TLS or STARTTLS.

For Proton Mail, use the server, port and password that Proton Mail Bridge shows. A server on the same Mac can make its own certificate. The app remembers it when you sign in and asks you to sign in again if it changes. Any other server needs a certificate that macOS trusts.

The app reads the sender, recipients, date, subject and text of every email, never its attachments. It leaves out the quoted emails below a reply and the signature, and keeps up to 10,000 characters. The last four years come first, then the older ones, which can take a while. If you quit the app, it goes on from there the next time. It leaves out newsletters, automatic emails, drafts, spam and the trash. It opens the mailbox read-only. Passwords stay in the Keychain on that Mac.

### Signal

Signal has no official way for other apps to read messages. The app uses [signal-cli](https://github.com/AsamK/signal-cli), an unofficial tool that becomes one more linked device of your account. Install it first:

```sh
brew install signal-cli
```

1. In the Mac app's Settings, under Accounts, choose Connect and scan the code in Signal on your iPhone. New messages arrive from then on, and so do the calls people make to you.
2. For older messages and calls, open Signal on the Mac and go to Settings › Chats › Export chat history. Leave Include media off, then choose the exported folder in the app. The app deletes the export afterwards, because it isn't encrypted. Messages that are already here aren't added twice.

- Disappearing and view-once messages are never saved. Messages that someone deletes for everyone disappear here too.
- The app only reads. It never sends anything through Signal.
- Signal stops accepting versions of signal-cli after about three months. The app tells you before that. Then run `brew upgrade signal-cli`.
- Signal unlinks a device that wasn't used for 45 days. Link it again and add a new export to fill the gap.
- Messages you delete only for yourself stay here.
- Calls with one person are read too, but not how long they lasted. Group calls aren't.
- signal-cli keeps the keys to your linked device, and the photos of your Signal contacts, in `~/Library/Application Support/<bundle id>/signal`, which isn't encrypted. Unlinking deletes them.

#### Calls you make

Your iPhone tells linked devices about these too, but signal-cli leaves them out. This builds one that doesn't:

```sh
Scripts/signal-cli/install.sh
```

It downloads the signal-cli version that Homebrew has, applies [a small change](Scripts/signal-cli/call-events.patch), and puts the result in `~/.local/opt/people-signal-cli`. The app uses that one as soon as it's there. It checks both downloads first: the source against Homebrew's checksum, and the release against the signature of signal-cli's author. The only other things it installs are Java and sequoia-sqv, which checks signatures, both from Homebrew. When the app asks for an update, it shows the command to run. To go back to Homebrew's signal-cli, delete that folder.

### LinkedIn

The app uses LinkedIn's official [data portability API](https://learn.microsoft.com/en-us/linkedin/dma/member-data-portability/member-data-portability-member), which hands you your own data. LinkedIn offers it only to members in the European Economic Area and Switzerland. Setting it up takes about ten minutes:

1. In the Mac app's Settings, under Accounts, choose Connect and [create an app](https://www.linkedin.com/developers/apps/new) on LinkedIn. Any name and logo will do. As its LinkedIn Page, choose [Member Data Portability (Member) Default Company](https://www.linkedin.com/company/member-data-portability-member-default-company). A page of your own won't work.
2. On the app's Products tab, request access to Member Data Portability API (Member).
3. [Create a token](https://www.linkedin.com/developers/tools/oauth) for the app with the scope `r_dma_portability_self_serve`, and paste it into People. If LinkedIn complains about a "state parameter", turn off your password manager's browser extension and try again.

LinkedIn can take a few hours to hand out anything the first time. After that the app looks for new messages about once an hour, and reads the whole inbox once a day.

- The API can only read. Nothing is ever sent or changed on LinkedIn.
- Your connections aren't added as people. If one has the same name as someone in the app, To review asks whether they are the same person. One whose email address is known here is linked without asking.
- Where someone works is filled in from LinkedIn if you and Contacts say nothing about it. LinkedIn removed employers and job titles from its downloads on 20 December 2026, and may do the same here.
- People you never wrote back to, such as recruiters, stay out of Notes and To review. Spam, drafts and advertisements aren't read.
- LinkedIn doesn't hand out photos of your connections. A message can come with its sender's photo, so only some people you write with have one from there.
- LinkedIn ends a token after a year at most. The app then asks for a new one.
- The token stays in the Keychain on that Mac. To revoke it, remove your app on LinkedIn under Settings › Data privacy › Permitted services.

## Code

| Folder | What is in it |
| --- | --- |
| `Sources/PeopleKit` | People, nudges, search, the encrypted database, and what [SyncKit](https://github.com/j23n/synckit) syncs of it |
| `Sources/PeopleImport` | Readers for Contacts, Messages, calls, calendar, email, Signal and LinkedIn, and saving to Contacts |
| `Sources/people-scan` | The command line check above |
| `App` | The app for Mac, iPhone and iPad |
| `site` | The website at [j23n.github.io/people](https://j23n.github.io/people/), plain HTML and CSS |

Spotting questions and plans, and saying what conversations were about, uses Apple's model on the device. Without Apple Intelligence both are off.

`make build` generates the project and builds the apps without signing. `Scripts/build.sh` does too, and keeps the full output in `logs/`. A build's number is the number of commits. `make` alone lists the other commands. The rules behind them are shared by all j23n apps and come from [apple-ci](https://github.com/j23n/apple-ci).

`make test` runs the tests, on a Mac or on Linux. On Linux it needs Swift, Rust, and the headers of SQLCipher, SQLite and zlib (`apt install libsqlcipher-dev libsqlite3-dev zlib1g-dev`).

To see the website while you change it, run `python3 -m http.server -d site` and open http://localhost:8000. A push to `main` publishes it.

[docs/sync.md](docs/sync.md) explains how sync and its encryption work.

## Not here yet

More settings, reminders for a whole group, replying to emails in the app, and Outlook accounts.

## License

People is licensed under the [Mozilla Public License 2.0](LICENSE). The packages in the app have their own licenses, which it shows in Settings › About › Acknowledgments. The website's fonts have the [SIL Open Font License](site/fonts/OFL.txt).
