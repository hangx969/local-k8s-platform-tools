#!/usr/bin/env python3
"""Dispatch workflow-pull-push-to-harbor.yml once per chart in scripts/harbor-charts.json.

Chart versions come from .github/chart-versions.json, so this stays in step with what the
pipelines pull. By default charts go one at a time and the script waits for each run to
finish, which suits a single self-hosted runner. Use --no-wait to queue them all at once.
"""

import argparse
import json
import os
import sys
import time

import _github

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHART_MAP = os.path.join(ROOT, "scripts", "harbor-charts.json")
VERSIONS = os.path.join(ROOT, ".github", "chart-versions.json")
WORKFLOW = "workflow-pull-push-to-harbor.yml"
ACTIVE = ("queued", "in_progress", "waiting", "requested", "pending")


def load_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def build_plan(only):
    charts = load_json(CHART_MAP)
    versions = load_json(VERSIONS)
    plan = []
    for entry in charts:
        name = "%s/%s" % (entry["repoName"], entry["chartName"])
        if only and entry["chartName"] not in only and name not in only:
            continue
        if entry["versionKey"] not in versions:
            raise SystemExit("%s: version key %s is not in .github/chart-versions.json"
                             % (name, entry["versionKey"]))
        plan.append({
            "name": name,
            "inputs": {
                "helmRepoName": entry["repoName"],
                "helmRepoURL": entry["repoURL"],
                "helmChartName": entry["chartName"],
                "helmChartVersion": versions[entry["versionKey"]],
            },
        })
    if only and not plan:
        raise SystemExit("--only matched no chart; known charts: %s"
                         % ", ".join(sorted(e["chartName"] for e in charts)))
    return plan


def newest_run_id(repo, workflow_id, token):
    _, data = _github.request("GET", "/repos/%s/actions/workflows/%s/runs?per_page=100"
                              % (repo, workflow_id), token)
    runs = data.get("workflow_runs", [])
    return max((r["id"] for r in runs), default=0)


def wait_for_run(repo, workflow_id, token, previous_id, timeout, name):
    """Return (run_id, conclusion). conclusion is None when the run never appeared in time."""
    deadline = time.time() + timeout
    run_id = None
    while time.time() < deadline:
        _, data = _github.request("GET", "/repos/%s/actions/workflows/%s/runs?per_page=100"
                                  % (repo, workflow_id), token)
        fresh = [r for r in data.get("workflow_runs", []) if r["id"] > previous_id]
        if fresh:
            run_id = max(r["id"] for r in fresh)
            break
        time.sleep(5)
    if run_id is None:
        return None, None

    while time.time() < deadline:
        _, run = _github.request("GET", "/repos/%s/actions/runs/%d" % (repo, run_id), token)
        if run["status"] == "completed":
            return run_id, run.get("conclusion")
        if run["status"] not in ACTIVE:
            return run_id, "unexpected status %s" % run["status"]
        time.sleep(10)
    return run_id, None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--repo", help="owner/name, defaults to the origin remote")
    parser.add_argument("--token-file", help="file holding a GitHub token, defaults to $GITHUB_TOKEN")
    parser.add_argument("--ref", default="main", help="branch to run the workflow from (default: main)")
    parser.add_argument("--only", help="comma-separated chart names or repoName/chartName pairs")
    parser.add_argument("--harbor-url", help="passed through to the workflow; omit to keep its default")
    parser.add_argument("--harbor-project", help="passed through to the workflow; omit to keep its default")
    parser.add_argument("--no-wait", action="store_true", help="queue every chart without waiting")
    parser.add_argument("--timeout", type=int, default=1800, help="seconds to wait per chart (default: 1800)")
    parser.add_argument("--dry-run", action="store_true", help="print the dispatches and exit")
    args = parser.parse_args()

    plan = build_plan(set(filter(None, (args.only or "").split(","))))

    if args.dry_run:
        for item in plan:
            print("%-46s %s" % (item["name"], item["inputs"]["helmChartVersion"]))
        print("\n%d chart(s), dry run, nothing dispatched" % len(plan))
        return 0

    repo = args.repo or _github.detect_repo()
    token = _github.load_token(args.token_file)
    if not repo or not token:
        raise SystemExit("need a repository (--repo or an origin remote) and a token (--token-file or $GITHUB_TOKEN)")

    for item in plan:
        if args.harbor_url:
            item["inputs"]["harborURL"] = args.harbor_url
        if args.harbor_project:
            item["inputs"]["harborProjectName"] = args.harbor_project

    _, workflow = _github.request("GET", "/repos/%s/actions/workflows/%s" % (repo, WORKFLOW), token)
    workflow_id = workflow["id"]

    failures = []
    for item in plan:
        previous_id = newest_run_id(repo, workflow_id, token) if not args.no_wait else 0
        try:
            _github.request("POST", "/repos/%s/actions/workflows/%d/dispatches" % (repo, workflow_id), token,
                            {"ref": args.ref, "inputs": item["inputs"]})
        except _github.GitHubError as err:
            print("[FAIL] %-46s dispatch failed: %s" % (item["name"], err))
            failures.append(item["name"])
            continue

        if args.no_wait:
            print("[QUEUE] %-46s %s" % (item["name"], item["inputs"]["helmChartVersion"]))
            continue

        run_id, conclusion = wait_for_run(repo, workflow_id, token, previous_id, args.timeout, item["name"])
        if conclusion == "success":
            print("[ OK ] %-46s run %d" % (item["name"], run_id))
        elif conclusion is None:
            print("[FAIL] %-46s run %s did not finish within %ds; check that the windows-local runner is online"
                  % (item["name"], run_id or "(never appeared)", args.timeout))
            failures.append(item["name"])
        else:
            print("[FAIL] %-46s run %s: %s" % (item["name"], run_id, conclusion))
            failures.append(item["name"])

    print("\n%d chart(s) dispatched, %d failure(s)" % (len(plan), len(failures)))
    if failures:
        print("failed: " + ", ".join(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
