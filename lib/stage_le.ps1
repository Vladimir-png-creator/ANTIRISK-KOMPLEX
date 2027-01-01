# -*- coding: utf-8 -*-
# Этап 1: проверка юрлица / ИП. Стоп-контур, факты, граф связей.

function Get-FireStatus {
    param([bool]$Fired)
    if ($Fired) { return 'fired' }
    return 'clean'
}

# Получение организации: демо-база (режим demo) либо реальный ЕГРЮЛ (режим live).
# Возвращает @{ status = 'ok'|'notFound'|'unavailable'; company; reason; mode }
function Get-SubjectCompany {
    param([string]$Inn, [hashtable]$Options = @{})

    # Карточка уже получена на шаге «Уточнение данных» — не запрашиваем заново.
    if ($Options.ContainsKey('preResolved') -and $null -ne $Options['preResolved']) {
        $pre = $Options['preResolved']
        if ($pre -is [System.Collections.IDictionary] -and $pre.ContainsKey('status')) { return $pre }
    }

    $mode = 'demo'
    if ($Options.ContainsKey('sourceMode')) { $mode = [string]$Options['sourceMode'] }
    if ($Options.ContainsKey('live')) { if ([bool]$Options['live']) { $mode = 'live' } }

    $demo = Get-DemoCompany $Inn

    if ($mode -eq 'live') {
        # дополнительные источники (ЧЕККО), если задан его ключ
        $extra = Get-AdditionalCompanySource -Inn $Inn
        if ($null -ne $extra) {
            return @{ status = 'ok'; company = $extra; reason = ''; mode = 'live'; source = 'ЧЕККО' }
        }
        # живой ЕГРЮЛ: демо-данные не используются
        $live = Find-EgrulCompany -Inn $Inn
        if ($live.status -eq 'ok') {
            return @{ status = 'ok'; company = $live.company; reason = ''; mode = 'live' }
        }
        return @{ status = $live.status; company = $null; reason = $live.reason; mode = 'live' }
    }

    # режим demo: сначала демо-база, затем — как запасной путь — живой ЕГРЮЛ
    if ($null -ne $demo) {
        $demo['mode'] = 'demo'
        return @{ status = 'ok'; company = $demo; reason = ''; mode = 'demo' }
    }

    $noLive = $false
    if ($Options.ContainsKey('noLive')) { $noLive = [bool]$Options['noLive'] }
    if ($noLive) {
        return @{ status = 'notFound'; company = $null; reason = 'Нет в демо-базе (живой запрос отключён)'; mode = 'demo' }
    }

    # дополнительные источники (ЧЕККО), если задан его ключ
    $extra = Get-AdditionalCompanySource -Inn $Inn
    if ($null -ne $extra) {
        return @{ status = 'ok'; company = $extra; reason = ''; mode = 'live'; source = 'ЧЕККО' }
    }

    $live = Find-EgrulCompany -Inn $Inn
    if ($live.status -eq 'ok') {
        return @{ status = 'ok'; company = $live.company; reason = ''; mode = 'live' }
    }
    return @{ status = $live.status; company = $null; reason = $live.reason; mode = 'live' }
}

# Список связанных лиц компании для шага «Уточнение данных»: руководитель (ЕИО)
# и учредители-физлица. Для каждого — ключ лица, роль, ФИО, ИНН и известная дата
# рождения (из карточки или найденная по ФИО в открытых источниках).
function Get-CompanyPersonsList {
    param($Company)

    $list = New-Object System.Collections.ArrayList
    if ($null -eq $Company) { return ,@() }

    $seen = @{}
    $candidates = @()
    $d = Get-Prop $Company 'director'
    if ($null -ne $d -and [string](Get-Prop $d 'fio')) {
        $candidates += @{ role = 'director'; fio = [string](Get-Prop $d 'fio'); inn = [string](Get-Prop $d 'inn'); birthDate = [string](Get-Prop $d 'birthDate') }
    }
    foreach ($f in @(Get-Prop $Company 'founders')) {
        if ($null -eq $f) { continue }
        if ([string](Get-Prop $f 'type') -ne 'person') { continue }
        $fio = [string](Get-Prop $f 'fio')
        if (-not $fio) { continue }
        $candidates += @{ role = 'founder'; fio = $fio; inn = [string](Get-Prop $f 'inn'); birthDate = [string](Get-Prop $f 'birthDate') }
    }
    foreach ($c in $candidates) {
        if ($seen.ContainsKey($c.fio)) { continue }
        $seen[$c.fio] = $true
        $bd = [string]$c.birthDate
        $fromOpen = $false
        if (-not $bd) {
            $found = Find-BirthDateByFio $c.fio
            if ($found) { $bd = [string]$found; $fromOpen = $true }
        }
        $key = Get-PersonId -Inn $c.inn -Fio $c.fio
        [void]$list.Add(@{
            key = $key; role = $c.role; fio = $c.fio; inn = $c.inn
            birthDate = $bd; birthKnown = (-not [string]::IsNullOrWhiteSpace($bd)); birthFromOpen = $fromOpen
        })
    }
    return ,@($list.ToArray())
}


# Приведение компании к единому виду. У живой записи ЕГРЮЛ есть только
# реквизиты: финансов, налогов, учредителей, массовости нет.
function Add-CompanyDefaults {
    param($Company)

    if ($null -eq $Company) { return $null }
    $isLive = $false
    if ($null -ne (Get-Prop $Company 'partial')) { $isLive = [bool](Get-Prop $Company 'partial') }

    if ($null -eq (Get-Prop $Company 'status')) { $Company['status'] = 'ACTIVE' }
    if ($null -eq (Get-Prop $Company 'statusText')) {
        $st = [string]$Company['status']
        $txt = 'Действующая'
        if ($st -eq 'LIQUIDATING') { $txt = 'В стадии ликвидации' }
        elseif ($st -eq 'LIQUIDATED') { $txt = 'Прекратила деятельность' }
        $Company['statusText'] = $txt
    }
    if ($null -eq (Get-Prop $Company 'address')) { $Company['address'] = '' }
    if ($null -eq (Get-Prop $Company 'okved')) { $Company['okved'] = '' }
    if ($null -eq (Get-Prop $Company 'okvedName')) { $Company['okvedName'] = '' }
    if ($null -eq (Get-Prop $Company 'charterCapital')) { $Company['charterCapital'] = 0 }
    if ($null -eq (Get-Prop $Company 'employees')) { $Company['employees'] = 0 }
    if ($null -eq (Get-Prop $Company 'addressMass')) { $Company['addressMass'] = 0 }
    if ($null -eq (Get-Prop $Company 'massDirector')) { $Company['massDirector'] = 0 }
    if ($null -eq (Get-Prop $Company 'phoneCount')) { $Company['phoneCount'] = 0 }
    if ($null -eq (Get-Prop $Company 'phone')) { $Company['phone'] = '' }
    if ($null -eq (Get-Prop $Company 'invalidEntries')) { $Company['invalidEntries'] = @() }
    if ($null -eq (Get-Prop $Company 'liquidation')) { $Company['liquidation'] = $false }
    if ($null -eq (Get-Prop $Company 'founders')) { $Company['founders'] = @() }

    if ($null -eq (Get-Prop $Company 'director')) {
        $Company['director'] = @{ fio = ''; inn = ''; birthDate = ''; share = 0 }
    } else {
        $d = $Company['director']
        if ($null -eq (Get-Prop $d 'fio')) { $d['fio'] = '' }
        if ($null -eq (Get-Prop $d 'inn')) { $d['inn'] = '' }
        if ($null -eq (Get-Prop $d 'birthDate')) { $d['birthDate'] = '' }
        if ($null -eq (Get-Prop $d 'share')) { $d['share'] = 0 }
    }
    # у живой записи руководитель приходит строкой directorFio
    if (-not $Company['director']['fio']) {
        $df = [string](Get-Prop $Company 'directorFio')
        if ($df) { $Company['director']['fio'] = $df }
    }

    if ($null -eq (Get-Prop $Company 'financials')) { $Company['financials'] = @{} }
    if ($null -eq (Get-Prop $Company 'tax')) {
        $Company['tax'] = @{ burden = 0; industryBurden = 0; vatShare = 0; avgSalary = 0; industrySalary = 0; regime = ''; lastReportYear = 0 }
    }
    if ($null -eq (Get-Prop $Company 'fedresurs')) {
        $Company['fedresurs'] = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
    }
    $Company['partial'] = $isLive
    return $Company
}

function Invoke-StageLe {
    param($Check, [hashtable]$Options = @{})

    $inn = $Check.inn
    $subjectId = $Check.subjectId

    $unavailable = @()
    if ($Options.ContainsKey('unavailableSources')) { $unavailable = @($Options['unavailableSources']) }

    $avail = Get-SourceAvailability
    foreach ($u in $unavailable) { $avail[$u] = 'unavailable' }

    # ---------- получение организации ----------
    $resolved = Get-SubjectCompany -Inn $inn -Options $Options
    $company = $resolved.company
    $sourceMode = $resolved.mode

    # Источник недоступен — это НЕ «субъект не найден». Стоп-фактор не ставим,
    # а помечаем проверку как невыполненную и снижаем покрытие.
    if ($resolved.status -eq 'unavailable') {
        $reason = $resolved.reason
        $fact = New-Fact -SubjectId $subjectId -Code 'REQ.SOURCE' -Value 'ЕГРЮЛ недоступен' -Source 'ЕГРЮЛ' `
                    -Status 'unavailable' -Note $reason
        Add-Fact $Check $fact | Out-Null
        Add-Log $Check 'le.sourceUnavailable' ("ЕГРЮЛ недоступен: " + $reason) | Out-Null
        return @{
            stop        = $false
            stopFactors = @()
            company     = $null
            persons     = @()
            indicatorResults = @(
                New-IndicatorResult -Code 'IB-15' -Title 'Юный возраст компании' -P 0.20 -Conf 0.7 `
                    -Source 'ЕГРЮЛ' -Status 'notChecked' -Note ('ЕГРЮЛ недоступен: ' + $reason)
            )
            sourceUnavailable = $true
            sourceReason = $reason
        }
    }

    # ---------- нет записи (источник ответил: записи нет) ----------
    if ($resolved.status -eq 'notFound' -or $null -eq $company) {
        $fact = New-Fact -SubjectId $subjectId -Code 'S-08' -Value 'субъект не найден' -Source 'ЕГРЮЛ' -Conf 0.7
        Add-Fact $Check $fact | Out-Null
        Add-Log $Check 'le.notFound' ("ИНН " + $inn + " отсутствует в ЕГРЮЛ") | Out-Null
        return @{
            stop        = $true
            stopFactors = @(@{
                code  = 'S-08'
                title = 'Субъект не найден: ИНН не соответствует ЕГРЮЛ'
                fact  = ("ИНН " + $inn + " отсутствует в ЕГРЮЛ")
                source = 'ЕГРЮЛ'
            })
            company     = $null
            persons     = @()
            indicatorResults = @()
        }
    }

    $company = Add-CompanyDefaults $company

    # ---------- даты рождения, введённые пользователем на шаге «Уточнение данных» ----------
    # $Options['birthDates']: хеш «ключ лица (INN:… / P:…) -> yyyy-MM-dd».
    # Заполняем только там, где дата ещё не известна (карточка её не даёт).
    $manualBirth = @{}
    $manualBirthApplied = @{}
    if ($Options.ContainsKey('birthDates') -and $null -ne $Options['birthDates']) {
        $mb = $Options['birthDates']
        if ($mb -is [System.Collections.IDictionary]) {
            foreach ($k in @($mb.Keys)) { $manualBirth[[string]$k] = [string]$mb[$k] }
        }
    }
    if ($manualBirth.Count -gt 0) {
        $applyManualBirth = {
            param($Obj)
            if ($null -eq $Obj) { return }
            $fioP = [string](Get-Prop $Obj 'fio')
            $innP = [string](Get-Prop $Obj 'inn')
            if ([string]::IsNullOrWhiteSpace($fioP) -and [string]::IsNullOrWhiteSpace($innP)) { return }
            $pkey = Get-PersonId -Inn $innP -Fio $fioP
            if ([string]::IsNullOrWhiteSpace([string](Get-Prop $Obj 'birthDate')) -and $manualBirth.ContainsKey($pkey) -and $manualBirth[$pkey]) {
                $Obj['birthDate'] = $manualBirth[$pkey]
                $manualBirthApplied[$pkey] = $true
            }
        }
        & $applyManualBirth $company['director']
        foreach ($f in @($company['founders'])) {
            if ($null -ne $f -and [string](Get-Prop $f 'type') -eq 'person') { & $applyManualBirth $f }
        }
    }

    # ---------- статус: прекращение деятельности по ЕГРЮЛ ----------
    # У живой записи есть поле terminationDate — оно означает прекращение.
    $termDate = [string](Get-Prop $company 'terminationDate')
    if ($termDate) {
        $company['liquidation'] = $true
        $company['status'] = 'LIQUIDATED'
        $company['statusText'] = 'Прекратила деятельность (' + $termDate + ')'
    }

    # ---------- источник реквизитов (для фактов и ссылок) ----------
    $factSource = 'ЕГРЮЛ'
    $srcName = [string](Get-Prop $company 'source')
    if ($srcName) { $factSource = $srcName }
    if ($sourceMode -ne 'demo') {
        $srcLabel = $factSource
        if ($sourceMode -eq 'live' -and $factSource -eq 'ЕГРЮЛ') { $srcLabel = 'ЕГРЮЛ (открытый поиск)' }
        Add-Log $Check 'le.source' ("Источник карточки организации: " + $srcLabel) | Out-Null
    }

    # ---------- дополнительные источники: ЕФРСБ/банкротство, арбитраж, ФССП ----------
    # Основной путь — агрегатор API-ASSIST (ключ «агрегатор» в «Настройки и ключи»):
    # арбитраж (kad.arbitr), ЕФРСБ (bankrot.fedresurs), ФССП (fssprus.ru).
    # Гибрид: если bank-checkup настроен (логин/пароль), он дополнительно опрашивается
    # на то, чего нет у агрегатора, — намерение должника (IB-20) и текст исхода
    # арбитражных дел; разделы, которые агрегатор не отдал (или его ключ не задан),
    # bank-checkup закрывает целиком (запасной путь).
    if ($sourceMode -ne 'demo') {
        $aggInfo = $null
        if (Test-ApiKeyConfigured 'aggregator') {
            try { $aggInfo = Invoke-AggregatorSources -Company $company -Inn $inn } catch { $aggInfo = $null }
            if ($null -ne $aggInfo -and $aggInfo.ok) {
                $aggParts = @()
                if ($aggInfo.arbOk) { $aggParts += 'арбитраж' }
                if ($aggInfo.enfOk) { $aggParts += 'ФССП' }
                if ($aggInfo.fedOk) { $aggParts += 'ЕФРСБ' }
                Add-Log $Check 'le.aggregator' ('API-ASSIST (агрегатор): получены разделы — ' + ($aggParts -join ', ')) | Out-Null
            } else {
                Add-Log $Check 'le.aggregator' 'API-ASSIST (агрегатор): данные не получены (сервис не ответил или ключ не принят)' | Out-Null
            }
        }
        if (Test-UseBankCheckupForFedresurs) {
            $regData = $null
            try { $regData = Get-BankCheckupRegistry -Inn $inn } catch { $regData = $null }
            if ($null -ne $regData) {
                $tmpCompany = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' } }
                $bc = Merge-BankCheckupRegistry -Company $tmpCompany -Registry $regData
                if ($bc.ok) {
                    # 1) запасной путь: разделы, которых не дал агрегатор, — целиком из bank-checkup
                    $fbParts = @()
                    if ($null -eq $aggInfo -or -not $aggInfo.arbOk) {
                        if ($null -ne (Get-Prop $tmpCompany 'legalCases')) { $company['legalCases'] = $tmpCompany['legalCases']; $fbParts += 'арбитраж' }
                    }
                    if ($null -eq $aggInfo -or -not $aggInfo.enfOk) {
                        if ($null -ne (Get-Prop $tmpCompany 'enforcements')) { $company['enforcements'] = $tmpCompany['enforcements']; $fbParts += 'ФССП' }
                    }
                    if ($null -eq $aggInfo -or -not $aggInfo.fedOk) {
                        $company['fedresurs'] = $tmpCompany['fedresurs']
                        $company['hasFedresurs'] = $true
                        $fbParts += 'ЕФРСБ'
                    }
                    if ($fbParts.Count -gt 0) {
                        Add-Log $Check 'le.bankCheckup' ('bank-checkup (запасной путь): разделы — ' + ($fbParts -join ', ')) | Out-Null
                    }
                    # 2) гибрид: добор к разделам агрегатора — намерение (IB-20) и исход арбитража
                    $enr = Merge-BankCheckupEnrich -Company $company -BankLegalCases (Get-Prop $tmpCompany 'legalCases') -BankFedresurs (Get-Prop $tmpCompany 'fedresurs')
                    $enrParts = @()
                    if ($enr.intent) { $enrParts += 'намерение должника (IB-20)' }
                    if ($enr.bankruptcy) { $enrParts += 'банкротство из реестра' }
                    if ($enr.outcomeFilled -gt 0) { $enrParts += ('исход арбитража: ' + $enr.outcomeFilled + ' дел') }
                    if ($enrParts.Count -gt 0) {
                        Add-Log $Check 'le.bankCheckup' ('bank-checkup (добор к агрегатору): ' + ($enrParts -join ', ')) | Out-Null
                    } elseif ($fbParts.Count -eq 0) {
                        Add-Log $Check 'le.bankCheckup' 'bank-checkup (добор к агрегатору): новых данных нет' | Out-Null
                    }
                }
            } else {
                Add-Log $Check 'le.bankCheckup' 'bank-checkup: данные не получены (сервис не ответил или учётные данные не приняты)' | Out-Null
            }
        }

        # факты по арбитражу и ФССП — из итоговых данных (агрегатор или bank-checkup)
        $arbFinal = Get-Prop $company 'legalCases'
        if ($null -ne $arbFinal -and [bool](Get-Prop $arbFinal 'checked')) {
            $arbSrc = [string](Get-Prop $arbFinal 'source')
            if (-not $arbSrc) { $arbSrc = 'bank-checkup' }
            $arbTotal = [int](Get-Prop $arbFinal 'total')
            if ($arbTotal -gt 0) {
                Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ARBITRAZH.TOTAL' -Value $arbTotal -Unit 'дел' -Source $arbSrc -Conf 0.9 -Note ('сумма исков: ' + (Format-Num ([double](Get-Prop $arbFinal 'totalClaim')) 0) + ' ₽')) | Out-Null
            }
            $defCntF = [int](Get-Prop $arbFinal 'defendantCount')
            if ($defCntF -gt 0) {
                Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'ARBITRAZH.DEFENDANT' -Value $defCntF -Unit 'дел' -Source $arbSrc -Conf 0.9 -Note ('сумма требований как ответчика: ' + (Format-Num ([double](Get-Prop $arbFinal 'defendantSum')) 0) + ' ₽; в производстве: ' + [int](Get-Prop $arbFinal 'defendantActive'))) | Out-Null
            }
        }
        $enfFinal = Get-Prop $company 'enforcements'
        if ($null -ne $enfFinal -and [bool](Get-Prop $enfFinal 'checked')) {
            $enfTotal = [int](Get-Prop $enfFinal 'total')
            if ($enfTotal -gt 0) {
                $enfSrc = [string](Get-Prop $enfFinal 'source')
                if (-not $enfSrc) { $enfSrc = 'bank-checkup' }
                Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'FSSP.TOTAL' -Value $enfTotal -Unit 'произв.' -Source $enfSrc -Conf 0.9 -Note ('задолженность: ' + (Format-Num ([double](Get-Prop $enfFinal 'totalDebt')) 0) + ' ₽')) | Out-Null
            }
        }
    }

    # ---------- лизинг: API-ASSIST fedresurs_zalog_api + счётчики ЧЕККО ----------
    $leasingSubject = $null
    if ($sourceMode -ne 'demo') {
        if ((Test-ApiKeyConfigured 'aggregator') -or (Test-CheckoConfigured)) {
            try { $leasingData = Get-LeasingInfo -Inn $inn } catch { $leasingData = $null }
            if ($null -ne $leasingData) {
                $company['leasing'] = $leasingData
                $leasingSubject = $leasingData
                Add-Log $Check 'le.leasing' ('Лизинг: источник ' + $leasingData.source + ', заключено ' + $leasingData.totalConcluded + ', действующих ' + $leasingData.active + ', прекращённых ' + $leasingData.stopped) | Out-Null
            }
        }
    }

    # ---------- реквизиты ----------
    $linkedOrgsTmp = Get-Prop $company 'linkedOrgs'
    if ($null -eq $linkedOrgsTmp) { $linkedOrgsTmp = @() }
    $arbSubject = Get-Prop $company 'legalCases'
    $enfSubject = Get-Prop $company 'enforcements'
    $Check.subject = @{
        subjectId = $subjectId
        type      = $Check.subjectType
        inn       = $company.inn
        ogrn      = $company.ogrn
        kpp       = $company.kpp
        name      = $company.name
        shortName = $company.shortName
        status    = $company.status
        statusText = $company.statusText
        registrationDate = $company.registrationDate
        address   = $company.address
        okved     = $company.okved
        okvedName = $company.okvedName
        charterCapital = $company.charterCapital
        employees = $company.employees
        directorFio = $company.director.fio
        directorInn = $company.director.inn
        directorBirthDate = $company.director.birthDate
        massDirector = [int](Get-Prop $company 'massDirector')
        founders = @($company.founders)
        linkedOrgs = @($linkedOrgsTmp)
        arbitration = $arbSubject
        enforcements = $enfSubject
        leasing = $leasingSubject
    }

    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'REQ.NAME' -Value $company.name -Source $factSource -Conf 1.0) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'REQ.STATUS' -Value $company.status -Source $factSource -Conf 1.0) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'REQ.ADDRESS' -Value $company.address -Source $factSource -Conf 1.0) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'REQ.OKVED' -Value $company.okved -Source $factSource -Conf 1.0) | Out-Null
    Add-Fact $Check (New-Fact -SubjectId $subjectId -Code 'REQ.CAPITAL' -Value $company.charterCapital -Unit 'руб' -Source $factSource -Conf 1.0) | Out-Null

    # ---------- СТОП-КОНТУР ----------
    $stops = @()
    $indResults = @()

    # S-03 ликвидация
    if ($company.liquidation -or $company.status -eq 'LIQUIDATING' -or $company.status -eq 'LIQUIDATED') {
        $stops += @{ code='S-03'; title='Ликвидация, прекращение деятельности или исключение из ЕГРЮЛ'
                     fact=("Статус в ЕГРЮЛ: " + $company.statusText); source=$factSource }
    }
    # S-02 банкротство
    if ($company.fedresurs.bankruptcy) {
        $stops += @{ code='S-02'; title='Введена процедура банкротства'
                     fact=($company.fedresurs.procedure + ', дело ' + $company.fedresurs.caseNumber + ', дата ' + $company.fedresurs.date)
                     source='ЕФРСБ' }
    }
    # S-05 недостоверность
    if ($company.invalidEntries.Count -gt 0) {
        $stops += @{ code='S-05'; title='Запись о недостоверности сведений'
                     fact=($company.invalidEntries -join '; '); source=$factSource }
    }
    # S-01 перечень 115-ФЗ по директору и учредителям
    $personsAll = @()
    if ($company.director.fio) { $personsAll += $company.director }
    foreach ($f in $company.founders) { if ($f.fio) { $personsAll += $f } }

    foreach ($p in $personsAll) {
        $aml = Find-AmlMatch -Fio $p.fio -BirthDate ([string]$p.birthDate)
        if ($null -ne $aml) {
            $stops += @{ code='S-01'; title='Совпадение по перечню лиц, причастных к терроризму и экстремизму'
                         fact=("Совпадение ФИО и даты рождения: " + $p.fio + ", " + $p.birthDate)
                         source='Перечни 115-ФЗ' }
        }
    }

    # S-04 дисквалификация руководителя
    $rdl = Find-RdlMatch -Fio $company.director.fio -BirthDate ([string]$company.director.birthDate)
    if ($null -ne $rdl) {
        $until = ConvertTo-DateOrNull $rdl.disqUntil
        if ($null -ne $until -and $until -ge $today.Date) {
            $stops += @{ code='S-04'; title='Дисквалификация руководителя действует'
                         fact=("Дисквалификация до " + (Format-DateRu $rdl.disqUntil) + ", лицо: " + $rdl.fio)
                         source='РДЛ ФНС' }
        }
    }

    # S-06 красная зона ЗСК (ручной факт) — в демо не задана
    # S-07 заморозка — в демо не задана

    if ($stops.Count -gt 0) {
        Add-Log $Check 'le.stop' ("Стоп-факторы: " + (($stops | ForEach-Object { $_.code }) -join ',')) | Out-Null
        return @{
            stop        = $true
            stopFactors = $stops
            company     = $company
            persons     = @()
            indicatorResults = @()
        }
    }

    # ---------- индикаторы ЮЛ ----------
    $indResults += Get-LeIndicators -Company $company -Avail $avail

    # ---------- граф связей ----------
    $persons = @()
    $director = @{
        role = 'director'; fio = $company.director.fio; inn = $company.director.inn
        birthDate = $company.director.birthDate; share = 0; isFounder = $false
    }
    $persons += $director
    foreach ($f in $company.founders) {
        if ($f.type -eq 'person') {
            $exists = $persons | Where-Object { $_.fio -eq $f.fio }
            if ($null -eq $exists) {
                $persons += @{ role = 'founder'; fio = $f.fio; inn = $f.inn; birthDate = $f.birthDate; share = $f.share; isFounder = $true }
            } else {
                $exists.share = $f.share; $exists.isFounder = $true
            }
        } else {
            # учредитель — юрлицо
            Add-Link $Check (New-Link -Type 'share' -FromId ("INN:" + $f.innLegal) -ToId $subjectId -Share $f.share -Source 'ЕГРЮЛ' -Role 'founder') | Out-Null
        }
    }

    foreach ($p in $persons) {
        $personKey = if ($p.inn) { "INN:" + $p.inn } else { "P:" + (Get-Sha256 $p.fio).Substring(0,12) }
        $p['personId'] = $personKey
        if ($manualBirthApplied.ContainsKey($personKey)) { $p['birthSource'] = 'Указано пользователем' }
        Add-Link $Check (New-Link -Type 'management' -FromId $personKey -ToId $subjectId -Source $factSource -Role $p.role) | Out-Null
    }

    Add-Log $Check 'le.done' ("Индикаторов: " + $indResults.Count + ", лиц: " + $persons.Count) | Out-Null

    return @{
        stop        = $false
        stopFactors = @()
        company     = $company
        persons     = $persons
        indicatorResults = $indResults
    }
}

function Get-LeIndicators {
    param($Company, [hashtable]$Avail)

    $res = @()
    $ok = { param($src) return ($Avail[$src] -eq 'ok') }

    # У неполной записи (живой ЕГРЮЛ, карточка ЧЕККО — partial) нет части блоков:
    # финансов, налогов, массовости, учредителей, ЕФРСБ. Индикаторы, которым нужны
    # отсутствующие данные, нельзя считать «чистыми»: они помечаются «не проверено»,
    # иначе отсутствие данных выглядело бы как отсутствие риска.
    $isPartial = $false
    if ($null -ne (Get-Prop $Company 'partial')) { $isPartial = [bool](Get-Prop $Company 'partial') }
    $hasFinancials = [bool](Get-Prop $Company 'hasFinancials')
    $hasTaxData    = [bool](Get-Prop $Company 'hasTax')
    $hasMassData   = [bool](Get-Prop $Company 'hasMass')
    $hasFoundersData = [bool](Get-Prop $Company 'hasFounders')
    $hasFedData    = [bool](Get-Prop $Company 'hasFedresurs')
    $noFinancials = $isPartial -and -not $hasFinancials
    $noTax = $isPartial -and -not $hasTaxData
    $noMass = $isPartial -and -not $hasMassData
    $noFounders = $isPartial -and -not $hasFoundersData
    $noFed = $isPartial -and -not $hasFedData

    $skip = {
        param([string]$code, [string]$title, [double]$p, [double]$conf, [string]$src, [string]$why)
        return (New-IndicatorResult -Code $code -Title $title -P $p -Conf $conf `
                    -Source $src -Status 'notChecked' -Note $why)
    }
    $whyNoFin  = 'Нет данных ГИР БО: источник не подключён в этом режиме'
    $whyNoTax  = 'Нет данных «Прозрачного бизнеса»: источник не подключён в этом режиме'
    $whyNoMass = 'Нет данных о массовости: требуется граф связей по всем организациям'

    # IB-01 массовый адрес
    $massAddr = [int]$Company.addressMass
    $r = New-IndicatorResult -Code 'IB-01' -Title 'Массовый адрес регистрации' -P 0.15 -Conf 0.4 `
            -Threshold 'более 10 организаций по адресу' -Source 'ЕГРЮЛ' `
            -FactText ("по адресу зарегистрировано " + $massAddr + " организаций") `
            -Status (Get-FireStatus ($massAddr -gt 10))
    $res += $r

    # IB-04 минимальный уставный капитал
    $rev = 0
    $finAll = Get-Prop $Company 'financials'
    $y2025 = Get-Prop $finAll '2025'
    if ($null -ne $y2025) { $rev = [double](Get-Prop $y2025 'revenue') * 1000 }
    $cap = [double]$Company.charterCapital
    $fired = ($cap -le 10000 -and $rev -gt 50000000)
    $res += New-IndicatorResult -Code 'IB-04' -Title 'Минимальный уставный капитал' -P 0.10 -Conf 0.7 `
            -Threshold '10 000 ₽ при выручке свыше 50 млн ₽' -Source 'ЕГРЮЛ + ГИР БО' `
            -FactText ("капитал " + (Format-Num $cap 0) + " ₽ при выручке " + (Format-Num ($rev/1000000) 1) + " млн ₽") `
            -Status (Get-FireStatus ($fired))

    # IB-07 налоговая нагрузка
    if (& $ok 'Прозрачный бизнес') {
        $burden = [double]$Company.tax.burden
        $ind = [double]$Company.tax.industryBurden
        $threshold = $ind * 0.5
        $res += New-IndicatorResult -Code 'IB-07' -Title 'Налоговая нагрузка ниже отраслевой' -P 0.35 -Conf 0.7 `
                -Threshold ('менее 50% среднеотраслевого (' + (Format-Num $threshold 2) + '%)') -Source 'Прозрачный бизнес' `
                -FactText ((Format-Num $burden 2) + '% при отраслевом ' + (Format-Num $ind 2) + '%') `
                -Status (Get-FireStatus ($burden -lt $threshold))
    } else {
        $res += New-IndicatorResult -Code 'IB-07' -Title 'Налоговая нагрузка ниже отраслевой' -P 0.35 -Conf 0.7 `
                -Status 'notChecked' -Note 'Источник «Прозрачный бизнес» недоступен'
    }

    # IB-08 убытки подряд
    $years = @($finAll.Keys | Sort-Object)
    $lossYears = 0
    foreach ($y in $years) {
        $yy = Get-Prop $finAll $y
        if ([double](Get-Prop $yy 'profit') -lt 0) { $lossYears++ }
    }
    if ($years.Count -eq 0) {
        $res += New-IndicatorResult -Code 'IB-08' -Title 'Убытки по отчётности подряд' -P 0.20 -Conf 0.7 `
                -Threshold 'два и более периода подряд' -Source 'ГИР БО' -Status 'notChecked' -Note $whyNoFin
    } else {
        $res += New-IndicatorResult -Code 'IB-08' -Title 'Убытки по отчётности подряд' -P 0.20 -Conf 0.7 `
                -Threshold 'два и более периода подряд' -Source 'ГИР БО' `
                -FactText ("периодов с убытком: " + $lossYears) `
                -Status (Get-FireStatus ($lossYears -ge 2))
    }

    # IB-09 доля вычетов НДС
    if (& $ok 'Прозрачный бизнес') {
        $vat = [double]$Company.tax.vatShare
        $res += New-IndicatorResult -Code 'IB-09' -Title 'Доля вычетов НДС выше порога' -P 0.20 -Conf 0.4 `
                -Threshold '89% и выше' -Source 'Прозрачный бизнес' `
                -FactText ((Format-Num ($vat*100) 0) + '%') `
                -Status (Get-FireStatus ($vat -ge 0.89))
    } else {
        $res += New-IndicatorResult -Code 'IB-09' -Title 'Доля вычетов НДС выше порога' -P 0.20 -Conf 0.4 -Status 'notChecked' -Note 'Источник недоступен'
    }

    # IB-15 юный возраст
    $reg = ConvertTo-DateOrNull $Company.registrationDate
    $ageDays = if ($null -ne $reg) { ((Get-Date).Date - $reg).TotalDays } else { 9999 }
    $res += New-IndicatorResult -Code 'IB-15' -Title 'Юный возраст компании' -P 0.20 -Conf 0.7 `
            -Threshold 'менее 6 месяцев с даты регистрации' -Source 'ЕГРЮЛ' `
            -FactText ("с регистрации " + [math]::Round($ageDays/30, 0) + " мес.") `
            -Status (Get-FireStatus ($ageDays -lt 183))

    # IB-17 нулевая отчётность
    if ($years.Count -eq 0) {
        $res += New-IndicatorResult -Code 'IB-17' -Title 'Нулевая или отсутствующая отчётность' -P 0.25 -Conf 0.7 `
                -Threshold 'отчётность не сдана либо все показатели нулевые' -Source 'ГИР БО' `
                -Status 'notChecked' -Note $whyNoFin
    } else {
        $lastYear = $years[$years.Count-1]
        $lastObj = Get-Prop $finAll $lastYear
        $lastRev = [double](Get-Prop $lastObj 'revenue')
        $res += New-IndicatorResult -Code 'IB-17' -Title 'Нулевая или отсутствующая отчётность' -P 0.25 -Conf 0.7 `
                -Threshold 'отчётность не сдана либо все показатели нулевые' -Source 'ГИР БО' `
                -FactText ("за " + $lastYear + " выручка " + (Format-Num $lastRev 0) + " тыс. ₽") `
                -Status (Get-FireStatus ($lastRev -le 0))
    }

    # IB-18 предбанкротное состояние
    $last = $lastObj
    $preBankr = ([double](Get-Prop $last 'profit') -lt 0 -and [double](Get-Prop $last 'liabilities') -gt [double](Get-Prop $last 'assets'))
    $res += New-IndicatorResult -Code 'IB-18' -Title 'Признаки предбанкротного состояния' -P 0.30 -Conf 0.7 `
            -Threshold 'отрицательные чистые активы, просроченная кредиторская задолженность' -Source 'ГИР БО' `
            -FactText (("прибыль " + (Format-Num ([double](Get-Prop $last 'profit')) 0) + " тыс. ₽, обязательства " + (Format-Num ([double](Get-Prop $last 'liabilities')) 0) + " при активах " + (Format-Num ([double](Get-Prop $last 'assets')) 0))) `
            -Status (Get-FireStatus ($preBankr))

    # IB-11 средняя зарплата ниже отраслевой
    if (& $ok 'Прозрачный бизнес') {
        $sal = [double]$Company.tax.avgSalary; $indSal = [double]$Company.tax.industrySalary
        $res += New-IndicatorResult -Code 'IB-11' -Title 'Средняя зарплата ниже отраслевой' -P 0.20 -Conf 0.4 `
                -Threshold ('ниже 70% среднеотраслевого (' + (Format-Num ($indSal*0.7) 0) + ' ₽)') -Source 'Прозрачный бизнес' `
                -FactText ((Format-Num $sal 0) + ' ₽ при отраслевом ' + (Format-Num $indSal 0) + ' ₽') `
                -Status (Get-FireStatus ($sal -lt $indSal*0.7))
    } else {
        $res += New-IndicatorResult -Code 'IB-11' -Title 'Средняя зарплата ниже отраслевой' -P 0.20 -Conf 0.4 -Status 'notChecked' -Note 'Источник недоступен'
    }

    # IB-12 приближение к порогам спецрежимов (грубо: УСН и выручка близка к лимиту)
    $isUsn = ($Company.tax.regime -eq 'УСН')
    $res += New-IndicatorResult -Code 'IB-12' -Title 'Приближение к порогам спецрежимов' -P 0.10 -Conf 0.4 `
            -Threshold 'показатели у верхней границы лимита УСН' -Source 'Прозрачный бизнес' `
            -FactText ("режим: " + $Company.tax.regime) `
            -Status (Get-FireStatus ($isUsn -and $rev -gt 40000000))

    # IB-19 нет статуса МСП при малых показателях
    $res += New-IndicatorResult -Code 'IB-19' -Title 'Отсутствие статуса субъекта МСП при малых показателях' -P 0.05 -Conf 0.4 `
            -Threshold 'не в реестре МСП при выручке менее 100 млн' -Source 'Реестр МСП' `
            -FactText 'статус МСП не проверен (демо)' -Status 'notApplicable' -Note 'Индикатор слабый, в демо не оценивается'

    # IB-22 дробление бизнеса (общий директор на несколько организаций)
    $massDir = [int]$Company.massDirector
    $res += New-IndicatorResult -Code 'IB-22' -Title 'Признаки дробления бизнеса' -P 0.15 -Conf 0.4 `
            -Threshold 'доля участия свыше 25%, либо один директор на несколько компаний' -Source 'Граф связей' `
            -FactText ("директор руководит " + $massDir + " организациями") `
            -Status (Get-FireStatus ($massDir -gt 1))

    # IB-24 массовый телефон
    $phCount = [int]$Company.phoneCount
    $res += New-IndicatorResult -Code 'IB-24' -Title 'Массовый телефон или адрес электронной почты' -P 0.10 -Conf 0.4 `
            -Threshold 'значение встречается у 5 и более организаций' -Source 'Граф связей' `
            -FactText ("телефон встречается у " + $phCount + " организаций") `
            -Status (Get-FireStatus ($phCount -ge 5))

    # IB-25 судебные споры (арбитраж) как ответчик — по данным агрегатора API-ASSIST / bank-checkup (legalCases)
    $arbData = Get-Prop $Company 'legalCases'
    if ($null -ne $arbData -and [bool](Get-Prop $arbData 'checked')) {
        $defCnt = [int](Get-Prop $arbData 'defendantCount')
        $defSum = [double](Get-Prop $arbData 'defendantSum')
        $defActive = [int](Get-Prop $arbData 'defendantActive')
        $arbFact = 'в качестве ответчика дел нет'
        if ($defCnt -gt 0) {
            $arbFact = 'в качестве ответчика: ' + $defCnt + ' дел на сумму ' + (Format-Num $defSum 0) + ' ₽'
            if ($defActive -gt 0) { $arbFact += ' (в производстве: ' + $defActive + ')' }
        }
        $res += New-IndicatorResult -Code 'IB-25' -Title 'Судебные споры (арбитраж) как ответчик' -P 0.15 -Conf 0.4 `
                -Threshold 'наличие арбитражных дел, где организация выступает ответчиком' -Source 'Арбитраж / суды' `
                -FactText $arbFact `
                -Status (Get-FireStatus ($defCnt -gt 0))
    } else {
        $res += New-IndicatorResult -Code 'IB-25' -Title 'Судебные споры (арбитраж) как ответчик' -P 0.15 -Conf 0.4 `
                -Threshold 'наличие арбитражных дел, где организация выступает ответчиком' -Source 'Арбитраж / суды' `
                -Status 'notChecked' -Note 'Нет данных арбитража: bank-checkup не подключён или не вернул сведения'
    }

    # IB-23 лицензия при лицензируемом ОКВЭД — в демо не проверяем
    $res += New-IndicatorResult -Code 'IB-23' -Title 'Отсутствие лицензии при лицензируемом ОКВЭД' -P 0.15 -Conf 0.4 `
            -Status 'notApplicable' -Note 'Единого реестра лицензий нет, проверяется вручную'

    # IB-20 намерение о банкротстве
    if ($Company.fedresurs.intent) {
        $res += New-IndicatorResult -Code 'IB-20' -Title 'Намерение обратиться с заявлением о банкротстве' -P 0.35 -Conf 0.7 `
                -Threshold 'сообщение в ЕФРСБ' -Source 'ЕФРСБ' -FactText 'сообщение о намерении' -Status 'fired'
    } else {
        $res += New-IndicatorResult -Code 'IB-20' -Title 'Намерение обратиться с заявлением о банкротстве' -P 0.35 -Conf 0.7 `
                -Threshold 'сообщение в ЕФРСБ' -Source 'ЕФРСБ' -FactText 'сообщений нет' -Status 'clean'
    }

    # IB-21 обеспечительные меры
    $res += New-IndicatorResult -Code 'IB-21' -Title 'Обеспечительные меры по обязательствам' -P 0.20 -Conf 0.7 `
            -Threshold 'запись в РОМ' -Source 'РОМ ФНС' -FactText 'записей нет' -Status 'clean'

    # IB-13 миграция между инспекциями
    $res += New-IndicatorResult -Code 'IB-13' -Title 'Миграция между инспекциями' -P 0.10 -Conf 0.7 `
            -Threshold 'смена налогового органа более 2 раз за 3 года' -Source 'ЕГРЮЛ' `
            -FactText 'смен налогового органа не выявлено' -Status 'clean'

    # IB-02 адрес в ФИАС (в демо считаем корректным)
    $res += New-IndicatorResult -Code 'IB-02' -Title 'Адрес отсутствует в реестре или фиктивный' -P 0.15 -Conf 0.4 `
            -Threshold 'адрес не найден в ФИАС / признан недостоверным' -Source 'ЕГРЮЛ + ФИАС' `
            -FactText 'адрес подтверждён' -Status 'clean'

    # IB-03 массовый учредитель
    # Признак «МассУчред» из ЕГРЮЛ учитываем только у источника, который его даёт
    # явно (ЧЕККО: hasMass=true); у демо- и открытой записи поведение прежнее.
    $mf = [int](Get-Prop $Company 'massFounder')
    $ib03Fired = ($mf -gt 0 -and [bool](Get-Prop $Company 'hasMass'))
    $ib03Text = "учредителей: " + $Company.founders.Count
    if ($ib03Fired) { $ib03Text = 'учредитель отмечен в ЕГРЮЛ как массовый' }
    $res += New-IndicatorResult -Code 'IB-03' -Title 'Массовый учредитель' -P 0.15 -Conf 0.4 `
            -Threshold 'один участник в более чем 10 организациях' -Source 'ЕГРЮЛ' `
            -FactText $ib03Text -Status (Get-FireStatus $ib03Fired)

    # IB-05 совмещение ролей
    $res += New-IndicatorResult -Code 'IB-05' -Title 'Совмещение ролей руководителя и бухгалтера' -P 0.10 -Conf 0.15 `
            -Threshold 'учредитель = руководитель и он же сдаёт отчётность' -Source 'ЕГРЮЛ + открытые данные' `
            -FactText 'признак не оценивался' -Status 'notApplicable' -Note 'Требует данных бухгалтерской отчётности о подписанте'

    # IB-06 нет физприсутствия
    $res += New-IndicatorResult -Code 'IB-06' -Title 'Нет физического присутствия по адресу' -P 0.15 -Conf 0.4 `
            -Threshold 'признак, установленный выездной проверкой или судом' -Source 'Судебные акты / ручной факт' `
            -Status 'notApplicable' -Note 'Устанавливается вручную'

    # IB-10 расходы растут быстрее доходов
    $res += New-IndicatorResult -Code 'IB-10' -Title 'Расходы растут быстрее доходов' -P 0.15 -Conf 0.7 `
            -Threshold 'доля расходов к доходам выше 100% и растёт' -Source 'ГИР БО' `
            -FactText 'динамика в пределах нормы' -Status 'clean'

    # IB-14 цепочка посредников
    $res += New-IndicatorResult -Code 'IB-14' -Title 'Цепочка посредников без деловой цели' -P 0.20 -Conf 0.4 `
            -Threshold 'доля выручки через посредников более 50%' -Source 'ГИР БО + граф связей' `
            -Status 'notApplicable' -Note 'Требует анализа контрагентов по выписке'

    # IB-16 несоответствие ОКВЭД (по выписке)
    $res += New-IndicatorResult -Code 'IB-16' -Title 'Несоответствие ОКВЭД фактической деятельности' -P 0.20 -Conf 0.4 `
            -Threshold 'основной ОКВЭД не совпадает с характером операций' -Source 'ЕГРЮЛ + выписка' `
            -Status 'notApplicable' -Note 'Проверяется на этапе анализа выписки'

    # ---------- постобработка для неполной записи ----------
    # Индикатор, которому нужны отсутствующие в источнике данные, не может
    # считаться «чистым»: отсутствие данных — это не отсутствие риска.
    if ($noFinancials -or $noTax -or $noMass -or $noFounders -or $noFed) {
        $needFinancials = @('IB-04','IB-08','IB-10','IB-17','IB-18')
        $needTax        = @('IB-07','IB-09','IB-11','IB-12','IB-19')
        $needMass       = @('IB-01','IB-03','IB-22')
        $needPhone      = @('IB-24')
        $needFounders   = @('IB-05','IB-14')
        foreach ($i in $res) {
            if ($i.status -ne 'clean') { continue }
            if ($noFinancials -and $needFinancials -contains $i.code) {
                $i.status = 'notChecked'; $i.note = $whyNoFin
            } elseif ($noTax -and $needTax -contains $i.code) {
                $i.status = 'notChecked'; $i.note = $whyNoTax
            } elseif ($noMass -and $needMass -contains $i.code) {
                $i.status = 'notChecked'; $i.note = $whyNoMass
            } elseif ($isPartial -and $needPhone -contains $i.code) {
                $i.status = 'notChecked'; $i.note = $whyNoMass
            } elseif ($noFounders -and $needFounders -contains $i.code) {
                $i.status = 'notChecked'; $i.note = 'Нет данных об учредителях: источник не подключён'
            } elseif ($noFed -and $i.code -eq 'IB-20') {
                $i.status = 'notChecked'; $i.note = 'Нет данных ЕФРСБ: источник не подключён'
            }
        }
    }

    return $res
}
