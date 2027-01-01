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

    # ---------- быстрые списания (в течение 2 дней) ----------
    # Раньше здесь был двойной цикл «все поступления × все списания» с разбором дат
    # на каждой итерации: на выписке из ~4,5 тыс. операций это занимало минуты.
    # Теперь суммы списаний группируются по датам, а окно [дата; +2 дня] один раз
    # считается на каждую дату поступления. Для неотрицательных сумм результат
    # совпадает с прежним: min(сумма поступления; сумма списаний в окне).
    $fastSum = 0.0
    $outByDate = @{}
    $allOutNonNeg = $true
    foreach ($x in $out) {
        $xa = [double]$x.amount
        if ($xa -lt 0) { $allOutNonNeg = $false; break }
        $od = ConvertTo-DateOrNull $x.date
        if ($null -eq $od) { continue }
        $odk = $od.Ticks
        if ($outByDate.ContainsKey($odk)) { $outByDate[$odk] = [double]$outByDate[$odk] + $xa }
        else { $outByDate[$odk] = $xa }
    }
    if ($allOutNonNeg) {
        $outDateTicks = @($outByDate.Keys | Sort-Object)
        $windowSum = @{}
        foreach ($o in $in) {
            $inDate = ConvertTo-DateOrNull $o.date
            if ($null -eq $inDate) { continue }
            $inAmt = [double]$o.amount
            if ($inAmt -le 0) { continue }
            $ik = $inDate.Ticks
            if (-not $windowSum.ContainsKey($ik)) {
                $limit = $inDate.AddDays(2).Ticks
                $s = 0.0
                foreach ($dt in $outDateTicks) {
                    if ($dt -lt $ik) { continue }
                    if ($dt -gt $limit) { break }
                    $s += [double]$outByDate[$dt]
                }
                $windowSum[$ik] = $s
            }
            $taken = [double]$windowSum[$ik]
            if ($taken -gt 0) {
                if ($taken -gt $inAmt) { $taken = $inAmt }
                $fastSum += $taken
            }
        }
    } else {
        # Запасной путь для выписок с отрицательными суммами списаний (сторно):
        # прежняя логика «набираем списания в окне до суммы поступления».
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

# ---------- Очищенная выручка по методике «Анализ банковской выписки» ----------
# Правила перенесены из ANTIRISK-BANK (версия 2.3.10, public/js/ba-core.js):
# categorizeOp/RULES, splitCleanedRevenue, extractVatAmount, isOtherIncome,
# isBuyerRefund, isBuyerBonus. При изменении правил в анализаторе — обновлять и здесь.

# Сумма из токена «452 640,16» / «452-640,16» → double (parseMoneyToken в ba-core.js).
function ConvertFrom-MoneyToken {
    param([string]$Token)
    $t = ([string]$Token -replace '[\s\u00A0]', '').Replace(',', '.').Replace('-', '.')
    $parts = $t.Split('.')
    if ($parts.Count -gt 1) {
        $t = (($parts[0..($parts.Count - 2)]) -join '') + '.' + $parts[$parts.Count - 1]
    }
    $n = 0.0
    if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $n }
    return 0.0
}

# НДС, выделенный в назначении платежа («В том числе НДС 22% — 452 640,16»,
# «В т.ч. НДС (5%) 49 928,91»). Если сумма не указана или «без НДС /
# НДС не облагается» — 0. (extractVatAmount в ba-core.js)
function Get-PurposeVatAmount {
    param([string]$Purpose)
    $s = [string]$Purpose
    if ([string]::IsNullOrEmpty($s)) { return 0.0 }
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    $re = New-Object System.Text.RegularExpressions.Regex('НДС', $opt)
    foreach ($m in $re.Matches($s)) {
        $tailLen = [Math]::Min(80, $s.Length - $m.Index)
        $tail = $s.Substring($m.Index, $tailLen)
        $head = $tail.Substring(0, [Math]::Min(20, $tail.Length))
        if ([regex]::IsMatch($head, 'не облага|не предусмотр|без налог', $opt)) { continue }
        $numRe = New-Object System.Text.RegularExpressions.Regex('[0-9][0-9\s\u00A0]*(?:[.,-][0-9]{1,2})?')
        foreach ($nm in $numRe.Matches($tail)) {
            $afterIdx = $nm.Index + $nm.Length
            $after = ''
            if ($afterIdx -lt $tail.Length) { $after = $tail.Substring($afterIdx).TrimStart() }
            if ($after.StartsWith('%')) { continue }
            $n = ConvertFrom-MoneyToken $nm.Value
            if ($n -gt 0) { return $n }
        }
    }
    return 0.0
}

# Прочие доходы (не выручка): штрафы, пени, неустойки, проценты, дивиденды,
# субсидии, возмещение НДС, взносы в УК, продажа ОС/имущества. (isOtherIncome)
function Test-OtherIncome {
    param([string]$Purpose)
    $p = [string]$Purpose
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ([regex]::IsMatch($p, 'удерж[а-яё.]*\s*штраф', $opt)) { return $false }
    return [regex]::IsMatch($p, '(?<![а-яё])штраф|неустойк|(?<![а-яё])пен[яи](?![а-яё])|дивиденд|субсиди|(?<![а-яё])процент|возмещени[ея]\s+(?:ндс|налог)|взнос[а-яё]*\s+(?:в\s+)?уставн|вклад[а-яё]*\s+(?:в\s+)?уставн|(?<!купли-)продаж[а-яё]*\s+(?:основн|имуществ|автомобил|транспорт|оборудован)', $opt)
}

# Возвраты покупателям: исходящие платежи «возврат …» (кроме займов, долгов,
# кредитов и ошибочных платежей). (isBuyerRefund)
function Test-BuyerRefund {
    param([string]$Purpose)
    $p = [string]$Purpose
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if (-not [regex]::IsMatch($p, 'возврат|возмещени[ея]', $opt)) { return $false }
    if ([regex]::IsMatch($p, 'займ|заём|кредит|долг|ошибочн', $opt)) { return $false }
    return $true
}

# Ретро-бонусы, премии и скидки покупателям (исходящие выплаты). (isBuyerBonus)
function Test-BuyerBonus {
    param([string]$Purpose)
    $p = [string]$Purpose
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ([regex]::IsMatch($p, 'страхов|заработ|работник|сотрудник|премирован', $opt)) { return $false }
    return [regex]::IsMatch($p, 'выплат[а-яё]*[^.]{0,25}(?:преми|скидк|бонус)|(?:преми[яи]|скидк|бонус|ретро)[^.]{0,30}(?:покупател|клиент|заказчик|поставк|объ[её]м|товарооборот)|(?:покупател|клиент|заказчик)[^.]{0,20}(?:преми|скидк|бонус)', $opt)
}

# Категория операции по назначению платежа (categorizeOp + RULES из ba-core.js).
# Приоритет: эквайринг → налоги → зарплата → наличные → банк → переводы → товары.
function Get-BankOpCategory {
    param([string]$Purpose)
    $p = [string]$Purpose
    if ([string]::IsNullOrWhiteSpace($p)) { return 'other' }
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ([regex]::IsMatch($p, 'эквайринг|мерчант|торговая выручка|зачисление средств по операциям|зачисление средств торгового|зачисление средств.*операциям', $opt)) { return 'ekvairing' }
    if ([regex]::IsMatch($p, '(?<!без\s)(?<![а-яё])налог|(?<![а-яё])фнс(?![а-яё])|казначейств|(?<![а-яё])уфк(?![а-яё])|(?<![а-яё])офк(?![а-яё])|(?<![а-яё])етс(?![а-яё])|един.?налог|страховые|страхов.*взнос|исполнительн|(?<![а-яё])одк(?![а-яё])|(?<![а-яё])сбор(?:ы|а|у|ом|е|ов)?(?![а-яё])|(?<![а-яё])(?:сфр|пфр|фомс)(?![а-яё])|спец.?счет', $opt)) { return 'taxes' }
    if ([regex]::IsMatch($p, 'заработн|зарплат|оплат.*труд|заработная плата|отпускн|пособие|по реестру', $opt)) { return 'salary' }
    if ([regex]::IsMatch($p, 'наличн|снятие|взнос наличн|прием наличн|внесение наличн|снят.*атм|выдача наличн|возврат наличн', $opt)) { return 'cash' }
    # банк: в JS-шаблоне перед «штраф» стоит lookbehind переменной длины (?<!удерж[а-яё.]*\s),
    # .NET его не поддерживает — проверяем «штраф» отдельно с той же оговоркой.
    if ([regex]::IsMatch($p, '^комисси|^п\s?лата за|^вознагражден.*банк|комисси.*банк|банк.*комисси|обслуж.*счет|обслуживани[ея]\s+(?:сч[её]т|расч[её]тн)|расч[её]тно-?кассов|(?<![а-яё])рко(?![а-яё])|(?<![а-яё])дбо(?![а-яё])|за ведение|^консультационн|(?<![а-яё])пен[яию](?![а-яё])', $opt)) { return 'bank' }
    $fineRe = New-Object System.Text.RegularExpressions.Regex('(?<![а-яё])штраф(?![а-яё])', $opt)
    foreach ($fm in $fineRe.Matches($p)) {
        $before = $p.Substring(0, $fm.Index)
        if (-not [regex]::IsMatch($before, 'удерж[а-яё.]*\s*$', $opt)) { return 'bank' }
    }
    if ([regex]::IsMatch($p, 'перевод|перечисл(?!ение\s+(?:денежных\s+средств\s+)?по\s+(?:договору|сч[её]ту))|транзит|возврат займа|предостав.*зай|(?<![а-яё])за[её]м(?![а-яё])|(?<![а-яё])займ|(?<!дебет\s)(?<![а-яё])кредит|собственн.*счет|между сво|погашен.*займ|выдача займа|внутрибанк|межбанк', $opt)) { return 'transfers' }
    if ([regex]::IsMatch($p, 'оплат|за товар|за цвет|за оказанн|за услуг|по договору|по счету|аванс|поставк|аренд|за интернет|по акту|за работу|за\s+работ|за\s+выполнени|монт[а-яё]?ж|по\s+дс(?![а-яё])|комплекс[а-яё]*\s+работ|снабжен|за продукци|за материал|сч[её]т\s*№', $opt)) { return 'goods' }
    return 'other'
}

# Технические операции (свои счета, займы, транзит, агентские, возвраты) — не выручка.
function Test-CleanedTechOperation {
    param([string]$Purpose)
    $p = [string]$Purpose
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    return [regex]::IsMatch($p, 'сво[йя] (?:счет|счета)|между сво|собственн[ыо][йм].*счет|на (?:мой|наш) счет|возврат займа|предостав.*зай|(?<![а-яё])за[её]м(?![а-яё])|(?<![а-яё])займ|погашен.*займ|выдача займа|внутрибанк|межбанк|за третьих лиц|за 3-х лиц|(?<![а-яё])возврат(?![а-яё])(?!\s+покупк)', $opt)
}

# Очищенная выручка по методике анализатора (splitCleanedRevenue в ba-core.js):
# выручка = поступления категорий «товары/услуги», «эквайринг», «наличные» минус
# выделенный в назначении НДС и минус возвраты/бонусы покупателям (исходящие).
# Возвращает итоги и помесячные разбивки: monthlyIn (без НДС) и monthlyExcluded.
function Get-CleanRevenue {
    param($Statement, $Metrics)

    $ops = @($Statement.operations)
    $sumIn = 0.0
    $inOps = New-Object System.Collections.ArrayList
    $excludedOps = New-Object System.Collections.ArrayList
    $deductions = New-Object System.Collections.ArrayList

    foreach ($o in $ops) {
        $purpose = [string](Get-Prop $o 'purpose')
        $dir = [string](Get-Prop $o 'direction')
        $amt = [double](Get-Prop $o 'amount')
        if ($dir -eq 'in') { $sumIn += $amt }
        $dt = ConvertTo-DateOrNull (Get-Prop $o 'date')
        $mk = ''
        if ($null -ne $dt) { $mk = $dt.ToString('yyyy-MM') }
        $opDate = [string](Get-Prop $o 'date')
        $cp = [string](Get-Prop $o 'counterparty')
        $cpInn = [string](Get-Prop $o 'counterpartyInn')

        if ($dir -ne 'in') {
            if ($dir -eq 'out' -and ((Test-BuyerRefund $purpose) -or (Test-BuyerBonus $purpose))) {
                $reason = 'Бонус/скидка покупателю'
                if (Test-BuyerRefund $purpose) { $reason = 'Возврат покупателю' }
                [void]$deductions.Add(@{ amount = $amt; month = $mk; reason = $reason })
            }
            continue
        }

        $cat = Get-BankOpCategory $purpose
        $reason = ''
        if (Test-CleanedTechOperation $purpose) {
            $reason = 'Техническая операция (внутри банка / займы / транзит / возвраты)'
        } elseif (Test-OtherIncome $purpose) {
            $reason = 'Прочий доход (не выручка: штрафы, пени, проценты, продажа ОС и т. п.)'
        } elseif ($cat -ne 'goods' -and $cat -ne 'ekvairing' -and $cat -ne 'cash') {
            $reason = 'Категория не относится к выручке (не товары/услуги, не эквайринг, не наличные)'
        }
        if ($reason) {
            [void]$excludedOps.Add(@{
                category = $cat; amount = $amt; month = $mk; reason = $reason
                date = $opDate; counterparty = $cp; counterpartyInn = $cpInn; purpose = $purpose
            })
            continue
        }
        $vat = [Math]::Min((Get-PurposeVatAmount $purpose), $amt)
        $net = [math]::Round($amt - $vat, 2)
        [void]$inOps.Add(@{
            category = $cat; amount = $amt; vat = $vat; net = $net; month = $mk
            date = $opDate; counterparty = $cp; counterpartyInn = $cpInn; purpose = $purpose
        })
    }

    $gross = 0.0; $vatTotal = 0.0; $cash = 0.0
    $mi = @{}
    foreach ($x in $inOps) {
        $gross += [double]$x.amount
        $vatTotal += [double]$x.vat
        if ($x.category -eq 'cash') { $cash += [double]$x.net }
        if ($x.month) {
            if (-not $mi.ContainsKey($x.month)) { $mi[$x.month] = @{ sum = 0.0; ops = 0 } }
            $mi[$x.month].sum += [double]$x.net
            $mi[$x.month].ops += 1
        }
    }
    $me = @{}
    $excludedTotal = 0.0
    foreach ($x in $excludedOps) {
        $excludedTotal += [double]$x.amount
        if ($x.month) {
            if (-not $me.ContainsKey($x.month)) { $me[$x.month] = @{ sum = 0.0; ops = 0 } }
            $me[$x.month].sum += [double]$x.amount
            $me[$x.month].ops += 1
        }
    }
    $dedSum = 0.0
    foreach ($d in $deductions) { $dedSum += [double]$d.amount }

    $grossR = [math]::Round($gross, 2)
    $vatR = [math]::Round($vatTotal, 2)
    $dedR = [math]::Round($dedSum, 2)
    $clean = [math]::Round($grossR - $vatR - $dedR, 2)

    $monthlyIn = @()
    foreach ($mk in @($mi.Keys | Sort-Object)) {
        $monthlyIn += @{ month = $mk; sum = [math]::Round($mi[$mk].sum, 2); ops = [int]$mi[$mk].ops }
    }
    $monthlyExcluded = @()
    foreach ($mk in @($me.Keys | Sort-Object)) {
        $monthlyExcluded += @{ month = $mk; sum = [math]::Round($me[$mk].sum, 2); ops = [int]$me[$mk].ops }
    }

    $sumInR = [math]::Round($sumIn, 2)
    $share = 0.0
    if ($sumInR -gt 0) { $share = ($sumInR - $clean) / $sumInR }

    return @{
        method             = 'analiz-vypiski-2.3.10'
        sumIn              = $sumInR
        gross              = $grossR
        vat                = $vatR
        deductionsSum      = $dedR
        cash               = [math]::Round($cash, 2)
        cleanRevenue       = $clean
        excluded           = [math]::Round($excludedTotal, 2)
        excludedShare      = [math]::Round($share, 4)
        inOpsCount         = $inOps.Count
        inOps              = @($inOps.ToArray())
        excludedOps        = @($excludedOps.ToArray())
        monthlyIn          = $monthlyIn
        monthlyExcluded    = $monthlyExcluded
        declaredRevenue    = 0.0
        declaredRevenueRaw = 0.0
        ratio              = 0.0
    }
}

# Реальная справка по контрагенту (юрлицо / ИП) по ИНН: карточка ЧЕККО
# (кэш 24 ч, чтобы не тратить лимит ключа), при недоступности ЧЕККО — открытый
# ЕГРЮЛ (только реквизиты и статус). Возвращает hashtable или $null.
function Get-CounterpartyLiveInfo {
    param([string]$Inn)

    $inn = ($Inn -replace '\s', '').Trim()
    if (-not (Test-InnChecksum $inn)) { return $null }

    $cacheKey = 'counterparty:' + $inn
    $cached = Get-Cached -Key $cacheKey -TtlSeconds 86400
    if ($null -ne $cached) {
        if ([bool](Get-Prop $cached 'found')) { return $cached }
        return $null
    }

    $info = $null
    if (Test-CheckoConfigured) {
        try { $card = Get-CheckoCompanyCard -Inn $inn } catch { $card = $null }
        if ($null -ne $card) { $info = ConvertFrom-CounterpartyCardInfo -Card $card -Inn $inn }
    }
    if ($null -eq $info) {
        try { $live = Find-EgrulCompany -Inn $inn } catch { $live = $null }
        if ($null -ne $live -and $live.status -eq 'ok' -and $null -ne $live.company) {
            $co = $live.company
            $term = [string](Get-Prop $co 'terminationDate')
            $st = [string](Get-Prop $co 'status')
            if ($term) { $st = 'LIQUIDATED' }
            $info = @{
                found        = $true
                source       = 'ЕГРЮЛ'
                inn          = $inn
                name         = [string](Get-Prop $co 'shortName')
                status       = $st
                liquidation  = ($term -ne '' -or $st -eq 'LIQUIDATED' -or $st -eq 'LIQUIDATING')
                bankruptcy   = $false
                intent       = $false
                invalid      = $false
                addressMass  = 0
                massDirector = 0
                massFounder  = 0
            }
        }
    }
    if ($null -ne $info) { Set-Cached -Key $cacheKey -Value $info }
    return $info
}

# Карточка ЧЕККО (структура платформы) -> компактные сведения для кросс-проверки,
# статусов связанных компаний и т.п.
function ConvertFrom-CounterpartyCardInfo {
    param($Card, [string]$Inn)

    $fr = Get-Prop $Card 'fedresurs'
    $bk = $false; $it = $false
    if ($null -ne $fr) { $bk = [bool](Get-Prop $fr 'bankruptcy'); $it = [bool](Get-Prop $fr 'intent') }
    $hasInvalid = $false
    $inv = Get-Prop $Card 'invalidEntries'
    if ($null -ne $inv) {
        foreach ($x in @($inv)) { if ($null -ne $x -and [string]$x -ne '') { $hasInvalid = $true; break } }
    }
    return @{
        found        = $true
        source       = 'ЧЕККО'
        inn          = $Inn
        name         = [string](Get-Prop $Card 'shortName')
        status       = [string](Get-Prop $Card 'status')
        liquidation  = [bool](Get-Prop $Card 'liquidation')
        bankruptcy   = $bk
        intent       = $it
        invalid      = $hasInvalid
        addressMass  = [int](Get-Prop $Card 'addressMass')
        massDirector = [int](Get-Prop $Card 'massDirector')
        massFounder  = [int](Get-Prop $Card 'massFounder')
    }
}

# Живые сведения по организации по ОГРН (карточка ЧЕККО, кэш 24 ч) —
# для статусов связанных компаний группы. Возвращает hashtable или $null.
function Get-CompanyLiveInfoByOgrn {
    param([string]$Ogrn)

    $ogrn = ([string]$Ogrn -replace '\s', '').Trim()
    if ($ogrn -notmatch '^\d{13}$' -and $ogrn -notmatch '^\d{15}$') { return $null }

    $cacheKey = 'counterparty-ogrn:' + $ogrn
    $cached = Get-Cached -Key $cacheKey -TtlSeconds 86400
    if ($null -ne $cached) {
        if ([bool](Get-Prop $cached 'found')) { return $cached }
        return $null
    }

    $info = $null
    if (Test-CheckoConfigured) {
        try { $card = Get-CheckoCompanyCard -Ogrn $ogrn } catch { $card = $null }
        if ($null -ne $card) {
            $info = ConvertFrom-CounterpartyCardInfo -Card $card -Inn ([string](Get-Prop $card 'inn'))
            $info['ogrn'] = $ogrn
        }
    }
    if ($null -ne $info) { Set-Cached -Key $cacheKey -Value $info }
    return $info
}

# Связанные компании (группа): организации из связей руководителя и учредителей
# (subject.linkedOrgs, собраны из карточки при проверке организации). При -Live
# статусы уточняются по ЧЕККО (кэш 24 ч). Возвращает массив записей.
function Get-GroupCompanies {
    param($Company, [switch]$Live)

    $list = @()
    if ($null -ne $Company) {
        $lo = Get-Prop $Company 'linkedOrgs'
        if ($null -ne $lo) { $list = @($lo) }
    }
    $result = @()
    foreach ($o in $list) {
        if ($null -eq $o) { continue }
        $ogrn = [string](Get-Prop $o 'ogrn')
        $inn = [string](Get-Prop $o 'inn')
        $name = [string](Get-Prop $o 'name')
        $rels = @()
        $rv = Get-Prop $o 'relations'
        if ($null -ne $rv) { $rels = @($rv) }
        if (-not $ogrn -and -not $inn) { continue }

        $status = ''
        $statusText = 'не проверялся'
        $checked = $false
        if ($Live) {
            $info = $null
            if ($ogrn) { $info = Get-CompanyLiveInfoByOgrn -Ogrn $ogrn }
            elseif ($inn -and (Test-InnChecksum $inn)) { $info = Get-CounterpartyLiveInfo -Inn $inn }
            if ($null -ne $info) {
                $checked = $true
                $status = [string]$info['status']
                if (-not $inn) { $inn = [string]$info['inn'] }
                if (-not $name) { $name = [string]$info['name'] }
                $statusText = 'действующая'
                if ($status -eq 'LIQUIDATING') { $statusText = 'в стадии ликвидации' }
                elseif ($status -eq 'LIQUIDATED') { $statusText = 'прекратила деятельность' }
                if ($info['bankruptcy']) { $statusText = $statusText + '; банкротство' }
                if ($info['invalid']) { $statusText = $statusText + '; недостоверные сведения ЕГРЮЛ' }
            } else {
                $statusText = 'нет данных источника'
            }
        }
        $result += @{ ogrn = $ogrn; inn = $inn; name = $name; relations = @($rels); status = $status; statusText = $statusText; checked = $checked }
    }
    return $result
}

# Оценка риска одного контрагента выписки (используется в обеих выборках ТОП-5).
# Для юрлиц / ИП с валидным ИНН — реальная проверка (Get-CounterpartyLiveInfo),
# с указанием уровня риска; для физлиц и записей без ИНН — «не проверялся».
# -Live:$false (автотесты) — без внешних запросов.
function Get-CounterpartyRisk {
    param([string]$Name, [string]$Inn, [double]$Amount, [int]$Count, [switch]$Live)

    $inn = ([string]$Inn -replace '\s', '').Trim()
    $flags = @()
    $riskScore = 0
    $riskLevel = 'unknown'
    $riskText = ''
    $checked = $false

    $innOk = ($inn -ne '') -and (Test-InnChecksum $inn)
    if (-not $innOk) {
        if ($inn -ne '') { $riskText = 'Не проверялся: некорректный ИНН' }
        else { $riskText = 'Не проверялся: нет ИНН' }
    } else {
        $info = $null
        if ($Live) { $info = Get-CounterpartyLiveInfo -Inn $inn }
        if ($null -eq $info) {
            $riskText = 'Не проверялся: нет данных источника'
        } else {
            $checked = $true
            $high = $false
            if ($info['liquidation'] -or $info['status'] -eq 'LIQUIDATED' -or $info['status'] -eq 'LIQUIDATING') {
                $flags += 'ликвидация / прекращение деятельности'; $riskScore += 40; $high = $true
            }
            if ($info['bankruptcy']) { $flags += 'банкротство'; $riskScore += 40; $high = $true }
            if ($info['intent']) { $flags += 'намерение о банкротстве'; $riskScore += 10 }
            if ($info['invalid']) { $flags += 'недостоверные сведения ЕГРЮЛ'; $riskScore += 20 }
            if ([int]$info['addressMass'] -gt 10) { $flags += 'массовый адрес'; $riskScore += 15 }
            if ([int]$info['massDirector'] -gt 3) { $flags += 'массовый руководитель'; $riskScore += 15 }
            if ([int]$info['massFounder'] -gt 0) { $flags += 'массовый учредитель'; $riskScore += 15 }

            if ($flags.Count -eq 0) {
                $riskLevel = 'low'
                $riskText = 'Низкий риск: проверен, признаков не выявлено'
            } elseif ($high) {
                $riskLevel = 'high'
                $riskText = 'Высокий риск: ' + ($flags -join '; ')
            } else {
                $riskLevel = 'medium'
                $riskText = 'Средний риск: ' + ($flags -join '; ')
            }
        }
    }

    return @{
        name      = $Name
        inn       = $inn
        amount    = [math]::Round($Amount, 2)
        count     = $Count
        flags     = $flags
        riskScore = $riskScore
        riskLevel = $riskLevel
        riskText  = $riskText
        checked   = $checked
        known     = $checked
    }
}

# Кросс-проверка контрагентов по выписке:
#   incoming — ТОП-5 по сумме поступлений (по плательщикам);
#   outgoing — ТОП-5 по сумме списаний (по получателям).
# Возвращает @{ incoming = @(...); outgoing = @(...) }.
function Get-CounterpartyCrossCheck {
    param($Statement, [int]$Top = 5, [switch]$Live)

    $ops = @($Statement.operations)
    $result = @{ incoming = @(); outgoing = @() }
    foreach ($dir in @('in', 'out')) {
        $byCp = @{}
        foreach ($o in $ops) {
            if ($o.direction -ne $dir) { continue }
            $k = [string]$o.counterparty
            if (-not $k) { continue }
            if (-not $byCp.ContainsKey($k)) {
                $byCp[$k] = @{ name = $k; inn = [string]$o.counterpartyInn; amount = 0.0; count = 0 }
            }
            if (-not $byCp[$k].inn -and $o.counterpartyInn) { $byCp[$k].inn = [string]$o.counterpartyInn }
            $byCp[$k].amount += [double]$o.amount
            $byCp[$k].count += 1
        }

        # Сортировка по сумме убыванию. У Hashtable свойство-ключ через Sort-Object
        # -Property разрешается ненадёжно (прежний ТОП-10 шёл без сортировки),
        # поэтому сортируем по вычисляемому выражению.
        $sorted = @($byCp.Values | Sort-Object -Property @{ Expression = { [double]$_.amount }; Descending = $true })
        $list = @()
        $i = 0
        foreach ($c in $sorted) {
            if ($i -ge $Top) { break }
            $list += (Get-CounterpartyRisk -Name $c.name -Inn $c.inn -Amount $c.amount -Count $c.count -Live:$Live)
            $i++
        }
        if ($dir -eq 'in') { $result['incoming'] = $list } else { $result['outgoing'] = $list }
    }
    return $result
}

# Возможные бенефициары: учредители — физические лица из карточки организации
# (ЕГРЮЛ / ЧЕККО). Учредители-юрлица в кандидаты не попадают; руководитель
# сам по себе кандидатом не считается. Сортировка — по доле в уставном
# капитале по убыванию. $Statement оставлен в сигнатуре для совместимости.
function Find-Beneficiaries {
    param($Statement = $null, $Company = $null)

    $founders = @()
    if ($null -ne $Company) {
        $fl = Get-Prop $Company 'founders'
        if ($null -ne $fl) { $founders = @($fl) }
    }

    $candidates = @()
    foreach ($f in $founders) {
        if ($null -eq $f) { continue }
        $ftype = [string](Get-Prop $f 'type')
        if ($ftype -and $ftype -ne 'person') { continue }
        $fio = [string](Get-Prop $f 'fio')
        if (-not $fio) { continue }
        $inn = [string](Get-Prop $f 'inn')
        $share = 0.0
        $sv = Get-Prop $f 'share'
        if ($null -ne $sv) { try { $share = [double]$sv } catch { $share = 0.0 } }
        $reason = 'учредитель (доля не указана)'
        if ($share -gt 0) { $reason = 'учредитель, доля в уставном капитале ' + $share.ToString('0.##') + '%' }
        $candidates += @{ kind = 'founder'; name = $fio; inn = $inn; amount = 0; share = $share; reason = $reason }
    }

    $sorted = @($candidates | Sort-Object -Property @{ Expression = { [double]$_.share }; Descending = $true })
    return $sorted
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
    $liveCross = ($Options.ContainsKey('liveCrossCheck') -and [bool]$Options['liveCrossCheck'])
    $cross = Get-CounterpartyCrossCheck -Statement $Statement -Live:$liveCross
    $bene = @(Find-Beneficiaries -Statement $Statement -Company $company)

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
