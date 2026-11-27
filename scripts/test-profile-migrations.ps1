$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$temporaryDirectory = Join-Path ([IO.Path]::GetTempPath()) "configarium-$([guid]::NewGuid())"
$passed = 0

function Pass([string]$Name) {
    $script:passed++
    Write-Host "ok - $Name"
}

function Render([string]$Template, [string]$Platform, [string]$Architecture = 'amd64') {
    $override = @{ chezmoi = @{ os = $Platform; arch = $Architecture } } | ConvertTo-Json -Compress
    $content = & chezmoi -S $root -D $destination -c $config --persistent-state $state execute-template `
        --override-data $override -f (Join-Path $root $Template)
    if ($LASTEXITCODE -ne 0) { throw "Could not render $Template for $Platform/$Architecture" }
    $content -join "`n"
}

function Assert-Parses([string]$Path) {
    $tokens = $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { throw "Invalid syntax in '${Path}': $errors" }
}

function Invoke-Migration {
    $PROFILE = [pscustomobject]@{ CurrentUserAllHosts = $profilePath }
    & $migrationScript
}

function Assert-Unchanged([byte[]]$Original) {
    if (-not [Linq.Enumerable]::SequenceEqual($Original, [IO.File]::ReadAllBytes($profilePath)) -or
        @(Get-ChildItem -LiteralPath $temporaryDirectory -Filter '*.configarium-backup-*').Count) {
        throw 'Migration changed the original or wrote a backup'
    }
}

function Assert-Rejected([string]$Fixture, [string]$Message) {
    [IO.File]::WriteAllText($profilePath, $Fixture)
    $original = [IO.File]::ReadAllBytes($profilePath)
    $caught = try { Invoke-Migration } catch { $_.Exception.Message }
    if ($caught -notlike "*$Message*") { throw "Expected '$Message', got: $caught" }
    Assert-Unchanged $original
}

try {
    $destination = Join-Path $temporaryDirectory 'dest'
    [void][IO.Directory]::CreateDirectory($destination)
    $config = Join-Path $temporaryDirectory 'chezmoi.toml'
    $state = Join-Path $temporaryDirectory 'state.db'
    [IO.File]::WriteAllText($config, '')
    $migrationScript = Join-Path $temporaryDirectory 'run_after_powershell-profile.ps1'
    foreach ($template in @{
        'run_after_powershell-profile.ps1.tmpl' = '.chezmoiscripts'
        'run_after_windows-terminal.ps1.tmpl' = '.chezmoiscripts'
        'profile.ps1.tmpl' = 'dot_config/powershell'
    }.GetEnumerator()) {
        $relative = Join-Path $template.Value $template.Key
        $rendered = Join-Path $temporaryDirectory ([IO.Path]::GetFileNameWithoutExtension($template.Key))
        [IO.File]::WriteAllText($rendered, (Render $relative 'windows'))
        Assert-Parses $rendered
        if ($template.Value -eq '.chezmoiscripts') {
            foreach ($target in 'darwin/arm64', 'darwin/amd64', 'linux/amd64') {
                $platform, $arch = $target.Split('/')
                if (Render $relative $platform $arch) { throw "$relative should be empty on $target" }
            }
        }
        Pass "render and parse $relative"
    }
    Assert-Parses (Join-Path $root 'dot_config' 'powershell' 'functions.ps1')

    $profilePath = Join-Path $temporaryDirectory 'user-profile.ps1'
    Invoke-Migration
    $original = [IO.File]::ReadAllBytes($profilePath)
    Invoke-Migration
    Assert-Unchanged $original
    Pass 'empty profile and repeated apply'

    [IO.File]::WriteAllText($profilePath, (@(
        '$env:TEST = "keep"', '. "$HOME\.config\powershell\profile.ps1"',
        '$managedProfile = "$HOME\.config\powershell\profile.ps1"',
        'if (Test-Path $managedProfile) {', '    . $managedProfile', '}', ''
    ) -join "`r`n"))
    Invoke-Migration
    $legacy = [IO.File]::ReadAllText($profilePath)
    if (-not $legacy.StartsWith('$env:TEST = "keep"' + "`r`n") -or
        $legacy.Contains('. "$HOME\.config\powershell\profile.ps1"') -or
        ($legacy.Split('$managedProfile =').Count -ne 2) -or
        ($legacy.Split('# BEGIN CONFIGARIUM').Count -ne 2)) {
        throw 'Legacy loaders were not upgraded correctly'
    }
    $original = [IO.File]::ReadAllBytes($profilePath)
    Invoke-Migration
    Assert-Unchanged $original
    Pass 'CRLF and both legacy loaders'

    $mise = '(& mise activate pwsh --shims) | Out-String | Invoke-Expression'
    $uv = '$env:Path = "$(uv python dir --bin);$env:Path"'
    [IO.File]::WriteAllText($profilePath, (@(
        'function UserInit {', "    $mise", "    $uv", '}',
        '$text = @''', $mise, "'@", '# BEGIN CONFIGARIUM', $mise, '# END CONFIGARIUM'
    ) -join "`n"))
    Invoke-Migration
    $nested = [IO.File]::ReadAllText($profilePath)
    if (-not $nested.Contains("    $uv") -or $nested.Split($mise).Count -ne 3) { throw 'Nested content changed' }
    Pass 'only top-level statements outside the managed block are candidates'

    foreach ($fixture in @(
        "# END CONFIGARIUM`n# BEGIN CONFIGARIUM", '# BEGIN CONFIGARIUM',
        "# BEGIN CONFIGARIUM`n# END CONFIGARIUM`n# BEGIN CONFIGARIUM`n# END CONFIGARIUM"
    )) {
        Assert-Rejected $fixture 'Invalid Configarium markers'
        Pass 'invalid markers leave bytes alone'
    }
    Assert-Rejected "param(`n# BEGIN CONFIGARIUM`n[string]`$UserVariable`n# END CONFIGARIUM`n)" 'at line 2'
    Pass 'markers inside a parameter block are rejected'
    foreach ($fixture in "$mise; Write-Host Keep", "Write-Host Keep; $mise", "$mise # Keep", "$uv # Keep") {
        Assert-Rejected $fixture 'at line 1 manually'
        Pass 'shared candidate line is rejected'
    }
    Assert-Rejected "if (`$true) {`n$mise" 'line 1'
    Pass 'original parse error is reported'

    $runner = Join-Path $temporaryDirectory 'runner.ps1'
    [IO.File]::WriteAllText($runner, @'
$PROFILE = [pscustomobject]@{ CurrentUserAllHosts = $env:CONFIGARIUM_TEST_PROFILE }
if ($env:CONFIGARIUM_TEST_REPLY) {
    function Read-Host {
        param($Prompt, $ErrorAction)
        if ($env:CONFIGARIUM_TEST_REPLY -eq 'EOF') { return }
        $env:CONFIGARIUM_TEST_REPLY
    }
}
& $env:CONFIGARIUM_TEST_MIGRATION
'@)
    $env:CONFIGARIUM_TEST_PROFILE = $profilePath
    $env:CONFIGARIUM_TEST_MIGRATION = $migrationScript
    $env:CONFIGARIUM_TEST_RUNNER = $runner
    $env:CONFIGARIUM_TEST_PWSH = (Get-Process -Id $PID).Path
    $env:CONFIGARIUM_TEST_REPLY = $null
    $source = @(
        '(& mise activate --shims pwsh) | Out-String | Invoke-Expression', $mise,
        'Invoke-Expression( & starship init powershell )', '', '# bootstrap', $uv,
        'mise activate bash | Out-String | Invoke-Expression'
    ) -join "`r`n"
    foreach ($fixture in $uv, $source) {
        [IO.File]::WriteAllText($profilePath, $fixture)
        $original = [IO.File]::ReadAllBytes($profilePath)
        $result = & $env:CONFIGARIUM_TEST_PWSH -NonInteractive -NoProfile -File $runner 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0 -or -not $result.Contains($uv)) { throw "Expected a conflict: $result" }
        Assert-Unchanged $original
        Pass 'redirected standalone or separated uv conflict'
    }

    if ($IsLinux -and (Get-Command script -CommandType Application -ErrorAction SilentlyContinue)) {
        $env:SHELL = '/bin/sh'
        foreach ($reply in 'n', 'EOF', 'YeS') {
            $env:CONFIGARIUM_TEST_REPLY = $reply
            $result = & sh -c 'script -qec ''"$CONFIGARIUM_TEST_PWSH" -NoLogo -NoProfile -File "$CONFIGARIUM_TEST_RUNNER"'' /dev/null </dev/null' | Out-String
            if ($reply -ne 'YeS') {
                if ($LASTEXITCODE -eq 0 -or $result -notlike '*was cancelled*') { throw $result }
                Assert-Unchanged $original
            } else {
                if ($LASTEXITCODE -ne 0) { throw $result }
                $backup = @(Get-ChildItem -LiteralPath $temporaryDirectory -Filter '*.configarium-backup-*')
                if ($backup.Count -ne 1 -or -not [Linq.Enumerable]::SequenceEqual($original, [IO.File]::ReadAllBytes($backup[0].FullName))) {
                    throw 'Backup differs from the original profile'
                }
                $first = [IO.File]::ReadAllText($profilePath)
                if ($first -match 'shims|starship init|uv python dir' -or $first -notmatch 'mise activate bash') { throw $first }
                Invoke-Migration
                if ([IO.File]::ReadAllText($profilePath) -cne $first) { throw 'Reapply changed the profile' }
            }
            Pass "TTY with simulated Read-Host response: $reply"
        }
    }

    Write-Host "$passed PowerShell migration checks passed."
} finally {
    Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
