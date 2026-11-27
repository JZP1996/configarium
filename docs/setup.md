# Setup

Requires chezmoi and, on Windows, PowerShell 7.

```sh
chezmoi init https://github.com/JZP1996/configarium.git
chezmoi diff
chezmoi apply
```

Run the first apply interactively. Configarium offers to back up the profile and remove recognized standalone mise activation (including `--shims`), Starship initialization, and uv Python PATH assignments for that shell. Handle ambiguous initialization and invalid markers manually; a declined or non-interactive migration leaves the profile untouched.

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
