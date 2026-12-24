"""Fill missing cloud logos from the public toolkit catalog. Builds only use --check."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import subprocess
from urllib.request import urlopen


APPS = Path(__file__).resolve().parents[1] / "Mac/Resources/CloudApps"
ICONS = APPS / "Icons"
LOGOS = "https://cdn.jsdelivr.net/gh/gilbarbara/logos@master/logos/"
ZOHO = "https://www.zohowebstatic.com/sites/zweb/images/producticon/"
# Prefer product marks over parent brands, wordmarks and square backgrounds.
MARKS = {
    "basecamp": "basecamp-icon", "confluence": "confluence", "dropbox": "dropbox",
    "facebook": "facebook", "figma": "figma", "googlesuper": "google-icon",
    "jira": "jira", "linear": "linear-icon", "mailchimp": "mailchimp-icon",
    "metaads": "meta-icon", "pagerduty": "pagerduty-icon", "prisma": "prisma",
    "sentry": "sentry-icon", "square": "square", "supabase": "supabase-icon",
    "zendesk": "zendesk-icon", "zoom": "zoom-icon",
}
OVERRIDES = {
    **{slug: LOGOS + name + ".svg" for slug, name in MARKS.items()},
    "zoho_bugtracker": ZOHO + "bugtracker.svg",
    "zoho_meeting": ZOHO + "meeting.svg",
    "zoho_survey": ZOHO + "survey.svg",
}
PNG = b"\x89PNG\r\n\x1a\n"
LIMIT = 256_000


def valid(data):
    return data.startswith(PNG) and data[12:16] == b"IHDR" and data[-8:-4] == b"IEND"


def fetch(slug):
    url = OVERRIDES.get(slug, "https://logos.composio.dev/api/" + slug)
    with urlopen(url, timeout=15) as response:
        svg = response.read(LIMIT + 1)
    # Maps includes an empty script tag. Bookings wraps a PNG in an SVG.
    svg = svg.replace(b"<script/>", b"")
    if len(svg) > LIMIT or b"<svg" not in svg or re.search(
        rb"<script|<!ENTITY|<foreignObject|\bon\w+\s*=|href\s*=\s*['\"](?!#|data:image/png;base64,)", svg, re.I
    ):
        raise ValueError(f"Unexpected logo from {url}")
    # Read from stdin with no base URI. Only the raster output ships with the Mac app.
    png = subprocess.run(
        ["rsvg-convert", "--keep-aspect-ratio", "--width", "96", "--height", "96"],
        input=svg, stdout=subprocess.PIPE, check=True, timeout=10,
    ).stdout
    if not valid(png):
        raise ValueError(f"Invalid rendering for {slug}")
    (ICONS / f"{slug}.png").write_bytes(png)


def missing(slugs):
    invalid = []
    for slug in slugs:
        path = ICONS / f"{slug}.png"
        if not path.is_file() or not valid(path.read_bytes()):
            invalid.append(slug)
    return invalid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify bundled logos without network or librsvg")
    args = parser.parse_args()
    slugs = [app["slug"] for app in json.loads((APPS / "catalog.json").read_text())]
    for slug in slugs:
        if not re.fullmatch("[a-z0-9_]+", slug):
            raise ValueError(slug)

    invalid = missing(slugs)
    if invalid and not args.check:
        ICONS.mkdir(exist_ok=True)
        with ThreadPoolExecutor(4) as pool:
            jobs = {slug: pool.submit(fetch, slug) for slug in invalid}
            for slug, job in jobs.items():
                try:
                    job.result()
                except (OSError, ValueError, subprocess.SubprocessError) as error:
                    print(f"{slug}: {error}")
        invalid = missing(slugs)
    if invalid:
        raise SystemExit("Missing or invalid cloud logos: " + ", ".join(invalid))
    print(f"Verified {len(slugs)} cloud logos")


if __name__ == "__main__":
    main()
