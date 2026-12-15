# Alboria App

The Alboria App is the macOS app for Alboria: your game library, the social spaces (friends,
profiles, houses, achievements) and Sera Collection, in one place. Every Alboria game except Azura is
downloaded and played through it. Using the social spaces needs an Alboria account, which can be
created in the app.

It runs on macOS on Apple Silicon only.

The code is public and source-available under the [PolyForm Strict License 1.0.0](LICENSE), not open
source: you may read it and use it for noncommercial purposes, but not change it or share it. The
names Alboria, Alboria App and Sera and the artwork are reserved ([TRADEMARKS.md](TRADEMARKS.md)).

## Stack

- **Native shell in Swift** (SwiftUI, with AppKit where needed): the window, the sidebar and the
  library are native, so they start fast, use little memory and scroll at the display's full rate.
- **Social views from the website.** The social spaces are the same React and TypeScript views as
  alboria.org (`packages/social` and `packages/social-app` in alboria-web), shown in a `WKWebView`:
  - they are served from inside the app at `alboria://app/` by a scheme handler
    ([AppSchemeHandler.swift](App/Web/AppSchemeHandler.swift)), with a strict Content Security
    Policy (scripts only from the app, images also from `https://alboria.org`, requests only to the
    Alboria API);
  - the web view exists only while a social view is open and is torn down when it closes;
  - the shell and the page talk over a JSON bridge: the page posts to
    `window.webkit.messageHandlers.alboria`, the shell answers through `window.alboriaReceive`
    ([SocialBridge.swift](App/Web/SocialBridge.swift), [alboria-host.js](App/Web/alboria-host.js)).
    The shell exposes it to the social bundle as `window.alboriaHost`, the contract in alboria-web's
    `packages/social-app/src/host.ts`.
- **Later:** controllers and haptics through GameController and CoreHaptics; updates through
  Sparkle 2 (always off in the DEV install).

Until the social bundle is wired in, [WebContent/](WebContent) holds a placeholder page that exercises
the scheme handler, the host object, both directions of the bridge and the Content Security Policy.

## Building and running

You need Xcode 27 (or newer) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) **2.49.0**:

```sh
brew install xcodegen
```

The Xcode project is generated from [project.yml](project.yml) and is never committed. After cloning,
and whenever `project.yml` or the folder layout changes:

```sh
./scripts/bootstrap.sh
open AlboriaApp.xcodeproj
```

Pick a scheme and run (⌘R):

| Scheme | Runs | Configuration |
| --- | --- | --- |
| **Alboria App (DEV)** | the DEV install, for daily work | `Debug` (Profile and Archive use `Release-DEV`) |
| **Alboria App** | the published app | `Release` |

From the command line:

```sh
xcodebuild -project AlboriaApp.xcodeproj -scheme "Alboria App (DEV)" -configuration Debug -derivedDataPath build/DerivedData build
open "build/DerivedData/Build/Products/Debug/Alboria App (DEV).app"
```

### Before opening a pull request

Run the check. It generates the project, builds the three configurations, runs the unit tests and
checks that the DEV and published bundles carry their own identities and are Apple Silicon only:

```sh
./scripts/check.sh
```

The same script runs in GitHub Actions on every pull request
([.github/workflows/check.yml](.github/workflows/check.yml)), on a GitHub-hosted macOS runner.

## The DEV install

Every Alboria app has a development install beside the published one, so both can be installed and
run side by side without touching each other's data:

| | Published | DEV |
| --- | --- | --- |
| Name | Alboria App | Alboria App (DEV) |
| Bundle identifier | `org.alboria.app` | `org.alboria.app.dev` |
| Data folder | `~/Library/Application Support/org.alboria.app` | `~/Library/Application Support/org.alboria.app.dev` |
| Default saves folder | `~/Library/Application Support/org.alboria.app/Saves` | `~/Library/Application Support/org.alboria.app.dev/Saves` |
| Icon and window | Alboria icon | DEV band on the icon, "(DEV)" in the window title, DEV badge in the toolbar |
| Updates | on (once Sparkle is added) | always off |
| Development-only code | not compiled in | compiled in (`#if ALBORIA_DEV`), e.g. Safari Web Inspector on social views |

The saves folder is a default: a later Settings choice can point it elsewhere. Finder hides
`~/Library`, so the Library page has a **Show in Finder** button for it.

The identity comes only from the build configuration: [Config/Dev.xcconfig](Config/Dev.xcconfig) for
`Debug` and `Release-DEV`, [Config/Published.xcconfig](Config/Published.xcconfig) for `Release`. Nothing
at run time can turn one into the other.

## Azura's hand-over

On macOS, Azura's launcher (Azura 1.0) installs the App and hands it over the account, its settings
and where the game's data is, in an export file. The contract is alboria-notes
`alboria-app/azura-handover.md`. The App's side is in [App/Handover](App/Handover):

- the export reaches the App as `--import-from-azura <path>`, or is found in the launcher's
  `handover/handover.json` at start and at every activation (an App that is already running never sees
  the argument);
- it is read only from the paired launcher's own data folder: `com.gears3azura.launcher` for the
  published App, `com.gears3azura.launcher.dev` for the DEV install (only DEV builds contain that name);
- the launcher's language and, for a tester, its testing-builds choice fill in what the player has not
  set in the App;
- the App signs in on its own: it shows a code, and the player types it in the launcher, which is
  signed in and opens its code dialog by itself, to approve this Mac. Switching from another account
  the App had unlinks that account's key from this Mac. A launcher in local mode has no account, so
  there the player may use the App's own sign-in (sign in or create an account) or go on without one.
  Until the App's sign-in supports this, the App says so, and only a launcher in local mode can finish
  (without an account);
- it keeps a copy of the export in `<data folder>/handover/azura-export.json` and answers in the
  launcher's `handover/result.json` (`done`, `failed` or `cancelled`).

## Repository layout

```
project.yml              XcodeGen spec
Config/                  xcconfig files: shared settings and the two identities
App/
  AlboriaApp.swift       entry point and window
  AppDelegate.swift      launch arguments, activations and quitting (Azura's hand-over)
  Environment/           AppIdentity: DEV or published, folders, updater switch
  Handover/              Azura's hand-over, step 1: the launcher's export, settings, result.json
  Settings/              the App's own settings (testing builds opt-in)
  Shell/                 native views: sidebar, library, social view frame
  Web/                   scheme handler, bridge, host shim, social web view
  Resources/             Info.plist, entitlements, asset catalog (both icons)
WebContent/              pages served at alboria://app/ (placeholder for now)
Tests/AlboriaAppTests/   unit tests
Design/AppIcon/          icon artwork (artwork.png, 1024 px)
scripts/                 bootstrap.sh, check.sh, make-icons.swift
```

The icons are drawn by `swift scripts/make-icons.swift`, and the PNGs are committed. From 64 px up
they are cut from `Design/AppIcon/artwork.png` (made with Blueprint Studio); the 16 and 32 px images
are drawn in vector by the script (the same twilight background and the website's logo, flat and
larger), so the planet stays sharp. The DEV band is drawn by the script on top of the published icon.
