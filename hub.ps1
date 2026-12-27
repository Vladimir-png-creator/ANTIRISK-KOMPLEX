<#
  hub.ps1 — АНТИРИСК. Комплексная проверка контрагента.
  Локальная веб-форма (только 127.0.0.1) на чистом PowerShell 5.1.
  Отдаёт стартовую страницу, мастер полной проверки и фрейм-обёртки модулей.
  Запускает модули (человек / юрлицо / выписка) как дочерние процессы.

  Параметры:
    -Port 0/число — порт хаба (по умолчанию: 8800, иначе первый свободный 8800-8810)
    -NoBrowser — не открывать браузер самим
#>
param(
    [int]$Port = 0,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$ScriptVersion = '1.2.1'
$script:ChildProcesses = @{}  # mod -> [System.Diagnostics.Process] для корректной остановки при /exit и после обновления
$script:UpdateInProgress = $false
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$PublicDir = Join-Path $Root 'public'
$AssetsDir = Join-Path $PublicDir 'assets'

# ---------------- конфиг модулей ----------------
$Modules = @{
    person = @{ Title = 'Проверка человека';            Port = 8787; Script = (Join-Path $Root 'modules\person\launcher.ps1'); Args = @('-Port','8787','-NoBrowser') }
    legal  = @{ Title = 'Проверка контрагента';         Port = 8801; Script = (Join-Path $Root 'modules\legal\launcher.ps1'); Args = @('-Port','8801','-NoBrowser') }
    bank   = @{ Title = 'Проверка банковской выписки';  Port = 8090; Script = (Join-Path $Root 'modules\bank\server.ps1');   Args = @('-Port','8090') }
}

# ---------------- порт ----------------
function Test-PortOpen([int]$p) {
    try {
        $c = New-Object Net.Sockets.TcpClient
        $c.Connect([Net.IPAddress]::Loopback, $p)
        $c.Close()
        return $true
    } catch { return $false }
}
function Test-PortFree([int]$p) {
    try {
        $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $p)
        $l.Start()
        try { return $true } finally { $l.Stop() }
    } catch { return $false }
}
function Select-Port([int]$Start, [int]$End, [int]$Exact) {
    if ($Exact -gt 0 -and (Test-PortFree $Exact)) { return $Exact }
    for ($p = $Start; $p -le $End; $p++) {
        if (Test-PortFree $p) { return $p }
    }
    return 0
}

$activePort = Select-Port 8840 8850 $Port
if ($activePort -eq 0) {
    Write-Host 'Не нашёл свободный порт 8840-8850. Можно указать порт явно: .\hub.ps1 -Port 9000' -ForegroundColor Red
    exit 1
}

# ---------------- проверка источника запроса (CSRF / DNS rebinding) ----------------
# Принимаем токен только в своём origin: Host + Origin + Sec-Fetch-Site
function Test-SameOriginRequest {
    param([string]$HostHeader, [string]$Origin, [string]$SecFetchSite, [int]$Port)
    $allowed = @("127.0.0.1:$Port", "localhost:$Port")
    if ($HostHeader) {
        $h = $HostHeader.ToLowerInvariant()
        if ($allowed -notcontains $h) { return $false }
    }
    if ($Origin) {
        $o = $Origin.ToLowerInvariant()
        $ok = $false
        foreach ($a in $allowed) { if ($o -eq ('http://' + $a)) { $ok = $true; break } }
        if (-not $ok) { return $false }
    }
    if ($SecFetchSite) {
        $fs = $SecFetchSite.ToLowerInvariant()
        if ($fs -ne 'same-origin' -and $fs -ne 'none') { return $false }
    }
    return $true
}
# ---------------- чтение тела запроса (для POST) ----------------
function Read-RequestBody {
    param([System.IO.Stream]$Stream, [int]$ContentLength)
    if ($ContentLength -le 0) { return '' }
    $buf = New-Object byte[] $ContentLength
    $read = 0
    while ($read -lt $ContentLength) {
        $n = $Stream.Read($buf, $read, $ContentLength - $read)
        if ($n -le 0) { break }
        $read += $n
    }
    if ($read -le 0) { return '' }
    return [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
}

# ---------------- настройки (секреты) ----------------
$PersonConfig = Join-Path $Root 'modules\person\fedresurs_config.json'
$LegalChecko = Join-Path $Root 'modules\legal\checko.conf'
$LegalCheckup = Join-Path $Root 'modules\legal\bank_checkup.conf'

function Get-SettingsStatus {
    $personConfigured = $false
    try {
        if (Test-Path -LiteralPath $PersonConfig) {
            $raw = [System.IO.File]::ReadAllText($PersonConfig, [System.Text.Encoding]::UTF8)
            $raw = $raw.Trim()
            if ($raw) {
                $js = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
                if ($js.PSObject.Properties.Name -contains 'api_assist_key' -and -not [string]::IsNullOrWhiteSpace([string]$js.api_assist_key)) {
                    $personConfigured = $true
                }
            }
        }
    } catch { }
    $checkoConfigured = $false
    try {
        if (Test-Path -LiteralPath $LegalChecko) {
            foreach ($line in (Get-Content -LiteralPath $LegalChecko -Encoding UTF8)) {
                if ($line -match '^\s*CHECKO_API_KEY\s*=\s*(.+?)\s*$') {
                    if (-not [string]::IsNullOrWhiteSpace($Matches[1])) { $checkoConfigured = $true; break }
                }
            }
        }
    } catch { }
    $checkupConfigured = $false
    try {
        if (Test-Path -LiteralPath $LegalCheckup) {
            $email = $null; $password = $null
            foreach ($line in (Get-Content -LiteralPath $LegalCheckup -Encoding UTF8)) {
                if ($line -match '^\s*BANK_CHECKUP_EMAIL\s*=\s*(.+?)\s*$') { $email = $Matches[1] }
                if ($line -match '^\s*BANK_CHECKUP_PASSWORD\s*=\s*(.+?)\s*$') { $password = $Matches[1] }
            }
            if ($email -and $password) { $checkupConfigured = $true }
        }
    } catch { }
    return [pscustomobject]@{
        person = [pscustomobject]@{ fedresurs_api_assist = $personConfigured }
        legal  = [pscustomobject]@{ checko = $checkoConfigured; bank_checkup = $checkupConfigured }
    }
}

function Write-ConfigFile {
    param([string]$Path, [string]$Content)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
    try {
        $acl = Get-Acl -LiteralPath $Path
        $acl.SetAccessRuleProtection($true, $false)
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')
        $acl.SetAccessRule($rule)
        Set-Acl -LiteralPath $Path -AclObject $acl
    } catch { }
}

function Save-Settings {
    param($Body)
    $saved = @()
    $errors = @()
    # person: api_assist_key
    if ($Body.PSObject.Properties.Name -contains 'apiAssistKey') {
        $key = [string]$Body.apiAssistKey
        $login = ''; $password = ''; $useDemo = $false
        try {
            if (Test-Path -LiteralPath $PersonConfig) {
                $raw = [System.IO.File]::ReadAllText($PersonConfig, [System.Text.Encoding]::UTF8)
                $old = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
                if ($old.login) { $login = [string]$old.login }
                if ($old.password) { $password = [string]$old.password }
                if ($null -ne $old.use_demo) { $useDemo = [bool]$old.use_demo }
            }
        } catch { }
        $payload = [pscustomobject]@{
            login = $login
            password = $password
            use_demo = $useDemo
            api_assist_key = $key
        }
        try {
            Write-ConfigFile -Path $PersonConfig -Content (ConvertTo-Json -InputObject $payload -Depth 4)
            $saved += 'person.api_assist_key'
        } catch { $errors += 'person: ' + $_.Exception.Message }
    }
    # legal: checko
    if ($Body.PSObject.Properties.Name -contains 'checkoKey') {
        $key = [string]$Body.checkoKey
        try {
            Write-ConfigFile -Path $LegalChecko -Content ("CHECKO_API_KEY=" + $key + "`r`n")
            $saved += 'legal.checko'
        } catch { $errors += 'checko: ' + $_.Exception.Message }
    }
    # legal: bank-checkup
    if ($Body.PSObject.Properties.Name -contains 'checkupEmail' -or $Body.PSObject.Properties.Name -contains 'checkupPassword') {
        $email = ''; $pass = ''
        # сохраняем уже существующие данные как базовый набор: частичное обновление
        try {
            if (Test-Path -LiteralPath $LegalCheckup) {
                foreach ($line in (Get-Content -LiteralPath $LegalCheckup -Encoding UTF8)) {
                    if ($line -match '^\s*BANK_CHECKUP_EMAIL\s*=\s*(.+?)\s*$') { $email = $Matches[1] }
                    if ($line -match '^\s*BANK_CHECKUP_PASSWORD\s*=\s*(.+?)\s*$') { $pass = $Matches[1] }
                }
            }
        } catch { }
        if ($Body.PSObject.Properties.Name -contains 'checkupEmail') { $email = [string]$Body.checkupEmail }
        if ($Body.PSObject.Properties.Name -contains 'checkupPassword') { $pass = [string]$Body.checkupPassword }
        try {
            $emailLine = 'BANK_CHECKUP_EMAIL=' + $email
            $passLine = 'BANK_CHECKUP_PASSWORD=' + $pass
            $lines = @(
                '# Конфигурация bank-checkup.com (резервный источник арбитража/ФССП/закупок)',
                '# Email и пароль (из личного кабинета, «Профиль» → «Установить пароль»)',
                '# НЕ выкладывайте этот файл в публичный репозиторий.',
                '',
                $emailLine,
                $passLine
            )
            Write-ConfigFile -Path $LegalCheckup -Content ($lines -join "`r`n" + "`r`n")
            $saved += 'legal.bank_checkup'
        } catch { $errors += 'checkup: ' + $_.Exception.Message }
    }
    return [pscustomobject]@{ ok = ($errors.Count -eq 0); saved = $saved; errors = $errors }
}

# ---------------- запуск модуля ----------------
function Test-ModuleAlive {
    param([string]$Mod, [int]$Port)
    $url = "http://127.0.0.1:$Port/health"
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        return $true
    } catch { return $false }
}
function Start-VirtualFilePath($Path) {
    return "`"$Path`""
}
function Ensure-Module([string]$mod) {
    if (-not $Modules.ContainsKey($mod)) {
        return [pscustomobject]@{ ok = $false; detail = 'Неизвестный модуль: ' + $mod }
    }
    $m = $Modules[$mod]
    if (Test-ModuleAlive -Mod $mod -Port $m.Port) {
        return [pscustomobject]@{ ok = $true; url = "http://127.0.0.1:$($m.Port)/"; reused = $true }
    }
    if (-not (Test-Path -LiteralPath $m.Script)) {
        return [pscustomobject]@{ ok = $false; detail = 'Не найден файл модуля: ' + $m.Script }
    }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
    $argStr = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ' + (Start-VirtualFilePath $m.Script) + ' ' + ($m.Args -join ' ')
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $psExe
        $psi.Arguments = $argStr
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($null -ne $proc) { $script:ChildProcesses[$mod] = $proc }
    } catch {
        return [pscustomobject]@{ ok = $false; detail = 'Не удалось запустить модуль: ' + $_.Exception.Message }
    }
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-ModuleAlive -Mod $mod -Port $m.Port) {
            return [pscustomobject]@{ ok = $true; url = "http://127.0.0.1:$($m.Port)/" }
        }
    }
    return [pscustomobject]@{ ok = $false; detail = "Модуль не открыл порт $($m.Port) за 30 секунд" }
}

# ---------------- единый конверт результата ----------------
# Оболочка вокруг ответа модулей (person/legal): один формат для всего комплекса.
# bank пока не включён — у него нет JSON-экспорта (анализ в браузере).

function Invoke-ModuleProcess([string]$FilePath, [string[]]$ArgList, [int]$TimeoutSec = 180) {
    # Запуск через Start-Process с FILE-перенаправлением (доказанно работает).
    # Pipe-режим ловит известные дедлоки через .NET Process в Hidden-процессе.
    $tmpOut = [IO.Path]::GetTempFileName()
    $tmpErr = [IO.Path]::GetTempFileName()
    $argStr = ''
    foreach ($a in $ArgList) {
        $s = [string]$a
        if ($s -match '[\s"]') { $s = '"' + $s + '"' }
        $argStr = if ($argStr) { $argStr + ' ' + $s } else { $s }
    }
    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $argStr -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr -WindowStyle Hidden -PassThru
        $finished = $proc.WaitForExit($TimeoutSec * 1000)
        if (-not $finished) {
            try { $proc.Kill(); $proc.WaitForExit() } catch { }
            return [pscustomobject]@{ timedOut = $true; exitCode = $null; stdout = ''; stderr = 'Превышено время ожидания (' + $TimeoutSec + ' с)' }
        }
        $stdout = ''
        try { $stdout = [System.IO.File]::ReadAllText($tmpOut, [System.Text.Encoding]::UTF8) } catch { try { $stdout = [System.IO.File]::ReadAllText($tmpOut, [System.Text.Encoding]::Default) } catch { $stdout = '' } }
        $stderr = ''
        try { $stderr = [System.IO.File]::ReadAllText($tmpErr, [System.Text.Encoding]::UTF8) } catch { try { $stderr = [System.IO.File]::ReadAllText($tmpErr, [System.Text.Encoding]::Default) } catch { $stderr = '' } }
        return [pscustomobject]@{ timedOut = $false; exitCode = $proc.ExitCode; stdout = $stdout; stderr = $stderr }
    } finally {
        try { Remove-Item $tmpOut -Force -ErrorAction SilentlyContinue } catch { }
        try { Remove-Item $tmpErr -Force -ErrorAction SilentlyContinue } catch { }
    }
}

function Invoke-ModuleCheck([string]$mod, [hashtable]$subject) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $envelope = [ordered]@{
        ok = $false
        module = $mod
        error = $null
        elapsed_sec = 0
        subject = $subject
        result = $null
    }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
    try {
        if ($mod -eq 'person') {
            $checkScript = Join-Path $Root 'modules\person\check.ps1'
            if (-not (Test-Path -LiteralPath $checkScript)) { $envelope.error = 'Не найден файл person/check.ps1'; return $envelope }
            if (-not $subject.inn -and -not $subject.fio) {
                $envelope.error = 'Укажите ИНН или ФИО'
                return $envelope
            }
            $args = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File', $checkScript, '-Json')
            if ($subject.inn) { $args += @('-Inn', [string]($subject.inn -replace '[^0-9]', '')) }
            if ($subject.fio) { $args += @('-Fio', ([string]$subject.fio -replace '"', '')) }
            if ($subject.birth) { $args += @('-Birth', [string]$subject.birth) }
            $r = Invoke-ModuleProcess -FilePath $psExe -ArgList $args -TimeoutSec 180
            if ($r.timedOut) { $envelope.error = 'Превышено время ожидания проверки (180 с)'; return $envelope }
            # exit-код не надёжно читается через Start-Process с файловым перенаправлением —
            # успех определяется по выходу модуля в stdout (JSON) ниже.
            try {
                $envelope.result = ($r.stdout | ConvertFrom-Json)
            } catch {
                $envelope.error = 'Не удалось разобрать JSON модуля: ' + ([string]$r.stdout).Substring(0, [Math]::Min(400, $r.stdout.Length))
                return $envelope
            }
            if ($envelope.result -and $envelope.result.error) {
                $envelope.error = [string]$envelope.result.error
                $envelope.ok = $false
            } else {
                $envelope.ok = $true
            }
        }
        elseif ($mod -eq 'legal') {
            $checkScript = Join-Path $Root 'modules\legal\check.ps1'
            if (-not (Test-Path -LiteralPath $checkScript)) { $envelope.error = 'Не найден файл legal/check.ps1'; return $envelope }
            if (-not $subject.inn -and -not $subject.query) {
                $envelope.error = 'Укажите ИНН или название контрагента'
                return $envelope
            }
            $tmpOut = Join-Path $Root 'out\_check_tmp'
            if (-not (Test-Path -LiteralPath $tmpOut)) { New-Item -ItemType Directory -Path $tmpOut -Force | Out-Null }
            # чистим только наши временные отчёты
            Get-ChildItem -LiteralPath $tmpOut -Filter '*.json' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            $args = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File', $checkScript, '-Json', '-Quiet', '-OutDir', $tmpOut)
            if ($subject.inn) { $args += @('-Inn', [string]($subject.inn -replace '[^0-9]', '')) }
            if ($subject.query) { $args += @('-Query', ([string]$subject.query -replace '"', '')) }
            $r = Invoke-ModuleProcess -FilePath $psExe -ArgList $args -TimeoutSec 240
            if ($r.timedOut) { $envelope.error = 'Превышено время ожидания проверки (240 с)'; return $envelope }
            # exit-код не надёжно читается через Start-Process с файловым перенаправлением —
            # успех определяется по созданию JSON-отчёта ниже.
            $report = Get-ChildItem -LiteralPath $tmpOut -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if (-not $report) { $envelope.error = 'Модуль legal не создал JSON-отчёт'; return $envelope }
            try {
                $envelope.result = (Get-Content -LiteralPath $report.FullName -Raw -Encoding UTF8 | ConvertFrom-Json)
                $envelope.ok = $true
            } catch {
                $envelope.error = 'Не удалось разобрать JSON-отчёт юридического модуля'
                return $envelope
            }
        }
        else {
            $envelope.error = 'Модуль ещё не включён в конверт: ' + $mod
        }
    } catch {
        $envelope.error = $_.Exception.Message
    }
    $sw.Stop()
    $envelope.elapsed_sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    return $envelope
}

# ---------------- ответы ----------------
function Get-ContentType([string]$Path) {
    switch -Regex ($Path) {
        '\.html$' { return 'text/html; charset=utf-8' }
        '\.png$'  { return 'image/png' }
        '\.svg$'  { return 'image/svg+xml' }
        '\.js$'   { return 'application/javascript; charset=utf-8' }
        '\.css$'  { return 'text/css; charset=utf-8' }
        '\.ico$'  { return 'image/vnd.microsoft.icon' }
        default   { return 'application/octet-stream' }
    }
}

function Send-Bytes([System.IO.Stream]$Stream, [int]$Status, [string]$ContentType, [byte[]]$Body, [hashtable]$Extra = @{}) {
    $statusLine = switch ($Status) {
        200 { '200 OK' }
        400 { '400 Bad Request' }
        403 { '403 Forbidden' }
        404 { '404 Not Found' }
        409 { '409 Conflict' }
        413 { '413 Payload Too Large' }
        415 { '415 Unsupported Media Type' }
        500 { '500 Internal Server Error' }
        default { '200 OK' }
    }
    $head = "HTTP/1.1 $statusLine`r`nContent-Type: $ContentType`r`nContent-Length: $($Body.Length)`r`nConnection: close`r`n"
    foreach ($k in $Extra.Keys) { $head += "${k}: $($Extra[$k])`r`n" }
    $head += "`r`n"
    $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    $Stream.Write($Body, 0, $Body.Length)
    $Stream.Flush()
}

function Send-Html([System.IO.Stream]$Stream, [string]$Body, [int]$Status = 200) {
    Send-Bytes $Stream $Status 'text/html; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($Body))
}

function Send-Text([System.IO.Stream]$Stream, [string]$Body, [string]$Type = 'text/plain; charset=utf-8', [int]$Status = 200) {
    Send-Bytes $Stream $Status $Type ([System.Text.Encoding]::UTF8.GetBytes($Body))
}

function Get-StaticBody([string]$RelativePath) {
    $p = Join-Path $PublicDir $RelativePath
    try {
        return [System.IO.File]::ReadAllBytes($p)
    } catch {
        return $null
    }
}

function Send-Static([System.IO.Stream]$Stream, [string]$RelativePath) {
    $body = Get-StaticBody $RelativePath
    if ($null -eq $body) {
        Send-Text $Stream '404 Not Found' 'text/html; charset=utf-8' 404
        return
    }
    $full = Join-Path $PublicDir $RelativePath
    Send-Bytes $Stream 200 (Get-ContentType $full) $body
}

function Send-ServeFileOr404([System.IO.Stream]$Stream, [string]$RelativePath) {
    $body = Get-StaticBody $RelativePath
    if ($null -eq $body) { Send-Text $Stream 'Страница не найдена' 'text/html; charset=utf-8' 404; return }
    Send-Static $Stream $RelativePath
}

# ---------------- самообновление ----------------
# Источник истины версии — update.json в репозитории. hub читает его по raw-ссылке
# (общественный репо, без токена), сверяет с локальной $ScriptVersion, при необходимости
# скачивает архив, проверяет синтаксис, делает резервную копию программного кода
# и заменяет только программные файлы (секреты, данные, логи, out/ не трогаются).

$UpdateManifestUrl = 'https://raw.githubusercontent.com/Vladimir-png-creator/ANTIRISK-KOMPLEX/main/update.json'
$UpdateRepoUrl = 'https://github.com/Vladimir-png-creator/ANTIRISK-KOMPLEX/archive/refs/heads/main.zip'

function Get-LocalVersionParts([string]$v) {
    if ([string]::IsNullOrWhiteSpace($v)) { return ,(@(0,0,0)) }
    $core = ($v -split '-')[0]
    $parts = @()
    foreach ($p in ($core -split '\.')) {
        $digits = ($p -replace '\D', '')
        if ([string]::IsNullOrEmpty($digits)) { $parts += 0 } else { $parts += [int]$digits }
    }
    while ($parts.Count -lt 3) { $parts += 0 }
    return ,@($parts[0], $parts[1], $parts[2])
}

function Compare-Versions([string]$a, [string]$b) {
    $pa = Get-LocalVersionParts $a
    $pb = Get-LocalVersionParts $b
    for ($i = 0; $i -lt 3; $i++) {
        if ($pa[$i] -gt $pb[$i]) { return 1 }
        if ($pa[$i] -lt $pb[$i]) { return -1 }
    }
    return 0
}

function Get-UpdateManifest {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $r = Invoke-RestMethod -Uri $UpdateManifestUrl -TimeoutSec 15 -ErrorAction Stop
        if ($r -and $r.version) { return $r }
        return $null
    } catch {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Default } catch { }
        return $null
    }
}

function Get-UpdateStatus {
    $current = $ScriptVersion
    $manifest = Get-UpdateManifest
    $latest = $null; $available = $false; $error = $null
    if ($manifest) {
        $latest = [string]$manifest.version
        if ((Compare-Versions $current $latest) -lt 0) { $available = $true }
    } else {
        $error = 'Не удалось получить манифест обновления (нет сети или не удалось связаться с репозиторием).'
    }
    return [pscustomobject]@{
        ok = (-not $error)
        current = $current
        latest = $latest
        available = $available
        error = $error
        checkedAt = (Get-Date).ToString('o')
    }
}

function Get-ProgramFiles([string]$BundleRoot) {
    # файл и подфайлы комплекса — ТОЛЬКО программные, без секретов и данных
    $exclude = @('.git', 'out', 'node_modules', 'session-snapshot', '_backup-', 'update-check-', '_update')
    $secretRelPaths = @('modules/person/fedresurs_config.json', 'modules/legal/checko.conf', 'modules/legal/bank_checkup.conf', 'modules/person/fssp_cache.json')
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($file in (Get-ChildItem -LiteralPath $BundleRoot -Recurse -File -Force)) {
        $rel = $file.FullName.Substring($BundleRoot.Length).TrimStart('\', '/').Replace('\', '/')
        $top = ($rel -split '/')[0]
        if ($exclude -contains $top) { continue }
        if ($file.Name -match '^session-snapshot-.*\.md$') { continue }
        if ($file.Name -match '^hub-start\.log') { continue }
        if ($secretRelPaths -contains $rel) { continue }
        if ($file.Name -match '(fedresurs_config\.json|checko\.conf|bank_checkup\.conf|fssp_cache\.json|\.env|\.key$|\.pfx$|\.pem$)') { continue }
        $files.Add($rel)
    }
    return ,@($files)
}

function Invoke-AppUpdate {
    $manifest = Get-UpdateManifest
    if (-not $manifest) {
        return [pscustomobject]@{ ok = $false; step = 'manifest'; error = 'Не удалось получить манифест обновления. Проверьте подключение.' }
    }
    $current = $ScriptVersion
    $latest = [string]$manifest.version
    if ((Compare-Versions $current $latest) -ge 0) {
        return [pscustomobject]@{ ok = $true; skipped = $true; reason = 'up-to-date'; current = $current; latest = $latest; error = $null }
    }

    $downloadUrl = [string]$manifest.downloadUrl
    if (-not $downloadUrl) { $downloadUrl = $UpdateRepoUrl }

    $result = @{}
    $tempRoot = $null
    try {
        # скачивание архива
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('antirisk-update-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
        $zipPath = Join-Path $tempRoot 'bundle.zip'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $downloadUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 300 -ErrorAction Stop
        $result['step'] = 'download'

        # распаковка
        $extractDir = Join-Path $tempRoot 'extracted'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force -ErrorAction Stop
        $result['step'] = 'extract'

        # находим корневую папку архива
        $bundleDirs = @(Get-ChildItem -LiteralPath $extractDir -Directory)
        if (-not $bundleDirs -or $bundleDirs.Count -ne 1) {
            throw 'Архив не содержит ровно одну корневую папку'
        }
        $bundleRoot = $bundleDirs[0].FullName

        # проверка структуры архива
        $newHub = Join-Path $bundleRoot 'hub.ps1'
        if (-not (Test-Path -LiteralPath $newHub)) { throw 'Архив не содержит hub.ps1' }
        $publicIndex = Join-Path $bundleRoot 'public\index.html'
        if (-not (Test-Path -LiteralPath $publicIndex)) { throw 'Архив не содержит public\index.html' }
        $personCheck = Join-Path $bundleRoot 'modules\person\check.ps1'
        if (-not (Test-Path -LiteralPath $personCheck)) { throw 'Архив не содержит modules\person\check.ps1' }

        # проверка синтаксиса всех .ps1 в архиве
        $psFiles = Get-ChildItem -LiteralPath $bundleRoot -Recurse -Filter '*.ps1' -File
        foreach ($psFile in $psFiles) {
            $text = [System.IO.File]::ReadAllText($psFile.FullName, [System.Text.Encoding]::UTF8)
            $errors = $null
            [System.Management.Automation.PSParser]::Tokenize($text, [ref]$errors) | Out-Null
            if ($errors -and $errors.Count -gt 0) { throw "Синтаксическая ошибка в .ps1: $($psFile.FullName.Substring($bundleRoot.Length).TrimStart('\\','/'))" }
        }

        # проверка синтаксиса нового hub.ps1
        $hubText = [System.IO.File]::ReadAllText($newHub, [System.Text.Encoding]::UTF8)

        # версии должны совпадать
        $match = [regex]::Match($hubText, "`$ScriptVersion\s*=\s*'([^']+)'")
        $newVersion = if ($match.Success) { $match.Groups[1].Value } else { $null }
        if ($newVersion -ne $latest) { throw "Версия в hub.ps1 ('$newVersion') не совпадает с манифестом ('$latest')" }
        $result['step'] = 'validate'

        # резервная копия программных файлов
        $backupRoot = Join-Path $Root ('_backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
        $programFiles = Get-ProgramFiles $bundleRoot
        $backedUp = 0
        foreach ($rel in $programFiles) {
            $src = Join-Path $Root $rel
            if (Test-Path -LiteralPath $src) {
                $dst = Join-Path $backupRoot $rel
                $dstDir = Split-Path -Parent $dst
                if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
                Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force -ErrorAction Stop
                $backedUp++
            }
        }
        $result['step'] = 'backup'
        $result['backup'] = $backupRoot
        $result['backedUp'] = $backedUp

        # применение обновления
        $replaced = 0
        foreach ($rel in $programFiles) {
            $src = Join-Path $bundleRoot $rel
            $dst = Join-Path $Root $rel
            $dstDir = Split-Path -Parent $dst
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force -ErrorAction Stop
            $replaced++
        }
        $result['step'] = 'apply'
        $result['replaced'] = $replaced

        Stop-ChildModules
        return [pscustomobject]@{
            ok = $true
            current = $current
            latest = $latest
            backup = $backupRoot
            backedUp = $backedUp
            replaced = $replaced
            error = $null
        }
    } catch {
        return [pscustomobject]@{
            ok = $false
            step = $result['step']
            error = $_.Exception.Message
            current = $current
            latest = $latest
        }
    } finally {
        try { if ($tempRoot -and (Test-Path -LiteralPath $tempRoot)) { Remove-Item -Recurse -Force -LiteralPath $tempRoot -ErrorAction SilentlyContinue } } catch { }
    }
}

# ---------------- остановка дочерних процессов ----------------
function Stop-ChildModules {
    # гасим модули, запущенные хабом: /exit и обновление должны дождаться перезапуска
    foreach ($key in @($script:ChildProcesses.Keys)) {
        try {
            $p = $script:ChildProcesses[$key]
            if ($null -ne $p -and -not $p.HasExited) { $p.Kill() }
        } catch { }
    }
    $script:ChildProcesses.Clear()
}
# ---------------- роутинг ----------------
function Handle-Request([System.Net.Sockets.TcpClient]$Client) {
    $stream = $Client.GetStream()
    try {
        # таймаут чтения: зависшее соединение не должно блокировать хаб навсегда.
        # 15 с на чтение заголовков/тела; для POST настройки/обновления этого достаточно.
        try { $stream.ReadTimeout = 15000 } catch { }
        # прочитать запрос байт-в-байт: StreamReader заранее съедает тело в буфер и ждёт его из сокета — дедлок
        $rawTemp = New-Object byte[] 4096
        $head = New-Object System.Collections.Generic.List[byte]
        $headerEnd = -1
        while ($headerEnd -lt 0) {
            $n = $stream.Read($rawTemp, 0, $rawTemp.Length)
            if ($n -le 0) { break }
            for ($i = 0; $i -lt $n; $i++) { $head.Add([byte]$rawTemp[$i]) }
            $peek = [System.Text.Encoding]::ASCII.GetString($head.ToArray())
            $idx = $peek.IndexOf("`r`n`r`n")
            if ($idx -ge 0) { $headerEnd = $idx + 4; break }
            if ($head.Count -gt 65536) { break }
        }
        if ($headerEnd -lt 0) { Send-Text $stream 'Bad Request' 'text/plain; charset=utf-8' 400; return }
        $allBytes = $head.ToArray()
        $headText = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd - 4)
        $lines = $headText -split "`r`n"
        $firstLine = $lines[0]
        $contentLength = 0
        $reqHost = ''; $reqOrigin = ''; $reqSecFetchSite = ''; $reqContentType = ''
        foreach ($line in $lines) {
            if ($line -match '^\s*Content-Length\s*:\s*(\d+)') { $contentLength = [int]$Matches[1] }
            elseif ($line -match '^\s*Host\s*:\s*(.+?)\s*$') { $reqHost = $Matches[1] }
            elseif ($line -match '^\s*Origin\s*:\s*(.+?)\s*$') { $reqOrigin = $Matches[1] }
            elseif ($line -match '^\s*Sec-Fetch-Site\s*:\s*(.+?)\s*$') { $reqSecFetchSite = $Matches[1] }
            elseif ($line -match '^\s*Content-Type\s*:\s*(.+?)\s*$') { $reqContentType = $Matches[1] }
        }
        # ограничение размера тела: настройки и обновления крошечные, 1 МБ с запасом
        if ($contentLength -gt 1048576) { Send-Text $stream 'Payload Too Large' 'text/plain; charset=utf-8' 413; return }
        $bodyBytes = New-Object System.Collections.Generic.List[byte]
        for ($i = $headerEnd; $i -lt $allBytes.Length; $i++) { $bodyBytes.Add([byte]$allBytes[$i]) }
        while ($bodyBytes.Count -lt $contentLength) {
            $n = $stream.Read($rawTemp, 0, [Math]::Min($rawTemp.Length, $contentLength - $bodyBytes.Count))
            if ($n -le 0) { break }
            for ($i = 0; $i -lt $n; $i++) { $bodyBytes.Add([byte]$rawTemp[$i]) }
        }
        $body = if ($bodyBytes.Count -gt 0) { [System.Text.Encoding]::UTF8.GetString($bodyBytes.ToArray(), 0, $bodyBytes.Count) } else { '' }

        if ([string]::IsNullOrEmpty($firstLine)) { Send-Text $stream 'Bad Request' -Status 400; return }

        # разобрать: GET /path HTTP/1.1
        $parts = ($firstLine -split ' ')
        if ($parts.Count -lt 2) { Send-Text $stream 'Bad Request' -Status 400; return }
        $method = $parts[0]
        $rawPath = $parts[1]

        $pathOnly = $rawPath
        $query = ''
        $qIdx = $rawPath.IndexOf('?')
        if ($qIdx -ge 0) { $pathOnly = $rawPath.Substring(0, $qIdx); $query = $rawPath.Substring($qIdx + 1) }
        $pathOnly = [System.Uri]::UnescapeDataString($pathOnly)

        # защита state-changing и запускающих ручек от cross-site (CSRF / DNS rebinding)
        $isStateChange = $false
        if ($method -eq 'POST' -and ($pathOnly -eq '/api/settings' -or $pathOnly -eq '/api/update')) { $isStateChange = $true }
        if ($method -eq 'GET' -and ($pathOnly -eq '/exit' -or $pathOnly -eq '/api/check' -or $pathOnly -eq '/ensure')) { $isStateChange = $true }
        if ($isStateChange -and -not (Test-SameOriginRequest -HostHeader $reqHost -Origin $reqOrigin -SecFetchSite $reqSecFetchSite -Port $activePort)) {
            Send-Text $stream 'Forbidden' 'text/plain; charset=utf-8' 403
            return
        }
        # POST-ручки настроек и обновления: только JSON
        if ($method -eq 'POST' -and ($pathOnly -eq '/api/settings' -or $pathOnly -eq '/api/update')) {
            if ($reqContentType -notmatch 'application/json') {
                Send-Text $stream 'Expected Content-Type: application/json' 'text/plain; charset=utf-8' 415
                return
            }
        }

        if ($method -eq 'GET' -and $pathOnly -eq '/settings') {
            Send-ServeFileOr404 $stream 'settings.html'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/api/settings') {
            $status = Get-SettingsStatus
            $json = ConvertTo-Json -InputObject $status -Depth 5 -Compress
            Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            return
        }
        if ($method -eq 'POST' -and $pathOnly -eq '/api/settings') {
            try {
                $parsed = ConvertFrom-Json -InputObject $body -ErrorAction Stop
            } catch {
                Send-Text $stream 'Неверный JSON' 'text/plain; charset=utf-8' 400; return
            }
            $result = Save-Settings -Body $parsed
            $json = ConvertTo-Json -InputObject $result -Depth 4 -Compress
            Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            return
        }
        if ($method -eq 'GET' -and ($pathOnly -eq '/' -or $pathOnly -eq '/index.html')) {
            Send-ServeFileOr404 $stream 'index.html'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/full') {
            Send-ServeFileOr404 $stream 'full.html'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/module') {
            Send-ServeFileOr404 $stream 'module.html'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/history') {
            Send-ServeFileOr404 $stream 'history.html'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/api/update') {
            $status = Get-UpdateStatus
            $json = ConvertTo-Json -InputObject $status -Depth 5 -Compress
            Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            return
        }
        if ($method -eq 'POST' -and $pathOnly -eq '/api/update') {
            # только одно обновление в одно время
            if ($script:UpdateInProgress) { Send-Text $stream 'Обновление уже выполняется' 'text/plain; charset=utf-8' 409; return }
            $script:UpdateInProgress = $true
            try {
                $result = Invoke-AppUpdate
                $json = ConvertTo-Json -InputObject $result -Depth 6 -Compress
                Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            } finally {
                $script:UpdateInProgress = $false
            }
            return
        }        if ($method -eq 'GET' -and $pathOnly -eq '/update') {
            Send-ServeFileOr404 $stream 'update.html'; return
        }        if ($method -eq 'GET' -and ($pathOnly -eq '/favicon.png' -or $pathOnly -eq '/favicon.ico')) {
            Send-ServeFileOr404 $stream 'assets/favicon.png'; return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/api/check') {
            # mod=person|legal; person: inn|fio&birth; legal: inn|query
            $mod = ''
            $inn = ''; $fio = ''; $birth = ''; $checkQuery = ''
            foreach ($kv in ($query -split '&')) {
                $kk = $kv.Split('=', 2)
                if ($kk.Count -eq 2) {
                    $k = [System.Uri]::UnescapeDataString($kk[0])
                    $v = [System.Uri]::UnescapeDataString($kk[1])
                    switch ($k) {
                        'mod' { $mod = $v }
                        'inn' { $inn = $v }
                        'fio' { $fio = $v }
                        'birth' { $birth = $v }
                        'query' { $checkQuery = $v }
                    }
                }
            }
            $subject = @{}
            if ($inn) { $subject['inn'] = $inn }
            if ($fio) { $subject['fio'] = $fio }
            if ($birth) { $subject['birth'] = $birth }
            if ($checkQuery) { $subject['query'] = $checkQuery }
            $envelope = Invoke-ModuleCheck -mod $mod -subject $subject
            $json = ConvertTo-Json -InputObject $envelope -Depth 12 -Compress
            Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/ensure') {
            # mod=person|legal|bank
            $mod = ''
            foreach ($kv in ($query -split '&')) {
                $kk = $kv.Split('=')
                if ($kk.Count -eq 2 -and $kk[0] -eq 'mod') { $mod = $kk[1] }
            }
            $mod = [System.Uri]::UnescapeDataString($mod)
            $result = Ensure-Module $mod
            $json = ConvertTo-Json -InputObject $result -Depth 4 -Compress
            Send-Bytes $stream 200 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
            return
        }
        if ($method -eq 'GET' -and $pathOnly -eq '/exit') {
            Stop-ChildModules
            Send-Text $stream '<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>АНТИРИСК — остановка</title><style>body{font-family:Segoe UI,sans-serif;background:#0d2136;color:#e8eef5;display:flex;justify-content:center;align-items:center;min-height:100vh;margin:0}div{text-align:center}h1{font-size:28px;margin:0 0 8px}p{color:#9cc3ea}</style></head><body><div><h1>Работа остановлена</h1><p>Закройте эту вкладку.</p></div></body></html>' 'text/html; charset=utf-8'
            $script:Stop = $true
            return
        }

        Send-Text $stream '404 Not Found' 'text/html; charset=utf-8' 404
    } catch {
        try { Send-Text $stream '500 Internal Server Error' 'text/html; charset=utf-8' 500 } catch { }
    } finally {
        try { $stream.Close() } catch { }
        try { $Client.Close() } catch { }
    }
}

# ---------------- запуск сервера ----------------
$listener = $null
try {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $activePort)
    $listener.Start()
} catch {
    Write-Host 'Не удалось занять порт' -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

$url = "http://127.0.0.1:$activePort/"
$script:Stop = $false

Write-Host ''
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host '   АНТИРИСК - Комплексная проверка контрагента' -ForegroundColor White
Write-Host ('   версия ' + $ScriptVersion) -ForegroundColor DarkGray
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host ''
Write-Host ('   Адрес: ' + $url) -ForegroundColor Cyan
Write-Host ('   Стартовая страница: ' + $url) -ForegroundColor DarkGray
Write-Host ('   Мастер: ' + ($url + 'full')) -ForegroundColor DarkGray
Write-Host ''
Write-Host '   Модули запускаются по требованию: человек (8787), юрлицо (8801), выписка (8090).' -ForegroundColor DarkGray
Write-Host '   Чтобы закрыть программу - закройте это окно или нажмите /exit в браузере.' -ForegroundColor DarkGray
Write-Host ''

if (-not $NoBrowser) {
    try { Start-Process $url | Out-Null } catch { Write-Host "  Откройте адрес вручную: $url" -ForegroundColor Yellow }
}

while (-not $script:Stop) {
    $client = $null
    try {
        $client = $listener.AcceptTcpClient()
    } catch {
        if ($script:Stop) { break }
        continue
    }
    try {
        Handle-Request $client
    } catch { }
}

try { $listener.Stop() } catch { }
Write-Host '  Остановлено.' -ForegroundColor DarkGray
