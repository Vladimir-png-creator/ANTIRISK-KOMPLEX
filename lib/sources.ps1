# -*- coding: utf-8 -*-
# Слой источников: демо-данные, кеш, ключи, статус доступности.

$script:DemoData = $null
$script:CacheData = $null

function Get-DemoData {
    if ($null -eq $script:DemoData) {
        $raw = Read-JsonFile (Join-Path $script:AppRoot 'demo/sources.json')
        $script:DemoData = ConvertTo-HashtableDeep $raw
    }
    return $script:DemoData
}

function Get-DemoStatements {
    $raw = Read-JsonFile (Join-Path $script:AppRoot 'demo/statements.json')
    return (ConvertTo-HashtableDeep $raw)
}

# ---------- кеш ----------

function Get-Cache {
    if ($null -eq $script:CacheData) {
        $raw = Read-JsonFile (Join-Path $script:AppRoot 'data/cache.json')
        if ($null -eq $raw) { $script:CacheData = @{ entries = @{} } }
        else { $script:CacheData = ConvertTo-HashtableDeep $raw }
    }
    return $script:CacheData
}

function Save-Cache {
    Write-JsonFile (Join-Path $script:AppRoot 'data/cache.json') $script:CacheData
}

function Get-Cached {
    param([string]$Key, [int]$TtlSeconds = 86400)
    $cache = Get-Cache
    if (-not $cache.entries.ContainsKey($Key)) { return $null }
    $e = $cache.entries[$Key]
    try {
        $age = ((Get-Date).ToUniversalTime() - ([datetime]$e.storedAt).ToUniversalTime()).TotalSeconds
    } catch { return $null }
    if ($age -gt $TtlSeconds) { return $null }
    return $e.value
}

function Set-Cached {
    param([string]$Key, $Value)
    $cache = Get-Cache
    $cache.entries[$Key] = @{ storedAt = (Get-UtcNowIso); value = $Value }
    Save-Cache
}

# ---------- ключи ----------

function Get-ApiKey {
    param([string]$Name)
    $s = Get-Settings
    if ($null -eq $s.keys) { return '' }
    $v = $s.keys[$Name]
    if ($null -eq $v) { return '' }
    return [string]$v
}

function Test-ApiKeyConfigured {
    param([string]$Name)
    return (-not [string]::IsNullOrWhiteSpace((Get-ApiKey $Name)))
}

# ---------- доступность источников ----------

# Демо-режим: часть источников «недоступна» по настройке, чтобы показать поправку на полноту.
function Get-SourceAvailability {
    param([hashtable]$Overrides = @{})

    $default = @{
        'ЕГРЮЛ'                   = 'ok'
        'ЕГРЮЛ + ГИР БО'          = 'ok'
        'ЕГРЮЛ + ФИАС'            = 'ok'
        'ЕГРЮЛ + выписка'         = 'ok'
        'ГИР БО'                  = 'ok'
        'ГИР БО + граф связей'    = 'ok'
        'Прозрачный бизнес'       = 'ok'
        'РДЛ ФНС'                 = 'ok'
        'РОМ ФНС'                 = 'ok'
        'ЕФРСБ'                   = 'ok'
        'Перечни 115-ФЗ'          = 'ok'
        'Реестр МСП'              = 'ok'
        'Граф связей'             = 'ok'
        'ФССП'                    = 'ok'
        'Арбитраж / суды'         = 'ok'
        'Выписка'                 = 'ok'
        'Открытые сервисы'        = 'ok'
        'Открытые источники'      = 'ok'
        'Открытые реестры'        = 'ok'
        'Судебные акты / ручной факт' = 'ok'
        'ЗСК (ручной ввод)'       = 'ok'
        'Перечни и решения'       = 'ok'
        'Прочее'                  = 'ok'
        'ФССП (ручной)'           = 'ok'
    }
    foreach ($k in $Overrides.Keys) { $default[$k] = $Overrides[$k] }
    return $default
}

# ---------- выборка демо-данных ----------

function Get-DemoCompany {
    param([string]$Inn)
    $d = Get-DemoData
    if ($d.companies.ContainsKey($Inn)) { return $d.companies[$Inn] }
    return $null
}

function Get-DemoPerson {
    param([string]$Inn = '', [string]$Fio = '')
    $d = Get-DemoData
    if ($Inn -and $d.persons.ContainsKey($Inn)) { return $d.persons[$Inn] }
    if ($Fio) {
        foreach ($k in $d.persons.Keys) {
            if ($d.persons[$k].fio -eq $Fio) { return $d.persons[$k] }
        }
    }
    return $null
}

function Find-BirthDateByFio {
    param([string]$Fio)
    $d = Get-DemoData
    if ($null -eq $d.alternatePersonsForMissingBirth) { return '' }
    if ($d.alternatePersonsForMissingBirth.ContainsKey($Fio)) { return $d.alternatePersonsForMissingBirth[$Fio] }
    return ''
}

function Find-AmlMatch {
    param([string]$Fio, [string]$BirthDate)
    $d = Get-DemoData
    foreach ($a in $d.amlList) {
        if ($a.fio -eq $Fio -and ($BirthDate -eq '' -or $a.birthDate -eq $BirthDate)) { return $a }
    }
    return $null
}

function Find-RdlMatch {
    param([string]$Fio, [string]$BirthDate)
    $d = Get-DemoData
    foreach ($r in $d.rdlList) {
        if ($r.fio -eq $Fio) { return $r }
    }
    return $null
}

function Get-DemoStatement {
    param([string]$Inn)
    $s = Get-DemoStatements
    if ($s.ContainsKey($Inn)) { return $s[$Inn] }
    return $null
}

# ---------- подключение реального агрегатора (заготовка) ----------

# Пока прототип работает на демо-данных. Здесь место для вызова агрегатора
# с ключом из настроек (п. 3 решений: API агрегатора на всё).
function Invoke-AggregatorQuery {
    param([string]$Method, [string]$Inn, [string]$Fio = '')
    $key = Get-ApiKey 'aggregator'
    if ([string]::IsNullOrWhiteSpace($key)) {
        return @{ ok = $false; status = 'unavailable'; reason = 'Ключ агрегатора не задан'; data = $null }
    }
    # Заготовка: реальный вызов подставляется при подключении провайдера.
    return @{ ok = $false; status = 'unavailable'; reason = 'Демо-режим: внешний вызов не выполняется'; data = $null }
}
