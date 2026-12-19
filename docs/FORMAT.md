# HFSit on-disk format notes and provenance

This page covers the structures HFSCore reads, where each layout comes from, and how much of it is backed by
evidence. It is a provenance record, so it separates what is confirmed from what is assumed.

## Sources (authorities)

| Ref | Source | Used for |
|-----|--------|----------|
| **IM:Files** | Apple, *Inside Macintosh: Files* (1992), ch. 2 "File Manager" | MDB, catalog and extents B-trees, catalog records |
| **IM:MMT** | Apple, *Inside Macintosh: More Macintosh Toolbox* (1993), ch. 1 "Resource Manager" | Resource fork header, map, type and reference lists |
| **IM:TE** | Apple, *Inside Macintosh: Macintosh Toolbox Essentials* (1992), ch. 7 "Finder Interface" | BNDL / FREF / ICN# / icl8 / ics# icon families, Finder flags |
| **TN1150** | Apple, Technical Note TN1150 "HFS Plus Volume Format" | `H+`/`HX` signatures, HFS wrapper (`drEmbedSigWord`) detection only |
| **IM:Devices** | Apple, *Inside Macintosh: Devices*, SCSI Manager / partition map | Driver Descriptor Map (`ER`) and partition map entries (`PM`) |
| **DC42** | Apple DiskCopy 4.2 image format (community-documented; no Apple primary source in this repo) | 84-byte image header |
| **hfsutils** | Robert Leslie, hfsutils (third-party HFS implementation) | Builds the test fixtures. It is a second opinion, not an authority |

The page numbers come from comments in the code (`HFSVolume.swift:12`, `ResourceFile.swift:3`, `ClassicIcon.swift:185`).
Nobody has checked them against the printed books for this document.

## Evidence levels

- **Tested**: a test in `Tests/HFSCoreTests` exercises it, using fixtures from `scripts/make-fixtures.sh`.
  The fixtures are written by **hfsutils**, not by Apple software. So "tested" means "agrees with hfsutils and the
  spec", not "matches what Mac OS wrote".
- **Spec only**: written from the source above, but no test or fixture covers it.
- **Observed**: found by experiment on this Mac (macOS/FSKit behavior), not from a spec.
- **Unverified on real media**: no real Apple-mastered CD or floppy image is checked into the repo or the tests. Every
  structure below is still waiting to be confirmed against one.

## Containers (`Sources/HFSCore/Container.swift`)

| Structure | Source | Evidence |
|-----------|--------|----------|
| Raw HFS volume, MDB at byte 1024, signature `BD` (0x4244) | IM:Files | Tested: `ContainerTests.raw` |
| DiskCopy 4.2 header: 84 bytes, data size at 64, tag size at 68, magic 0x0100 at 82 | DC42 | Tested: `ContainerTests.diskCopy42` (header built by our own Python in `make-fixtures.sh`, so this check is circular). Checksums are not verified. Tag data is ignored. |
| Apple partition map with 2048-byte DDM block size and 2048-byte entry spacing (CD masters) | IM:Devices | Tested: `ContainerTests.applePartitionMap2048` (map built by our own Python, so circular) |
| Apple partition map with 512-byte spacing, or mixed 512/2048 units | IM:Devices | Spec only. Mixed units are an **inference** ("CD-ROM masters often use…", `Container.swift:67`) that no sample confirms |
| Only `Apple_HFS` / `Apple_HFSX` partitions are probed | IM:Devices | Spec only |
| HFS+ / HFSX signatures; HFS wrapper detected by `H+` at MDB offset 124 (`drEmbedSigWord`) | TN1150 | Spec only. HFS+ volumes are reported but left to macOS, and no HFS+ fixture exists |

## HFS volume (`Sources/HFSCore/HFSVolume.swift`)

| Structure | Source | Evidence |
|-----------|--------|----------|
| Master Directory Block fields (dates 2/6/64, attributes 10, block counts 18/34, block size 20, first block 28, next CNID 30, name 36, file/folder counts 84/88, Finder info 92, extents file 130/134, catalog file 146/150) | IM:Files | Partly tested: volume name, block size and catalog/extents extents are used by every `VolumeTests` case. Dates, attributes, counts and Finder info are **spec only** |
| Allocation block addressing: `offset + drAlBlSt*512 + block*drAlBlkSiz` | IM:Files | Tested: every fork read |
| B-tree header node (depth 14, root 16, first leaf 24, node size 32) | IM:Files | Tested; `catalogHasIndexNodes` checks depth ≥ 2. Only 512-byte nodes are covered. Larger node sizes are spec only |
| Index node descent, leaf sibling chain (`fLink`) | IM:Files | Tested: `catalogHasIndexNodes`, `listing`, `nestedPathsAndIDs` |
| Extents overflow keys (fork type 0x00/0xFF, CNID, start block) | IM:Files | Data fork tested (`fragmentedFileUsesOverflowExtents`). **Resource-fork overflow is spec only** |
| Catalog key (parent ID at 2, Pascal name at 6, max 31 bytes) | IM:Files | Tested |
| Folder record (type 1): flags, valence, ID, dates, DInfo/DXInfo | IM:Files | ID and valence tested (`nestedPathsAndIDs`). Dates and Finder info are spec only |
| File record (type 2): flags, FInfo, ID, fork sizes, dates, FXInfo, data/resource extents | IM:Files | Type/creator, ID, both forks tested (`typeCreatorAndText`, `resourceFork`). Locked flag, dates and FXInfo are spec only |
| Thread records (types 3/4) for lookup by CNID | IM:Files | Folder threads tested (`nestedPathsAndIDs`). File threads only exist when `fThdFlag` is set. The full-catalog fallback scan is tested only indirectly |
| Names are Mac Roman; "/" shown as ":" in POSIX paths | IM:Files (Mac Roman); the ":" mapping is an HFSit convention | Tested: `listing` (`Café ƒ™`, `A:B`) |
| Case-insensitive lookup | IM:Files | Tested with ASCII only. HFSit uses Foundation's `.caseInsensitive`, not the classic Mac OS `RelString` ordering. That is an **approximation** that may differ for accented characters |
| Dates: seconds since 1904-01-01, local time | IM:Files | Spec only. Converting with the *current* time zone is an assumption |

## Resource forks (`Sources/HFSCore/ResourceFile.swift`)

| Structure | Source | Evidence |
|-----------|--------|----------|
| Header (data/map offset and length), map type list at 24, name list at 26, 12-byte reference entries with 24-bit data offset | IM:MMT | Tested only on forks that `ResourceFile.adding` builds itself (`ClassicIconTests`), so the test is circular. The 300-byte fixture fork is opaque bytes, not a real resource map. **No resource fork written by a real Resource Manager is tested** |
| `adding` keeps existing data byte-for-byte and rewrites the map | HFSit design | Tested: `addingKeepsExistingResources` |

## Classic icons (`Sources/HFSCore/ClassicIcon.swift`)

| Structure | Source | Evidence |
|-----------|--------|----------|
| ICN# / ics# (1-bit icon + mask), icl8 / ics8, icl4 / ics4 | IM:TE | ICN# and ics# tested on synthetic data (`icnsFromICNHash`). 8-bit and 4-bit decoding are spec only |
| 8-bit system palette (6×6×6 cube + ramps) | IM:TE / standard `clut` 8 | Tested only for its own construction (`palettes`). Not compared against a ROM clut dump |
| 4-bit system palette values | Commonly published `clut` 4 values | Spec only. **No primary source cited** |
| Custom icon ID −16455, `kHasCustomIcon` 0x0400, `kHasBundle` 0x2000 | IM:TE | Spec only |
| BNDL → FREF → ICN# resolution | IM:TE | **Spec only. No test** |
| Finder reads custom icons via `..namedfork/rsrc` in 128 KiB pieces; FSKit getxattr has no offset, so it fails beyond that | Experiment | Observed (`ClassicIcon.swift:101`). Not documented by Apple |

## To confirm against real media

To raise these items from "spec only" or "circular", add real images to the fixtures:

1. An Apple-mastered HFS CD-ROM (Mac OS 8/9 install disc) with a 2048-byte APM and real BNDL/icl8 resources.
2. A DiskCopy 4.2 floppy image made by Apple's DiskCopy (real checksums, and tag data on 400K/800K disks).
3. A 512-byte-block APM hard disk image.
4. A volume with a resource fork big enough to use overflow extents, and catalog nodes larger than 512 bytes.
5. An HFS-wrapped HFS+ volume, to check that it is detected and declined.

When an item is confirmed, update its Evidence cell with the image name and the test that covers it.
