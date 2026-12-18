# Beautify iTerm

Set up iTerm2 on macOS with the Minimal theme, Snazzy colors, the Pure prompt,
syntax highlighting, and history suggestions.

## Install

Download [beautify-iterm.sh](./beautify-iterm.sh). Quit iTerm2 with **⌘Q**, open
**Terminal**, and run this command from the folder containing the script.

```bash
/bin/bash beautify-iterm.sh
```

Open iTerm2 when it finishes. The script uses Homebrew to install missing packages.
If Homebrew is absent, its [official installer](https://brew.sh/) may ask for
confirmation or an administrator password. Run the script as your regular user.

## What changes

- iTerm2 gets the Minimal theme and a tab outline strength of 0.1. The default
  profile uses Snazzy in both light and dark mode. Other profiles keep their colors.
- New interactive Zsh sessions use Oh My Zsh, zplug, Pure, zsh-async, history
  suggestions, and syntax highlighting. This applies to Terminal as well as iTerm2.
  The script leaves your login shell unchanged.
- Fresh installs use the tested Git revisions. Existing checkouts are reused.
  The script recognizes the original setup and manages a marked block in new
  `.zshrc` files. Keep personal edits outside that block.

## Check or reapply

Run the following command to check the installed files and settings offline.
It returns a nonzero exit status if anything needs attention.

```bash
/bin/bash beautify-iterm.sh --check
```

Rerun the original command to apply changes. Before changing settings, the script
saves the previous iTerm2 preferences and any existing `.zshrc` in a dated folder
under `~/.iterm2-backups/`. It prints that path and skips backups on unchanged runs.
It stops if it detects a conflicting prompt setup or external iTerm2 preferences.

The appearance follows [Steven Chim’s iTerm2 guide](https://medium.com/airfrance-klm/beautify-your-iterm2-and-prompt-40f148761a49).
