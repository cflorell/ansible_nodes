#!/usr/bin/env python3
"""Summarize `ansible-playbook --check` JSON output without printing values.

Reads the file produced by ANSIBLE_STDOUT_CALLBACK=json and exits 1 when any
task reports a change, a failure, or an unreachable host, so a scheduled CI job
can treat that as drift. Only play/task names and host names are printed;
module arguments, diffs, and messages are deliberately ignored because the
callback output can contain secrets.
"""
import argparse
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path


def iter_results(result):
    """Yield per-item results for loops, otherwise the result itself."""
    if (
        isinstance(result, dict)
        and isinstance(result.get("results"), list)
        and any(isinstance(item, dict) and "item" in item for item in result["results"])
    ):
        for item in result["results"]:
            if isinstance(item, dict):
                yield item
    elif isinstance(result, dict):
        yield result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("json_file", help="JSON output from ansible-playbook")
    parser.add_argument("--ansible-rc", type=int, default=0, help="exit code from ansible-playbook")
    parser.add_argument("--output", help="also write the summary to this file")
    args = parser.parse_args()

    path = Path(args.json_file)
    try:
        raw = path.read_text()
    except FileNotFoundError:
        print(
            f"ERROR: {path} was not created; ansible-playbook produced no JSON output.",
            file=sys.stderr,
        )
        return 1

    # Ansible normally writes warnings to stderr, but tolerate a leading
    # non-JSON line rather than failing the whole drift check.
    start = raw.find("{")
    if start > 0:
        raw = raw[start:]

    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        print(f"ERROR: {path} is not valid JSON: {exc}", file=sys.stderr)
        return 1

    changed = Counter()
    changed_hosts = defaultdict(set)
    failures = Counter()
    failure_hosts = defaultdict(set)

    for play in data.get("plays", []):
        for task in play.get("tasks", []):
            name = (task.get("task") or {}).get("name") or "?"
            for host, result in (task.get("hosts") or {}).items():
                for item in iter_results(result):
                    if item.get("failed") or item.get("unreachable"):
                        failures[name] += 1
                        failure_hosts[name].add(host)
                    if item.get("changed"):
                        changed[name] += 1
                        changed_hosts[name].add(host)

    lines = []
    lines.append("Ansible drift summary (--check)")
    lines.append("--------------------------------")
    if changed:
        total = sum(changed.values())
        hosts = len(set().union(*changed_hosts.values()))
        lines.append(
            f"Changed items: {total} across {len(changed)} task(s), {hosts} host(s)"
        )
        for name, count in changed.most_common():
            host_list = ", ".join(sorted(changed_hosts[name]))
            lines.append(f"  {name} [{count} item(s); {host_list}]")
    else:
        lines.append("Changed items: 0")

    lines.append("")
    if failures:
        total = sum(failures.values())
        lines.append(f"Failed/unreachable items: {total}")
        for name, count in failures.most_common():
            host_list = ", ".join(sorted(failure_hosts[name]))
            lines.append(f"  {name} [{count} item(s); {host_list}]")
    else:
        lines.append("Failed/unreachable items: 0")

    lines.append(f"Ansible exit code: {args.ansible_rc}")
    drift = bool(changed) or bool(failures) or args.ansible_rc != 0
    lines.append("RESULT: " + ("DRIFT DETECTED" if drift else "no drift detected"))

    text = "\n".join(lines)
    print(text)
    if args.output:
        Path(args.output).write_text(text + "\n")

    return 1 if drift else 0


if __name__ == "__main__":
    sys.exit(main())
