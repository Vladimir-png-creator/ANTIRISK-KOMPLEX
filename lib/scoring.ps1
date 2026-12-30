# -*- coding: utf-8 -*-
# Движок скоринга: реестр индикаторов, стоп-контур, расчёт балла, покрытие.

$script:IndicatorRegistry = $null

function Get-Registry {
    if ($null -eq $script:IndicatorRegistry) {
        $raw = Read-JsonFile (Join-Path $script:AppRoot 'data/indicators.json')
        $script:IndicatorRegistry = ConvertTo-HashtableDeep $raw
    }
    return $script:IndicatorRegistry
}

function Get-IndicatorByCode {
    param([string]$Code)
    $reg = Get-Registry
    foreach ($i in $reg.indicators) {
        if ($i.code -eq $Code) { return $i }
    }
    return $null
}

function Get-StopIndicators {
    $reg = Get-Registry
    return @($reg.indicators | Where-Object { $_.kind -eq 'Стоп' })
}

function Get-ScoredIndicators {
    $reg = Get-Registry
    return @($reg.indicators | Where-Object { $_.kind -ne 'Стоп' -and $null -ne $_.p })
}

# ---------- результат одного индикатора ----------

function New-IndicatorResult {
    param(
        [string]$Code,
        [string]$Title,
        [string]$FactText = '',
        [string]$Threshold = '',
        [string]$Source = '',
        [double]$P = 0,
        [double]$Conf = 0,
        [string]$Status = 'fired',   # fired | clean | notApplicable | notChecked
        [string]$Note = ''
    )
    $q = 0
    if ($Status -eq 'fired') { $q = $P * $Conf }
    return @{
        code         = $Code
        title        = $Title
        fact         = $FactText
        threshold    = $Threshold
        source       = $Source
        p            = $P
        conf         = $Conf
        contribution = [math]::Round($q, 4)
        status       = $Status
        note         = $Note
    }
}

# ---------- расчёт ----------

function Get-ScoreResult {
    param(
        [array]$IndicatorResults,
        [double]$Coverage,
        [bool]$HasStopFactor = $false,
        [array]$StopFactors = @()
    )

    $reg = Get-Registry
    $K0 = [double]$reg.K0
    $tolerance = [double]$reg.coverage.tolerance
    $floorScore = [double]$reg.coverage.floorScore

    if ($HasStopFactor) {
        return @{
            zone            = 'stop'
            score           = $null
            rawScore        = $null
            risk            = $null
            stopFactors     = $StopFactors
            coverage        = [math]::Round($Coverage, 3)
            coverageApplied = $false
            methodVersion   = $reg.methodVersion
            indicators      = $IndicatorResults
            fired           = @($IndicatorResults | Where-Object { $_.status -eq 'fired' })
            clean           = @($IndicatorResults | Where-Object { $_.status -eq 'clean' })
            notApplicable   = @($IndicatorResults | Where-Object { $_.status -eq 'notApplicable' })
            notChecked      = @($IndicatorResults | Where-Object { $_.status -eq 'notChecked' })
        }
    }

    # Модель оценки. Выбор заказчика (п.1 решений): вариант «В» — правило
    # «сработало N признаков из M»: балл = число сработавших x шаг, без весов.
    # Формула 1 - П(1-q) оставлена как альтернатива (scoringMode = 'formula').
    $mode = 'count'
    if ($null -ne $reg.scoringMode) { $mode = [string]$reg.scoringMode }
    $step = 20.0
    if ($null -ne $reg.countModel -and $null -ne $reg.countModel.step) { $step = [double]$reg.countModel.step }
    $maxScore = 100.0
    if ($null -ne $reg.countModel -and $null -ne $reg.countModel.max) { $maxScore = [double]$reg.countModel.max }

    $risk = 0.0
    $counted = @()
    $weak = @()
    if ($mode -eq 'count') {
        # Считаются только значимые признаки: слабые (p ниже порога) идут
        # в наблюдения и на зону не влияют, иначе шум поднимал бы оценку.
        $minP = 0.15
        if ($null -ne $reg.countModel -and $null -ne $reg.countModel.minP) { $minP = [double]$reg.countModel.minP }
        foreach ($r in $IndicatorResults) {
            if ($r.status -ne 'fired') { continue }
            if ([double]$r.p -ge $minP) { $counted += $r } else { $weak += $r }
        }
        $raw = [math]::Min($maxScore, $counted.Count * $step)
        if ($counted.Count -gt 0) { $risk = [math]::Min(1.0, $raw / 100.0) }
    } else {
        # R = 1 - П(1 - q)
        $survive = 1.0
        foreach ($r in $IndicatorResults) {
            if ($r.status -ne 'fired') { continue }
            $q = [double]$r.contribution
            if ($q -lt 0) { $q = 0 }
            if ($q -gt 1) { $q = 1 }
            $survive = $survive * (1.0 - $q)
        }
        $risk = 1.0 - $survive
        $raw = 100.0 * [math]::Min(1.0, $K0 * $risk)
    }

    $score = $raw
    $coverageApplied = $false
    if ($Coverage -lt $tolerance -and $score -lt $floorScore) {
        $score = $floorScore
        $coverageApplied = $true
    }
    $scoreInt = [int][math]::Floor($score + 0.5)

    $zone = 'medium'
    if ($scoreInt -le [int]$reg.zones.lowMax) { $zone = 'low' }
    elseif ($scoreInt -gt [int]$reg.zones.mediumMax) { $zone = 'high' }

    return @{
        zone            = $zone
        score           = $scoreInt
        rawScore        = [math]::Round($raw, 2)
        risk            = [math]::Round($risk, 6)
        stopFactors     = @()
        coverage        = [math]::Round($Coverage, 3)
        coverageApplied = $coverageApplied
        methodVersion   = $reg.methodVersion
        scoringMode     = $mode
        countedCount    = $counted.Count
        weakSignals     = $weak
        indicators      = $IndicatorResults
        fired           = @($IndicatorResults | Where-Object { $_.status -eq 'fired' })
        clean           = @($IndicatorResults | Where-Object { $_.status -eq 'clean' })
        notApplicable   = @($IndicatorResults | Where-Object { $_.status -eq 'notApplicable' })
        notChecked      = @($IndicatorResults | Where-Object { $_.status -eq 'notChecked' })
    }
}

# ---------- покрытие ----------

# Вес источника = число индикаторов, которые он питает (по реестру).
function Get-SourceWeights {
    param([array]$ActiveCodes = @())
    $reg = Get-Registry
    $weights = @{}
    foreach ($i in $reg.indicators) {
        if ($i.kind -eq 'Стоп') { continue }
        if ($null -eq $i.p) { continue }
        if ($ActiveCodes.Count -gt 0 -and $ActiveCodes -notcontains $i.code) { continue }
        $srcs = @($i.source -split '\s*[+,·]\s*' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($srcs.Count -eq 0) { $srcs = @('Прочее') }
        foreach ($s in $srcs) {
            if (-not $weights.ContainsKey($s)) { $weights[$s] = 0 }
            $weights[$s] = $weights[$s] + 1
        }
    }
    return $weights
}

function Get-Coverage {
    param([hashtable]$SourceStatus, [array]$ActiveCodes = @())
    $weights = Get-SourceWeights -ActiveCodes $ActiveCodes
    $total = 0; $ok = 0
    foreach ($s in $weights.Keys) {
        $w = [double]$weights[$s]
        $total += $w
        $st = $SourceStatus[$s]
        if ($st -eq 'ok') { $ok += $w }
    }
    if ($total -le 0) { return 1.0 }
    return [math]::Round($ok / $total, 4)
}

function Format-VertexHint {
    param($Result)
    switch ($Result.zone) {
        'stop'   { return 'Проверка прекращена: сработал стоп-фактор' }
        'low'    { return 'Низкий риск: сделка допустима' }
        'medium' { return 'Средний риск: требуется ручное решение' }
        'high'   { return 'Высокий риск: максимальная осторожность' }
    }
    return ''
}
