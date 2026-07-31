# Security Policy

OpenDiskLens runs with Full Disk Access and can move files to the Trash, including — behind an explicit
authorization prompt — root-owned files. Bugs in this class of tool destroy data. Reports are taken seriously.

For what the app can see and what it does with it — including how to verify that nothing leaves your machine —
see [`PRIVACY.md`](PRIVACY.md).

## Reporting a vulnerability

**Please do not open a public issue for a security bug.**

Use GitHub's private reporting: **Security → Report a vulnerability** on this repository
([direct link](https://github.com/ErickEsp117/OpenDiskLens/security/advisories/new)).

Include the macOS version, the OpenDiskLens version (`OpenDiskLens → About`, or `CFBundleShortVersionString`),
and the smallest reproduction you can manage. A filesystem layout that triggers it is worth more than a description
of it.

Expect an acknowledgement within 7 days.

## What counts as a security bug here

The project's central invariant is:

> The engine is allowed to be wrong about a size. It is never allowed to be wrong about a deletion.

Anything that breaks the second half is in scope, in particular:

- A path escaping the vetting in `AdminTrasher` — symlink, hard link, race, or unicode/quoting trick — and reaching
  the elevated removal path.
- Removal of anything under `/System`, a SIP-protected path, or another user's home.
- A deletion that is **not** reversible: anything that unlinks rather than moving to the Trash.
- A low-confidence uninstall leftover being pre-selected, so a user could delete it without deciding to.
- Protection verdicts computed on a non-canonicalized path, so a symlink decides the verdict for its target.
- Shell injection through a filename in any path that shells out.
- Materializing an `SF_DATALESS` file, which silently downloads cloud data.

## Not security bugs

- Reported sizes disagreeing with Finder or `du`. Size accuracy matters, but file an ordinary issue.
- Folders reported as unreadable without Full Disk Access. That is the design — it reports what it cannot see
  instead of quietly omitting it.
- The self-signed development certificate created by `make cert` being untrusted. It is a local development
  credential, is never distributed, and `CSSMERR_TP_NOT_TRUSTED` is expected.
- The app being unsigned by a Developer ID. Distribution signing needs a paid Apple account; builds from source are
  ad-hoc or self-signed by design.

## Supported versions

The project is pre-1.0. Only the latest commit on `main` is supported.
