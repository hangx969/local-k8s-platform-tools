#!/usr/bin/env python3
"""Check everything the Flux GitOps pipeline assumes before you trigger it.

Read-only: it runs kubectl / helm calls and prints what is missing.
Exit code 1 when at least one check fails, 0 otherwise (warnings do not fail).
"""

import argparse
import json
import os
import shutil
import subprocess
import sys

CUBEFS_LABELS = ["master", "metanode", "datanode", "objectnode", "csi"]
HELM_STORAGE_NAMESPACE = "flux-apps"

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
        report("OK" if "sc-cfs" in names else "FAIL",
               "storage classes: %s (default: %s)" % (", ".join(names) or "none", ", ".join(default) or "none"))
        if "sc-cfs" in names and "sc-cfs" not in default:
            report("FAIL", "sc-cfs exists but is not the default class; the components request it explicitly "
                           "and the CubeFS chart marks it as default")

    if shutil.which("helm"):
        code, out = run(["helm", "status", "harbor", "--namespace", HELM_STORAGE_NAMESPACE])
        report("OK" if code == 0 else "FAIL",
               "harbor release %s" % ("present" if code == 0
                                      else "not found in namespace %s" % HELM_STORAGE_NAMESPACE))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--skip-cluster", action="store_true")
    args = parser.parse_args()

    check_tools()
    if not args.skip_cluster:
        check_cluster()

    failures = results.count("FAIL")
    print("\n%d failure(s), %d warning(s)" % (failures, results.count("WARN")))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
