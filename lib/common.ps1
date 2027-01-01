# -*- coding: utf-8 -*-
# Общие функции: JSON, даты, идентификаторы, преобразования.

$script:AppRoot = Split-Path -Parent $PSScriptRoot

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Write-JsonFile {
    param([string]$Path, $Object)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $Object | ConvertTo-Json -Depth 14
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function ConvertTo-HashtableDeep {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $h = @{}
        foreach ($k in $InputObject.Keys) { $h[$k] = ConvertTo-HashtableDeep $InputObject[$k] }
        return $h
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $InputObject }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        # ArrayList вместо $list += ... — иначе на больших массивах (операции
        # выписки, индикаторы) получается квадратичная склейка.
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $InputObject) { [void]$list.Add((ConvertTo-HashtableDeep $item)) }
        # Пустой массив PowerShell при возврате «разворачивает» в ничто ($null).
        # Запятая запрещает развёртку: коллекция возвращается как есть.
        return ,@($list)
    }
    $h = @{}
    foreach ($p in $InputObject.PSObject.Properties) { $h[$p.Name] = ConvertTo-HashtableDeep $p.Value }
    return $h
}

function Get-UtcNowIso {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function New-Id {
    param([string]$Prefix = 'C')
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $rnd = -join ((48..57 + 65..90) | Get-Random -Count 4 | ForEach-Object { [char]$_ })
    return ('{0}-{1}-{2}' -f $Prefix, $stamp, $rnd)
}

function Get-Num {
    param($Value, [double]$Default = 0)
    if ($null -eq $Value -or $Value -eq '') { return $Default }
    try { return [double]$Value } catch { return $Default }
}

function Format-Num {
    param([double]$Value, [int]$Digits = 2)
    $f = 'N' + $Digits
    return $Value.ToString($f, [System.Globalization.CultureInfo]::GetCultureInfo('ru-RU'))
}

function Format-DateRu {
    param($Value)
    if ($null -eq $Value -or $Value -eq '') { return '—' }
    try { return ([datetime]$Value).ToString('dd.MM.yyyy') } catch { return [string]$Value }
}

# Месяц 'YYYY-MM' -> 'январь 2026' (для помесячных таблиц выписки).
function Format-MonthRu {
    param([string]$Month)
    $names = @('январь', 'февраль', 'март', 'апрель', 'май', 'июнь', 'июль', 'август', 'сентябрь', 'октябрь', 'ноябрь', 'декабрь')
    if ($Month -match '^(\d{4})-(\d{2})$') {
        $m = [int]$Matches[2]
        if ($m -ge 1 -and $m -le 12) { return ($names[$m - 1] + ' ' + $Matches[1]) }
    }
    return $Month
}

# Месяц 'YYYY-MM' -> 'MM.YYYY' (как в «Анализе банковской выписки»: 01.2026).
function Format-MonthDot {
    param([string]$Month)
    if ($Month -match '^(\d{4})-(\d{2})$') { return ($Matches[2] + '.' + $Matches[1]) }
    return $Month
}

# Русское склонение после числа: 1 дело, 2 дела, 5 дел.
function Format-RuPlural {
    param([int]$N, [string]$One, [string]$Few, [string]$Many)
    $n = [math]::Abs($N)
    $mod100 = $n % 100
    $mod10 = $n % 10
    if ($mod100 -ge 11 -and $mod100 -le 19) { return ([string]$N + ' ' + $Many) }
    if ($mod10 -eq 1) { return ([string]$N + ' ' + $One) }
    if ($mod10 -ge 2 -and $mod10 -le 4) { return ([string]$N + ' ' + $Few) }
    return ([string]$N + ' ' + $Many)
}

function Get-Sha256 {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $hash = $sha.ComputeHash($bytes)
    $sha.Dispose()
    return (-join ($hash | ForEach-Object { $_.ToString('x2') }))
}

function Test-InnChecksum {
    param([string]$Inn)
    if ($Inn -notmatch '^\d{10}$|^\d{12}$') { return $false }
    $d = $Inn.ToCharArray() | ForEach-Object { [int][string]$_ }
    if ($d.Length -eq 10) {
        $w = @(2,4,10,3,5,9,4,6,8)
        $s = 0; for ($i = 0; $i -lt 9; $i++) { $s += $d[$i] * $w[$i] }
        $c = ($s % 11) % 10
        return ($c -eq $d[9])
    } else {
        $w1 = @(7,2,4,10,3,5,9,4,6,8)
        $w2 = @(3,7,2,4,10,3,5,9,4,6,8)
        $s1 = 0; for ($i = 0; $i -lt 10; $i++) { $s1 += $d[$i] * $w1[$i] }
        $c1 = ($s1 % 11) % 10
        $s2 = 0; for ($i = 0; $i -lt 11; $i++) { $s2 += $d[$i] * $w2[$i] }
        $c2 = ($s2 % 11) % 10
        return ($c1 -eq $d[10] -and $c2 -eq $d[11])
    }
}

function Get-SubjectType {
    param([string]$Inn)
    if ($Inn -match '^\d{10}$') { return 'le' }
    if ($Inn -match '^\d{12}$') { return 'ie' }
    return 'unknown'
}

# Разбор даты. Русский формат дд.мм.гггг разбираем ЯВНО: приведение
# ([datetime]'01.09.2026') на машине с локалью en-US даёт 9 января,
# а не 1 сентября — это молча ломает периоды и группировку.
function ConvertTo-DateOrNull {
    param($Value)

    if ($null -eq $Value -or $Value -eq '') { return $null }
    $s = ([string]$Value).Trim()
    if (-not $s) { return $null }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture

    # дд.мм.гггг (в т.ч. с временем)
    if ($s -match '^(\d{2})\.(\d{2})\.(\d{4})') {
        try {
            return (New-Object datetime ([int]$Matches[3]), ([int]$Matches[2]), ([int]$Matches[1])).Date
        } catch { }
    }
    # гггг-мм-дд
    if ($s -match '^(\d{4})-(\d{2})-(\d{2})') {
        try {
            return (New-Object datetime ([int]$Matches[1]), ([int]$Matches[2]), ([int]$Matches[3])).Date
        } catch { }
    }
    # дд/мм/гггг
    if ($s -match '^(\d{2})/(\d{2})/(\d{4})') {
        try {
            return (New-Object datetime ([int]$Matches[3]), ([int]$Matches[2]), ([int]$Matches[1])).Date
        } catch { }
    }

    try { return ([datetime]::Parse($s, $inv)).Date } catch { return $null }
}

function Get-DaysBetween {
    param($From, $To)
    $a = ConvertTo-DateOrNull $From; $b = ConvertTo-DateOrNull $To
    if ($null -eq $a -or $null -eq $b) { return $null }
    return [int]($b - $a).TotalDays
}

function Get-HttpEncoded {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Uri]::EscapeDataString($Text)
}

function ConvertFrom-UrlEncoded {
    param([string]$Body)
    $h = @{}
    if ([string]::IsNullOrWhiteSpace($Body)) { return $h }
    foreach ($pair in @($Body -split '&')) {
        if ($pair -eq '') { continue }
        $kv = $pair -split '=', 2
        $k = [System.Uri]::UnescapeDataString($kv[0].Replace('+', ' '))
        $v = ''
        if ($kv.Length -gt 1) { $v = [System.Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
        $h[$k] = $v
    }
    return $h
}

function Get-Prop {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $null
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

# Нормализация коллекции: null -> пустой массив, одиночный объект -> массив из одного.
# Важно: @($null) в PowerShell даёт массив из одного $null (Count = 1),
# поэтому наивное @() не подходит.
function ConvertTo-List {
    param($Value)
    if ($null -eq $Value) { return ,@() }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        # Уже коллекция: возвращаем как есть, без вложенной обёртки.
        $arr = @()
        foreach ($x in $Value) { $arr += ,$x }
        return ,$arr
    }
    return ,@($Value)
}
