"""Build-time validation for the generated rift.toml.

Rift refuses to start on a config it can't parse or that fails its own
validation, and under launchd's KeepAlive that turns into a crash loop with the
desktop unmanaged.  So the flake checks the generated file before it ships:

1. strict TOML parse (tomllib, TOML 1.0);
2. the published JSON schema from rift-docs (strict for settings and
   virtual_workspaces; it leaves keys and binding_modes unchecked);
3. a re-implementation of the parts of Rift 0.9.4's Config::validate and
   parsing that the schema can't express: hotkey grammar and duplicates per
   mode, command names and argument shapes, binding-mode targets, workspace
   selectors, app-rule matchers (including Rift's duplicate-matcher error),
   and that every absolute store path the config executes exists.

Checks mirror rift src/common/config/{parse,types}.rs and src/sys/hotkey.rs at
v0.9.4.  A false failure here only blocks the build; a false pass would block
the desktop, so when in doubt this errs strict.

Usage: validate-rift-config.py --schema SCHEMA.json CONFIG.toml
"""

import argparse
import json
import os
import re
import sys
import tomllib

import jsonschema

MAX_WORKSPACES = 128

MODIFIERS = {"alt", "option", "ctrl", "control", "shift", "meta", "cmd", "command"}
MODIFIER_FAMILY = {
    "alt": "alt", "option": "alt",
    "ctrl": "ctrl", "control": "ctrl",
    "shift": "shift",
    "meta": "meta", "cmd": "meta", "command": "meta",
}

# Named keys from KeyCode::from_str (multi-character tokens, normalized).
NAMED_KEYS = {
    "left": "left", "arrowleft": "left",
    "right": "right", "arrowright": "right",
    "up": "up", "arrowup": "up",
    "down": "down", "arrowdown": "down",
    "tab": "tab", "space": "space",
    "enter": "enter", "return": "enter",
    "esc": "escape", "escape": "escape",
    "fn": "fn",
    "backspace": "backspace", "backwarddelete": "backspace",
    "capslock": "capslock",
    "pageup": "pageup", "pagedown": "pagedown", "home": "home", "end": "end",
    "insert": "insert", "delete": "delete", "del": "delete",
    "minus": "-", "hyphen": "-",
    "equal": "=", "equals": "=",
    "comma": ",",
    "period": ".", "dot": ".",
    "slash": "/", "forwardslash": "/",
    "semicolon": ";",
    "quote": "'", "apostrophe": "'",
    "backquote": "`", "grave": "`", "tilde": "`",
    "backslash": "\\",
    "bracketleft": "[", "leftbracket": "[", "leftsquarebracket": "[",
    "bracketright": "]", "rightbracket": "]", "rightsquarebracket": "]",
    "volumeup": "volumeup", "audiovolumeup": "volumeup",
    "volumedown": "volumedown", "audiovolumedown": "volumedown",
    "mute": "mute", "audiovolumemute": "mute",
}
for _n in range(1, 21):
    NAMED_KEYS[f"f{_n}"] = f"f{_n}"
for _n in range(10):
    NAMED_KEYS[f"numpad{_n}"] = f"numpad{_n}"
    NAMED_KEYS[f"kp{_n}"] = f"numpad{_n}"

SINGLE_CHAR_KEYS = set("abcdefghijklmnopqrstuvwxyz0123456789-=,./;'`\\[]")

DIRECTIONS = {"left", "right", "up", "down"}
RESIZE_ORIENTATIONS = {"horizontal", "vertical", "smart"}

# Unit commands (bare strings): WmCmd, LayoutCommand and ReactorCommand unit
# variants in snake_case, plus the legacy resize spellings Rift migrates.
UNIT_COMMANDS = {
    # WmCmd
    "toggle_space_activated", "reload_config", "next_workspace", "prev_workspace",
    "create_workspace", "switch_to_last_workspace", "show_mission_control_all",
    "show_mission_control_current", "dismiss_mission_control", "close_window",
    # LayoutCommand
    "next_window", "prev_window", "ascend", "descend", "toggle_stack",
    "toggle_orientation", "balance", "unjoin_windows", "toggle_focus_floating",
    "toggle_window_floating", "toggle_fullscreen", "toggle_fullscreen_within_gaps",
    "snap_strip", "center_selection", "promote_to_master", "swap_master_stack",
    "rotate_master_stack_next", "rotate_master_stack_prev",
    "resize_window_grow", "resize_window_shrink",
    # ConfiguredLayoutCommand / ReactorCommand
    "switch_preset_column_width", "open_settings", "save_and_exit",
}

PLACEHOLDER_RE = re.compile(r"@RIFT_[A-Z_]+@|NIXPATHTO[A-Z]+|\b[A-Z]{4,}BIN\b")
UUID_RE = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$")


class Report:
    def __init__(self):
        self.errors = []
        self.warnings = []

    def error(self, where, message):
        self.errors.append(f"{where}: {message}")

    def warn(self, where, message):
        self.warnings.append(f"{where}: {message}")


def normalize_token(token):
    return "".join(c.lower() for c in token if c.isascii() and c.isalnum())


def split_side(token):
    """Mirror of hotkey.rs split_side (same order of checks)."""
    for prefix, side in (("left", "left"), ("right", "right")):
        if token.startswith(prefix):
            return side, token[len(prefix):]
    for suffix, side in (("left", "left"), ("right", "right")):
        if token.endswith(suffix):
            return side, token[: -len(suffix)]
    if token.startswith("l"):
        return "left", token[1:]
    if token.startswith("r"):
        return "right", token[1:]
    return "", token


def modifier_from_token(part):
    """Mirror of hotkey.rs modifier_from_token: 'alt', 'AltLeft', 'rcmd', ..."""
    side, base = split_side(normalize_token(part))
    if base in MODIFIERS:
        return MODIFIER_FAMILY[base] + side
    return None


def parse_hotkey(spec, combinations):
    """Return a canonical (modifiers, key) tuple, or raise ValueError."""
    mods = set()
    key = None
    for raw in spec.split("+"):
        part = raw.strip()
        norm = normalize_token(part)
        modifier = modifier_from_token(part)
        if modifier is not None:
            mods.add(modifier)
            continue
        if part in combinations:
            mods.update(combinations[part])
            continue
        if len(part) == 1:
            if part.lower() not in SINGLE_CHAR_KEYS:
                raise ValueError(f"unrecognized key token {part!r}")
            k = part.lower()
        elif norm in NAMED_KEYS:
            k = NAMED_KEYS[norm]
        else:
            raise ValueError(f"unrecognized key token {part!r}")
        if key is not None:
            raise ValueError("multiple keys specified")
        key = k
    if key is None:
        raise ValueError("no key specified")
    return (frozenset(mods), key)


class Checker:
    def __init__(self, config, report):
        self.config = config
        self.report = report
        vw = config.get("virtual_workspaces", {})
        self.count = vw.get("default_workspace_count", 4)
        self.names = list(vw.get("workspace_names", []))
        self.modes = set(config.get("binding_modes", {}).keys())
        self.combinations = {}
        for name, spec in config.get("modifier_combinations", {}).items():
            mods = set()
            for part in str(spec).split("+"):
                modifier = modifier_from_token(part)
                if modifier is None:
                    report.error(f"modifier_combinations.{name}", f"{part!r} is not a modifier")
                else:
                    mods.add(modifier)
            self.combinations[name] = mods

    # -- workspaces --------------------------------------------------------

    def workspace_name(self, index):
        if index < len(self.names) and self.names[index]:
            return self.names[index]
        return f"Workspace {index + 1}"

    def check_workspace_selector(self, where, value):
        if isinstance(value, bool):
            self.report.error(where, "workspace selector must be an index or a name")
        elif isinstance(value, int):
            if not 0 <= value < self.count:
                self.report.error(where, f"workspace index {value} out of range (0..{self.count - 1})")
        elif isinstance(value, str):
            if value in ("next", "prev"):
                return
            known = {self.workspace_name(i) for i in range(min(self.count, MAX_WORKSPACES))}
            if value not in known:
                self.report.error(where, f"unknown workspace name {value!r}")
        else:
            self.report.error(where, "workspace selector must be an index or a name")

    def check_virtual_workspaces(self):
        vw = self.config.get("virtual_workspaces", {})
        where = "virtual_workspaces"
        if not 1 <= self.count <= MAX_WORKSPACES:
            self.report.error(where, f"default_workspace_count must be 1..{MAX_WORKSPACES}")
        if len(self.names) > self.count:
            self.report.error(where, "more workspace_names than default_workspace_count")
        default = vw.get("default_workspace", 0)
        if default >= self.count:
            self.report.error(where, f"default_workspace {default} >= default_workspace_count {self.count}")
        seen = {}
        for i in range(min(self.count, MAX_WORKSPACES)):
            name = self.workspace_name(i)
            if name in seen:
                self.report.error(where, f"duplicate workspace name {name!r} (workspaces {seen[name] + 1} and {i + 1})")
            seen.setdefault(name, i)

        for i, rule in enumerate(vw.get("workspace_rules", [])):
            rw = f"{where}.workspace_rules[{i}]"
            self.check_workspace_selector(rw, rule.get("workspace"))
            if "layout" not in rule and "display" not in rule:
                self.report.error(rw, "needs a layout or a display")
            display = rule.get("display")
            if display is not None:
                prefs = [display] if isinstance(display, str) else display
                if not prefs or any(not str(p).strip() for p in prefs):
                    self.report.error(rw, "display preferences must be nonempty UUIDs, names, or keywords")

        matchers = {}
        for i, rule in enumerate(vw.get("app_rules", [])):
            self.check_app_rule(f"{where}.app_rules[{i}]", i, rule, matchers)

    def check_app_rule(self, where, index, rule, matchers):
        def field(name, lower):
            value = rule.get(name)
            if not value:
                return None
            if lower == "ascii":
                return value.encode().lower().decode()
            return value.lower() if lower else value

        size = rule.get("size") or {}
        matcher = (
            field("app_id", "ascii"),
            field("app_name", True),
            field("title_regex", False),
            field("title_substring", True),
            field("ax_role", False),
            field("ax_subrole", False),
            rule.get("is_resizable"),
            rule.get("window_tags"),
            json.dumps(size, sort_keys=True) if size else None,
        )
        if matcher in matchers:
            self.report.error(where, f"matches the same windows as app rule {matchers[matcher]}, so it never applies")
        else:
            matchers[matcher] = index

        if all(m is None for m in matcher):
            self.report.error(where, "needs at least one matching condition")
        for name in ("app_id", "app_name", "title_regex", "title_substring", "ax_role", "ax_subrole"):
            if name in rule and rule[name] == "":
                self.report.error(where, f"empty {name}")
        app_id = rule.get("app_id")
        if app_id and "." not in app_id:
            self.report.error(where, f"suspicious app_id {app_id!r} (should be a bundle identifier)")
        title_re = rule.get("title_regex")
        if title_re:
            try:
                re.compile(title_re, re.IGNORECASE)
            except re.error as e:
                self.report.error(where, f"invalid title_regex {title_re!r}: {e}")
        if "workspace" in rule:
            self.check_workspace_selector(f"{where}.workspace", rule["workspace"])
        if "position" in rule and rule.get("manage") is not False and rule.get("floating") is not True:
            self.report.error(where, "position only applies when floating = true")
        if rule.get("manage") is False:
            extra = [k for k in ("workspace", "floating", "position", "size", "focus") if k in rule]
            if extra:
                self.report.warn(where, f"manage = false ignores {', '.join(extra)}")

    # -- settings ----------------------------------------------------------

    def check_exec_path(self, where, program):
        if not isinstance(program, str) or not program:
            self.report.error(where, "empty program")
            return
        if not program.startswith("/"):
            self.report.warn(where, f"{program!r} is resolved through PATH at runtime")
            return
        if program.startswith("/nix/store/"):
            if not (os.path.isfile(program) and os.access(program, os.X_OK)):
                self.report.error(where, f"{program} is not an executable file")

    def check_settings(self):
        settings = self.config.get("settings", {})
        for i, entry in enumerate(settings.get("run_on_start", [])):
            where = f"settings.run_on_start[{i}]"
            if not isinstance(entry, str) or not entry.strip():
                self.report.error(where, "must be a nonempty command string")
                continue
            if '"' in entry or "'" in entry:
                self.report.warn(where, "quotes group words; check the split is what you meant")
            self.check_exec_path(where, entry.split()[0])

        per_display = settings.get("layout", {}).get("gaps", {}).get("per_display", {})
        for uuid, override in per_display.items():
            where = f"settings.layout.gaps.per_display.{uuid}"
            if not UUID_RE.match(uuid):
                self.report.error(where, "key must be an uppercase display UUID (as printed by pwrift-displays)")
            outer = override.get("outer")
            if outer is not None:
                missing = {"top", "left", "bottom", "right"} - set(outer)
                if missing:
                    self.report.error(where, f"outer override omits {sorted(missing)}, which Rift sets to 0")
            inner = override.get("inner")
            if inner is not None:
                missing = {"horizontal", "vertical"} - set(inner)
                if missing:
                    self.report.error(where, f"inner override omits {sorted(missing)}, which Rift sets to 0")

    # -- keys and commands -------------------------------------------------

    def check_display_selector(self, where, value):
        if isinstance(value, bool):
            self.report.error(where, "display selector must be a direction, index, or UUID")
        elif isinstance(value, int):
            if value < 0:
                self.report.error(where, "display index must be >= 0")
        elif isinstance(value, str):
            if not value.strip():
                self.report.error(where, "empty display selector")
        else:
            self.report.error(where, "display selector must be a direction, index, or UUID")

    def check_table_args(self, where, value, required, optional):
        if not isinstance(value, dict):
            self.report.error(where, "expected a table")
            return False
        unknown = set(value) - set(required) - set(optional)
        if unknown:
            self.report.error(where, f"unknown fields {sorted(unknown)}")
        for name in required:
            if name not in value:
                self.report.error(where, f"missing {name}")
        return True

    def check_command(self, where, cmd):
        if isinstance(cmd, str):
            if cmd not in UNIT_COMMANDS:
                self.report.error(where, f"unknown command {cmd!r}")
            return
        if isinstance(cmd, list):
            if not cmd:
                self.report.error(where, "empty command sequence")
            for i, sub in enumerate(cmd):
                self.check_command(f"{where}[{i}]", sub)
            return
        if not isinstance(cmd, dict) or len(cmd) != 1:
            self.report.error(where, "a command is a name, a one-entry table, or an array of commands")
            return
        (name, arg), = cmd.items()
        w = f"{where}.{name}"
        if name == "exec":
            if isinstance(arg, str):
                if not arg.strip():
                    self.report.error(w, "empty command")
                else:
                    if '"' in arg or "'" in arg:
                        self.report.error(w, "string exec splits on single spaces with no quoting; use an array")
                    self.check_exec_path(w, arg.split(" ")[0])
            elif isinstance(arg, list) and arg and all(isinstance(a, str) for a in arg):
                self.check_exec_path(w, arg[0])
            else:
                self.report.error(w, "exec takes a string or a nonempty array of strings")
        elif name == "binding_mode":
            if not isinstance(arg, str) or (arg != "default" and arg not in self.modes):
                self.report.error(w, f"unknown binding mode {arg!r}")
        elif name == "switch_to_workspace":
            self.check_workspace_selector(w, arg)
        elif name == "move_window_to_workspace":
            if isinstance(arg, dict):
                if self.check_table_args(w, arg, ["workspace", "follow"], ["window_id"]):
                    self.check_workspace_selector(f"{w}.workspace", arg.get("workspace"))
                    if not isinstance(arg.get("follow"), bool):
                        self.report.error(w, "follow must be a boolean")
            else:
                self.check_workspace_selector(w, arg)
        elif name in ("move_focus", "move_node", "join_window", "consume_or_expel_window", "switch_space"):
            if arg not in DIRECTIONS:
                self.report.error(w, f"direction must be one of {sorted(DIRECTIONS)}")
        elif name in ("resize_window_grow", "resize_window_shrink"):
            if arg not in RESIZE_ORIENTATIONS:
                self.report.error(w, f"orientation must be one of {sorted(RESIZE_ORIENTATIONS)}")
        elif name in ("focus_display", "move_mouse_to_display"):
            self.check_display_selector(w, arg)
        elif name == "move_window_to_display":
            if self.check_table_args(w, arg, ["selector"], ["window_id"]):
                self.check_display_selector(f"{w}.selector", arg.get("selector"))
        elif name == "move_workspace_to_display":
            if self.check_table_args(w, arg, ["selector"], ["wrap_around"]):
                self.check_display_selector(f"{w}.selector", arg.get("selector"))
                if "wrap_around" in arg and not isinstance(arg["wrap_around"], bool):
                    self.report.error(w, "wrap_around must be a boolean")
        elif name in ("next_workspace", "prev_workspace"):
            if not isinstance(arg, bool):
                self.report.error(w, "skip_empty must be a boolean")
        else:
            self.report.error(w, f"unknown command {name!r}")

    def check_mode(self, mode, bindings):
        seen = {}
        for spec, cmd in bindings.items():
            where = f"{'keys' if mode == 'default' else 'binding_modes.' + mode}.{spec!r}"
            try:
                hotkey = parse_hotkey(spec, self.combinations)
            except ValueError as e:
                self.report.error(where, f"invalid hotkey: {e}")
                continue
            if hotkey in seen:
                self.report.error(where, f"duplicates hotkey {seen[hotkey]!r} in the same mode")
            seen.setdefault(hotkey, spec)
            self.check_command(where, cmd)
        return len(seen)

    def check_keys(self):
        counts = {"default": self.check_mode("default", self.config.get("keys", {}))}
        for mode, bindings in self.config.get("binding_modes", {}).items():
            if mode == "default":
                self.report.error("binding_modes.default", "'default' is defined by [keys]")
                continue
            counts[mode] = self.check_mode(mode, bindings)
        return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--schema", required=True)
    parser.add_argument("config")
    args = parser.parse_args()

    report = Report()
    with open(args.config, "rb") as f:
        raw = f.read()
    try:
        config = tomllib.loads(raw.decode("utf-8"))
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
        print(f"{args.config}: not valid TOML: {e}", file=sys.stderr)
        return 1

    for number, line in enumerate(raw.decode("utf-8").splitlines(), 1):
        for match in PLACEHOLDER_RE.finditer(line):
            report.error(f"line {number}", f"unsubstituted placeholder {match.group(0)}")

    with open(args.schema) as f:
        schema = json.load(f)
    validator_cls = jsonschema.validators.validator_for(schema)
    validator_cls.check_schema(schema)
    validator = validator_cls(schema)
    schema_errors = sorted(validator.iter_errors(config), key=lambda e: list(e.absolute_path))
    for e in schema_errors:
        path = ".".join(str(p) for p in e.absolute_path) or "<root>"
        report.error(f"schema {path}", e.message)
    for required in ("settings", "keys"):
        if required not in config:
            report.error("<root>", f"missing required [{required}] table")

    checker = Checker(config, report)
    checker.check_settings()
    checker.check_virtual_workspaces()
    counts = checker.check_keys()

    for w in report.warnings:
        print(f"warning: {w}", file=sys.stderr)
    if report.errors:
        for e in report.errors:
            print(f"error: {e}", file=sys.stderr)
        print(f"{args.config}: {len(report.errors)} error(s)", file=sys.stderr)
        return 1

    vw = config.get("virtual_workspaces", {})
    print(
        f"{args.config}: OK -- TOML parsed; schema {schema.get('$schema', '?')} passed; "
        f"{sum(counts.values())} hotkeys across modes {', '.join(f'{m}={n}' for m, n in counts.items())}; "
        f"{len(vw.get('app_rules', []))} app rules; {len(vw.get('workspace_rules', []))} workspace rules; "
        f"{len(config.get('settings', {}).get('layout', {}).get('gaps', {}).get('per_display', {}))} per-display gap overrides; "
        f"{len(report.warnings)} warning(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
