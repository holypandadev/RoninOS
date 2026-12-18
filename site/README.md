# RoninOS website

The public site for RoninOS: one static page, no framework and no dependencies. `build.py` (Python standard library only) fills the templates in `src/` with `config.json` and writes the finished site to `dist/` (git-ignored).

```bash
python3 site/build.py                       # writes site/dist
python3 -m http.server 4321 --directory site/dist   # then open http://localhost:4321
```

## What changes where

| To change | Edit |
|---|---|
| The domain | `config.json` → `domain` |
| The download (ISO ready) | `config.json` → `release` |
| Text and sections | `src/index.html` |
| Look | `src/styles.css` |
| Scroll effects, status line | `src/main.js` |
| Screenshots | `src/assets/img/lock.webp`, `desktop.webp`, `earlier-version.webp` (1280×800 or larger, 16:10) |

`build.py` refuses a config it can't use (a domain with `https://`, a release without its SHA-256, and so on), and the build in CI fails the same way.

## When the domain is ready

1. Put the bare host name in `config.json`: `"domain": "roninos.org"` (no `https://`, no slash).
   The build then adds the canonical address, the social preview image, `CNAME`, `robots.txt` and `sitemap.xml`. Without a domain the page is built as a preview: `noindex` and a `robots.txt` that keeps search engines out.
2. Pick one host (both are free):
   - **GitHub Pages.** In the repository settings, Pages → Source: GitHub Actions. Then Settings → Secrets and variables → Actions → Variables: `SITE_DEPLOY` = `pages`. Every change to `site/` on main then publishes through `.github/workflows/site.yml`. Add the domain under Pages → Custom domain and tick Enforce HTTPS.
   - **Cloudflare Pages.** `python3 site/build.py && npx wrangler pages deploy site/dist --project-name roninos`, then add the domain to the project in the Cloudflare dashboard.
3. At the domain's registrar, point the DNS to the host as its page explains (GitHub: `A`/`AAAA` records for the apex and a `CNAME` for `www`; Cloudflare: its nameservers).

## When the ISO is ready

Fill `release` in `config.json` and change `status` to `available`:

```json
"release": {
  "status": "available",
  "version": "1.0",
  "date": "2027-01-15",
  "size": "2.9 GB",
  "iso_url": "https://…/roninos-1.0-amd64.iso",
  "sha256": "64 lowercase hex digits, from the .sha256 file published with the ISO",
  "signature_url": "https://…/roninos-1.0-amd64.iso.sig"
}
```

`signature_url` is optional; the Signature button only shows when it is set. Until then the page shows "Coming soon" and sends people to the GitHub releases.

## Fonts and images

- Unbounded, Space Grotesk and DM Mono, subset to Latin and served from `src/assets/fonts` under the SIL Open Font License 1.1 (license texts beside them).
- The logo SVGs come from `branding/logos`; `partials/mark.svg` is the logo split in its two pieces for the opening animation.
- The wallpapers are RoninOS's own (Katana, Asanoha). The screenshots are captures of the ISO built on 2026-12-18.
