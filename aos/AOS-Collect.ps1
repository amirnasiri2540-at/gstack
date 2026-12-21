<#
    AOS-Collect.ps1
    جمع‌آوری یک‌بارهٔ همهٔ داده‌های AOS در یک جای امن

    اجرا در PowerShell (نیازی به نصب چیزی نیست):
        powershell -ExecutionPolicy Bypass -File .\AOS-Collect.ps1

    یا اگر مسیر دیگری هم داری:
        powershell -ExecutionPolicy Bypass -File .\AOS-Collect.ps1 -Path "F:\جایی\دیگر"

    ───────────────────────────────────────────────────────────────────────
    تضمین ایمنی: این اسکریپت فقط می‌خواند و کپی می‌کند.
    هیچ فایلی را پاک نمی‌کند، جابه‌جا نمی‌کند و تغییر نمی‌دهد.
    پوشه‌های اصلی روی D: و E: دست‌نخورده می‌مانند.
    ───────────────────────────────────────────────────────────────────────

    چه می‌کند:
      ۱. مسیرهای شناخته‌شدهٔ AOS را پیدا می‌کند
      ۲. از هر کدام گزارش می‌دهد: حجم، تعداد فایل، آیا مخزن گیت است
      ۳. از هرکدام یک ZIP تمیز می‌سازد (بدون .venv و node_modules که دوباره ساختنی‌اند)
      ۴. همه را در یک پوشهٔ تاریخ‌دار کنار هم می‌گذارد
      ۵. یک MANIFEST.md فارسی می‌نویسد که بگوید چه چیزی از کجا آمده
      ۶. اگر Google Drive for Desktop نصب باشد، خودش آنجا کپی می‌کند

    خروجی کنسول انگلیسی است تا در هر ترمینالی درست نمایش داده شود.
    توضیحات فارسی در MANIFEST.md نوشته می‌شود که در VS Code باز می‌کنی.
#>

param(
    # مسیرهای اضافه، اگر جایی غیر از لیست پیش‌فرض داری
    [string[]]$Path = @(),

    # کجا جمع شود. پیش‌فرض: پوشهٔ کاربر
    [string]$OutRoot = (Join-Path $env:USERPROFILE 'AOS-Master'),

    # اگر نمی‌خواهی روی Google Drive کپی شود
    [switch]$NoDrive
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Say([string]$m) { Write-Host $m }
function Ok ([string]$m) { Write-Host "  [OK]   $m" -ForegroundColor Green }
function Warn([string]$m) { Write-Host "  [SKIP] $m" -ForegroundColor Yellow }
function Head([string]$m) { Write-Host ""; Write-Host "== $m ==" -ForegroundColor Cyan }

# پوشه‌هایی که ارزش بکاپ ندارند: حجیم‌اند و با یک دستور دوباره ساخته می‌شوند.
# .git عمداً نگه داشته می‌شود — تاریخچه و ایده‌های قبلی داخل آن است.
$ExcludeDirs = @(
    '.venv', 'venv', 'env', '__pycache__', 'node_modules',
    '.pytest_cache', '.mypy_cache', '.ruff_cache',
    'dist', 'build', '.next', 'target'
)

Say ""
Say "AOS collector - read-only. Nothing is deleted or modified."
Say "Originals on D: and E: stay exactly as they are."

# ── ۱. پیدا کردن ──────────────────────────────────────────────────────────
Head "1. Looking for AOS folders"

$Candidates = @(
    'D:\WIN\AI\Project\AOS',
    'E:\AI\Project\AOS',
    'D:\AI\Project\AOS',
    (Join-Path $env:USERPROFILE 'AOS'),
    (Join-Path $env:USERPROFILE 'Documents\AOS')
) + $Path

$Found = @()
foreach ($c in ($Candidates | Select-Object -Unique)) {
    if (Test-Path -LiteralPath $c -PathType Container) {
        $Found += (Resolve-Path -LiteralPath $c).Path
        Ok $c
    }
    else {
        Warn "$c  (not there)"
    }
}

if ($Found.Count -eq 0) {
    Say ""
    Write-Host "No AOS folder found." -ForegroundColor Red
    Say "Run again and point at it, for example:"
    Say "  powershell -ExecutionPolicy Bypass -File .\AOS-Collect.ps1 -Path `"D:\somewhere\AOS`""
    exit 1
}

# ── ۲. گزارش ──────────────────────────────────────────────────────────────
Head "2. What is in them"

$Report = @()
foreach ($f in $Found) {
    $files = @(Get-ChildItem -LiteralPath $f -Recurse -File -Force -ErrorAction SilentlyContinue)
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum
    if (-not $bytes) { $bytes = 0 }
    $mb = [math]::Round($bytes / 1MB, 1)
    $isGit = Test-Path -LiteralPath (Join-Path $f '.git')
    $last = ($files | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime

    $gitTxt = 'no'
    if ($isGit) { $gitTxt = 'YES' }
    $lastTxt = 'unknown'
    if ($last) { $lastTxt = $last.ToString('yyyy-MM-dd') }

    Say ("  {0}" -f $f)
    Say ("      files: {0}   size: {1} MB   git repo: {2}   last change: {3}" -f $files.Count, $mb, $gitTxt, $lastTxt)

    $Report += [pscustomobject]@{
        Path = $f; Files = $files.Count; SizeMB = $mb; Git = $gitTxt; Last = $lastTxt
    }
}

# ── ۳ و ۴. زیپ کردن در یک جا ──────────────────────────────────────────────
Head "3. Packing"

$Stamp = Get-Date -Format 'yyyy-MM-dd_HHmm'
$Dest = Join-Path $OutRoot $Stamp
New-Item -ItemType Directory -Path $Dest -Force | Out-Null
$Staging = Join-Path $env:TEMP "aos-stage-$Stamp"

$Zips = @()
foreach ($f in $Found) {
    $name = ($f -replace '[:\\/ ]', '-').Trim('-')
    $stage = Join-Path $Staging $name
    New-Item -ItemType Directory -Path $stage -Force | Out-Null

    # robocopy جزو خود ویندوز است. /XD یعنی این پوشه‌ها کپی نشوند.
    # نام متغیر عمداً $args نیست — آن در PowerShell متغیر خودکار است.
    $rcArgs = @($f, $stage, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/R:1', '/W:1', '/XD') + $ExcludeDirs
    & robocopy @rcArgs | Out-Null
    # کدهای ۰ تا ۷ در robocopy یعنی موفق. ۸ به بالا یعنی خطای واقعی.
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed for $f (code $LASTEXITCODE)" }

    $staged = @(Get-ChildItem -LiteralPath $stage -Recurse -File -Force -ErrorAction SilentlyContinue)
    if ($staged.Count -eq 0) { Warn "$f is empty after excludes"; continue }

    # عمداً Compress-Archive استفاده نمی‌شود: آن با الگوی *\ فایل‌های مخفی را
    # جا می‌اندازد و .git روی ویندوز مخفی است — یعنی دقیقاً باارزش‌ترین بخش
    # بی‌صدا از بکاپ می‌افتاد. این روش کل پوشه را بدون استثنا می‌بندد.
    $zip = Join-Path $Dest "$name.zip"
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $stage, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $false)
    $zipMb = [math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1)
    Ok ("{0}.zip  ({1} MB, {2} files)" -f $name, $zipMb, $staged.Count)
    $Zips += [pscustomobject]@{ Zip = "$name.zip"; From = $f; SizeMB = $zipMb; Files = $staged.Count }
}

Remove-Item -LiteralPath $Staging -Recurse -Force -ErrorAction SilentlyContinue

# ── ۵. فهرست فارسی ────────────────────────────────────────────────────────
Head "4. Writing MANIFEST.md"

$L = New-Object System.Collections.Generic.List[string]
$L.Add("# AOS — فهرست جمع‌آوری")
$L.Add("")
$L.Add("ساخته‌شده در: $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
$L.Add("روی دستگاه: $env:COMPUTERNAME")
$L.Add("")
$L.Add("> این یک **کپی** است. هیچ‌چیز از پوشه‌های اصلی پاک یا جابه‌جا نشده.")
$L.Add("")
$L.Add("## چه چیزی از کجا آمده")
$L.Add("")
$L.Add("| فایل ZIP | مسیر اصلی | حجم | تعداد فایل |")
$L.Add("|---|---|---:|---:|")
foreach ($z in $Zips) { $L.Add("| ``$($z.Zip)`` | ``$($z.From)`` | $($z.SizeMB) MB | $($z.Files) |") }
$L.Add("")
$L.Add("## وضعیت پوشه‌های اصلی هنگام بکاپ")
$L.Add("")
$L.Add("| مسیر | مخزن گیت؟ | آخرین تغییر |")
$L.Add("|---|---|---|")
foreach ($r in $Report) { $L.Add("| ``$($r.Path)`` | $($r.Git) | $($r.Last) |") }
$L.Add("")
$L.Add("## چه چیزی عمداً داخل ZIP نیست")
$L.Add("")
$L.Add("این پوشه‌ها حجیم‌اند و با یک دستور دوباره ساخته می‌شوند، پس کنار گذاشته شدند:")
$L.Add("")
$L.Add("``" + ($ExcludeDirs -join '، ') + "``")
$L.Add("")
$L.Add("پوشهٔ ``.git`` **نگه داشته شده** — تاریخچه و ایده‌های قبلی داخل آن است.")
$L.Add("")
$L.Add("## قدم بعدی")
$L.Add("")
$L.Add("۱. یکی از ZIPها را باز کن و مطمئن شو فایل‌ها سالم‌اند.")
$L.Add("۲. تا وقتی این را تأیید نکرده‌ای، **هیچ‌چیز را پاک نکن و چیزی را از نو نصب نکن**.")
$L.Add("۳. بعد از تأیید، همین پوشه را در Google Drive نگه دار.")
$L.Add("۴. برای کد، یک مخزن گیت‌هاب بساز و پوشهٔ اصلی را یک بار push کن.")
$L.Add("   مخزن گیت را **بیرون** از پوشهٔ همگام‌سازی Drive نگه دار، وگرنه ``.git`` خراب می‌شود.")
$L.Add("")
$L.Add("## اسناد Google Docs مربوط به AOS")
$L.Add("")
$L.Add("اینها در Drive هستند و اینجا کپی نشده‌اند. آنها را هم در همین پوشه جمع کن:")
$L.Add("")
$L.Add("- AOS — سند مرجع و حافظه‌ی بلندمدت (۱۹ دسامبر ۲۰۲۶) ← مرجع فعلی")
$L.Add("- AOS — حافظه‌ی پروژه (نسخه‌ی قدیمی)")
$L.Add("- گزارش ارزیابی مدل‌های هوش مصنوعی لوکال و ابری (۲۳ نوامبر ۲۰۲۶)")

$manifest = Join-Path $Dest 'MANIFEST.md'
$L -join "`r`n" | Out-File -LiteralPath $manifest -Encoding utf8
Ok "MANIFEST.md"

# ── ۶. Google Drive ───────────────────────────────────────────────────────
Head "5. Google Drive"

$DriveRoot = $null
if (-not $NoDrive) {
    $maybe = @()
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        $maybe += (Join-Path $d.Root 'My Drive')
    }
    $maybe += (Join-Path $env:USERPROFILE 'Google Drive')
    $maybe += (Join-Path $env:USERPROFILE 'My Drive')

    foreach ($m in $maybe) {
        if (Test-Path -LiteralPath $m -PathType Container) { $DriveRoot = $m; break }
    }
}

if ($DriveRoot) {
    # در try گذاشته شده چون بکاپ محلی تا اینجا کامل و سالم است.
    # یک خطای Drive (قطع همگام‌سازی، فضای پر، فایل قفل) نباید کاری کند که
    # کاربر فکر کند کل عملیات شکست خورده.
    try {
        $target = Join-Path $DriveRoot 'AOS - Master'
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Copy-Item -LiteralPath $Dest -Destination $target -Recurse -Force
        Ok "copied to $target\$Stamp"
        Say "  Google Drive will sync it. Check drive.google.com in a few minutes."
    }
    catch {
        Warn "could not copy to Google Drive: $($_.Exception.Message)"
        Say "  Your local backup is complete and safe. Upload it by hand:"
        Say "    $Dest"
    }
}
else {
    Warn "Google Drive for Desktop not found"
    Say "  Upload this folder by hand into a Drive folder named 'AOS - Master':"
    Say "    $Dest"
}

# ── پایان ─────────────────────────────────────────────────────────────────
Head "Done"
Say "  Everything is here:  $Dest"
Say "  Open MANIFEST.md in VS Code to read the Persian summary."
Say ""
Write-Host "  Do NOT delete or reinstall anything until you have opened one ZIP and checked it." -ForegroundColor Yellow
Say ""
