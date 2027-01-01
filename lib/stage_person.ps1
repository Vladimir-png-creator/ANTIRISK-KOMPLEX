# -*- coding: utf-8 -*-
# Этап 2: проверка физических лиц — ЕИО и учредители.
# В демо-режиме используются демо-данные (для тестов и демонстрации).
# В live-режиме (Options.liveCrossCheck = $true) — реальные источники:
# Росфинмониторинг, иноагенты Минюста, РДЛ/РОМ ФНС, API-ASSIST (ФССП, ЕФРСБ,
# арбитраж), резерв ЧЕКО. Ручные блоки (суды общей юрисдикции, ЦБ РФ, розыск
# ФССП) не используются.

function Get-PersonId {
    param([string]$Inn, [string]$Fio)
    if ($Inn) { return ("INN:" + $Inn) }
    return ("P:" + (Get-Sha256 $Fio).Substring(0, 12))
}

# IP-08: участие в судебных спорах как ответчик (демо-источник для тестов).
# Данные о судах физлица есть только в демо-наборе (courts: count, amount);
# в live-режиме IP-08 считается по арбитражу API-ASSIST (см. Invoke-PersonLiveCheck).
function Get-PersonCourtIndicator {
    param($DemoPerson)

    $checked = $false
    $cnt = 0
    $amt = 0.0
    if ($null -ne $DemoPerson) {
        $crt = Get-Prop $DemoPerson 'courts'
        if ($null -ne $crt) {
            $checked = $true
            $cnt = [int](ConvertTo-NumberOrZero (Get-Prop $crt 'count'))
            $amt = ConvertTo-NumberOrZero (Get-Prop $crt 'amount')
        }
    }

    if ($checked) {
        $fired = ($cnt -gt 0)
        $fact = 'споров не выявлено'
        if ($fired) { $fact = 'в качестве ответчика: ' + $cnt + ' дел на сумму ' + (Format-Num $amt 0) + ' ₽' }
        return (New-IndicatorResult -Code 'IP-08' -Title 'Участие в судебных спорах как ответчик' -P 0.15 -Conf 0.4 `
                -Threshold 'сумма требований свыше 10% дохода' -Source 'Арбитраж / суды' `
                -FactText $fact -Status (Get-FireStatus $fired))
    }
    return (New-IndicatorResult -Code 'IP-08' -Title 'Участие в судебных спорах как ответчик' -P 0.15 -Conf 0.4 `
            -Threshold 'сумма требований свыше 10% дохода' -Source 'Арбитраж / суды' `
            -Status 'notChecked' -Note 'Нет данных об арбитраже по физлицу: источник не возвращает сведения')
}

# Признак live-режима проверки физлиц.
function Test-PersonLiveOptions {
    param([hashtable]$Options)
    if ($null -eq $Options) { return $false }
    if ($Options.ContainsKey('liveCrossCheck') -and [bool]$Options['liveCrossCheck']) { return $true }
    if ($Options.ContainsKey('live') -and [bool]$Options['live']) { return $true }
    return $false
}

# Live-проверка одного лица по реальным источникам.
function Invoke-PersonLiveCheck {
    param(
        $Check,
        [hashtable]$PersonInput,
        [hashtable]$Options,
        $Person,
        [string]$Fio,
        [string]$Inn,
        [string]$BirthDate,
        [bool]$BirthKnown
    )

    $sources = New-Object System.Collections.ArrayList
    $stops = @()
    $indicators = @()
    $digits12 = ''
    $tmpDigits = ([string]$Inn -replace '[^\d]', '')
    if ($tmpDigits.Length -eq 12) { $digits12 = $tmpDigits }

    # ---------- стоп-контур: открытые реестры ----------

    # IP-01 — перечень 115-ФЗ (Росфинмониторинг)
    $ros = Test-PersonRosfin -Fio $Fio
    [void]$sources.Add($ros)
    if ($ros.status -eq 'found') {
        $Person.amlChecked = $true
        $Person.amlStatus = 'match'
        $stops += @{ code = 'IP-01'; title = 'Совпадение по перечню лиц, причастных к терроризму и экстремизму'
                     fact = $ros.detail; source = 'Перечни 115-ФЗ' }
    } elseif ($ros.status -eq 'not_found') {
        $Person.amlChecked = $true
        $Person.amlStatus = 'clear'
    } else {
        $Person.amlChecked = $false
        $Person.amlStatus = 'notChecked'
    }

    # IP-13 — реестр иностранных агентов (Минюст)
    $fa = Test-PersonForeignAgent -Fio $Fio
    [void]$sources.Add($fa)
    if ($fa.status -eq 'found') {
        $stops += @{ code = 'IP-13'; title = 'Включение в реестр иностранных агентов'
                     fact = $fa.detail; source = 'Реестр иноагентов Минюста' }
    }

    # IP-03 — реестр дисквалифицированных лиц (ФНС), резерв ЧЕКО
    $rdl = Test-PersonRdl -Fio $Fio
    [void]$sources.Add($rdl)
    $rdlActive = $false
    if ($rdl.status -eq 'found' -and $rdl.extra.ContainsKey('active')) {
        $rdlActive = [bool]$rdl.extra['active']
    }
    if ($rdlActive) {
        $rdlFact = 'Дисквалификация: ' + $Fio
        if ($rdl.extra.ContainsKey('dateEnd') -and $rdl.extra['dateEnd']) {
            $rdlFact += ', действует до ' + [string]$rdl.extra['dateEnd']
        }
        $stops += @{ code = 'IP-03'; title = 'Действующая дисквалификация'
                     fact = $rdlFact; source = 'РДЛ ФНС' }
    } elseif (($rdl.status -eq 'error' -or $rdl.status -eq 'skipped') -and $digits12) {
        $chDisq = Get-PersonChekoRegistries -Inn $digits12
        if ($chDisq.ContainsKey('disqualified')) {
            $isDisq = [bool]$chDisq['disqualified']
            $stText = 'not_found'
            $stDetail = 'Не входит в реестр дисквалифицированных лиц (ЧЕКО)'
            if ($isDisq) {
                $stText = 'found'
                $stDetail = 'Входит в реестр дисквалифицированных лиц (ЧЕКО)'
            }
            [void]$sources.Add((New-PersonSourceOutcome -Key 'cheko_disqualified' -Title 'РДЛ ФНС (резерв ЧЕКО)' `
                -Status $stText -Detail $stDetail -Link ('https://checko.ru/person/' + $digits12) -Query $digits12))
            if ($isDisq) {
                $rdlActive = $true
                $stops += @{ code = 'IP-03'; title = 'Действующая дисквалификация'
                             fact = 'Входит в реестр дисквалифицированных лиц (по данным ЧЕКО)'
                             source = 'ЧЕКО (резерв)' }
            }
        }
    }

    # IP-02 — банкротство: ЕФРСБ (API-ASSIST), резерв ЧЕКО
    $bkr = Get-PersonFedresursApi -Inn $Inn -Fio $Fio
    [void]$sources.Add($bkr)
    $bkrFound = ($bkr.status -eq 'found')
    $bkrSource = 'ЕФРСБ'
    $bkrFact = ''
    if ($bkrFound) { $bkrFact = $bkr.detail }
    if (-not $bkrFound -and ($bkr.status -eq 'error' -or $bkr.status -eq 'skipped') -and $digits12) {
        $chBkr = Get-PersonChekoRegistries -Inn $digits12
        if ($chBkr.ContainsKey('bankruptcy')) {
            $isBkr = [bool]$chBkr['bankruptcy']
            $stText = 'not_found'
            $stDetail = 'В реестре банкротств записей не найдено (ЧЕКО)'
            if ($isBkr) {
                $stText = 'found'
                $stDetail = 'Сведения о банкротстве найдены (ЧЕКО)'
            }
            [void]$sources.Add((New-PersonSourceOutcome -Key 'cheko_bankruptcy' -Title 'ЕФРСБ (резерв ЧЕКО)' `
                -Status $stText -Detail $stDetail -Link ('https://checko.ru/person/' + $digits12) -Query $digits12))
            if ($isBkr) {
                $bkrFound = $true
                $bkrSource = 'ЧЕКО (резерв)'
                $bkrFact = $stDetail
            }
        }
    }
    if ($bkrFound) {
        $stops += @{ code = 'IP-02'; title = 'Банкротство физического лица'; fact = $bkrFact; source = $bkrSource }
    }

    # IP-14 — обеспечительные меры (РОМ ФНС)
    $rom = Test-PersonRom -Inn $Inn
    [void]$sources.Add($rom)
    if ($rom.status -eq 'found') {
        $stops += @{ code = 'IP-14'; title = 'Обеспечительные меры налогового органа'
                     fact = $rom.detail; source = 'РОМ ФНС' }
    }

    if ($stops.Count -gt 0) {
        $Person.stopFactors = $stops
        $Person.sources = @($sources.ToArray())
        Add-Log $Check 'person.stop' ($Fio + ': ' + (($stops | ForEach-Object { $_.code }) -join ',')) | Out-Null
        return $Person
    }

    # ---------- API-ASSIST: ФССП и арбитраж ----------
    $fssp = Get-PersonFsspApi -Fio $Fio -BirthDate $BirthDate
    [void]$sources.Add($fssp)
    $arb = Get-PersonArbitrationApi -Inn $Inn -Fio $Fio
    [void]$sources.Add($arb)

    # Признак банкротства по ст. 47 ФЗ-229 в производствах ФССП
    if ($fssp.status -eq 'found' -and $fssp.extra.ContainsKey('items')) {
        $has47 = $false
        foreach ($it in @($fssp.extra['items'])) {
            if ($null -eq $it) { continue }
            if ([string]$it.ending -match 'ст\.?\s*47') { $has47 = $true; break }
        }
        if ($has47) {
            $Person.stopFactors = @(@{ code = 'IP-02'; title = 'Банкротство физического лица'
                fact = 'По данным ФССП имеются исполнительные производства, оконченные по ст. 47 ФЗ-229 (признак банкротства)'
                source = 'ФССП' })
            $Person.sources = @($sources.ToArray())
            Add-Log $Check 'person.stop' ($Fio + ': IP-02 (ФССП, ст. 47)') | Out-Null
            return $Person
        }
    }

    # ---------- индикаторы ----------

    # IP-04 массовый руководитель/учредитель — нет автоматического источника
    $indicators += New-IndicatorResult -Code 'IP-04' -Title 'Массовый руководитель или учредитель' -P 0.20 -Conf 0.4 `
        -Threshold 'более 3 организаций' -Source 'ЕГРЮЛ, граф' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'

    # IP-06 исполнительные производства (ФССП, API-ASSIST)
    if ($fssp.status -eq 'found') {
        $fCount = 0; $fSum = 0.0
        if ($fssp.extra.ContainsKey('count')) { $fCount = [int]$fssp.extra['count'] }
        if ($fssp.extra.ContainsKey('sum')) { $fSum = [double]$fssp.extra['sum'] }
        $firedFssp = ($fCount -gt 0 -and $fSum -gt 1000000)
        $fFact = 'производств ' + $fCount + ' на сумму ' + (Format-Num $fSum 0) + ' ₽'
        $fNote = ''
        if ($fCount -gt 0 -and -not $firedFssp) { $fNote = 'порог по сумме не превышен' }
        $indicators += New-IndicatorResult -Code 'IP-06' -Title 'Исполнительные производства' -P 0.20 -Conf 0.4 `
            -Threshold 'сумма свыше 1 млн ₽ либо свыше 50% годового дохода' -Source 'ФССП' `
            -FactText $fFact -Status (Get-FireStatus $firedFssp) -Note $fNote
    } elseif ($fssp.status -eq 'not_found') {
        $indicators += New-IndicatorResult -Code 'IP-06' -Title 'Исполнительные производства' -P 0.20 -Conf 0.4 `
            -Threshold 'сумма свыше 1 млн ₽ либо свыше 50% годового дохода' -Source 'ФССП' `
            -FactText 'исполнительных производств не найдено' -Status 'clean'
    } else {
        $indicators += New-IndicatorResult -Code 'IP-06' -Title 'Исполнительные производства' -P 0.20 -Conf 0.4 `
            -Threshold 'сумма свыше 1 млн ₽ либо свыше 50% годового дохода' -Source 'ФССП' `
            -Status 'notChecked' -Note $fssp.detail
    }

    # IP-05 массовый адрес регистрации физлица — нет автоматического источника
    $indicators += New-IndicatorResult -Code 'IP-05' -Title 'Массовый адрес регистрации физлица' -P 0.10 -Conf 0.4 `
        -Threshold 'более 5 лиц по адресу' -Source 'Открытые данные' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'

    # IP-07 недействительный паспорт — нет автоматического источника
    $indicators += New-IndicatorResult -Code 'IP-07' -Title 'Недействительный паспорт' -P 0.20 -Conf 0.4 `
        -Threshold 'признак недействительности документа' -Source 'Открытые сервисы' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'

    # IP-08 участие в судебных спорах как ответчик (арбитраж, API-ASSIST)
    if ($arb.status -eq 'found') {
        $aResp = 0; $aSum = 0.0; $aAct = 0; $aPl = 0; $aOther = 0
        if ($arb.extra.ContainsKey('respondentCount')) { $aResp = [int]$arb.extra['respondentCount'] }
        if ($arb.extra.ContainsKey('respondentSum')) { $aSum = [double]$arb.extra['respondentSum'] }
        if ($arb.extra.ContainsKey('respondentActive')) { $aAct = [int]$arb.extra['respondentActive'] }
        if ($arb.extra.ContainsKey('plaintiffCount')) { $aPl = [int]$arb.extra['plaintiffCount'] }
        if ($arb.extra.ContainsKey('otherCount')) { $aOther = [int]$arb.extra['otherCount'] }
        $firedArb = ($aResp -gt 0)
        $aFact = 'споров не выявлено'
        if ($firedArb) {
            $aFact = 'в качестве ответчика: ' + $aResp + ' дел на сумму ' + (Format-Num $aSum 0) + ' ₽ (в производстве: ' + $aAct + ')'
        } elseif ($aPl -gt 0 -or $aOther -gt 0) {
            $aFact = 'в качестве ответчика дел не выявлено (истец: ' + $aPl + ', прочие: ' + $aOther + ')'
        }
        $indicators += New-IndicatorResult -Code 'IP-08' -Title 'Участие в судебных спорах как ответчик' -P 0.15 -Conf 0.4 `
            -Threshold 'сумма требований свыше 10% дохода' -Source 'Арбитраж / суды' `
            -FactText $aFact -Status (Get-FireStatus $firedArb)
    } elseif ($arb.status -eq 'not_found') {
        $indicators += New-IndicatorResult -Code 'IP-08' -Title 'Участие в судебных спорах как ответчик' -P 0.15 -Conf 0.4 `
            -Threshold 'сумма требований свыше 10% дохода' -Source 'Арбитраж / суды' `
            -FactText 'споров не выявлено' -Status 'clean'
    } else {
        $indicators += New-IndicatorResult -Code 'IP-08' -Title 'Участие в судебных спорах как ответчик' -P 0.15 -Conf 0.4 `
            -Threshold 'сумма требований свыше 10% дохода' -Source 'Арбитраж / суды' `
            -Status 'notChecked' -Note $arb.detail
    }

    # IP-09 аффилированность, IP-10 родственные связи, IP-11 ранее исключённая компания
    $indicators += New-IndicatorResult -Code 'IP-09' -Title 'Аффилированность с проблемными компаниями' -P 0.25 -Conf 0.4 `
        -Threshold 'участие или руководство в компании с красной зоной или банкротстве' -Source 'Граф связей' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'
    $indicators += New-IndicatorResult -Code 'IP-10' -Title 'Родственные связи с руководителями группы' -P 0.10 -Conf 0.4 `
        -Threshold 'брак, родители, дети, братья, сёстры' -Source 'Граф связей' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'
    $indicators += New-IndicatorResult -Code 'IP-11' -Title 'Ранее исключена компания под управлением' -P 0.15 -Conf 0.4 `
        -Threshold 'ликвидация или исключение из ЕГРЮЛ по причине недостоверности' -Source 'ЕГРЮЛ' `
        -Status 'notChecked' -Note 'Нет автоматического источника в контуре физлица'

    # IP-12 отсутствие подтверждённого дохода — не оценивается
    $indicators += New-IndicatorResult -Code 'IP-12' -Title 'Отсутствие подтверждённого дохода' -P 0.10 -Conf 0.15 `
        -Threshold 'нет данных о доходах или занятости' -Source 'Открытые источники' `
        -FactText 'данные не оценивались' -Status 'notApplicable'

    $Person.indicators = $indicators
    $Person.sources = @($sources.ToArray())
    Add-Log $Check 'person.done' ($Fio + ': индикаторов ' + $indicators.Count + ', источников ' + $sources.Count) | Out-Null
    return $Person
}

# Проверка одного лица. $PersonInput: @{ fio; inn; birthDate; role; share; personId }
function Invoke-PersonCheck {
    param(
        $Check,
        [hashtable]$PersonInput,
        [hashtable]$Options = @{}
    )

    $fio = [string]$PersonInput.fio
    $inn = [string]$PersonInput.inn
    $birthDate = [string]$PersonInput.birthDate
    $personId = Get-PersonId -Inn $inn -Fio $fio
    if (-not $personId) { $personId = $PersonInput.personId }

    $isLive = Test-PersonLiveOptions -Options $Options

    $avail = Get-SourceAvailability
    if ($Options.ContainsKey('unavailableSources')) {
        foreach ($u in @($Options['unavailableSources'])) { $avail[$u] = 'unavailable' }
    }

    $stops = @()
    $indicators = @()
    $birthSource = 'ЕГРЮЛ'
    if ($PersonInput -is [System.Collections.IDictionary] -and $PersonInput.ContainsKey('birthSource') -and $PersonInput['birthSource']) {
        $birthSource = [string]$PersonInput['birthSource']
    }
    $birthKnown = -not [string]::IsNullOrWhiteSpace($birthDate)

    # ---------- дата рождения: если нет — пробуем найти (демо-режим) ----------
    if (-not $birthKnown -and -not $isLive) {
        $found = Find-BirthDateByFio $fio
        if ($found) {
            $birthDate = $found
            $birthKnown = $true
            $birthSource = 'Найдено по ФИО в открытых источниках'
            Add-Fact $Check (New-Fact -SubjectId $personId -Code 'P.BIRTHDATE' -Value $birthDate `
                    -Source 'Открытые источники' -Conf 0.4 -Note 'Найдено по ФИО; требует подтверждения') | Out-Null
        }
    }

    Add-Fact $Check (New-Fact -SubjectId $personId -Code 'P.FIO' -Value $fio -Source 'ЕГРЮЛ' -Conf 1.0) | Out-Null
    if ($birthKnown) {
        Add-Fact $Check (New-Fact -SubjectId $personId -Code 'P.BIRTHDATE' -Value $birthDate -Source $birthSource -Conf $(if ($birthSource -eq 'ЕГРЮЛ' -or $birthSource -eq 'Указано пользователем') { 1.0 } else { 0.4 })) | Out-Null
    }

    $person = @{
        personId     = $personId
        fio          = $fio
        inn          = $inn
        birthDate    = $birthDate
        birthKnown   = $birthKnown
        birthSource  = $birthSource
        role         = $PersonInput.role
        share        = $PersonInput.share
        stopFactors  = @()
        indicators   = @()
        sources      = @()
        amlChecked   = $false
        amlStatus    = 'notChecked'
    }

    if ($isLive) {
        return (Invoke-PersonLiveCheck -Check $Check -PersonInput $PersonInput -Options $Options -Person $person `
                -Fio $fio -Inn $inn -BirthDate $birthDate -BirthKnown $birthKnown)
    }

    # ---------- стоп-контур (демо-режим) ----------
    # IP-01 перечень 115-ФЗ — только при известной дате рождения
    if ($birthKnown) {
        $aml = Find-AmlMatch -Fio $fio -BirthDate $birthDate
        $person.amlChecked = $true
        if ($null -ne $aml) {
            $person.amlStatus = 'match'
            $stops += @{ code='IP-01'; title='Совпадение по перечню лиц, причастных к терроризму и экстремизму'
                         fact=("Совпадение ФИО и даты рождения: " + $fio + ", " + $birthDate); source='Перечни 115-ФЗ' }
        } else {
            $person.amlStatus = 'clear'
        }
    } else {
        $person.amlStatus = 'notChecked'
        Add-Log $Check 'person.noBirthDate' ("Нет даты рождения: " + $fio) | Out-Null
    }

    # IP-02 банкротство физлица
    $demoPerson = Get-DemoPerson -Inn $inn -Fio $fio
    if ($null -ne $demoPerson -and $demoPerson.bankruptcy) {
        $stops += @{ code='IP-02'; title='Банкротство физического лица'; fact='введена процедура'; source='ЕФРСБ' }
    }

    # IP-03 дисквалификация
    $rdl = Find-RdlMatch -Fio $fio -BirthDate $birthDate
    if ($null -ne $rdl) {
        $until = ConvertTo-DateOrNull $rdl.disqUntil
        if ($null -ne $until -and $until -ge (Get-Date).Date) {
            $stops += @{ code='IP-03'; title='Действующая дисквалификация'
                         fact=("до " + (Format-DateRu $rdl.disqUntil)); source='РДЛ ФНС' }
        }
    }

    if ($stops.Count -gt 0) {
        $person.stopFactors = $stops
        Add-Log $Check 'person.stop' ($fio + ': ' + (($stops | ForEach-Object { $_.code }) -join ',')) | Out-Null
        return $person
    }

    # ---------- индикаторы (демо-режим) ----------
    # IP-04 массовый руководитель/учредитель
    $orgs = 1; $asFounder = 1
    if ($null -ne $demoPerson) {
        $orgs = [int]$demoPerson.orgsCount
        $asFounder = [int]$demoPerson.asFounderCount
    }
    $indicators += New-IndicatorResult -Code 'IP-04' -Title 'Массовый руководитель или учредитель' -P 0.20 -Conf 0.4 `
        -Threshold 'более 3 организаций' -Source 'ЕГРЮЛ, граф' `
        -FactText ("руководитель/учредитель в " + $orgs + " организациях") `
        -Status (Get-FireStatus ($orgs -gt 3))

    # IP-06 исполнительные производства (ФССП, ручной ввод)
    $fsspAmount = 0; $fsspCount = 0
    if ($null -ne $demoPerson -and $null -ne (Get-Prop $demoPerson 'fssp')) {
        $fsspAmount = [double](Get-Prop (Get-Prop $demoPerson 'fssp') 'amount')
        $fsspCount = [int](Get-Prop (Get-Prop $demoPerson 'fssp') 'count')
    }
    if ($avail['ФССП'] -eq 'ok') {
        $firedFssp = ($fsspCount -gt 0 -and $fsspAmount -gt 1000000)
        $indicators += New-IndicatorResult -Code 'IP-06' -Title 'Исполнительные производства' -P 0.20 -Conf 0.4 `
            -Threshold 'сумма свыше 1 млн ₽ либо свыше 50% годового дохода' -Source 'ФССП' `
            -FactText ("производств " + $fsspCount + " на сумму " + (Format-Num $fsspAmount 0) + " ₽") `
            -Status (Get-FireStatus $firedFssp)
    } else {
        $indicators += New-IndicatorResult -Code 'IP-06' -Title 'Исполнительные производства' -P 0.20 -Conf 0.4 `
            -Status 'notChecked' -Note 'Источник ФССП недоступен (требует ручного ввода или API)'
    }

    # IP-09 аффилированность с проблемными компаниями
    $aff = $false
    if ($null -ne $demoPerson) {
        $rolesList = @()
        if ($null -ne $demoPerson.roles) { $rolesList = @($demoPerson.roles) }
        foreach ($r in $rolesList) {
            if ($r -match 'Рубин|Мост-Строй') { $aff = $true }
        }
    }
    $affText = 'связей с проблемными компаниями не выявлено'
    if ($aff) { $affText = 'выявлена связь с компанией в банкротстве или ликвидации' }
    $indicators += New-IndicatorResult -Code 'IP-09' -Title 'Аффилированность с проблемными компаниями' -P 0.25 -Conf 0.4 `
        -Threshold 'участие или руководство в компании с красной зоной или банкротстве' -Source 'Граф связей' `
        -FactText $affText `
        -Status (Get-FireStatus $aff)

    # прочие (демо: чисто)
    $indicators += New-IndicatorResult -Code 'IP-05' -Title 'Массовый адрес регистрации физлица' -P 0.10 -Conf 0.4 `
        -Threshold 'более 5 лиц по адресу' -Source 'Открытые данные' -FactText 'признак не выявлен' -Status 'clean'
    $indicators += New-IndicatorResult -Code 'IP-07' -Title 'Недействительный паспорт' -P 0.20 -Conf 0.4 `
        -Threshold 'признак недействительности документа' -Source 'Открытые сервисы' -FactText 'документ действителен' -Status 'clean'
    $indicators += Get-PersonCourtIndicator -DemoPerson $demoPerson
    $indicators += New-IndicatorResult -Code 'IP-10' -Title 'Родственные связи с руководителями группы' -P 0.10 -Conf 0.4 `
        -Threshold 'брак, родители, дети, братья, сёстры' -Source 'Граф связей' -FactText 'родственных связей не выявлено' -Status 'clean'
    $indicators += New-IndicatorResult -Code 'IP-11' -Title 'Ранее исключена компания под управлением' -P 0.15 -Conf 0.4 `
        -Threshold 'ликвидация или исключение из ЕГРЮЛ по причине недостоверности' -Source 'ЕГРЮЛ' -FactText 'фактов не выявлено' -Status 'clean'
    $indicators += New-IndicatorResult -Code 'IP-12' -Title 'Отсутствие подтверждённого дохода' -P 0.10 -Conf 0.15 `
        -Threshold 'нет данных о доходах или занятости' -Source 'Открытые источники' -FactText 'данные не оценивались' -Status 'notApplicable'

    $person.indicators = $indicators
    Add-Log $Check 'person.done' ($fio + ': индикаторов ' + $indicators.Count) | Out-Null
    return $person
}

# Проверка всех связанных лиц. Возвращает массив результатов.
function Invoke-StagePersons {
    param($Check, [hashtable]$Options = @{})

    $limit = 5
    if ($Options.ContainsKey('personsLimit')) { $limit = [int]$Options['personsLimit'] }

    $persons = @()
    if ($null -ne $Check.persons) { $persons = @($Check.persons) }

    $results = @()
    $count = 0
    foreach ($p in $persons) {
        if ($count -ge $limit) { break }
        $results += Invoke-PersonCheck -Check $Check -PersonInput $p -Options $Options
        $count++
    }
    return $results
}
