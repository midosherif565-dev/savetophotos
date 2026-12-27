$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$packageVersion = 'v100'
$repoName = 'savetophotos'
$branch   = 'main'
$queueMinutes = 5
$buildMinutes = 45
$stateFile = Join-Path $env:TEMP 'savetophotos-last-run.txt'

function Stop-Here([string]$message) {
    Write-Host ""
    Write-Host "مش مكمل: $message" -ForegroundColor Red
    Write-Host ""
    Read-Host "دوس Enter عشان تقفل"
    throw $message
}

function Write-Step([string]$message) {
    Write-Host "==> $message" -ForegroundColor Cyan
}

# Native commands write to stderr; under 'Stop', Windows PowerShell 5.1 turns
# that into a terminating NativeCommandError before we can print anything useful.
function Invoke-Gh {
    param([string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & gh @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ Code = $code; Text = ($output | Out-String).Trim() }
}

function Invoke-Git {
    param([string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & git @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ Code = $code; Text = ($output | Out-String).Trim() }
}

function Get-OutputFolder {
    $candidates = @()
    $candidates += [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($env:OneDrive)) { $candidates += (Join-Path $env:OneDrive 'Desktop') }
    if (-not [string]::IsNullOrWhiteSpace($env:OneDriveConsumer)) { $candidates += (Join-Path $env:OneDriveConsumer 'Desktop') }
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    $downloads = Join-Path $env:USERPROFILE 'Downloads'
    if (Test-Path -LiteralPath $downloads) { return $downloads }
    return $env:TEMP
}

function Find-Sideloadly {
    $paths = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Sideloadly\Sideloadly.exe'),
        (Join-Path $env:LOCALAPPDATA 'Sideloadly\Sideloadly.exe'),
        'C:\Program Files\Sideloadly\Sideloadly.exe',
        'C:\Program Files (x86)\Sideloadly\Sideloadly.exe'
    )
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) { return $path }
    }
    return $null
}

Write-Host "SaveToPhotos $packageVersion - بناء وتسطيب" -ForegroundColor Green

$root = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($root)) { $root = (Get-Location).Path }
if (-not (Test-Path -LiteralPath (Join-Path $root 'install.ps1'))) {
    Stop-Here "مش لاقي ملفات الحزمة جنب السكربت. فك الحزمة وشغّل install.ps1 من جواها."
}

foreach ($tool in @('git', 'gh')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Stop-Here "$tool مش متسطّب. سطّبه (winget install GitHub.cli) وبعدين شغّل السطر تاني."
    }
}

$ghVersion = Invoke-Gh @('--version')
if ($ghVersion.Code -ne 0) { Stop-Here "gh مش شغال: $($ghVersion.Text)" }
Write-Host "gh: $($ghVersion.Text.Split([Environment]::NewLine)[0])"

Set-Location -LiteralPath $root

$auth = Invoke-Gh @('auth', 'status')
if ($auth.Code -ne 0) {
    Stop-Here "GitHub CLI مش مسجل دخول. شغّل: gh auth login ثم GitHub.com ثم Login with a web browser، وبعدها شغّل السطر تاني."
}
Invoke-Gh @('auth', 'setup-git') | Out-Null

$ownerResult = Invoke-Gh @('api', 'user', '--jq', '.login')
$owner = $ownerResult.Text.Trim()
if ($owner -notmatch '^[A-Za-z0-9-]+$') { Stop-Here "حساب GitHub مش واضح ($owner)." }
Write-Step "الحساب: $owner"

$sideloadly = Find-Sideloadly
if ($sideloadly) {
    Write-Host "Sideloadly: $sideloadly" -ForegroundColor Green
} else {
    Write-Host "Sideloadly مش موجود في مكان معروف. هتسطّبه بنفسك وتفتح الـipa منه. (كمان محتاج Apple Mobile Device driver من iTunes، مش نسخة Microsoft Store.)" -ForegroundColor Yellow
}

if (Test-Path -LiteralPath (Join-Path $root '.git')) {
    Write-Step "بشيل .git القديم عشان الحزمة دي تتبني لوحدها"
    Remove-Item -LiteralPath (Join-Path $root '.git') -Recurse -Force
}
Invoke-Git @('init', '-q') | Out-Null
Invoke-Git @('checkout', '-q', '-b', $branch) | Out-Null
$current = Invoke-Git @('branch', '--show-current')
if ($current.Text.Trim() -ne $branch) {
    Invoke-Git @('branch', '-M', $branch) | Out-Null
}
$verifyBranch = Invoke-Git @('branch', '--show-current')
if ($verifyBranch.Text.Trim() -ne $branch) { Stop-Here "مقدرتش أجهّز فرع $branch." }

$nameCheck = Invoke-Git @('config', 'user.name')
if ($nameCheck.Code -ne 0) { Invoke-Git @('config', 'user.name', 'Mohamed Sherif') | Out-Null }
$emailCheck = Invoke-Git @('config', 'user.email')
if ($emailCheck.Code -ne 0) { Invoke-Git @('config', 'user.email', "$owner@users.noreply.github.com") | Out-Null }

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
Invoke-Git @('add', '-A') | Out-Null
$commit = Invoke-Git @('-c', 'credential.interactive=false', 'commit', '-q', '-m', "SaveToPhotos build $stamp")
if ($commit.Code -ne 0 -and $commit.Text -notmatch 'nothing to commit') {
    Stop-Here "الكوميت فشل: $($commit.Text)"
}

$repoView = Invoke-Gh @('repo', 'view', "$owner/$repoName", '--json', 'name')
if ($repoView.Code -ne 0) {
    Write-Step "بعمل ريبو جديد: $owner/$repoName (عام، عشان ماكينة ماك تبقى مجانية)"
    $created = Invoke-Gh @('repo', 'create', "$owner/$repoName", '--public', '--description', 'SaveToPhotos')
    if ($created.Code -ne 0) { Stop-Here "مقدرتش أعمل الريبو. $($created.Text)" }
}

$remoteUrl = "https://github.com/$owner/$repoName.git"
$existingRemote = Invoke-Git @('remote', 'get-url', 'origin')
if ($existingRemote.Code -eq 0) {
    Invoke-Git @('remote', 'set-url', 'origin', $remoteUrl) | Out-Null
} else {
    Invoke-Git @('remote', 'add', 'origin', $remoteUrl) | Out-Null
}
$checkRemote = Invoke-Git @('remote', 'get-url', 'origin')
if ($checkRemote.Text.Trim() -ne $remoteUrl) { Stop-Here "الريموت مش مظبوط: $($checkRemote.Text)" }

Write-Step "برفع الكود"
$push = Invoke-Git @('-c', 'credential.interactive=false', 'push', '-u', 'origin', $branch, '--force')
if ($push.Code -ne 0) { Stop-Here "الرفع فشل. $($push.Text)" }

$head = (Invoke-Git @('rev-parse', 'HEAD')).Text.Trim()
if ($head -notmatch '^[0-9a-f]{40}$') { Stop-Here "رقم الكوميت مش صالح: $head" }
Write-Host "الكوميت: $($head.Substring(0,8))"

Write-Step "مستني البناء يظهر على GitHub"
$queueDeadline = (Get-Date).AddMinutes($queueMinutes)
$runId = $null
$firstError = ''
while (-not $runId -and (Get-Date) -lt $queueDeadline) {
    Start-Sleep -Seconds 6
    $list = Invoke-Gh @('run', 'list', '--repo', "$owner/$repoName", '--commit', $head, '--limit', '5', '--json', 'databaseId,headSha,status')
    if ($list.Code -ne 0) { $firstError = $list.Text; continue }
    if ([string]::IsNullOrWhiteSpace($list.Text) -or $list.Text -eq '[]') { continue }
    try {
        $parsed = $list.Text | ConvertFrom-Json
        $items = if ($parsed -is [array]) { $parsed } else { @($parsed) }
        $match = $items | Where-Object { $_.headSha -eq $head } | Select-Object -First 1
        if ($match) { $runId = $match.databaseId }
    } catch { $firstError = $list.Text }
}
if (-not $runId) {
    if ($firstError) { Stop-Here "قراءة حالة البناء فشلت: $firstError" }
    Stop-Here "مفيش بناء اتعمل للكوميت ده. افتح تبويب Actions في الريبو https://github.com/$owner/$repoName/actions وشوف: هل Actions متعطّلة؟ الفرع main؟"
}

$runUrl = "https://github.com/$owner/$repoName/actions/runs/$runId"
Write-Step "البناء بدأ: $runUrl"
Set-Content -LiteralPath $stateFile -Value @("repo=$owner/$repoName", "run=$runId", "head=$head", "url=$runUrl") -Encoding ASCII

Write-Step "بستنى النتيجة (لحد $buildMinutes دقيقة)"
$buildDeadline = (Get-Date).AddMinutes($buildMinutes)
$conclusion = ''
$lastStatus = ''
while ((Get-Date) -lt $buildDeadline) {
    Start-Sleep -Seconds 15
    $view = Invoke-Gh @('run', 'view', "$runId", '--repo', "$owner/$repoName", '--json', 'status,conclusion,headSha')
    if ($view.Code -ne 0) { continue }
    try { $info = $view.Text | ConvertFrom-Json } catch { continue }
    if ($info.headSha -ne $head) { Stop-Here "البناء اللي رجع مش بتاع الكوميت ده. مش هحمّل نسخة غلط." }
    if ($info.status -ne $lastStatus) {
        $lastStatus = $info.status
        Write-Host ("  " + $lastStatus + "  " + (Get-Date -Format 'HH:mm:ss'))
    }
    if ($info.status -eq 'completed') { $conclusion = $info.conclusion; break }
}

if ($conclusion -eq '') {
    Write-Step "لسه شغال. بستنى دقيقتين كمان قبل ما أقرر"
    Start-Sleep -Seconds 120
    $view = Invoke-Gh @('run', 'view', "$runId", '--repo', "$owner/$repoName", '--json', 'status,conclusion,headSha')
    if ($view.Code -eq 0) {
        try {
            $info = $view.Text | ConvertFrom-Json
            if ($info.status -eq 'completed') { $conclusion = $info.conclusion }
        } catch { }
    }
}

if ($conclusion -eq 'cancelled') {
    Stop-Here "البناء ده اتلغى (ممكن يكون فيه بناء أحدث بدأ بعده). افتح $runUrl وشوف آخر بناء."
}
if ($conclusion -eq '') {
    Stop-Here "البناء ما خلصش في الوقت. سيبته شغال على GitHub: $runUrl — لما يخلص، شغّل السطر تاني عشان يبني ويحمّل من جديد."
}

$outputFolder = Get-OutputFolder

# A run can end "failure" only because a leg that lost the race was cancelled,
# while a sibling leg built and uploaded a good ipa. Look for the artifact
# before treating the conclusion as fatal.
$ipaOnRun = $false
if ($conclusion -ne 'success') {
    $artifactList = Invoke-Gh @('api', "repos/$owner/$repoName/actions/runs/$runId/artifacts", '--jq', '[.artifacts[].name] | join(",")')
    if ($artifactList.Code -eq 0 -and $artifactList.Text -match 'ipa') {
        $ipaOnRun = $true
        Write-Host "البناء اتقفل على $conclusion، بس فيه ipa متبني ومرفوع. بنزّله." -ForegroundColor Yellow
    }
}

if ($conclusion -ne 'success' -and -not $ipaOnRun) {
    Write-Step "البناء فشل - بجيب اللوج"
    $errorFile = Join-Path $outputFolder 'savetophotos-error.txt'
    $failed = Invoke-Gh @('run', 'view', "$runId", '--repo', "$owner/$repoName", '--log-failed')
    $lines = @("SaveToPhotos build failed ($stamp)", "commit $head", "run $runUrl", "")
    if ($failed.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($failed.Text)) {
        $lines += $failed.Text
    } else {
        $logDir = Join-Path $env:TEMP ("savetophotos-log-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        Invoke-Gh @('run', 'download', "$runId", '--repo', "$owner/$repoName", '-D', $logDir) | Out-Null
        Get-ChildItem -Path $logDir -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
            $lines += "===== " + $_.Name + " ====="
            $lines += (Get-Content -LiteralPath $_.FullName -Tail 300)
        }
    }
    Set-Content -LiteralPath $errorFile -Value $lines -Encoding UTF8
    Write-Host "اللوج هنا: $errorFile" -ForegroundColor Yellow
    Start-Process -FilePath $errorFile
    Read-Host "دوس Enter عشان تقفل"
    return
}

Write-Step "بنزّل الـipa"
$ipaDir = Join-Path $env:TEMP ("savetophotos-ipa-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $ipaDir -Force | Out-Null
# Artifacts are named per runner label (SaveToPhotos-ipa-macos-15 and so on), and
# any leg may be the one that finished, so pull them all and take the ipa.
$download = Invoke-Gh @('run', 'download', "$runId", '--repo', "$owner/$repoName", '-D', $ipaDir)
if ($download.Code -ne 0) { Stop-Here "مقدرتش أنزّل الـipa: $($download.Text)" }
$ipa = Get-ChildItem -Path $ipaDir -Filter *.ipa -Recurse -File | Select-Object -First 1
if (-not $ipa) { Stop-Here "الـipa مش موجود في ملفات البناء." }

$destination = Join-Path $outputFolder ("SaveToPhotos-" + $stamp.Replace(':', '-').Replace(' ', '_') + ".ipa")
Copy-Item -LiteralPath $ipa.FullName -Destination $destination -Force
Write-Host ""
Write-Host "الـipa جاهز: $destination" -ForegroundColor Green

if ($sideloadly) {
    Start-Process -FilePath $sideloadly -ArgumentList ('"' + $destination + '"')
    Write-Host "لو الـipa مش باين جوه Sideloadly، اسحبه من المسار اللي فوق وحطه في نافذته، وبعدين دوس Start وحط Apple ID." -ForegroundColor Green
} else {
    Start-Process -FilePath $outputFolder
    Write-Host "افتح Sideloadly، اسحب الـipa من الفولدر اللي فتح، ودوس Start." -ForegroundColor Yellow
}
Read-Host "دوس Enter عشان تقفل"
