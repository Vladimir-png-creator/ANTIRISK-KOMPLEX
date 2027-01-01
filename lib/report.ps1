# -*- coding: utf-8 -*-
# Отчёт: HTML по 11 блокам, JSON, печать в PDF.

function Get-HtmlEncoded {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return $Text.Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;').Replace('"','&quot;')
}

function Format-Money {
    param($Value)
    $v = [double]$Value
    return ($v.ToString('N2', [System.Globalization.CultureInfo]::GetCultureInfo('ru-RU'))) + ' ₽'
}

function Format-MoneyShort {
    param($Value)
    $v = [double]$Value
    if ([math]::Abs($v) -ge 1000000000) { return ([math]::Round($v/1000000000, 2).ToString() + ' млрд ₽') }
    if ([math]::Abs($v) -ge 1000000) { return ([math]::Round($v/1000000, 2).ToString() + ' млн ₽') }
    if ([math]::Abs($v) -ge 1000) { return ([math]::Round($v/1000, 1).ToString() + ' тыс. ₽') }
    return ($v.ToString('N0', [System.Globalization.CultureInfo]::GetCultureInfo('ru-RU')) + ' ₽')
}

# Сумма без копеек: 10 000 ₽ (уставный капитал и т. п.).
function Format-MoneyWhole {
    param($Value)
    $v = [double]$Value
    return ($v.ToString('N0', [System.Globalization.CultureInfo]::GetCultureInfo('ru-RU')) + ' ₽')
}

# Имя файла PDF-отчёта для скачивания:
# ANTIRISK_ООО (НАЗВАНИЕ). ДД.ММ.ГГГГ.pdf (для ИП — ANTIRISK_ИП (...)).
function Get-ReportPdfFileName {
    param($Verdict, $Check = $null)

    $subject = Get-Prop $Verdict 'subject'
    if ($null -eq $subject -and $null -ne $Check) { $subject = Get-Prop $Check 'subject' }

    $type = [string](Get-Prop $subject 'type')
    $isIp = ($type -eq 'ip' -or $type -eq 'ie')
    $inn = [string](Get-Prop $Verdict 'inn')
    if (-not $inn -and $null -ne $Check) { $inn = [string](Get-Prop $Check 'inn') }
    if (-not $inn) { $inn = [string](Get-Prop $subject 'inn') }

    $shortName = ([string](Get-Prop $subject 'shortName')).Trim()
    $fullName = ([string](Get-Prop $subject 'name')).Trim()

    $longForms = [ordered]@{
        'ПУБЛИЧНОЕ АКЦИОНЕРНОЕ ОБЩЕСТВО' = 'ПАО'
        'ОТКРЫТОЕ АКЦИОНЕРНОЕ ОБЩЕСТВО' = 'ОАО'
        'ЗАКРЫТОЕ АКЦИОНЕРНОЕ ОБЩЕСТВО' = 'ЗАО'
        'ОБЩЕСТВО С ОГРАНИЧЕННОЙ ОТВЕТСТВЕННОСТЬЮ' = 'ООО'
        'АКЦИОНЕРНОЕ ОБЩЕСТВО' = 'АО'
        'ИНДИВИДУАЛЬНЫЙ ПРЕДПРИНИМАТЕЛЬ' = 'ИП'
        'НЕКОММЕРЧЕСКАЯ ОРГАНИЗАЦИЯ' = 'НКО'
        'ГОСУДАРСТВЕННОЕ УНИТАРНОЕ ПРЕДПРИЯТИЕ' = 'ГУП'
        'МУНИЦИПАЛЬНОЕ УНИТАРНОЕ ПРЕДПРИЯТИЕ' = 'МУП'
    }
    $shortForms = @('ООО','ОАО','ЗАО','ПАО','АО','ИП','НКО','ГУП','МУП','ФГУП','КФХ','ТСЖ','СНТ','АНО','ПК','ПО')

    $stripQuotes = {
        param([string]$Text)
        return $Text.Trim().Trim([char[]]@(' ', '"', '«', '»', '“', '”', "'", '`'))
    }

    $parseForm = {
        param([string]$Text)
        $res = @{ form = ''; rest = '' }
        $t = ([string]$Text).Trim()
        if (-not $t) { return $res }
        $upper = $t.ToUpperInvariant()

        foreach ($k in $longForms.Keys) {
            if ($upper.StartsWith($k)) {
                $after = ''
                if ($t.Length -gt $k.Length) {
                    $after = $t.Substring($k.Length).TrimStart(' ', ',', '.', '-')
                }
                $res.form = [string]$longForms[$k]
                $res.rest = (& $stripQuotes $after)
                return $res
            }
        }

        $parts = $t -split '\s+', 2
        $first = $parts[0].Trim().ToUpperInvariant()
        if ($shortForms -contains $first) {
            $rest = ''
            if ($parts.Count -gt 1) { $rest = $parts[1] }
            elseif ($t.Length -gt $parts[0].Length) { $rest = $t.Substring($parts[0].Length) }
            $res.form = $first
            $res.rest = (& $stripQuotes $rest)
            return $res
        }

        # Слитное написание формы и названия: ООО"ДТП ОНЛАЙН", ООО«ДТП ОНЛАЙН».
        foreach ($sf in $shortForms) {
            if ($upper.StartsWith($sf) -and $t.Length -gt $sf.Length) {
                $next = $t.Substring($sf.Length, 1)
                if ($next -eq '"' -or $next -eq '«' -or $next -eq '“' -or $next -eq "'") {
                    $res.form = $sf
                    $res.rest = (& $stripQuotes ($t.Substring($sf.Length).TrimStart(' ', '-', '.')))
                    return $res
                }
            }
        }

        $res.rest = (& $stripQuotes $t)
        return $res
    }

    $pShort = & $parseForm $shortName
    $pFull = & $parseForm $fullName
    $form = ''
    $name = ''
    if ($pShort.form) {
        $form = $pShort.form
        $name = $pShort.rest
    }
    if (-not $form -and $pFull.form) { $form = $pFull.form }
    if (-not $name) {
        if ($pFull.rest) { $name = $pFull.rest }
        elseif (-not $pShort.form -and $shortName) { $name = $pShort.rest }
    }
    if ($isIp) { $form = 'ИП' }
    if (-not $form) {
        if ($isIp) { $form = 'ИП' } else { $form = 'ООО' }
    }
    if ($name -eq $form) { $name = '' }
    if (-not $name) {
        $name = $shortName
        if (-not $name) { $name = $fullName }
    }

    # Запрещённые в имени файла Windows символы и лишние пробелы.
    $name = [regex]::Replace($name, '[<>:"/\\|?*\x00-\x1F]', ' ')
    $name = ($name -replace '\s+', ' ').Trim().TrimEnd('.')
    if ($name.Length -gt 120) { $name = $name.Substring(0, 120).TrimEnd(' ', '.') }
    if (-not $name) {
        if ($inn) { $name = 'ИНН ' + $inn } else { $name = 'без названия' }
    }

    $dt = $null
    if ($null -ne $Verdict) { $dt = ConvertTo-DateOrNull (Get-Prop $Verdict 'checkedAt') }
    if ($null -eq $dt -and $null -ne $Check) {
        $dt = ConvertTo-DateOrNull (Get-Prop $Check 'finishedAt')
        if ($null -eq $dt) { $dt = ConvertTo-DateOrNull (Get-Prop $Check 'startedAt') }
    }
    if ($null -eq $dt) { $dt = (Get-Date).Date }
    $dateTxt = $dt.ToString('dd.MM.yyyy')

    return ('ANTIRISK_' + $form + ' (' + $name + '). ' + $dateTxt + '.pdf')
}

# Возраст компании с даты регистрации: «4 года 8 месяцев».
function Get-OrgAgeText {
    param($RegDate)
    $d = ConvertTo-DateOrNull $RegDate
    if ($null -eq $d) { return '' }
    $now = (Get-Date).Date
    if ($d -gt $now) { return '' }
    $months = ($now.Year - $d.Year) * 12 + ($now.Month - $d.Month)
    if ($now.Day -lt $d.Day) { $months-- }
    if ($months -lt 0) { $months = 0 }
    $years = [int][math]::Floor($months / 12)
    $rem = [int]($months % 12)
    $parts = @()
    if ($years -gt 0) { $parts += (Format-RuPlural $years 'год' 'года' 'лет') }
    if ($rem -gt 0) { $parts += (Format-RuPlural $rem 'месяц' 'месяца' 'месяцев') }
    if ($parts.Count -eq 0) { return 'менее месяца' }
    return ($parts -join ' ')
}

# Краткое описание организации для блока перед связанными физическими лицами
# (аналог «Главное о компании» точечной программы ANTIRISK PRO).
function Get-OrgSummaryText {
    param($Subject)
    if ($null -eq $Subject) { return '' }

    $type = [string](Get-Prop $Subject 'type')
    $isIp = ($type -eq 'ip' -or $type -eq 'ie')
    $shortName = [string](Get-Prop $Subject 'shortName')
    $fullName = [string](Get-Prop $Subject 'name')
    $nm = $shortName
    if (-not $nm) { $nm = $fullName }
    $form = 'организация'
    if ($isIp) { $form = 'индивидуальный предприниматель' }

    $bits = @()
    if ($nm) { $bits += ($nm + ' — ' + $form) }

    $okved = [string](Get-Prop $Subject 'okved')
    $okvedName = [string](Get-Prop $Subject 'okvedName')
    if ($okved -and $okvedName) {
        $lower = $okvedName.Substring(0,1).ToLower() + $okvedName.Substring(1)
        $bits += ('Основной вид деятельности — ' + $lower + ' (ОКВЭД ' + $okved + ')')
    } elseif ($okved) {
        $bits += ('Основной вид деятельности — ОКВЭД ' + $okved)
    }

    $regRaw = [string](Get-Prop $Subject 'registrationDate')
    $regDate = Format-DateRu $regRaw
    if ($regDate -ne '—') {
        $age = Get-OrgAgeText $regRaw
        if ($age) { $bits += ('Дата регистрации — ' + $regDate + ', стаж ' + $age) }
        else { $bits += ('Дата регистрации — ' + $regDate) }
    }

    $statusText = [string](Get-Prop $Subject 'statusText')
    if ($statusText) { $bits += ('Статус — ' + $statusText) }

    if (-not $isIp) {
        $dirFio = ([string](Get-Prop $Subject 'directorFio')).Trim()
        $founders = @()
        $fl = Get-Prop $Subject 'founders'
        if ($null -ne $fl) { $founders = @($fl) }

        $singleSame = $false
        if ($dirFio -and $founders.Count -eq 1) {
            $f0 = $founders[0]
            if ($null -ne $f0 -and [string](Get-Prop $f0 'type') -eq 'person') {
                $ffio = ([string](Get-Prop $f0 'fio')).Trim()
                $share = Get-Prop $f0 'share'
                if ($ffio -and $ffio -eq $dirFio -and $null -ne $share -and [double]$share -ge 100) { $singleSame = $true }
            }
        }
        if ($dirFio) {
            if ($singleSame) {
                $bits += ('Руководитель и единственный учредитель (100 %) — ' + $dirFio)
            } else {
                $line = 'Руководитель — ' + $dirFio
                $dirInn = [string](Get-Prop $Subject 'directorInn')
                if ($dirInn) { $line += ' (ИНН ' + $dirInn + ')' }
                $bits += $line
            }
        }
    }

    $emp = Get-Prop $Subject 'employees'
    if (-not $isIp -and $null -ne $emp -and [double]$emp -gt 0) {
        $bits += ('Среднесписочная численность — ' + (Format-RuPlural ([int]$emp) 'сотрудник' 'сотрудника' 'сотрудников'))
    }
    $cap = Get-Prop $Subject 'charterCapital'
    if ($null -ne $cap -and [double]$cap -gt 0) {
        $bits += ('Уставный капитал — ' + (Format-MoneyWhole $cap))
    }

    return (($bits -join '. ').TrimEnd('.') + '.')
}

# Основные показатели организации для плиток WEB-страницы и таблицы отчёта.
# Возвращает массив @{ label; value; sub }. Нет данных — «—» с пояснением.
function Get-OrgKeyIndicators {
    param($Subject)
    $list = New-Object System.Collections.ArrayList
    if ($null -eq $Subject) { return ,@() }

    $type = [string](Get-Prop $Subject 'type')
    $isIp = ($type -eq 'ip' -or $type -eq 'ie')

    # 1. Возраст компании
    $regRaw = [string](Get-Prop $Subject 'registrationDate')
    $age = Get-OrgAgeText $regRaw
    $regTxt = Format-DateRu $regRaw
    if ($age) {
        $sub = if ($regTxt -ne '—') { 'с ' + $regTxt } else { 'по дате регистрации' }
        [void]$list.Add(@{ label = 'Возраст компании'; value = $age; sub = $sub })
    } else {
        [void]$list.Add(@{ label = 'Возраст компании'; value = '—'; sub = 'нет даты регистрации' })
    }

    # 2. Уставный капитал
    $cap = Get-Prop $Subject 'charterCapital'
    if ($null -ne $cap -and [double]$cap -gt 0) {
        [void]$list.Add(@{ label = 'Уставный капитал'; value = (Format-MoneyWhole $cap); sub = 'по данным ЕГРЮЛ' })
    } else {
        [void]$list.Add(@{ label = 'Уставный капитал'; value = '—'; sub = 'нет данных' })
    }

    # 3. Численность
    $emp = Get-Prop $Subject 'employees'
    if ($isIp) {
        [void]$list.Add(@{ label = 'Численность'; value = '—'; sub = 'не применимо (ИП)' })
    } elseif ($null -ne $emp -and [double]$emp -gt 0) {
        [void]$list.Add(@{ label = 'Численность'; value = ([string][int]$emp + ' чел.'); sub = 'среднесписочная' })
    } else {
        [void]$list.Add(@{ label = 'Численность'; value = '—'; sub = 'нет данных' })
    }

    # 4. Учредители
    $founders = @()
    $fl = Get-Prop $Subject 'founders'
    if ($null -ne $fl) { $founders = @($fl) }
    $fCount = 0
    $dirShare = 0.0
    $dirFio = ([string](Get-Prop $Subject 'directorFio')).Trim()
    foreach ($f in $founders) {
        if ($null -eq $f) { continue }
        $fCount++
        if (-not $isIp -and $dirFio -and [string](Get-Prop $f 'type') -eq 'person') {
            $ffio = ([string](Get-Prop $f 'fio')).Trim()
            if ($ffio -and $ffio -eq $dirFio) {
                $sh = Get-Prop $f 'share'
                if ($null -ne $sh) { $dirShare += [double]$sh }
            }
        }
    }
    if ($isIp) {
        [void]$list.Add(@{ label = 'Учредители'; value = '—'; sub = 'не применимо (ИП)' })
    } elseif ($fCount -gt 0) {
        $sub = 'по данным ЕГРЮЛ / ЧЕККО'
        if ($dirShare -gt 0) { $sub = 'доля руководителя — ' + ([double]$dirShare).ToString('0.##') + '%' }
        [void]$list.Add(@{ label = 'Учредители'; value = [string]$fCount; sub = $sub })
    } else {
        [void]$list.Add(@{ label = 'Учредители'; value = '—'; sub = 'сведений нет' })
    }

    # 5. Арбитраж
    $arb = Get-Prop $Subject 'arbitration'
    if ($null -ne $arb -and [bool](Get-Prop $arb 'checked')) {
        $arbTotal = [int](Get-Prop $arb 'total')
        $defCnt = [int](Get-Prop $arb 'defendantCount')
        $defSum = [double](Get-Prop $arb 'defendantSum')
        $defAct = [int](Get-Prop $arb 'defendantActive')
        $sub = 'ответчиком не выступала'
        if ($defCnt -gt 0) {
            $sub = 'ответчик: ' + $defCnt + ' на ' + (Format-MoneyShort $defSum)
            if ($defAct -gt 0) { $sub += ' (в производстве ' + $defAct + ')' }
        }
        [void]$list.Add(@{ label = 'Арбитражные дела'; value = [string]$arbTotal; sub = $sub })
    } else {
        [void]$list.Add(@{ label = 'Арбитражные дела'; value = '—'; sub = 'не проверялось' })
    }

    # 6. Исполнительные производства ФССП
    $enf = Get-Prop $Subject 'enforcements'
    if ($null -ne $enf -and [bool](Get-Prop $enf 'checked')) {
        $enfTotal = [int](Get-Prop $enf 'total')
        $debt = [double](Get-Prop $enf 'totalDebt')
        $rem = [double](Get-Prop $enf 'remainingDebt')
        $sub = 'задолженность ' + (Format-MoneyShort $debt)
        if ($rem -gt 0) { $sub += ', остаток ' + (Format-MoneyShort $rem) }
        [void]$list.Add(@{ label = 'Исполнительные производства'; value = [string]$enfTotal; sub = $sub })
    } else {
        [void]$list.Add(@{ label = 'Исполнительные производства'; value = '—'; sub = 'не проверялось' })
    }

    # 7. Организаций под руководством (массовость руководителя)
    $massDir = Get-Prop $Subject 'massDirector'
    if ($isIp) {
        [void]$list.Add(@{ label = 'Организаций под руководством'; value = '—'; sub = 'не применимо (ИП)' })
    } elseif ($null -ne $massDir -and [int]$massDir -gt 0) {
        $sub = 'по данным карточки'
        if ([int]$massDir -gt 1) { $sub = 'признак массовости' }
        [void]$list.Add(@{ label = 'Организаций под руководством'; value = [string]([int]$massDir); sub = $sub })
    } else {
        [void]$list.Add(@{ label = 'Организаций под руководством'; value = '—'; sub = 'нет данных' })
    }

    # 8. Связанные организации
    $linked = @()
    $lk = Get-Prop $Subject 'linkedOrgs'
    if ($null -ne $lk) { $linked = @($lk) }
    $lCount = 0
    foreach ($g in $linked) { if ($null -ne $g) { $lCount++ } }
    if ($lCount -gt 0) {
        [void]$list.Add(@{ label = 'Связанные организации'; value = [string]$lCount; sub = 'по руководителю и учредителям' })
    } else {
        [void]$list.Add(@{ label = 'Связанные организации'; value = '0'; sub = 'связей не найдено' })
    }

    return ,@($list.ToArray())
}

# Столбец ФССП «Дата, причина окончания или прекращения ИП (основание)»:
#  - status = 'active'  → «действующее»;
#  - status = 'stopped' → дата и причина из API-ASSIST (stop_date / stop_reason,
#    причина с основанием: статья, часть, пункт);
#  - статус не передан (bank-checkup, старые записи) → «нет данных».
function Format-EnforcementStatus {
    param($Item)
    $st = [string](Get-Prop $Item 'status')
    if ($st -eq 'active') { return 'действующее' }
    if ($st -ne 'stopped') { return 'нет данных' }
    $sd = ([string](Get-Prop $Item 'stopDate')).Trim()
    $reason = ([string](Get-Prop $Item 'stopReason')).Trim()
    $d = ''
    if ($sd) { $d = Format-DateRu $sd }
    if ($d -and $reason) { return ($d + ' — ' + $reason) }
    if ($reason) { return $reason }
    if ($d) { return $d }
    return 'прекращено'
}

function Build-ReportHtml {
    param($Verdict, $Check = $null)

    # Нормализация коллекций: после JSON одиночный элемент — не массив.
    $Verdict.persons = ConvertTo-List $Verdict.persons
    $Verdict.fired = ConvertTo-List $Verdict.fired
    $Verdict.clean = ConvertTo-List $Verdict.clean
    $Verdict.notChecked = ConvertTo-List $Verdict.notChecked
    $Verdict.notApplicable = ConvertTo-List $Verdict.notApplicable
    $Verdict.advice = ConvertTo-List $Verdict.advice
    $Verdict.stopFactors = ConvertTo-List $Verdict.stopFactors

    $zone = [string]$Verdict.zone
    $zoneColor = Format-ZoneColor $zone
    $zoneName = Format-ZoneName $zone
    $subject = $Verdict.subject

    $scoreText = '—'
    if ($null -ne $Verdict.score) { $scoreText = [string]$Verdict.score }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<title>АнтиРиск — отчёт о проверке</title>')
    [void]$sb.AppendLine(@'
<style>
  @page { size: A4; margin: 14mm 12mm; }
  body { font-family: Arial, Helvetica, sans-serif; font-size: 10.5pt; color: #1f2933; line-height: 1.45; margin: 0; }
  h1 { font-size: 20pt; color: #1B3A5C; margin: 0 0 4px 0; }
  .rhead { display: flex; align-items: center; gap: 12px; margin: 0; }
  .rhead .rlogo { width: 42px; height: 48px; flex: none; display: block; }
  .rhead-text { min-width: 0; }
  .rhead h1 { margin: 0; }
  h2 { font-size: 13pt; color: #1B3A5C; margin: 22px 0 8px 0; border-bottom: 1px solid #cbd5e1; padding-bottom: 4px; }
  h3 { font-size: 11pt; color: #1B3A5C; margin: 14px 0 6px 0; }
  .brand { color: #3a8dde; font-size: 10pt; font-weight: bold; letter-spacing: 1px; }
  .muted { color: #6b7a8f; font-size: 9pt; }
  .head { border: 1px solid #cbd5e1; padding: 12px 14px; margin: 10px 0 4px 0; }
  .scorebox { display: flex; align-items: center; gap: 18px; margin: 14px 0; }
  .badge { display: inline-block; padding: 6px 14px; border-radius: 4px; color: #fff; font-weight: bold; font-size: 13pt; }
  .score { font-size: 30pt; font-weight: bold; color: #1B3A5C; }
  table { border-collapse: collapse; width: 100%; font-size: 9pt; margin: 6px 0 10px 0; }
  th { background: #1B3A5C; color: #fff; text-align: left; padding: 5px 7px; font-weight: bold; }
  td { border: 1px solid #d6dee6; padding: 5px 7px; vertical-align: top; }
  tr:nth-child(even) td { background: #f3f7fb; }
  .table-scroll { max-height: 340px; overflow-y: auto; border: 1px solid #d6dee6; margin: 6px 0 10px 0; }
  .table-scroll.fssp { max-height: 220px; }
  .table-scroll table { margin: 0; }
  @media print { .table-scroll, .table-scroll.fssp { max-height: none; overflow: visible; border: 0; } }
  .kv td:first-child { width: 32%; color: #52606d; }
  .fired { border-left: 3px solid #B5541F; }
  .clean { border-left: 3px solid #2E7D32; }
  .note { background: #eaf2f9; border-left: 3px solid #3a8dde; padding: 8px 12px; margin: 8px 0; font-size: 9.5pt; }
  .advice { border: 1px solid #cbd5e1; padding: 8px 12px; margin: 6px 0; }
  .advice .t { font-weight: bold; color: #1B3A5C; }
  .small { font-size: 8.5pt; color: #6b7a8f; }
  ul { margin: 4px 0 8px 0; padding-left: 18px; }
  li { margin-bottom: 3px; }
  .footer { margin-top: 26px; border-top: 1px solid #cbd5e1; padding-top: 8px; font-size: 8pt; color: #6b7a8f; }
  .legal-card { border: 1px solid #cbd5e1; border-radius: 8px; padding: 12px 14px; margin: 18px 0 12px 0; background: #fff; page-break-inside: avoid; }
  .legal-txt { font-size: 10pt; color: #1f2933; line-height: 1.5; }
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; }
  .card { border: 1px solid #d6dee6; padding: 8px 10px; }
  .card .n { font-size: 15pt; font-weight: bold; color: #1B3A5C; }
  .card .l { font-size: 8pt; color: #6b7a8f; }
  .topbar { text-align: right; margin: 0 0 8px 0; }
  .newcheck { display: inline-block; background: #3a8dde; color: #fff; text-decoration: none; padding: 7px 16px; border-radius: 8px; font-weight: bold; font-size: 10pt; }
  .newcheck:hover { background: #2f77c6; }
  @media print { .no-print { display: none !important; } }
</style></head><body>
'@)

    # ---------- 1. Шапка ----------
    [void]$sb.AppendLine('<div class="topbar no-print"><a class="newcheck" href="/">&larr; Новая проверка</a></div>')
    $logoSvg = '<svg class="rlogo" viewBox="0 0 72 82" width="42" height="48" xmlns="http://www.w3.org/2000/svg" aria-hidden="true"><defs><linearGradient id="sg" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#2E5C8A"/><stop offset="100%" stop-color="#1B3A5C"/></linearGradient></defs><path d="M36 2 L68 12 L68 42 C68 60 54 72 36 80 C18 72 4 60 4 42 L4 12 Z" fill="url(#sg)" stroke="#16304A" stroke-width="2"/><path d="M36 8 L62 16 L62 42 C62 56 51 66 36 73 C21 66 10 56 10 42 L10 16 Z" fill="none" stroke="#7FA8CC" stroke-width="1.5" opacity="0.6"/><path d="M22 40 L32 50 L50 30" fill="none" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/></svg>'
    [void]$sb.AppendLine('<div class="rhead">' + $logoSvg + '<div class="rhead-text"><div class="brand">АНТИРИСК</div><h1>Отчёт о проверке контрагента</h1></div></div>')
    [void]$sb.AppendLine('<div class="head">')
    [void]$sb.AppendLine('<div class="kv" style="font-size:10pt">')
    [void]$sb.AppendLine(('<b>Отчёт №</b> {0} &nbsp;·&nbsp; <b>Дата проверки:</b> {1} &nbsp;·&nbsp; <b>Версия методики:</b> {2}' -f (Get-HtmlEncoded $Verdict.verdictId), (Format-DateRu $Verdict.checkedAt), (Get-HtmlEncoded $Verdict.methodVersion)))
    [void]$sb.AppendLine('</div></div>')

    # ---------- 2. Решение ----------
    [void]$sb.AppendLine('<div class="scorebox">')
    if ($zone -eq 'stop') {
        [void]$sb.AppendLine(('<span class="badge" style="background:{0}">СТОП</span>' -f $zoneColor))
        [void]$sb.AppendLine('<div><div style="font-size:13pt;font-weight:bold;color:#8E1B1B">Проверка прекращена: сработал стоп-фактор</div><div class="muted">Скоринг не рассчитывался</div></div>')
    } else {
        [void]$sb.AppendLine(('<span class="score">{0}</span><span class="muted" style="font-size:11pt">/ 100</span>' -f $scoreText))
        [void]$sb.AppendLine(('<span class="badge" style="background:{0}">{1}</span>' -f $zoneColor, (Get-HtmlEncoded $zoneName)))
    }
    [void]$sb.AppendLine('</div>')

    if ($zone -eq 'stop' -and $Verdict.stopFactors.Count -gt 0) {
        [void]$sb.AppendLine('<h2>Стоп-факторы</h2><table><tr><th style="width:8%">Код</th><th style="width:38%">Основание</th><th>Факт</th><th style="width:20%">Источник</th></tr>')
        foreach ($s in $Verdict.stopFactors) {
            [void]$sb.AppendLine(('<tr class="fired"><td><b>{0}</b></td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (Get-HtmlEncoded $s.code), (Get-HtmlEncoded $s.title), (Get-HtmlEncoded $s.fact), (Get-HtmlEncoded $s.source)))
        }
        [void]$sb.AppendLine('</table>')
    }

    # ---------- 3. Кто проверялся / описание организации и основные показатели ----------
    [void]$sb.AppendLine('<h2>Кто проверялся</h2>')
    if ($null -ne $subject) {
        $orgSummaryR = Get-OrgSummaryText $subject
        if ($orgSummaryR) {
            [void]$sb.AppendLine(('<div class="note">{0}</div>' -f (Get-HtmlEncoded $orgSummaryR)))
        }
        $subjType = [string](Get-Prop $subject 'type')
        $subjIsIp = ($subjType -eq 'ip' -or $subjType -eq 'ie')
        $subjRegTxt = Format-DateRu ([string](Get-Prop $subject 'registrationDate'))
        $subjDirFio = [string](Get-Prop $subject 'directorFio')
        $subjDirInn = [string](Get-Prop $subject 'directorInn')
        $subjDirCell = Get-HtmlEncoded $subjDirFio
        if ($subjIsIp) { $subjDirCell = '—' }
        elseif ($subjDirInn) {
            if ($subjDirCell) { $subjDirCell += ' (ИНН ' + (Get-HtmlEncoded $subjDirInn) + ')' }
            else { $subjDirCell = 'ИНН ' + (Get-HtmlEncoded $subjDirInn) }
        }
        if (-not $subjDirCell) { $subjDirCell = '—' }
        $subjCapVal = Get-Prop $subject 'charterCapital'
        $subjCapTxt = '—'
        if ($null -ne $subjCapVal -and [double]$subjCapVal -gt 0) { $subjCapTxt = Format-MoneyWhole $subjCapVal }
        $subjEmpVal = Get-Prop $subject 'employees'
        $subjEmpTxt = '—'
        if ($null -ne $subjEmpVal -and [double]$subjEmpVal -gt 0) { $subjEmpTxt = [string]([int]$subjEmpVal) }

        [void]$sb.AppendLine('<table class="kv">')
        [void]$sb.AppendLine(('<tr><td>Наименование</td><td><b>{0}</b></td></tr>' -f (Get-HtmlEncoded $subject.name)))
        [void]$sb.AppendLine(('<tr><td>ИНН / ОГРН / КПП</td><td>{0} / {1} / {2}</td></tr>' -f (Get-HtmlEncoded $subject.inn), (Get-HtmlEncoded $subject.ogrn), (Get-HtmlEncoded $subject.kpp)))
        [void]$sb.AppendLine(('<tr><td>Статус</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $subject.statusText)))
        if ($subjRegTxt -ne '—') {
            [void]$sb.AppendLine(('<tr><td>Дата регистрации</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $subjRegTxt)))
        }
        [void]$sb.AppendLine(('<tr><td>Адрес</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $subject.address)))
        [void]$sb.AppendLine(('<tr><td>Основной ОКВЭД</td><td>{0} — {1}</td></tr>' -f (Get-HtmlEncoded $subject.okved), (Get-HtmlEncoded $subject.okvedName)))
        [void]$sb.AppendLine(('<tr><td>Руководитель</td><td>{0}</td></tr>' -f $subjDirCell))
        [void]$sb.AppendLine(('<tr><td>Уставный капитал</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $subjCapTxt)))
        [void]$sb.AppendLine(('<tr><td>Среднесписочная численность</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $subjEmpTxt)))
        [void]$sb.AppendLine('</table>')

        $orgIndR = Get-OrgKeyIndicators $subject
        if (@($orgIndR).Count -gt 0) {
            [void]$sb.AppendLine('<h3>Основные показатели</h3>')
            [void]$sb.AppendLine('<table><tr><th style="width:34%">Показатель</th><th style="width:20%">Значение</th><th>Комментарий</th></tr>')
            foreach ($ind in @($orgIndR)) {
                if ($null -eq $ind) { continue }
                [void]$sb.AppendLine(('<tr><td>{0}</td><td><b>{1}</b></td><td>{2}</td></tr>' -f (Get-HtmlEncoded ([string]$ind.label)), (Get-HtmlEncoded ([string]$ind.value)), (Get-HtmlEncoded ([string]$ind.sub))))
            }
            [void]$sb.AppendLine('</table>')
        }
    } else {
        [void]$sb.AppendLine('<div class="note">Субъект не найден в ЕГРЮЛ либо проверка завершена до сбора реквизитов.</div>')
    }

    # лизинг (API-ASSIST fedresurs_zalog_api + счётчики ЧЕККО)
    $lzR = $null
    if ($null -ne $subject) { $lzR = Get-Prop $subject 'leasing' }
    if ($null -ne $lzR) {
        $lzItemsR = @()
        foreach ($it in (Get-PropList $lzR 'items')) { if ($null -ne $it) { $lzItemsR += $it } }
        $lzTotalR = [int](Get-Prop $lzR 'totalConcluded')
        $lzActiveR = [int](Get-Prop $lzR 'active')
        $lzStoppedR = [int](Get-Prop $lzR 'stopped')
        $lzEarlyR = [int](Get-Prop $lzR 'earlyStopped')
        $lzSrcR = [string](Get-Prop $lzR 'source')
        $maxEndR = $null; $namesR = @(); $hiddenR = 0
        foreach ($it in $lzItemsR) {
            $ed = ConvertTo-DateOrNull ([string](Get-Prop $it 'endDate'))
            if ($null -ne $ed -and ($null -eq $maxEndR -or $ed -gt $maxEndR)) { $maxEndR = $ed }
            if ([bool](Get-Prop $it 'lessorHidden')) { $hiddenR++ }
            else {
                $ln = [string](Get-Prop $it 'lessorName')
                if ($ln -and ($namesR -notcontains $ln)) { $namesR += $ln }
            }
        }
        $termR = '—'
        if ($null -ne $maxEndR) { $termR = 'до ' + $maxEndR.ToString('dd.MM.yyyy') }
        $lessorR = '—'
        if ($namesR.Count -gt 0) { $lessorR = ($namesR -join '; ') }
        elseif ($hiddenR -gt 0) { $lessorR = 'Сведения скрыты (ПП РФ №5)' }

        [void]$sb.AppendLine('<h2>Лизинг</h2>')
        if ($lzEarlyR -gt 0) {
            [void]$sb.AppendLine(('<div class="note"><b>АЛЯРМ: досрочное прекращение лизинга.</b> Прекращено ранее предусмотренного срока: {0}.</div>' -f $lzEarlyR))
        }
        $lzCsR = [int](Get-Prop $lzR 'checkoStops')
        if ($lzCsR -gt 0 -and $lzEarlyR -eq 0) {
            $sdR = (Get-PropList $lzR 'checkoStopDates')
            $txtR = 'По ЧЕККО прекращено договоров: ' + $lzCsR
            if ($sdR.Count -gt 0) { $txtR += ' (даты: ' + (@($sdR | ForEach-Object { Format-DateRu $_ }) -join ', ') + ')' }
            $txtR += '. Детали и предусмотренный срок в API-ASSIST не получены — проверьте на Федресурсе.'
            [void]$sb.AppendLine(('<div class="note">{0}</div>' -f (Get-HtmlEncoded $txtR)))
        }
        [void]$sb.AppendLine('<table class="kv">')
        [void]$sb.AppendLine(('<tr><td>Всего заключено</td><td><b>{0}</b></td></tr>' -f $lzTotalR))
        [void]$sb.AppendLine(('<tr><td>Действующих</td><td>{0}</td></tr>' -f $lzActiveR))
        $earlySuffix = ''
        if ($lzEarlyR -gt 0) { $earlySuffix = ' (досрочно: ' + $lzEarlyR + ')' }
        [void]$sb.AppendLine(('<tr><td>Прекращённых</td><td>{0}{1}</td></tr>' -f $lzStoppedR, $earlySuffix))
        [void]$sb.AppendLine(('<tr><td>Срок</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $termR)))
        [void]$sb.AppendLine(('<tr><td>Лизинговая компания</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $lessorR)))
        [void]$sb.AppendLine('</table>')
        if ($lzItemsR.Count -gt 0) {
            [void]$sb.AppendLine('<div class="table-scroll"><table><tr><th style="width:20%">Договор</th><th style="width:26%">Срок</th><th style="width:16%">Статус</th><th>Лизинговая компания</th></tr>')
            foreach ($it in $lzItemsR) {
                $cn = [string](Get-Prop $it 'contractNumber')
                if (-not $cn) { $cn = [string](Get-Prop $it 'messageNumber') }
                $cd = [string](Get-Prop $it 'contractDate')
                $doc = Get-HtmlEncoded $cn
                if ($cd) { $doc += '<br><span class="small">от ' + (Get-HtmlEncoded (Format-DateRu $cd)) + '</span>' }
                $sdIt = [string](Get-Prop $it 'startDate'); $edIt = [string](Get-Prop $it 'endDate')
                $term = (Get-HtmlEncoded (Format-DateRu $sdIt)) + ' — ' + (Get-HtmlEncoded (Format-DateRu $edIt))
                $stopD = [string](Get-Prop $it 'stopDate')
                if ($stopD) { $term += '<br><span class="small">прекращён: ' + (Get-HtmlEncoded (Format-DateRu $stopD)) + '</span>' }
                $st = [string](Get-Prop $it 'status'); $early = [bool](Get-Prop $it 'early')
                $ckIt = [string](Get-Prop $it 'closeKind')
                $stTxt = 'действует'
                if ($st -ne 'active' -or $stopD) {
                    if ($early -or $ckIt -eq 'early') { $stTxt = 'прекращён досрочно' }
                    elseif ($ckIt -eq 'planned') { $stTxt = 'Плановое завершение ДЛ' }
                    else { $stTxt = 'прекращён' }
                }
                if ($st -eq 'expired' -and -not $stopD -and -not $early) { $stTxt = 'истёк срок' }
                $ln = [string](Get-Prop $it 'lessorName')
                if ([bool](Get-Prop $it 'lessorHidden') -or -not $ln) { $ln = 'Сведения скрыты (ПП РФ №5)' }
                elseif ([bool](Get-Prop $it 'lessorByContract')) { $ln += ' (определено по номеру ДФА)' }
                [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f $doc, $term, (Get-HtmlEncoded $stTxt), (Get-HtmlEncoded $ln)))
            }
            [void]$sb.AppendLine('</table></div>')
        }
        [void]$sb.AppendLine(('<div class="small">Источник: {0}; Федресурс (ЕФРСФДЮЛ).</div>' -f (Get-HtmlEncoded $lzSrcR)))
    }

    # учредители (из карточки организации: ЕГРЮЛ / ЧЕККО)
    if ($null -ne $subject) {
        $fl = Get-Prop $subject 'founders'
        if ($null -ne $fl) {
            $flList = @($fl)
            $hasFounders = $false
            foreach ($f in $flList) { if ($null -ne $f) { $hasFounders = $true } }
            if ($hasFounders) {
                [void]$sb.AppendLine('<h3>Учредители</h3><table><tr><th>Учредитель</th><th style="width:14%">Тип</th><th style="width:22%">ИНН</th><th style="width:12%">Доля</th></tr>')
                foreach ($f in $flList) {
                    if ($null -eq $f) { continue }
                    $ftype = [string](Get-Prop $f 'type')
                    $fname = ''; $finn = ''
                    if ($ftype -eq 'person') { $fname = [string](Get-Prop $f 'fio'); $finn = [string](Get-Prop $f 'inn') }
                    else { $fname = [string](Get-Prop $f 'name'); $finn = [string](Get-Prop $f 'innLegal') }
                    if (-not $fname) { continue }
                    $share = Get-Prop $f 'share'
                    $shareTxt = ''
                    if ($null -ne $share -and [double]$share -gt 0) { $shareTxt = ([double]$share).ToString('0.##') + '%' }
                    $typeTxt = 'физлицо'; if ($ftype -ne 'person') { $typeTxt = 'юрлицо' }
                    [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (Get-HtmlEncoded $fname), $typeTxt, (Get-HtmlEncoded $finn), $shareTxt))
                }
                [void]$sb.AppendLine('</table>')
            }
        }
    }

    # возможные бенефициары (учредители-физлица из карточки организации)
    # для записей журнала, сохранённых до появления verdict.beneficiaries, список строится по founders
    $beneListR = Get-Prop $Verdict 'beneficiaries'
    if ($null -eq $beneListR) { $beneListR = @(Find-Beneficiaries -Statement $null -Company $subject) }
    $beneRowsR = ''
    $beneCountR = 0
    foreach ($b in @($beneListR)) {
        if ($null -eq $b) { continue }
        $bname = [string](Get-Prop $b 'name')
        if (-not $bname) { continue }
        $beneCountR++
        $beneRowsR += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td></tr>' -f (Get-HtmlEncoded $bname), (Get-HtmlEncoded ([string](Get-Prop $b 'inn'))), (Get-HtmlEncoded ([string](Get-Prop $b 'reason'))))
    }
    if ($beneCountR -gt 0) {
        [void]$sb.AppendLine('<h3>Возможные бенефициары</h3><table><tr><th>Кандидат</th><th style="width:22%">ИНН</th><th style="width:40%">Основание</th></tr>')
        [void]$sb.AppendLine($beneRowsR)
        [void]$sb.AppendLine('</table>')
        [void]$sb.AppendLine('<div class="note">Определяются из учредителей организации (физические лица) по данным карточки ЕГРЮЛ / ЧЕККО; доля — в уставном капитале.</div>')
    }

    # связанные компании (группа): тот же руководитель / учредители
    $grpListR = Get-Prop $Verdict 'groupCompanies'
    if ($null -eq $grpListR) { $grpListR = @(Get-GroupCompanies -Company $subject) }
    $grpRowsR = ''
    $grpCountR = 0
    foreach ($g in @($grpListR)) {
        if ($null -eq $g) { continue }
        $gname = [string](Get-Prop $g 'name')
        $ginn = [string](Get-Prop $g 'inn')
        $gogrn = [string](Get-Prop $g 'ogrn')
        if (-not $gname) { $gname = $ginn }
        if (-not $gname) { $gname = $gogrn }
        if (-not $gname) { continue }
        $grpCountR++
        $grels = @()
        $grv = Get-Prop $g 'relations'
        if ($null -ne $grv) { $grels = @($grv) }
        $gstatus = [string](Get-Prop $g 'statusText')
        if (-not $gstatus) { $gstatus = '—' }
        $grpRowsR += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (Get-HtmlEncoded $gname), (Get-HtmlEncoded $ginn), (Get-HtmlEncoded ($grels -join '; ')), (Get-HtmlEncoded $gstatus))
    }
    if ($grpCountR -gt 0) {
        [void]$sb.AppendLine('<h3>Связанные компании (группа)</h3><table><tr><th>Компания</th><th style="width:14%">ИНН</th><th style="width:36%">Связь</th><th style="width:18%">Статус</th></tr>')
        [void]$sb.AppendLine($grpRowsR)
        [void]$sb.AppendLine('</table>')
        [void]$sb.AppendLine('<div class="note">Организации, связанные с проверяемой через её руководителя и учредителей (данные карточки ЕГРЮЛ / ЧЕККО); статусы уточняются по ЧЕККО.</div>')
    }

    # судебные споры (арбитраж): данные bank-checkup
    $arbR = Get-Prop $subject 'arbitration'
    if ($null -ne $arbR -and [bool](Get-Prop $arbR 'checked')) {
        $arbRowsR = ''
        $arbShownR = 0
        foreach ($c in (ConvertTo-List (Get-Prop $arbR 'items'))) {
            if ($null -eq $c) { continue }
            $arbShownR++
            $cnum = [string](Get-Prop $c 'number')
            $curl = [string](Get-Prop $c 'url')
            $crole = [string](Get-Prop $c 'role')
            $roleTxt = $crole
            if ($crole -match '(?i)defend|ответч') { $roleTxt = 'ответчик' }
            elseif ($crole -match '(?i)plain|ист') { $roleTxt = 'истец' }
            $numCell = Get-HtmlEncoded $cnum
            if ($curl) { $numCell = '<a href="' + (Get-HtmlEncoded $curl) + '">' + (Get-HtmlEncoded $cnum) + '</a>' }
            $arbRowsR += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td></tr>' -f $numCell, (Get-HtmlEncoded (Format-DateRu ([string](Get-Prop $c 'date')))), (Get-HtmlEncoded ([string](Get-Prop $c 'court'))), (Get-HtmlEncoded $roleTxt), (Format-Money ([double](Get-Prop $c 'claim'))), (Get-HtmlEncoded ([string](Get-Prop $c 'outcome'))))
        }
        if ($arbShownR -gt 0) {
            $defCntArb = [int](Get-Prop $arbR 'defendantCount')
            $defSumArb = [double](Get-Prop $arbR 'defendantSum')
            $defActArb = [int](Get-Prop $arbR 'defendantActive')
            $plCntArb = [int](Get-Prop $arbR 'plaintiffCount')
            $arbSummary = 'Всего дел: ' + [int](Get-Prop $arbR 'total') + '; в качестве ответчика: ' + $defCntArb + ' на сумму ' + (Format-Money $defSumArb) + ' (в производстве: ' + $defActArb + '); в качестве истца: ' + $plCntArb + '.'
            [void]$sb.AppendLine('<h3>Судебные споры (арбитраж)</h3>')
            [void]$sb.AppendLine(('<div class="note">{0}</div>' -f (Get-HtmlEncoded $arbSummary)))
            [void]$sb.AppendLine('<div class="table-scroll"><table><tr><th>Дело</th><th style="width:10%">Дата</th><th style="width:22%">Суд</th><th style="width:10%">Роль</th><th style="width:16%">Сумма требований</th><th>Результат</th></tr>')
            [void]$sb.AppendLine($arbRowsR)
            [void]$sb.AppendLine('</table></div>')
            $arbSrcR = [string](Get-Prop $arbR 'source')
            if (-not $arbSrcR) { $arbSrcR = 'bank-checkup' }
            $arbSrcTxtR = $arbSrcR
            if ($arbSrcR -eq 'API-ASSIST') { $arbSrcTxtR = 'API-ASSIST (агрегатор)' }
            [void]$sb.AppendLine(('<div class="note">Источник: {0}; картотека арбитражных дел.</div>' -f (Get-HtmlEncoded $arbSrcTxtR)))
        }
    }

    # исполнительные производства (ФССП): агрегатор API-ASSIST или bank-checkup
    $enfR = Get-Prop $subject 'enforcements'
    if ($null -ne $enfR -and [bool](Get-Prop $enfR 'checked')) {
        $enfRowsR = ''
        $enfShownR = 0
        $enfActR = 0
        $enfStopR = 0
        foreach ($e in (ConvertTo-List (Get-Prop $enfR 'items'))) {
            if ($null -eq $e) { continue }
            $enfShownR++
            $enum = [string](Get-Prop $e 'number')
            $edoc = [string](Get-Prop $e 'document')
            $numCell = Get-HtmlEncoded $enum
            if ($edoc -and $enum) { $numCell = '<span title="' + (Get-HtmlEncoded $edoc) + '">' + (Get-HtmlEncoded $enum) + '</span>' }
            $eStR = Format-EnforcementStatus $e
            $eStCodeR = [string](Get-Prop $e 'status')
            if ($eStCodeR -eq 'active') { $enfActR++ } elseif ($eStCodeR -eq 'stopped') { $enfStopR++ }
            $enfRowsR += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td></tr>' -f $numCell, (Get-HtmlEncoded (Format-DateRu ([string](Get-Prop $e 'date')))), (Get-HtmlEncoded ([string](Get-Prop $e 'department'))), (Get-HtmlEncoded ([string](Get-Prop $e 'subject'))), (Format-Money ([double](Get-Prop $e 'debt'))), (Format-Money ([double](Get-Prop $e 'remaining'))), (Get-HtmlEncoded $eStR))
        }
        if ($enfShownR -gt 0) {
            $enfSumR = ''
            if (($enfActR + $enfStopR) -gt 0) { $enfSumR = '; действующих: ' + $enfActR + '; окончено/прекращено: ' + $enfStopR }
            $enfSummary = 'Всего производств: ' + [int](Get-Prop $enfR 'total') + $enfSumR + '; общая задолженность: ' + (Format-Money ([double](Get-Prop $enfR 'totalDebt'))) + '; остаток задолженности: ' + (Format-Money ([double](Get-Prop $enfR 'remainingDebt'))) + '.'
            $enfSrcR = [string](Get-Prop $enfR 'source')
            if (-not $enfSrcR) { $enfSrcR = 'bank-checkup' }
            $enfSrcTxtR = $enfSrcR
            if ($enfSrcR -eq 'API-ASSIST') { $enfSrcTxtR = 'API-ASSIST (агрегатор)' }
            [void]$sb.AppendLine('<h3>Исполнительные производства (ФССП)</h3>')
            [void]$sb.AppendLine(('<div class="note">{0}</div>' -f (Get-HtmlEncoded $enfSummary)))
            [void]$sb.AppendLine('<div class="table-scroll fssp"><table><tr><th>Производство</th><th style="width:9%">Дата</th><th style="width:14%">Подразделение</th><th>Предмет исполнения</th><th style="width:10%">Сумма долга</th><th style="width:9%">Остаток</th><th style="width:22%">Дата, причина окончания или прекращения ИП (основание)</th></tr>')
            [void]$sb.AppendLine($enfRowsR)
            [void]$sb.AppendLine('</table></div>')
            [void]$sb.AppendLine(('<div class="note">Источник: {0}; ФССП, исполнительные производства.</div>' -f (Get-HtmlEncoded $enfSrcTxtR)))
        }
    }

    # связанные лица
    if ($Verdict.persons.Count -gt 0) {
        [void]$sb.AppendLine('<h3>Связанные физические лица</h3><table><tr><th>ФИО</th><th style="width:14%">Роль</th><th style="width:14%">Дата рождения</th><th style="width:12%">Зона</th><th style="width:14%">Балл</th></tr>')
        foreach ($p in $Verdict.persons) {
            $pZone = '—'; $pScore = '—'
            if ($p.stopFactors.Count -gt 0) { $pZone = 'Стоп' }
            elseif ($p.indicators.Count -gt 0) {
                $psc = Get-ScoreResult -IndicatorResults $p.indicators -Coverage 1.0
                $pZone = Format-ZoneName $psc.zone
                $pScore = [string]$psc.score
            }
            $roleText = $p.role
            if ($p.role -eq 'director') { $roleText = 'руководитель' }
            elseif ($p.role -eq 'founder') { $roleText = 'учредитель' }
            $bd = $p.birthDate
            if (-not $bd) { $bd = 'не установлена' }
            [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f (Get-HtmlEncoded $p.fio), (Get-HtmlEncoded $roleText), (Get-HtmlEncoded $bd), (Get-HtmlEncoded $pZone), $pScore))
        }
        [void]$sb.AppendLine('</table>')
    }

    # проверка физических лиц по источникам (live)
    $psRowsR = ''
    foreach ($p in $Verdict.persons) {
        $psrcList = @()
        if ($null -ne $p.sources) { $psrcList = @($p.sources) }
        foreach ($s in $psrcList) {
            if ($null -eq $s) { continue }
            $stCode = [string]$s.status
            $stTxt = 'не проверялось'
            if ($stCode -eq 'found') { $stTxt = 'выявлено' }
            elseif ($stCode -eq 'not_found') { $stTxt = 'не выявлено' }
            elseif ($stCode -eq 'error') { $stTxt = 'ошибка источника' }
            $det = [string]$s.detail
            if ([string]$s.link) { $det += ' — ' + [string]$s.link }
            $psRowsR += ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (Get-HtmlEncoded ([string]$p.fio)), (Get-HtmlEncoded ([string]$s.title)), (Get-HtmlEncoded $stTxt), (Get-HtmlEncoded $det))
        }
    }
    if ($psRowsR) {
        [void]$sb.AppendLine('<h3>Проверка физических лиц по источникам</h3>')
        [void]$sb.AppendLine('<table><tr><th style="width:20%">ФИО</th><th style="width:22%">Источник</th><th style="width:14%">Результат</th><th>Подробности</th></tr>')
        [void]$sb.AppendLine($psRowsR)
        [void]$sb.AppendLine('</table>')
    }

    # ---------- 4. Сработавшие индикаторы ----------
    if ($Verdict.fired.Count -gt 0) {
        [void]$sb.AppendLine('<h2>Сработавшие индикаторы</h2>')
        [void]$sb.AppendLine('<table><tr><th style="width:7%">Код</th><th style="width:26%">Показатель</th><th>Факт</th><th style="width:18%">Порог</th><th style="width:6%">Вес</th></tr>')
        foreach ($i in $Verdict.fired) {
            [void]$sb.AppendLine(('<tr class="fired"><td><b>{0}</b></td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f `
                (Get-HtmlEncoded $i.code), (Get-HtmlEncoded $i.title), (Get-HtmlEncoded $i.fact), (Get-HtmlEncoded $i.threshold), $i.p))
        }
        [void]$sb.AppendLine('</table>')
        $modeText = 'Формула: q = p × conf; R = 1 − Π(1 − q); балл = 100 × min(1; K₀ × R).'
        if ([string]$Verdict.scoringMode -eq 'count') {
            $modeText = 'Модель «счёт признаков»: балл = 20 × число значимых сработавших признаков (p ≥ 0,15), максимум 100. Слабые признаки показаны как наблюдения и на балл не влияют.'
        }
        [void]$sb.AppendLine(('<div class="small">' + $modeText + '</div>'))
    }

    # ---------- 5. Что проверено и чисто ----------
    if ($Verdict.clean.Count -gt 0) {
        [void]$sb.AppendLine('<h2>Проверено, признак не выявлен</h2>')
        [void]$sb.AppendLine('<table><tr><th style="width:7%">Код</th><th style="width:40%">Проверка</th><th>Факт</th></tr>')
        foreach ($i in $Verdict.clean) {
            [void]$sb.AppendLine(('<tr class="clean"><td><b>{0}</b></td><td>{1}</td><td>{2}</td></tr>' -f (Get-HtmlEncoded $i.code), (Get-HtmlEncoded $i.title), (Get-HtmlEncoded $i.fact)))
        }
        [void]$sb.AppendLine('</table>')
    }

    # ---------- 6. Финансы и налоги ----------
    if ($null -ne $subject -and $null -ne $subject.financials) {
        [void]$sb.AppendLine('<h2>Финансы и налоги</h2>')
        [void]$sb.AppendLine('<table><tr><th>Показатель</th><th style="width:18%">Значение</th></tr>')
        foreach ($f in $Verdict.fired) {
            if ($f.code -eq 'IB-07') { [void]$sb.AppendLine(('<tr><td>Налоговая нагрузка</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $f.fact))) }
            if ($f.code -eq 'IB-11') { [void]$sb.AppendLine(('<tr><td>Средняя зарплата</td><td>{0}</td></tr>' -f (Get-HtmlEncoded $f.fact))) }
        }
        [void]$sb.AppendLine('</table>')
    }

    # ---------- 8. Выписка ----------
    if ($null -ne $Verdict.statement -and $Verdict.statement.available) {
        $st = $Verdict.statement
        $cr = $st.cleanRevenue
        $hasNewClean = ($null -ne (Get-Prop $cr 'monthlyIn'))
        $cleanTileLabel = ('Очищенная выручка (исключено {0}% поступлений)' -f [math]::Round($cr.excludedShare*100,1))
        if ($hasNewClean) { $cleanTileLabel = 'Очищенная выручка' }
        [void]$sb.AppendLine('<h2>Анализ банковской выписки</h2>')
        [void]$sb.AppendLine('<div class="grid">')
        [void]$sb.AppendLine(('<div class="card"><div class="n">{0}</div><div class="l">Период: {1} — {2}, операций {3}</div></div>' -f (Format-MoneyShort $st.metrics.sumIn), (Format-DateRu $st.dateFrom), (Format-DateRu $st.dateTo), $st.operations))
        [void]$sb.AppendLine(('<div class="card"><div class="n">{0}</div><div class="l">{1}</div></div>' -f (Format-MoneyShort $cr.cleanRevenue), (Get-HtmlEncoded $cleanTileLabel)))
        [void]$sb.AppendLine('</div>')
        if ($hasNewClean) {
            $bits = 'В выручке (с НДС): ' + (Format-Money $cr.gross)
            if ([double]$cr.vat -gt 0) { $bits += ' · НДС: −' + (Format-Money $cr.vat) }
            if ([double]$cr.deductionsSum -gt 0) { $bits += ' · возвраты/бонусы покупателям: −' + (Format-Money $cr.deductionsSum) }
            $bits += ' · очищенная выручка: ' + (Format-Money $cr.cleanRevenue)
            [void]$sb.AppendLine(('<div class="note">{0}</div>' -f (Get-HtmlEncoded $bits)))
        }
        [void]$sb.AppendLine('<table><tr><th>Показатель</th><th style="width:24%">Значение</th></tr>')
        [void]$sb.AppendLine(('<tr><td>Кредитовый оборот</td><td>{0}</td></tr>' -f (Format-Money $st.metrics.sumIn)))
        [void]$sb.AppendLine(('<tr><td>Дебетовый оборот</td><td>{0}</td></tr>' -f (Format-Money $st.metrics.sumOut)))
        if ($hasNewClean) {
            [void]$sb.AppendLine(('<tr><td>В выручке (с НДС)</td><td>{0}</td></tr>' -f (Format-Money $cr.gross)))
            [void]$sb.AppendLine(('<tr><td>НДС в выручке</td><td>{0}</td></tr>' -f (Format-Money $cr.vat)))
            [void]$sb.AppendLine(('<tr><td>Возвраты и бонусы покупателям</td><td>{0}</td></tr>' -f (Format-Money $cr.deductionsSum)))
            [void]$sb.AppendLine(('<tr><td>Очищенная выручка</td><td><b>{0}</b></td></tr>' -f (Format-Money $cr.cleanRevenue)))
        } else {
            [void]$sb.AppendLine(('<tr><td>Очищенная выручка</td><td><b>{0}</b></td></tr>' -f (Format-Money $cr.cleanRevenue)))
        }
        if ($cr.declaredRevenue -gt 0) {
            [void]$sb.AppendLine(('<tr><td>Отчётность по ГИР БО</td><td>{0}</td></tr>' -f (Format-Money $cr.declaredRevenue)))
            [void]$sb.AppendLine(('<tr><td>Отношение выручки к отчётности</td><td>{0}</td></tr>' -f $cr.ratio))
        }
        [void]$sb.AppendLine(('<tr><td>Уникальных плательщиков</td><td>{0}</td></tr>' -f $st.metrics.payers))
        [void]$sb.AppendLine(('<tr><td>Доля быстрых списаний (2 дня)</td><td>{0}%</td></tr>' -f [math]::Round($st.metrics.fastShare*100,1)))
        [void]$sb.AppendLine(('<tr><td>Доля налогов в обороте</td><td>{0}%</td></tr>' -f [math]::Round($st.metrics.taxShare*100,2)))
        [void]$sb.AppendLine(('<tr><td>Доля наличных снятий</td><td>{0}%</td></tr>' -f [math]::Round($st.metrics.cashShare*100,1)))
        [void]$sb.AppendLine(('<tr><td>Концентрация на крупнейшем контрагенте</td><td>{0}%</td></tr>' -f [math]::Round($st.metrics.concentration*100,1)))
        [void]$sb.AppendLine('</table>')

        # помесячная выручка: новый формат (методика анализатора) или старый (записи журнала до 2.3.0)
        if ($hasNewClean) {
            $inList = ConvertTo-List (Get-Prop $cr 'monthlyIn')
            if ($inList.Count -gt 0) {
                [void]$sb.AppendLine('<h3>Очищенная выручка по месяцам</h3><table><tr><th>Месяц</th><th style="width:22%">Сумма</th><th style="width:16%">Операций</th></tr>')
                foreach ($m in $inList) {
                    if ($null -eq $m) { continue }
                    [void]$sb.AppendLine(('<tr><td>{0}</td><td><b>{1}</b></td><td>{2}</td></tr>' -f (Get-HtmlEncoded (Format-MonthDot ([string]$m.month))), (Format-Money $m.sum), ([int]$m.ops)))
                }
                $totalNet = [double]$cr.gross - [double]$cr.vat
                [void]$sb.AppendLine(('<tr><td><b>Всего</b></td><td><b>{0}</b></td><td><b>{1}</b></td></tr>' -f (Format-Money $totalNet), $cr.inOpsCount))
                [void]$sb.AppendLine('</table>')
            }
            $exList = ConvertTo-List (Get-Prop $cr 'monthlyExcluded')
            if ($exList.Count -gt 0) {
                [void]$sb.AppendLine('<h3>Исключено из очищенной выручки</h3><table><tr><th>Месяц</th><th style="width:22%">Сумма</th><th style="width:16%">Операций</th></tr>')
                $exOpsTotal = 0
                foreach ($m in $exList) {
                    if ($null -eq $m) { continue }
                    $exOpsTotal += [int]$m.ops
                    [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td></tr>' -f (Get-HtmlEncoded (Format-MonthDot ([string]$m.month))), (Format-Money $m.sum), ([int]$m.ops)))
                }
                [void]$sb.AppendLine(('<tr><td><b>Всего</b></td><td><b>{0}</b></td><td><b>{1}</b></td></tr>' -f (Format-Money $cr.excluded), $exOpsTotal))
                [void]$sb.AppendLine('</table>')
            }
        } else {
            $monthlyList = ConvertTo-List (Get-Prop $cr 'monthly')
            if ($monthlyList.Count -gt 0) {
                [void]$sb.AppendLine('<h3>Очищенная выручка поступлений по месяцам</h3><table><tr><th>Месяц</th><th style="width:22%">Поступления</th><th style="width:18%">Исключено</th><th style="width:22%">Очищенная выручка</th></tr>')
                foreach ($m in $monthlyList) {
                    if ($null -eq $m) { continue }
                    [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td><b>{3}</b></td></tr>' -f (Get-HtmlEncoded (Format-MonthRu ([string]$m.month))), (Format-Money $m.sumIn), (Format-Money $m.excluded), (Format-Money $m.cleanRevenue)))
                }
                [void]$sb.AppendLine('</table>')
            }
        }

        # кросс-проверка: новый формат @{incoming; outgoing}; старые записи журнала — массив
        $cc = $st.crossCheck
        $ccIn = Get-Prop $cc 'incoming'
        $ccOut = Get-Prop $cc 'outgoing'
        $ccLegacy = ($null -eq $ccIn -and $null -eq $ccOut)
        if ($ccLegacy) { $ccOut = $cc }
        # ConvertTo-List возвращает массив одним объектом (,@()), поэтому не через
        # конвейер с Where-Object (иначе $ccInList станет вложенным массивом).
        $ccInList = @()
        foreach ($x in (ConvertTo-List $ccIn)) { if ($null -ne $x) { $ccInList += $x } }
        $ccOutList = @()
        foreach ($x in (ConvertTo-List $ccOut)) { if ($null -ne $x) { $ccOutList += $x } }
        if ($ccInList.Count -gt 0 -or $ccOutList.Count -gt 0) {
            [void]$sb.AppendLine('<h3>Кросс-проверка контрагентов по рискам</h3>')
            $ccSections = @()
            if ($ccLegacy) { $ccSections += @{ title = ''; list = $ccOutList } }
            else {
                $ccSections += @{ title = 'ТОП-5 поступлений'; list = $ccInList }
                $ccSections += @{ title = 'ТОП-5 списаний'; list = $ccOutList }
            }
            foreach ($sec in $ccSections) {
                if (@($sec.list).Count -eq 0) { continue }
                if ($sec.title) { [void]$sb.AppendLine(('<h4 style="margin:14px 0 6px;font-size:14px;color:#16304A">{0}</h4>' -f (Get-HtmlEncoded $sec.title))) }
                [void]$sb.AppendLine('<table><tr><th>Контрагент</th><th style="width:15%">ИНН</th><th style="width:18%">Сумма</th><th style="width:27%">Признаки</th></tr>')
                foreach ($c in $sec.list) {
                    $rt = [string]$c.riskText
                    if (-not $rt) { $rt = [string]($c.flags -join ', ') }
                    $cInn = [string]$c.inn
                    if (-not $cInn) { $cInn = '—' }
                    [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td></tr>' -f (Get-HtmlEncoded $c.name), (Get-HtmlEncoded $cInn), (Format-MoneyShort $c.amount), (Get-HtmlEncoded $rt)))
                }
                [void]$sb.AppendLine('</table>')
            }
        }
    } elseif ($null -ne $Verdict.statement -and -not $Verdict.statement.available) {
        [void]$sb.AppendLine('<h2>Анализ банковской выписки</h2>')
        [void]$sb.AppendLine('<div class="note">Выписка не предоставлена либо не найдена. Транзитный профиль не оценивался.</div>')
    }

    # ---------- 10. Рекомендации ----------
    $adviceShownR = $false
    foreach ($a in $Verdict.advice) {
        if ($null -eq $a) { continue }
        # Устаревшая рекомендация «Проверка неполная» в отчёт не выводится.
        if ([string]$a.title -eq 'Проверка неполная') { continue }
        if (-not $adviceShownR) {
            [void]$sb.AppendLine('<h2>Рекомендации</h2>')
            $adviceShownR = $true
        }
        [void]$sb.AppendLine(('<div class="advice"><div class="t">{0}</div><div>{1}</div></div>' -f (Get-HtmlEncoded $a.title), (Get-HtmlEncoded $a.text)))
    }

    # ---------- 11. Методика и дисклеймер ----------
    [void]$sb.AppendLine('<h2>Методика</h2>')
    [void]$sb.AppendLine(('<div class="small">Версия методики: {0}. Модель оценки: счёт значимых признаков (шаг 20, максимум 100). Зоны: низкая 0–14, средняя 15–54, высокая 55–100. Стоп-факторы проверяются до расчёта балла.</div>' -f (Get-HtmlEncoded $Verdict.methodVersion)))
    [void]$sb.AppendLine('<div class="note"><b>Дисклеймер.</b> Отчёт является информационным материалом для принятия решения и не является юридическим заключением, а также оценкой в смысле Федерального закона № 135-ФЗ. Решение о сделке принимает человек.</div>')

    # ---------- правовая информация и подвал ----------
    [void]$sb.AppendLine('<div class="legal-card"><div class="legal-txt">Программа &laquo;АНТИРИСК&raquo; &copy; Рождественский Владимир Анатольевич. Полная правовая информация — в запросной форме и в результатах проверки.</div></div>')
    [void]$sb.AppendLine('<div class="footer">Отчёт по открытым источникам. Не является юридическим заключением: для юридически значимых решений сверяйтесь по первоисточникам.</div>')
    [void]$sb.AppendLine('</body></html>')

    return $sb.ToString()
}

function Save-Report {
    param($Verdict, $Check = $null, [string]$OutDir = '')

    if (-not $OutDir) { $OutDir = Join-Path $script:AppRoot 'reports' }
    if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

    $name = 'verdict-' + $Verdict.verdictId + '-' + $Verdict.inn
    $htmlPath = Join-Path $OutDir ($name + '.html')
    $jsonPath = Join-Path $OutDir ($name + '.json')

    $html = Build-ReportHtml -Verdict $Verdict -Check $Check
    [System.IO.File]::WriteAllText($htmlPath, $html, (New-Object System.Text.UTF8Encoding($true)))

    Write-JsonFile $jsonPath $Verdict

    return @{ html = $htmlPath; json = $jsonPath; name = $name }
}
