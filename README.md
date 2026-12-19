# HFSit

Mount classic Mac OS Standard (HFS) discs and disk images on a modern Mac, read-only, right in Finder.

macOS dropped HFS Standard support years ago. HFSit brings it back as an FSKit file system extension: insert a Mac OS 8 CD in a USB drive, or double-click an HFS `.img`/`.iso`, and it shows up in Finder like any other disk. No kernel extension, nothing to keep running.

Website: [hfsit.xcf.ai](https://hfsit.xcf.ai)

## Features

- HFS Standard volumes on CDs, Apple Partition Map discs, raw images and DiskCopy 4.2 images
- Read-only, so nothing on the original disc can change
- Resource forks and Finder info (type and creator) come through, and copies keep them
- Classic icons (ICN#, icl8, ics#) are shown in Finder as modern icons
- A small menu bar app that lists mounted HFS disks and ejects them
- `hfsit` command line tool: `info`, `ls`, `cat`, `extract`, `icon`

## Install

1. Download `HFSit-<version>.zip` from [Releases](https://github.com/AgentiLoop/HFSit/releases/latest), unzip it and move **HFSit.app** to Applications.
2. Open HFSit. Its floppy icon appears in the menu bar.
3. Choose **Turn On the HFSit Extension…** and switch on **HFS Standard (HFSit)** under System Settings › General › Login Items & Extensions › File System Extensions.
4. Insert an HFS disc or open an HFS disk image.

Requires macOS 15.4 or later.

## Build

```sh
xcodegen generate          # HFSit.xcodeproj from project.yml
swift test                 # HFSCore tests
swift run hfsit ls disk.img
scripts/release.sh         # Developer ID signed, notarized zip in .build/release
```

## Format notes

[docs/FORMAT.md](docs/FORMAT.md) lists the structures HFSCore reads, the Apple source for each (Inside Macintosh, TN1150), and whether each has been tested, is spec-only, or still needs checking against real discs.

## License

MIT
