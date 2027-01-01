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
        [hashtable]$Headers = $null,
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
        $req.UserAgent = 'AntiriskKompleks/' + $(if ($script:AppVersion) { [string]$script:AppVersion } else { '2.8.0' })
        $req.Accept = 'application/json, text/plain, */*'
        if ($null -ne $Cookies) { $req.CookieContainer = $Cookies }
        if ($null -ne $Headers) {
            foreach ($hk in @($Headers.Keys)) {
                try {
                    $hname = [string]$hk
                    $hval = [string]$Headers[$hk]
                    if ($hname -ieq 'Referer') { $req.Referer = $hval }
                    elseif ($hname -ieq 'Accept') { $req.Accept = $hval }
                    elseif ($hname -ieq 'User-Agent') { $req.UserAgent = $hval }
                    else { $req.Headers.Add($hname, $hval) }
                } catch { }
            }
        }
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

    $r = Invoke-ExternalHttp -Url $url -TimeoutSec 20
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
    $r = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/auth/jwt/login') -Method 'POST' -Body $body -ContentType 'application/x-www-form-urlencoded' -Cookies $jar -TimeoutSec 15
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
    param([string]$Inn, [int]$TimeoutSec = 25)

    $jar = Connect-BankCheckup
    if ($null -eq $jar) { return $null }

    $body = @{ identifier = $Inn; country = 'RU' } | ConvertTo-Json -Compress
    $r = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/inn-checks') -Method 'POST' -Body $body -ContentType 'application/json' -Cookies $jar -TimeoutSec 20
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
        $g = Invoke-ExternalHttp -Url ($script:BankCheckupBase + '/api/inn-checks/' + $checkId) -Method 'GET' -Cookies $jar -TimeoutSec 15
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
                # статус окончания/прекращения ИП bank-checkup не отдаёт — «нет данных»
                stopDate   = ''
                stopReason = ''
                status     = ''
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

# Гибрид: агрегатор API-ASSIST остаётся основным, а bank-checkup дополняет то,
# чего у агрегатора нет:
#   - ЕФРСБ: намерение должника (IB-20) и признак банкротства из реестра (если
#     агрегатор его не увидел);
#   - арбитраж: текст исхода дела из карточек bank-checkup по номеру дела
#     (агрегатор отдаёт только состояние: «Рассматривается…» / «Рассмотрение
#     дела завершено», bank-checkup — «Требования удовлетворены…» и т. п.).
# Разделы, уже заполненные агрегатором, целиком не заменяются — меняются
# только недостающие поля. Возвращает сводку: @{ outcomeFilled; intent; bankruptcy }.
function Merge-BankCheckupEnrich {
    param($Company, $BankLegalCases, $BankFedresurs)

    $out = @{ outcomeFilled = 0; intent = $false; bankruptcy = $false }
    if ($null -eq $Company) { return $out }

    # --- ЕФРСБ: намерение должника (IB-20) и банкротство, если агрегатор не нашёл ---
    if ($null -ne $BankFedresurs) {
        $fed = Get-Prop $Company 'fedresurs'
        if ($null -eq $fed) {
            $fed = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
            $Company['fedresurs'] = $fed
        }
        if ([bool](Get-Prop $BankFedresurs 'intent') -and -not [bool]$fed['intent']) {
            $fed['intent'] = $true
            $out.intent = $true
        }
        if ([bool](Get-Prop $BankFedresurs 'bankruptcy') -and -not [bool]$fed['bankruptcy']) {
            $fed['bankruptcy'] = $true
            foreach ($k in @('procedure', 'caseNumber', 'date')) {
                $v = [string](Get-Prop $BankFedresurs $k)
                if ($v -and [string]::IsNullOrWhiteSpace([string]$fed[$k])) { $fed[$k] = $v }
            }
            if ([string]::IsNullOrWhiteSpace([string]$fed['procedure'])) { $fed['procedure'] = 'сообщение ЕФРСБ о банкротстве' }
            $out.bankruptcy = $true
        }
    }

    # --- арбитраж: текст исхода из bank-checkup по номеру дела ---
    if ($null -ne $BankLegalCases) {
        $arb = Get-Prop $Company 'legalCases'
        if ($null -ne $arb) {
            $byNum = @{}
            foreach ($bi in (Get-PropList $BankLegalCases 'items')) {
                if ($null -eq $bi) { continue }
                $bn = (([string](Get-Prop $bi 'number')) -replace '\s', '').ToUpperInvariant()
                if (-not $bn) { continue }
                $bo = [string](Get-Prop $bi 'outcome')
                if ($bo) { $byNum[$bn] = $bo }
            }
            if ($byNum.Count -gt 0) {
                foreach ($it in (Get-PropList $arb 'items')) {
                    if ($null -eq $it) { continue }
                    $an = (([string](Get-Prop $it 'number')) -replace '\s', '').ToUpperInvariant()
                    if (-not $an) { continue }
                    if (-not $byNum.ContainsKey($an)) { continue }
                    $bo = [string]$byNum[$an]
                    if (-not $bo) { continue }
                    $cur = [string](Get-Prop $it 'outcome')
                    if ($bo -ne $cur) {
                        $it['outcome'] = $bo
                        $out.outcomeFilled++
                    }
                }
            }
        }
    }

    return $out
}

# ---------- агрегатор API-ASSIST (api-assist.com): основной контур ----------
# Документация: https://api-assist.com (методы /parser/<модуль>/<метод>, HTTP GET).
# Авторизация — параметр key (ключ «агрегатор» из «Настройки и ключи»).
# Используется для арбитража (kad.arbitr), ЕФРСБ (bankrot.fedresurs) и ФССП
# (fssprus.ru). Если ключ агрегатора не задан или сервис не ответил — запасной
# путь bank-checkup (см. Merge-BankCheckupRegistry).
$script:ApiAssistBase = 'https://service.api-assist.com'
# Кэш ответов API-ASSIST и агрегированных разделов по ИНН (1 час): повторная
# проверка того же контрагента не ждёт снова все вызовы агрегатора.
$script:ApiAssistCacheTtlSec = 3600
$script:ApiAssistSourcesTtlSec = 3600
$script:ApiAssistNoCache = $false
$script:ApiAssistNoParallel = $false

# Истинно, если Invoke-ApiAssistGet — настоящая функция из этого файла, а не
# тестовый mock (mock определяется в tests.ps1). Для mock параллельный режим
# и кэш отключаются, чтобы тесты работали с подменёнными ответами.
function Test-ApiAssistRealFunction {
    if ($script:ApiAssistNoParallel) { return $false }
    $cmd = Get-Command Invoke-ApiAssistGet -ErrorAction SilentlyContinue
    if ($null -eq $cmd -or $null -eq $cmd.ScriptBlock) { return $false }
    $file = [string]$cmd.ScriptBlock.File
    if (-not $file) { return $false }
    return ([System.IO.Path]::GetFileName($file) -ieq 'fallback_sources.ps1')
}

# Параллельная загрузка деталей арбитражных дел (details_by_number) в нескольких
# runspace: до 5 потоков, каждый обрабатывает свою часть номеров дел.
# Возвращает hashtable «номер дела -> ответ API» или $null, если параллельный
# режим недоступен (тогда вызывающий код идёт последовательным путём).
function Get-ApiAssistArbitrationDetailsParallel {
    param([string[]]$CaseNumbers)
    $map = @{}
    if ($null -eq $CaseNumbers -or $CaseNumbers.Count -eq 0) { return $map }
    if (-not (Test-ApiAssistRealFunction)) { return $null }
    $root = $script:AppRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Split-Path -Parent $PSScriptRoot }
    $workers = [Math]::Min(5, $CaseNumbers.Count)
    $lists = @()
    for ($i = 0; $i -lt $workers; $i++) { $lists += ,(New-Object System.Collections.ArrayList) }
    for ($i = 0; $i -lt $CaseNumbers.Count; $i++) { [void]$lists[$i % $workers].Add([string]$CaseNumbers[$i]) }
    $jobs = @()
    foreach ($lst in $lists) {
        if ($lst.Count -eq 0) { continue }
        $joined = ($lst.ToArray() -join '|')
        try {
            $ps = [System.Management.Automation.PowerShell]::Create()
            $sb = {
                param($Root, $NumbersStr)
                $script:AppRoot = $Root
                . (Join-Path $Root 'lib\common.ps1')
                . (Join-Path $Root 'lib\store.ps1')
                . (Join-Path $Root 'lib\sources.ps1')
                . (Join-Path $Root 'lib\fallback_sources.ps1')
                $script:ApiAssistNoParallel = $true
                $script:ApiAssistNoCache = $true
                $nums = @($NumbersStr -split '\|')
                $res = @{}
                foreach ($n in $nums) {
                    if ([string]::IsNullOrWhiteSpace($n)) { continue }
                    $r = $null
                    try { $r = Invoke-ApiAssistGet -Path '/parser/arbitr_api/details_by_number' -Query @{ CaseNumber = $n } -TimeoutSec 15 } catch { $r = $null }
                    if ($null -ne $r) { $res[[string]$n] = $r }
                }
                if ($res.Count -eq 0) { return '' }
                return ($res | ConvertTo-Json -Depth 15 -Compress)
            }
            [void]$ps.AddScript($sb).AddArgument($root).AddArgument($joined)
            $handle = $ps.BeginInvoke()
            $jobs += @{ ps = $ps; handle = $handle }
        } catch { }
    }
    foreach ($j in $jobs) {
        try {
            if ($j.handle.AsyncWaitHandle.WaitOne(60000)) {
                $out = $j.ps.EndInvoke($j.handle)
                if ($null -ne $out -and $out.Count -gt 0) {
                    $txt = [string]$out[0]
                    if ($txt) {
                        try {
                            $h = ConvertTo-HashtableDeep ($txt | ConvertFrom-Json)
                            if ($h -is [System.Collections.IDictionary]) {
                                foreach ($k in @($h.Keys)) { $map[[string]$k] = $h[$k] }
                            }
                        } catch { }
                    }
                }
            } else { try { $j.ps.Stop() } catch { } }
        } catch { }
        finally { try { $j.ps.Dispose() } catch { } }
    }
    return $map
}

# Параллельный опрос трёх разделов API-ASSIST по юрлицу (арбитраж, ФССП, ЕФРСБ):
# три runspace работают одновременно, итог — hashtable { arb; enf; fed }.
function Get-ApiAssistSourcesParallel {
    param([string]$Inn)
    $result = @{ arb = $null; enf = $null; fed = $null }
    $root = $script:AppRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Split-Path -Parent $PSScriptRoot }
    $jobs = @()
    foreach ($mode in @('arb', 'enf', 'fed')) {
        try {
            $ps = [System.Management.Automation.PowerShell]::Create()
            $sb = {
                param($Root, $Mode, $Inn)
                $script:AppRoot = $Root
                . (Join-Path $Root 'lib\common.ps1')
                . (Join-Path $Root 'lib\store.ps1')
                . (Join-Path $Root 'lib\sources.ps1')
                . (Join-Path $Root 'lib\fallback_sources.ps1')
                $script:ApiAssistNoCache = $true
                if ($Mode -ne 'arb') { $script:ApiAssistNoParallel = $true }
                $r = $null
                if ($Mode -eq 'arb') { $r = Get-ApiAssistArbitration -Inn $Inn }
                elseif ($Mode -eq 'enf') { $r = Get-ApiAssistEnforcements -Inn $Inn }
                elseif ($Mode -eq 'fed') { $r = Get-ApiAssistFedresurs -Inn $Inn }
                if ($null -eq $r) { return '' }
                return ($r | ConvertTo-Json -Depth 15 -Compress)
            }
            [void]$ps.AddScript($sb).AddArgument($root).AddArgument($mode).AddArgument($Inn)
            $handle = $ps.BeginInvoke()
            $jobs += @{ mode = $mode; ps = $ps; handle = $handle }
        } catch { }
    }
    foreach ($j in $jobs) {
        try {
            if ($j.handle.AsyncWaitHandle.WaitOne(90000)) {
                $out = $j.ps.EndInvoke($j.handle)
                if ($null -ne $out -and $out.Count -gt 0) {
                    $txt = [string]$out[0]
                    if ($txt) {
                        try { $result[$j.mode] = ConvertTo-HashtableDeep ($txt | ConvertFrom-Json) } catch { }
                    }
                }
            } else { try { $j.ps.Stop() } catch { } }
        } catch { }
        finally { try { $j.ps.Dispose() } catch { } }
    }
    return $result
}

# GET к API-ASSIST. Возвращает hashtable ответа или $null при ошибке/без ключа.
# Ключ в URL не логируется. Успешные ответы кэшируются на 1 час (если не
# отключено флагом ApiAssistNoCache — так делают фоновые runspace-потоки).
function Invoke-ApiAssistGet {
    param([string]$Path, [hashtable]$Query = @{}, [int]$TimeoutSec = 15)
    $key = Get-ApiKey 'aggregator'
    if ([string]::IsNullOrWhiteSpace($key)) { return $null }

    $cacheKey = ''
    if (-not $script:ApiAssistNoCache) {
        $cks = @('apiassist:' + $Path)
        foreach ($qk in @($Query.Keys | Sort-Object)) {
            $qv = $Query[$qk]
            if ($null -eq $qv) { continue }
            $cks += ([string]$qk + '=' + [string]$qv)
        }
        $cacheKey = ($cks -join '|')
        try {
            $cached = Get-Cached -Key $cacheKey -TtlSeconds $script:ApiAssistCacheTtlSec
            if ($null -ne $cached) { return (ConvertTo-HashtableDeep $cached) }
        } catch { }
    }

    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add('key=' + [uri]::EscapeDataString($key))
    foreach ($k in @($Query.Keys)) {
        $val = $Query[$k]
        if ($null -eq $val) { continue }
        [void]$parts.Add([uri]::EscapeDataString([string]$k) + '=' + [uri]::EscapeDataString([string]$val))
    }
    $url = $script:ApiAssistBase + $Path + '?' + ($parts.ToArray() -join '&')
    $r = Invoke-ExternalHttp -Url $url -Method 'GET' -TimeoutSec $TimeoutSec
    if ($null -eq $r -or -not $r.ok) { return $null }
    $h = $null
    try { $h = ConvertTo-HashtableDeep ($r.text | ConvertFrom-Json) } catch { return $null }
    if ($null -eq $h) { return $null }
    $err = Get-Prop $h 'error'
    if ($null -ne $err -and ([string]$err) -ne '') { return $null }
    if ($cacheKey) { try { Set-Cached -Key $cacheKey -Value $h } catch { } }
    return $h
}

# Арбитраж (kad.arbitr) по ИНН: поиск дел + детали по делам (сумма иска, состояние).
# Возвращает структуру company.legalCases (как у bank-checkup) или $null при недоступности.
function Get-ApiAssistArbitration {
    param([string]$Inn, [int]$MaxDetails = 25)
    $inn = ($Inn -replace '\s', '').Trim()
    if (-not $inn) { return $null }

    # 1) поиск дел по ИНН участника (до 10 страниц; page возвращает только указанную страницу)
    $cases = New-Object System.Collections.ArrayList
    $pagesCount = 1
    $page = 1
    while ($page -le [Math]::Min([int]$pagesCount, 10)) {
        $q = @{ Inn = $inn; InnType = 'Any' }
        if ($page -gt 1) { $q['page'] = $page }
        $resp = Invoke-ApiAssistGet -Path '/parser/arbitr_api/search' -Query $q
        if ($null -eq $resp) { if ($page -eq 1) { return $null } else { break } }
        $succ = Get-Prop $resp 'Success'
        if ($null -eq $succ -or [int]$succ -ne 1) { if ($page -eq 1) { return $null } else { break } }
        if ($page -eq 1) {
            $pc = Get-Prop $resp 'PagesCount'
            if ($null -ne $pc) { $pagesCount = [int]$pc }
        }
        foreach ($c in (Get-PropList $resp 'Cases')) { if ($null -ne $c) { [void]$cases.Add($c) } }
        $page++
    }

    # 2) роли и список дел, по которым нужны детали (сумма иска, состояние)
    $caseInfos = @()
    $needNumbers = @()
    $detailsLeft = [Math]::Max(0, $MaxDetails)
    foreach ($c in $cases) {
        $isDef = $false; $isPl = $false
        foreach ($p in (Get-PropList $c 'Respondents')) {
            if ($null -ne $p -and ((([string](Get-Prop $p 'Inn')) -replace '\D', '')) -eq $inn) { $isDef = $true }
        }
        foreach ($p in (Get-PropList $c 'Plaintiffs')) {
            if ($null -ne $p -and ((([string](Get-Prop $p 'Inn')) -replace '\D', '')) -eq $inn) { $isPl = $true }
        }
        $role = 'other'
        if ($isDef) { $role = 'defendant' } elseif ($isPl) { $role = 'plaintiff' }
        $number = [string](Get-Prop $c 'CaseNumber')
        $needDet = $false
        if ($number -and ($isDef -or $isPl) -and $detailsLeft -gt 0) {
            $detailsLeft--
            $needDet = $true
            $needNumbers += $number
        }
        $caseInfos += @{ c = $c; role = $role; number = $number; needDet = $needDet }
    }

    # 3) детали: параллельный пул (реальный API) или последовательно (mock/тесты)
    $detailsMap = $null
    if (($needNumbers.Count -gt 1) -and (Test-ApiAssistRealFunction)) {
        $detailsMap = Get-ApiAssistArbitrationDetailsParallel -CaseNumbers $needNumbers
    }

    $items = New-Object System.Collections.ArrayList
    $dCount = 0; $dSum = 0.0; $dActive = 0; $pCount = 0; $pSum = 0.0; $totalClaim = 0.0
    foreach ($ci in $caseInfos) {
        $c = $ci.c; $role = $ci.role; $number = $ci.number
        $claim = 0.0; $outcome = ''; $active = $false
        if ($ci.needDet) {
            $det = $null
            if ($null -ne $detailsMap) {
                if ($detailsMap.ContainsKey([string]$number)) { $det = $detailsMap[[string]$number] }
            } elseif ($number) {
                $det = Invoke-ApiAssistGet -Path '/parser/arbitr_api/details_by_number' -Query @{ CaseNumber = $number } -TimeoutSec 15
            }
            if ($null -ne $det) {
                $dc = $null
                foreach ($x in (Get-PropList $det 'Cases')) { if ($null -ne $x) { $dc = $x; break } }
                if ($null -ne $dc) {
                    $outcome = [string](Get-Prop $dc 'State')
                    $fin = Get-Prop $dc 'Finished'
                    if ($null -ne $fin) { $active = -not [bool]$fin }
                    # сумма иска: ClaimSum первого по дате события с ненулевой суммой
                    # (исходное исковое заявление; уведомления/исп. листы идут позже)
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
                    $claim = $candSum
                }
            }
        }

        $caseId = [string](Get-Prop $c 'CaseId')
        $url = ''
        if ($caseId) { $url = 'https://kad.arbitr.ru/Card/' + $caseId }
        $totalClaim += $claim
        if ($role -eq 'defendant') { $dCount++; $dSum += $claim; if ($active) { $dActive++ } }
        elseif ($role -eq 'plaintiff') { $pCount++; $pSum += $claim }

        [void]$items.Add(@{
            number  = $number
            date    = [string](Get-Prop $c 'StartDate')
            court   = [string](Get-Prop $c 'Court')
            role    = $role
            claim   = [math]::Round($claim, 2)
            outcome = $outcome
            active  = $active
            url     = $url
        })
    }
    $itemsArr = @($items.ToArray() | Sort-Object { $_.date } -Descending)
    return @{
        checked = $true; source = 'API-ASSIST'; total = $itemsArr.Count; totalClaim = [math]::Round($totalClaim, 2)
        defendantCount = $dCount; defendantSum = [math]::Round($dSum, 2); defendantActive = $dActive
        plaintiffCount = $pCount; plaintiffSum = [math]::Round($pSum, 2)
        items = $itemsArr
    }
}

# ФССП (fssprus.ru) по ИНН юрлица: исполнительные производства.
# Возвращает структуру company.enforcements или $null при недоступности.
function Get-ApiAssistEnforcements {
    param([string]$Inn)
    $inn = ($Inn -replace '\s', '').Trim()
    if (-not $inn) { return $null }

    $raw = New-Object System.Collections.ArrayList
    $totalRows = 0; $totalPages = 1; $loadedPages = 1
    $resp = Invoke-ApiAssistGet -Path '/parser/fssp_api/search_ur_by_inn' -Query @{ inn = $inn }
    if ($null -eq $resp) { return $null }
    $done = Get-Prop $resp 'done'
    if ($null -eq $done -or [int]$done -ne 1) { return $null }
    $trc = ConvertTo-NumberOrZero (Get-Prop $resp 'total_rows_count')
    if ($trc -gt 0) { $totalRows = [int]$trc }
    $tpc = ConvertTo-NumberOrZero (Get-Prop $resp 'total_pages_count'); if ($tpc -gt 0) { $totalPages = [int]$tpc }
    $lpc = ConvertTo-NumberOrZero (Get-Prop $resp 'loaded_pages_count'); if ($lpc -gt 0) { $loadedPages = [int]$lpc }
    foreach ($it in (Get-PropList $resp 'result')) { if ($null -ne $it) { [void]$raw.Add($it) } }
    # постраничная выдача: запрос с page возвращает только указанную страницу
    for ($p = $loadedPages + 1; $p -le [Math]::Min($totalPages, 10); $p++) {
        $r2 = Invoke-ApiAssistGet -Path '/parser/fssp_api/search_ur_by_inn' -Query @{ inn = $inn; page = $p }
        if ($null -eq $r2) { break }
        foreach ($it in (Get-PropList $r2 'result')) { if ($null -ne $it) { [void]$raw.Add($it) } }
    }

    $items = New-Object System.Collections.ArrayList
    $totalDebt = 0.0
    foreach ($it in $raw) {
        $subjTitles = New-Object System.Collections.ArrayList
        $debt = 0.0
        foreach ($s in (Get-PropList $it 'subjects')) {
            if ($null -eq $s) { continue }
            $st = [string](Get-Prop $s 'title')
            if ($st) { [void]$subjTitles.Add($st) }
            $debt += ConvertTo-NumberOrZero (Get-Prop $s 'sum')
        }
        $subj = ($subjTitles.ToArray() -join '; ')
        if (-not $subj) { $subj = [string](Get-Prop $it 'document_type') }
        $doc = [string](Get-Prop $it 'document_title')
        if (-not $doc) {
            $dtype = [string](Get-Prop $it 'document_type'); $dnum = [string](Get-Prop $it 'document_num')
            $doc = ($dtype + ' № ' + $dnum).Trim()
        }
        $totalDebt += $debt
        # статус производства (документация API-ASSIST): stop_date / stop_reason
        # заполнены, если производство окончено или прекращено (причина с основанием);
        # у действующего производства этих полей нет.
        $stopDate = ([string](Get-Prop $it 'stop_date')).Trim()
        if ($stopDate -eq '0000-00-00') { $stopDate = '' }
        $stopReason = ([string](Get-Prop $it 'stop_reason')).Trim()
        $enfStatus = 'active'
        if ($stopDate -or $stopReason) { $enfStatus = 'stopped' }
        [void]$items.Add(@{
            number     = [string](Get-Prop $it 'process_title')
            date       = [string](Get-Prop $it 'process_date')
            department = [string](Get-Prop $it 'department_title')
            subject    = $subj
            debt       = [math]::Round($debt, 2)
            remaining  = 0.0
            document   = $doc
            stopDate   = $stopDate
            stopReason = $stopReason
            status     = $enfStatus
        })
    }
    $itemsArr = @($items.ToArray() | Sort-Object { $_.date } -Descending)
    $total = $totalRows
    if ($total -lt $itemsArr.Count) { $total = $itemsArr.Count }
    return @{ checked = $true; source = 'API-ASSIST'; total = [int]$total; totalDebt = [math]::Round($totalDebt, 2); remainingDebt = 0.0; items = $itemsArr }
}

# ЕФРСБ (bankrot.fedresurs) по ИНН: должник в реестре (банкротство), последнее
# сообщение (процедура, дата) и номер дела. Возвращает hashtable или $null.
function Get-ApiAssistFedresurs {
    param([string]$Inn)
    $inn = ($Inn -replace '\s', '').Trim()
    if (-not $inn) { return $null }
    $resp = Invoke-ApiAssistGet -Path '/parser/fedresurs_api/search_ur' -Query @{ orgCode = $inn }
    if ($null -eq $resp) { return $null }
    $succ = Get-Prop $resp 'success'
    if ($null -eq $succ -or [int]$succ -ne 1) { return $null }
    $out = @{ checked = $true; source = 'API-ASSIST'; bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
    $rec = $null
    foreach ($r in (Get-PropList $resp 'records')) { if ($null -ne $r) { $rec = $r; break } }
    if ($null -ne $rec) {
        $out.bankruptcy = $true
        $rid = [string](Get-Prop $rec 'id')
        if ($rid) {
            $msgs = Invoke-ApiAssistGet -Path '/parser/fedresurs_api/get_org_messages' -Query @{ id = $rid }
            $mrec = $null
            if ($null -ne $msgs) {
                foreach ($m in (Get-PropList $msgs 'records')) {
                    if ($null -eq $m) { continue }
                    $mtype = [string](Get-Prop $m 'type')
                    if ($mtype -match '(?i)намерени') { $out.intent = $true }
                    if ($null -eq $mrec) { $mrec = $m }
                }
            }
            if ($null -ne $mrec) {
                $mid = [string](Get-Prop $mrec 'id')
                $out.date = [string](Get-Prop $mrec 'date')
                $out.procedure = [string](Get-Prop $mrec 'type')
                if ($mid) {
                    $det = Invoke-ApiAssistGet -Path '/parser/fedresurs_api/get_message' -Query @{ id = $mid }
                    if ($null -ne $det) {
                        $dr = Get-Prop $det 'record'
                        if ($null -ne $dr) {
                            $cn = [string](Get-Prop $dr 'case_num'); if ($cn) { $out.caseNumber = $cn }
                            $dp = [string](Get-Prop $dr 'date_published'); if ($dp) { $out.date = $dp }
                            $act = [string](Get-Prop $dr 'act')
                            if ($act) { $out.procedure = $act }
                            else { $t = [string](Get-Prop $dr 'type'); if ($t) { $out.procedure = $t } }
                        }
                    }
                }
            }
        }
    }
    return $out
}

# Агрегатор API-ASSIST: заполняет в компании арбитраж (legalCases), ФССП (enforcements)
# и ЕФРСБ (fedresurs). Возвращает сводку: какие разделы получены.
function Invoke-AggregatorSources {
    param($Company, [string]$Inn)
    $res = @{ ok = $false; arbOk = $false; enfOk = $false; fedOk = $false }
    if ($null -eq $Company) { return $res }
    $arb = $null; $enf = $null; $fed = $null

    $realFn = Test-ApiAssistRealFunction
    $innKey = ([string]$Inn -replace '\s', '').Trim()
    $cacheKey = 'aggsrc:' + $innKey
    $cached = $null
    if ($realFn) {
        try { $cached = Get-Cached -Key $cacheKey -TtlSeconds $script:ApiAssistSourcesTtlSec } catch { $cached = $null }
    }
    if ($null -ne $cached -and ($cached -is [System.Collections.IDictionary])) {
        $arb = Get-Prop $cached 'arb'
        $enf = Get-Prop $cached 'enf'
        $fed = Get-Prop $cached 'fed'
    } else {
        if ($realFn) {
            $par = Get-ApiAssistSourcesParallel -Inn $Inn
            if ($null -ne $par) {
                $arb = Get-Prop $par 'arb'
                $enf = Get-Prop $par 'enf'
                $fed = Get-Prop $par 'fed'
            }
        } else {
            try { $arb = Get-ApiAssistArbitration -Inn $Inn } catch { $arb = $null }
            try { $enf = Get-ApiAssistEnforcements -Inn $Inn } catch { $enf = $null }
            try { $fed = Get-ApiAssistFedresurs -Inn $Inn } catch { $fed = $null }
        }
        if ($realFn -and ($null -ne $arb -or $null -ne $enf -or $null -ne $fed)) {
            try { Set-Cached -Key $cacheKey -Value @{ arb = $arb; enf = $enf; fed = $fed } } catch { }
        }
    }

    if ($null -ne $arb) { $Company['legalCases'] = $arb; $res.arbOk = $true }
    if ($null -ne $enf) { $Company['enforcements'] = $enf; $res.enfOk = $true }
    if ($null -ne $fed) {
        $fedObj = Get-Prop $Company 'fedresurs'
        if ($null -eq $fedObj) {
            $fedObj = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
            $Company['fedresurs'] = $fedObj
        }
        $fedObj['bankruptcy'] = [bool]$fed.bankruptcy
        $fedObj['intent'] = [bool]$fed.intent
        if ($fed.procedure) { $fedObj['procedure'] = $fed.procedure }
        if ($fed.caseNumber) { $fedObj['caseNumber'] = $fed.caseNumber }
        if ($fed.date) { $fedObj['date'] = $fed.date }
        $Company['hasFedresurs'] = $true
        $res.fedOk = $true
    }
    $res.ok = ($res.arbOk -or $res.enfOk -or $res.fedOk)
    return $res
}

# Справочник лизинговых компаний: определение лизингодателя по номеру ДФА.
function Get-LeasingLessorsDictionary {
    $f = Join-Path $script:AppRoot 'data/leasing_lessors.json'
    try { return (Read-JsonFile $f) } catch { return $null }
}

function Find-LeasingLessorByContract {
    param([string]$ContractNumber, $Dict = $null)
    $cn = ([string]$ContractNumber).Trim()
    if (-not $cn) { return $null }
    if ($null -eq $Dict) { $Dict = Get-LeasingLessorsDictionary }
    if ($null -eq $Dict) { return $null }
    foreach ($l in (Get-PropList $Dict 'lessors')) {
        if ($null -eq $l) { continue }
        foreach ($p in (Get-PropList $l 'patterns')) {
            $pat = [string]$p
            if (-not $pat) { continue }
            if ($cn -match $pat) {
                return @{ name = [string](Get-Prop $l 'name'); inn = [string](Get-Prop $l 'inn'); matched = $true }
            }
        }
    }
    return $null
}

# Лизинг (Федресурс): сообщения из API-ASSIST fedresurs_zalog_api + счётчики ЧЕККО.
# Возвращает структуру для subject.leasing (items — договоры из API-ASSIST,
# счётчики — с учётом отмен/прекращений из ЧЕККО).
function Get-LeasingInfo {
    param([string]$Inn)

    $inn = ($Inn -replace '\s', '').Trim()
    if (-not $inn) { return $null }

    $apiOk = $false
    $apiMap = @{}
    $apiOrder = New-Object System.Collections.ArrayList

    if (Test-ApiKeyConfigured 'aggregator') {
        $page = 1
        $pages = 1
        do {
            $q = @{ text = $inn }
            if ($page -gt 1) { $q['page'] = $page }
            $resp = $null
            try { $resp = Invoke-ApiAssistGet -Path '/parser/fedresurs_zalog_api/' -Query $q -TimeoutSec 20 } catch { $resp = $null }
            if ($null -eq $resp) { break }
            $succ = Get-Prop $resp 'success'
            if ($null -eq $succ -or [int]$succ -ne 1) { break }
            $apiOk = $true
            if ($page -eq 1) {
                $pc = Get-Prop $resp 'total_pages_count'
                if ($null -ne $pc -and [int]$pc -gt 0) { $pages = [int]$pc }
            }
            foreach ($m in (Get-PropList $resp 'messages')) {
                if ($null -eq $m) { continue }
                $type = [string](Get-Prop $m 'type')
                $text = [string](Get-Prop $m 'text')
                if (-not (($type + ' ' + $text) -match '(?i)лизинг|финансовой аренды|FinancialLease')) { continue }

                $cn = [string](Get-Prop $m 'contract_number')
                $cd = [string](Get-Prop $m 'contract_date')
                $mn = [string](Get-Prop $m 'number')
                $key = $cn + '|' + $cd
                if ($cn -eq '') { $key = 'MSG:' + $mn }

                $pubObj = Get-Prop $m 'publisher'
                $pubName = [string](Get-Prop $pubObj 'name')
                $pubInn = [string](Get-Prop $pubObj 'inn')
                $hidden = ($pubName -match 'Сведения скрыты' -or [string]::IsNullOrWhiteSpace($pubName))
                $lessorByContract = $false
                if ($hidden) {
                    $dictL = $null
                    try { $dictL = Find-LeasingLessorByContract -ContractNumber $cn } catch { $dictL = $null }
                    if ($null -ne $dictL -and [string]$dictL.name) {
                        $pubName = [string]$dictL.name
                        $pubInn = [string]$dictL.inn
                        $hidden = $false
                        $lessorByContract = $true
                    }
                }

                $subjList = @()
                foreach ($subj in (Get-PropList $m 'subjects')) {
                    if ($null -eq $subj) { continue }
                    $cnm = [string](Get-Prop $subj 'classifier_name')
                    if ($cnm -and ($subjList -notcontains $cnm)) { $subjList += $cnm }
                }

                $stopD = [string](Get-Prop $m 'stop_date')
                $stopR = [string](Get-Prop $m 'stop_reason')
                $endD = [string](Get-Prop $m 'end_date')
                $startD = [string](Get-Prop $m 'start_date')
                $st = 'active'
                if ($stopD -or $stopR -or ($type -match '(?i)прекращ|расторг|Stop')) { $st = 'stopped' }
                elseif ($endD) {
                    $ed = ConvertTo-DateOrNull $endD
                    if ($null -ne $ed -and $ed -lt (Get-Date).Date) { $st = 'expired' }
                }
                $early = $false
                if ($stopD -and $endD) {
                    $sd = ConvertTo-DateOrNull $stopD
                    $ed = ConvertTo-DateOrNull $endD
                    if ($null -ne $sd -and $null -ne $ed -and $sd -lt $ed) { $early = $true }
                }
                $closeKind = ''
                if ($stopD) {
                    if ($endD -and $early) { $closeKind = 'early' }
                    elseif ($endD) { $closeKind = 'planned' }
                    else { $closeKind = 'unknown' }
                }

                if ($apiMap.ContainsKey($key)) {
                    $c = $apiMap[$key]
                    if (-not $c.endDate -and $endD) { $c.endDate = $endD }
                    if (-not $c.startDate -and $startD) { $c.startDate = $startD }
                    if ($stopD) { $c.stopDate = $stopD }
                    if ($stopR) { $c.stopReason = $stopR }
                    if ($st -ne 'active') { $c.status = $st }
                    if ($early) { $c.early = $true }
                    if ($closeKind) { $c.closeKind = $closeKind }
                    if ([bool]$c.lessorHidden -and -not $hidden) {
                        $c.lessorName = $pubName; $c.lessorInn = $pubInn; $c.lessorHidden = $false; $c.lessorByContract = $lessorByContract
                    }
                } else {
                    $apiMap[$key] = @{
                        key = $key
                        contractNumber = $cn
                        contractDate = $cd
                        messageNumber = $mn
                        publishDate = [string](Get-Prop $m 'publish_date')
                        startDate = $startD
                        endDate = $endD
                        stopDate = $stopD
                        stopReason = $stopR
                        status = $st
                        early = $early
                        closeKind = $closeKind
                        lessorName = $pubName
                        lessorInn = $pubInn
                        lessorHidden = $hidden
                        lessorByContract = $lessorByContract
                        subjects = ($subjList -join ', ')
                    }
                    [void]$apiOrder.Add($key)
                }
            }
            $page++
        } while ($page -le [Math]::Min($pages, 20))
    }

    $apiItems = @()
    foreach ($k in $apiOrder) { $apiItems += $apiMap[$k] }
    $apiTotal = $apiItems.Count
    $apiStopped = 0
    $apiActive = 0
    $earlyCount = 0
    $hiddenCount = 0
    foreach ($it in $apiItems) {
        if ([string]$it.status -ne 'active') { $apiStopped++ } else { $apiActive++ }
        if ([bool]$it.early) { $earlyCount++ }
        if ([bool]$it.lessorHidden) { $hiddenCount++ }
    }

    $checkoOk = $false
    $checkoConclusions = 0
    $checkoStops = 0
    $checkoStopDates = @()
    if (Test-CheckoConfigured) {
        $fr = $null
        try { $fr = Invoke-Checko -Method 'fedresurs' -Params @{ inn = $inn; limit = '100' } } catch { $fr = $null }
        if ($null -ne $fr) {
            $zap = @(Get-Prop $fr 'Записи')
            $checkoOk = $true
            foreach ($z in $zap) {
                if ($null -eq $z) { continue }
                $tn = [string](Get-Prop $z 'ТипНаим')
                $tp = [string](Get-Prop $z 'Тип')
                $allTxt = $tn + ' ' + $tp
                if ($allTxt -notmatch '(?i)лизинг|финансовой аренды|FinancialLease') { continue }
                if ($allTxt -match '(?i)Прекращ|Stop') {
                    $checkoStops++
                    $d = [string](Get-Prop $z 'Дата')
                    if ($d -and ($checkoStopDates -notcontains $d)) { $checkoStopDates += $d }
                } else {
                    $checkoConclusions++
                }
            }
        }
    }

    if (-not $apiOk -and -not $checkoOk) { return $null }

    $totalConcluded = $apiTotal
    $stopped = $apiStopped
    if ($checkoOk) {
        if ($checkoConclusions -gt $totalConcluded) { $totalConcluded = $checkoConclusions }
        if ($checkoStops -gt $stopped) { $stopped = $checkoStops }
    }
    $active = $totalConcluded - $stopped
    if ($active -lt 0) { $active = 0 }

    $srcLabel = ''
    if ($apiOk -and $checkoOk) { $srcLabel = 'API-ASSIST + ЧЕККО' }
    elseif ($apiOk) { $srcLabel = 'API-ASSIST' }
    else { $srcLabel = 'ЧЕККО' }

    return @{
        checked = $true
        source = $srcLabel
        totalConcluded = [int]$totalConcluded
        active = [int]$active
        stopped = [int]$stopped
        earlyStopped = [int]$earlyCount
        checkoAvailable = $checkoOk
        checkoConclusions = [int]$checkoConclusions
        checkoStops = [int]$checkoStops
        checkoStopDates = @($checkoStopDates)
        hiddenLessorCount = [int]$hiddenCount
        items = @($apiItems)
    }
}
