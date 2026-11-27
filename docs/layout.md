# Layout

| Source | Target | Purpose |
| --- | --- | --- |
| `dot_config/` | `~/.config/` | Starship, Ghostty, and PowerShell configuration |
| `dot_zsh/` | `~/.zsh/` | Shared Zsh configuration and functions |
| `.chezmoidata/` | Not deployed | Shared template data |
| `.chezmoiscripts/` | Not deployed | Profile and Windows Terminal migration scripts |

## Shell Profiles

On macOS and Linux, Configarium maintains this final block in the user-owned `.zshrc`:

```zsh
# BEGIN CONFIGARIUM
[[ -f ~/.zsh/.zshrc.common ]] && source ~/.zsh/.zshrc.common
# END CONFIGARIUM
```

Windows uses an equivalent marked block in the PowerShell all-hosts profile. Recognized legacy loaders are upgraded. Confirmed conflicts are removed after creating a timestamped backup.

Interactive profiles keep an already active venv first, discover Homebrew on macOS and merge persisted PATH entries on Windows, then activate mise, prioritize the uv Python bin directory, and initialize Starship. Put private fragments in `~/.zsh/zshrc.local.d/*.zsh` or `~/.config/powershell/profile.local.d/*.ps1`; they load before mise.

- `git_sync [git pull arguments…]` pulls with `--prune`; without arguments it requires an upstream.
- `git_clean_branches [keep branches…]` previews and confirms local `git branch -D` deletions, including unmerged branches. Explicit keep names replace default protection for `main`, `master`, and the local branch named by `origin/HEAD`. Checked-out branches are always skipped. Use `-y` (Zsh) or `-Force` / `-y` (PowerShell) to skip confirmation.
- `mise_update` previews upgrades, then opens mise's interactive selection.

## Platforms

| Platform | Zsh | PowerShell | Ghostty | Windows Terminal |
| --- | --- | --- | --- | --- |
| macOS | Yes | No | Yes | No |
| Native Linux | Yes | No | No | No |
| WSL | Yes | No | No | No |
| Windows | No | Yes | No | Yes |

Windows Terminal receives the `Configarium One Half Light` scheme, theme, and profile defaults. Existing legacy names and references are migrated. Unknown JSON fields are preserved, but a rewrite can remove comments and formatting. Each rewrite saves the previous file as `settings.json.configarium-backup`; unchanged or missing settings files are left alone.

Credentials and tool-owned state are not managed.
