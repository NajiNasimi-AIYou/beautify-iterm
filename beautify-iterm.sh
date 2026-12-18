#!/bin/bash
# Run from macOS Terminal. Copying this file alone is enough.
set -euo pipefail

fail() { printf 'beautify-iterm: %s\n' "$*" >&2; exit 1; }
mode=install
if (( $# > 1 )); then fail 'Usage: beautify-iterm.sh [--check]'; fi
if (( $# )); then
  case "$1" in
    --check) mode=check ;;
    --help|-h)
      echo 'Usage: bash beautify-iterm.sh [--check]'
      echo 'Install iTerm2, Minimal, Snazzy, Oh My Zsh, zplug, Pure and two Zsh plugins.'
      echo 'Quit iTerm2 first. Homebrew will run its installer if missing.'
      echo '--check verifies the local installation without downloading or writing settings.'
      exit 0 ;;
    *) fail 'Usage: beautify-iterm.sh [--check]' ;;
  esac
fi
[[ "$(uname -s)" == Darwin ]] || fail 'This installer requires macOS.'
(( EUID != 0 )) || fail 'Run as your normal user, without sudo.'

find_brew() {
  local path
  for path in "$(type -P brew || true)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$path" && -f "$path" ]]; then printf '%s\n' "$path"; return 0; fi
  done
  return 1
}

if ! brew_bin="$(find_brew)"; then
  [[ "$mode" == install ]] || fail 'Homebrew is missing.'
  echo 'Starting the official Homebrew installer...'
  installer="$(/usr/bin/curl -fsSL --proto '=https' --retry 2 https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  /bin/bash -c "$installer"
  brew_bin="$(find_brew)" || fail 'Homebrew installation did not finish.'
fi
prefix="$("$brew_bin" --prefix)"
export PATH="$prefix/bin:$prefix/sbin:$PATH"
python=/usr/bin/python3
if ! "$python" -I -c 'import plistlib' 2>/dev/null; then
  python="$prefix/bin/python3"
  if [[ ! -x "$python" ]]; then
    [[ "$mode" == install ]] || fail 'Python 3 is missing.'
    "$brew_bin" install python
  fi
fi

# Use plistlib to edit the actual default profile, preserving all unrelated settings.
"$python" -I - "$mode" "$brew_bin" "$prefix" <<'PY'
import copy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

check = sys.argv[1] == "check"
brew, prefix = sys.argv[2], Path(sys.argv[3])
home = Path.home()
domain = "com.googlecode.iterm2"
rc = (Path(os.environ.get("ZDOTDIR") or home) / ".zshrc").resolve()
start, end = "# >>> beautify-iterm >>>", "# <<< beautify-iterm <<<"

# Pure's plugin entry point loads the same theme without zplug's path globbing,
# which fails when a home directory contains spaces. Keep the load order explicit.
shell = r'''# Oh My Zsh with Pure as the prompt.
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME=""
source "$ZSH/oh-my-zsh.sh"

# Keep plugin downloads and caches in the home directory across Homebrew upgrades.
export ZPLUG_HOME="$HOME/.zplug"
source "$HOMEBREW_PREFIX/opt/zplug/init.zsh"

zplug "mafredri/zsh-async", at:main
zplug "sindresorhus/pure", at:main, defer:1
zplug "zsh-users/zsh-autosuggestions", defer:2
zplug "zsh-users/zsh-syntax-highlighting", defer:3

if ! zplug check --verbose && [[ -t 0 && -t 1 ]]; then
  if read -q '?Install missing Zsh plugins? [y/N] '; then
    echo
    zplug install
  else
    echo
  fi
fi
zplug load
'''


def fail(message):
    raise SystemExit(f"beautify-iterm: {message}")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def shell_config(original):
    # Migrate the previous script's markers without adding another prompt block.
    original = re.sub(r"(?m)^# (>>>|<<<) setup-iterm \1$", r"# \1 beautify-iterm \1", original)
    # Prefix is discovered on each Mac, including when brew is absent from login PATH.
    init = f'if [[ "$HOMEBREW_PREFIX" != {shlex.quote(str(prefix))} ]]; then\n  eval "$({shlex.quote(brew)} shellenv)"\nfi\n\n'
    block = f"{start}\n{init}{shell}{end}\n"
    if start in original or end in original:
        lines = original.splitlines(keepends=True)
        markers = [i for i, line in enumerate(lines) if line.rstrip("\n") in (start, end)]
        if len(markers) != 2 or lines[markers[0]] != start + "\n" or lines[markers[1]].strip() != end:
            fail(f"Check the beautify-iterm markers in {rc} before rerunning.")
        return "".join(lines[:markers[0]]) + block + "".join(lines[markers[1]+1:])
    # Leave the equivalent, working setup from the original Mac alone.
    previous = shell.replace("at:main, defer:1", "at:main, use:pure.zsh, as:theme")
    for installed in (previous, shell):
        if installed in original:
            if f"{brew} shellenv" in original and " " not in str(home):
                return original
            return original.replace(installed, block, 1)
    if re.search(r"(?m)^[ \t]*(?:zplug\s|[^#\n]*\b(?:starship init|p10k\.zsh|powerlevel10k\.zsh-theme))", original):
        fail(f"Another prompt or zplug setup is active in {rc}. Resolve that block first.")
    # Replace a stock Oh My Zsh loader in place so it is sourced once, after plugins=().
    loaders = list(re.finditer(r'''(?m)^[ \t]*(?:source|\.)[ \t]+["']?\$ZSH/oh-my-zsh\.sh["']?[ \t]*$''', original))
    if len(loaders) == 1:
        match = loaders[0]
        return original[:match.start()] + block.rstrip("\n") + original[match.end():]
    if re.search(r"(?m)^[ \t]*[^#\n]*oh-my-zsh\.sh", original):
        fail(f"Custom Oh My Zsh loader found in {rc}. Check it before rerunning.")
    return original + ("\n\n" if original else "") + block


def find_app():
    apps = [home / "Applications/iTerm.app", Path("/Applications/iTerm.app")]
    apps.extend((prefix / "Caskroom/iterm2").glob("*/iTerm.app"))
    return next((a.resolve() for a in apps if (a / "Contents/MacOS/iTerm2").is_file()), None)


def ensure_repo(repo, target, required, branch, revision):
    # Keep existing checkouts. On a fresh install, fetch the tested commit with
    # its normal tracking branch so that OMZ and zplug can still update it.
    if (target / required).is_file():
        return
    if target.exists() or target.is_symlink():
        fail(f"Missing {required} in {target}. Leaving that directory untouched.")
    if check:
        fail(f"{repo} is missing.")
    print(f"Installing {repo}...", flush=True)
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        path = Path(tmp) / "checkout"
        run("git", "init", "-q", path)
        run("git", "remote", "add", "origin", f"https://github.com/{repo}.git", cwd=path)
        run("git", "fetch", "-q", "--depth=1", "origin", f"{revision}:refs/remotes/origin/{branch}", cwd=path)
        run("git", "checkout", "-q", "--track", f"origin/{branch}", cwd=path)
        if not (path / required).is_file():
            fail(f"Incomplete checkout of {repo}.")
        path.rename(target)


def read_prefs():
    data = run("/usr/bin/defaults", "export", domain, "-", stdout=subprocess.PIPE).stdout
    return plistlib.loads(data)


def write_prefs(changes):
    # macOS defaults import merges top-level keys. Do not touch unrelated keys.
    run("/usr/bin/defaults", "import", domain, "-", input=plistlib.dumps(changes, fmt=plistlib.FMT_BINARY))


def restore_prefs(before, changes, backup):
    # Import alone cannot remove keys that did not exist before setup.
    restored = {k: before[k] for k in changes if k in before}
    if restored:
        write_prefs(restored)
    current = read_prefs()
    for key in changes.keys() - before.keys():
        if current.get(key) == changes[key]:
            run("/usr/bin/defaults", "delete", domain, key)
    if read_prefs() != before:
        fail(f"Could not fully restore iTerm2 settings. The original is in {backup}.")


def snazzy(current):
    # Hash the decoded preset so an already installed copy works offline.
    digest = "28d5d8e74ccfb438ebcec8d729658f72445ae0803536d9f6c2e5775870f84f8f"
    def matches(colors):
        return hashlib.sha256(json.dumps(colors, sort_keys=True).encode()).hexdigest() == digest
    if matches(current):
        return current
    if check:
        fail("The Snazzy preset is missing or differs from this setup.")
    url = ("https://raw.githubusercontent.com/sindresorhus/iterm2-snazzy/"
           "27b3156992a87ccb36c44448592e85da70f61acc/Snazzy.itermcolors")
    raw = run("/usr/bin/curl", "-fsSL", "--proto", "=https", "--retry", "2",
              "--max-time", "60", url, stdout=subprocess.PIPE).stdout
    colors = plistlib.loads(raw)
    if not matches(colors):
        fail("Snazzy checksum mismatch. No settings were written.")
    return colors


def configure(prefs, app):
    if prefs.get("LoadPrefsFromCustomFolder"):
        fail("iTerm2 loads external preferences. Switch to local preferences first.")
    profiles = prefs.setdefault("New Bookmarks", [])
    if not isinstance(profiles, list):
        fail("External profile storage detected. Leaving it untouched.")
    if not profiles:
        profile = plistlib.loads((app / "Contents/Resources/DefaultBookmark.plist").read_bytes())
        profile.update({"Guid": str(uuid.uuid4()).upper(), "Description": "Default",
                        "Terminal Type": "xterm-256color", "Working Directory": str(home)})
        profiles.append(profile)
        prefs["Default Bookmark Guid"] = profile["Guid"]
    guid = prefs.get("Default Bookmark Guid")
    matches = [p for p in profiles if guid and p.get("Guid") == guid]
    if not guid and len(profiles) == 1 and profiles[0].get("Guid"):
        matches = profiles
        prefs["Default Bookmark Guid"] = profiles[0]["Guid"]
    if len(matches) != 1:
        fail("Select a default profile in iTerm2, quit it and rerun.")
    presets = prefs.setdefault("Custom Color Presets", {})
    presets["Snazzy"] = snazzy(presets.get("Snazzy"))
    matches[0].update(presets["Snazzy"])
    matches[0]["Use Separate Colors for Light and Dark Mode"] = False
    prefs["TabStyleWithAutomaticOption"] = 5  # Minimal
    prefs["MinimalTabStyleOutlineStrength"] = 0.1
    return matches[0]


def require_closed():
    status = subprocess.run(["/usr/bin/pgrep", "-a", "-u", str(os.getuid()), "-x", "iTerm2"],
                            stdout=subprocess.DEVNULL).returncode
    if status != 1:
        fail("Quit iTerm2 with Cmd-Q and rerun from macOS Terminal to update its preferences.")


def replace_rc(data):
    with tempfile.TemporaryDirectory(dir=rc.parent) as tmp:
        staged = Path(tmp) / ".zshrc"
        staged.write_bytes(data)
        if rc.exists():
            shutil.copymode(rc, staged)
        else:
            staged.chmod(0o600)
        staged.replace(rc)


def main():
    old = rc.read_bytes() if rc.exists() else b""
    new = shell_config(old.decode()).encode()
    run("/bin/zsh", "-fn", input=new)
    app = find_app()
    if not app:
        if check:
            fail("iTerm2 is missing.")
        run(brew, "install", "--cask", "iterm2")
        app = find_app()
        if not app:
            fail("Could not locate iTerm.app after installation.")
    before = read_prefs()
    after = copy.deepcopy(before)
    profile = configure(after, app)
    changes = {k: v for k, v in after.items() if before.get(k) != v}
    if changes and not check:
        require_closed()
    if not (prefix / "opt/zplug/init.zsh").is_file():
        if check:
            fail("zplug is missing.")
        run(brew, "install", "zplug")
        if not (prefix / "opt/zplug/init.zsh").is_file():
            fail("Could not locate zplug after installation.")

    ensure_repo("ohmyzsh/ohmyzsh", home / ".oh-my-zsh", "oh-my-zsh.sh", "master",
                "00c141115932577ef6b619e18e9238bf3ffdb283")
    for repo, required, branch, revision in [
        ("mafredri/zsh-async", "async.plugin.zsh", "main", "ee1d11b68c38dec24c22b1c51a45e8a815a79756"),
        ("sindresorhus/pure", "pure.plugin.zsh", "main", "d88d3653f578f8223b6ab28ce23b90440af87a88"),
        ("zsh-users/zsh-autosuggestions", "zsh-autosuggestions.plugin.zsh", "master", "85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5"),
        ("zsh-users/zsh-syntax-highlighting", "zsh-syntax-highlighting.plugin.zsh", "master", "0c549153c86faeac6078497c9c34a4abb11da001"),
    ]:
        ensure_repo(repo, home / ".zplug/repos" / repo, required, branch, revision)

    if old != new or changes:
        if check:
            fail("Settings differ. Run beautify-iterm.sh without --check to apply them.")
        if changes:
            require_closed()
        if read_prefs() != before or (rc.read_bytes() if rc.exists() else b"") != old:
            fail("Settings changed during setup. Rerun to merge the latest changes.")
        backups = home / ".iterm2-backups"
        backups.mkdir(mode=0o700, exist_ok=True)
        backup = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=backups))
        if rc.exists():
            shutil.copy2(rc, backup / ".zshrc")
        (backup / f"{domain}.plist").write_bytes(plistlib.dumps(before, fmt=plistlib.FMT_BINARY))
        print(f"Backup saved in {backup}", flush=True)
        try:
            if changes:
                write_prefs(changes)
                if read_prefs() != after:
                    fail("iTerm2 preference verification failed.")
            if old != new:
                replace_rc(new)
        except BaseException:
            if changes:
                restore_prefs(before, changes, backup)
            raise
    print(f"Verified iTerm2 ({profile['Name']}), Minimal, Snazzy, Pure, highlighting and suggestions.")
    if not check:
        print(f"Open {app} or start a new Zsh session to use the setup.")


try:
    main()
except (OSError, subprocess.CalledProcessError, ValueError, plistlib.InvalidFileException) as error:
    fail(str(error))
PY
