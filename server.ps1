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
. (Join-Path $script:AppRoot 'lib/stage_le.ps1')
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

$listener = New-Object System.Net.HttpListener
$prefix = "http://localhost:$Port/"
$listener.Prefixes.Add($prefix)
$listener.Start()

$url = $prefix
Write-Host ""
Write-Host "  АНТИРИСК — веб-визард запущен" -ForegroundColor Cyan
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

                    $r = Invoke-FullCheck -Inn $inn -WithStatement $withStmt -StatementObject $stmtObject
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
                    $context.Response.AddHeader('Content-Disposition', ('attachment; filename="antirisk-' + $chk.inn + '.pdf"'))
                    $context.Response.ContentLength64 = $bytes.Length
                    $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $context.Response.Close()
                    continue
                }
                Send-Response -Context $context -Body (Build-ErrorPage ('PDF не сформирован: ' + $res.reason + '. Открою HTML-версию.')) -Status 200
                continue
            }

            if ($path -eq '/history' -and $method -eq 'GET') {
                Send-Response -Context $context -Body (Build-HistoryPage)
                continue
            }

            if ($path -eq '/settings' -and $method -eq 'GET') {
                Send-Response -Context $context -Body (Build-SettingsPage)
                continue
            }

            if ($path -eq '/settings' -and $method -eq 'POST') {
                $form = ConvertFrom-FormBody $bodyText
                $s = Get-Settings
                $s.keys['aggregator'] = [string]$form['aggregator']
                $s.keys['fedresurs'] = [string]$form['fedresurs']
                $s.keys['aml'] = [string]$form['aml']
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
