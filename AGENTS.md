# Agent instructions

These instructions apply to every coding agent working in this repository.

## Start of work

Before making changes:

1. Read [DESIGN.md](DESIGN.md) in full.
2. Read [README.md](README.md) in full.
3. Follow the design. Do not add product behavior that DESIGN.md does not
   allow. If a requested change conflicts with DESIGN.md, stop and flag the
   conflict instead of working around it.

## Keep the documents current

In the **same change** as the code or project edit:

- Update `DESIGN.md` when requirements or design decisions change, including
  decisions made while implementing an item listed as open.
- Update `README.md` when features, setup, usage, or architecture change.

Do not leave the documents describing a previous version of the app.

## Public repository privacy

This repository is public. It must not reveal anything personal.

Do not add personal names, personal information, real podcast feed URLs,
credentials, secrets, signing or team identifiers, or local machine paths.
Use neutral wording. Tests and fixtures must use fictional data.

## Comments and learning

The owner is an experienced C/C++ developer who is new to Swift.

Write very well commented code. Briefly explain Swift-specific features,
Apple frameworks, and anything else beyond language basics. Compare with C++
where that helps.

## Current status

The first complete version of the iPhone app is implemented. Open
`AggressiveSitting.xcodeproj` in Xcode to build and run it. Do not treat this
file as a substitute for DESIGN.md.

The committed app bundle identifier is `me.mcgroarty.aggressive-sitting`.
Keep signing team identifiers out of the repository.
