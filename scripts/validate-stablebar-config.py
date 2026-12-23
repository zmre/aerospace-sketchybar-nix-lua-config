"""Build-time validation for the generated StableBar config.json.

StableBar rejects a whole configuration on any unknown property ("Unknown
properties are errors") and keeps showing the last one that worked, which on a
fresh start means no bar at all.  So the flake checks the generated file before
it ships:

1. strict JSON parse (duplicate keys are an error, as they would silently win
   one way or the other);
2. the JSON schema published at the pinned StableBar tag (draft-07);
3. what the schema can't express: unique widget IDs, store paths the widgets
   execute exist and are executable, revealOnHover display UUIDs, and that
   `$schema` names the pinned version (StableBar leaves a file alone at
   startup once its `$schema` is pinned to a version; unpinned files get
   rewritten by its startup migrations, which a read-only store file can't
   take);
4. policy for this repo, so a later edit can't quietly turn StableBar into
   something that changes the Mac outside the bar: no window clearance (Rift
   owns the gaps), no hiding the native menu bar, no Store packages (they
   would be downloaded at runtime), and no `agents` widget
   (its Connect button edits ~/.claude/settings.json and other agents'
   configs).

Usage: validate-stablebar-config.py --schema SCHEMA.json --schema-url URL CONFIG.json
"""

import argparse
import json
import os
import re
import shlex
import sys

import jsonschema

UUID = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$")
STORE_PATH = re.compile(r"/nix/store/[0-9a-z]{32}-[^\s'\"]+")
# Widget properties that hold shell commands StableBar runs.
COMMAND_KEYS = ("command", "onClick")


def reject_duplicates(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate key {key!r}")
        seen[key] = value
    return seen


class Report:
    def __init__(self):
        self.errors = []

    def error(self, where, message):
        self.errors.append(f"{where}: {message}")


def commands_of(widget):
    """Every shell command string in a widget, with where it came from."""
    for key in COMMAND_KEYS:
        value = widget.get(key)
        if isinstance(value, str):
            yield key, value
    for name, value in (widget.get("actions") or {}).items():
        if isinstance(value, str):
            yield f"actions.{name}", value


def check_store_paths(report, where, command):
    for path in STORE_PATH.findall(command):
        if not os.path.exists(path):
            report.error(where, f"runs {path}, which doesn't exist")
        elif not os.access(path, os.X_OK):
            report.error(where, f"runs {path}, which isn't executable")
    # Catches an unbalanced quote that would make the shell fail at runtime.
    try:
        shlex.split(command)
    except ValueError as error:
        report.error(where, f"isn't a well-formed shell command ({error})")


def check(config, schema_url):
    report = Report()

    if config.get("$schema") != schema_url:
        report.error("$schema", f"is {config.get('$schema')!r}, expected the pinned {schema_url!r}")

    bar = config.get("bar", {})
    if bar.get("keepWindowsClear") is not False:
        report.error("bar.keepWindowsClear", "must be false: Rift's gaps keep windows clear of the bar")
    if bar.get("keepNotificationsClear", False):
        report.error("bar.keepNotificationsClear", "must stay off")
    if bar.get("hideMenuBar", False):
        report.error("bar.hideMenuBar", "must stay off: the auto-hidden macOS menu bar is how app menus are reached")
    hover = bar.get("revealOnHover")
    if isinstance(hover, dict):
        for index, uuid in enumerate(hover.get("displays", [])):
            if not isinstance(uuid, str) or not UUID.match(uuid):
                report.error(f"bar.revealOnHover.displays[{index}]", f"{uuid!r} isn't an uppercase display UUID")

    for key in ("packages", "packageSources"):
        if key in config:
            report.error(key, "isn't allowed here: Store packages would be downloaded at runtime")

    ids = set()
    for index, widget in enumerate(config.get("widgets", [])):
        where = f"widgets[{index}]"
        wid = widget.get("id")
        if not isinstance(wid, str) or not wid:
            report.error(where, "needs an id")
        elif wid in ids:
            report.error(where, f"duplicate widget id {wid!r}")
        else:
            ids.add(wid)
            where = f"widgets.{wid}"
        if widget.get("type") == "agents":
            report.error(where, "the agents widget's Connect edits ~/.claude/settings.json; the Rex script widget (pwrift-bar-agents) needs no hooks")
        for key, command in commands_of(widget):
            check_store_paths(report, f"{where}.{key}", command)

    return report.errors


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--schema", required=True)
    parser.add_argument("--schema-url", required=True)
    parser.add_argument("config")
    args = parser.parse_args()

    with open(args.schema, encoding="utf-8") as f:
        schema = json.load(f)
    try:
        with open(args.config, encoding="utf-8") as f:
            config = json.load(f, object_pairs_hook=reject_duplicates)
    except ValueError as error:
        print(f"{args.config}: not valid JSON: {error}", file=sys.stderr)
        return 1

    validator = jsonschema.Draft7Validator(schema)
    errors = [
        f"{'.'.join(str(p) for p in error.absolute_path) or '<root>'}: {error.message}"
        for error in sorted(validator.iter_errors(config), key=lambda e: list(map(str, e.absolute_path)))
    ]
    errors += check(config, args.schema_url)

    if errors:
        print(f"{args.config}: StableBar would reject or misuse this configuration:", file=sys.stderr)
        for error in errors:
            print(f"  {error}", file=sys.stderr)
        return 1
    print(f"{args.config}: valid StableBar configuration")
    return 0


if __name__ == "__main__":
    sys.exit(main())
