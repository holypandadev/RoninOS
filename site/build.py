#!/usr/bin/env python3
"""Build the RoninOS website from site/src and site/config.json into site/dist.

Standard library only. Templates use:
  {{name}}                 a value, HTML-escaped
  {{#flag}} ... {{/flag}}  kept when flag is true
  {{^flag}} ... {{/flag}}  kept when flag is false
  <!-- include: path -->   the file at src/path, inserted as is
"""
import argparse
import datetime
import html
import json
import re
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TEMPLATED = {".html", ".webmanifest", ".xml", ".txt"}


class ConfigError(Exception):
    pass


def check_config(cfg):
    domain = cfg.get("domain", "")
    if domain and not re.fullmatch(r"[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+", domain):
        raise ConfigError(f'domain must be a bare host name like "roninos.org", not {domain!r}')
    if not cfg.get("repo", "").startswith("https://"):
        raise ConfigError("repo must be an https:// address")
    rel = cfg.get("release", {})
    status = rel.get("status")
    if status not in ("soon", "available"):
        raise ConfigError('release.status must be "soon" or "available"')
    if status == "available":
        for key in ("version", "date", "size", "iso_url", "sha256"):
            if not rel.get(key):
                raise ConfigError(f"release.{key} is needed when release.status is available")
        for key in ("iso_url", "signature_url"):
            if rel.get(key) and not rel[key].startswith("https://"):
                raise ConfigError(f"release.{key} must be an https:// address")
        if not re.fullmatch(r"[0-9a-f]{64}", rel["sha256"]):
            raise ConfigError("release.sha256 must be 64 lowercase hex digits")
        try:
            datetime.date.fromisoformat(rel["date"])
        except ValueError:
            raise ConfigError("release.date must look like 2027-01-31") from None


def context(cfg, today):
    rel = cfg["release"]
    domain = cfg.get("domain", "")
    available = rel["status"] == "available"
    values = {
        "repo": cfg["repo"],
        "site_url": f"https://{domain}" if domain else "",
        "domain": domain,
        "release_version": rel.get("version", ""),
        "release_date": rel.get("date", ""),
        "release_size": rel.get("size", ""),
        "iso_url": rel.get("iso_url", ""),
        "sha256": rel.get("sha256", ""),
        "signature_url": rel.get("signature_url", ""),
        "iso_status": f"v{rel['version']}" if available else "SOON",
        "build_date": today.isoformat(),
        "build_stamp": today.strftime("%Y.%m.%d"),
        "year": str(today.year),
    }
    flags = {
        "available": available,
        "has_domain": bool(domain),
        "has_signature": available and bool(rel.get("signature_url")),
    }
    return values, flags


SECTION = re.compile(r"\{\{([#^])(\w+)\}\}(.*?)\{\{/\2\}\}", re.S)
VALUE = re.compile(r"\{\{(\w+)\}\}")
INCLUDE = re.compile(r"<!-- include: ([\w./-]+) -->")


def render(text, values, flags, src):
    text = INCLUDE.sub(lambda m: (src / m.group(1)).read_text(), text)
    while True:
        new = SECTION.sub(lambda m: m.group(3) if flags[m.group(2)] == (m.group(1) == "#") else "", text)
        if new == text:
            break
        text = new
    def value(m):
        if m.group(1) not in values:
            raise ConfigError(f"unknown template value {{{{{m.group(1)}}}}}")
        return html.escape(values[m.group(1)], quote=True)
    text = VALUE.sub(value, text)
    if "{{" in text:
        raise ConfigError("a template tag was left unfilled: " + text[text.index("{{"):][:40])
    return text


def build(src, out, cfg, today):
    check_config(cfg)
    values, flags = context(cfg, today)
    if out.exists():
        shutil.rmtree(out)
    for path in sorted(src.rglob("*")):
        rel = path.relative_to(src)
        if path.is_dir() or rel.parts[0] == "partials":
            continue
        dest = out / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        if path.suffix in TEMPLATED:
            dest.write_text(render(path.read_text(), values, flags, src))
        else:
            shutil.copy2(path, dest)
    domain = cfg.get("domain", "")
    if domain:
        (out / "CNAME").write_text(domain + "\n")
        (out / "robots.txt").write_text(f"User-agent: *\nAllow: /\nSitemap: https://{domain}/sitemap.xml\n")
        (out / "sitemap.xml").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
            f"  <url><loc>https://{domain}/</loc><lastmod>{today.isoformat()}</lastmod></url>\n"
            "</urlset>\n")
    else:
        # no domain yet: a preview copy, kept out of search engines
        (out / "robots.txt").write_text("User-agent: *\nDisallow: /\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--config", type=Path, default=HERE / "config.json")
    ap.add_argument("--src", type=Path, default=HERE / "src")
    ap.add_argument("--out", type=Path, default=HERE / "dist")
    ap.add_argument("--date", help="build date, YYYY-MM-DD (default: today, UTC)")
    args = ap.parse_args()
    today = (datetime.date.fromisoformat(args.date) if args.date
             else datetime.datetime.now(datetime.timezone.utc).date())
    try:
        build(args.src, args.out, json.loads(args.config.read_text()), today)
    except ConfigError as e:
        sys.exit(f"build.py: {e}")
    print(f"Built {args.out}")


if __name__ == "__main__":
    main()
