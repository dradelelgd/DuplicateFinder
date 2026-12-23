# Duplicate Finder - version 1.3
# 1.3: protected folders list (protected-folders.txt): nothing inside them is ever moved.
# 1.2: fixed folder detection (moving and book protection did not work in 1.1).
# 1.1: files of 100 KB or less are ignored; book files (pdf/doc...) and the videos/photos
#      that sit with books are never moved; .vob files are ignored.
# Mode Scan : finds identical photos/videos (by content), writes a report. Moves nothing.
# Mode Move : moves the extra copies to a _duplicates folder on the same drive. Deletes nothing.
# Mode Restore : puts moved files back where they were.
param([ValidateSet('Scan','Move','Restore')][string]$Mode = 'Scan')

$ErrorActionPreference = 'SilentlyContinue'
$Here      = $PSScriptRoot
$Downloads = Join-Path $env:USERPROFILE 'Downloads'
$Roots     = @('D:\', $Downloads)
$PlanCsv   = Join-Path $Here 'duplicates-plan.csv'
$Report    = Join-Path $Here 'duplicates-report.html'
$MovedLog  = Join-Path $Here 'moved-log.csv'
$ProtTxt   = Join-Path $Here 'protected-folders.txt'
if (-not (Test-Path -LiteralPath $ProtTxt)) {
  $default = @(
    '# Folders listed here are protected: nothing inside them is ever moved.',
    '# One folder per line. Lines starting with # are ignored.',
    'D:\Books',
    'D:\كتب 2026',
    'D:\متنوع\مذاكرة',
    'D:\محاضرات وكورسات',
    'D:\samsung driver'
  )
  [System.IO.File]::WriteAllLines($ProtTxt, $default, (New-Object System.Text.UTF8Encoding $true))
}
$Protected = @([System.IO.File]::ReadAllLines($ProtTxt) | ForEach-Object { $_.Trim().TrimEnd('\') } | Where-Object { $_ -and -not $_.StartsWith('#') })
function InProtected([string]$path) {
  foreach ($pf in $Protected) { if ($path.StartsWith($pf + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true } }
  return $false
}

$Exts = @('.jpg','.jpeg','.png','.gif','.bmp','.webp','.heic','.heif','.tif','.tiff','.jfif',
          '.raw','.cr2','.nef','.arw','.dng',
          '.mp4','.mov','.avi','.mkv','.wmv','.3gp','.m4v','.mpg','.mpeg','.flv','.webm','.ts','.mts','.m2ts')
$BookExts = @('.pdf','.doc','.docx','.epub','.djvu','.ppt','.pptx','.mobi','.azw3','.chm')
$MinSize = 100KB
$ImgExts = @('.jpg','.jpeg','.png','.gif','.bmp','.webp','.jfif')

function Fmt([double]$b) {
  if ($b -ge 1GB) { '{0:N2} GB' -f ($b/1GB) } elseif ($b -ge 1MB) { '{0:N1} MB' -f ($b/1MB) } else { '{0:N0} KB' -f ($b/1KB) }
}
$bookCache = @{}
function DirHasBook([string]$dir) {
  if (-not $bookCache.ContainsKey($dir)) {
    $has = $false
    foreach ($f in (Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue)) {
      if ($BookExts -contains $f.Extension.ToLower()) { $has = $true; break }
    }
    $bookCache[$dir] = $has
  }
  return $bookCache[$dir]
}
# a file "belongs to a book" if its folder, or one of the 2 folders above it, has a pdf/doc...
# (the drive root and the Downloads folder itself are not counted)
function IsBookFile([string]$path) {
  if (InProtected $path) { return $true }
  $d = [IO.Path]::GetDirectoryName($path)
  for ($k = 0; $k -lt 3 -and $d; $k++) {
    if ($d.Length -le 3 -or $d -ieq $Downloads) { break }
    if (DirHasBook $d) { return $true }
    $d = [IO.Path]::GetDirectoryName($d)
  }
  return $false
}
function Esc([string]$s) { [System.Net.WebUtility]::HtmlEncode($s) }

function DupFolderFor([string]$path) {
  if ($path.StartsWith($Downloads + '\', [StringComparison]::OrdinalIgnoreCase)) {
    return Join-Path (Join-Path $Downloads '_duplicates') $path.Substring($Downloads.Length + 1)
  }
  $drive = $path.Substring(0,3)                      # e.g. D:\
  return Join-Path (Join-Path $drive '_duplicates') $path.Substring(3)
}

# ---------------------------------------------------------------- SCAN
if ($Mode -eq 'Scan') {
  Write-Host ''
  Write-Host ' Duplicate Finder v1.3'
  Write-Host ' Step 1/3: listing photos and videos (bigger than 100 KB)...' -ForegroundColor Cyan
  $files = New-Object System.Collections.Generic.List[object]
  foreach ($r in $Roots) {
    if (-not (Test-Path -LiteralPath $r)) { continue }
    Write-Host "   $r"
    Get-ChildItem -LiteralPath $r -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
      $p = $_.FullName
      if ($Exts -contains $_.Extension.ToLower() -and $_.Length -gt $MinSize -and
          $p -notlike '*\_duplicates\*' -and $p -notlike '*\$RECYCLE.BIN\*' -and $p -notlike '*\System Volume Information\*') {
        $files.Add($_)
      }
    }
  }
  # the Downloads folder is not under D:, but make sure nothing is counted twice
  $files = $files | Sort-Object FullName -Unique
  $total = ($files | Measure-Object Length -Sum).Sum
  Write-Host ("   Found {0:N0} photos/videos ({1})" -f $files.Count, (Fmt $total))

  Write-Host ''
  Write-Host ' Step 2/3: comparing files with the same size (fingerprint)...' -ForegroundColor Cyan
  $sizeGroups = @($files | Group-Object Length | Where-Object Count -gt 1)
  $toHash = @($sizeGroups | ForEach-Object { $_.Group })
  $i = 0; $hashed = New-Object System.Collections.Generic.List[object]
  foreach ($f in $toHash) {
    $i++
    if ($i % 20 -eq 0) { Write-Progress -Activity 'Fingerprinting' -Status "$i / $($toHash.Count)" -PercentComplete (100*$i/$toHash.Count) }
    $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
    if ($h) { $hashed.Add([pscustomobject]@{ File = $f; Hash = $h }) }
  }
  Write-Progress -Activity 'Fingerprinting' -Completed

  Write-Host ''
  Write-Host ' Step 3/3: writing the report...' -ForegroundColor Cyan
  $sets = @($hashed | Group-Object Hash | Where-Object Count -gt 1)
  $plan = New-Object System.Collections.Generic.List[object]
  $setRows = @()
  $id = 0; $wasted = 0; $bookSets = 0
  foreach ($s in $sets) {
    # keep: prefer D: over Downloads, names without "(1)" / "Copy", shorter path, oldest
    $ordered = @($s.Group | Sort-Object `
      @{Expression={ if ($_.File.FullName.StartsWith($Downloads,[StringComparison]::OrdinalIgnoreCase)) {1} else {0} }}, `
      @{Expression={ if ($_.File.BaseName -match '\(\d+\)|copy|نسخة') {1} else {0} }}, `
      @{Expression={ $_.File.FullName.Length }}, `
      @{Expression={ $_.File.LastWriteTime }})
    # files that sit with books are always kept
    $items = @(); $anyBook = $false
    foreach ($x in $ordered) {
      $b = IsBookFile $x.File.FullName
      if ($b) { $anyBook = $true }
      $items += [pscustomobject]@{ File=$x.File; Hash=$x.Hash; Book=$b; Action='MOVE' }
    }
    if ($anyBook) { foreach ($it in $items) { if ($it.Book) { $it.Action = 'KEEP' } } }
    else { $items[0].Action = 'KEEP' }
    $moveCount = @($items | Where-Object Action -eq 'MOVE').Count
    if ($moveCount -eq 0) { $bookSets++; continue }      # nothing to move (all copies belong to books)
    $id++
    $size = $items[0].File.Length
    $w = $size * $moveCount; $wasted += $w
    foreach ($it in $items) {
      $plan.Add([pscustomobject]@{ Set=$id; Action=$it.Action; Path=$it.File.FullName; Size=$size; Hash=$it.Hash; Ver='1.3' })
    }
    $setRows += [pscustomobject]@{ Id=$id; Size=$size; Wasted=$w; Items=$items; Moves=$moveCount; Ext=$items[0].File.Extension.ToLower() }
  }
  $plan | Export-Csv -LiteralPath $PlanCsv -NoTypeInformation -Encoding UTF8

  # ---- HTML report
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append(@"
<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><title>تقرير الملفات المكررة</title>
<style>
body{font-family:Segoe UI,Tahoma,Arial;background:#f4f5f7;color:#222;margin:0;padding:24px}
h1{margin:0 0 6px}.sum{display:flex;gap:12px;flex-wrap:wrap;margin:16px 0 24px}
.card{background:#fff;border-radius:10px;padding:14px 18px;box-shadow:0 1px 3px #0002;min-width:170px}
.card b{display:block;font-size:24px;margin-top:4px}.big b{color:#c0392b}
.set{background:#fff;border-radius:10px;padding:12px 16px;margin:0 0 12px;box-shadow:0 1px 3px #0002}
.set h3{margin:0 0 8px;font-size:15px;color:#555}
.row{display:flex;align-items:center;gap:12px;padding:6px 0;border-top:1px solid #eee;direction:ltr;text-align:left}
.row img{height:70px;width:100px;object-fit:cover;border-radius:6px;background:#ddd}
.tag{font-size:12px;padding:2px 8px;border-radius:12px;color:#fff;white-space:nowrap}
.keep{background:#27ae60}.move{background:#e67e22}.path{word-break:break-all;font-size:13px}
.path a{color:#2c3e50}
</style></head><body>
<h1>تقرير الملفات المكررة <small style='font-size:14px;color:#888'>v1.3</small></h1>
<div>تم الفحص: D:\ وفولدر التحميلات. الملفات اتقارنت بالمحتوى (البصمة)، يعني الملفات في كل مجموعة متطابقة 100%.<br>
الملفات اللي 100 كيلوبايت أو أقل اتجاهلت، وملفات الكتب واللي معاها (فيديوهات/صور جنب ملف pdf أو doc) مش هتتنقل أبدًا.<br>الفولدرات المحمية (في ملف protected-folders.txt) مش هيتنقل منها أي حاجة: $(Esc ($Protected -join ' ، '))<br><b>لسه مفيش ولا ملف اتنقل.</b> الأخضر هيفضل مكانه، والبرتقاني هيتنقل لفولدر _duplicates لما تشغّل 2-move-duplicates.bat.</div>
<div class="sum">
<div class="card">صور وفيديوهات اتفحصت<b>$('{0:N0}' -f $files.Count)</b></div>
<div class="card">مجموعات مكررة<b>$('{0:N0}' -f $setRows.Count)</b></div>
<div class="card">مجموعات اتسابت (كتب/فولدرات محمية)<b>$('{0:N0}' -f $bookSets)</b></div>
<div class="card">نسخ زيادة<b>$('{0:N0}' -f ($plan | Where-Object Action -eq 'MOVE').Count)</b></div>
<div class="card big">مساحة هتتوفر<b>$(Fmt $wasted)</b></div>
</div>
"@)
  foreach ($r in ($setRows | Sort-Object Wasted -Descending)) {
    [void]$sb.Append("<div class='set'><h3>مجموعة $($r.Id) — $($r.Items.Count) نسخ ($($r.Moves) هتتنقل) × $(Fmt $r.Size) — هتوفر $(Fmt $r.Wasted)</h3>")
    foreach ($x in $r.Items) {
      $p = $x.File.FullName
      $uri = ([System.Uri]$p).AbsoluteUri
      $thumb = if ($ImgExts -contains $r.Ext) { "<img loading='lazy' src='$uri'>" } else { "<div style='width:100px;text-align:center;font-size:28px'>🎬</div>" }
      $tag = if ($x.Action -eq 'MOVE') { "<span class='tag move'>MOVE</span>" } elseif ($x.Book) { "<span class='tag keep'>KEEP 📚 محمي</span>" } else { "<span class='tag keep'>KEEP</span>" }
      [void]$sb.Append("<div class='row'>$thumb $tag <span class='path'><a href='$uri'>$(Esc $p)</a></span></div>")
    }
    [void]$sb.Append('</div>')
  }
  [void]$sb.Append('</body></html>')
  [System.IO.File]::WriteAllText($Report, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true))

  Write-Host ''
  Write-Host (" Done. {0:N0} duplicate groups, {1} can be freed." -f $setRows.Count, (Fmt $wasted)) -ForegroundColor Green
  Write-Host ' Nothing was moved. Opening the report...'
  Start-Process $Report
}

# ---------------------------------------------------------------- MOVE
if ($Mode -eq 'Move') {
  if (-not (Test-Path -LiteralPath $PlanCsv)) { Write-Host ' Run 1-scan-duplicates.bat first.' -ForegroundColor Red; return }
  $plan = Import-Csv -LiteralPath $PlanCsv -Encoding UTF8
  if (@($plan).Count -eq 0 -or $plan[0].Ver -ne '1.3') { Write-Host ' The report is from an older version. Run 1-scan-duplicates.bat again first.' -ForegroundColor Red; return }
  $moves = @($plan | Where-Object Action -eq 'MOVE')
  $sum = 0; foreach ($m in $moves) { $sum += [double]$m.Size }
  Write-Host ''
  Write-Host (" This will MOVE {0:N0} extra copies ({1}) into _duplicates folders:" -f $moves.Count, (Fmt $sum)) -ForegroundColor Yellow
  Write-Host "   D:\_duplicates   and   $Downloads\_duplicates"
  Write-Host ' Nothing is deleted. One copy of every file stays where it is.'
  Write-Host ''
  $ans = Read-Host ' Type YES and press Enter to continue'
  if ($ans -ne 'YES') { Write-Host ' Cancelled. Nothing was moved.'; return }

  $log = New-Object System.Collections.Generic.List[object]
  $keepOk = @{}
  foreach ($k in ($plan | Where-Object Action -eq 'KEEP')) { $keepOk[$k.Set] = (Test-Path -LiteralPath $k.Path) }
  $n = 0; $skipped = 0
  foreach ($m in $moves) {
    $n++
    if ($n % 20 -eq 0) { Write-Progress -Activity 'Moving duplicates' -Status "$n / $($moves.Count)" -PercentComplete (100*$n/$moves.Count) }
    $src = $m.Path
    # safety: the kept copy must still exist, and the file must be unchanged
    if (-not $keepOk[$m.Set] -or -not (Test-Path -LiteralPath $src)) { $skipped++; continue }
    if (InProtected $src) { $skipped++; continue }
    if ((Get-Item -LiteralPath $src).Length -ne [long]$m.Size) { $skipped++; continue }
    $dst = DupFolderFor $src
    $dir = [IO.Path]::GetDirectoryName($dst)
    [void][IO.Directory]::CreateDirectory($dir)
    if (Test-Path -LiteralPath $dst) { $dst = Join-Path $dir ("{0}_{1}{2}" -f [IO.Path]::GetFileNameWithoutExtension($dst), [guid]::NewGuid().ToString('N').Substring(0,6), [IO.Path]::GetExtension($dst)) }
    try { [IO.File]::Move($src, $dst) } catch {}
    if (Test-Path -LiteralPath $dst) { $log.Add([pscustomobject]@{ From=$src; To=$dst }) } else { $skipped++ }
  }
  Write-Progress -Activity 'Moving duplicates' -Completed
  $movedNow = $log.Count
  if (Test-Path -LiteralPath $MovedLog) { $old = @(Import-Csv -LiteralPath $MovedLog -Encoding UTF8); $log = @($old) + @($log) }
  $log | Export-Csv -LiteralPath $MovedLog -NoTypeInformation -Encoding UTF8
  Write-Host ''
  Write-Host (" Done. Moved {0:N0} files. Skipped {1:N0} (changed or missing)." -f $movedNow, $skipped) -ForegroundColor Green
  Write-Host ' Check the _duplicates folders. When you are happy, delete them yourself.'
  Write-Host ' Changed your mind? Run 3-restore-duplicates.bat'
}

# ---------------------------------------------------------------- RESTORE
if ($Mode -eq 'Restore') {
  if (-not (Test-Path -LiteralPath $MovedLog)) { Write-Host ' Nothing to restore.'; return }
  $log = Import-Csv -LiteralPath $MovedLog -Encoding UTF8
  $ok = 0; $left = New-Object System.Collections.Generic.List[object]
  foreach ($e in $log) {
    if ((Test-Path -LiteralPath $e.To) -and -not (Test-Path -LiteralPath $e.From)) {
      [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($e.From))
      try { [IO.File]::Move($e.To, $e.From) } catch {}
      if (Test-Path -LiteralPath $e.From) { $ok++; continue }
    }
    $left.Add($e)
  }
  if ($left.Count) { $left | Export-Csv -LiteralPath $MovedLog -NoTypeInformation -Encoding UTF8 } else { Remove-Item -LiteralPath $MovedLog }
  Write-Host (" Restored {0:N0} files to their original place." -f $ok) -ForegroundColor Green
}
