# Contributing to Lander

Thank you for helping make Lander better.

## Issues are welcome

- **Bugs**: open a [bug report](https://github.com/sicknett/lander/issues/new?template=bug_report.yml).
- **Ideas**: open a [feature request](https://github.com/sicknett/lander/issues/new?template=feature_request.yml).
- **Questions**: check the [README](README.md), its FAQ and the [install guide](docs/Lander-Install-Guide.pdf) first, then open an issue.
- **Security problems**: never in a public issue. See [SECURITY.md](SECURITY.md).

Please search the [existing issues](https://github.com/sicknett/lander/issues?q=is%3Aissue) before opening a new one, and add to the one you find instead of opening a duplicate.

## Pull requests are not accepted for now

Lander is source available, not open source (see [LICENSE](LICENSE)), so pull requests cannot be merged at the moment. Please describe the change you have in mind in an issue instead.

## Reporting a bug well

A good report gets fixed faster. Please include:

1. **Lander version**: at the bottom of the **Server** section of the admin page, or the line starting `Lander … answering on` in `docker logs lander`.
2. **How you run it**: `docker run`, Docker Compose or a NAS app; the machine and its processor (Intel/AMD or ARM).
3. **The app**: its name, version and device, for example "Infuse 8 on Apple TV".
4. **What happened, and what you expected**, with steps to make it happen again.
5. **Logs** from around the time of the problem:

   ```sh
   docker logs --tail 200 lander
   ```

   For more detail, set `LANDER_LOG_LEVEL=debug`, recreate the container, make the problem happen again, and copy the logs.

## Never post addon links

**Addon links often contain keys or account tokens.** Anyone who sees one can use your account. Before posting anything, remove:

- Addon links (anything ending in `manifest.json`, and any stream or subtitle address an addon gave you).
- API keys and tokens, including your TMDB key.
- Passwords, and the `Authorization` or `X-Emby-Token` values of requests.
- Your public IP address or domain, if you would rather keep it private.

Name the addon instead (for example "Cinemeta"). If a maintainer needs more, they will ask for it privately.

## Be kind

Be respectful and patient with everyone here.
