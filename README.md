<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo-on-dark.png">
    <img src="docs/logo-on-light.png" alt="Dupebot" width="300">
  </picture>
</h1>

Dupebot finds duplicate files on your Mac, shows you every copy side by side and moves the ones you pick to the Trash. If you change your mind, it puts them back.

macOS 13 or later, Apple silicon. Free, with no account. Dupebot makes no network connections of its own.

[**Download Dupebot**](https://github.com/tommyent/dupebot/releases/latest) · [Website](https://tommyent.github.io/dupebot/)

![Dupebot showing a set of four copies of one photo, with the copies to remove marked](docs/review.png)

## Install

1. [Download the latest DMG](https://github.com/tommyent/dupebot/releases/latest) and open it.
2. Drag Dupebot to Applications and open it from there.
3. macOS asks before Dupebot reads folders such as Documents, Downloads or an external drive. Allow the ones you want to scan.

The release is signed and notarized.

## Find duplicates

Drop folders into the window, or click **Add Folders…**, then click **Scan**. Dupebot remembers your folders for next time.

**Find by** sets what counts as a match:

| | Matches |
|---|---|
| **Exact copies** | Files with the same contents, even when their names differ. Also lists folders with the same files, and apps that share a bundle ID |
| **Same name** | The full filename, including its case and extension |
| **Similar names** | Names that differ only in case, accents, spacing, punctuation or endings such as "copy 2" |
| **Same size** | Files of the same size, without reading them |
| **Similar images** | The same picture resized, saved again or slightly edited |
| **Similar audio** | The same recording in another format or quality |
| **App versions** | Apps that share a bundle ID |

Only **Exact copies** compares every byte. Look at the matches from the other modes before you remove anything.

## Review and remove

Results are grouped into sets. Pick a kind of file in the sidebar, or filter by name, path or extension.

- **↑ ↓** move between sets, **← →** between copies, and **Space** opens Quick Look.
- Mark each copy **Keep** or **Remove**, or click **Keep Only This Copy**.
- **Mark All Sets** keeps the oldest or the newest copy in every set on screen.
- **Move to Trash…** works on exact copies. Just before each move, Dupebot compares the file with a kept copy once more, and leaves it alone if either has changed.
- **Move to Folder…** puts marked files in a folder on the same drive instead.

Nothing moves until you confirm. Matching folders and apps are shown for review only: open them in Finder to remove them.

**Scan options…** has a list of folders to **always keep**, folders to ignore, a minimum size and file extensions to skip.

## Restore

**Restore Files…** lists every cleanup, also from before you last quit. Put back one file or a whole cleanup. If another file has taken the name, both stay as they are. Files can't come back once you empty the Trash.

![The Restore list with two cleanups](docs/restore.png)

## Good to know

- Dupebot skips hidden files, empty files, files that are only in the cloud, the contents of packages such as photo libraries, and the folders where a NAS keeps deleted files. It also skips what it moved to a folder itself.
- A scan of the whole startup disk leaves out `/System` and `/Library`.
- Some folders need every file they hold, such as a project, a website or a copied DVD. Don't scan those, or add them to **always keep** in **Scan options…**.
- A folder with hidden files, empty files, packages or links in it isn't listed as a matching folder. The duplicates inside it are.
- A copy you made in Finder on the same drive can share its space with the original. Removing it then frees less than its size.
- Many network drives have no Trash. Dupebot can scan them, but leaves their files in place.
- On ExFAT and FAT drives, such as most camera cards, **Move to Folder…** isn't available. **Restore Files…** copies a file back there and leaves the other copy in the Trash.
- **Similar images** finds a copy with a few percent cropped off. It can miss one with more than that cut away. Of the camera RAW formats, it compares only DNG.
- **Monitor every 5 min** scans again while nothing is marked. After you close the window, Dupebot stays in the Dock and keeps scanning, and the next scan clears your marks. Its icon shows how many new sets it found. Click it to see them, or quit Dupebot to stop.

## Build from source

You need Xcode 26 or later.

```sh
zsh build.sh            # .build/Dupebot.app
```

Run the checks, which use temporary files and small disk images:

```sh
mkdir -p .build
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -parse-as-library \
  Sources/{Scanner,Media,Cleanup,Library,Review,Preview}.swift Bench/Checks.swift -o .build/checks
.build/checks
```

## Licence

[MIT](LICENSE)
