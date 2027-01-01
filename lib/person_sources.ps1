# -*- coding: utf-8 -*-
# Источники проверки физических лиц: открытые реестры и API-ASSIST.
# Адаптировано из contractor_v14: только автоматические источники,
# ручные блоки (суды общей юрисдикции, ЦБ РФ, розыск ФССП) не используются.
# Каждая функция возвращает исход проверки:
#   @{ key; title; status='found'|'not_found'|'error'|'skipped'; detail; link; query; extra }

$script:PersonFedsfmListUrl = 'https://www.fedsfm.ru/documents/terr-list'
$script:PersonFedsfmSearchUrl = 'https://www.fedsfm.ru/TerroristSearch'
$script:PersonMinjustBase = 'https://reestrs.minjust.gov.ru'
$script:PersonAgentsRegistryId = '39b95df9-9a68-6b6d-e1e3-e6388507067e'
$script:PersonRdlPage = 'https://service.nalog.ru/disqualified.do'
$script:PersonRdlApi = 'https://service.nalog.ru/disqualified-proc.json'
$script:PersonRomPage = 'https://service.nalog.ru/rom/'
$script:PersonRomApi = 'https://service.nalog.ru/rom/search-proc.json'

# Сертификат fedsfm.ru может не проходить проверку в .NET (нестандартный УЦ).
# Разрешаем соединение без проверки сертификата ТОЛЬКО для этого хоста:
# для всех остальных хостов проверка TLS остаётся прежней.
$script:PersonTlsInstalled = $false
function Initialize-PersonTlsPolicy {
    if ($script:PersonTlsInstalled) { return }
    try {
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = {
            param($sender, $certificate, $chain, $sslPolicyErrors)
            if ($sslPolicyErrors -eq 'None') { return $true }
            $hostName = ''
            try {
                if ($sender -is [System.Net.HttpWebRequest]) { $hostName = $sender.RequestUri.Host }
            } catch { }
            if ($hostName -match '(^|\.)fedsfm\.ru$') { return $true }
            return $false
        }
        $script:PersonTlsInstalled = $true
    } catch { }
}
Initialize-PersonTlsPolicy

function Get-NormalizedText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text.ToLower()
    $s = [regex]::Replace($s, '[«»"“”''`.,()\[\]{}]', '')
    $s = [regex]::Replace($s, '\s+', ' ')
    return $s.Trim()
}

# Разбор ФИО на части: последняя фамилия, имя, отчество (если есть).
function Get-PersonFioParts {
    param([string]$Fio)
    $parts = @()
    if (-not [string]::IsNullOrWhiteSpace($Fio)) {
        $parts = @(([string]$Fio).Trim() -split '\s+')
    }
    $last = ''; $first = ''; $middle = ''
    if ($parts.Count -ge 1) { $last = [string]$parts[0] }
    if ($parts.Count -ge 2) { $first = [string]$parts[1] }
    if ($parts.Count -ge 3) { $middle = (@($parts[2..($parts.Count - 1)]) -join ' ') }
    return @{ last = $last; first = $first; middle = $middle }
}

function New-PersonSourceOutcome {
    param(
        [string]$Key,
        [string]$Title,
        [string]$Status = 'error',
        [string]$Detail = '',
        [string]$Link = '',
        [string]$Query = '',
        [hashtable]$Extra = @{}
    )
    return @{
        key    = $Key
        title  = $Title
        status = $Status
        detail = $Detail
        link   = $Link
        query  = $Query
        extra  = $Extra
    }
}

# Hashtable -> application/x-www-form-urlencoded (UTF-8).
function ConvertTo-PersonFormBody {
    param([hashtable]$Data)
    $pairs = @()
    foreach ($k in $Data.Keys) {
        $pairs += ([uri]::EscapeDataString([string]$k) + '=' + [uri]::EscapeDataString([string]$Data[$k]))
    }
    return ($pairs -join '&')
}

function Format-PersonDateRu {
    param($Value)
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return '' }
    $d = ConvertTo-DateOrNull $Value
    if ($null -eq $d) { return ([string]$Value) }
    return $d.ToString('dd.MM.yyyy')
}

# ---------------------------------------------------------------- Росфинмониторинг (115-ФЗ)

function Test-PersonRosfin {
    param([string]$Fio)
    $title = 'Перечни 115-ФЗ (Росфинмониторинг)'
    $link = $script:PersonFedsfmListUrl
    if ([string]::IsNullOrWhiteSpace($Fio)) {
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'skipped' `
            -Detail 'Нужно ФИО: по одному ИНН перечень не ищется' -Link $link
    }
    $parts = Get-PersonFioParts $Fio
    $query = $parts.last.ToUpper()
    if ([string]::IsNullOrWhiteSpace($query)) { $query = $Fio.ToUpper() }

    $resp = $null
    try {
        $jar = New-Object System.Net.CookieContainer
        [void](Invoke-ExternalHttp -Url $script:PersonFedsfmListUrl -Method 'GET' -Cookies $jar -TimeoutSec 15)
        $body = (@{ rowIndex = 0; pageLength = 50; searchText = $query } | ConvertTo-Json -Compress)
        $resp = Invoke-ExternalHttp -Url $script:PersonFedsfmSearchUrl -Method 'POST' -Body $body `
            -ContentType 'application/json' -Cookies $jar `
            -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' } -TimeoutSec 20
    } catch {
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'error' `
            -Detail ('Росфинмониторинг недоступен: ' + $_.Exception.Message) -Link $link -Query $Fio
    }
    if ($null -eq $resp -or -not $resp.ok) {
        $why = 'Росфинмониторинг недоступен'
        if ($null -ne $resp -and $resp.status -gt 0) { $why += ' (код ' + [string]$resp.status + ')' }
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'error' `
            -Detail $why -Link $link -Query $Fio
    }

    $data = $null
    try { $data = $resp.text | ConvertFrom-Json } catch {
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'error' `
            -Detail 'Ответ Росфинмониторинга не разобран' -Link $link -Query $Fio
    }

    $rows = @()
    foreach ($row in (Get-PropList $data 'data')) { if ($null -ne $row) { $rows += $row } }
    $total = [int](ConvertTo-NumberOrZero (Get-Prop $data 'recordsFiltered'))

    if ($total -eq 0 -and $rows.Count -eq 0) {
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'not_found' `
            -Detail 'В перечне Росфинмониторинга (115-ФЗ) записей не найдено' -Link $link -Query $Fio
    }

    $needle = Get-NormalizedText $Fio
    $hits = @()
    foreach ($row in $rows) {
        $rowName = [string](Get-Prop $row 'FullName')
        if ([string]::IsNullOrWhiteSpace($rowName)) { continue }
        $hay = Get-NormalizedText $rowName
        if ($hay.Contains($needle) -or $needle.Contains($hay)) { $hits += $rowName }
    }

    if ($hits.Count -gt 0) {
        $shown = @($hits | Select-Object -First 3)
        return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'found' `
            -Detail ('Найдено в перечне Росфинмониторинга (115-ФЗ): ' + ($shown -join '; ')) `
            -Link $link -Query $Fio -Extra @{ count = $hits.Count }
    }
    return New-PersonSourceOutcome -Key 'rosfin' -Title $title -Status 'not_found' `
        -Detail ('По фамилии найдено записей: ' + $total + ', полного совпадения ФИО нет (однофамильцы)') `
        -Link $link -Query $Fio
}

# ---------------------------------------------------------------- Иностранные агенты (Минюст)

function Test-PersonForeignAgent {
    param([string]$Fio)
    $title = 'Реестр иностранных агентов (Минюст)'
    $link = 'https://minjust.gov.ru/ru/documents/7756/'
    if ([string]::IsNullOrWhiteSpace($Fio)) {
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'skipped' `
            -Detail 'Нужно ФИО: по одному ИНН реестр не ищется' -Link $link
    }
    $parts = Get-PersonFioParts $Fio
    if ([string]::IsNullOrWhiteSpace($parts.last)) {
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'error' `
            -Detail 'Нет фамилии для проверки' -Link $link -Query $Fio
    }

    $url = $script:PersonMinjustBase + '/rest/registry/' + $script:PersonAgentsRegistryId + '/values'
    $body = (@{ offset = 0; limit = 200; search = $parts.last.ToLower() } | ConvertTo-Json -Compress)
    $resp = $null
    try {
        $resp = Invoke-ExternalHttp -Url $url -Method 'POST' -Body $body -ContentType 'application/json' -TimeoutSec 20
    } catch {
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'error' `
            -Detail ('Реестр иноагентов недоступен: ' + $_.Exception.Message) -Link $link -Query $Fio
    }
    if ($null -eq $resp -or -not $resp.ok) {
        $why = 'Реестр иноагентов недоступен'
        if ($null -ne $resp -and $resp.status -gt 0) { $why += ' (код ' + [string]$resp.status + ')' }
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'error' `
            -Detail $why -Link $link -Query $Fio
    }

    $data = $null
    try { $data = $resp.text | ConvertFrom-Json } catch {
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'error' `
            -Detail 'Ответ реестра иноагентов не разобран' -Link $link -Query $Fio
    }

    $needle = Get-NormalizedText $Fio
    $matches = @()
    foreach ($v in (Get-PropList $data 'values')) {
        if ($null -eq $v) { continue }
        $raw = [string](Get-Prop $v 'field_2_s')
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $hay = Get-NormalizedText $raw
        if ($hay.Contains($needle)) {
            $basis = [string](Get-Prop $v 'field_3_s')
            $dateRaw = [string](Get-Prop $v 'field_4_dt')
            $matches += @{ name = $raw; basis = $basis; date = (Format-PersonDateRu $dateRaw) }
        }
    }

    if ($matches.Count -gt 0) {
        $m0 = $matches[0]
        $detail = 'Найдено в реестре иностранных агентов: ' + $m0.name
        if (-not [string]::IsNullOrEmpty($m0.date)) { $detail += ' (дата включения ' + $m0.date + ')' }
        return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'found' `
            -Detail $detail -Link $link -Query $Fio -Extra @{ count = $matches.Count }
    }
    return New-PersonSourceOutcome -Key 'foreign_agent' -Title $title -Status 'not_found' `
        -Detail 'В реестре иностранных агентов записей не найдено' -Link $link -Query $Fio
}

# ---------------------------------------------------------------- РДЛ ФНС (дисквалифицированные лица)

function Test-PersonRdl {
    param([string]$Fio)
    $title = 'Реестр дисквалифицированных лиц (ФНС)'
    $link = $script:PersonRdlPage
    if ([string]::IsNullOrWhiteSpace($Fio)) {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'skipped' `
            -Detail 'Нужно ФИО: реестр дисквалифицированных ищется по ФИО' -Link $link
    }

    $resp = $null
    try {
        $jar = New-Object System.Net.CookieContainer
        $opened = Invoke-ExternalHttp -Url $script:PersonRdlPage -Method 'GET' -Cookies $jar -TimeoutSec 20
        if ($null -eq $opened -or -not $opened.ok) {
            $why = 'сервис ФНС недоступен'
            if ($null -ne $opened -and $opened.status -gt 0) { $why = 'HTTP ' + [string]$opened.status }
            return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'error' `
                -Detail ('РДЛ: ' + $why) -Link $link -Query $Fio
        }
        $body = ConvertTo-PersonFormBody @{ query = $Fio; page = '1'; pageSize = '10' }
        $resp = Invoke-ExternalHttp -Url $script:PersonRdlApi -Method 'POST' -Body $body `
            -ContentType 'application/x-www-form-urlencoded' -Cookies $jar `
            -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = $script:PersonRdlPage } -TimeoutSec 25
    } catch {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'error' `
            -Detail ('РДЛ: ошибка запроса — ' + $_.Exception.Message) -Link $link -Query $Fio
    }
    if ($null -eq $resp -or -not $resp.ok) {
        $why = 'поиск не выполнен'
        if ($null -ne $resp -and $resp.status -gt 0) { $why = 'HTTP ' + [string]$resp.status }
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'error' `
            -Detail ('РДЛ: ' + $why) -Link $link -Query $Fio
    }

    $data = $null
    try { $data = $resp.text | ConvertFrom-Json } catch {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'error' `
            -Detail 'РДЛ: ответ ФНС не разобран как JSON' -Link $link -Query $Fio
    }
    if ([string](Get-Prop $data 'STATUS') -eq '400') {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'error' `
            -Detail 'РДЛ: ФНС отклонил запрос' -Link $link -Query $Fio
    }

    $total = [int](ConvertTo-NumberOrZero (Get-Prop $data 'rowCount'))
    if ($total -eq 0) {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'not_found' `
            -Detail 'В реестре дисквалифицированных лиц не найден' -Link $link -Query $Fio
    }

    $needle = Get-NormalizedText $Fio
    $matches = @()
    foreach ($item in (Get-PropList $data 'data')) {
        if ($null -eq $item) { continue }
        $itemFio = [string](Get-Prop $item 'ФИО')
        if ([string]::IsNullOrWhiteSpace($itemFio)) { continue }
        $hay = Get-NormalizedText $itemFio
        if ($hay -eq $needle -or $hay.Contains($needle) -or $needle.Contains($hay)) { $matches += $item }
    }

    if ($matches.Count -eq 0) {
        return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'not_found' `
            -Detail ('В реестре найдено записей по запросу: ' + $total + ', но точного совпадения ФИО нет (однофамильцы)') `
            -Link $link -Query $Fio
    }

    $m = $matches[0]
    $mFio = [string](Get-Prop $m 'ФИО')
    $org = [string](Get-Prop $m 'НаимОрг')
    $dolzhnost = [string](Get-Prop $m 'Должность')
    $srok = [string](Get-Prop $m 'ДисквСрок')
    $article = [string](Get-Prop $m 'КвалификацияТекст')
    $dateEnd = Format-PersonDateRu (Get-Prop $m 'ДатаКонДискв')

    $isActive = $false
    if (-not [string]::IsNullOrEmpty($dateEnd)) {
        $parsed = ConvertTo-DateOrNull $dateEnd
        if ($null -ne $parsed -and $parsed -ge (Get-Date).Date) { $isActive = $true }
    }

    $lines = @()
    $lines += ('Дисквалификация: ' + $mFio)
    if (-not [string]::IsNullOrEmpty($org)) {
        $d = ''
        if (-not [string]::IsNullOrEmpty($dolzhnost)) { $d = ' (' + $dolzhnost + ')' }
        $lines += ('Организация: ' + $org + $d)
    }
    if (-not [string]::IsNullOrEmpty($srok)) { $lines += ('Срок: ' + $srok) }
    if (-not [string]::IsNullOrEmpty($article)) { $lines += ('Основание: ' + $article) }
    if (-not [string]::IsNullOrEmpty($dateEnd)) {
        if ($isActive) { $lines += ('Действует до: ' + $dateEnd + ' (ДЕЙСТВУЕТ)') }
        else { $lines += ('Закончилась: ' + $dateEnd) }
    }
    if ($matches.Count -gt 1) { $lines += ('Всего записей по этому ФИО: ' + $matches.Count) }

    return New-PersonSourceOutcome -Key 'rdl' -Title $title -Status 'found' `
        -Detail ($lines -join '; ') -Link $link -Query $Fio `
        -Extra @{ count = $matches.Count; active = $isActive; dateEnd = $dateEnd }
}

# ---------------------------------------------------------------- РОМ ФНС (обеспечительные меры)

function Test-PersonRom {
    param([string]$Inn)
    $title = 'Обеспечительные меры (ФНС)'
    $link = $script:PersonRomPage
    $digits = ([string]$Inn -replace '[^\d]', '')
    if ($digits.Length -ne 12) {
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'skipped' `
            -Detail 'Нужен ИНН физлица (12 цифр): реестр обеспечительных мер не ищет по ФИО' -Link $link
    }

    $resp = $null
    try {
        $jar = New-Object System.Net.CookieContainer
        $opened = Invoke-ExternalHttp -Url $script:PersonRomPage -Method 'GET' -Cookies $jar -TimeoutSec 20
        if ($null -eq $opened -or -not $opened.ok) {
            $why = 'сервис ФНС недоступен'
            if ($null -ne $opened -and $opened.status -gt 0) { $why = 'HTTP ' + [string]$opened.status }
            return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'error' `
                -Detail ('РОМ: ' + $why) -Link $link -Query $Inn
        }
        $body = ConvertTo-PersonFormBody @{ query = $digits; page = '1'; pageSize = '10' }
        $resp = Invoke-ExternalHttp -Url $script:PersonRomApi -Method 'POST' -Body $body `
            -ContentType 'application/x-www-form-urlencoded' -Cookies $jar `
            -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = $script:PersonRomPage } -TimeoutSec 25
    } catch {
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'error' `
            -Detail ('РОМ: ошибка запроса — ' + $_.Exception.Message) -Link $link -Query $Inn
    }
    if ($null -eq $resp -or -not $resp.ok) {
        $why = 'поиск не выполнен'
        if ($null -ne $resp -and $resp.status -gt 0) { $why = 'HTTP ' + [string]$resp.status }
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'error' `
            -Detail ('РОМ: ' + $why) -Link $link -Query $Inn
    }

    $data = $null
    try { $data = $resp.text | ConvertFrom-Json } catch {
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'error' `
            -Detail 'РОМ: ответ ФНС не разобран как JSON' -Link $link -Query $Inn
    }
    if ([string](Get-Prop $data 'STATUS') -eq '400') {
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'error' `
            -Detail 'РОМ: ФНС отклонил запрос' -Link $link -Query $Inn
    }

    $total = [int](ConvertTo-NumberOrZero (Get-Prop $data 'rowCount'))
    if ($total -eq 0) {
        return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'not_found' `
            -Detail 'В реестре обеспечительных мер записей нет' -Link $link -Query $Inn
    }

    $m = $null
    foreach ($item in (Get-PropList $data 'data')) { if ($null -ne $item) { $m = $item; break } }
    $lines = @('Обеспечительные меры найдены')
    if ($null -ne $m) {
        foreach ($field in @('НаимОрг', 'НаименованиеОрг', 'Наименование', 'ФИО', 'ИНН', 'Инн')) {
            $v = [string](Get-Prop $m $field)
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $label = 'ИНН'
                if ($field -match 'Наим|Наимен') { $label = 'Организация' }
                elseif ($field -match 'ФИО') { $label = 'ФИО' }
                $lines += ($label + ': ' + $v.Trim())
            }
        }
        foreach ($field in @('ДатаРеш', 'ДатаРешения', 'Дата', 'Решение')) {
            $v = [string](Get-Prop $m $field)
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $d = Format-PersonDateRu $v
                if (-not $d) { $d = $v.Trim() }
                $lines += ('Решение о принятии мер: ' + $d)
                break
            }
        }
        foreach ($field in @('НомРеш', 'НомерРешение', 'Номер')) {
            $v = [string](Get-Prop $m $field)
            if (-not [string]::IsNullOrWhiteSpace($v)) { $lines += ('Номер решения: ' + $v.Trim()); break }
        }
    }
    if ($total -gt 1) { $lines += ('Всего записей: ' + $total) }

    return New-PersonSourceOutcome -Key 'rom' -Title $title -Status 'found' `
        -Detail ($lines -join '; ') -Link $link -Query $Inn -Extra @{ count = $total }
}
# ---------------------------------------------------------------- API-ASSIST: ФССП (физлицо)

function Get-PersonFsspApi {
    param([string]$Fio, [string]$BirthDate)
    $title = 'ФССП — исполнительные производства'
    $link = 'https://fssp.gov.ru/iss/ip'
    if (-not (Test-ApiKeyConfigured 'aggregator')) {
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'skipped' `
            -Detail 'Ключ агрегатора API-ASSIST не задан' -Link $link
    }
    $parts = Get-PersonFioParts $Fio
    $dob = ConvertTo-DateOrNull $BirthDate
    if ([string]::IsNullOrWhiteSpace($parts.last) -or [string]::IsNullOrWhiteSpace($parts.first)) {
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'skipped' `
            -Detail 'Для проверки ФССП нужны ФИО и дата рождения' -Link $link
    }
    if ($null -eq $dob) {
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'skipped' `
            -Detail 'Для проверки ФССП нужна дата рождения' -Link $link -Query $Fio
    }

    $dobParam = $dob.ToString('yyyy-MM-dd')
    $q = @{ lastName = $parts.last; firstName = $parts.first; dob = $dobParam }
    if (-not [string]::IsNullOrWhiteSpace($parts.middle)) { $q['patronymic'] = $parts.middle }

    $resp = $null
    try { $resp = Invoke-ApiAssistGet -Path '/parser/fssp_api/search_fiz' -Query $q -TimeoutSec 40 } catch { $resp = $null }
    if ($null -eq $resp) {
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'error' `
            -Detail 'API-ASSIST (ФССП) не ответил на запрос' -Link $link -Query ($Fio + ', ' + $dobParam)
    }
    $done = Get-Prop $resp 'done'
    if ($null -ne $done -and [int]$done -ne 1) {
        $err = 'API-ASSIST (ФССП): запрос не выполнен'
        $e = [string](Get-Prop $resp 'error')
        if ($e) { $err += ': ' + $e }
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'error' `
            -Detail $err -Link $link -Query ($Fio + ', ' + $dobParam)
    }

    $needle = Get-NormalizedText $Fio
    $dobNorm = ($dobParam -replace '[^\d]', '')
    $matched = @()
    $sumTotal = 0.0
    $items = @()
    foreach ($p in (Get-PropList $resp 'result')) {
        if ($null -eq $p) { continue }
        $dName = [string](Get-Prop $p 'debtor_name')
        $dDob = ([string](Get-Prop $p 'debtor_dob')) -replace '[^\d]', ''
        $nameOk = $false
        if (-not [string]::IsNullOrWhiteSpace($dName)) {
            $dh = Get-NormalizedText $dName
            $nameOk = ($dh.Contains($needle) -or $needle.Contains($dh))
        }
        if ($nameOk -and $dDob -eq $dobNorm) {
            $matched += $p
            $num = [string](Get-Prop $p 'process_title')
            $ending = [string](Get-Prop $p 'stop_reason')
            $type = ''
            $sum = 0.0
            foreach ($s in (Get-PropList $p 'subjects')) {
                if ($null -eq $s) { continue }
                $st = ([string](Get-Prop $s 'title')).Trim()
                if ($st -match 'Сумма долга') {
                    $sv = [string](Get-Prop $s 'sum')
                    $svStr = ($sv -replace '[^\d\.]', '').Trim('.')
                    $snum = 0.0
                    if ($svStr -and [double]::TryParse($svStr, [System.Globalization.NumberStyles]::Any,
                            [System.Globalization.CultureInfo]::InvariantCulture, [ref]$snum)) { $sum += $snum }
                }
                if ([string]::IsNullOrEmpty($type) -and
                    $st -notmatch 'Сумма долга' -and
                    $st -notmatch 'Остаток долга' -and
                    $st -notmatch 'Исполнительск\S+ сбор' -and
                    $st -notmatch 'Исполнительская пошлина') {
                    $type = $st
                }
            }
            $sumTotal += $sum
            $items += @{ number = $num; sum = [math]::Round($sum, 2); type = $type; ending = $ending }
        }
    }

    if ($matched.Count -eq 0) {
        return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'not_found' `
            -Detail 'В ФССП исполнительных производств не найдено' -Link $link -Query ($Fio + ', ' + $dobParam) `
            -Extra @{ count = 0; sum = 0.0; items = @() }
    }

    $detail = 'В ФССП найдено исполнительных производств: ' + $matched.Count + ', общая сумма: ' + (Format-Num $sumTotal 2) + ' ₽'
    return New-PersonSourceOutcome -Key 'fssp' -Title $title -Status 'found' `
        -Detail $detail -Link $link -Query ($Fio + ', ' + $dobParam) `
        -Extra @{ count = $matched.Count; sum = [math]::Round($sumTotal, 2); items = $items }
}

# ---------------------------------------------------------------- API-ASSIST: ЕФРСБ (банкротство физлица)

function Get-PersonFedresursApi {
    param([string]$Inn, [string]$Fio)
    $title = 'ЕФРСБ — банкротство'
    $link = 'https://bankrot.fedresurs.ru/'
    if (-not (Test-ApiKeyConfigured 'aggregator')) {
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'skipped' `
            -Detail 'Ключ агрегатора API-ASSIST не задан' -Link $link
    }
    $digits = ([string]$Inn -replace '[^\d]', '')
    $parts = Get-PersonFioParts $Fio
    if ($digits.Length -ne 12 -and [string]::IsNullOrWhiteSpace($Fio)) {
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'skipped' `
            -Detail 'Нужен ИНН физлица или ФИО' -Link $link
    }

    $q = @{}
    if ($digits.Length -eq 12) {
        $q['fizCode'] = $digits
    } else {
        if ($parts.last) { $q['lastName'] = $parts.last }
        if ($parts.first) { $q['firstName'] = $parts.first }
        if ($parts.middle) { $q['patronymic'] = $parts.middle }
    }

    $resp = $null
    try { $resp = Invoke-ApiAssistGet -Path '/parser/fedresurs_api/search_fiz' -Query $q -TimeoutSec 40 } catch { $resp = $null }
    if ($null -eq $resp) {
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'error' `
            -Detail 'API-ASSIST (ЕФРСБ) не ответил на запрос' -Link $link -Query ($(if ($digits.Length -eq 12) { $digits } else { $Fio }))
    }
    $succ = Get-Prop $resp 'success'
    if ($null -ne $succ -and [int]$succ -ne 1) {
        $err = 'API-ASSIST (ЕФРСБ): запрос не выполнен'
        $e = [string](Get-Prop $resp 'error')
        if ($e) { $err += ': ' + $e }
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'error' `
            -Detail $err -Link $link -Query ($(if ($digits.Length -eq 12) { $digits } else { $Fio }))
    }

    $total = [int](ConvertTo-NumberOrZero (Get-Prop $resp 'total_count'))
    $records = @()
    foreach ($r in (Get-PropList $resp 'records')) { if ($null -ne $r) { $records += $r } }

    $match = $null
    if ($records.Count -gt 0) {
        if ($digits.Length -eq 12) {
            foreach ($it in $records) {
                $itInn = ([string](Get-Prop $it 'inn')) -replace '[^\d]', ''
                if ($itInn -and $itInn -eq $digits) { $match = $it; break }
            }
        } else {
            $needle = Get-NormalizedText $Fio
            foreach ($it in $records) {
                $debtor = [string](Get-Prop $it 'debtor')
                if ([string]::IsNullOrWhiteSpace($debtor)) { continue }
                $hay = Get-NormalizedText $debtor
                if ($hay.Contains($needle) -or $needle.Contains($hay)) { $match = $it; break }
            }
        }
    }

    if ($null -ne $match) {
        $name = [string](Get-Prop $match 'debtor')
        $detail = 'Сведения о банкротстве в ЕФРСБ найдены: ' + $name
        if ($total -gt 1) { $detail += '. Всего записей по запросу: ' + $total }
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'found' `
            -Detail $detail -Link $link -Query ($(if ($digits.Length -eq 12) { $digits } else { $Fio })) `
            -Extra @{ count = $total }
    }
    if ($total -gt 0) {
        return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'not_found' `
            -Detail ('В ЕФРСБ найдено записей по запросу: ' + $total + ', но точного совпадения нет (однофамильцы)') `
            -Link $link -Query ($(if ($digits.Length -eq 12) { $digits } else { $Fio }))
    }
    return New-PersonSourceOutcome -Key 'fedresurs' -Title $title -Status 'not_found' `
        -Detail 'В ЕФРСБ записей о банкротстве не найдено' -Link $link `
        -Query ($(if ($digits.Length -eq 12) { $digits } else { $Fio }))
}

# ---------------------------------------------------------------- API-ASSIST: арбитраж (физлицо)

function Test-PersonArbitrInRole {
    param($Case, [string]$RoleName, [string]$InnDigits, [string]$FioNorm)
    foreach ($it in (Get-PropList $Case $RoleName)) {
        if ($null -eq $it) { continue }
        if ($InnDigits) {
            $itInn = ([string](Get-Prop $it 'Inn')) -replace '[^\d]', ''
            if ($itInn -and $itInn -eq $InnDigits) { return $true }
        }
        if ($FioNorm) {
            $nm = [string](Get-Prop $it 'Name')
            if (-not [string]::IsNullOrWhiteSpace($nm)) {
                $hay = Get-NormalizedText $nm
                if ($hay -and ($hay.Contains($FioNorm) -or $FioNorm.Contains($hay))) { return $true }
            }
        }
    }
    return $false
}

# Детали дела для суммы иска и состояния (одно обращение к API-ASSIST).
function Get-PersonArbitrCaseDetail {
    param([string]$CaseNumber)
    $out = @{ state = ''; sum = 0.0; active = $false }
    if ([string]::IsNullOrWhiteSpace($CaseNumber)) { return $out }
    $det = $null
    try { $det = Invoke-ApiAssistGet -Path '/parser/arbitr_api/details_by_number' -Query @{ CaseNumber = $CaseNumber } -TimeoutSec 30 } catch { $det = $null }
    if ($null -eq $det) { return $out }
    $dc = $null
    foreach ($x in (Get-PropList $det 'Cases')) { if ($null -ne $x) { $dc = $x; break } }
    if ($null -eq $dc) { return $out }
    $out.state = [string](Get-Prop $dc 'State')
    $fin = Get-Prop $dc 'Finished'
    if ($null -ne $fin) { $out.active = -not [bool]$fin }
    $candDate = ''; $candSum = 0.0
    foreach ($inst in (Get-PropList $dc 'CaseInstances')) {
        if ($null -eq $inst) { continue }
        foreach ($ev in (Get-PropList $inst 'InstanceEvents')) {
            if ($null -eq $ev) { continue }
            $cs = ConvertTo-NumberOrZero (Get-Prop $ev 'ClaimSum')
            if ($cs -le 0) { continue }
            $ed = [string](Get-Prop $ev 'Date')
            if ($candSum -le 0 -or ($ed -and ($candDate -eq '' -or $ed -lt $candDate))) { $candDate = $ed; $candSum = $cs }
        }
    }
    $out.sum = $candSum
    return $out
}

function Get-PersonArbitrationApi {
    param([string]$Inn, [string]$Fio)
    $title = 'Арбитражные дела (kad.arbitr)'
    $link = 'https://kad.arbitr.ru/'
    if (-not (Test-ApiKeyConfigured 'aggregator')) {
        return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'skipped' `
            -Detail 'Ключ агрегатора API-ASSIST не задан' -Link $link
    }
    $digits = ([string]$Inn -replace '[^\d]', '')
    $fioNorm = Get-NormalizedText $Fio
    if ($digits.Length -ne 12 -and -not $fioNorm) {
        return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'skipped' `
            -Detail 'Нужен ИНН физлица или ФИО' -Link $link
    }
    $searchVal = ''
    if ($digits.Length -eq 12) { $searchVal = $digits } else { $searchVal = $Fio }

    $cases = @()
    $page = 1
    $pagesCount = 1
    while ($page -le [Math]::Min([int]$pagesCount, 5)) {
        $q = @{ Inn = $searchVal; InnType = 'Any' }
        if ($page -gt 1) { $q['page'] = $page }
        $resp = $null
        try { $resp = Invoke-ApiAssistGet -Path '/parser/arbitr_api/search' -Query $q -TimeoutSec 40 } catch { $resp = $null }
        if ($null -eq $resp) {
            if ($page -eq 1) {
                return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'error' `
                    -Detail 'API-ASSIST (арбитраж) не ответил на запрос' -Link $link -Query $searchVal
            }
            break
        }
        $succ = Get-Prop $resp 'Success'
        if ($null -eq $succ -or [int]$succ -ne 1) {
            if ($page -eq 1) {
                $err = 'API-ASSIST (арбитраж): запрос не выполнен'
                $e = [string](Get-Prop $resp 'error')
                if ($e) { $err += ': ' + $e }
                return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'error' `
                    -Detail $err -Link $link -Query $searchVal
            }
            break
        }
        if ($page -eq 1) {
            $pc = Get-Prop $resp 'PagesCount'
            if ($null -ne $pc) { $pagesCount = [int]$pc }
        }
        foreach ($c in (Get-PropList $resp 'Cases')) { if ($null -ne $c) { $cases += $c } }
        $page++
    }

    if ($cases.Count -eq 0) {
        return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'not_found' `
            -Detail 'По арбитражным делам (kad.arbitr.ru) записей не найдено' -Link $link -Query $searchVal `
            -Extra @{ respondentCount = 0; respondentSum = 0.0; respondentActive = 0; plaintiffCount = 0; otherCount = 0; total = 0; items = @() }
    }

    $respCount = 0; $respSum = 0.0; $respActive = 0; $plCount = 0; $otherCount = 0
    $detailsLeft = 5
    $items = @()
    foreach ($c in $cases) {
        $isResp = Test-PersonArbitrInRole -Case $c -RoleName 'Respondents' -InnDigits $digits -FioNorm $fioNorm
        $isPl = $false; $isThird = $false; $isOther = $false
        if (-not $isResp) { $isPl = Test-PersonArbitrInRole -Case $c -RoleName 'Plaintiffs' -InnDigits $digits -FioNorm $fioNorm }
        if (-not $isResp -and -not $isPl) { $isThird = Test-PersonArbitrInRole -Case $c -RoleName 'Thirds' -InnDigits $digits -FioNorm $fioNorm }
        if (-not $isResp -and -not $isPl -and -not $isThird) { $isOther = Test-PersonArbitrInRole -Case $c -RoleName 'Others' -InnDigits $digits -FioNorm $fioNorm }

        $role = 'other'
        if ($isResp) { $role = 'respondent' }
        elseif ($isPl) { $role = 'plaintiff' }
        elseif ($isThird) { $role = 'third' }

        $number = [string](Get-Prop $c 'CaseNumber')
        $start = [string](Get-Prop $c 'StartDate')
        $sum = 0.0; $state = ''; $active = $false
        if ($role -eq 'respondent') {
            $respCount++
            if ($detailsLeft -gt 0 -and $number) {
                $detailsLeft--
                $d = Get-PersonArbitrCaseDetail -CaseNumber $number
                $sum = [double]$d.sum
                $state = [string]$d.state
                $active = [bool]$d.active
            }
            $respSum += $sum
            if ($active) { $respActive++ }
            $items += @{
                number = $number
                date   = $start
                court  = [string](Get-Prop $c 'Court')
                role   = 'ответчик'
                type   = [string](Get-Prop $c 'CaseType')
                sum    = [math]::Round($sum, 2)
                state  = $state
                active = $active
            }
        } elseif ($role -eq 'plaintiff') { $plCount++ }
        else { $otherCount++ }
    }

    $detail = 'Арбитраж (kad.arbitr.ru): ответчик — ' + $respCount + ' дел на сумму ' + (Format-Num $respSum 2) +
        ' ₽ (в производстве: ' + $respActive + '); истец — ' + $plCount + '; прочие — ' + $otherCount
    return New-PersonSourceOutcome -Key 'arbitration' -Title $title -Status 'found' `
        -Detail $detail -Link $link -Query $searchVal `
        -Extra @{
            respondentCount  = $respCount
            respondentSum    = [math]::Round($respSum, 2)
            respondentActive = $respActive
            plaintiffCount   = $plCount
            otherCount       = $otherCount
            total            = $cases.Count
            items            = $items
        }
}

# ---------------------------------------------------------------- ЧЕКО (резерв открытых реестров по ИНН)

function Get-PersonChekoRegistries {
    param([string]$Inn)
    $res = @{}
    $digits = ([string]$Inn -replace '[^\d]', '')
    if ($digits.Length -ne 12) { return $res }

    $r = $null
    try { $r = Invoke-ExternalHttp -Url ('https://checko.ru/person/' + $digits) -Method 'GET' -TimeoutSec 20 } catch { return $res }
    if ($null -eq $r -or -not $r.ok) { return $res }
    $body = [string]$r.text
    if ([string]::IsNullOrWhiteSpace($body) -or $body.Length -lt 3000) { return $res }

    $ctx = {
        param([int]$Index, [int]$Len)
        $start = [Math]::Max(0, $Index - 70)
        $end = [Math]::Min($body.Length, $Index + $Len)
        if ($start -ge $end) { return '' }
        return $body.Substring($start, $end - $start)
    }

    $hit = [regex]::Match($body, 'реестр банкротств', 'IgnoreCase')
    if ($hit.Success) {
        $c = & $ctx $hit.Index $hit.Length
        $res['bankruptcy'] = -not [regex]::IsMatch($c, '(?i)Не\s+(?:входит|входил|является)')
    }
    foreach ($key in @('disqualified', 'suppliers', 'sanctions')) {
        $phrase = 'реестр дисквалифицированных лиц'
        if ($key -eq 'suppliers') { $phrase = 'реестр недобросовестных поставщиков' }
        elseif ($key -eq 'sanctions') { $phrase = 'санкционные списки' }
        $m = [regex]::Match($body, [regex]::Escape($phrase), 'IgnoreCase')
        if ($m.Success) {
            $c = & $ctx $m.Index $m.Length
            $res[$key] = -not ($c -match '(?i)Не\s+входит')
        }
    }
    return $res
}
# __PERSON_SOURCES_PART3__

