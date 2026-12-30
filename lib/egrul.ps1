# -*- coding: utf-8 -*-
# Коннектор к ЕГРЮЛ (egrul.nalog.ru): поиск по ИНН без ключа, капчи нет.
# Схема: POST query -> {t: token} -> GET search-result/{token} -> {rows:[...]}

function Get-WebText {
    param([string]$Url, [int]$TimeoutSec = 20, [string]$Method = 'GET', [string]$Body = '')

    try {
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch { }
        }

        # ВАЖНО: ЕГРЮЛ отдаёт content-type: application/json БЕЗ charset, а данные в UTF-8.
        # Invoke-WebRequest в PowerShell 5.1 в этом случае декодирует ответ как
        # ISO-8859-1 — кириллица превращается в «D=D0=9E D=D0=9E...».
        # Поэтому качаем байты через WebClient и декодируем UTF-8 сами.
        $wc = New-Object System.Net.WebClient
        $wc.Encoding = [System.Text.Encoding]::UTF8
        $wc.Headers.Add('Accept', 'application/json, text/plain, */*')
        if ($Body) { $wc.Headers.Add('Content-Type', 'application/x-www-form-urlencoded') }

        try {
            if ($Method -eq 'POST') { $bytes = $wc.UploadData($Url, 'POST', [System.Text.Encoding]::UTF8.GetBytes($Body)) }
            else { $bytes = $wc.DownloadData($Url) }
        } finally {
            $wc.Dispose()
        }

        # Сезонная страховка: если ответ в UTF-8 декодировался, а сервер отдал
        # что-то другое, ставим на канонизацию.
        return [System.Text.Encoding]::UTF8.GetString($bytes)
    } catch {
        return $null
    }
}

# Поиск организации по ИНН.
# Возвращает: @{ status = 'ok'|'notFound'|'unavailable'; company = @{...}; reason = '' }
function Find-EgrulCompany {
    param([string]$Inn, [int]$TimeoutSec = 20)

    $inn = $Inn.Trim()
    if (-not $inn) { return @{ status = 'unavailable'; company = $null; reason = 'ИНН не задан' } }

    # --- 1. запрос токена ---
    $url = 'https://egrul.nalog.ru/'
    $body = 'query=' + [System.Uri]::EscapeDataString($inn) + '&token=&vyp3CheckingPage=&page=&rad=1'
    $raw = Get-WebText -Url $url -Method 'POST' -Body $body -TimeoutSec $TimeoutSec
    if ($null -eq $raw) {
        return @{ status = 'unavailable'; company = $null; reason = 'ЕГРЮЛ не отвечает (сеть или таймаут)' }
    }

    $token = $null
    $captcha = $false
    try {
        $j = $raw | ConvertFrom-Json
        if ($j.PSObject.Properties['t']) { $token = [string]$j.t }
        if ($j.PSObject.Properties['captchaRequired']) { $captcha = [bool]$j.captchaRequired }
    } catch {
        return @{ status = 'unavailable'; company = $null; reason = 'Неожиданный ответ ЕГРЮЛ при запросе токена' }
    }

    if ($captcha) {
        # Капчу не обхаживаем: сообщаем честно.
        return @{ status = 'unavailable'; company = $null; reason = 'ЕГРЮЛ запросил капчу — автоматический поиск невозможен' }
    }
    if (-not $token) {
        return @{ status = 'unavailable'; company = $null; reason = 'ЕГРЮЛ не выдал токен поиска' }
    }

    # --- 2. результат, с несколькими попытками ---
    $resultUrl = 'https://egrul.nalog.ru/search-result/' + $token
    $rows = $null
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        Start-Sleep -Milliseconds 700
        $resRaw = Get-WebText -Url $resultUrl -TimeoutSec $TimeoutSec
        if ($null -eq $resRaw) { continue }
        try { $res = $resRaw | ConvertFrom-Json } catch { continue }
        if ($res.PSObject.Properties['rows'] -and $null -ne $res.rows) {
            $rows = @($res.rows)
            break
        }
    }

    if ($null -eq $rows) {
        return @{ status = 'unavailable'; company = $null; reason = 'ЕГРЮЛ не вернул результат поиска' }
    }

    if ($rows.Count -eq 0) {
        return @{ status = 'notFound'; company = $null; reason = 'По ИНН нет записей в ЕГРЮЛ' }
    }

    # --- 3. выбираем запись с точно совпавшим ИНН ---
    $hit = $null
    foreach ($r in $rows) {
        $ri = ''
        if ($r.PSObject.Properties['i']) { $ri = [string]$r.i }
        if ($ri -eq $inn) { $hit = $r; break }
    }
    if ($null -eq $hit) { $hit = $rows[0] }

    $prop = { param($o, $name) if ($o.PSObject.Properties[$name]) { return [string]$o.$name } ; return '' }

    $name = & $prop $hit 'n'
    $shortName = & $prop $hit 'c'
    $ogrn = & $prop $hit 'o'
    $kpp = & $prop $hit 'p'
    $regDate = & $prop $hit 'r'
    $termDate = & $prop $hit 'e'
    $directorRaw = & $prop $hit 'g'
    $kind = & $prop $hit 'k'
    $region = & $prop $hit 'rn'

    # «ДОЛЖНОСТЬ: ФИО» — разбираем на должность и ФИО
    $directorFio = ''
    $directorPosition = ''
    if ($directorRaw) {
        $parts = $directorRaw -split ':', 2
        if ($parts.Count -eq 2) {
            $directorPosition = $parts[0].Trim()
            $directorFio = $parts[1].Trim()
        } else {
            $directorFio = $directorRaw.Trim()
        }
    }

    $company = @{
        inn            = $inn
        ogrn           = $ogrn
        kpp            = $kpp
        name           = $name
        shortName      = $shortName
        k              = $kind
        region         = $region
        registrationDate = $regDate
        terminationDate  = $termDate
        directorFio    = $directorFio
        directorPosition = $directorPosition
        # данные, которых нет в поисковой выдаче ЕГРЮЛ
        hasFinancials  = $false
        hasTax         = $false
        hasMass        = $false
        hasFounders    = $false
        hasFedresurs   = $false
        source         = 'ЕГРЮЛ'
        partial        = $true     # реквизиты есть, остальные блоки не проверены
    }

    return @{ status = 'ok'; company = $company; reason = '' }
}
