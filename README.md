<p align="center"><img src="branding/logos/roninos-textlogo-3d.png" alt="RoninOS" width="480"></p>

> **RoninOS is an experimental project. Nothing here is ready for daily use yet.**

RoninOS is a Linux distribution for people coming from Windows or macOS who want a system they can work on without surprises after an update, and still play recent games.

- **Base:** Debian 13 "trixie", with a newer kernel and Mesa from Debian backports.
- **Desktop:** Hyprland with [RoninDE](https://github.com/holypandadev/RoninDE), our fork of ii-p3drovfx.
- **Updates:** tested batches from the RoninOS package repository, built and checked automatically.
- **No terminal needed** for everyday tasks (work in progress).

## Repository layout

| Path | What it is |
|---|---|
| `packages/` | Debian packaging for everything RoninOS adds on top of Debian |
| `live/` | live-build configuration for the ISO |
| `tools/` | build, publish and check scripts |
| `tests/` | automated tests, including a VM boot test |

## Status

Under active development. There is no installable release yet.

## License

GPL-3.0, see [LICENSE](LICENSE). Packaged third-party software keeps its own license.
