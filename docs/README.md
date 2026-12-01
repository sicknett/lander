# Lander documentation

| Document | What it covers |
|---|---|
| [Install guide (PDF)](Lander-Install-Guide.pdf) | Step by step for people new to Docker: installing Docker on Mac, Windows, Linux or a NAS, starting Lander, the admin page, finding your computer's address, connecting ROVE and other Jellyfin apps, updating, backing up and troubleshooting. |
| [Install guide (HTML source)](install-guide/guide.html) | The same guide as the page the PDF is made from. Its screenshots are in [`install-guide/images/`](install-guide/images/). |
| [Main README](../README.md) | Features, quick start, configuration reference, updating, backups, roadmap and FAQ. |
| [Changelog](../CHANGELOG.md) | What changed in each version. |
| [Security policy](../SECURITY.md) | How to report a vulnerability privately. |
| [Contributing](../CONTRIBUTING.md) | How to report bugs and suggest features. |

## Quick reference

| Task | Command |
|---|---|
| Start Lander | `docker run -d --name lander --restart unless-stopped -p 8096:8096 -v lander-data:/data ghcr.io/sicknett/lander:latest` |
| See its messages | `docker logs lander` |
| Stop, start, restart | `docker stop lander`, `docker start lander`, `docker restart lander` |
| Update | `docker pull ghcr.io/sicknett/lander:latest`, `docker rm -f lander`, then the start command again |
| Back up | `docker stop lander`, `docker cp lander:/data lander-backup`, `docker start lander` |
| List users | `docker exec lander lander users` |
| Reset a password | `docker exec lander lander reset-password <user>` |
| Admin page | `http://<server address>:8096` |
