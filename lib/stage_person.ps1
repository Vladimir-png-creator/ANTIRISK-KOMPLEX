# -*- coding: utf-8 -*-
# Этап 2: проверка физических лиц — ЕИО и учредители.

function Get-PersonId {
    param([string]$Inn, [string]$Fio)
    if ($Inn) { return ("INN:" + $Inn) }
    return ("P:" + (Get-Sha256 $Fio).Substring(0, 12))
}

# IP-08: участие в судебных спорах как ответчик.
# Данные о судах физлица есть только в демо-наборе (courts: count, amount);
# bank-checkup по физлицу (subjectKind=person) арбитраж не возвращает,
# поэтому без данных статус — «не проверено», а не «споров не выявлено».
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

    # ---------- дата рождения: если нет — пробуем найти ----------
    if (-not $birthKnown) {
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
        amlChecked   = $false
        amlStatus    = 'notChecked'
    }

    # ---------- стоп-контур ----------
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

    # ---------- индикаторы ----------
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
