# Setup

Requires chezmoi and, on Windows, PowerShell 7 (`pwsh` on `PATH`). On Windows, `chezmoi init` configures chezmoi to run `.ps1` scripts with PowerShell 7 instead of Windows PowerShell 5.1.

```sh
chezmoi init https://github.com/JZP1996/configarium.git
chezmoi diff
chezmoi apply
```

Run the first apply interactively. Configarium offers to back up the profile and remove recognized standalone mise activation (including `--shims`), Starship initialization, and uv Python PATH assignments for that shell. Handle ambiguous initialization and invalid markers manually; a declined or non-interactive migration leaves the profile untouched.

## Existing Windows installations

After pulling the update, run `chezmoi init` without a repository URL to regenerate the config. If you have a custom chezmoi config, merge these settings manually instead (shown in TOML):

```toml
[interpreters.ps1]
command = "pwsh"
args = ["-NoLogo", "-NoProfile", "-File"]
```

Check that `chezmoi dump-config` shows `pwsh` under `interpreters.ps1`, then review `chezmoi diff` before applying.

## Development

Contributors need gitleaks and should enable the pre-commit hook:

```sh
git config core.hooksPath .githooks
scripts/check-secrets.sh
```

After changing profile initialization or shell functions, run the relevant checks:

```sh
# macOS/Linux
scripts/test-profile-migrations.sh
scripts/test-shell-functions.sh

# Windows
pwsh -NoProfile -File scripts/test-profile-migrations.ps1
```
