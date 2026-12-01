<p align="center">
  <img src="docs/assets/lander-logo.svg" alt="Lander logo" width="112" height="112">
</p>

<h1 align="center">Lander</h1>

<p align="center">
  <strong>A small, fast, self-hosted media server that turns addons into libraries for your Jellyfin apps.</strong>
</p>

<p align="center">
  <a href="https://github.com/sicknett/lander/actions/workflows/docker.yml"><img src="https://github.com/sicknett/lander/actions/workflows/docker.yml/badge.svg?branch=main" alt="Docker image build"></a>
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/version-0.1.0-1f9d74" alt="Version 0.1.0"></a>
  <a href="https://github.com/sicknett/lander/pkgs/container/lander"><img src="https://img.shields.io/badge/platforms-amd64%20%7C%20arm64-2b7bb9" alt="Platforms: amd64 and arm64"></a>
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-source%20available-6e7781" alt="Licence: source available"></a>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="docs/Lander-Install-Guide.pdf">Install guide (PDF)</a> ·
  <a href="#configuration">Configuration</a> ·
  <a href="#roadmap">Roadmap</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

> [!NOTE]
> Lander is **source available, not open source**. You may download and run the published Docker image for personal, non-commercial use. The source is here to read, not to copy, change or redistribute. See [LICENSE](LICENSE).

## Why Lander?

Jellyfin apps are some of the best players around, but they expect a server full of files. Lander is a server that has none. It gathers **sources** (today, addons that speak the Stremio addon protocol) into **libraries**, and answers your apps as a Jellyfin server would. You keep the app you like; Lander does the finding.

It is built for speed from the start:

- **Sources are found before you press Play.** When you open a title, every addon is asked at once and the answers are ranked by your rules. Play starts the top source straight away.
- **Playback goes direct.** Play is a redirect to the source itself, so video never has to pass through Lander unless an addon requires it.
- **Browsing never waits on an addon.** Catalogues are read in the background, kept, and refreshed on a schedule.
- **The next episode is ready.** While an episode plays, Lander already finds the next one, from the same release.
- **It is tiny.** One native Swift binary in a slim Ubuntu image, using about 26 MB of memory.

## Features

- **Works with Jellyfin apps.** Answers the Jellyfin API (it reports itself as Jellyfin 10.11.0), including the `/emby` paths older clients use. Add it in your app as a Jellyfin server and sign in.
- **Addons as libraries.** Paste an addon's `manifest.json` link, then choose which of its catalogues become libraries. Rename, reorder and cap the size of each library. Catalogue, metadata, stream and subtitle addons are all used.
- **Sources found in parallel.** Every stream addon is asked at once, each with its own time limit. Lander answers as soon as the top source can no longer change, or when the wait limit (8 seconds by default) runs out; slower addons are merged in for next time. Found sources are kept for 30 minutes.
- **Source rules.** Rank by addon order, cached first, resolution, HDR, file size or seeders. Set the highest resolution to pick automatically, prefer HDR, never pick Dolby Vision, limit sources per addon, and keep to the release that played the last episode.
- **Direct play.** Play is a redirect to the source. Sources whose addon asks for special headers are passed through instead. Nothing is converted.
- **Full track menus.** The first bytes of a Matroska (MKV, WebM) source are read once and kept, so apps see every audio and subtitle track, with languages, HDR type and chapters. Subtitles from subtitle addons are added alongside.
- **Cached catalogues.** Libraries are kept in memory and in SQLite, and refreshed in the background (every 6 hours by default). Details, episode lists and artwork for each title are filled in ahead of time.
- **Every user their own.** Separate progress, Continue Watching, Next Up, favourites and played state per user. Admin and standard users.
- **Optional TMDB.** With a free TMDB key, Lander adds artwork, logos, cast, age ratings and episode stills, in the language you choose.
- **Search and lookup.** Search covers your libraries and any addon that can search. Apps that look titles up by IMDb id (or TMDB and TVDB ids, with a TMDB key) find any title your addons know, even outside your libraries.
- **Admin page.** A built-in web page at `/web` for addons, libraries, source rules, server settings and users.
- **Careful with the network.** Every address an addon hands out is checked before Lander fetches it, downloads are size-capped, and addon links (which can hold keys) are shown in the admin page with their keys hidden and are kept out of error logs. See [Security](#security).
- **Runs anywhere Docker does.** One multi-architecture image for `linux/amd64` and `linux/arm64`: Intel and AMD PCs, Apple-chip Macs, Raspberry Pi 4 and 5 (64-bit OS), and most NAS boxes.

## Screenshots

<p align="center">
  <img src="docs/install-guide/images/05-addon-libraries.png" alt="The Addons section of the admin page: an addon with two catalogues chosen as libraries" width="820">
</p>
<p align="center"><em>Add an addon, then pick which of its catalogues become libraries.</em></p>

<p align="center">
  <img src="docs/install-guide/images/06-libraries.png" alt="The Libraries section of the admin page: two libraries, each read and holding 200 titles" width="820">
</p>
<p align="center"><em>Each library is read in the background and kept, so browsing in your apps never waits.</em></p>

## Quick start

You need [Docker](https://docs.docker.com/get-started/get-docker/). The image is `ghcr.io/sicknett/lander:latest` and runs on amd64 and arm64.

### Docker

```sh
docker run -d --name lander --restart unless-stopped \
  -p 8096:8096 -p 7359:7359/udp -v lander-data:/data \
  ghcr.io/sicknett/lander:latest
```

Port 7359/udp answers Jellyfin's local network discovery, so apps can find Lander without an address. It is for your home network only: never forward 7359 (or 8096) on your router. Lander only answers home-network addresses, a few times per minute each, and turns discovery off when it listens on 127.0.0.1. Apps usually ask with a broadcast, which Docker's bridge network does not pass on: on Linux or a NAS, run with `--network host` (instead of the `-p` options) for discovery to reach Lander, and inside Docker set `LANDER_PUBLIC_URL` so Lander can tell apps an address they can reach.

### Docker Compose

Save this as `docker-compose.yml` (or paste it as a project or stack in your NAS's Docker app), then run `docker compose up -d`. The [`docker-compose.yml`](docker-compose.yml) in this repository is the same file with every setting explained.

```yaml
services:
  lander:
    image: ghcr.io/sicknett/lander:latest
    container_name: lander
    restart: unless-stopped
    ports:
      - "8096:8096"
      - "7359:7359/udp"
    volumes:
      - lander-data:/data
volumes:
  lander-data:
```

To keep the data in a folder you can see, replace `lander-data:/data` with a path such as `/volume1/docker/lander:/data`. Lander takes ownership of the folder when it starts. If your NAS expects apps to run as a particular user, set `PUID` and `PGID` (see [Configuration](#configuration)).

### First start

1. Check it is running: `docker logs lander` should show `Lander 0.1.0 answering on 0.0.0.0:8096`.
2. Open `http://localhost:8096` (or `http://<server address>:8096` from another computer) and create the admin account.
3. Under **Addons**, paste an addon link ending in `manifest.json` and click **Add**. A catalogue addon such as Cinemeta gives lists and details; you also need an addon that provides streams for anything to play.
4. Click the catalogues you want as libraries. They appear under **Libraries** and fill within a minute.
5. Optional: paste a TMDB key under **Server**, and add a user for each person under **Users**.

The [install guide](docs/Lander-Install-Guide.pdf) walks through every step with screenshots, for Mac, Windows, Linux and NAS.

## Connect an app

In your app, **add a Jellyfin server** with the address `http://<server address>:8096` and sign in with a Lander user. The admin page's **Connect an app** box shows the address to use; inside Docker, Lander cannot see your computer's home-network address, so set `LANDER_PUBLIC_URL` if you want the box to show it.

| App | Platforms |
|---|---|
| ROVE | Apple TV, iPhone, iPad (Settings, Media servers, Add Jellyfin server) |
| Infuse | Apple TV, iPhone, iPad, Mac |
| Swiftfin | Apple TV, iPhone, iPad |
| Other Jellyfin apps with their own interface | Apps that talk to the Jellyfin API directly should work |

Apps that load Jellyfin's own web interface from the server (the Jellyfin web client and the apps built on it) do not work: Lander serves its admin page at `/web`, not Jellyfin's web interface.

> [!TIP]
> Give the server a fixed address on your network (a DHCP reservation in your router), so your TV never loses it.

## Configuration

Most settings live in the admin page. The rest come from environment variables (how Docker passes settings) or the command line.

### Environment variables

| Variable | Default | What it does |
|---|---|---|
| `LANDER_PORT` | `8096` | Port Lander answers on. |
| `LANDER_HOST` | `0.0.0.0` | Address Lander listens on. |
| `LANDER_DATA` | `/data` in the image, `./data` otherwise | Folder for Lander's database (`lander.sqlite`). |
| `LANDER_SERVER_NAME` | `Lander` | Name apps show for this server. A name saved in the admin page is used first. |
| `LANDER_PUBLIC_URL` | none | Address apps should use, for example `http://192.168.1.20:8096` or `https://lander.example.com`. Shown in the admin page and given to apps. |
| `LANDER_DISCOVERY_PORT` | `7359` | UDP port for Jellyfin's local network discovery (apps find Lander by asking "Who is JellyfinServer?"). `off` turns it off. |
| `LANDER_TMDB_KEY` | none | A TMDB v3 key or v4 read token. A key saved in the admin page is used first. |
| `LANDER_REFRESH_HOURS` | `6` | How often every library is read again in the background (at least every 10 minutes). |
| `LANDER_LOG_LEVEL` | `info` | `debug`, `info`, `warning` or `error`. |
| `LANDER_ADMIN_USER`, `LANDER_ADMIN_PASSWORD` | none | Create this admin at the first start, when there are no users yet. |
| `LANDER_RESET_ADMIN_PASSWORD` | none | Set this password on an admin at start. Remove it after use (see [Forgotten password](#forgotten-password)). |
| `LANDER_RESET_ADMIN_USER` | first admin | Which user `LANDER_RESET_ADMIN_PASSWORD` applies to. |
| `PUID`, `PGID` | `10001` | Docker image only: the user and group Lander runs as. `PGID` defaults to `PUID`. |

### Command line

```text
lander [--port <n>] [--host <address>] [--data <folder>] [--discovery-port <n>] [--no-discovery]
lander reset-password <user> [new password]
lander users
lander --help
```

`--port`, `--host`, `--data` and `--discovery-port` take precedence over the environment variables above. In Docker, run the commands with `docker exec lander lander …`.

### In the admin page

| Section | Settings |
|---|---|
| Addons | Add, reorder, turn off or remove addons. Addon order is the order addons are asked in and the default source ranking. |
| Libraries | Name, order and size (**Keep**) of each library; **Read all libraries now**. |
| Sources | Source ranking rules, highest resolution to pick automatically, sources per addon, prefer HDR, never pick Dolby Vision, keep to the last episode's release. |
| Server | Name shown in apps, TMDB key, longest wait for sources (default 8 seconds), how long found sources are kept (default 30 minutes), metadata language. |
| Users | Add users, set passwords, make admins, remove users. |

## Updating

Your users, addons, libraries and settings live in the data volume, so updating keeps them.

```sh
# docker run
docker pull ghcr.io/sicknett/lander:latest
docker rm -f lander
# then run the same docker run command as before

# Docker Compose
docker compose pull && docker compose up -d
```

## Backups

Everything Lander keeps is in its data folder (`/data` in the container). To copy it out and put it back:

```sh
# back up
docker stop lander
docker cp lander:/data lander-backup
docker start lander

# restore, from the folder that holds lander-backup
docker stop lander
docker cp lander-backup/. lander:/data/
docker start lander
```

## Forgotten password

- **Signed in, or have another admin?** Open **Users** in the admin page and click **New password**.
- **Locked out?** Run this on the machine Lander runs on. It prints a new random password; add one after the user name to choose it yourself. `docker exec lander lander users` lists the user names.

  ```sh
  docker exec lander lander reset-password <user>
  ```

- **No terminal on your NAS?** Set `LANDER_RESET_ADMIN_PASSWORD` (and `LANDER_RESET_ADMIN_USER` if it is not the first admin), start Lander once, sign in, then remove the setting.

Every device signed in as that user signs in again with the new password. Users, addons, libraries and progress are kept.

## Install guide

The [**Lander Install Guide (PDF)**](docs/Lander-Install-Guide.pdf) is a step-by-step guide for people who have never used Docker: installing Docker on Mac, Windows, Linux or a NAS, starting Lander, setting it up, finding your computer's address, connecting ROVE, updating, backing up and troubleshooting. More in [docs/](docs/README.md).

## Roadmap

Lander is young. These are planned and **not built yet**:

- [ ] **Local files**: libraries from folders on the server.
- [ ] **WebDAV**: libraries from WebDAV shares.
- [ ] **IPTV**: live TV channels.
- [ ] **Versioned releases**: tagged releases and version-tagged images alongside `latest`.

Not planned: transcoding (Lander only ever plays sources as they are) and torrent playback.

## FAQ

<details>
<summary><strong>Is Lander a fork of Jellyfin?</strong></summary>

No. Lander is written from scratch in Swift and shares no code with Jellyfin. It implements the parts of the Jellyfin API that apps use to browse, play and report progress, so Jellyfin apps can connect to it. It is not affiliated with or endorsed by the Jellyfin project.
</details>

<details>
<summary><strong>Does Lander transcode?</strong></summary>

No. Lander never converts video or audio. Play redirects your app to the source (or passes the file through unchanged when the addon requires headers), so your app must be able to play the file as it is. Players such as Infuse and ROVE handle almost every format.
</details>

<details>
<summary><strong>Does Lander come with any content or addons?</strong></summary>

No. Lander comes with no addons and no content. You choose the addons you add, and you are responsible for using them lawfully.
</details>

<details>
<summary><strong>Can it play torrents?</strong></summary>

No. Lander has no torrent engine. Sources without a direct link (torrents, YouTube and website links) are left out.
</details>

<details>
<summary><strong>Why do I see "Jellyfin Server" or version 10.11.0 in my app?</strong></summary>

Apps check the server's product name and version before they connect, so Lander answers with the Jellyfin version whose API it follows. The admin page shows Lander's own version.
</details>

<details>
<summary><strong>Can I use it away from home?</strong></summary>

Lander is meant for your home network. Do not forward port 8096 on your router. If you need remote access, put it behind a VPN, or a reverse proxy with HTTPS, and set `LANDER_PUBLIC_URL`.
</details>

<details>
<summary><strong>How much does it need?</strong></summary>

Lander itself uses about 26 MB of memory and very little CPU, since it never converts video. Any 64-bit Intel, AMD or ARM machine that runs Docker will do; 32-bit ARM is not supported.
</details>

<details>
<summary><strong>Is there a health check?</strong></summary>

`GET /health` answers `OK` without signing in, for Docker health checks or uptime monitors.
</details>

<details>
<summary><strong>Where is my data?</strong></summary>

In one SQLite database, `lander.sqlite`, in the data folder (`/data` in the container). Addon links can contain keys, so keep backups private.
</details>

## Security

- Lander runs as an unprivileged user in its container; it starts as root only to take ownership of the data folder.
- Passwords are stored as salted PBKDF2-SHA256 hashes. Password reset from the command line works only on the machine itself, never over the network.
- Addresses from addons are checked before Lander fetches them: only `http` and `https`, only public addresses (an addon on your home network may reach only its own address and port), checked again on every redirect, with downloads size-capped.
- Subtitles and streams need a signed-in user, and Lander only streams a source it found for that title.
- Request logs leave out query strings, which can carry tokens.

To report a vulnerability, please do **not** open a public issue. See [SECURITY.md](SECURITY.md).

## Support and contributing

Bug reports and feature requests are welcome in [Issues](https://github.com/sicknett/lander/issues). Pull requests are not accepted for now. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first, and **never post addon links**: they can contain keys.

## Licence

Copyright © 2026 sicknett. All rights reserved.

Lander is **source available, not open source**. You may download and run the published Docker image and releases for personal, non-commercial use. You may not copy, modify, redistribute or sell the source code or images. See [LICENSE](LICENSE) for the full terms.

Lander is not affiliated with Jellyfin, Stremio, TMDB or any app named here. Names are used only to describe compatibility.
