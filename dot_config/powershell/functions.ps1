function git_sync {
    $PSNativeCommandUseErrorActionPreference = $false
    if ($args.Count -eq 0) {
        $reason = if (-not (git rev-parse --git-dir 2>$null)) {
            'Not in a Git repository'
        } elseif (-not (git symbolic-ref -q HEAD)) {
            'HEAD is detached'
        } elseif (-not (git rev-parse --verify --quiet '@{upstream}' 2>$null)) {
            'Current branch has no upstream; specify a remote and ref explicitly'
        }
        if ($reason) {
            $global:LASTEXITCODE = 1
            Write-Error $reason
            return
        }
    }
    & git pull --prune @args
    $global:LASTEXITCODE = $LASTEXITCODE
}

function git_clean_branches {
    param([Alias('y')][switch]$Force)

    $PSNativeCommandUseErrorActionPreference = $false
    if ((git rev-parse --is-inside-work-tree 2>$null) -cne 'true') {
        $global:LASTEXITCODE = 1
        Write-Error 'Not in a Git working tree'
        return
    }

    $refs = @(git for-each-ref --sort=refname '--format=%(refname:lstrip=2)%09%(HEAD)%09%(if)%(worktreepath)%(then)1%(else)0%(end)' refs/heads/)
    if ($LASTEXITCODE -ne 0) {
        $global:LASTEXITCODE = $LASTEXITCODE
        return
    }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $eligible = @(foreach ($ref in $refs) {
        $name, $head, $occupied = $ref -split "`t"
        [void]$names.Add($name)
        if ($head -ne '*' -and $occupied -eq '0') { $name }
    })

    $keep = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($args.Count -gt 0) {
        foreach ($name in $args) {
            if ($name -isnot [string] -or $name -like '-*' -or -not $names.Contains($name)) {
                $global:LASTEXITCODE = 1
                Write-Error "Invalid keep branch: '$name'"
                return
            }
            [void]$keep.Add($name)
        }
    } else {
        [void]$keep.Add('main')
        [void]$keep.Add('master')
        $prefix = 'refs/remotes/origin/'
        $origin = git symbolic-ref -q refs/remotes/origin/HEAD
        if ($LASTEXITCODE -eq 0 -and $origin.StartsWith($prefix, [StringComparison]::Ordinal)) {
            git show-ref --verify --quiet $origin
            if ($LASTEXITCODE -eq 0) { [void]$keep.Add($origin.Substring($prefix.Length)) }
        }
    }
    $candidates = @($eligible | Where-Object { -not $keep.Contains($_) })
    if ($candidates.Count -eq 0) {
        $global:LASTEXITCODE = 0
        return
    }

    Write-Host 'Local branches to delete (including unmerged branches):'
    $candidates | ForEach-Object { Write-Host $_ }
    if (-not $Force) {
        $global:LASTEXITCODE = 1
        if ([Console]::IsInputRedirected) { return }
        try {
            $answer = Read-Host 'Delete these branches? [y/N]' -ErrorAction Stop
        } catch {
            return
        }
        if (-not ([string]$answer -match '\A(y|yes)\z')) { return }
    }

    foreach ($name in $candidates) {
        & git branch -D -- $name
        if ($LASTEXITCODE -ne 0) {
            $global:LASTEXITCODE = $LASTEXITCODE
            Write-Error "Could not delete local branch '$name'" -ErrorAction Continue
            return
        }
    }
    $global:LASTEXITCODE = 0
}

function mise_update {
    $mise = Get-Command mise -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
    if (-not $mise) {
        $global:LASTEXITCODE = 127
        Write-Error 'mise is not available'
        return
    }
    $PSNativeCommandUseErrorActionPreference = $false
    & $mise upgrade --dry-run
    if ($LASTEXITCODE -eq 0) { & $mise upgrade --interactive }
    $global:LASTEXITCODE = $LASTEXITCODE
}
