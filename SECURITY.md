# Security Policy

## Scope

This repository is a personal hobby project maintained by one person in their spare time.
It is provided as-is under the GPL, without warranty. That said, I take security reports
seriously and will do my best to address genuine vulnerabilities promptly.

This policy covers the Pondscroll app for iPhone, iPad and Mac: this source code and the
builds published on the App Store.

## Reporting a Vulnerability

Please contact me privately so I have a chance to investigate and release a fix before
the issue is disclosed publicly. Please don't open a public issue for a security problem.

**GitHub:** use [Report a vulnerability](https://github.com/pickysysadmin/Pondscroll/security/advisories/new)
on the repository's Security tab. Only you and I can see the report, and we can discuss
it and agree on a fix there.

**Email:** `eric@pickysysadmin.ca`, if you'd rather not use GitHub.

I use [Proton Mail](https://proton.me), so if you also have a Proton Mail account,
your message will be end-to-end encrypted automatically. Otherwise, you can use my
PGP public key below to encrypt your report before sending if you'd like.

### PGP Public Key

Fingerprint: `7e939b9d996f2c55011f054d9e5623939b09aa50`

```
-----BEGIN PGP PUBLIC KEY BLOCK-----

xjMEZkkOiRYJKwYBBAHaRw8BAQdAU5FcJKQyiXiPxa8ha56xJYaxGFYKIJ7E
vhf9ZWFSgzrNLWVyaWNAcGlja3lzeXNhZG1pbi5jYSA8ZXJpY0BwaWNreXN5
c2FkbWluLmNhPsKMBBAWCgA+BYJmSQ6JBAsJBwgJkJ5WI5ObCapQAxUICgQW
AAIBAhkBApsDAh4BFiEEfpObnZlvLFUBHwVNnlYjk5sJqlAAACA3AP9rx5Ke
Dpj9FTB5iObHDJJwb+fcz4as7sdgZnSwfkrvzQEAp7a+mit1ieGOVcK8lsiE
K5BPBo37Quv6w7m4ChttjwbOOARmSQ6JEgorBgEEAZdVAQUBAQdAufcj3pDQ
AYZb+CxM5QxbHO142tcrV8fzyJ1fSphpKlIDAQgHwngEGBYKACoFgmZJDokJ
kJ5WI5ObCapQApsMFiEEfpObnZlvLFUBHwVNnlYjk5sJqlAAAKeVAPoCf5Bl
qSjqWWfflwT3odGatLAiNXPwdiBqSKccP/fjdQEAhoOe+sepRobB7JCQEY++
f0GoJfcdCrqX6j5xVw6QOAE=
=/oT/
-----END PGP PUBLIC KEY BLOCK-----
```

Please include in your report:
- A description of the vulnerability and its potential impact
- Steps to reproduce or a proof-of-concept (if possible)
- The app version and build, and the device and OS version you saw it on
- Any suggested mitigations you have in mind

I will acknowledge your report within **7 days**, though as a solo developer
with a day job, a faster reply is not always possible. I'll keep you updated as I work
through the issue.

## What to Expect

- I'll confirm whether I can reproduce the issue and consider it a valid vulnerability.
- I'll work on a fix in a private branch and release it as soon as I reasonably can.
  App Store releases also have to pass App Review, which can add a few days.
- I'm happy to credit you in the release notes / changelog if you'd like — just let me
  know your preferred name or handle.
- I follow a **90-day disclosure timeline**: if a fix isn't ready within 90 days, I'll
  let you know and we can agree on next steps together.

## Out of Scope

Given the nature of this project, the following are generally not considered
in-scope vulnerabilities:

- Issues that require physical access to an unlocked device, or a jailbroken device
- Vulnerabilities in dependencies — please report those upstream. That includes the
  bundled [Readability.js](https://github.com/mozilla/readability) and the
  [FreshRSS](https://github.com/FreshRSS/FreshRSS) server the app talks to
- Theoretical vulnerabilities with no practical attack vector
- Issues in older, unsupported versions (check the latest release / `main` branch)

## Supported Versions

I only maintain the latest version. If you're running an older version,
please update before reporting.

## Public Disclosure

I follow a coordinated disclosure approach. Once a fix is released, I'm happy for you to
publish your own write-up. Please give me at least 30 days after the fix is
out before doing so.

---

## Known Limitations / Accepted Risks

The following are known security trade-offs that have been evaluated and accepted for this project:

- **Articles load images from third-party hosts:** feed content points at images hosted
  wherever the publisher put them, so opening an article tells those hosts your IP
  address, like any RSS reader or web browser does. To limit this, the reader runs no
  JavaScript from feed content, replaces every `<iframe>` embed with a placeholder card
  that only opens on a tap, keeps no cookies or storage between articles, and sends
  Global Privacy Control (`Sec-GPC: 1`) on every request. Referrers are left alone on
  purpose: many sites refuse to serve hotlinked images without one.

- **DNS rebinding is narrowed, not closed:** fetching the full text of an article starts
  from a URL the feed supplied. Pondscroll refuses non-HTTPS URLs and any host that is,
  or resolves to, a loopback, private (RFC 1918), link-local or `.local` address, and
  checks every redirect the same way. The name is resolved once for that check and again
  by the system when it connects, so an attacker-controlled DNS server that answers
  differently the second time can still win the race. The request is blind (nothing from
  the response gets back to the attacker) and needs you to open that article.

- **Your FreshRSS server is trusted:** it receives your username and API password, and
  it decides what feeds, articles and favicons the app shows. Pondscroll treats its
  responses as untrusted input when parsing them, and only loads favicons from the exact
  host and port you entered, but a server you don't control can see everything you read.

- **HTTPS is required, with no opt-out:** there is no setting to allow plain HTTP. A
  self-hosted server with a certificate from a private CA works only if that CA is
  installed and trusted on the device.

- **iCloud sync is optional and moves your sign-in to iCloud Keychain:** with iCloud
  sync off, credentials are stored in the device's Keychain and never leave it, not even
  in backups. With it on, they're stored in iCloud Keychain, which is end-to-end
  encrypted. Settings such as service URLs sync through the iCloud key-value store,
  which isn't end-to-end encrypted; credentials and service keys are never written there.

- **Full-text services see the articles you fetch:** if you configure a FiveFilters or
  Mercury server for full-text extraction, it receives the URL of each article you fetch
  through it, plus its API key if you set one. Readability on the device needs no server.

- **Private Cloud Compute summaries are off until you turn them on:** summaries are written
  by the model on your device. If you choose Private Cloud Compute in Settings, the text of
  the article and your summary instructions are sent to Apple's servers, either for every
  article you summarize or only for ones too long for your device. Apple's
  [published design](https://security.apple.com/blog/private-cloud-compute/) is that they're
  used only to answer the request and aren't kept. The choice is made on each device and
  doesn't sync. *From version 1.0.3.*

- **Cached articles use the system's default file protection:** the local cache (article
  text, extracted full text, AI summaries and reading progress) is encrypted until the
  device is unlocked for the first time after a restart, and readable by the system after
  that. It's included in device backups. This is the default for iOS apps and matches
  most RSS readers. Credentials aren't affected: they're in the Keychain, as described
  above.

---

*This policy was last updated: 2026-12-31*
