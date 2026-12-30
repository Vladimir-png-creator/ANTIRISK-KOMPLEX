# -*- coding: utf-8 -*-
# Этап 3: анализ банковской выписки. Транзитный профиль, чистая выручка,
# кросс-проверка контрагентов, возможные бенефициары.

function Get-StatementMetrics {
    param($Statement)

    $ops = @($Statement.operations)
    $from = ConvertTo-DateOrNull $Statement.dateFrom
    $to = ConvertTo-DateOrNull $Statement.dateTo
    $days = 0
    if ($null -ne $from -and $null -ne $to) { $days = [int]($to - $from).TotalDays + 1 }

    $in = @($ops | Where-Object { $_.direction -eq 'in' })
    $out = @($ops | Where-Object { $_.direction -eq 'out' })

    $sumIn = 0.0; foreach ($o in $in) { $sumIn += [double]$o.amount }
    $sumOut = 0.0; foreach ($o in $out) { $sumOut += [double]$o.amount }

    # ---------- уникальные плательщики ----------
    $payers = @{}
    foreach ($o in $in) {
        $k = [string]$o.counterparty
        if ($k -and -not $payers.ContainsKey($k)) { $payers[$k] = $true }
    }

    # ---------- быстрые списания (в течение 2 рабочих дней) ----------
    $fastSum = 0.0
    foreach ($o in $in) {
        $inDate = ConvertTo-DateOrNull $o.date
        $inAmt = [double]$o.amount
        $taken = 0.0
        foreach ($x in $out) {
            if ($taken -ge $inAmt) { break }
            $outDate = ConvertTo-DateOrNull $x.date
            if ($null -eq $outDate -or $null -eq $inDate) { continue }
            $diff = ($outDate - $inDate).TotalDays
            if ($diff -lt 0 -or $diff -gt 2) { continue }
            $taken += [double]$x.amount
        }
        if ($taken -gt 0) {
            if ($taken -gt $inAmt) { $taken = $inAmt }
            $fastSum += $taken
        }
    }
    $fastShare = 0.0
    if ($sumIn -gt 0) { $fastShare = $fastSum / $sumIn }

    # ---------- дни с операциями ----------
    $daysWithOps = @{}
    foreach ($o in $ops) {
        $d = ConvertTo-DateOrNull $o.date
        if ($null -ne $d) { $daysWithOps[$d.ToString('yyyy-MM-dd')] = $true }
    }

    # ---------- налоги ----------
    $taxSum = 0.0
    foreach ($o in $out) {
        $purpose = [string]$o.purpose
        if ($purpose -match '(?i)налог|ИФНС|ФНС|сбор') { $taxSum += [double]$o.amount }
    }
    $taxShare = 0.0
    if ($sumOut -gt 0) { $taxShare = $taxSum / $sumOut }

    # ---------- наличные ----------
    $cashSum = 0.0
    foreach ($o in $out) {
        $purpose = [string]$o.purpose
        if ($purpose -match '(?i)наличн|выдача наличных') { $cashSum += [double]$o.amount }
    }
    $cashShare = 0.0
    if ($sumOut -gt 0) { $cashShare = $cashSum / $sumOut }

    # ---------- зарплатные платежи ----------
    $salarySum = 0.0
    foreach ($o in $out) {
        if ([string]$o.purpose -match '(?i)заработная плата|зарплат|реестр') { $salarySum += [double]$o.amount }
    }
    $salaryShare = 0.0
    if ($sumOut -gt 0) { $salaryShare = $salarySum / $sumOut }

    # ---------- концентрация ----------
    $byCounterparty = @{}
    foreach ($o in $out) {
        $k = [string]$o.counterparty
        if (-not $k) { continue }
        if (-not $byCounterparty.ContainsKey($k)) { $byCounterparty[$k] = 0.0 }
        $byCounterparty[$k] += [double]$o.amount
    }
    $maxCounterparty = ''; $maxAmount = 0.0
    foreach ($k in $byCounterparty.Keys) {
        if ($byCounterparty[$k] -gt $maxAmount) { $maxAmount = $byCounterparty[$k]; $maxCounterparty = $k }
    }
    $concentration = 0.0
    if ($sumOut -gt 0) { $concentration = $maxAmount / $sumOut }

    # ---------- новые контрагенты (первый платёж менее 30 дней назад) ----------
    $firstSeen = @{}
    foreach ($o in $out) {
        $k = [string]$o.counterparty
        $d = ConvertTo-DateOrNull $o.date
        if (-not $k -or $null -eq $d) { continue }
        if (-not $firstSeen.ContainsKey($k) -or $d -lt $firstSeen[$k]) { $firstSeen[$k] = $d }
    }
    # «Новый» контрагент — тот, чей первый платёж попал в последние 30 дней периода.
    $newThreshold = $null
    if ($null -ne $to) { $newThreshold = $to.AddDays(-30) }
    $newSum = 0.0
    foreach ($o in $out) {
        $k = [string]$o.counterparty
        if (-not $k -or -not $firstSeen.ContainsKey($k)) { continue }
        if ($null -ne $newThreshold -and $firstSeen[$k] -ge $newThreshold) { $newSum += [double]$o.amount }
    }
    $newShare = 0.0
    if ($sumOut -gt 0) { $newShare = $newSum / $sumOut }

    # ---------- остаток ----------
    $closing = [double]$Statement.closingBalance
    $closingShare = 0.0
    if ($sumOut -gt 0) { $closingShare = $closing / $sumOut }

    return @{
        operations        = $ops.Count
        days              = $days
        daysWithOps       = $daysWithOps.Count
        sumIn             = [math]::Round($sumIn, 2)
        sumOut            = [math]::Round($sumOut, 2)
        payers            = $payers.Count
        fastShare         = [math]::Round($fastShare, 4)
        taxSum            = [math]::Round($taxSum, 2)
        taxShare          = [math]::Round($taxShare, 4)
        cashSum           = [math]::Round($cashSum, 2)
        cashShare         = [math]::Round($cashShare, 4)
        salarySum         = [math]::Round($salarySum, 2)
        salaryShare       = [math]::Round($salaryShare, 4)
        concentration     = [math]::Round($concentration, 4)
        topCounterparty   = $maxCounterparty
        newShare          = [math]::Round($newShare, 4)
        closingBalance    = [math]::Round($closing, 2)
        closingShare      = [math]::Round($closingShare, 4)
        openingBalance    = [double]$Statement.openingBalance
        dateFrom          = $Statement.dateFrom
        dateTo            = $Statement.dateTo
    }
}

# Очищенная выручка: кредитовый оборот минус неоперационные поступления.
function Get-CleanRevenue {
    param($Statement, $Metrics)

    $ops = @($Statement.operations)
    $sumIn = 0.0
    $excluded = 0.0
    $excludedOwn = 0.0
    $excludedCredit = 0.0
    $excludedReturn = 0.0
    $excludedOther = 0.0

    foreach ($o in $ops) {
        if ($o.direction -ne 'in') { continue }
        $amt = [double]$o.amount
        $sumIn += $amt
        $purpose = [string]$o.purpose
        $isOwn = $false
        if ($null -ne (Get-Prop $o 'isOwn')) { $isOwn = [bool]$o.isOwn }
        $cp = [string]$o.counterparty

        if ($isOwn -or $cp -match '(?i)собственн|себе|самому себе') { $excludedOwn += $amt; $excluded += $amt; continue }
        if ($purpose -match '(?i)кредит|заём|заем|овердрафт|транш') { $excludedCredit += $amt; $excluded += $amt; continue }
        if ($purpose -match '(?i)возврат') { $excludedReturn += $amt; $excluded += $amt; continue }
        if ($purpose -match '(?i)проценты|дивиденд|штраф|неустойк|возмещение') { $excludedOther += $amt; $excluded += $amt; continue }
    }

    $clean = $sumIn - $excluded
    $share = 0.0
    if ($sumIn -gt 0) { $share = $excluded / $sumIn }

    return @{
        sumIn            = [math]::Round($sumIn, 2)
        excluded         = [math]::Round($excluded, 2)
        excludedOwn      = [math]::Round($excludedOwn, 2)
        excludedCredit   = [math]::Round($excludedCredit, 2)
        excludedReturn   = [math]::Round($excludedReturn, 2)
        excludedOther    = [math]::Round($excludedOther, 2)
        excludedShare    = [math]::Round($share, 4)
        cleanRevenue     = [math]::Round($clean, 2)
        declaredRevenue  = 0.0
        declaredRevenueRaw = 0.0
        ratio            = 0.0
    }
}

# Кросс-проверка контрагентов по выписке: топ по объёму.
function Get-CounterpartyCrossCheck {
    param($Statement, [int]$Top = 10)

    $ops = @($Statement.operations)
    $byCp = @{}
    foreach ($o in $ops) {
        if ($o.direction -ne 'out') { continue }
        $k = [string]$o.counterparty
        if (-not $k) { continue }
        if (-not $byCp.ContainsKey($k)) {
            $byCp[$k] = @{ name = $k; inn = [string]$o.counterpartyInn; amount = 0.0; count = 0 }
        }
        $byCp[$k].amount += [double]$o.amount
        $byCp[$k].count += 1
    }

    $sorted = @($byCp.Values | Sort-Object -Property amount -Descending)
    $result = @()
    $i = 0
    foreach ($c in $sorted) {
        if ($i -ge $Top) { break }
        $demo = $null
        if ($c.inn) { $demo = Get-DemoCompany $c.inn }
        $flags = @()
        $riskScore = 0
        if ($null -ne $demo) {
            if ($demo.liquidation) { $flags += 'ликвидация'; $riskScore += 40 }
            if ($demo.fedresurs.bankruptcy) { $flags += 'банкротство'; $riskScore += 40 }
            if ($demo.massDirector -gt 3) { $flags += 'массовый директор'; $riskScore += 15 }
            if ($demo.addressMass -gt 10) { $flags += 'массовый адрес'; $riskScore += 15 }
            if ([double]$demo.tax.burden -lt [double]$demo.tax.industryBurden * 0.5) { $flags += 'низкая налоговая нагрузка'; $riskScore += 20 }
        } else {
            $flags += 'нет данных проверки'
        }
        $result += @{
            name      = $c.name
            inn       = $c.inn
            amount    = [math]::Round($c.amount, 2)
            count     = $c.count
            flags     = $flags
            riskScore = $riskScore
            known     = ($null -ne $demo)
        }
        $i++
    }
    return $result
}

# Возможные бенефициары: крупные платежи физлицам, компании с тем же директором,
# круговые платежи.
function Find-Beneficiaries {
    param($Statement, $Company)

    $ops = @($Statement.operations)
    $sumOut = 0.0
    foreach ($o in $ops) { if ($o.direction -eq 'out') { $sumOut += [double]$o.amount } }

    $candidates = @()

    # 1. Крупные платежи физлицам (по назначению «физлицо», «выдача займа физлицу» и т.п.)
    foreach ($o in $ops) {
        if ($o.direction -ne 'out') { continue }
        $purpose = [string]$o.purpose
        $cp = [string]$o.counterparty
        if ($purpose -match '(?i)физлиц|физическому лицу|заём|заем физическому|материальная помощь|дивиденды') {
            $amt = [double]$o.amount
            $share = 0.0
            if ($sumOut -gt 0) { $share = $amt / $sumOut }
            if ($share -ge 0.05) {
                $candidates += @{ kind = 'payment'; name = $cp; amount = $amt; share = [math]::Round($share, 4); reason = 'крупный платёж в пользу физлица' }
            }
        }
    }

    # 2. Компании с тем же директором (граф связей)
    if ($null -ne $Company -and $Company.director.fio) {
        $sameDir = @()
        if ($Company.massDirector -gt 1) {
            $sameDir += ("совпадение руководителя: " + $Company.director.fio + " (руководит " + $Company.massDirector + " организациями)")
        }
        foreach ($d in $sameDir) {
            $candidates += @{ kind = 'link'; name = $Company.director.fio; amount = 0; share = 0; reason = $d }
        }
    }

    # 3. Круговые платежи: контрагент из выписки платит обратно (в демо — по маске имени)
    foreach ($o in $ops) {
        if ($o.direction -ne 'in') { continue }
        $cp = [string]$o.counterparty
        if ($cp -match '(?i)вывод|транзит-вывод') {
            $candidates += @{ kind = 'circular'; name = $cp; amount = [double]$o.amount; share = 0; reason = 'признак круговых платежей' }
        }
    }

    return $candidates
}

# ---------- сборка этапа 3 ----------

function Invoke-StageStatement {
    param(
        $Check,
        $Statement,
        [hashtable]$Options = @{}
    )

    . (Join-Path $script:AppRoot 'lib/stage_statement_indicators.ps1')

    $subjectId = $Check.subjectId
    $company = $null
    if ($null -ne $Check.subject) { $company = $Check.subject }

    $avail = Get-SourceAvailability
    if ($Options.ContainsKey('unavailableSources')) {
        foreach ($u in @($Options['unavailableSources'])) { $avail[$u] = 'unavailable' }
    }

    $metrics = Get-StatementMetrics -Statement $Statement
    $clean = Get-CleanRevenue -Statement $Statement -Metrics $metrics
    $cross = Get-CounterpartyCrossCheck -Statement $Statement
    $bene = Find-Beneficiaries -Statement $Statement -Company (Get-DemoCompany $Check.inn)

    # сверка с официальной отчётностью
    $declared = 0.0
    $rev2025 = 0.0
    if ($null -ne $company) {
        $fin = Get-Prop $company 'financials'
        if ($null -ne $fin) {
            $yy = Get-Prop $fin '2025'
            if ($null -ne $yy) { $rev2025 = [double](Get-Prop $yy 'revenue') * 1000 }
        }
    }
    $declared = [double](Get-Prop $Statement 'declaredRevenue')
    if ($declared -gt 0) {
        $clean['declaredRevenue'] = [math]::Round($declared, 2)
        $clean['ratio'] = [math]::Round($clean.cleanRevenue / $declared, 2)
    }

    # целостность разбора
    $integrityShare = 1.0
    if ($Options.ContainsKey('parsedShare')) { $integrityShare = [double]$Options['parsedShare'] }
    $integrityOk = ($integrityShare -ge 0.95)
    $confFactor = 1.0
    if (-not $integrityOk) { $confFactor = 0.5 }

    $innMismatch = $false
    if ($null -ne (Get-Prop $Statement 'innMismatch')) { $innMismatch = [bool](Get-Prop $Statement 'innMismatch') }
    $fileInn = [string](Get-Prop $Statement 'inn')

    $res = @{
        available      = $true
        innMismatch    = $innMismatch
        fileInn        = $fileInn
        metrics        = $metrics
        cleanRevenue   = $clean
        crossCheck     = $cross
        beneficiaries  = $bene
        integrity      = @{ parsedShare = $integrityShare; ok = $integrityOk; confFactor = $confFactor }
        bank           = [string](Get-Prop $Statement 'bank')
        account        = [string](Get-Prop $Statement 'account')
        dateFrom       = [string](Get-Prop $Statement 'dateFrom')
        dateTo         = [string](Get-Prop $Statement 'dateTo')
        declaredRevenue = $declared
        revenueOfficial = [math]::Round($rev2025, 2)
        operations     = @($Statement.operations).Count
    }

    # факты для вердикта
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.IN' -Value $metrics.sumIn -Unit 'руб' -Source 'Выписка' -Conf $confFactor) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.OUT' -Value $metrics.sumOut -Unit 'руб' -Source 'Выписка' -Conf $confFactor) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.CLEAN_REVENUE' -Value $clean.cleanRevenue -Unit 'руб' -Source 'Выписка' -Conf $confFactor) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.PAYERS' -Value $metrics.payers -Source 'Выписка' -Conf $confFactor) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.TAX_SHARE' -Value $metrics.taxShare -Source 'Выписка' -Conf $confFactor) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ST.FAST_SHARE' -Value $metrics.fastShare -Source 'Выписка' -Conf $confFactor) | Out-Null

    if (-not $integrityOk) {
        Add-Log $Check 'statement.integrity' ('Разобрано ' + [math]::Round($integrityShare*100,1) + '% строк — доверие признаков снижено') | Out-Null
    }

    $indicators = Get-StatementIndicators -Statement $Statement -Metrics $metrics -CleanRevenue $clean -IntegrityOk $integrityOk -ConfFactor $confFactor
    $res['indicators'] = $indicators

    Add-Log $Check 'statement.done' ('Операций ' + $res.operations + ', индикаторов ' + $indicators.Count) | Out-Null
    return $res
}
