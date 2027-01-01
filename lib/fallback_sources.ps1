# -*- coding: utf-8 -*-
# Дополнительные источники проверки: ЧЕККО (api.checko.ru) и bank-checkup.com.
#
# Зачем: в «Настройки и ключи» можно задать основные API-ключи (агрегатор,
# ЕФРСБ, 115-ФЗ). Если соответствующий основной ключ не задан, платформа
# использует дополнительные источники:
#   - ЧЕККО (ключ checko) — карточка организации: реквизиты, руководитель,
#     учредители, недостоверность, массовость;
#   - bank-checkup.com (логин и пароль bankCheckupEmail / bankCheckupPassword) —
#     ЕФРСБ (банкротство, намерение), арбитражные дела, исполнительные
#     производства (ФССП).
# Когда не заданы и дополнительные ключи, остаётся открытый ЕГРЮЛ (только
# реквизиты, остальные блоки помечаются «не проверено»).
#
# Ключи хранятся локально в data/settings.json (keys) и в журналы/отчёты не пишутся.
# Форматы ответов сверены с рабочими сервисами (2026-12): ЧЕККО — REST v2,
# ключ параметром key; bank-checkup — JWT-логин (form: username, password),
# cookie bv_auth, POST /api/inn-checks, GET /api/inn-checks/{id}.

$script:CheckoBase = 'https://api.checko.ru/v2'
$script:BankCheckupBase = 'https://bank-checkup.com'
$script:BankCheckupJar = $null
$script:BankCheckupLoggedIn = $false

# ---------- настройки ----------

function Test-CheckoConfigured {
    return (Test-ApiKeyConfigured 'checko')
}

function Test-BankCheckupConfigured {
    return ((Test-ApiKeyConfigured 'bankCheckupEmail') -and (Test-ApiKeyConfigured 'bankCheckupPassword'))
}

function Test-MainApiKeysConfigured {
    if (Test-ApiKeyConfigured 'aggregator') { return $true }
    if (Test-ApiKeyConfigured 'fedresurs') { return $true }
    if (Test-ApiKeyConfigured 'aml') { return $true }
    return $false
}

# Карточка организации: если задан ключ ЧЕККО — берём из ЧЕККО.
# Основной контур (агрегатор) в этой сборке не подключён (заглушка
# Invoke-AggregatorQuery), поэтому ключ агрегатора не блокирует ЧЕККО;
# если ключа ЧЕККО нет — используется открытый ЕГРЮЛ (только реквизиты).
function Test-UseCheckoForCompany {
    return (Test-CheckoConfigured)
}

# ЕФРСБ (банкротство/намерение), арбитраж, ФССП: если заданы логин и пароль
# bank-checkup — берём из bank-checkup (основной ЕФРСБ-контур пока не подключён).
function Test-UseBankCheckupForFedresurs {
    return (Test-BankCheckupConfigured)
}

# ---------- HTTP ----------

# Единый HTTP-запрос (GET/POST) с поддержкой cookie. Ответ читаем как UTF-8.
# Возвращает @{ ok; status; text; error }.
function Invoke-ExternalHttp {
    param(
        [Parameter(Mandatory)][string]$Url,
        [string]$Method = 'GET',
        [string]$Body = '',
        [string]$ContentType = '',
        [System.Net.CookieContainer]$Cookies = $null,
        [int]$TimeoutSec = 30
    )
    $res = @{ ok = $false; status = 0; text = ''; error = '' }
    try {
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch { }
        }
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Method = $Method
        $req.Timeout = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.UserAgent = 'AntiriskKompleks/' + $(if ($script:AppVersion) { [string]$script:AppVersion } else { '2.4.0' })
        $req.Accept = 'application/json, text/plain, */*'
        if ($null -ne $Cookies) { $req.CookieContainer = $Cookies }
        if ($Body -ne '') {
            $ct = $ContentType
            if (-not $ct) { $ct = 'application/x-www-form-urlencoded' }
            $req.ContentType = $ct
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
            $req.ContentLength = $bytes.Length
            $rs = $req.GetRequestStream()
            $rs.Write($bytes, 0, $bytes.Length)
            $rs.Close()
        }
        $resp = $req.GetResponse()
        try {
            $res.status = [int]$resp.StatusCode
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $res.text = $sr.ReadToEnd()
            $sr.Close()
        } finally { $resp.Close() }
        $res.ok = ($res.status -ge 200 -and $res.status -lt 300)
    } catch [System.Net.WebException] {
        $we = $_.Exception
        if ($null -ne $we.Response) {
            try {
                $res.status = [int]$we.Response.StatusCode
                $sr = New-Object System.IO.StreamReader($we.Response.GetResponseStream(), [System.Text.Encoding]::UTF8)
                $res.text = $sr.ReadToEnd()
                $sr.Close()
            } catch { }
        }
        $res.error = $we.Message
    } catch {
        $res.error = $_.Exception.Message
    }
    return $res
}

# Чтение списочного поля: возвращает массив без «сворачивания» PowerShell.
# ВАЖНО: Get-Prop при возврате разворачивает одиночный массив в элемент, а
# пустой — в $null; для массивных полей API (Руковод, Учред.ФЛ, ЕФРСБ, items)
# это теряет данные. Get-PropList читает значение напрямую и нормализует в массив.
function Get-PropList {
    param($Obj, [string]$Name)
    $v = $null
    if ($null -eq $Obj) { return ,@() }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { $v = $Obj[$Name] }
    } else {
        $p = $Obj.PSObject.Properties[$Name]
        if ($null -ne $p) { $v = $p.Value }
    }
    if ($null -eq $v) { return ,@() }
    if ($v -is [string] -or $v -is [System.Collections.IDictionary]) { return ,@($v) }
    if ($v -is [System.Collections.IEnumerable]) {
        $arr = @()
        foreach ($x in $v) { $arr += ,$x }
        return ,$arr
    }
    return ,@($v)
}

# Число из значения API (число, строка, пустое) — всегда double, без исключений.
function ConvertTo-NumberOrZero {
    param($Value)
    if ($null -eq $Value) { return 0.0 }
    $s = ([string]$Value).Trim()
    if (-not $s) { return 0.0 }
    $s2 = ($s -replace '\s', '') -replace ',', '.'
    try { return [double]::Parse($s2, [System.Globalization.CultureInfo]::InvariantCulture) } catch { return 0.0 }
}

# ---------- ЧЕККО (api.checko.ru, REST v2) ----------

# Единый вызов API ЧЕККО. Возвращает data (hashtable) или $null при ошибке/без ключа.
function Invoke-Checko {
    param([Parameter(Mandatory)][string]$Method, [hashtable]$Params = @{})

    $key = Get-ApiKey 'checko'
    if ([string]::IsNullOrWhiteSpace($key)) { return $null }

    # ВАЖНО: URL через -f: в строке "$base/$Method?key=" PowerShell неоднозначно
    # разбирает $Method и ?key, и адрес собирается неверно.
    $url = '{0}/{1}?key={2}' -f $script:CheckoBase, $Method, [Uri]::EscapeDataString($key)
    foreach ($k in $Params.Keys) {
        $v = [string]$Params[$k]
        if ($v -ne '') {
            $url += '&' + [Uri]::EscapeDataString([string]$k) + '=' + [Uri]::EscapeDataString($v)
        }
    }

    $r = Invoke-ExternalHttp -Url $url -TimeoutSec 40
    if (-not $r.ok) { return $null }
    $j = $null
    try { $j = $r.text | ConvertFrom-Json } catch { return $null }
    if ($null -eq $j) { return $null }
    if ($null -ne $j.meta -and ([string]$j.meta.status) -eq 'error') { return $null }
    if ($null -eq $j.data) { return $null }

    return (ConvertTo-HashtableDeep $j.data)
}

# Карточка организации из ЧЕККО -> структура company платформы.
# Возвращает hashtable или $null (если ключ не задан / сервис не ответил).
function Get-CheckoCompanyCard {
    param([string]$Inn = '', [string]$Ogrn = '')

    if ($Ogrn -and -not $Inn) {
        $d = Invoke-Checko -Method 'company' -Params @{ ogrn = $Ogrn }
    } else {
        $d = Invoke-Checko -Method 'company' -Params @{ inn = $Inn }
    }
    if ($null -eq $d) { return $null }
    $Inn = [string](Get-Prop $d 'ИНН')

    $st = Get-Prop $d 'Статус'
    $stName = ''
    if ($null -ne $st) { $stName = [string](Get-Prop $st 'Наим') }
    $status = 'ACTIVE'; $statusText = 'Действующая'
    if ($stName -match '(?i)ликвидац') { $status = 'LIQUIDATING'; $statusText = 'В стадии ликвидации' }
    elseif ($stName -match '(?i)не действ|прекращ|исключ') { $status = 'LIQUIDATED'; $statusText = 'Прекратила деятельность' }

    $adr = Get-Prop $d 'ЮрАдрес'
    $address = ''; $addrNedo = $false; $addressMass = 0
    if ($null -ne $adr) {
        $address = [string](Get-Prop $adr 'АдресРФ')
        $addrNedo = [bool](Get-Prop $adr 'Недост')
        # МассАдрес: false (не массовый) либо массив ОГРН организаций по адресу
        $maList = Get-PropList $adr 'МассАдрес'
        if ($maList.Count -gt 0 -and -not ($maList[0] -is [bool])) { $addressMass = $maList.Count }
    }

    $okved = Get-Prop $d 'ОКВЭД'
    $okvedCode = ''; $okvedName = ''
    if ($null -ne $okved) {
        $okvedCode = [string](Get-Prop $okved 'Код')
        $okvedName = [string](Get-Prop $okved 'Наим')
    }

    $cap = Get-Prop $d 'УстКап'
    $charterCapital = 0.0
    if ($null -ne $cap) { $charterCapital = ConvertTo-NumberOrZero (Get-Prop $cap 'Сумма') }

    $employees = [int](ConvertTo-NumberOrZero (Get-Prop $d 'СЧР'))

    $invalid = @()
    if ([bool](Get-Prop $d 'НедобПост')) { $invalid += 'ЕГРЮЛ: запись о недостоверности сведений' }
    $ndz = Get-PropList $d 'НедобПостЗап'
    if ($ndz.Count -gt 0) {
        foreach ($e in $ndz) {
            if ($null -eq $e) { continue }
            if ($e -is [string]) { $invalid += $e; continue }
            $txt = ''
            foreach ($k in @('НаимПоказат', 'Показатель', 'Наименование', 'Текст', 'Признак')) {
                $v = [string](Get-Prop $e $k)
                if ($v) { $txt = $v; break }
            }
            if (-not $txt) { $txt = ($e | ConvertTo-Json -Depth 3 -Compress) }
            $invalid += $txt
        }
    }
    if ($addrNedo) { $invalid += 'ЕГРЮЛ: адрес недостоверен' }

    $director = @{ fio = ''; inn = ''; birthDate = ''; share = 0 }
    $massDirector = 0
    $rukovod = Get-PropList $d 'Руковод'
    $r0 = $null
    foreach ($r in $rukovod) { if ($null -ne $r) { $r0 = $r; break } }
    if ($null -ne $r0) {
        $director['fio'] = [string](Get-Prop $r0 'ФИО')
        $director['inn'] = [string](Get-Prop $r0 'ИНН')
        if ([bool](Get-Prop $r0 'Недост')) { $invalid += 'ЕГРЮЛ: сведения о руководителе недостоверны' }
        $sr = Get-PropList $r0 'СвязРуковод'
        $links = 0
        foreach ($z in $sr) { if ($null -ne $z -and [string]$z -ne '') { $links++ } }
        $massDirector = $links + 1
        if ([bool](Get-Prop $r0 'МассРуковод') -or [bool](Get-Prop $d 'МассРуковод')) {
            if ($massDirector -lt 10) { $massDirector = 10 }
        }
    }

    $founders = @()
    $uchred = Get-Prop $d 'Учред'
    if ($null -ne $uchred) {
        foreach ($f in (Get-PropList $uchred 'ФЛ')) {
            if ($null -eq $f) { continue }
            $fio = [string](Get-Prop $f 'ФИО')
            if (-not $fio) { continue }
            $share = 0.0
            $dolya = Get-Prop $f 'Доля'
            if ($null -ne $dolya) {
                $share = ConvertTo-NumberOrZero (Get-Prop $dolya 'Процент')
                if ($share -le 0) { $share = ConvertTo-NumberOrZero (Get-Prop $dolya 'Номинал') }
            }
            $founders += @{ fio = $fio; inn = [string](Get-Prop $f 'ИНН'); birthDate = ''; share = $share; type = 'person' }
        }
        foreach ($grpKey in @('РосОрг', 'ИнОрг')) {
            foreach ($f in (Get-PropList $uchred $grpKey)) {
                if ($null -eq $f) { continue }
                $nm = [string](Get-Prop $f 'НаимСокр')
                if (-not $nm) { $nm = [string](Get-Prop $f 'НаимПолн') }
                if (-not $nm) { continue }
                $share = 0.0
                $dolya = Get-Prop $f 'Доля'
                if ($null -ne $dolya) {
                    $share = ConvertTo-NumberOrZero (Get-Prop $dolya 'Процент')
                    if ($share -le 0) { $share = ConvertTo-NumberOrZero (Get-Prop $dolya 'Номинал') }
                }
                $founders += @{ fio = ''; inn = ''; birthDate = ''; share = $share; type = 'legal'; name = $nm; innLegal = [string](Get-Prop $f 'ИНН') }
            }
        }
    }

    $massFounder = 0
    if ([bool](Get-Prop $d 'МассУчред')) { $massFounder = 1 }

    # Связанные компании (группа): организации из связей руководителя и учредителей.
    # ЧЕККО отдаёт перечни ОГРН: СвязРуковод — где лицо руководит, СвязУчред — где оно учредитель.
    # Собственная организация в список не попадает; учредители-юрлица добавляются с долей участия.
    $ownOgrn = [string](Get-Prop $d 'ОГРН')
    $linkedMap = @{}
    $linkedOrder = New-Object System.Collections.ArrayList
    $addLinked = {
        param([string]$Key, [string]$OgrnVal, [string]$InnVal, [string]$NameVal, [string]$Relation)
        if (-not $Key) { return }
        if ($OgrnVal -and $ownOgrn -and $OgrnVal -eq $ownOgrn) { return }
        if (-not $linkedMap.ContainsKey($Key)) {
            $linkedMap[$Key] = @{ ogrn = $OgrnVal; inn = $InnVal; name = $NameVal; relations = @() }
            [void]$linkedOrder.Add($Key)
        } else {
            if (-not $linkedMap[$Key].inn -and $InnVal) { $linkedMap[$Key].inn = $InnVal }
            if (-not $linkedMap[$Key].name -and $NameVal) { $linkedMap[$Key].name = $NameVal }
        }
        if ($Relation -and (@($linkedMap[$Key].relations) -notcontains $Relation)) {
            $linkedMap[$Key].relations = @($linkedMap[$Key].relations) + $Relation
        }
    }
    $addOgrnList = {
        param($Values, [string]$Relation)
        foreach ($v in @($Values)) {
            if ($null -eq $v) { continue }
            foreach ($part in ([string]$v -split '\s+')) {
                $o = $part.Trim()
                if ($o -match '^\d{13}$' -or $o -match '^\d{15}$') {
                    & $addLinked ('OGRN:' + $o) $o '' '' $Relation
                }
            }
        }
    }
    foreach ($r in $rukovod) {
        if ($null -eq $r) { continue }
        $rfio = [string](Get-Prop $r 'ФИО')
        if (-not $rfio) { continue }
        & $addOgrnList (Get-PropList $r 'СвязРуковод') ('руководитель — ' + $rfio)
        & $addOgrnList (Get-PropList $r 'СвязУчред') ('учредитель — ' + $rfio)
    }
    if ($null -ne $uchred) {
        foreach ($f in (Get-PropList $uchred 'ФЛ')) {
            if ($null -eq $f) { continue }
            $ffio = [string](Get-Prop $f 'ФИО')
            if (-not $ffio) { continue }
            & $addOgrnList (Get-PropList $f 'СвязУчред') ('учредитель — ' + $ffio)
            & $addOgrnList (Get-PropList $f 'СвязРуковод') ('руководитель — ' + $ffio)
        }
        foreach ($grpKey in @('РосОрг', 'ИнОрг')) {
            foreach ($f in (Get-PropList $uchred $grpKey)) {
                if ($null -eq $f) { continue }
                $nm = [string](Get-Prop $f 'НаимСокр')
                if (-not $nm) { $nm = [string](Get-Prop $f 'НаимПолн') }
                $finn = [string](Get-Prop $f 'ИНН')
                $fogrn = [string](Get-Prop $f 'ОГРН')
                if (-not $nm -and -not $finn -and -not $fogrn) { continue }
                $shareVal = 0.0
                $dolyaF = Get-Prop $f 'Доля'
                if ($null -ne $dolyaF) { $shareVal = ConvertTo-NumberOrZero (Get-Prop $dolyaF 'Процент') }
                $relText = 'учредитель (юрлицо)'
                if ($nm) { $relText = $relText + ' — ' + $nm }
                if ($shareVal -gt 0) { $relText = $relText + ' (доля ' + $shareVal.ToString('0.##') + '%)' }
                $keyF = ''
                if ($fogrn -match '^\d{13}$' -or $fogrn -match '^\d{15}$') { $keyF = 'OGRN:' + $fogrn }
                elseif ($finn) { $keyF = 'INN:' + $finn }
                if ($keyF) { & $addLinked $keyF $fogrn $finn $nm $relText }
            }
        }
    }
    $linkedOrgs = @()
    foreach ($lk in $linkedOrder) {
        $le = $linkedMap[$lk]
        $linkedOrgs += @{ ogrn = [string]$le.ogrn; inn = [string]$le.inn; name = [string]$le.name; relations = @($le.relations) }
    }

    # ЕФРСБ из карточки: в сообщениях ищем признаки банкротства и намерения.
    $fed = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
    $hasFed = $false
    $hasEfrsbKey = $false
    if ($d -is [System.Collections.IDictionary]) { $hasEfrsbKey = $d.Contains('ЕФРСБ') }
    if ($hasEfrsbKey) {
        $hasFed = $true
        foreach ($e in (Get-PropList $d 'ЕФРСБ')) {
            if ($null -eq $e) { continue }
            $txt = ''
            if ($e -is [string]) { $txt = $e } else { $txt = ($e | ConvertTo-Json -Depth 4 -Compress) }
            $dt = ''
            if ($e -is [System.Collections.IDictionary]) {
                foreach ($k in @('Дата', 'date')) { $v = [string](Get-Prop $e $k); if ($v) { $dt = $v; break } }
            }
            if ($txt -match '(?i)банкрот|конкурсн|наблюдени|внешн\S*\s+управлен|финансов\S*\s+оздоровлен') {
                $fed['bankruptcy'] = $true
                if (-not $fed['date'] -and $dt) { $fed['date'] = $dt }
                if (-not $fed['procedure']) { $fed['procedure'] = 'сообщение ЕФРСБ' }
            } elseif ($txt -match '(?i)намерени') {
                $fed['intent'] = $true
                if (-not $fed['date'] -and $dt) { $fed['date'] = $dt }
            }
        }
    }

    $company = @{
        inn              = $Inn
        ogrn             = [string](Get-Prop $d 'ОГРН')
        kpp              = [string](Get-Prop $d 'КПП')
        name             = [string](Get-Prop $d 'НаимПолн')
        shortName        = [string](Get-Prop $d 'НаимСокр')
        status           = $status
        statusText       = $statusText
        registrationDate = [string](Get-Prop $d 'ДатаРег')
        address          = $address
        addressMass      = $addressMass
        okved            = $okvedCode
        okvedName        = $okvedName
        charterCapital   = $charterCapital
        employees        = $employees
        director         = $director
        founders         = $founders
        invalidEntries   = $invalid
        liquidation      = ($status -eq 'LIQUIDATED' -or $status -eq 'LIQUIDATING')
        massDirector     = $massDirector
        massFounder      = $massFounder
        phone            = ''
        phoneCount       = 0
        financials       = @{}
        tax              = @{ burden = 0; industryBurden = 0; vatShare = 0; avgSalary = 0; industrySalary = 0; regime = ''; lastReportYear = 0 }
        fedresurs        = $fed
        linkedOrgs       = $linkedOrgs
        source           = 'ЧЕККО'
        partial          = $true
        hasFinancials    = $false
        hasTax           = $false
        hasMass          = $true
        hasFounders      = $true
        hasFedresurs     = $hasFed
    }
    return $company
}

# Дополнительный путь получения карточки организации (ЧЕККО) — когда основной
# ключ агрегатора не задан, а ключ ЧЕККО указан в настройках.
function Get-AdditionalCompanySource {
    param([string]$Inn)
    if (-not (Test-UseCheckoForCompany)) { return $null }
    try {
        $card = Get-CheckoCompanyCard -Inn $Inn
        if ($null -ne $card) { return $card }
    } catch { }
    return $null
}

# ---------- bank-checkup.com (JWT-логин, cookie bv_auth) ----------

function Reset-BankCheckupSession {
    $script:BankCheckupJar = $null
    $script:BankCheckupLoggedIn = $false
}

# Вход в bank-checkup: POST /api/auth/jwt/login (form: username, password).
# Сервер отвечает 204 и ставит HttpOnly-cookie bv_auth; дальше все запросы идут
# с этим cookie (CookieContainer держим в памяти процесса).
function Connect-BankCheckup {
    if ($script:BankCheckupLoggedIn -and $null -ne $script:BankCheckupJar) { return $script:BankCheckupJar }

    $email = Get-ApiKey 'bankCheckupEmail'
    $password = Get-ApiKey 'bankCheckupPassword'
    if ([string]::IsNullOrWhiteSpace($email) -or [string]::IsNullOrWhiteSpace($password)) { return $null }

    $jar = New-Object System.Net.CookieContainer
    $body = 'username={0}&password={1}' -f [Uri]::EscapeDataString($email), [Uri]::EscapeDataString($password)
    $r = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/auth/jwt/login') -Method 'POST' -Body $body -ContentType 'application/x-www-form-urlencoded' -Cookies $jar -TimeoutSec 40
    if (-not $r.ok) { return $null }

    $hasCookie = $false
    try {
        $cookies = $jar.GetCookies([Uri]($script:BankCheckupBase))
        foreach ($c in $cookies) { if ($c.Name -eq 'bv_auth') { $hasCookie = $true; break } }
    } catch { }
    if (-not $hasCookie) { return $null }

    $script:BankCheckupJar = $jar
    $script:BankCheckupLoggedIn = $true
    return $jar
}

# Проверка по ИНН в bank-checkup: POST /api/inn-checks {identifier, country:'RU'},
# затем ждём статус completed и читаем versions[0].registry. Возвращает registry
# (hashtable) или $null.
function Get-BankCheckupRegistry {
    param([string]$Inn, [int]$TimeoutSec = 60)

    $jar = Connect-BankCheckup
    if ($null -eq $jar) { return $null }

    $body = @{ identifier = $Inn; country = 'RU' } | ConvertTo-Json -Compress
    $r = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/inn-checks') -Method 'POST' -Body $body -ContentType 'application/json' -Cookies $jar -TimeoutSec 40
    if (-not $r.ok) {
        if ($r.status -eq 401) { Reset-BankCheckupSession }
        return $null
    }

    $created = $null
    try { $created = $r.text | ConvertFrom-Json } catch { return $null }
    if ($null -eq $created) { return $null }

    $checkId = ''
    if ($null -ne $created.id) { $checkId = [string]$created.id }
    if (-not $checkId -and $null -ne $created.check_id) { $checkId = [string]$created.check_id }
    if (-not $checkId) { return $null }

    $check = $null
    if ($null -ne $created.status -and ([string]$created.status) -eq 'completed') { $check = $created }

    $deadline = [datetime]::Now.AddSeconds($TimeoutSec)
    while ($null -eq $check -and [datetime]::Now -lt $deadline) {
        Start-Sleep -Milliseconds 1500
        $g = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/inn-checks/' + $checkId) -Method 'GET' -Cookies $jar -TimeoutSec 30
        if (-not $g.ok) {
            if ($g.status -eq 401) { Reset-BankCheckupSession; return $null }
            continue
        }
        $cur = $null
        try { $cur = $g.text | ConvertFrom-Json } catch { continue }
        if ($null -eq $cur) { continue }
        $st = ''
        if ($null -ne $cur.status) { $st = [string]$cur.status }
        if ($st -eq 'error') { return $null }
        if ($st -eq 'completed') { $check = $cur; break }
    }
    if ($null -eq $check) { return $null }

    $h = ConvertTo-HashtableDeep $check
    $versions = Get-PropList $h 'versions'
    $v0 = $null
    foreach ($v in $versions) { if ($null -ne $v) { $v0 = $v; break } }
    if ($null -eq $v0) { return $null }
    $reg = Get-Prop $v0 'registry'
    if ($null -eq $reg) { return $null }
    return $reg
}

# Переносит данные bank-checkup в компанию: ЕФРСБ (банкротство, намерение) и
# признак того, что ЕФРСБ проверен. Возвращает сводку для журнала/фактов.
function Merge-BankCheckupRegistry {
    param($Company, $Registry)

    $out = @{ ok = $false; bankruptcy = $false; intent = $false; legalCases = 0; legalCasesSum = 0; enforcements = 0; enforcementsDebt = 0; arbitration = $null }
    if ($null -eq $Company -or $null -eq $Registry) { return $out }

    $fed = Get-Prop $Company 'fedresurs'
    if ($null -eq $fed) {
        $fed = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
        $Company['fedresurs'] = $fed
    }

    $bk = Get-Prop $Registry 'bankruptcy'
    if ($null -ne $bk) {
        $bkItems = Get-PropList $bk 'items'
        $bkTotal = [int](ConvertTo-NumberOrZero (Get-Prop $bk 'total'))
        if ($bkTotal -le 0) {
            foreach ($it in $bkItems) { if ($null -ne $it) { $bkTotal++ } }
        }
        if ($bkTotal -gt 0) {
            $fed['bankruptcy'] = $true
            $first = $null
            foreach ($it in $bkItems) { if ($null -ne $it) { $first = $it; break } }
            if ($null -ne $first) {
                $title = ''
                foreach ($k in @('title', 'decision', 'procedure', 'typeName', 'kindCode')) {
                    $v = [string](Get-Prop $first $k)
                    if ($v) { $title = $v; break }
                }
                if (-not $fed['procedure'] -and $title) { $fed['procedure'] = $title }
                $cn = [string](Get-Prop $first 'caseNumber')
                if (-not $fed['caseNumber'] -and $cn) { $fed['caseNumber'] = $cn }
                $dd = [string](Get-Prop $first 'date')
                if (-not $fed['date'] -and $dd) { $fed['date'] = $dd }
            }
            if (-not $fed['procedure']) { $fed['procedure'] = 'сообщение ЕФРСБ о банкротстве' }
        }
    }

    $fr = Get-Prop $Registry 'fedresurs'
    if ($null -ne $fr) {
        foreach ($it in (Get-PropList $fr 'items')) {
            if ($null -eq $it) { continue }
            $kind = [string](Get-Prop $it 'kindCode')
            $title = [string](Get-Prop $it 'title')
            # IB-20 — намерение ДОЛЖНИКА (самого субъекта) обратиться с заявлением о
            # банкротстве. Намерение кредитора (CreditorIntentionGoToCourt) и сообщения
            # о чужих должниках (publishedBySubject=false) не учитываем.
            if ($kind -match '(?i)creditor' -or $title -match '(?i)кредитор') { continue }
            $isIntent = ($kind -match '(?i)debtor.*intent') -or ($title -match '(?i)намерени')
            if (-not $isIntent) { continue }
            $pubOk = $true
            $pub = Get-Prop $it 'publishedBySubject'
            if ($null -ne $pub) { $pubOk = [bool]$pub }
            if ($pubOk) {
                $fed['intent'] = $true
                $dd = [string](Get-Prop $it 'date')
                if (-not $fed['date'] -and $dd) { $fed['date'] = $dd }
            }
        }
    }

    $Company['hasFedresurs'] = $true

    # Арбитражные дела: не только общее число, но и разбор по ролям (ответчик / истец).
    # bank-checkup отдаёт items: number, date, court, role ('defendant'/'plaintiff'),
    # claim, outcome, active, url. Сводка кладётся в $Company['legalCases'].
    $arb = @{ checked = $false; source = 'bank-checkup'; total = 0; totalClaim = 0.0; defendantCount = 0; defendantSum = 0.0; defendantActive = 0; plaintiffCount = 0; plaintiffSum = 0.0; items = @() }
    $lc = Get-Prop $Registry 'legalCases'
    if ($null -ne $lc) {
        $arb.checked = $true
        $arb.total = [int](ConvertTo-NumberOrZero (Get-Prop $lc 'total'))
        $arb.totalClaim = ConvertTo-NumberOrZero (Get-Prop $lc 'totalClaim')
        $out.legalCases = $arb.total
        $out.legalCasesSum = $arb.totalClaim
        $dCount = 0; $dSum = 0.0; $dActive = 0; $pCount = 0; $pSum = 0.0
        $arbList = New-Object System.Collections.ArrayList
        foreach ($it in (Get-PropList $lc 'items')) {
            if ($null -eq $it) { continue }
            $role = [string](Get-Prop $it 'role')
            $claim = ConvertTo-NumberOrZero (Get-Prop $it 'claim')
            $active = [bool](Get-Prop $it 'active')
            if ($role -match '(?i)defend|ответч') { $dCount++; $dSum += $claim; if ($active) { $dActive++ } }
            elseif ($role -match '(?i)plain|ист') { $pCount++; $pSum += $claim }
            [void]$arbList.Add(@{
                number  = [string](Get-Prop $it 'number')
                date    = [string](Get-Prop $it 'date')
                court   = [string](Get-Prop $it 'court')
                role    = $role
                claim   = [math]::Round($claim, 2)
                outcome = [string](Get-Prop $it 'outcome')
                active  = $active
                url     = [string](Get-Prop $it 'url')
            })
        }
        if ($arb.total -le 0 -and $arbList.Count -gt 0) { $arb.total = $arbList.Count }
        $arb.defendantCount = $dCount
        $arb.defendantSum = [math]::Round($dSum, 2)
        $arb.defendantActive = $dActive
        $arb.plaintiffCount = $pCount
        $arb.plaintiffSum = [math]::Round($pSum, 2)
        $arb.items = @($arbList.ToArray())
    }
    $Company['legalCases'] = $arb
    $out.arbitration = $arb
    # Исполнительные производства ФССП: bank-checkup отдаёт items: number, date,
    # department, subject, debt, remaining, document; сводка кладётся в $Company['enforcements'].
    $enfSum = @{ checked = $false; source = 'bank-checkup'; total = 0; totalDebt = 0.0; remainingDebt = 0.0; items = @() }
    $enf = Get-Prop $Registry 'enforcements'
    if ($null -ne $enf) {
        $enfSum.checked = $true
        $enfSum.total = [int](ConvertTo-NumberOrZero (Get-Prop $enf 'total'))
        $enfSum.totalDebt = [math]::Round((ConvertTo-NumberOrZero (Get-Prop $enf 'totalDebt')), 2)
        $enfSum.remainingDebt = [math]::Round((ConvertTo-NumberOrZero (Get-Prop $enf 'remainingDebt')), 2)
        $enfList = New-Object System.Collections.ArrayList
        foreach ($it in (Get-PropList $enf 'items')) {
            if ($null -eq $it) { continue }
            [void]$enfList.Add(@{
                number     = [string](Get-Prop $it 'number')
                date       = [string](Get-Prop $it 'date')
                department = [string](Get-Prop $it 'department')
                subject    = [string](Get-Prop $it 'subject')
                debt       = [math]::Round((ConvertTo-NumberOrZero (Get-Prop $it 'debt')), 2)
                remaining  = [math]::Round((ConvertTo-NumberOrZero (Get-Prop $it 'remaining')), 2)
                document   = [string](Get-Prop $it 'document')
            })
        }
        if ($enfSum.total -le 0 -and $enfList.Count -gt 0) { $enfSum.total = $enfList.Count }
        $enfSum.items = @($enfList.ToArray())
        $out.enforcements = $enfSum.total
        $out.enforcementsDebt = $enfSum.totalDebt
    }
    $Company['enforcements'] = $enfSum
    $out.enforcementsData = $enfSum

    $out.bankruptcy = [bool]$fed['bankruptcy']
    $out.intent = [bool]$fed['intent']
    $out.ok = $true
    return $out
}
