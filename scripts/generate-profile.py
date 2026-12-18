#!/usr/bin/env python3
"""Generate a small SVG from public GitHub profile data."""
import html
import json
import os
from pathlib import Path
from urllib.request import Request, urlopen

USER = "EcourtSO"
ROOT = Path(__file__).resolve().parents[1]


def get_json(path):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "profile-highlights"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urlopen(Request("https://api.github.com" + path, headers=headers), timeout=30) as response:
        return json.load(response)


def main():
    profile = get_json(f"/users/{USER}")
    stars = 0
    page = 1
    while True:
        repos = get_json(f"/users/{USER}/repos?type=owner&per_page=100&page={page}")
        stars += sum(repo["stargazers_count"] for repo in repos)
        if len(repos) < 100:
            break
        page += 1
    cards = [
        ("Public repositories", str(profile["public_repos"]), "REPOS"),
        ("Stars earned", str(stars), "STARS"),
        ("Followers", str(profile["followers"]), "FOLLOWERS"),
        ("On GitHub since", profile["created_at"][:4], "SINCE"),
    ]
    parts = ['<svg xmlns="http://www.w3.org/2000/svg" width="760" height="156" viewBox="0 0 760 156" role="img" aria-label="GitHub public profile highlights">',
             '<rect width="760" height="156" rx="16" fill="#0d1117"/>']
    for i, (label, value, tag) in enumerate(cards):
        x = 12 + i * 186
        parts.append(f'<g transform="translate({x},12)">'
                     '<rect width="178" height="132" rx="12" fill="#161b22" stroke="#30363d"/>'
                     '<rect x="14" y="15" width="5" height="102" rx="2" fill="#3fb950"/>'
                     f'<text x="30" y="35" fill="#3fb950" font-family="Arial,sans-serif" font-size="11" font-weight="bold">{html.escape(tag)}</text>'
                     f'<text x="30" y="79" fill="#f0f6fc" font-family="Arial,sans-serif" font-size="32" font-weight="bold">{html.escape(value)}</text>'
                     f'<text x="30" y="105" fill="#8b949e" font-family="Arial,sans-serif" font-size="13">{html.escape(label)}</text></g>')
    parts.append("</svg>\n")
    output = ROOT / "assets" / "github-profile.svg"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(parts), encoding="utf-8")


if __name__ == "__main__":
    main()
