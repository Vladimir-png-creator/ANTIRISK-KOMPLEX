# -*- coding: utf-8 -*-
# Веб-визард «АнтиРиск»: пошаговая проверка контрагента.
# Запуск: powershell -ExecutionPolicy Bypass -File server.ps1 -Port 8090

param(
    [int]$Port = 8090,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $script:AppRoot

. (Join-Path $script:AppRoot 'lib/common.ps1')
. (Join-Path $script:AppRoot 'lib/store.ps1')
. (Join-Path $script:AppRoot 'lib/scoring.ps1')
. (Join-Path $script:AppRoot 'lib/egrul.ps1')
. (Join-Path $script:AppRoot 'lib/statement_parser.ps1')
. (Join-Path $script:AppRoot 'lib/multipart.ps1')
. (Join-Path $script:AppRoot 'lib/sources.ps1')
. (Join-Path $script:AppRoot 'lib/fallback_sources.ps1')
. (Join-Path $script:AppRoot 'lib/stage_le.ps1')
. (Join-Path $script:AppRoot 'lib/person_sources.ps1')
. (Join-Path $script:AppRoot 'lib/stage_person.ps1')
. (Join-Path $script:AppRoot 'lib/stage_statement.ps1')
. (Join-Path $script:AppRoot 'lib/stage_statement_indicators.ps1')
. (Join-Path $script:AppRoot 'lib/verdict.ps1')
. (Join-Path $script:AppRoot 'lib/pipeline.ps1')
. (Join-Path $script:AppRoot 'lib/report.ps1')
. (Join-Path $script:AppRoot 'lib/pdf.ps1')
. (Join-Path $script:AppRoot 'web/ui.ps1')
. (Join-Path $script:AppRoot 'web/pages.ps1')

Initialize-Store
# автоочистка журнала при запуске: записи старше срока хранения удаляются
try { [void](Remove-OldChecks) } catch { }

# ---------- шаг «Уточнение данных»: незавершённые проверки ----------
# Пока пользователь не ввёл даты рождения руководителя/учредителей, состояние
# проверки (найденная организация и разобранная выписка) держим в памяти
# процесса под случайным токеном. Записи старше часа зачищаются.
$script:PendingChecks = @{}

function Save-PendingCheck {
    param([string]$Inn, $Resolved, $Statement)
    $old = @()
    foreach ($k in @($script:PendingChecks.Keys)) {
        $it = $script:PendingChecks[$k]
        if ($null -eq $it -or $null -eq $it.created -or ((Get-Date) - $it.created).TotalMinutes -gt 60) { $old += $k }
    }
    foreach ($k in $old) { $script:PendingChecks.Remove($k) }
    $token = [guid]::NewGuid().ToString('N')
    $script:PendingChecks[$token] = @{ inn = $Inn; resolved = $Resolved; statement = $Statement; created = (Get-Date) }
    return $token
}

function Get-PendingCheck {
    param([string]$Token)
    if ($Token -and $script:PendingChecks.ContainsKey($Token)) { return $script:PendingChecks[$Token] }
    return $null
}

function Remove-PendingCheck {
    param([string]$Token)
    if ($Token -and $script:PendingChecks.ContainsKey($Token)) { $script:PendingChecks.Remove($Token) }
}

# Автоподбор свободного порта: если 8090 занят (например, запущен «Анализ
# банковской выписки» со своим сервером на 8090), пробуем следующие порты
# 8091, 8092, … до 8109 и запускаемся на первом свободном.
$requestedPort = $Port
$listener = $null
$portError = $null
for ($cand = $Port; $cand -lt ($Port + 20); $cand++) {
    $tryListener = New-Object System.Net.HttpListener
    $tryListener.Prefixes.Add("http://localhost:$cand/")
    try {
        $tryListener.Start()
        $listener = $tryListener
        $Port = $cand
        break
    }
    catch {
        $portError = $_.Exception.Message
        try { $tryListener.Close() } catch { }
    }
}
if ($null -eq $listener) {
    throw ('Не удалось запустить сервер: порты ' + $requestedPort + '–' + ($requestedPort + 19) + ' заняты. ' + $portError)
}

$prefix = "http://localhost:$Port/"
$url = $prefix
Write-Host ""
Write-Host "  АНТИРИСК — веб-визард запущен" -ForegroundColor Cyan
if ($Port -ne $requestedPort) {
    Write-Host ("  Порт $requestedPort занят — используется $Port") -ForegroundColor Yellow
}
Write-Host "  Откройте в браузере: $url" -ForegroundColor Green
Write-Host "  Завершить работу — кнопка «Завершить работу» на стартовой странице или Ctrl+C" -ForegroundColor DarkGray
Write-Host ""

if (-not $NoBrowser) {
    try { Start-Process $url } catch { }
}

function Send-Response {
    param($Context, [string]$Body, [int]$Status = 200, [string]$ContentType = 'text/html; charset=utf-8')
    try {
        $Context.Response.StatusCode = $Status
        $Context.Response.ContentType = $ContentType
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $Context.Response.ContentLength64 = $bytes.Length
        $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $Context.Response.Close()
    } catch {
        # ответ уже отправлен или соединение закрыто — не роняем сервер
        try { $Context.Response.Abort() } catch { }
    }
}

function Send-Redirect {
    param($Context, [string]$Location)
    try {
        $Context.Response.StatusCode = 303
        $Context.Response.AddHeader('Location', $Location)
        $Context.Response.Close()
    } catch {
        try { $Context.Response.Abort() } catch { }
    }
}

function Test-SameOriginRequest {
    param($Request, [int]$Port)
    # Принимаем только запросы своего origin (защита от CSRF/DNS rebinding):
    # Host, Origin и Sec-Fetch-Site должны указывать на localhost этого сервера.
    $allowed = @("localhost:$Port", "127.0.0.1:$Port")
    $hostH = [string]$Request.Headers['Host']
    if ($hostH) {
        if ($allowed -notcontains $hostH.ToLowerInvariant()) { return $false }
    }
    $origin = [string]$Request.Headers['Origin']
    if ($origin) {
        $ok = $false
        foreach ($a in $allowed) { if ($origin.ToLowerInvariant() -eq ('http://' + $a)) { $ok = $true; break } }
        if (-not $ok) { return $false }
    }
    $fs = [string]$Request.Headers['Sec-Fetch-Site']
    if ($fs) {
        $fs = $fs.ToLowerInvariant()
        if ($fs -ne 'same-origin' -and $fs -ne 'none') { return $false }
    }
    return $true
}

function ConvertFrom-FormBody {
    param([string]$Body)
    return (ConvertFrom-UrlEncoded $Body)
}


function Invoke-UpdateCheck {
    # Сверка с последним релизом GitHub (как «Проверка обновлений» в АНТИРИСК ДЛЯ РАБОТЫ):
    # читаем /releases/latest и сравниваем версию тега с текущей версией платформы.
    $out = @{ ok = $false; available = $false; current = [string]$script:AppVersion; version = ''; tag = ''; url = ''; published = ''; error = '' }
    try {
        $req = [System.Net.HttpWebRequest]::Create([string]$script:UpdateApiUrl)
        $req.Method = 'GET'
        $req.Timeout = 12000
        $req.UserAgent = 'AntiriskKompleks/' + [string]$script:AppVersion
        $req.Accept = 'application/vnd.github+json'
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $txt = $sr.ReadToEnd()
            $sr.Close()
        } finally { $resp.Close() }
        $j = $txt | ConvertFrom-Json
        $tag = [string]$j.tag_name
        if ([string]::IsNullOrWhiteSpace($tag)) { $out.error = 'в ответе GitHub нет tag_name'; return $out }
        $ver = $tag
        if ($ver -match '^v') { $ver = $ver.Substring(1) }
        $out.tag = $tag
        $out.version = $ver
        $out.url = [string]$j.html_url
        $out.published = [string]$j.published_at
        $c = $null; $r = $null
        try { $c = [version]([string]$script:AppVersion) } catch { }
        try { $r = [version]$ver } catch { }
        $out.available = ($null -ne $c -and $null -ne $r -and $r -gt $c)
        $out.ok = $true
    } catch {
        $out.error = $_.Exception.Message
    }
    return $out
}

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $request = $context.Request
        $path = $request.Url.AbsolutePath
        $method = $request.HttpMethod

        try {
            $bodyBytes = $null
            $bodyText = ''
            if ($method -eq 'POST' -and $request.HasEntityBody) {
                # Файл выписки может быть XLSX (бинарный) — читаем тело как байты.
                $ms = New-Object System.IO.MemoryStream
                $request.InputStream.CopyTo($ms)
                $bodyBytes = $ms.ToArray()
                $ms.Dispose()
                if ($request.ContentType -and $request.ContentType -notmatch 'multipart') {
                    $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
                }
            }

            # ---------- маршруты ----------
            if ($path -eq '/' -or $path -eq '/index.html') {
                if ($method -eq 'POST') {
                    $form = @{}
                    $uploadedFile = $null

                    $ct = [string]$request.ContentType
                    if ($ct -match 'multipart/form-data') {
                        $mp = Read-MultipartForm -Bytes $bodyBytes -ContentType $ct
                        $form = $mp.fields
                        if ($null -ne $mp.file) { $uploadedFile = $mp.file }
                    } else {
                        $form = ConvertFrom-FormBody $bodyText
                    }

                    $inn = ([string]$form['inn']).Trim()
                    $withStmt = ($form['withStatement'] -eq 'on' -or $form['withStatement'] -eq '1')

                    if (-not (Test-InnChecksum $inn)) {
                        Send-Response -Context $context -Body (Build-HomePage -Error 'ИНН некорректен: не прошла контрольная сумма. Проверьте, что введено 10 или 12 цифр.')
                        continue
                    }

                    # ---- загруженная выписка ----
                    $stmtObject = $null

                    # выписка, разобранная в браузере (pdf.js + ba-core.js старой программы)
                    $stmtJson = [string]$form['statementJson']
                    if (-not [string]::IsNullOrWhiteSpace($stmtJson)) {
                        try {
                            $stmtObject = ConvertTo-HashtableDeep ($stmtJson | ConvertFrom-Json)
                        } catch { $stmtObject = $null }
                        if ($null -ne $stmtObject) {
                            $stmtObject['innMismatch'] = $false
                            if ($stmtObject.inn -and $stmtObject.inn -ne $inn) { $stmtObject['innMismatch'] = $true }
                            $withStmt = $true
                        }
                    }
                    if ($null -ne $uploadedFile -and $uploadedFile.bytes.Length -eq 0) {
                        Send-Response -Context $context -Body (Build-HomePage -Error ('Файл выписки пустой: ' + $uploadedFile.fileName + '. Приложите CSV или XLSX с операциями.'))
                        continue
                    }
                    if ($null -eq $stmtObject -and $null -ne $uploadedFile -and $uploadedFile.bytes.Length -gt 0) {
                        $parsed = ConvertFrom-StatementFile -Bytes $uploadedFile.bytes -FileName $uploadedFile.fileName
                        if (-not $parsed.ok) {
                            Send-Response -Context $context -Body (Build-HomePage -Error ('Выписка не разобрана: ' + $parsed.reason))
                            continue
                        }
                        $stmtObject = $parsed.statement
                        # если ИНН в файле не совпадает с введённым — это надо показать в вердикте
                        $stmtObject['innMismatch'] = $false
                        if ($stmtObject.inn -and $stmtObject.inn -ne $inn) {
                            $stmtObject['innMismatch'] = $true
                        }
                        $withStmt = $true
                    }

                    # ---- шаг «Уточнение данных»: организация → ЕИО / учредители ----
                    # Если у руководителя или учредителей нет даты рождения —
                    # спрашиваем её (страница «Уточнение данных»), затем проверка
                    # продолжается по POST /persons. Если все даты известны —
                    # проверка идёт сразу, без лишнего шага.
                    $preResolved = $null
                    $askBirth = $false
                    $personsPreview = @()
                    try {
                        $preResolved = Get-SubjectCompany -Inn $inn -Options @{}
                        if ($null -ne $preResolved -and $preResolved.status -eq 'ok' -and $null -ne $preResolved.company) {
                            $preCompany = Add-CompanyDefaults $preResolved.company
                            $personsPreview = Get-CompanyPersonsList -Company $preCompany
                            foreach ($pp in @($personsPreview)) {
                                if ($null -ne $pp -and (-not $pp.birthKnown)) { $askBirth = $true }
                            }
                        }
                    } catch { $preResolved = $null; $askBirth = $false }

                    if ($askBirth) {
                        $token = Save-PendingCheck -Inn $inn -Resolved $preResolved -Statement $stmtObject
                        $subjName = ''
                        $sSubj = $preResolved.company
                        if ($null -ne $sSubj) {
                            $subjName = [string](Get-Prop $sSubj 'shortName')
                            if (-not $subjName) { $subjName = [string](Get-Prop $sSubj 'name') }
                        }
                        Send-Response -Context $context -Body (Build-PersonsFormPage -Token $token -Inn $inn -SubjectName $subjName -Persons $personsPreview -WithStatement ($null -ne $stmtObject))
                        continue
                    }

                    $opts = @{}
                    $opts['liveCrossCheck'] = $true
                    if ($null -ne $preResolved -and $preResolved -is [System.Collections.IDictionary]) { $opts['preResolved'] = $preResolved }
                    $r = Invoke-FullCheck -Inn $inn -WithStatement $withStmt -StatementObject $stmtObject -Options $opts
                    if (-not $r.ok) {
                        Send-Response -Context $context -Body (Build-HomePage -Error $r.error)
                        continue
                    }
                    Send-Redirect -Context $context -Location ("/check?id=" + $r.check.checkId)
                    continue
                }
                Send-Response -Context $context -Body (Build-HomePage)
                continue
            }

            # ---- «Уточнение данных»: пользователь ввёл даты рождения (или пропустил) ----
            if ($path -eq '/persons' -and $method -eq 'POST') {
                $form = ConvertFrom-FormBody $bodyText
                $token = [string]$form['token']
                $pending = Get-PendingCheck -Token $token
                if ($null -eq $pending) {
                    Send-Response -Context $context -Body (Build-HomePage -Error 'Сессия уточнения данных устарела. Введите ИНН и повторите проверку.')
                    continue
                }
                $inn = [string]$pending.inn
                $skip = ($form['skip'] -eq '1' -or $form['skip'] -eq 'on')
                $birthDates = @{}
                if (-not $skip) {
                    foreach ($fk in @($form.Keys)) {
                        if ($fk -match '^birth_(\d+)$') {
                            $idx = [int]$Matches[1]
                            $raw = [string]$form[$fk]
                            $pkey = [string]$form[('pkey_' + $idx)]
                            if (-not $pkey -or [string]::IsNullOrWhiteSpace($raw)) { continue }
                            $dt = ConvertTo-DateOrNull $raw
                            if ($null -ne $dt) { $birthDates[$pkey] = $dt.ToString('yyyy-MM-dd') }
                        }
                    }
                }
                Remove-PendingCheck -Token $token
                $opts = @{}
                $opts['liveCrossCheck'] = $true
                if ($pending.resolved -is [System.Collections.IDictionary]) { $opts['preResolved'] = $pending.resolved }
                if ($birthDates.Count -gt 0) { $opts['birthDates'] = $birthDates }
                $r = Invoke-FullCheck -Inn $inn -WithStatement ($null -ne $pending.statement) -StatementObject $pending.statement -Options $opts
                if (-not $r.ok) {
                    Send-Response -Context $context -Body (Build-HomePage -Error $r.error)
                    continue
                }
                Send-Redirect -Context $context -Location ("/check?id=" + $r.check.checkId)
                continue
            }

            # ---- перепроверка лица с указанной датой рождения (со страницы результата) ----
            if ($path -eq '/recheck' -and $method -eq 'POST') {
                $form = ConvertFrom-FormBody $bodyText
                $inn = ([string]$form['inn']).Trim()
                $pkey = [string]$form['personId']
                $bd = ConvertTo-DateOrNull ([string]$form['birthDate'])
                if (-not (Test-InnChecksum $inn)) {
                    Send-Response -Context $context -Body (Build-HomePage -Error 'ИНН некорректен: не прошла контрольная сумма.')
                    continue
                }
                $opts = @{}
                $opts['liveCrossCheck'] = $true
                if ($null -ne $bd -and $pkey) {
                    $opts['birthDates'] = @{}
                    $opts['birthDates'][$pkey] = $bd.ToString('yyyy-MM-dd')
                }
                $r = Invoke-FullCheck -Inn $inn -WithStatement $false -Options $opts
                if (-not $r.ok) {
                    Send-Response -Context $context -Body (Build-HomePage -Error $r.error)
                    continue
                }
                Send-Redirect -Context $context -Location ("/check?id=" + $r.check.checkId)
                continue
            }

            if ($path -eq '/check' -and $method -eq 'POST') {
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                Send-Redirect -Context $context -Location ("/check?id=" + [string]$q['id'])
                continue
            }

            if ($path -eq '/check' -and $method -eq 'GET') {
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                $id = [string]$q['id']
                $chk = Get-Check $id
                if ($null -eq $chk) { Send-Response -Context $context -Body (Build-NotFoundPage) -Status 404; continue }
                Send-Response -Context $context -Body (Build-CheckPage -Check $chk)
                continue
            }

            if ($path -eq '/report' -and $method -eq 'GET') {
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                $id = [string]$q['id']
                $chk = Get-Check $id
                if ($null -eq $chk -or $null -eq $chk.verdict) { Send-Response -Context $context -Body (Build-NotFoundPage) -Status 404; continue }
                $html = Build-ReportHtml -Verdict $chk.verdict -Check $chk
                Send-Response -Context $context -Body $html
                continue
            }

            if ($path -eq '/report.json' -and $method -eq 'GET') {
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                $chk = Get-Check ([string]$q['id'])
                if ($null -eq $chk) { Send-Response -Context $context -Body '{}' -Status 404 -ContentType 'application/json'; continue }
                $json = $chk.verdict | ConvertTo-Json -Depth 14
                Send-Response -Context $context -Body $json -ContentType 'application/json; charset=utf-8'
                continue
            }

            if ($path -eq '/report.pdf' -and $method -eq 'GET') {
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                $chk = Get-Check ([string]$q['id'])
                if ($null -eq $chk -or $null -eq $chk.verdict) { Send-Response -Context $context -Body 'not found' -Status 404; continue }
                $paths = Save-Report -Verdict $chk.verdict -Check $chk
                $pdfPath = [System.IO.Path]::ChangeExtension($paths.html, '.pdf')
                $res = Save-HtmlToPdf -HtmlPath $paths.html -PdfPath $pdfPath
                if ($res.ok) {
                    $bytes = [System.IO.File]::ReadAllBytes($pdfPath)
                    $context.Response.StatusCode = 200
                    $context.Response.ContentType = 'application/pdf'
                    # Имя скачиваемого файла: ANTIRISK_ООО (НАЗВАНИЕ). ДД.ММ.ГГГГ.pdf;
                    # кириллица передаётся по RFC 5987 (filename*), ASCII-имя — запасное.
                    $pdfFileName = Get-ReportPdfFileName -Verdict $chk.verdict -Check $chk
                    $pdfFileNameEnc = [System.Uri]::EscapeDataString($pdfFileName).Replace('(', '%28').Replace(')', '%29').Replace("'", '%27')
                    $context.Response.AddHeader('Content-Disposition', ("attachment; filename=`"antirisk-" + $chk.inn + ".pdf`"; filename*=UTF-8''" + $pdfFileNameEnc))
                    $context.Response.ContentLength64 = $bytes.Length
                    $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $context.Response.Close()
                    continue
                }
                Send-Response -Context $context -Body (Build-ErrorPage ('PDF не сформирован: ' + $res.reason + '. Открою HTML-версию.')) -Status 200
                continue
            }

            if ($path -eq '/history' -and $method -eq 'GET') {
                $notice = ''
                $q = ConvertFrom-UrlEncoded ($request.Url.Query.TrimStart('?'))
                $cl = 0
                if ($q.ContainsKey('cleared') -and [int]::TryParse([string]$q['cleared'], [ref]$cl)) {
                    $notice = ('Журнал очищен: удалено записей — ' + $cl + '.')
                }
                Send-Response -Context $context -Body (Build-HistoryPage -Notice $notice)
                continue
            }

            if ($path -eq '/history/clear' -and $method -eq 'POST') {
                if (-not (Test-SameOriginRequest -Request $request -Port $Port)) {
                    Send-Response -Context $context -Body (Build-ErrorPage 'Запрос отклонён: недопустимый источник.') -Status 403
                    continue
                }
                $removedCount = Clear-Checks
                Send-Redirect -Context $context -Location ('/history?cleared=' + $removedCount)
                continue
            }

            if ($path -eq '/settings' -and $method -eq 'GET') {
                Send-Response -Context $context -Body (Build-SettingsPage)
                continue
            }

            if ($path -eq '/settings' -and $method -eq 'POST') {
                $form = ConvertFrom-FormBody $bodyText
                $s = Get-Settings
                if ($null -eq $s.keys) { $s['keys'] = @{} }
                $s.keys['aggregator'] = ([string]$form['aggregator']).Trim()
                $s.keys['fedresurs'] = ([string]$form['fedresurs']).Trim()
                $s.keys['aml'] = ([string]$form['aml']).Trim()
                $s.keys['checko'] = ([string]$form['checko']).Trim()
                $s.keys['bankCheckupEmail'] = ([string]$form['bankCheckupEmail']).Trim()
                $s.keys['bankCheckupPassword'] = [string]$form['bankCheckupPassword']
                Save-Settings $s
                Send-Response -Context $context -Body (Build-SettingsPage -Saved $true)
                continue
            }

            if ($path -eq '/update' -and $method -eq 'GET') {
                Send-Response -Context $context -Body (Build-UpdatePage)
                continue
            }

            if ($path -eq '/update' -and $method -eq 'POST') {
                $chk = Invoke-UpdateCheck
                Send-Response -Context $context -Body (Build-UpdatePage -Check $chk)
                continue
            }

            if ($path -eq '/js/ba-core.js' -or $path -eq '/js/pdfjs/pdf.min.mjs' -or $path -eq '/js/pdfjs/pdf.worker.min.mjs') {
                $staticName = $path.Substring(4)
                $staticPath = Join-Path (Join-Path $script:AppRoot 'web\js') ($staticName -replace '/', '\')
                if (Test-Path -LiteralPath $staticPath) {
                    $staticBody = [System.IO.File]::ReadAllText($staticPath, [System.Text.Encoding]::UTF8)
                    Send-Response -Context $context -Body $staticBody -ContentType 'text/javascript; charset=utf-8'
                    continue
                }
                Send-Response -Context $context -Body 'not found' -Status 404
                continue
            }

            if ($path -eq '/static/style.css') {
                Send-Response -Context $context -Body (Get-Css) -ContentType 'text/css; charset=utf-8'
                continue
            }

            if ($path -eq '/exit' -and $method -eq 'GET') {
                if (-not (Test-SameOriginRequest -Request $request -Port $Port)) {
                    Send-Response -Context $context -Body 'Forbidden' -Status 403 -ContentType 'text/plain; charset=utf-8'
                    continue
                }
                Send-Response -Context $context -Body (Build-ExitPage)
                break
            }

            Send-Response -Context $context -Body (Build-NotFoundPage) -Status 404
        }
        catch {
            $msg = $_.Exception.Message
            Send-Response -Context $context -Body (Build-ErrorPage $msg) -Status 500
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
    Write-Host "Сервер остановлен."
}
