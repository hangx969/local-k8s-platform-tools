"""Minimal GitHub REST helper shared by the scripts in this directory."""

import json
import os
import re
import subprocess
import urllib.error
import urllib.request

API = "https://api.github.com"


class GitHubError(RuntimeError):
    pass


def load_token(token_file=None):
    """Read a token from --token-file, then GITHUB_TOKEN. Returns None when neither is set."""
    if token_file:
        with open(token_file, encoding="utf-8") as fh:
            return fh.read().strip()
    return os.environ.get("GITHUB_TOKEN", "").strip() or None


def detect_repo():
    """Owner/name of the origin remote, falling back to GITHUB_REPOSITORY."""
    env_repo = os.environ.get("GITHUB_REPOSITORY")
    if env_repo:
        return env_repo
    try:
        url = subprocess.run(
            ["git", "remote", "get-url", "origin"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None
    match = re.search(r"github\.com[:/]([^/]+)/(.+?)(?:\.git)?$", url)
    return "%s/%s" % match.groups() if match else None


def request(method, path, token, payload=None):
    """Call the REST API and return (status, decoded body). Raises GitHubError on 4xx/5xx."""
    body = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(
        API + path,
        data=body,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "local-k8s-platform-tools-scripts",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", "replace")
        raise GitHubError("%s %s -> HTTP %s: %s" % (method, path, err.code, detail)) from None
