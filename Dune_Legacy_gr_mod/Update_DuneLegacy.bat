@echo off
setlocal
set "UPD_SELF=%~f0"
set "UPD_DIR=%~dp0"
start "" powershell -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -Command "$t=[IO.File]::ReadAllText($env:UPD_SELF,[Text.Encoding]::UTF8); Invoke-Expression $t.Substring($t.IndexOf('#PS'+'_START'))"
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
$UpdaterVersion = 2                                   # версия самого апдейтера (уходит в статистику)
$CfgName   = 'Updater.ini'
$StateName = 'Updater.state'
$LogName   = 'Updater.log'
$IdName    = 'Updater.id'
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

[Self]
; Имя файла апдейтера в папке сборки репозитория. Если в репозитории лежит апдейтер с этим именем и он
; отличается от запущенного, апдейтер первым делом обновит себя (под новым именем, если оно изменилось)
; и перезапустится. Пустое значение - самообновление отключено.
SelfFile=Update_DuneLegacy.bat

[Stats]
; Анонимная статистика запусков: случайный номер установки, версия сборки, результат и язык.
; Никаких личных данных и имён файлов. Stats=0 отключает отправку. Пустой StatsUrl - не отправлять.
Stats=1
StatsUrl=

[Options]
; 1 = удалять у игрока файлы из синхронизируемых папок, которых нет в репозитории
DeleteRemoved=0
'@


# ---------------------------------------------------------------- язык интерфейса (по языку Windows: ru -> русский, иначе английский)
$Lang = 'en'
try {
    $uiLang = if($env:UPD_LANG) { $env:UPD_LANG } else { [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName }
    if($uiLang -eq 'ru') { $Lang = 'ru' }
} catch { }

$Strings = @{
 ru = @{
  win_title = 'Dune Legacy - обновление'; head = 'Обновление Dune Legacy'; starting = 'Запуск...'; preparing = 'Подготовка...'
  gamedir = 'Папка игры: {0}'
  nowrite = 'Нет прав на запись в папку игры. Перенесите игру из защищённой папки (например, Program Files) или запустите обновление от имени администратора.'
  cfgcreated = 'Создан {0} со стандартными настройками'
  repoline = 'Репозиторий: {0}, ветка {1}'
  checking = 'Проверка наличия обновлений...'
  latestver = 'Последняя версия: {0} от {1}'
  cfgnoremote = '{0} в репозитории не найден - используется локальный'
  cfgcurrent = '{0} актуален'
  cfgbad = 'ВНИМАНИЕ: {0} из репозитория содержит ошибку ({1}) - оставлен прежний'
  cfgupdated = '{0} обновлён из репозитория'
  getlist = 'Получение списка файлов...'
  trunc = 'Список файлов репозитория слишком велик для GitHub API (truncated).'
  nofolder = "В репозитории не найдена папка сборки '{0}'."
  warnfile = 'ВНИМАНИЕ: файла нет в репозитории: {0}'
  warndir = 'ВНИМАНИЕ: папка пуста или отсутствует в репозитории: {0}'
  watching = 'Файлов под наблюдением: {0}'
  checkfiles = 'Проверка установленных файлов...'
  allok = 'Все файлы актуальны'
  needupd = 'Нужно обновить файлов: {0} ({1})'
  dlfile = 'Скачивание: файл {0} из {1} ({2} из {3})'
  dlbytes = 'Скачивание: {0} из {1}'
  attempt = 'Попытка {0}/3: {1} - {2}'
  dlfail = 'Не удалось скачать {0}: {1}'
  installing = 'Установка файлов...'
  gamerun_log = 'Игра запущена. Закройте её - обновление продолжится автоматически.'
  gamerun_status = 'Закройте игру - обновление продолжится автоматически...'
  gamestill = 'Игра осталась запущенной. Закройте игру и запустите обновление ещё раз.'
  replfail = 'Не удалось заменить файл {0}: {1}'
  updated = 'Обновлено файлов: {0}'
  delextra = 'Удалён лишний файл: {0}'
  delfail = 'Не удалось удалить {0}'
  t_latest = 'У вас последняя версия'
  d_latest = 'Все файлы актуальны.\nВерсия сборки: {0} от {1}'
  t_ok = 'Обновление завершено успешно'
  d_ok = 'Обновлено файлов: {0}.\nВерсия сборки: {1} от {2}'
  t_cancel = 'Обновление отменено'
  d_cancel = 'Установленные файлы не изменены.'
  log_cancel = 'Обновление отменено пользователем'
  t_fail = 'Обновление не удалось'
  d_fail = '{0}\n\nИгра осталась в прежнем состоянии. Проверьте интернет и запустите обновление ещё раз.'
  err = 'ОШИБКА: {0}'
  http_rate = 'GitHub временно ограничил число запросов с вашего адреса (лимит 60 в час). Повторите через некоторое время.'
  http_code = 'Сервер ответил ошибкой HTTP {0} ({1})'
  http_conn = 'Нет связи с GitHub: {0} ({1})'
  size_mismatch = 'размер файла не совпал ({0} вместо {1})'
  hash_mismatch = 'контрольная сумма не совпала'
  cfg_repo = 'в конфигурации не задан корректный Repo (владелец/репозиторий)'
  cfg_branch = 'в конфигурации не задан Branch'
  cfg_repofolder = 'недопустимый RepoFolder в конфигурации'
  cfg_path = 'недопустимый путь в конфигурации: {0}'
  cfg_empty = 'в конфигурации нет ни одной папки или файла для синхронизации'
  btn_play = 'Запустить игру'; btn_close = 'Закрыть'; btn_cancel = 'Отмена'; cancelling = 'Отмена...'
  play_fail = 'Не удалось запустить игру: {0}'
  play_nofile = 'Файл не найден: {0}'
  fatal = 'Критическая ошибка апдейтера: {0}'
  cfg_self = 'недопустимое SelfFile в конфигурации (нужно имя .bat файла без пути)'
  cfg_stats = 'StatsUrl должен начинаться с https://'
  self_chk = 'Проверка версии самого апдейтера...'
  self_new = 'Найдена новая версия апдейтера - обновляюсь и перезапускаюсь...'
  self_ok = 'Апдейтер обновлён: {0}'
  self_ren = 'Файл апдейтера переименован: {0} -> {1}'
  self_cur = 'Версия апдейтера актуальна'
  self_bad = 'Новая версия апдейтера из репозитория не прошла проверку ({0}) - продолжаю на текущей'
  self_fail = 'Не удалось обновить апдейтер ({0}) - продолжаю на текущей версии'
  self_restart = 'Перезапуск апдейтера...'
  stats_on = 'Отправляется анонимная статистика запусков (отключить: Stats=0 в {0})'
  u_mb = 'МБ'; u_kb = 'КБ'; u_b = 'Б'
 }
 en = @{
  win_title = 'Dune Legacy - updater'; head = 'Dune Legacy update'; starting = 'Starting...'; preparing = 'Preparing...'
  gamedir = 'Game folder: {0}'
  nowrite = 'No write access to the game folder. Move the game out of a protected folder (e.g. Program Files) or run the updater as administrator.'
  cfgcreated = 'Created {0} with default settings'
  repoline = 'Repository: {0}, branch {1}'
  checking = 'Checking for updates...'
  latestver = 'Latest version: {0} from {1}'
  cfgnoremote = '{0} not found in the repository - using the local one'
  cfgcurrent = '{0} is up to date'
  cfgbad = 'WARNING: {0} from the repository has an error ({1}) - keeping the previous one'
  cfgupdated = '{0} updated from the repository'
  getlist = 'Getting the file list...'
  trunc = 'The repository file list is too large for the GitHub API (truncated).'
  nofolder = "Build folder '{0}' was not found in the repository."
  warnfile = 'WARNING: file is not in the repository: {0}'
  warndir = 'WARNING: folder is empty or missing in the repository: {0}'
  watching = 'Files being tracked: {0}'
  checkfiles = 'Checking installed files...'
  allok = 'All files are up to date'
  needupd = 'Files to update: {0} ({1})'
  dlfile = 'Downloading: file {0} of {1} ({2} of {3})'
  dlbytes = 'Downloading: {0} of {1}'
  attempt = 'Attempt {0}/3: {1} - {2}'
  dlfail = 'Could not download {0}: {1}'
  installing = 'Installing files...'
  gamerun_log = 'The game is running. Close it - the update will continue automatically.'
  gamerun_status = 'Close the game - the update will continue automatically...'
  gamestill = 'The game is still running. Close it and run the updater again.'
  replfail = 'Could not replace file {0}: {1}'
  updated = 'Files updated: {0}'
  delextra = 'Removed extra file: {0}'
  delfail = 'Could not remove {0}'
  t_latest = 'You have the latest version'
  d_latest = 'All files are up to date.\nBuild version: {0} from {1}'
  t_ok = 'Update completed successfully'
  d_ok = 'Files updated: {0}.\nBuild version: {1} from {2}'
  t_cancel = 'Update cancelled'
  d_cancel = 'Installed files were not changed.'
  log_cancel = 'Update cancelled by the user'
  t_fail = 'Update failed'
  d_fail = '{0}\n\nThe game was left unchanged. Check your internet connection and run the updater again.'
  err = 'ERROR: {0}'
  http_rate = 'GitHub has temporarily limited requests from your address (60 per hour). Try again later.'
  http_code = 'The server answered with HTTP error {0} ({1})'
  http_conn = 'No connection to GitHub: {0} ({1})'
  size_mismatch = 'file size mismatch ({0} instead of {1})'
  hash_mismatch = 'checksum mismatch'
  cfg_repo = 'the configuration has no valid Repo (owner/repository)'
  cfg_branch = 'the configuration has no Branch'
  cfg_repofolder = 'invalid RepoFolder in the configuration'
  cfg_path = 'invalid path in the configuration: {0}'
  cfg_empty = 'the configuration lists no folders or files to synchronise'
  btn_play = 'Play'; btn_close = 'Close'; btn_cancel = 'Cancel'; cancelling = 'Cancelling...'
  play_fail = 'Could not start the game: {0}'
  play_nofile = 'File not found: {0}'
  fatal = 'Updater critical error: {0}'
  cfg_self = 'invalid SelfFile in the configuration (must be a .bat file name without a path)'
  cfg_stats = 'StatsUrl must start with https://'
  self_chk = 'Checking the updater version...'
  self_new = 'A new version of the updater was found - updating and restarting...'
  self_ok = 'Updater updated: {0}'
  self_ren = 'Updater file renamed: {0} -> {1}'
  self_cur = 'The updater is up to date'
  self_bad = 'The new updater version from the repository failed validation ({0}) - continuing with the current one'
  self_fail = 'Could not update the updater ({0}) - continuing with the current version'
  self_restart = 'Restarting the updater...'
  stats_on = 'Anonymous launch statistics are sent (disable with Stats=0 in {0})'
  u_mb = 'MB'; u_kb = 'KB'; u_b = 'B'
 }
}
function T([string]$k) {
    $s = $Strings[$Lang][$k]
    if($s -eq $null) { $s = $Strings['en'][$k] }
    if($args.Count -gt 0) { $s = ($s -f $args) }
    return $s.Replace('\n', "`r`n")
}

# при любой непредвиденной ошибке - сообщение, а не тихое закрытие
trap {
    try { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show((T 'fatal' $_.Exception.Message)) } catch { }
    exit 1
}

# ---------------------------------------------------------------- интерфейс
$Script:Cancel   = $false
$Script:Working  = $true
$Script:LogLines = New-Object System.Collections.Generic.List[string]
$Script:Ui       = @{}
$Script:RestartPath = $null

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
    if($b -ge 1048576) { return ('{0:N1} {1}' -f ($b / 1048576), (T 'u_mb')) }
    if($b -ge 1024)    { return ('{0:N0} {1}' -f ($b / 1024), (T 'u_kb')) }
    return ('{0:N0} {1}' -f $b, (T 'u_b'))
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
    if($code -eq 403 -and $remaining -eq '0') { return (T 'http_rate') }
    if($code -ne 0) { return (T 'http_code' $code $url) }
    return (T 'http_conn' $ex.Message $url)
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
    $c = @{ Repo = ''; Branch = ''; RepoFolder = ''; Folders = @(); Files = @(); Excludes = @(); DeleteRemoved = $false; SelfFile = ''; Stats = $true; StatsUrl = '' }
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
            '^(?i)SelfFile$'      { $c.SelfFile = $v }
            '^(?i)Stats$'         { $c.Stats = ($v -ne '0') }
            '^(?i)StatsUrl$'      { $c.StatsUrl = $v }
        }
    }
    if($c.Repo -notmatch '^[\w.\-]+/[\w.\-]+$') { throw (T 'cfg_repo') }
    if([string]::IsNullOrWhiteSpace($c.Branch)) { throw (T 'cfg_branch') }
    if($c.RepoFolder -ne '' -and -not (Test-SafeRel $c.RepoFolder)) { throw (T 'cfg_repofolder') }
    foreach($p in ($c.Folders + $c.Files)) { if(-not (Test-SafeRel $p)) { throw (T 'cfg_path' $p) } }
    if(($c.Folders.Count + $c.Files.Count) -eq 0) { throw (T 'cfg_empty') }
    if($c.SelfFile -ne '' -and (($c.SelfFile -notmatch '^[\w.\- ()]+\.bat$') -or $c.SelfFile.Contains('..'))) { throw (T 'cfg_self') }
    if($c.StatsUrl -ne '' -and $c.StatsUrl -notmatch '^https://[^\s]+$' -and $env:UPD_ALLOW_HTTP -ne '1') { throw (T 'cfg_stats') }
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

# ---------------------------------------------------------------- самообновление
function Normalize-Bat([string]$t) {
    if($t.Length -gt 0 -and $t[0] -eq [char]0xFEFF) { $t = $t.Substring(1) }
    return ($t -replace "`r`n", "`n" -replace "`r", "`n" -replace "`n", "`r`n")
}
# возвращает $true, если апдейтер заменён и нужно перезапуститься
function Try-SelfUpdate($cfg, $commit) {
    if($cfg.SelfFile -eq '' -or $env:UPD_SELFUPDATED -eq '1') { return $false }
    $self = $env:UPD_SELF
    if([string]::IsNullOrEmpty($self) -or -not (Test-Path -LiteralPath $self -PathType Leaf)) { return $false }
    try {
        UiStatus (T 'self_chk')
        $rel = if($cfg.RepoFolder -ne '') { $cfg.RepoFolder + '/' + $cfg.SelfFile } else { $cfg.SelfFile }
        $remote = Http-GetBytes (Raw-Url $cfg $commit.Sha $rel) $true
        if($remote -eq $null) { return $false }                       # в репозитории апдейтера нет - ничего не трогаем
        $newText = Normalize-Bat ([Text.Encoding]::UTF8.GetString($remote))
        $oldText = Normalize-Bat ([IO.File]::ReadAllText($self, [Text.Encoding]::UTF8))
        $selfDir = Split-Path $self -Parent
        $newPath = Join-Path $selfDir $cfg.SelfFile
        $renamed = ((Split-Path $self -Leaf) -ine $cfg.SelfFile)
        if($newText -ceq $oldText -and -not $renamed) { Log (T 'self_cur'); return $false }

        # проверка новой версии до замены: это должен быть наш батник с корректным PowerShell-кодом
        $idx = $newText.IndexOf('#PS' + '_START')
        if($idx -lt 0 -or -not $newText.StartsWith('@echo off') -or $newText.Length -lt 2000) { Log (T 'self_bad' 'format'); return $false }
        $parseErrors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($newText.Substring($idx), [ref]$null, [ref]$parseErrors)
        if($parseErrors -and $parseErrors.Count -gt 0) { Log (T 'self_bad' $parseErrors[0].Message); return $false }

        if($newText -ceq $oldText) {
            # содержимое то же, но имя другое
            Log (T 'self_ren' (Split-Path $self -Leaf) $cfg.SelfFile)
        } else {
            Log (T 'self_new')
        }
        UiStatus (T 'self_new')
        $tmp = $newPath + '.new'
        [IO.File]::WriteAllText($tmp, $newText, (New-Object Text.UTF8Encoding($false)))
        try { Copy-Item -LiteralPath $self -Destination ($self + '.bak') -Force } catch { }
        Move-Item -LiteralPath $tmp -Destination $newPath -Force
        if($renamed) { try { Remove-Item -LiteralPath $self -Force } catch { } }
        Log (T 'self_ok' $cfg.SelfFile)
        $Script:RestartPath = $newPath
        return $true
    } catch {
        if($_.Exception.Message -eq 'CANCELLED') { throw }
        Log (T 'self_fail' $_.Exception.Message)
        return $false
    }
}

# ---------------------------------------------------------------- анонимная статистика
function Get-InstallId {
    $p = Join-Path $GameDir $IdName
    try {
        if(Test-Path -LiteralPath $p) {
            $v = ([IO.File]::ReadAllText($p)).Trim()
            if($v -match '^[0-9a-f]{32}$') { return $v }
        }
        $v = [guid]::NewGuid().ToString('N')
        [IO.File]::WriteAllText($p, $v)
        return $v
    } catch { return '' }
}
function Send-Stats($cfg, [string]$event, [int]$changed, [string]$commitShort) {
    if(-not $cfg.Stats -or $cfg.StatsUrl -eq '') { return }
    try {
        $id = Get-InstallId
        if($id -eq '') { return }
        $q = 'id={0}&e={1}&n={2}&c={3}&l={4}&v={5}&s={6}' -f $id, $event, $changed, $commitShort, $Lang, $UpdaterVersion, $(if($env:UPD_SELFUPDATED -eq '1') { 1 } else { 0 })
        $sep = if($cfg.StatsUrl.Contains('?')) { '&' } else { '?' }
        $req = [Net.HttpWebRequest][Net.WebRequest]::Create($cfg.StatsUrl + $sep + $q)
        $req.Method = 'GET'; $req.Timeout = 4000; $req.ReadWriteTimeout = 4000; $req.UserAgent = 'DuneLegacyUpdater'
        $task = $req.GetResponseAsync()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while(-not $task.IsCompleted -and $sw.ElapsedMilliseconds -lt 4000) { Start-Sleep -Milliseconds 50; Pump }
        if($task.IsCompleted -and -not $task.IsFaulted) { try { $task.Result.Close() } catch { } }
    } catch { }          # статистика никогда не мешает обновлению
}

# ================================================================ основной процесс
function Run-Update {
    $res = @{ Ok = $false; Title = ''; Detail = ''; Updated = 0; Restart = $false }
    $statsCfg = $null; $statsEvent = 'fail'; $statsCommit = ''
    $tmpRoot = Join-Path $GameDir $TmpName
    try {
        UiProgress 0
        UiStatus (T 'preparing')
        Log (T 'gamedir' $GameDir)

        # 0. можно ли писать в папку
        $probe = Join-Path $GameDir '_update_write_test.tmp'
        try { [IO.File]::WriteAllText($probe, 'x'); Remove-Item -LiteralPath $probe -Force }
        catch { throw (T 'nowrite') }
        if(Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }

        # 1. локальная конфигурация (если нет - создаём из встроенной)
        $cfgPath = Join-Path $GameDir $CfgName
        if(-not (Test-Path -LiteralPath $cfgPath)) {
            [IO.File]::WriteAllText($cfgPath, $DefaultConfig, (New-Object Text.UTF8Encoding($false)))
            Log (T 'cfgcreated' $CfgName)
        }
        $cfg = Parse-Config ([IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8))
        $statsCfg = $cfg

        # 2. последняя версия ветки + свежая конфигурация (до всего остального)
        $commit = $null
        for($round = 1; $round -le 2; $round++) {
            UiStatus (T 'checking')
            Log (T 'repoline' $cfg.Repo $cfg.Branch)
            $ci = Http-GetJson ("$ApiBase/repos/$($cfg.Repo)/commits/" + [Uri]::EscapeDataString($cfg.Branch))
            $commit = @{ Sha = $ci.sha; TreeSha = $ci.commit.tree.sha; Date = ([datetime]$ci.commit.committer.date).ToString('yyyy-MM-dd HH:mm') }
            Log (T 'latestver' $commit.Sha.Substring(0, 7) $commit.Date)
            UiProgress 2

            # 2a. первым делом - обновить сам апдейтер и перезапуститься (дальше работает уже новая версия)
            if($round -eq 1 -and (Try-SelfUpdate $cfg $commit)) {
                $res.Restart = $true
                $res.Ok = $true
                $res.Title = (T 'self_restart')
                return $res
            }

            $cfgRel = if($cfg.RepoFolder -ne '') { $cfg.RepoFolder + '/' + $CfgName } else { $CfgName }
            $remote = Http-GetBytes (Raw-Url $cfg $commit.Sha $cfgRel) $true
            if($remote -eq $null) { Log (T 'cfgnoremote' $CfgName); break }
            $newText = [Text.Encoding]::UTF8.GetString($remote)
            if($newText.Length -gt 0 -and $newText[0] -eq [char]0xFEFF) { $newText = $newText.Substring(1) }
            $oldText = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)
            if(($newText -replace "`r", '') -eq ($oldText -replace "`r", '')) { Log (T 'cfgcurrent' $CfgName); break }
            try { $newCfg = Parse-Config $newText }
            catch { Log (T 'cfgbad' $CfgName $_.Exception.Message); break }
            [IO.File]::WriteAllText($cfgPath, $newText, (New-Object Text.UTF8Encoding($false)))
            Log (T 'cfgupdated' $CfgName)
            $same = ($newCfg.Repo -eq $cfg.Repo -and $newCfg.Branch -eq $cfg.Branch)
            $cfg = $newCfg
            $statsCfg = $cfg
            if($same) { break }
        }
        UiProgress 4
        if($cfg.Stats -and $cfg.StatsUrl -ne '') { Log (T 'stats_on' $CfgName) }

        # 3. дерево файлов ветки
        UiStatus (T 'getlist')
        $tree = Http-GetJson ("$ApiBase/repos/$($cfg.Repo)/git/trees/$($commit.TreeSha)?recursive=1")
        if($tree.truncated) { throw (T 'trunc') }
        $prefix = if($cfg.RepoFolder -ne '') { $cfg.RepoFolder + '/' } else { '' }
        $repoFiles = @{}                       # rel(lower) -> @{Rel;Sha;Size}
        foreach($e in $tree.tree) {
            if($e.type -ne 'blob') { continue }
            if($prefix -ne '' -and -not $e.path.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
            $rel = $e.path.Substring($prefix.Length)
            if($rel -eq '') { continue }
            $repoFiles[$rel.ToLowerInvariant()] = @{ Rel = $rel; Sha = $e.sha; Size = [long]$e.size }
        }
        if($repoFiles.Count -eq 0) { throw (T 'nofolder' $cfg.RepoFolder) }

        # 4. что должно быть синхронизировано
        $want = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        foreach($f in $cfg.Files) {
            $k = $f.ToLowerInvariant()
            if($repoFiles.ContainsKey($k)) { $want[$k] = $repoFiles[$k] } else { Log (T 'warnfile' $f) }
        }
        foreach($d in $cfg.Folders) {
            $pre = $d.ToLowerInvariant() + '/'
            $cnt = 0
            foreach($k in $repoFiles.Keys) { if($k.StartsWith($pre, [StringComparison]::Ordinal)) { $want[$k] = $repoFiles[$k]; $cnt++ } }
            if($cnt -eq 0) { Log (T 'warndir' $d) }
        }
        $items = New-Object System.Collections.Generic.List[object]
        foreach($k in ($want.Keys | Sort-Object)) {
            $it = $want[$k]
            $skip = $false
            foreach($ex in $cfg.Excludes) { if($it.Rel -like $ex) { $skip = $true; break } }
            if($skip) { continue }
            $items.Add($it)
        }
        Log (T 'watching' $items.Count)

        # 5. сравнение с локальной сборкой
        UiStatus (T 'checkfiles')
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
            Log (T 'allok')
        } else {
            Log (T 'needupd' $todo.Count (Fmt-Size $totalBytes))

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
                        Log (T 'attempt' $try $it.Rel $lastErr)
                        if($try -lt 3) { Start-Sleep -Seconds (2 * $try) }
                    }
                }
                if(-not $ok) { throw (T 'dlfail' $it.Rel $lastErr) }
                $Script:BytesDone = $base + $it.Size
                UiStatus (T 'dlfile' $n $todo.Count (Fmt-Size $Script:BytesDone) (Fmt-Size $totalBytes))
                UiProgress (12 + 83.0 * $Script:BytesDone / [math]::Max(1, $totalBytes))
            }
            UiFile ''

            # 7. игра должна быть закрыта
            UiStatus (T 'installing')
            $waited = 0
            while(Test-GameRunning) {
                if($waited -eq 0) { Log (T 'gamerun_log') }
                UiStatus (T 'gamerun_status')
                for($w = 0; $w -lt 10; $w++) { Start-Sleep -Milliseconds 100; Pump }
                $waited++
                if($waited -gt 300) { throw (T 'gamestill') }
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
                if(-not $done) { throw (T 'replfail' $it.Rel $lastErr) }
                $changed++
                UiProgress (95 + 4.0 * $k2 / $todo.Count)
            }
            Log (T 'updated' $changed)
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
                        try { Remove-Item -LiteralPath $f.FullName -Force; Log (T 'delextra' $rel) } catch { Log (T 'delfail' $rel) }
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
        $statsCommit = $short
        $statsEvent = $(if($changed -eq 0) { 'latest' } else { 'updated' })
        if($changed -eq 0) {
            $res.Title = (T 't_latest')
            $res.Detail = (T 'd_latest' $short $commit.Date)
        } else {
            $res.Title = (T 't_ok')
            $res.Detail = (T 'd_ok' $changed $short $commit.Date)
        }
    } catch {
        $msg = $_.Exception.Message
        if($msg -eq 'CANCELLED') {
            $statsEvent = 'cancel'
            $res.Title = (T 't_cancel')
            $res.Detail = (T 'd_cancel')
            Log (T 'log_cancel')
        } else {
            $res.Title = (T 't_fail')
            $res.Detail = (T 'd_fail' $msg)
            Log (T 'err' $msg)
        }
    } finally {
        if(Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
        try { [IO.File]::WriteAllLines((Join-Path $GameDir $LogName), $Script:LogLines.ToArray()) } catch { }
        if(-not $res.Restart -and $statsCfg -ne $null) { Send-Stats $statsCfg $statsEvent ([int]$res.Updated) $statsCommit }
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
                UiStatus (T 'dlbytes' (Fmt-Size $Script:BytesDone) (Fmt-Size $totalBytes))
            }
            Pump
        }
        $out.Close(); $out = $null
        if($got -ne $it.Size) { throw (T 'size_mismatch' $got $it.Size) }
        if((Finish-Hasher $h) -ne $it.Sha) { throw (T 'hash_mismatch') }
    } catch [Net.WebException] {
        throw (Http-Error $_.Exception $it.Url)
    } finally {
        if($out) { $out.Close() }
        if($resp) { $resp.Close() }
    }
}

function Restart-Self {
    if($env:UPD_NO_RELAUNCH -eq '1' -or -not $Script:RestartPath) { return }
    $env:UPD_SELFUPDATED = '1'
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Script:RestartPath
    $psi.WorkingDirectory = $GameDir
    $psi.UseShellExecute = $true
    [void][Diagnostics.Process]::Start($psi)
}

# ================================================================ запуск
if($HEADLESS) {
    $r = Run-Update
    if($r.Restart) { Restart-Self; Write-Host "RESTART: $Script:RestartPath"; exit 0 }
    Write-Host ("RESULT: ok={0} | {1} | {2}" -f $r.Ok, $r.Title, ($r.Detail -replace "`r`n", ' / '))
    if($r.Ok) { exit 0 } else { exit 1 }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object Windows.Forms.Form
$form.Text = (T 'win_title')
$form.ClientSize = New-Object Drawing.Size(640, 470)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Segoe UI', 9)

function Add-Ctl($c, $x, $y, $w, $h) { $c.Location = New-Object Drawing.Point($x, $y); $c.Size = New-Object Drawing.Size($w, $h); $form.Controls.Add($c); return $c }

$lblTitle = Add-Ctl (New-Object Windows.Forms.Label) 16 12 608 28 
$lblTitle.Text = (T 'head')
$lblTitle.Font = New-Object Drawing.Font('Segoe UI', 14, [Drawing.FontStyle]::Bold)

$status = Add-Ctl (New-Object Windows.Forms.Label) 16 50 608 22
$status.Text = (T 'starting')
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
$btnPlay.Text = (T 'btn_play'); $btnPlay.Enabled = $false
$btnClose = Add-Ctl (New-Object Windows.Forms.Button) 490 430 134 30
$btnClose.Text = (T 'btn_cancel')

$Script:Ui = @{ status = $status; bar = $bar; pct = $pct; file = $file; log = $log }

$btnClose.Add_Click({ $form.Close() })
function Start-Game {
    $exe = Join-Path $GameDir 'dunelegacy.exe'
    try {
        if(-not (Test-Path -LiteralPath $exe)) { throw (T 'play_nofile' $exe) }
        # ShellExecute: игра запускается независимо от окна апдейтера и его консоли (как двойной клик в проводнике)
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.WorkingDirectory = $GameDir
        $psi.UseShellExecute = $true
        [void][Diagnostics.Process]::Start($psi)
        return $true
    } catch {
        Log (T 'play_fail' $_.Exception.Message)
        [void][Windows.Forms.MessageBox]::Show((T 'play_fail' $_.Exception.Message))
        return $false
    }
}
$btnPlay.Add_Click({
    if(Start-Game) { $form.Close() }
})
$form.Add_FormClosing({
    param($s, $e)
    if($Script:Working) { $e.Cancel = $true; $Script:Cancel = $true; $status.Text = (T 'cancelling') }
})
$form.Add_Shown({
    $r = Run-Update
    $Script:Working = $false
    $Script:Cancel = $false
    if($r.Restart) {
        try { Restart-Self } catch { }
        $form.Close()
        return
    }
    $status.Text = ''
    $file.Text = ''
    $result.Text = $(if($r.Ok) { [string][char]0x2714 + ' ' + $r.Title } else { [string][char]0x2716 + ' ' + $r.Title })
    $result.ForeColor = $(if($r.Ok) { [Drawing.Color]::FromArgb(0, 140, 40) } else { [Drawing.Color]::FromArgb(200, 0, 0) })
    $detail.Text = $r.Detail
    if($r.Ok) { $bar.Value = 100; $pct.Text = '100%'; $btnPlay.Enabled = $true }
    $btnClose.Text = (T 'btn_close')
})
[void][Windows.Forms.Application]::Run($form)
