# -*- coding: utf-8 -*-
# Индикаторы выписки IT-01..IT-14 и сборка этапа 3.

function Get-StatementIndicators {
    param($Statement, $Metrics, $CleanRevenue, [bool]$IntegrityOk = $true, [double]$ConfFactor = 1.0)

    $res = @()
    # В модели «счёт признаков» conf на балл не влияет, поэтому нарушение
    # целостности обрабатывается строже: признаки выписки не учитываются
    # в балле и попадают в наблюдения. Иначе битый файл давал бы полный балл.
    $integrityBlocksScore = (-not $IntegrityOk)
    $days = [int]$Metrics.days
    $enoughPeriod = ($days -ge 90)
    # Признаки транзита по письму 236-Т характеризуются СОВОКУПНОСТЬЮ. Ядро —
    # быстрое списание поступлений; без него остальные признаки транзита не срабатывают.
    $transitCore = ($Metrics.fastShare -ge 0.5)

    # helper: conf с поправкой на целостность
    $cf = { param([double]$base) return [math]::Round($base * $ConfFactor, 4) }

    # IT-01 скорость вывода
    if ($enoughPeriod) {
        $res += New-IndicatorResult -Code 'IT-01' -Title 'Скорость вывода средств (транзит)' -P 0.40 -Conf (& $cf 0.7) `
            -Threshold '80% и более суммы поступлений списаны в течение 2 рабочих дней' -Source 'Выписка' `
            -FactText ([math]::Round($Metrics.fastShare*100, 1).ToString() + '% поступлений списано за 2 дня') `
            -Status (Get-FireStatus ($Metrics.fastShare -ge 0.8))
    } else {
        $res += New-IndicatorResult -Code 'IT-01' -Title 'Скорость вывода средств (транзит)' -P 0.40 -Conf 0.7 `
            -Threshold '80% и более суммы поступлений списаны в течение 2 рабочих дней' -Source 'Выписка' `
            -Status 'notChecked' -Note ('Период выписки ' + $days + ' дней, требуется не менее 90')
    }

    # IT-02 много плательщиков
    if ($enoughPeriod) {
        $res += New-IndicatorResult -Code 'IT-02' -Title 'Много плательщиков — быстрый вывод' -P 0.20 -Conf (& $cf 0.7) `
            -Threshold 'более 10 уникальных плательщиков за период' -Source 'Выписка' `
            -FactText ('уникальных плательщиков: ' + $Metrics.payers + $(if ($transitCore) { '' } else { '; быстрое списание не выявлено — признак транзита не подтверждён' })) `
            -Status (Get-FireStatus ($Metrics.payers -gt 10 -and $transitCore))
    } else {
        $res += New-IndicatorResult -Code 'IT-02' -Title 'Много плательщиков — быстрый вывод' -P 0.20 -Conf (& $cf 0.7) `
            -Source 'Выписка' -Status 'notChecked' -Note 'Период недостаточен'
    }

    # IT-03 регулярность
    if ($enoughPeriod) {
        $res += New-IndicatorResult -Code 'IT-03' -Title 'Регулярность операций' -P 0.15 -Conf (& $cf 0.7) `
            -Threshold 'более 20 рабочих дней с операциями из 90' -Source 'Выписка' `
            -FactText ('дней с операциями: ' + $Metrics.daysWithOps + ' из ' + $days + $(if ($transitCore) { '' } else { '; признаки транзита не подтверждены' })) `
            -Status (Get-FireStatus ($Metrics.daysWithOps -gt 20 -and $transitCore))
    } else {
        $res += New-IndicatorResult -Code 'IT-03' -Title 'Регулярность операций' -P 0.15 -Conf (& $cf 0.7) `
            -Source 'Выписка' -Status 'notChecked' -Note 'Период недостаточен'
    }

    # IT-04 длительность профиля
    if ($enoughPeriod) {
        $fired = ($Metrics.daysWithOps -gt 20 -and $transitCore)
        $res += New-IndicatorResult -Code 'IT-04' -Title 'Длительность профиля операций' -P 0.15 -Conf (& $cf 0.7) `
            -Threshold 'сохраняется 3 месяца и более' -Source 'Выписка' `
            -FactText ('период ' + $days + ' дней, профиль устойчив') `
            -Status (Get-FireStatus $fired)
    } else {
        $res += New-IndicatorResult -Code 'IT-04' -Title 'Длительность профиля операций' -P 0.15 -Conf (& $cf 0.7) `
            -Source 'Выписка' -Status 'notChecked' -Note 'Период недостаточен'
    }

    # IT-05 налоговые платежи незначительны
    $res += New-IndicatorResult -Code 'IT-05' -Title 'Налоговые платежи незначительны' -P 0.35 -Conf (& $cf 0.7) `
        -Threshold 'налоги к дебетовому обороту менее 0,5%' -Source 'Выписка' `
        -FactText ('доля налогов в дебетовом обороте ' + [math]::Round($Metrics.taxShare*100, 2).ToString() + '%') `
        -Status (Get-FireStatus ($Metrics.taxShare -lt 0.005))

    # IT-06 наличные
    $res += New-IndicatorResult -Code 'IT-06' -Title 'Снятие наличных' -P 0.35 -Conf (& $cf 0.7) `
        -Threshold 'доля наличных снятий 20% и выше' -Source 'Выписка' `
        -FactText ('доля наличных ' + [math]::Round($Metrics.cashShare*100, 1).ToString() + '%') `
        -Status (Get-FireStatus ($Metrics.cashShare -ge 0.20))

    # IT-07 отсутствие зарплатных платежей
    $fired7 = ($Metrics.salaryShare -lt 0.001 -and $Metrics.sumOut -gt 5000000)
    $res += New-IndicatorResult -Code 'IT-07' -Title 'Отсутствие зарплатных платежей' -P 0.25 -Conf (& $cf 0.7) `
        -Threshold 'нет платежей сотрудникам при обороте свыше 5 млн ₽' -Source 'Выписка' `
        -FactText ('доля зарплатных платежей ' + [math]::Round($Metrics.salaryShare*100, 1).ToString() + '%') `
        -Status (Get-FireStatus $fired7)

    # IT-08 несоответствие ОКВЭД (по выписке не оцениваем — нужен разбор назначений)
    $res += New-IndicatorResult -Code 'IT-08' -Title 'Несоответствие платежей ОКВЭД' -P 0.25 -Conf (& $cf 0.4) `
        -Threshold 'доля платежей не по заявленным видам деятельности 30% и выше' -Source 'Выписка + ЕГРЮЛ' `
        -Status 'notApplicable' -Note 'Требует классификации назначений платежей'

    # IT-09 платежи новым контрагентам
    $res += New-IndicatorResult -Code 'IT-09' -Title 'Платежи новым контрагентам' -P 0.20 -Conf (& $cf 0.4) `
        -Threshold 'доля платежей контрагентам с первым платежом менее 30 дней назад 30% и выше' -Source 'Выписка' `
        -FactText ('доля платежей новым контрагентам ' + [math]::Round($Metrics.newShare*100, 1).ToString() + '%') `
        -Status (Get-FireStatus ($Metrics.newShare -ge 0.30))

    # IT-10 концентрация
    $res += New-IndicatorResult -Code 'IT-10' -Title 'Концентрация на одном контрагенте' -P 0.15 -Conf (& $cf 0.7) `
        -Threshold 'доля крупнейшего контрагента в обороте 50% и выше' -Source 'Выписка' `
        -FactText ('доля крупнейшего контрагента ' + [math]::Round($Metrics.concentration*100, 1).ToString() + '% (' + $Metrics.topCounterparty + ')') `
        -Status (Get-FireStatus ($Metrics.concentration -ge 0.50))

    # IT-11 возобновление после простоя
    $res += New-IndicatorResult -Code 'IT-11' -Title 'Возобновление после простоя' -P 0.25 -Conf (& $cf 0.4) `
        -Threshold 'период без операций более 3 месяцев, затем активность' -Source 'Выписка' `
        -FactText 'признак не выявлен' -Status 'clean'

    # IT-12 нулевой остаток
    $res += New-IndicatorResult -Code 'IT-12' -Title 'Нулевой остаток на конец периода' -P 0.20 -Conf (& $cf 0.7) `
        -Threshold 'остаток менее 1% оборота' -Source 'Выписка' `
        -FactText ('остаток ' + (Format-Num $Metrics.closingBalance 0) + ' ₽, ' + [math]::Round($Metrics.closingShare*100, 1).ToString() + '% оборота') `
        -Status (Get-FireStatus ($Metrics.closingShare -lt 0.01))

    # IT-13 круговые платежи
    $res += New-IndicatorResult -Code 'IT-13' -Title 'Круговые платежи' -P 0.30 -Conf (& $cf 0.4) `
        -Threshold 'платежи контрагентам из графа связей проверяемого лица' -Source 'Выписка + граф' `
        -FactText 'признак не выявлен' -Status 'clean'

    # IT-14 целостность выписки (не балл, поправка)
    $res += New-IndicatorResult -Code 'IT-14' -Title 'Целостность выписки нарушена' -P 0.00 -Conf 0.00 `
        -Threshold 'разобрано менее 95% строк файла' -Source 'Парсер' `
        -FactText ($(if ($IntegrityOk) { 'файл разобран полностью' } else { 'часть строк не распознана' })) `
        -Status ($(if ($IntegrityOk) { 'clean' } else { 'notApplicable' })) `
        -Note 'Влияет на доверие ко всем признакам выписки и на блок полноты'

    if ($integrityBlocksScore) {
        foreach ($i in $res) {
            if ($i.status -eq 'fired') {
                $i.note = 'Целостность выписки нарушена — признак не учтён в балле'
                $i.status = 'notChecked'
                $i.contribution = 0
            }
        }
    }
    return $res
}
