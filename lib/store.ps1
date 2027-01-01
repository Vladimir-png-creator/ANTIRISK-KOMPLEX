# -*- coding: utf-8 -*-
# Хранилище: проверки, факты, связи, вердикты. JSON-файлы в data/.

$script:DataDir = Join-Path $script:AppRoot 'data'

function Get-DataPath {
    param([string]$Name)
    return (Join-Path $script:DataDir $Name)
}

function Initialize-Store {
    if (-not (Test-Path -LiteralPath $script:DataDir)) {
        New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null
    }
    $checksFile = Get-DataPath 'checks.json'
    if (-not (Test-Path -LiteralPath $checksFile)) {
        Write-JsonFile $checksFile @{ items = @(); counter = 0 }
    }
    $cacheFile = Get-DataPath 'cache.json'
    if (-not (Test-Path -LiteralPath $cacheFile)) {
        Write-JsonFile $cacheFile @{ entries = @{} }
    }
    $settingsFile = Get-DataPath 'settings.json'
    if (-not (Test-Path -LiteralPath $settingsFile)) {
        $default = @{
            keys = @{
                aggregator = ''
                fedresurs  = ''
                aml        = ''
                checko     = ''
                bankCheckupEmail = ''
                bankCheckupPassword = ''
            }
            storage = @{
                personDays = 1825
                verdictYears = 5
            }
        }
        Write-JsonFile $settingsFile $default
    }
}

function Get-Settings {
    $s = Read-JsonFile (Get-DataPath 'settings.json')
    return (ConvertTo-HashtableDeep $s)
}

function Save-Settings {
    param($Settings)
    Write-JsonFile (Get-DataPath 'settings.json') $Settings
}

# ---------- проверки ----------

# Кэш распарсенного журнала в памяти процесса: чтение и ConvertTo-HashtableDeep
# журнала в несколько мегабайт занимают десятки секунд и вызываются на каждом
# шаге проверки. Кэш обновляется при записи (Save-Checks) и сбрасывается при
# старте процесса.
$script:ChecksCache = $null

function Get-Checks {
    if ($null -ne $script:ChecksCache) { return $script:ChecksCache }
    $f = Read-JsonFile (Get-DataPath 'checks.json')
    if ($null -eq $f) { $script:ChecksCache = @{ items = @(); counter = 0 } }
    else { $script:ChecksCache = ConvertTo-HashtableDeep $f }
    return $script:ChecksCache
}

function Save-Checks {
    param($Store)
    Write-JsonFile (Get-DataPath 'checks.json') $Store
    $script:ChecksCache = $Store
}

function Get-Check {
    param([string]$CheckId)
    $store = Get-Checks
    foreach ($c in $store.items) {
        if ($c.checkId -eq $CheckId) { return $c }
    }
    return $null
}

function Save-Check {
    param($Check)
    $store = Get-Checks
    $found = $false
    for ($i = 0; $i -lt $store.items.Count; $i++) {
        if ($store.items[$i].checkId -eq $Check.checkId) {
            $store.items[$i] = $Check
            $found = $true
            break
        }
    }
    if (-not $found) { $store.items = @($store.items) + @($Check) }
    Save-Checks $store
}

function New-Check {
    param([string]$Inn, [string]$RequestKey = '')

    Initialize-Store
    # автоочистка журнала: записи старше срока хранения убираются при каждой новой проверке
    [void](Remove-OldChecks)
    $store = Get-Checks

    # идемпотентность
    if ($RequestKey) {
        foreach ($c in $store.items) {
            if ($c.requestKey -eq $RequestKey) { return $c }
        }
    }

    $checkId = New-Id 'CH'
    $check = @{
        checkId      = $checkId
        requestKey   = if ($RequestKey) { $RequestKey } else { $checkId }
        inn          = $Inn
        subjectType  = Get-SubjectType $Inn
        subjectId    = "INN:$Inn"
        status       = 'in_progress'
        stage        = 'le'
        startedAt    = (Get-UtcNowIso)
        finishedAt   = ''
        methodVersion = ''
        persons      = @()
        statement    = $null
        facts        = @()
        links        = @()
        verdict      = $null
        hashes       = @{}
        subject      = $null
        log          = @()
    }
    Save-Check $check
    return $check
}

function Update-Check {
    param([string]$CheckId, [hashtable]$Changes)
    $check = Get-Check $CheckId
    if ($null -eq $check) { throw "Проверка не найдена: $CheckId" }
    foreach ($k in $Changes.Keys) { $check[$k] = $Changes[$k] }
    Save-Check $check
    return $check
}

# ---------- очистка журнала проверок ----------

# Срок хранения записей журнала (дней). По умолчанию 3; можно переопределить
# в data/settings.json: storage.journalDays.
$script:JournalRetentionDaysDefault = 3

function Get-JournalRetentionDays {
    $days = $script:JournalRetentionDaysDefault
    try {
        $s = Get-Settings
        if ($null -ne $s -and $s.ContainsKey('storage') -and $null -ne $s.storage) {
            $st = $s.storage
            if ($st.ContainsKey('journalDays')) {
                $n = 0
                if ([int]::TryParse([string]$st['journalDays'], [ref]$n) -and $n -gt 0) { $days = $n }
            }
        }
    } catch { }
    return $days
}

# Автоочистка: удаляет из журнала проверки, начатые раньше чем $Days дней назад.
# Сравнение по startedAt (UTC). Файлы отчётов в reports/ не затрагиваются.
# Возвращает число удалённых записей.
function Remove-OldChecks {
    param([int]$Days = 0)
    if ($Days -le 0) { $Days = Get-JournalRetentionDays }
    $cutoff = (Get-Date).ToUniversalTime().AddDays(-$Days)
    $store = Get-Checks
    $items = @($store.items)
    $kept = New-Object System.Collections.ArrayList
    $removed = 0
    foreach ($c in $items) {
        if ($null -eq $c) { continue }
        $ts = [string]$c.startedAt
        $dto = [System.DateTimeOffset]::MinValue
        $parsed = $false
        if ($ts) {
            $parsed = [System.DateTimeOffset]::TryParse($ts, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$dto)
        }
        if ($parsed -and $dto.UtcDateTime -lt $cutoff) { $removed++; continue }
        [void]$kept.Add($c)
    }
    if ($removed -gt 0) {
        $store.items = @($kept.ToArray())
        Save-Checks $store
    }
    return $removed
}

# Полная очистка журнала (кнопка «Очистить журнал»). Возвращает число удалённых записок.
function Clear-Checks {
    $store = Get-Checks
    $n = 0
    foreach ($c in @($store.items)) { if ($null -ne $c) { $n++ } }
    $store.items = @()
    Save-Checks $store
    return $n
}

# ---------- факты ----------

function New-Fact {
    param(
        [string]$SubjectId,
        [string]$Code,
        $Value,
        [string]$Unit = '',
        [string]$Source = '',
        [string]$AuthorType = 'system',
        [string]$Author = 'system',
        [double]$Conf = 0,
        [string]$Status = 'ok',
        [string]$Note = ''
    )
    return @{
        factId        = New-Id 'F'
        subjectId     = $SubjectId
        code          = $Code
        value         = $Value
        unit          = $Unit
        source        = $Source
        sourceStatus  = $Status          # ok | unavailable | skipped
        authorType    = $AuthorType      # system | human
        author        = $Author
        conf          = $Conf
        recordedAt    = (Get-UtcNowIso)
        note          = $Note
    }
}

function Add-Fact {
    param($Check, $Fact)
    $Check.facts = @($Check.facts) + @($Fact)
    return $Fact
}

function Get-FactValue {
    param($Check, [string]$Code, [string]$SubjectId = '')
    $found = @()
    foreach ($f in $Check.facts) {
        if ($f.code -ne $Code) { continue }
        if ($SubjectId -and $f.subjectId -ne $SubjectId) { continue }
        $found += $f
    }
    if ($found.Count -eq 0) { return $null }
    return $found[$found.Count - 1]
}

function Get-SourceStatus {
    param($Check)
    $statuses = @{}
    foreach ($f in $Check.facts) {
        $s = $f.source
        if (-not $s) { continue }
        if ($f.sourceStatus -eq 'ok') { $statuses[$s] = 'ok' }
        elseif (-not $statuses.ContainsKey($s)) { $statuses[$s] = $f.sourceStatus }
        elseif ($statuses[$s] -eq 'ok' -and $f.sourceStatus -ne 'ok') { }
    }
    return $statuses
}

# ---------- связи ----------

function New-Link {
    param(
        [string]$Type,
        [string]$FromId,
        [string]$ToId,
        $Share = $null,
        [string]$Source = '',
        [string]$Role = ''
    )
    return @{
        linkId  = New-Id 'L'
        type    = $Type
        fromId  = $FromId
        toId    = $ToId
        share   = $Share
        role    = $Role
        source  = $Source
        addedAt = (Get-UtcNowIso)
    }
}

function Add-Link {
    param($Check, $Link)
    foreach ($l in $Check.links) {
        if ($l.type -eq $Link.type -and $l.fromId -eq $Link.fromId -and $l.toId -eq $Link.toId) { return $l }
    }
    $Check.links = @($Check.links) + @($Link)
    return $Link
}

# ---------- журнал ----------

function Add-Log {
    param($Check, [string]$Action, [string]$Detail = '')
    $Check.log = @($Check.log) + @(@{
        at     = (Get-UtcNowIso)
        action = $Action
        detail = $Detail
    })
    return $Check
}
