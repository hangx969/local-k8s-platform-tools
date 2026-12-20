#!/usr/bin/env python3
"""Check everything the pipelines assume before you trigger them.

Read-only: it runs kubectl / helm / GitHub API calls and prints what is missing.
Exit code 1 when at least one check fails, 0 otherwise (warnings do not fail).
"""

import argparse
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import urllib.error
import urllib.request

import _github

EXPECTED_SECRETS = [
    "HP_LOCAL_KUBECONFIG",
    "HARBOR_USERNAME",
    "HARBOR_PASSWORD",
    "OAUTH2PROXY_CLIENT_ID",
    "OAUTH2PROXY_CLIENT_SECRET",
    "OAUTH2PROXY_COOKIE_SECRET",
    "GRAFANA_ADMIN_PASSWORD",
]
CUBEFS_LABELS = ["master", "metanode", "datanode", "objectnode", "csi"]
PULL_PUSH_WORKFLOW = "workflow-pull-push-to-harbor.yml"

results = []


def report(level, message):
    results.append(level)
    print("[%s] %s" % (level.ljust(4), message))


def run(cmd):
    """Run a command and return (returncode, stdout+stderr)."""
    proc = subprocess.run(cmd, capture_output=True, text=True)
    return proc.returncode, (proc.stdout + proc.stderr).strip()


def env_with_krew():
    env = dict(os.environ)
    krew_root = env.get("KREW_ROOT")
    if krew_root:
        env["PATH"] = env.get("PATH", "") + os.pathsep + os.path.join(krew_root, "bin")
    return env


def check_tools():
    print("\n== Local tools ==")
    for binary, args in [
        ("kubectl", ["version", "--client=true", "--output=json"]),
        ("helm", ["version", "--short"]),
        ("tar", ["--version"]),
        ("pwsh", ["-NoProfile", "-Command", "$PSVersionTable.PSVersion.ToString()"]),
    ]:
        if not shutil.which(binary):
            report("FAIL", "%s not found on PATH" % binary)
            continue
        code, out = run([binary] + args)
        if binary == "kubectl" and code == 0:
            first = json.loads(out).get("clientVersion", {}).get("gitVersion", "")
        else:
            first = out.splitlines()[0] if out else ""
        report("OK" if code == 0 else "FAIL", "%s: %s" % (binary, first or "no output"))

    if shutil.which("helm"):
        code, out = run(["helm", "plugin", "list"])
        has_diff = "diff" in out
        report("OK" if has_diff else "FAIL",
               "helm-diff plugin %s" % ("installed" if has_diff else "missing (helm plugin install https://github.com/databus23/helm-diff)"))

    if shutil.which("kubectl"):
        proc = subprocess.run(["kubectl", "kyverno", "version"], capture_output=True, text=True, env=env_with_krew())
        out = (proc.stdout + proc.stderr).strip()
        report("OK" if proc.returncode == 0 else "FAIL",
               "kubectl-kyverno: %s" % (out.splitlines()[0] if out else "not installed (krew install kyverno)"))


def check_cluster():
    print("\n== Cluster ==")
    if not shutil.which("kubectl"):
        report("SKIP", "kubectl missing, cluster checks skipped")
        return

    code, out = run(["kubectl", "version", "--output=json"])
    if code != 0:
        report("FAIL", "cluster unreachable: %s" % out.splitlines()[0])
        return
    server = json.loads(out).get("serverVersion", {}).get("gitVersion", "unknown")
    report("OK", "server %s" % server)

    code, out = run(["kubectl", "get", "nodes", "--output=json"])
    if code != 0:
        report("FAIL", "cannot list nodes: %s" % out.splitlines()[0])
        return
    nodes = json.loads(out)["items"]
    report("OK", "%d node(s): %s" % (len(nodes), ", ".join(n["metadata"]["name"] for n in nodes)))

    missing = []
    for node in nodes:
        labels = node["metadata"].get("labels", {})
        for comp in CUBEFS_LABELS:
            key = "component.cubefs.io/%s" % comp
            if labels.get(key) != "enabled":
                missing.append((node["metadata"]["name"], key))
    if missing:
        for name, key in missing:
            report("FAIL", "node %s lacks label %s=enabled (kubectl label node %s %s=enabled)"
                   % (name, key, name, key))
    else:
        report("OK", "all %d node(s) carry the five component.cubefs.io labels" % len(nodes))

    code, out = run(["kubectl", "get", "storageclass", "--output=json"])
    if code == 0:
        classes = json.loads(out)["items"]
        names = [c["metadata"]["name"] for c in classes]
        default = [c["metadata"]["name"] for c in classes
                   if c["metadata"].get("annotations", {}).get("storageclass.kubernetes.io/is-default-class") == "true"]
        report("OK" if "sc-nfs" in names else "FAIL",
               "storage classes: %s (default: %s)" % (", ".join(names) or "none", ", ".join(default) or "none"))
        if default and "sc-nfs" not in default:
            report("WARN", "default class is %s, not sc-nfs; the pipelines expect sc-nfs for Harbor / Grafana / Loki / Tempo / Kafka"
                   % ", ".join(default))

    if shutil.which("helm"):
        code, out = run(["helm", "status", "harbor", "--namespace", "harbor"])
        report("OK" if code == 0 else "FAIL",
               "harbor release %s" % ("present" if code == 0 else "not installed in namespace harbor"))


def check_harbor_endpoint(harbor_url):
    print("\n== Harbor endpoint ==")
    try:
        with socket.create_connection((harbor_url, 443), timeout=5):
            pass
    except OSError as err:
        report("WARN", "%s:443 unreachable from this machine (%s); the runner may still reach it" % (harbor_url, err))
        return
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    try:
        with urllib.request.urlopen("https://%s/v2/" % harbor_url, timeout=10, context=context) as resp:
            report("OK", "%s:443 answers /v2/ with HTTP %s" % (harbor_url, resp.status))
    except urllib.error.HTTPError as err:
        if err.code == 401:
            report("OK", "%s:443 answers /v2/ with HTTP 401 (registry reachable, login required)" % harbor_url)
        else:
            report("WARN", "%s:443 answers /v2/ with HTTP %s, which is not a registry response" % (harbor_url, err.code))
    except (OSError, ssl.SSLError) as err:
        report("WARN", "%s:443 accepted the connection but the TLS request failed: %s" % (harbor_url, err))


def check_github(repo, token):
    print("\n== GitHub ==")
    if not token:
        report("SKIP", "no token (set GITHUB_TOKEN or pass --token-file), GitHub checks skipped")
        return
    if not repo:
        report("SKIP", "cannot determine the repository (no origin remote, no --repo), GitHub checks skipped")
        return

    try:
        _, data = _github.request("GET", "/repos/%s/actions/secrets" % repo, token)
        present = {s["name"] for s in data.get("secrets", [])}
        missing = [name for name in EXPECTED_SECRETS if name not in present]
        report("OK" if not missing else "FAIL",
               "secrets: %d of %d set%s" % (len(EXPECTED_SECRETS) - len(missing), len(EXPECTED_SECRETS),
                                            "" if not missing else ", missing " + ", ".join(missing)))

        _, data = _github.request("GET", "/repos/%s/actions/runners" % repo, token)
        runners = data.get("runners", [])
        labelled = [r for r in runners if "windows-local" in [l["name"] for l in r.get("labels", [])]]
        if not labelled:
            report("FAIL", "no self-hosted runner with label windows-local (%d runner(s) registered)" % len(runners))
        else:
            offline = [r["name"] for r in labelled if r.get("status") != "online"]
            report("OK" if not offline else "WARN",
                   "windows-local runner(s): %s" % (", ".join(r["name"] for r in labelled)
                                                    if not offline else "offline: " + ", ".join(offline)))

        _github.request("GET", "/repos/%s/actions/workflows/%s" % (repo, PULL_PUSH_WORKFLOW), token)
        report("OK", "%s found" % PULL_PUSH_WORKFLOW)
    except _github.GitHubError as err:
        report("FAIL", str(err))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--repo", help="owner/name, defaults to the origin remote")
    parser.add_argument("--token-file", help="file holding a GitHub token, defaults to $GITHUB_TOKEN")
    parser.add_argument("--harbor-url", default="harbor.hanxux.local")
    parser.add_argument("--skip-cluster", action="store_true")
    parser.add_argument("--skip-github", action="store_true")
    args = parser.parse_args()

    check_tools()
    if not args.skip_cluster:
        check_cluster()
        check_harbor_endpoint(args.harbor_url)
    if not args.skip_github:
        check_github(args.repo or _github.detect_repo(), _github.load_token(args.token_file))

    failures = results.count("FAIL")
    print("\n%d failure(s), %d warning(s)" % (failures, results.count("WARN")))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
