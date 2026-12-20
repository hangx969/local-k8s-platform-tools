#!/usr/bin/env python3
"""Upload the repository secrets the pipelines read, from a local file that stays out of git.

The file holds one NAME=value per line. A NAME_FILE=path entry takes the value from that
file instead, which is how you pass a multi-line kubeconfig. HP_LOCAL_KUBECONFIG is the one
secret the workflows base64-decode, so a value read from a file is encoded here.

    HP_LOCAL_KUBECONFIG_FILE=C:/Users/me/.kube/config
    HARBOR_USERNAME=admin
    HARBOR_PASSWORD=...
    OAUTH2PROXY_CLIENT_ID=...
    OAUTH2PROXY_CLIENT_SECRET=...
    OAUTH2PROXY_COOKIE_SECRET=...
    GRAFANA_ADMIN_PASSWORD=...

Requires pynacl (pip install pynacl) because GitHub wants each value sealed with the
repository public key. Values are never printed.
"""

import argparse
import base64
import os
import subprocess
import sys

import _github

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_ENV_FILE = os.path.join(ROOT, "secrets.env")
KNOWN = [
    "HP_LOCAL_KUBECONFIG",
    "HARBOR_USERNAME",
    "HARBOR_PASSWORD",
    "OAUTH2PROXY_CLIENT_ID",
    "OAUTH2PROXY_CLIENT_SECRET",
    "OAUTH2PROXY_COOKIE_SECRET",
    "GRAFANA_ADMIN_PASSWORD",
]


def parse_env_file(path):
    """Return {name: value} for known secrets, plus the list of unknown names."""
    values, unknown = {}, []
    with open(path, encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                raise SystemExit("%s:%d is not NAME=value" % (path, lineno))
            name, value = line.split("=", 1)
            name, value = name.strip(), value.strip().strip('"').strip("'")
            from_file = name.endswith("_FILE")
            if from_file:
                name = name[: -len("_FILE")]
            if name not in KNOWN:
                unknown.append(name)
                continue
            if from_file:
                source = os.path.expanduser(value)
                if not os.path.isabs(source):
                    source = os.path.join(os.path.dirname(os.path.abspath(path)), source)
                with open(source, "rb") as src:
                    raw_bytes = src.read()
                values[name] = (base64.b64encode(raw_bytes).decode("ascii")
                                if name == "HP_LOCAL_KUBECONFIG" else raw_bytes.decode("utf-8").strip())
            else:
                values[name] = value
    return values, unknown


def refuse_if_tracked(path):
    try:
        proc = subprocess.run(["git", "ls-files", "--error-unmatch", path], capture_output=True, text=True)
    except OSError:
        return
    if proc.returncode == 0:
        raise SystemExit("%s is tracked by git. Move it outside the repository or add it to .gitignore first."
                         % path)


def seal(public_key_b64, value):
    from nacl import encoding, public
    box = public.SealedBox(public.PublicKey(public_key_b64.encode("utf-8"), encoding.Base64Encoder()))
    return base64.b64encode(box.encrypt(value.encode("utf-8"))).decode("ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--env-file", default=DEFAULT_ENV_FILE, help="default: secrets.env in the repo root")
    parser.add_argument("--repo", help="owner/name, defaults to the origin remote")
    parser.add_argument("--token-file", help="file holding a GitHub token, defaults to $GITHUB_TOKEN")
    parser.add_argument("--dry-run", action="store_true", help="report what would be uploaded and exit")
    args = parser.parse_args()

    if not os.path.exists(args.env_file):
        raise SystemExit("%s not found. Create it with one NAME=value per line, see the module docstring."
                         % args.env_file)
    refuse_if_tracked(args.env_file)

    values, unknown = parse_env_file(args.env_file)
    for name in unknown:
        print("[SKIP] %s is not a secret this repository uses" % name)
    missing = [name for name in KNOWN if name not in values]
    if not values:
        raise SystemExit("no known secret found in %s" % args.env_file)

    if args.dry_run:
        for name in KNOWN:
            if name in values:
                print("[SET ] %s (%d chars)" % (name, len(values[name])))
            else:
                print("[MISS] %s not in %s" % (name, os.path.basename(args.env_file)))
        return 0

    repo = args.repo or _github.detect_repo()
    token = _github.load_token(args.token_file)
    if not repo or not token:
        raise SystemExit("need a repository (--repo or an origin remote) and a token (--token-file or $GITHUB_TOKEN)")

    _, key = _github.request("GET", "/repos/%s/actions/secrets/public-key" % repo, token)
    failures = []
    for name in KNOWN:
        if name not in values:
            print("[MISS] %s not in %s, left as is" % (name, os.path.basename(args.env_file)))
            continue
        try:
            _github.request("PUT", "/repos/%s/actions/secrets/%s" % (repo, name), token, {
                "encrypted_value": seal(key["key"], values[name]),
                "key_id": key["key_id"],
            })
            print("[ OK ] %s" % name)
        except Exception as err:  # pynacl errors and API errors both matter here
            print("[FAIL] %s: %s" % (name, err))
            failures.append(name)

    print("\n%d uploaded, %d failure(s), %d not provided" % (len(values) - len(failures), len(failures), len(missing)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
