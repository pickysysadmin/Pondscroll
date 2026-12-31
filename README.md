# Pondscroll

An RSS reader for iPhone, iPad and Mac that syncs with your own
[FreshRSS](https://freshrss.org) server.

Get it on the
**[App Store](https://apps.apple.com/us/app/pondscroll/id6831776231)**.

Features, screenshots, support and the privacy policy are on the website:
**[pondscroll.pickysysadmin.ca](https://pondscroll.pickysysadmin.ca/)**.

The source lives at
**[github.com/pickysysadmin/Pondscroll](https://github.com/pickysysadmin/Pondscroll)**.
Report bugs and suggest features in its
[issues](https://github.com/pickysysadmin/Pondscroll/issues).

## Building

You need Xcode with the iOS 27 and macOS 27 SDKs. Open `Pondscroll.xcodeproj` and run
the `Pondscroll` scheme. There are no third-party package dependencies.

To build for a device under your own Apple developer account, change the signing team
and the bundle identifiers (`ca.pickysysadmin.Pondscroll` and its test targets) to your
own.

## Tests

```sh
scripts/run-tests.sh changed     # before a commit: unit tests, plus the UI tests for what changed
scripts/run-tests.sh             # unit tests, iPhone simulator
scripts/run-tests.sh unit mac    # unit tests, macOS
scripts/run-tests.sh ui          # UI tests, iPhone simulator
GENTLE=1 scripts/run-tests.sh    # slower and cooler: stays under ~80% CPU
scripts/bench-tests.sh           # measure CPU and wall time per mode
```

The script header lists the other options. The unit tests run without a network
connection. The live integration tests (`GReaderLiveTests`) need a FreshRSS account
you don't mind the tests changing: put its details in `.env.local` at the repo root.
Without that file they're skipped.

```sh
PONDSCROLL_TEST_URL=https://rss.example.com
PONDSCROLL_TEST_USER=username
PONDSCROLL_TEST_PASSWORD=api-password
```

`.env.local` is ignored by git. Use the account's FreshRSS API password, not its
login password.

## Contributing, security and license

- Bug reports, ideas and pull requests are welcome. Please read
  [CONTRIBUTING.md](CONTRIBUTING.md) first, since it includes one licensing term for App
  Store distribution.
- Report security problems privately, as described in [SECURITY.md](SECURITY.md).
- Pondscroll is free software, licensed under the GNU General Public License, version 3
  or (at your option) any later version. See [LICENSE](LICENSE).

Pondscroll bundles [Readability.js](https://github.com/mozilla/readability) (Apache
License 2.0). The license doesn't cover the Pondscroll name, logo or app icons.

If this app was useful, you can [buy me a coffee](https://buymeacoffee.com/pickysysadmin).
