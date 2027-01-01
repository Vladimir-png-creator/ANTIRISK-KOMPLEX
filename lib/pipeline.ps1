# -*- coding: utf-8 -*-
# Оркестратор конвейера: вход -> этапы -> вердикт.
# Библиотеки подключаются на уровне скрипта: dot-source внутри функции даёт
# локальную область видимости, и функции становятся недоступны.

if ($null -eq $script:AppRoot -or $script:AppRoot -eq '') {
    $script:AppRoot = Split-Path -Parent $PSScriptRoot
}
$__libDir = $PSScriptRoot
foreach ($__f in @('common.ps1','store.ps1','scoring.ps1','sources.ps1','fallback_sources.ps1','person_sources.ps1','stage_le.ps1',
                   'stage_person.ps1','stage_statement.ps1','stage_statement_indicators.ps1',
                   'verdict.ps1','egrul.ps1','statement_parser.ps1')) {
    $__p = Join-Path $__libDir $__f
    if (Test-Path -LiteralPath $__p) { . $__p }
}
# Полная проверка: ИНН -> ЮЛ -> лица -> (опционально) выписка -> вердикт.
function Invoke-FullCheck {
    param(
        [string]$Inn,
        [string]$StatementInn = '',
        [bool]$WithStatement = $false,
        $StatementObject = $null,
        [hashtable]$Options = @{}
    )

    Initialize-Store

    if (-not (Test-InnChecksum $Inn)) {
        return @{ ok = $false; error = 'ИНН некорректен: не прошла контрольная сумма'; check = $null }
    }

    $check = New-Check -Inn $Inn
    Add-Log $check 'check.started' ("ИНН " + $Inn) | Out-Null

    # ---------- этап 1 ----------
    $le = Invoke-StageLe -Check $check -Options $Options
    $check.persons = $le.persons
    $check.stage = 'persons'

    if ($le.stop) {
        $verdict = Complete-Check -Check $check -StageResults @{
            le = @{ stop = $true; stopFactors = $le.stopFactors; indicatorResults = @() }
        } -Options $Options
        return @{ ok = $true; check = $check; verdict = $verdict }
    }

    # ---------- этап 2 ----------
    $personResults = @()
    if ($le.persons.Count -gt 0) {
        $personResults = Invoke-StagePersons -Check $check -Options $Options
    }
    $check.stage = 'statement'

    # ---------- этап 3 ----------
    # Выписка берётся из загруженного файла (StatementObject), а если его нет —
    # из демо-набора по ИНН. Загруженный файл всегда приоритетнее.
    $statementResult = $null
    $stmt = $null
    if ($null -ne $StatementObject) {
        $stmt = $StatementObject
    } elseif ($WithStatement) {
        $stInn = $Inn
        if ($StatementInn) { $stInn = $StatementInn }
        $stmt = Get-DemoStatement $stInn
    }

    if ($null -ne $stmt) {
        $statementResult = Invoke-StageStatement -Check $check -Statement $stmt -Options $Options
    } elseif ($WithStatement) {
        $statementResult = @{
            available = $false
            reason    = 'Выписка не загружена: приложите файл выписки (CSV или XLSX) либо используйте демо-ИНН'
        }
    }

    $check.stage = 'verdict'
    $verdict = Complete-Check -Check $check -StageResults @{
        le             = @{ stop = $false; stopFactors = @(); indicatorResults = $le.indicatorResults }
        persons        = $personResults
        statement      = $statementResult
    } -Options $Options

    return @{ ok = $true; check = $check; verdict = $verdict }
}

# Сборка вердикта из результатов этапов.
function Complete-Check {
    param($Check, [hashtable]$StageResults, [hashtable]$Options = @{})

    $leRes = $StageResults.le
    $personResults = @()
    if ($StageResults.ContainsKey('persons')) { $personResults = @($StageResults['persons']) }
    $statement = $StageResults['statement']

    # ---------- стоп-факторы ----------
    $stops = @()
    if ($leRes.stop) { $stops = @($leRes.stopFactors) }
    foreach ($p in $personResults) {
        if ($p.stopFactors.Count -gt 0) {
            foreach ($s in $p.stopFactors) {
                $stops += @{ code = $s.code; title = $s.title; fact = ($p.fio + ': ' + $s.fact); source = $s.source }
            }
        }
    }

    # ---------- набор индикаторов для скоринга ----------
    $allIndicators = @()
    $allIndicators += @($leRes.indicatorResults)
    foreach ($p in $personResults) {
        $allIndicators += @($p.indicators)
    }
    if ($null -ne $statement -and $statement.available) {
        $allIndicators += @($statement.indicators)
    }

    # ---------- покрытие ----------
    $srcStatus = @{}
    foreach ($i in $allIndicators) {
        if ($i.status -eq 'notChecked') { $srcStatus[$i.source] = 'unavailable' }
        elseif ($i.status -eq 'fired' -or $i.status -eq 'clean') {
            if (-not $srcStatus.ContainsKey($i.source) -or $srcStatus[$i.source] -ne 'unavailable') { $srcStatus[$i.source] = 'ok' }
        }
    }
    $coverage = 1.0
    if ($allIndicators.Count -gt 0) {
        $ok = @($allIndicators | Where-Object { $_.status -eq 'fired' -or $_.status -eq 'clean' }).Count
        $applicable = @($allIndicators | Where-Object { $_.status -ne 'notApplicable' }).Count
        if ($applicable -gt 0) { $coverage = [math]::Round($ok / $applicable, 4) }
    }

    $scoreResult = Get-ScoreResult -IndicatorResults $allIndicators -Coverage $coverage `
        -HasStopFactor ($stops.Count -gt 0) -StopFactors $stops

    # ---------- вердикт ----------
    $verdict = @{
        verdictId      = New-Id 'V'
        checkId        = $Check.checkId
        subjectId      = $Check.subjectId
        inn            = $Check.inn
        subject        = $Check.subject
        checkedAt      = (Get-UtcNowIso)
        methodVersion  = $scoreResult.methodVersion
        zone           = $scoreResult.zone
        score          = $scoreResult.score
        rawScore       = $scoreResult.rawScore
        risk           = $scoreResult.risk
        coverage       = $scoreResult.coverage
        coverageApplied = $scoreResult.coverageApplied
        scoringMode    = $scoreResult.scoringMode
        countedCount   = $scoreResult.countedCount
        weakSignals    = @($scoreResult.weakSignals)
        stopFactors    = $scoreResult.stopFactors
        indicators     = $allIndicators
        fired          = $scoreResult.fired
        clean          = $scoreResult.clean
        notApplicable  = $scoreResult.notApplicable
        notChecked     = $scoreResult.notChecked
        persons        = $personResults
        beneficiaries  = @()
        groupCompanies = @()
        statement      = $statement
        advice         = @()
        evidenceHash   = ''
        author         = 'system'
        createdAt      = (Get-UtcNowIso)
        comment        = ''
    }

    # возможные бенефициары — учредители-физлица из карточки организации
    # (не зависят от наличия выписки)
    $verdict.beneficiaries = @(Find-Beneficiaries -Statement $null -Company $Check.subject)
    # связанные компании (группа): организации того же руководителя / учредителей;
    # статусы уточняются, если разрешены живые запросы (liveGroupCheck / liveCrossCheck)
    $liveGroup = $false
    if ($Options.ContainsKey('liveGroupCheck')) { $liveGroup = [bool]$Options['liveGroupCheck'] }
    elseif ($Options.ContainsKey('liveCrossCheck')) { $liveGroup = [bool]$Options['liveCrossCheck'] }
    $verdict.groupCompanies = @(Get-GroupCompanies -Company $Check.subject -Live:$liveGroup)
    $verdict.advice = Get-Recommendations -Verdict $verdict
    $verdict.evidenceHash = Get-VerdictHash -Verdict $verdict

    $Check.verdict = $verdict
    $Check.status = 'done'
    $Check.finishedAt = (Get-UtcNowIso)
    $Check.methodVersion = $scoreResult.methodVersion
    Add-Log $Check 'check.completed' ('зона ' + $verdict.zone + ', балл ' + $verdict.score) | Out-Null
    Save-Check $Check

    return $verdict
}

# Хеш вердикта: детерминированный по значимым полям.
function Get-VerdictHash {
    param($Verdict)
    $parts = @()
    $parts += [string]$Verdict.inn
    $parts += [string]$Verdict.methodVersion
    $parts += [string]$Verdict.zone
    if ($null -ne $Verdict.score) { $parts += [string]$Verdict.score }
    foreach ($i in @($Verdict.indicators | Sort-Object -Property code)) {
        $parts += ($i.code + ':' + $i.status + ':' + $i.contribution)
    }
    return (Get-Sha256 ($parts -join '|'))
}
