# Checks which streamers in "Twitch streamers.txt" are live and opens their streams
# in the default browser.

Write-Host "Welcome to THE FINALS stream dodger"
Write-Host "==================================="
Write-Host ""
Write-Host "Checking the following streamers:"
Write-Host ""

$listFile = Join-Path $PSScriptRoot 'Twitch streamers.txt'
if (-not (Test-Path $listFile)) {
    Write-Host "Could not find $listFile" -ForegroundColor Red
    exit 1
}

# Pull usernames out of each line (accepts full URLs or bare names; skips blanks and # comments)
$users = Get-Content $listFile |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith('#') } |
    ForEach-Object { ($_ -replace '^(https?://)?(www\.)?twitch\.tv/', '').Trim('/').ToLower() } |
    Where-Object { $_ -match '^[a-z0-9_]+$' } |
    Select-Object -Unique

if (-not $users) {
    Write-Host 'No streamers found in the list.' -ForegroundColor Yellow
    exit 0
}

# Sends one GraphQL query to Twitch (public web client ID, no login needed).
# Uses curl.exe (built into Windows 10/11) instead of Invoke-RestMethod: Windows PowerShell's
# first request to gql.twitch.tv in each run stalls ~5 seconds and comes back with empty
# data, which made the first batch of streamers show up as "not found".
function Invoke-TwitchGql([string]$body) {
    # Hand curl the body via a temp file written as UTF-8 without a BOM (Twitch rejects a BOM)
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($tmp, $body, (New-Object System.Text.UTF8Encoding $false))
        $out = curl.exe -s -S --max-time 15 -X POST 'https://gql.twitch.tv/gql' `
            -H 'Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko' -H 'Content-Type: application/json' `
            --data-binary "@$tmp" 2>&1
    } finally {
        Remove-Item $tmp -ErrorAction SilentlyContinue
    }
    if ($LASTEXITCODE -ne 0) { throw "curl failed: $out" }
    ($out -join "`n") | ConvertFrom-Json
}

# Twitch rejects requests that ask about too many users at once, so check them in
# groups of $batchSize
$batchSize = 10
$results = @{}
$failed = @{}
for ($start = 0; $start -lt $users.Count; $start += $batchSize) {
    $end = [Math]::Min($start + $batchSize, $users.Count) - 1
    $fields = for ($i = $start; $i -le $end; $i++) {
        "u${i}: user(login: `"$($users[$i])`") { login stream { title game { name } viewersCount } }"
    }
    $body = @{ query = "query { $($fields -join ' ') }" } | ConvertTo-Json -Compress

    # A missing key means Twitch skipped the query (a nonexistent user comes back as null, not
    # missing), so retry the batch once before giving up on it
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        try {
            $resp = Invoke-TwitchGql $body
        } catch {
            Write-Host "Failed to contact Twitch: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
        if ($resp.errors) {
            Write-Host "Twitch returned an error: $($resp.errors[0].message)" -ForegroundColor Red
            exit 1
        }
        $keys = @($resp.data.PSObject.Properties.Name)
        $missing = @($start..$end | Where-Object { $keys -notcontains "u$_" })
        if ($missing.Count -eq 0) { break }
    }
    for ($i = $start; $i -le $end; $i++) {
        if ($keys -contains "u$i") { $results[$i] = $resp.data."u$i" } else { $failed[$i] = $true }
    }
}

$live = 0
for ($i = 0; $i -lt $users.Count; $i++) {
    $u = $results[$i]
    if ($failed[$i]) {
        Write-Host ("{0,-14} check failed (Twitch gave no answer)" -f $users[$i]) -ForegroundColor Yellow
    } elseif (-not $u) {
        Write-Host ("{0,-14} not found" -f $users[$i]) -ForegroundColor DarkGray
    } elseif ($u.stream) {
        $live++
        $game = if ($u.stream.game) { $u.stream.game.name } else { '?' }
        Write-Host ("{0,-14} LIVE  [{1}] {2} viewers - {3}" -f $users[$i], $game, $u.stream.viewersCount, $u.stream.title) -ForegroundColor Green
        Start-Process "https://www.twitch.tv/$($users[$i])"
    } else {
        Write-Host ("{0,-14} offline" -f $users[$i]) -ForegroundColor DarkGray
    }
}

Write-Host ""
Write-Host "$live of $($users.Count) streamers live."
Write-Host "Opening the $live active streams.."
Write-Host ""
