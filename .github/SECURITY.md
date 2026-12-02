# Security

Report vulnerabilities privately through
[private vulnerability reporting](https://github.com/normalengineering/words/security/advisories/new),
not in a public issue.

Include the iOS version, device, and steps to reproduce, plus the dictionary file or
link that triggers it if there is one. Unverified AI-generated reports will be closed.

Only the latest App Store version is supported.

## In scope
- Data leaving the device: history, saved words, lookups or dictionaries
- A dictionary file, archive or download that writes outside its own folder, exhausts
  storage or memory, or crashes the app on import
- Definitions that run script or load remote content (they render with JavaScript off
  and remote content blocked)
- A `words://` link, Shortcut or catalog entry that makes the app download, delete or
  open something without the user asking

## Out of scope
- The content of third-party dictionaries, which goes to their publishers
- iOS bugs, which go to Apple
- Jailbroken devices
