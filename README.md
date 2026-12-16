<p align="center">
  <img src="docs/icon.png" width="128" alt="">
</p>

<h1 align="center">Smolder</h1>

<p align="center">
  A warm little Mac monitor that tells you what's eating your disk <em>before</em> it's full.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-2b2825" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-2b2825" alt="Apple silicon and Intel">
  <img src="https://img.shields.io/badge/Swift-no%20dependencies-e8863a" alt="Swift, no dependencies">
  <img src="https://img.shields.io/badge/license-MIT-e8863a" alt="MIT license">
</p>

<p align="center">
  <img src="docs/hero.png" width="860" alt="Smolder's storage breakdown, main panel and Clean up page">
</p>

Smolder lives in your menu bar. Hover to see CPU, memory, disk, battery, network and heat at a glance. Click the disk ring to see your biggest folders and what grew this week. When space gets tight, it shows what you can clear and how much you'd really get back.

## Why another one?

My Mac got down to 13 GB free, and working out why was harder than it should have been. Some of the sizes were misleading, too: one leftover browser folder looked like 2.8 GB, but deleting it would have freed almost nothing.

That's because macOS lets copies of a file share the same storage. Smolder asks the file system how much each cache would actually give back, and shows you that number.

## Features

**See it coming**
- The biggest folders on your Mac, and which ones grew over the last week
- A heads-up in the panel below 50 GB free, and notifications below 15 GB and 8 GB
- One quiet scan a day, in the background

**Clear it safely**
- **Safe** items are caches your apps and tools rebuild or download again. Smolder clears these for you.
- **Check first** items, such as Messages attachments, Docker and simulators, only get an Open button. Smolder never deletes them.
- Anything in use is skipped, and checked again just before clearing
- Every folder is listed before you confirm, and you see how much was really freed

**Keep an eye on everything else**
- CPU, memory and memory pressure, battery health, network speed and thermals
- The apps using the most CPU or memory, with their helpers counted together
- A small note in the panel when there's a newer version of Smolder

<p align="center">
  <img src="docs/details.png" width="600" alt="Folders that grew the most, and the confirmation listing each folder">
</p>

## Install

1. **[Download Smolder](https://github.com/brandonbynum/smolder/releases/latest/download/Smolder.dmg)**
2. Open the download and drag Smolder to your Applications folder.
3. Open Smolder. It has no Dock icon: look for it in the menu bar.

The download is signed, and Apple has checked it for malware. It needs macOS 14 or later.

If your menu bar is full, macOS may hide Smolder. Open it again from Applications or Spotlight to show its panel.

To update later, quit Smolder, then download it again and replace the old copy.

### Build it yourself

You need Xcode 26 or its Command Line Tools.

```sh
git clone https://github.com/brandonbynum/smolder.git
cd smolder
./build.sh install
```

This builds Smolder, puts it in your Applications folder and opens it. To update, run `git pull && ./build.sh install` in the same folder.

### Full Disk Access

macOS protects folders such as Messages, Pictures and Documents. To include them, turn on Smolder in **System Settings → Privacy & Security → Full Disk Access**, then choose **Scan again**. Without it, Smolder tells you which folders it left out.

This permission survives updates if you use the download. If you build Smolder without an Apple developer certificate, you may need to turn it on again after each build.

## What it can clear

| Item | What's in it |
|---|---|
| Package caches | Homebrew downloads, npm, pnpm, Yarn, Bun, pip, uv, CocoaPods, Swift packages, Cargo, Go, Gradle |
| Xcode build files | DerivedData |
| Test browsers | Puppeteer, Playwright |
| Updater leftovers | Old update downloads left behind by your apps |
| Browser leftovers | Copies that browsers make of themselves |

Clearing skips the Trash, because moving files there doesn't free any space. Your next build or install may take longer while these are downloaded again.

## How it stays safe

- **A fixed list.** Scans only measure folders. They can't add anything to the list of what can be cleared.
- **A second check.** Before clearing, each path has to match a separate list of allowed folders. Links that lead somewhere else are refused.
- **Your work is off limits.** Documents, Desktop, Downloads and common project folders are always refused.
- **Tested on throwaway folders.** `./test.sh` covers links, shared files, open apps and paths that must never be touched.

The rules are in [`Sources/Cleanup.swift`](Sources/Cleanup.swift).

## Privacy

Smolder collects nothing. Its one network request asks GitHub, once a day, for the number of the latest release. It sends nothing about you or your Mac, though GitHub sees your IP address, as with any visit. It never downloads or installs anything by itself, and you can turn this off with **Check for updates** in the panel's menu.

Scan results stay in `~/Library/Application Support/Smolder`. The package tools it runs to clear their own caches (npm, pip and uv) are the ones already on your Mac.

## Development

```sh
./test.sh     # run the tests
./build.sh    # build build/Smolder.app for Apple silicon and Intel
./release.sh  # make the signed download (needs a Developer ID certificate)
```

Some options help while working on it:

| Option | What it does |
|---|---|
| `--scan` | Measures everything, prints it and quits. Clears nothing |
| `--render out.png` | Saves a picture of the panel |
| `--page storage\|growth\|cleanup\|confirm\|result` | Picks the page to render |
| `--demo` | Uses sample data instead of your Mac's |
| `--simulate low\|warn\|critical` | Pretends space is running out |
| `--update 9.9.9` | Pretends that version is out, when rendering |
| `--no-glass` | Shows the look used before macOS 26 |

For example: `build/Smolder.app/Contents/MacOS/Smolder --render panel.png --demo --page cleanup`

Smolder is built for macOS 14 and later, but has only been run on macOS 26 so far. Reports from older versions are welcome.

## License

[MIT](LICENSE)
