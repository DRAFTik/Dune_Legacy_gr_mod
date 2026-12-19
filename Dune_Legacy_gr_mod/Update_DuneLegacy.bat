@echo off
setlocal
set "UPD_SELF=%~f0"
set "UPD_DIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -STA -Command "$t=[IO.File]::ReadAllText($env:UPD_SELF,[Text.Encoding]::UTF8); Invoke-Expression $t.Substring($t.IndexOf('#PS'+'_START'))"
exit /b
#PS_START
# ============================================================================
#  Dune Legacy gr_mod - автообновлятор сборки
#  Настройки (что и откуда синхронизировать) лежат в Updater.ini рядом с этим файлом.
#  Этот же Updater.ini обновляется из репозитория ПЕРВЫМ, до проверки остальных файлов.
# ============================================================================
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

$HEADLESS = ($env:UPD_HEADLESS -eq '1')            # без окна (для проверки/отладки)
$GameDir  = if($env:UPD_DIR) { $env:UPD_DIR.TrimEnd('\','/') } else { (Get-Location).Path }
$ApiBase  = if($env:UPD_API_BASE) { $env:UPD_API_BASE.TrimEnd('/') } else { 'https://api.github.com' }
$RawBase  = if($env:UPD_RAW_BASE) { $env:UPD_RAW_BASE.TrimEnd('/') } else { 'https://raw.githubusercontent.com' }
$CfgName   = 'Updater.ini'
$StateName = 'Updater.state'
$LogName   = 'Updater.log'
$TmpName   = '_update_tmp'
$SepChar   = [IO.Path]::DirectorySeparatorChar

$DefaultConfig = @'
; Настройки автообновлятора Dune Legacy.
; Этот файл лежит в репозитории рядом с игрой и скачивается апдейтером в первую очередь.
; Меняйте его в репозитории - у всех игроков при следующем запуске применятся новые правила.

[Source]
Repo=DRAFTik/Dune_Legacy_gr_mod
Branch=master
; Папка внутри репозитория, в которой лежит готовая сборка игры
RepoFolder=Dune_Legacy_gr_mod

[Sync]
; Folder=  - папка синхронизируется целиком (со всеми подпапками)
; File=    - отдельный файл в корне сборки
; Exclude= - шаблон (* и ?) для путей, которые не нужно трогать (путь с '/', относительно сборки)
; Всё, чего здесь нет (Dune Legacy.ini, сейвы, логи), апдейтер не трогает.
Folder=Fonts
Folder=locale
Folder=maps
Folder=sprites
File=OPENSD2.PAK
File=ORDOS.PAK
File=PalaceSpecialWeapons.ini
File=SCENARIO.PAK
File=SDL.dll
File=SDL_mixer.dll
File=smpeg.dll
File=SOUND.PAK
File=units.shp
File=units1.shp
File=VOC.PAK
File=ATRE.PAK
File=DUNE.PAK
File=dunelegacy.exe
File=ENGLISH.PAK
File=FINALE.PAK
File=Font10_rus.bmp
File=Font12_rus.bmp
File=Font24_rus.bmp
File=HARK.PAK
File=HeraldCorrinoMask.bmp
File=INTRO.PAK
File=INTROVOC.PAK
File=LEGACY.PAK
File=libFLAC.dll
File=libFLAC-8.dll
File=libgcc_s_seh-1.dll
File=libmad-0.dll
File=libmikmod-2.dll
File=libogg-0.dll
File=libSDL_mixer-1-2-0.dll
File=libstdc++-6.dll
File=libvorbis-0.dll
File=libvorbisfile-3.dll
File=libwinpthread-1.dll
File=MENTAT.PAK
File=MERC.PAK
File=ObjectData.ini
Exclude=*~
; Exclude=* — копия.*

[Options]
; 1 = удалять у игрока файлы из синхронизируемых папок, которых нет в репозитории
DeleteRemoved=0
'@

# ---------------------------------------------------------------- интерфейс
$Script:Cancel   = $false
$Script:Working  = $true
$Script:LogLines = New-Object System.Collections.Generic.List[string]
$Script:Ui       = @{}

function Log([string]$m) {
    $line = ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $m)
    $Script:LogLines.Add($line)
    if($HEADLESS) { Write-Host $line }
    elseif($Script:Ui.log) { $Script:Ui.log.AppendText($line + "`r`n") }
}
function Pump {
    if(-not $HEADLESS) { [Windows.Forms.Application]::DoEvents() }
    if($Script:Cancel) { throw 'CANCELLED' }
}
function UiStatus([string]$t) { if($HEADLESS) { return }; $Script:Ui.status.Text = $t }
function UiFile([string]$t)   { if($HEADLESS) { return }; $Script:Ui.file.Text = $t }
function UiProgress([double]$p) {
    if($p -lt 0) { $p = 0 }; if($p -gt 100) { $p = 100 }
    $Script:Percent = $p
    if($HEADLESS) { return }
    $Script:Ui.bar.Value = [int][math]::Floor($p)
    $Script:Ui.pct.Text  = ('{0}%' -f [int][math]::Floor($p))
}
function Fmt-Size([double]$b) {
    if($b -ge 1048576) { return ('{0:N1} МБ' -f ($b / 1048576)) }
    if($b -ge 1024)    { return ('{0:N0} КБ' -f ($b / 1024)) }
    return ('{0:N0} Б' -f $b)
}

# ---------------------------------------------------------------- сеть
function New-Req([string]$url) {
    $r = [Net.HttpWebRequest]::Create($url)
    $r.UserAgent = 'DuneLegacyUpdater/1.0'
    $r.Timeout = 30000
    $r.ReadWriteTimeout = 30000
    $r.AllowAutoRedirect = $true
    $r.Headers.Add('Cache-Control', 'no-cache')
    return $r
}
function Http-Error([Exception]$ex, [string]$url) {
    $code = 0; $remaining = $null
    $resp = $null
    if($ex -is [Net.WebException]) { $resp = $ex.Response }
    if($resp) {
        try { $code = [int]$resp.StatusCode } catch { }
        try { $remaining = $resp.Headers['X-RateLimit-Remaining'] } catch { }
    }
    if($code -eq 403 -and $remaining -eq '0') { return "GitHub временно ограничил число запросов с вашего адреса (лимит 60 в час). Повторите через некоторое время." }
    if($code -ne 0) { return "Сервер ответил ошибкой HTTP $code ($url)" }
    return ("Нет связи с GitHub: " + $ex.Message + " ($url)")
}
# возвращает массив байтов; $null - если файла нет (404) и разрешено $allow404
function Http-GetBytes([string]$url, [bool]$allow404 = $false) {
    $resp = $null
    try {
        $resp = (New-Req $url).GetResponse()
        $in = $resp.GetResponseStream()
        $ms = New-Object IO.MemoryStream
        $buf = New-Object byte[] 65536
        while(($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n); Pump }
        return ,$ms.ToArray()
    } catch [Net.WebException] {
        $r = $_.Exception.Response
        if($allow404 -and $r -and ([int]$r.StatusCode -eq 404)) { return $null }
        throw (Http-Error $_.Exception $url)
    } finally { if($resp) { $resp.Close() } }
}
function Http-GetJson([string]$url) {
    $b = Http-GetBytes $url
    return ([Text.Encoding]::UTF8.GetString($b) | ConvertFrom-Json)
}

# ---------------------------------------------------------------- git-хеш файла
function Hex([byte[]]$b) { return (($b | ForEach-Object { $_.ToString('x2') }) -join '') }
function New-BlobHasher([long]$size) {
    $h = [Security.Cryptography.SHA1]::Create()
    $hdr = [Text.Encoding]::ASCII.GetBytes("blob $size" + [char]0)
    [void]$h.TransformBlock($hdr, 0, $hdr.Length, $null, 0)
    return $h
}
function Finish-Hasher($h) { [void]$h.TransformFinalBlock((New-Object byte[] 0), 0, 0); return (Hex $h.Hash) }
function Get-GitBlobSha([string]$path) {
    $fs = [IO.File]::OpenRead($path)
    try {
        $h = New-BlobHasher $fs.Length
        $buf = New-Object byte[] 1048576
        while(($n = $fs.Read($buf, 0, $buf.Length)) -gt 0) { [void]$h.TransformBlock($buf, 0, $n, $null, 0); Pump }
        return (Finish-Hasher $h)
    } finally { $fs.Close() }
}

# ---------------------------------------------------------------- конфигурация
function Test-SafeRel([string]$p) {
    if([string]::IsNullOrWhiteSpace($p)) { return $false }
    if($p.StartsWith('/') -or $p.StartsWith('\') -or $p.Contains(':')) { return $false }
    foreach($seg in ($p -split '[\\/]')) { if($seg -eq '..') { return $false } }
    return $true
}
function Parse-Config([string]$text) {
    $c = @{ Repo = ''; Branch = ''; RepoFolder = ''; Folders = @(); Files = @(); Excludes = @(); DeleteRemoved = $false }
    foreach($raw in ($text -split "`r?`n")) {
        $line = $raw.Trim()
        if($line -eq '' -or $line.StartsWith(';') -or $line.StartsWith('#') -or $line.StartsWith('[')) { continue }
        $i = $line.IndexOf('=')
        if($i -lt 1) { continue }
        $k = $line.Substring(0, $i).Trim(); $v = $line.Substring($i + 1).Trim()
        switch -Regex ($k) {
            '^(?i)Repo$'          { $c.Repo = $v }
            '^(?i)Branch$'        { $c.Branch = $v }
            '^(?i)RepoFolder$'    { $c.RepoFolder = $v.Trim('/','\') }
            '^(?i)Folder$'        { if($v -ne '') { $c.Folders += $v.Trim('/','\').Replace('\','/') } }
            '^(?i)File$'          { if($v -ne '') { $c.Files += $v.Replace('\','/') } }
            '^(?i)Exclude$'       { if($v -ne '') { $c.Excludes += $v.Replace('\','/') } }
            '^(?i)DeleteRemoved$' { $c.DeleteRemoved = ($v -eq '1') }
        }
    }
    if($c.Repo -notmatch '^[\w.\-]+/[\w.\-]+$') { throw 'в конфигурации не задан корректный Repo (владелец/репозиторий)' }
    if([string]::IsNullOrWhiteSpace($c.Branch)) { throw 'в конфигурации не задан Branch' }
    if($c.RepoFolder -ne '' -and -not (Test-SafeRel $c.RepoFolder)) { throw 'недопустимый RepoFolder в конфигурации' }
    foreach($p in ($c.Folders + $c.Files)) { if(-not (Test-SafeRel $p)) { throw "недопустимый путь в конфигурации: $p" } }
    if(($c.Folders.Count + $c.Files.Count) -eq 0) { throw 'в конфигурации нет ни одной папки или файла для синхронизации' }
    return $c
}
function Local-Path([string]$rel) { return (Join-Path $GameDir ($rel.Replace('/', [string]$SepChar))) }

# ---------------------------------------------------------------- процессы
function Test-GameRunning {
    try {
        foreach($p in (Get-Process -ErrorAction SilentlyContinue)) {
            $path = $null
            try { $path = $p.Path } catch { }
            if($path -and $path.StartsWith($GameDir + [string]$SepChar, [StringComparison]::OrdinalIgnoreCase) -and ($p.Id -ne $PID)) { return $true }
        }
    } catch { }
    return $false
}

# ================================================================ основной процесс
function Run-Update {
    $res = @{ Ok = $false; Title = ''; Detail = ''; Updated = 0 }
    $tmpRoot = Join-Path $GameDir $TmpName
    try {
        UiProgress 0
        UiStatus 'Подготовка...'
        Log "Папка игры: $GameDir"

        # 0. можно ли писать в папку
        $probe = Join-Path $GameDir '_update_write_test.tmp'
        try { [IO.File]::WriteAllText($probe, 'x'); Remove-Item -LiteralPath $probe -Force }
        catch { throw 'Нет прав на запись в папку игры. Перенесите игру из защищённой папки (например, Program Files) или запустите обновление от имени администратора.' }
        if(Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }

        # 1. локальная конфигурация (если нет - создаём из встроенной)
        $cfgPath = Join-Path $GameDir $CfgName
        if(-not (Test-Path -LiteralPath $cfgPath)) {
            [IO.File]::WriteAllText($cfgPath, $DefaultConfig, (New-Object Text.UTF8Encoding($false)))
            Log "Создан $CfgName со стандартными настройками"
        }
        $cfg = Parse-Config ([IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8))

        # 2. последняя версия ветки + свежая конфигурация (до всего остального)
        $commit = $null
        for($round = 1; $round -le 2; $round++) {
            UiStatus 'Проверка наличия обновлений...'
            Log "Репозиторий: $($cfg.Repo), ветка $($cfg.Branch)"
            $ci = Http-GetJson ("$ApiBase/repos/$($cfg.Repo)/commits/" + [Uri]::EscapeDataString($cfg.Branch))
            $commit = @{ Sha = $ci.sha; TreeSha = $ci.commit.tree.sha; Date = ([datetime]$ci.commit.committer.date).ToString('yyyy-MM-dd HH:mm') }
            Log ("Последняя версия: {0} от {1}" -f $commit.Sha.Substring(0, 7), $commit.Date)
            UiProgress 2

            $cfgRel = if($cfg.RepoFolder -ne '') { $cfg.RepoFolder + '/' + $CfgName } else { $CfgName }
            $remote = Http-GetBytes (Raw-Url $cfg $commit.Sha $cfgRel) $true
            if($remote -eq $null) { Log "$CfgName в репозитории не найден - используется локальный"; break }
            $newText = [Text.Encoding]::UTF8.GetString($remote)
            if($newText.Length -gt 0 -and $newText[0] -eq [char]0xFEFF) { $newText = $newText.Substring(1) }
            $oldText = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)
            if(($newText -replace "`r", '') -eq ($oldText -replace "`r", '')) { Log "$CfgName актуален"; break }
            try { $newCfg = Parse-Config $newText }
            catch { Log "ВНИМАНИЕ: $CfgName из репозитория содержит ошибку ($($_.Exception.Message)) - оставлен прежний"; break }
            [IO.File]::WriteAllText($cfgPath, $newText, (New-Object Text.UTF8Encoding($false)))
            Log "$CfgName обновлён из репозитория"
            $same = ($newCfg.Repo -eq $cfg.Repo -and $newCfg.Branch -eq $cfg.Branch)
            $cfg = $newCfg
            if($same) { break }
        }
        UiProgress 4

        # 3. дерево файлов ветки
        UiStatus 'Получение списка файлов...'
        $tree = Http-GetJson ("$ApiBase/repos/$($cfg.Repo)/git/trees/$($commit.TreeSha)?recursive=1")
        if($tree.truncated) { throw 'Список файлов репозитория слишком велик для GitHub API (truncated).' }
        $prefix = if($cfg.RepoFolder -ne '') { $cfg.RepoFolder + '/' } else { '' }
        $repoFiles = @{}                       # rel(lower) -> @{Rel;Sha;Size}
        foreach($e in $tree.tree) {
            if($e.type -ne 'blob') { continue }
            if($prefix -ne '' -and -not $e.path.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
            $rel = $e.path.Substring($prefix.Length)
            if($rel -eq '') { continue }
            $repoFiles[$rel.ToLowerInvariant()] = @{ Rel = $rel; Sha = $e.sha; Size = [long]$e.size }
        }
        if($repoFiles.Count -eq 0) { throw "В репозитории не найдена папка сборки '$($cfg.RepoFolder)'." }

        # 4. что должно быть синхронизировано
        $want = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        foreach($f in $cfg.Files) {
            $k = $f.ToLowerInvariant()
            if($repoFiles.ContainsKey($k)) { $want[$k] = $repoFiles[$k] } else { Log "ВНИМАНИЕ: файла нет в репозитории: $f" }
        }
        foreach($d in $cfg.Folders) {
            $pre = $d.ToLowerInvariant() + '/'
            $cnt = 0
            foreach($k in $repoFiles.Keys) { if($k.StartsWith($pre, [StringComparison]::Ordinal)) { $want[$k] = $repoFiles[$k]; $cnt++ } }
            if($cnt -eq 0) { Log "ВНИМАНИЕ: папка пуста или отсутствует в репозитории: $d" }
        }
        $items = New-Object System.Collections.Generic.List[object]
        foreach($k in ($want.Keys | Sort-Object)) {
            $it = $want[$k]
            $skip = $false
            foreach($ex in $cfg.Excludes) { if($it.Rel -like $ex) { $skip = $true; break } }
            if($skip) { continue }
            $items.Add($it)
        }
        Log ("Файлов под наблюдением: {0}" -f $items.Count)

        # 5. сравнение с локальной сборкой
        UiStatus 'Проверка установленных файлов...'
        $todo = New-Object System.Collections.Generic.List[object]
        $i = 0
        foreach($it in $items) {
            $i++
            UiFile $it.Rel
            $lp = Local-Path $it.Rel
            $need = $true
            if(Test-Path -LiteralPath $lp -PathType Leaf) {
                $fi = New-Object IO.FileInfo $lp
                if($fi.Length -eq $it.Size) {
                    if((Get-GitBlobSha $lp) -eq $it.Sha) { $need = $false }
                }
            }
            if($need) { $todo.Add($it) }
            UiProgress (4 + 8.0 * $i / [math]::Max(1, $items.Count))
            Pump
        }
        UiFile ''
        $totalBytes = [long]0; foreach($t in $todo) { $totalBytes += $t.Size }

        $changed = 0
        if($todo.Count -eq 0) {
            Log 'Все файлы актуальны'
        } else {
            Log ("Нужно обновить файлов: {0} ({1})" -f $todo.Count, (Fmt-Size $totalBytes))

            # 6. скачивание во временную папку
            $Script:BytesDone = [long]0
            $n = 0
            foreach($it in $todo) {
                $n++
                $it.Url = Raw-Url $cfg $commit.Sha ($prefix + $it.Rel)
                $it.Tmp = Join-Path $tmpRoot ($it.Rel.Replace('/', [string]$SepChar))
                UiFile $it.Rel
                $base = $Script:BytesDone
                $ok = $false; $lastErr = ''
                for($try = 1; $try -le 3 -and -not $ok; $try++) {
                    try {
                        $Script:BytesDone = $base
                        Download-File $it $totalBytes
                        $ok = $true
                    } catch {
                        if($_.Exception.Message -eq 'CANCELLED') { throw }
                        $lastErr = $_.Exception.Message
                        Log ("Попытка {0}/3: {1} - {2}" -f $try, $it.Rel, $lastErr)
                        if($try -lt 3) { Start-Sleep -Seconds (2 * $try) }
                    }
                }
                if(-not $ok) { throw ("Не удалось скачать {0}: {1}" -f $it.Rel, $lastErr) }
                $Script:BytesDone = $base + $it.Size
                UiStatus ("Скачивание: файл {0} из {1} ({2} из {3})" -f $n, $todo.Count, (Fmt-Size $Script:BytesDone), (Fmt-Size $totalBytes))
                UiProgress (12 + 83.0 * $Script:BytesDone / [math]::Max(1, $totalBytes))
            }
            UiFile ''

            # 7. игра должна быть закрыта
            UiStatus 'Установка файлов...'
            $waited = 0
            while(Test-GameRunning) {
                if($waited -eq 0) { Log 'Игра запущена. Закройте её - обновление продолжится автоматически.' }
                UiStatus 'Закройте игру - обновление продолжится автоматически...'
                for($w = 0; $w -lt 10; $w++) { Start-Sleep -Milliseconds 100; Pump }
                $waited++
                if($waited -gt 300) { throw 'Игра осталась запущенной. Закройте игру и запустите обновление ещё раз.' }
            }

            # 8. замена файлов (быстро, из временной папки)
            $Script:Working = $true
            $k2 = 0
            foreach($it in $todo) {
                $k2++
                $lp = Local-Path $it.Rel
                $dir = Split-Path $lp -Parent
                if(-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                $done = $false; $lastErr = ''
                for($try = 1; $try -le 5 -and -not $done; $try++) {
                    try {
                        if((Test-Path -LiteralPath $lp) -and $it.Rel -ieq 'dunelegacy.exe') { Copy-Item -LiteralPath $lp -Destination ($lp + '.bak') -Force }
                        Move-Item -LiteralPath $it.Tmp -Destination $lp -Force
                        $done = $true
                    } catch { $lastErr = $_.Exception.Message; Start-Sleep -Milliseconds 700 }
                }
                if(-not $done) { throw ("Не удалось заменить файл {0}: {1}" -f $it.Rel, $lastErr) }
                $changed++
                UiProgress (95 + 4.0 * $k2 / $todo.Count)
            }
            Log ("Обновлено файлов: {0}" -f $changed)
        }

        # 9. удаление лишних файлов (только если включено)
        if($cfg.DeleteRemoved) {
            foreach($d in $cfg.Folders) {
                $ld = Local-Path $d
                if(-not (Test-Path -LiteralPath $ld -PathType Container)) { continue }
                foreach($f in (Get-ChildItem -LiteralPath $ld -Recurse -File -Force)) {
                    $rel = $f.FullName.Substring($GameDir.Length).TrimStart('\','/').Replace('\','/')
                    $excluded = $false
                    foreach($ex in $cfg.Excludes) { if($rel -like $ex) { $excluded = $true; break } }
                    if($excluded) { continue }
                    if(-not $want.ContainsKey($rel.ToLowerInvariant())) {
                        try { Remove-Item -LiteralPath $f.FullName -Force; Log "Удалён лишний файл: $rel" } catch { Log "Не удалось удалить $rel" }
                    }
                }
            }
        }

        # 10. сохраняем версию
        $stateText = "commit=$($commit.Sha)`r`ndate=$($commit.Date)`r`nchecked=" + (Get-Date).ToString('s')
        try { [IO.File]::WriteAllText((Join-Path $GameDir $StateName), $stateText) } catch { }

        UiProgress 100
        $short = $commit.Sha.Substring(0, 7)
        $res.Ok = $true
        $res.Updated = $changed
        if($changed -eq 0) {
            $res.Title = 'У вас последняя версия'
            $res.Detail = "Все файлы актуальны.`r`nВерсия сборки: $short от $($commit.Date)"
        } else {
            $res.Title = 'Обновление завершено успешно'
            $res.Detail = "Обновлено файлов: $changed.`r`nВерсия сборки: $short от $($commit.Date)"
        }
    } catch {
        $msg = $_.Exception.Message
        if($msg -eq 'CANCELLED') {
            $res.Title = 'Обновление отменено'
            $res.Detail = 'Установленные файлы не изменены.'
            Log 'Обновление отменено пользователем'
        } else {
            $res.Title = 'Обновление не удалось'
            $res.Detail = $msg + "`r`n`r`nИгра осталась в прежнем состоянии. Проверьте интернет и запустите обновление ещё раз."
            Log "ОШИБКА: $msg"
        }
    } finally {
        if(Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
        try { [IO.File]::WriteAllLines((Join-Path $GameDir $LogName), $Script:LogLines.ToArray()) } catch { }
    }
    return $res
}

function Raw-Url($cfg, [string]$commitSha, [string]$path) {
    $segs = $path.Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }
    return ("$RawBase/$($cfg.Repo)/$commitSha/" + ($segs -join '/'))
}

function Download-File($it, [long]$totalBytes) {
    $dir = Split-Path $it.Tmp -Parent
    if(-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $resp = $null; $out = $null
    try {
        $resp = (New-Req $it.Url).GetResponse()
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Create($it.Tmp)
        $h = New-BlobHasher $it.Size
        $buf = New-Object byte[] 65536
        $got = [long]0
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while(($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n)
            [void]$h.TransformBlock($buf, 0, $n, $null, 0)
            $got += $n
            $Script:BytesDone += $n
            if($sw.ElapsedMilliseconds -ge 100) {
                $sw.Restart()
                UiProgress (12 + 83.0 * $Script:BytesDone / [math]::Max(1, $totalBytes))
                UiStatus ("Скачивание: {0} из {1}" -f (Fmt-Size $Script:BytesDone), (Fmt-Size $totalBytes))
            }
            Pump
        }
        $out.Close(); $out = $null
        if($got -ne $it.Size) { throw "размер файла не совпал ($got вместо $($it.Size))" }
        if((Finish-Hasher $h) -ne $it.Sha) { throw 'контрольная сумма не совпала' }
    } catch [Net.WebException] {
        throw (Http-Error $_.Exception $it.Url)
    } finally {
        if($out) { $out.Close() }
        if($resp) { $resp.Close() }
    }
}

# ================================================================ запуск
if($HEADLESS) {
    $r = Run-Update
    Write-Host ("RESULT: ok={0} | {1} | {2}" -f $r.Ok, $r.Title, ($r.Detail -replace "`r`n", ' / '))
    if($r.Ok) { exit 0 } else { exit 1 }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object Windows.Forms.Form
$form.Text = 'Dune Legacy - обновление'
$form.ClientSize = New-Object Drawing.Size(640, 470)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Segoe UI', 9)

function Add-Ctl($c, $x, $y, $w, $h) { $c.Location = New-Object Drawing.Point($x, $y); $c.Size = New-Object Drawing.Size($w, $h); $form.Controls.Add($c); return $c }

$lblTitle = Add-Ctl (New-Object Windows.Forms.Label) 16 12 608 28 
$lblTitle.Text = 'Обновление Dune Legacy'
$lblTitle.Font = New-Object Drawing.Font('Segoe UI', 14, [Drawing.FontStyle]::Bold)

$status = Add-Ctl (New-Object Windows.Forms.Label) 16 50 608 22
$status.Text = 'Запуск...'
$bar = Add-Ctl (New-Object Windows.Forms.ProgressBar) 16 76 550 24
$bar.Minimum = 0; $bar.Maximum = 100
$pct = Add-Ctl (New-Object Windows.Forms.Label) 574 79 50 22
$pct.Text = '0%'; $pct.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
$file = Add-Ctl (New-Object Windows.Forms.Label) 16 106 608 20
$file.ForeColor = [Drawing.Color]::Gray
$log = Add-Ctl (New-Object Windows.Forms.TextBox) 16 132 608 190
$log.Multiline = $true; $log.ReadOnly = $true; $log.ScrollBars = 'Vertical'; $log.Font = New-Object Drawing.Font('Consolas', 8.5)
$result = Add-Ctl (New-Object Windows.Forms.Label) 16 332 608 34
$result.Font = New-Object Drawing.Font('Segoe UI', 14, [Drawing.FontStyle]::Bold)
$detail = Add-Ctl (New-Object Windows.Forms.Label) 16 368 608 54
$btnPlay = Add-Ctl (New-Object Windows.Forms.Button) 332 430 150 30
$btnPlay.Text = 'Запустить игру'; $btnPlay.Enabled = $false
$btnClose = Add-Ctl (New-Object Windows.Forms.Button) 490 430 134 30
$btnClose.Text = 'Отмена'

$Script:Ui = @{ status = $status; bar = $bar; pct = $pct; file = $file; log = $log }

$btnClose.Add_Click({ $form.Close() })
$btnPlay.Add_Click({
    try { Start-Process -FilePath (Join-Path $GameDir 'dunelegacy.exe') -WorkingDirectory $GameDir } catch { [Windows.Forms.MessageBox]::Show("Не удалось запустить игру: $($_.Exception.Message)") | Out-Null }
    $form.Close()
})
$form.Add_FormClosing({
    param($s, $e)
    if($Script:Working) { $e.Cancel = $true; $Script:Cancel = $true; $status.Text = 'Отмена...' }
})
$form.Add_Shown({
    $r = Run-Update
    $Script:Working = $false
    $Script:Cancel = $false
    $status.Text = ''
    $file.Text = ''
    $result.Text = $(if($r.Ok) { [string][char]0x2714 + ' ' + $r.Title } else { [string][char]0x2716 + ' ' + $r.Title })
    $result.ForeColor = $(if($r.Ok) { [Drawing.Color]::FromArgb(0, 140, 40) } else { [Drawing.Color]::FromArgb(200, 0, 0) })
    $detail.Text = $r.Detail
    if($r.Ok) { $bar.Value = 100; $pct.Text = '100%'; $btnPlay.Enabled = $true }
    $btnClose.Text = 'Закрыть'
})
[void][Windows.Forms.Application]::Run($form)
