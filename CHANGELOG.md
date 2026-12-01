# Changelog

All notable changes to Lander are listed here, newest first. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

Lander is published as a rolling Docker image, `ghcr.io/sicknett/lander:latest`, built from every change to `main`. No version has been tagged yet, and the server still reports itself as **0.1.0**; the changes under *Unreleased* are already in the `latest` image.

## [Unreleased]

### Added

- **ARM support.** The Docker image is now built for both `linux/amd64` and `linux/arm64` (Apple-chip Macs, Raspberry Pi 4 and 5 with a 64-bit OS, ARM NAS boxes) and published as one multi-architecture image.
- **Password reset from the machine.** `lander reset-password <user> [new password]` sets a forgotten password (a random one is made and printed when none is given), and `lander users` lists the users. In Docker: `docker exec lander lander reset-password <user>`. Both work only on the machine itself, never over the network.
- **Password reset for NAS apps without a terminal.** `LANDER_RESET_ADMIN_PASSWORD` (with `LANDER_RESET_ADMIN_USER` to choose the admin) sets an admin's password at start. It is applied only when it differs from the current password, so leaving it set does not sign everyone out at every start.
- **Data ownership fixed at start.** A new entrypoint starts as root only to hand the data folder to Lander's user, then runs Lander as that user, so a bind-mounted folder created by Docker or a NAS works without manual `chown`. `PUID` and `PGID` choose the user and group (default `10001`).
- **The computer's address on the admin page.** *Connect an app* now lists the address set in `LANDER_PUBLIC_URL` and the machine's own home-network addresses, leaves out Docker's internal addresses, and explains how to find the right address when Lander cannot see it.
- **Lookup by provider id.** `/Items` answers `AnyProviderIdEquals` (IMDb ids, and TMDB and TVDB ids when a TMDB key is set) for any title the addons know, not only titles in a library. Such titles are made on the spot with the same stable ids a library would give them, so their pages, sources and episodes work as usual.
- **Install guide.** A step-by-step guide with screenshots for Mac, Windows, Linux and NAS, as [PDF](docs/Lander-Install-Guide.pdf) and [HTML](docs/install-guide/guide.html).

### Changed

- **Docker Compose file** rewritten to work as it is on a NAS (Synology, QNAP, Unraid, TrueNAS): a Docker-managed volume by default, with every optional setting explained in comments.

### Security

- **Addresses from addons are checked before Lander fetches them.** Only `http` and `https`, and only public addresses: no home network, loopback or cloud metadata addresses, unless the address is the addon's own. Checked after DNS and again on every redirect.
- **The checked address is the one connected to.** Plain-http fetches connect to the address that was checked; https keeps its certificate check and must resolve the same way twice. Redirects are followed one hop at a time, each checked.
- **Tighter home-addon exemption.** An addon on a home or local address may reach only the addresses and port it had when it was added. An addon on a public name never gets the exemption, whatever its name points at later.
- **Download size caps.** Addon and TMDB answers (10 MB) and subtitles (5 MB) are capped while downloading, and an answer that says it is too large is refused before its body.
- **Subtitles and streams need a signed-in user.**
- **Pass-through only for found sources.** Lander streams only a source it found for that title; any other source id falls back to the title's own best source.

## [0.1.0] - 2026-12-01

The first version.

### Added

- A self-hosted media server with a **Jellyfin-compatible API**, so Jellyfin apps sign in to it as to a Jellyfin server.
- **Addons as libraries**: add addons in the Stremio addon protocol by their `manifest.json` link, and choose which catalogues become libraries.
- **Sources found in parallel and ranked before Play**, using configurable source rules (order, resolution, HDR, size, cached first, keep to the same release).
- **Direct play by redirect**, with pass-through for sources whose addon requires headers. No transcoding.
- **Catalogues cached** in SQLite and refreshed in the background; the next episode's sources found while the current one plays.
- **Track details** read from Matroska headers, and subtitles from subtitle addons.
- **Users** with their own progress, Continue Watching, Next Up, favourites and played state.
- **Optional TMDB** artwork, cast and descriptions.
- **Admin page** at `/web` for addons, libraries, source rules, server settings and users.
- **Docker image** built by GitHub Actions and published to `ghcr.io/sicknett/lander`.

[Unreleased]: https://github.com/sicknett/lander/compare/04c8c8d...main
[0.1.0]: https://github.com/sicknett/lander/commit/04c8c8d
