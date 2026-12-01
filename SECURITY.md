# Security policy

## Supported versions

Lander is released as a rolling Docker image. Security fixes go into the newest image, `ghcr.io/sicknett/lander:latest`; older images are not patched. Please update before reporting, in case the problem is already fixed.

| Version | Supported |
|---|---|
| `latest` image (0.1.x) | Yes |
| Anything older | No |

## Reporting a vulnerability

**Please do not report security problems in public issues, discussions or pull requests.**

Report them privately through GitHub's private vulnerability reporting:

1. Open the [**Security** tab](https://github.com/sicknett/lander/security) of this repository.
2. Click **Report a vulnerability**.
3. Fill in the form. Only the maintainer can see it.

Or go straight to [the report form](https://github.com/sicknett/lander/security/advisories/new).

Please include:

- What the problem is and what an attacker could do with it.
- Steps to reproduce it, or a proof of concept.
- The Lander version (shown at the bottom of the **Server** section of the admin page, and in `docker logs lander`) and how you run it (Docker, Compose, NAS, reverse proxy).
- Logs if they help, with **addon links, tokens, passwords and personal addresses removed**. Addon links can contain keys.

## What to expect

- An acknowledgement, normally within a few days.
- An assessment, then a fix or a plan, as soon as possible. You will be kept informed through the report.
- Credit in the release notes and the advisory when the fix is published, unless you would rather stay anonymous.

Please give a reasonable amount of time for a fix before disclosing anything publicly.

## Scope

In scope: the Lander server, its admin page, its Jellyfin-compatible API, the Docker image and the files in this repository.

Out of scope:

- Addons and the sources they point to. Lander does not control what third-party addons serve; report problems with an addon to its author.
- Jellyfin apps (ROVE, Infuse, Swiftfin and others). Report those to their developers.
- Problems that need an attacker who can already run commands on the machine or in the container, or who already has an admin account.
- A Lander deliberately exposed to the internet without HTTPS. Lander is designed for home networks; see the README's FAQ.

## Hardening tips

- Keep Lander on your home network. Do not forward its port on your router; use a VPN, or a reverse proxy with HTTPS, for remote access.
- Use a strong admin password, and give other people standard (non-admin) users.
- Keep the data folder and its backups private: they hold password hashes and addon links.
- Update regularly: `docker pull ghcr.io/sicknett/lander:latest`, then recreate the container.
