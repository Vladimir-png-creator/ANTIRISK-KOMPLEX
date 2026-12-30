# -*- coding: utf-8 -*-
# Прогон тест-сценариев приёмки из ТЗ (раздел 10.2).
# Запуск: powershell -ExecutionPolicy Bypass -File tests.ps1

$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $script:AppRoot

. (Join-Path $script:AppRoot 'lib/common.ps1')
. (Join-Path $script:AppRoot 'lib/store.ps1')
. (Join-Path $script:AppRoot 'lib/scoring.ps1')
. (Join-Path $script:AppRoot 'lib/egrul.ps1')
. (Join-Path $script:AppRoot 'lib/sources.ps1')
. (Join-Path $script:AppRoot 'lib/fallback_sources.ps1')
. (Join-Path $script:AppRoot 'lib/stage_le.ps1')
. (Join-Path $script:AppRoot 'lib/stage_person.ps1')
. (Join-Path $script:AppRoot 'lib/stage_statement.ps1')
. (Join-Path $script:AppRoot 'lib/stage_statement_indicators.ps1')
. (Join-Path $script:AppRoot 'lib/verdict.ps1')
. (Join-Path $script:AppRoot 'lib/pipeline.ps1')
. (Join-Path $script:AppRoot 'lib/report.ps1')
. (Join-Path $script:AppRoot 'lib/statement_parser.ps1')
. (Join-Path $script:AppRoot 'lib/multipart.ps1')

Initialize-Store

$script:Passed = 0
$script:Failed = 0
$script:Results = @()

function Assert-Case {
    param([string]$Id, [string]$Title, [bool]$Ok, [string]$Detail = '')
    if ($Ok) {
        $script:Passed++
        $mark = 'PASS'
        $color = 'Green'
    } else {
        $script:Failed++
        $mark = 'FAIL'
        $color = 'Red'
    }
    $script:Results += @{ id = $Id; title = $Title; ok = $Ok; detail = $Detail }
    Write-Host ("[{0}] {1} {2} {3}" -f $mark, $Id, $Title, $(if ($Detail) { '— ' + $Detail } else { '' })) -ForegroundColor $color
}

Write-Host ""
Write-Host "  АНТИРИСК — прогон тест-сценариев приёмки (ТЗ, раздел 10.2)" -ForegroundColor Cyan
Write-Host ("  " + ('-' * 70)) -ForegroundColor DarkGray

# ---------------- TC-01: стоп-фактор до скоринга ----------------
$r1 = Invoke-FullCheck -Inn '7720000014' -WithStatement $true
$v1 = $r1.verdict
$ok = ($v1.zone -eq 'stop') -and ($null -eq $v1.score) -and (@($v1.stopFactors).Count -ge 1) -and ($v1.stopFactors[0].code -eq 'S-03')
Assert-Case 'TC-01' 'Стоп-фактор до скоринга' $ok ("зона=" + $v1.zone + ", score=" + $v1.score + ", стоп=" + $v1.stopFactors[0].code)

# ---------------- TC-02: чистый субъект ----------------
$r2 = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$v2 = $r2.verdict
$ok = ($v2.zone -eq 'low') -and (@($v2.clean).Count -gt 0)
Assert-Case 'TC-02' 'Чистый субъект' $ok ("зона=" + $v2.zone + ", балл=" + $v2.score + ", проверено/чисто=" + @($v2.clean).Count)

# ---------------- TC-03: средняя зона по двум признакам ----------------
$i1 = New-IndicatorResult -Code 'IB-07' -Title 'Налоговая нагрузка' -P 0.35 -Conf 0.7
$i2 = New-IndicatorResult -Code 'IP-04' -Title 'Массовый руководитель' -P 0.20 -Conf 0.4
$sc3 = Get-ScoreResult -IndicatorResults @($i1, $i2) -Coverage 1.0
$ok = ($sc3.score -eq 40) -and ($sc3.zone -eq 'medium')
Assert-Case 'TC-03' 'Средняя зона по двум признакам' $ok ("score=" + $sc3.score + " (ожидается 40), зона=" + $sc3.zone + ", модель=" + $sc3.scoringMode)

# ---------------- TC-04: поправка на полноту ----------------
$sc4 = Get-ScoreResult -IndicatorResults @() -Coverage 0.7
$ok = ($sc4.score -eq 20) -and ($sc4.zone -eq 'medium') -and $sc4.coverageApplied
Assert-Case 'TC-04' 'Поправка на полноту' $ok ("score=" + $sc4.score + " (ожидается 20 при нуле признаков), применена=" + $sc4.coverageApplied)

# ---------------- TC-05: транзитная выписка ----------------
$st5 = Get-DemoStatement '7712345671'
$m5 = Get-StatementMetrics -Statement $st5
$cr5 = Get-CleanRevenue -Statement $st5 -Metrics $m5
$ind5 = Get-StatementIndicators -Statement $st5 -Metrics $m5 -CleanRevenue $cr5
$fired5 = @($ind5 | Where-Object { $_.status -eq 'fired' } | ForEach-Object { $_.code })
$ok = ($fired5 -contains 'IT-01') -and ($fired5 -contains 'IT-02') -and ($fired5 -contains 'IT-05') -and ($m5.fastShare -ge 0.8)
Assert-Case 'TC-05' 'Транзитная выписка' $ok ("сработали: " + ($fired5 -join ',') + ", быстрых списаний " + [math]::Round($m5.fastShare*100,1) + "%")

# ---------------- TC-06: короткая выписка ----------------
$st6 = Get-DemoStatement '7712345671'
$st6Short = @{ dateFrom = '2026-11-01'; dateTo = '2026-11-30'; openingBalance = 1000; closingBalance = 2000
               operations = @($st6.operations | Where-Object { $_.date -ge '2026-11-01' }) }
$m6 = Get-StatementMetrics -Statement $st6Short
$cr6 = Get-CleanRevenue -Statement $st6Short -Metrics $m6
$ind6 = Get-StatementIndicators -Statement $st6Short -Metrics $m6 -CleanRevenue $cr6
$notChecked6 = @($ind6 | Where-Object { $_.status -eq 'notChecked' } | ForEach-Object { $_.code })
$ok = ($m6.days -lt 90) -and ($notChecked6 -contains 'IT-01') -and ($notChecked6 -contains 'IT-02') -and ($notChecked6 -contains 'IT-03') -and ($notChecked6 -contains 'IT-04')
Assert-Case 'TC-06' 'Короткая выписка (30 дней)' $ok ("период " + $m6.days + " дн., не рассчитывались: " + ($notChecked6 -join ','))

# ---------------- TC-07: повреждённый файл ----------------
$ind7 = Get-StatementIndicators -Statement $st5 -Metrics $m5 -CleanRevenue $cr5 -IntegrityOk $false -ConfFactor 0.5
$it01 = @($ind7 | Where-Object { $_.code -eq 'IT-01' })[0]
$it01full = @($ind5 | Where-Object { $_.code -eq 'IT-01' })[0]
$ok = ($it01.conf -lt $it01full.conf) -and ($it01.conf -le 0.35)
Assert-Case 'TC-07' 'Повреждённый файл (целостность)' $ok ("conf IT-01: " + $it01full.conf + " -> " + $it01.conf)

# ---------------- TC-08: совпадение по перечню ----------------
$d8 = Get-DemoData
$chk8 = New-Check -Inn '7701234560'
$p8 = @{ fio = 'Белов Сергей Иванович'; inn = '779900111222'; birthDate = '1962-01-01'; role = 'director'; share = 0 }
$res8 = Invoke-PersonCheck -Check $chk8 -PersonInput $p8
$ok = (@($res8.stopFactors).Count -gt 0) -and ($res8.stopFactors[0].code -eq 'IP-01')
Assert-Case 'TC-08' 'Совпадение по перечню 115-ФЗ' $ok ("стопов: " + @($res8.stopFactors).Count + ", статус AML: " + $res8.amlStatus)

# ---------------- TC-09: ИНН не найден в ЕГРЮЛ ----------------
# Тест не зависит от сети: берём ИНН, которого нет ни в демо-базе, ни в ЕГРЮЛ,
# и запрещаем живой запрос (noLive), чтобы результат был детерминированным.
$r9 = Invoke-FullCheck -Inn '7736050010' -WithStatement $false -Options @{ sourceMode = 'demo'; noLive = $true }
$v9 = $r9.verdict
$ok = ($v9.zone -eq 'stop') -and (@($v9.stopFactors).Count -gt 0) -and ($v9.stopFactors[0].code -eq 'S-08')
Assert-Case 'TC-09' 'ИНН не найден в ЕГРЮЛ' $ok ("зона=" + $v9.zone + ", стоп=" + $v9.stopFactors[0].code)

# ---------------- TC-09b: реальный ЕГРЮЛ доступен ----------------
# Если сеть есть — проверяем живой поиск; если сети нет — тест пропускается.
$live = Find-EgrulCompany -Inn '7707083893'
if ($live.status -eq 'ok') {
    Assert-Case 'TC-09b' 'Живой ЕГРЮЛ: поиск по ИНН' ($live.company.shortName -match 'СБЕРБАНК') ("найдено: " + $live.company.shortName + ", ОГРН " + $live.company.ogrn)
} elseif ($live.status -eq 'unavailable') {
    Write-Host ("[SKIP] TC-09b Живой ЕГРЮЛ недоступен: " + $live.reason) -ForegroundColor DarkYellow
} else {
    Assert-Case 'TC-09b' 'Живой ЕГРЮЛ: поиск по ИНН' $false ("неожиданный статус: " + $live.status)
}

# ---------------- TC-10: идемпотентность ----------------
$key = 'test-request-key-001'
$c1 = New-Check -Inn '7701234560' -RequestKey $key
$c2 = New-Check -Inn '7701234560' -RequestKey $key
$ok = ($c1.checkId -eq $c2.checkId)
Assert-Case 'TC-10' 'Идемпотентность запроса' $ok ("первый=" + $c1.checkId + ", повтор=" + $c2.checkId)

# ---------------- TC-11: хеш вердикта ----------------
$rA = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$rB = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$ok = ($rA.verdict.evidenceHash -eq $rB.verdict.evidenceHash)
Assert-Case 'TC-11' 'Хеш вердикта воспроизводим' $ok ("хеш " + $rA.verdict.evidenceHash.Substring(0,16) + " = " + $rB.verdict.evidenceHash.Substring(0,16))

# ---------------- TC-12: изменение факта ----------------
$storeNow = Get-Checks
$prev = @($storeNow.items | Where-Object { $_.inn -eq '7701234560' -and $null -ne $_.verdict })[-1]
$ok = ($null -ne $prev.verdict.verdictId) -and ($prev.verdict.verdictId -ne $rA.verdict.verdictId)
Assert-Case 'TC-12' 'Новый вердикт не перезаписывает старый' $ok ("новый " + $rA.verdict.verdictId.Substring(0,14) + " ≠ прежний " + $prev.verdict.verdictId.Substring(0,14))

# ---------------- TC-13: пороговые значения зон ----------------
$bounds = @(
    @{ n = 0; expect = 'low' },
    @{ n = 1; expect = 'medium' },
    @{ n = 2; expect = 'medium' },
    @{ n = 3; expect = 'high' }
)
$allOk = $true
$detail = @()
foreach ($b in $bounds) {
    $list = @()
    for ($k = 0; $k -lt $b.n; $k++) { $list += (New-IndicatorResult -Code ("X" + $k) -Title 't' -P 0.30 -Conf 0.7) }
    $s = Get-ScoreResult -IndicatorResults $list -Coverage 1.0
    $detail += ($b.n.ToString() + " призн.->" + $s.score + "/" + $s.zone)
    if ($s.zone -ne $b.expect) { $allOk = $false }
}
Assert-Case 'TC-13' 'Границы зон риска' $allOk ($detail -join '; ')

# ---------------- TC-14: отчёт без оценочных формулировок ----------------
$rHigh = Invoke-FullCheck -Inn '7712345671' -WithStatement $true
$html = Build-ReportHtml -Verdict $rHigh.verdict -Check $rHigh.check
$bad = @('компания чистая', 'компания надёжная', 'хорошая компания')
$found = @()
foreach ($w in $bad) { if ($html -match [regex]::Escape($w)) { $found += $w } }
$ok = ($found.Count -eq 0)
Assert-Case 'TC-14' 'Отчёт без оценочных формулировок' $ok ("найдено запрещённых: " + $found.Count)

# ---------------- TC-15: дисклеймер и обязательные блоки ----------------
$needBlocks = @('Отчёт о проверке контрагента', 'Кто проверялся', 'Сработавшие индикаторы', 'Полнота данных', 'Методика', 'Дисклеймер')
$missing = @()
foreach ($b in $needBlocks) { if ($html -notmatch [regex]::Escape($b)) { $missing += $b } }
$ok = ($missing.Count -eq 0)
Assert-Case 'TC-15' 'Отчёт содержит обязательные блоки' $ok ("отсутствуют: " + $(if ($missing.Count -eq 0) { 'нет' } else { $missing -join ', ' }))

# ---------------- TC-16: некорректный ИНН ----------------
$r16 = Invoke-FullCheck -Inn '770123456' -WithStatement $false
$ok = (-not $r16.ok) -and ($r16.error -match 'контрольная сумма')
Assert-Case 'TC-16' 'Некорректный ИНН отклоняется' $ok ("ответ: " + $r16.error)

# ---------------- TC-17: стоп по физлицу блокирует выписку ----------------
$chk17 = New-Check -Inn '7701234560'
$p17a = @{ fio = 'Сидоров Павел Андреевич'; inn = '779900333444'; birthDate = '1970-05-05'; role = 'director'; share = 0 }
$res17 = Invoke-PersonCheck -Check $chk17 -PersonInput $p17a
$ok = (@($res17.stopFactors).Count -gt 0) -and ($res17.stopFactors[0].code -eq 'IP-03')
Assert-Case 'TC-17' 'Дисквалификация физлица — стоп' $ok ("стоп: " + $res17.stopFactors[0].code)

# ---------------- TC-18: очищенная выручка ----------------
$st18 = Get-DemoStatement '7701234560'
$m18 = Get-StatementMetrics -Statement $st18
$cr18 = Get-CleanRevenue -Statement $st18 -Metrics $m18
$ok = ($cr18.cleanRevenue -lt $cr18.sumIn) -and ($cr18.excluded -gt 0)
Assert-Case 'TC-18' 'Очищенная выручка исключает неоперационные поступления' $ok ("оборот " + (Format-Num $cr18.sumIn 0) + " -> чистая " + (Format-Num $cr18.cleanRevenue 0) + " (исключено " + [math]::Round($cr18.excludedShare*100,1) + "%)")

# ---------------- TC-19: отсутствие даты рождения ----------------
$chk19 = New-Check -Inn '7701234560'
$p19 = @{ fio = 'Неизвестный Человек'; inn = '779900555666'; birthDate = ''; role = 'founder'; share = 50 }
$res19 = Invoke-PersonCheck -Check $chk19 -PersonInput $p19
$ok = (-not $res19.birthKnown) -and ($res19.amlStatus -eq 'notChecked')
Assert-Case 'TC-19' 'Без даты рождения проверка по перечню не выполняется' $ok ("birthKnown=" + $res19.birthKnown + ", amlStatus=" + $res19.amlStatus)

# ---------------- TC-20: дата рождения подтягивается по ФИО ----------------
$chk20 = New-Check -Inn '7701234560'
$p20 = @{ fio = 'Смирнов Андрей Петрович'; inn = '770100112233'; birthDate = ''; role = 'director'; share = 0 }
$res20 = Invoke-PersonCheck -Check $chk20 -PersonInput $p20
$ok = $res20.birthKnown -and ($res20.birthDate -eq '1978-04-12') -and ($res20.birthSource -match 'Найдено')
Assert-Case 'TC-20' 'Дата рождения определяется по ФИО' $ok ("ДР=" + $res20.birthDate + ", источник=" + $res20.birthSource)

# ---------------- TC-22: источник недоступен — не стоп ----------------
# Недоступность ЕГРЮЛ не должна превращаться в «субъект не найден».
# Подменяем оба источника карточки (ЧЕККО и ЕГРЮЛ) на время проверки —
# иначе при заданных ключах ЧЕККО сработал бы живой дополнительный источник.
$origEgrul = ${function:Find-EgrulCompany}
$origExtra22 = ${function:Get-AdditionalCompanySource}
function Find-EgrulCompany {
    param([string]$Inn, [int]$TimeoutSec = 20)
    return @{ status = 'unavailable'; company = $null; reason = 'Имитация недоступности источника' }
}
function Get-AdditionalCompanySource { param([string]$Inn) return $null }
$r22 = Invoke-FullCheck -Inn '7736059990' -WithStatement $false -Options @{ sourceMode = 'live' }
Set-Item -Path function:Find-EgrulCompany -Value $origEgrul
Set-Item -Path function:Get-AdditionalCompanySource -Value $origExtra22
$v22 = $r22.verdict
$ok = (@($v22.stopFactors).Count -eq 0) -and ($v22.zone -ne 'stop') -and (@($v22.notChecked).Count -gt 0)
Assert-Case 'TC-22' 'Недоступность источника не даёт стоп S-08' $ok ("зона=" + $v22.zone + ", стопов=" + @($v22.stopFactors).Count + ", не проверено=" + @($v22.notChecked).Count)

# ---------------- TC-23: кириллица из ЕГРЮЛ не «поехала» ----------------
# ЕГРЮЛ отдаёт json без charset. В PowerShell 5.1 Invoke-WebRequest читает такой
# ответ как ISO-8859-1 — получается «D=D0=9E D=D0=9E...». Проверяем, что
# наименование из живого ЕГРЮЛ состоит из кириллицы, а не из знаков-заменителей.
$live23 = Find-EgrulCompany -Inn '7707083893'
if ($live23.status -eq 'ok') {
    $nm = [string]$live23.company.shortName
    $hasCyr = ($nm -match '[А-Яа-я]')
    $hasGarbage = ($nm -match '[ÐÑ€]|[D=]')
    $ok = $hasCyr -and (-not $hasGarbage)
    Assert-Case 'TC-23' 'Кириллица из ЕГРЮЛ не искажена' $ok ("имя: " + $nm)
} elseif ($live23.status -eq 'unavailable') {
    Write-Host ("[SKIP] TC-23 Живой ЕГРЮЛ недоступен: " + $live23.reason) -ForegroundColor DarkYellow
} else {
    Assert-Case 'TC-23' 'Кириллица из ЕГРЮЛ не искажена' $false ("неожиданный статус: " + $live23.status)
}

# ---------------- TC-24: загрузка выписки CSV ----------------
$p24 = "$script:AppRoot/demo/samples/vypiska_tranzit.csv"
$b24 = [System.IO.File]::ReadAllBytes($p24)
$parsed24 = ConvertFrom-StatementFile -Bytes $b24 -FileName 'vypiska_tranzit.csv'
$ok = $parsed24.ok -and $parsed24.statement.operations.Count -gt 100 -and $parsed24.statement.inn -eq '7712345671'
Assert-Case 'TC-24' 'Загрузка выписки CSV разбирается' $ok ("операций: " + $(if ($parsed24.ok) { $parsed24.statement.operations.Count } else { 0 }) + ", ИНН " + $(if ($parsed24.ok) { $parsed24.statement.inn } else { '-' }))

# ---------------- TC-25: загруженная выписка идёт в балл ----------------
$r25 = Invoke-FullCheck -Inn '7712345671' -WithStatement $true -StatementObject $parsed24.statement
$v25 = $r25.verdict
$it25 = @($v25.fired | Where-Object { $_.code -like 'IT-*' } | ForEach-Object { $_.code })
$ok = $v25.statement.available -and ($it25 -contains 'IT-01') -and ($it25 -contains 'IT-05') -and ($v25.zone -eq 'high')
Assert-Case 'TC-25' 'Загруженная выписка учитывается в скоринге' $ok ("зона=" + $v25.zone + ", IT: " + ($it25 -join ','))

# ---------------- TC-26: пустой и битый файл ----------------
$p26 = Join-Path ([System.IO.Path]::GetTempPath()) 'antirisk-empty.csv'
[System.IO.File]::WriteAllText($p26, '')
$parsed26 = ConvertFrom-StatementFile -Bytes ([System.IO.File]::ReadAllBytes($p26)) -FileName 'empty.csv'
$ok = (-not $parsed26.ok)
Assert-Case 'TC-26' 'Пустой файл отклоняется' $ok ("причина: " + $parsed26.reason)

# ---------------- TC-27: XLSX ----------------
$p27 = "$script:AppRoot/demo/samples/vypiska_chistaya.xlsx"
if (Test-Path -LiteralPath $p27) {
    $parsed27 = ConvertFrom-StatementFile -Bytes ([System.IO.File]::ReadAllBytes($p27)) -FileName 'vypiska_chistaya.xlsx'
    $ok = $parsed27.ok -and $parsed27.statement.operations.Count -gt 10
    Assert-Case 'TC-27' 'Загрузка выписки XLSX разбирается' $ok ("операций: " + $(if ($parsed27.ok) { $parsed27.statement.operations.Count } else { 0 }))
} else {
    Write-Host "[SKIP] TC-27 файл-образец XLSX не найден" -ForegroundColor DarkYellow
}

# ---------------- TC-28: чистая выписка не даёт риск ----------------
$r28 = Invoke-FullCheck -Inn '7701234560' -WithStatement $true -StatementObject $parsed27.statement
$v28 = $r28.verdict
$ok = ($v28.zone -eq 'low') -and ($v28.statement.available)
Assert-Case 'TC-28' 'Чистая выписка — низкий риск' $ok ("зона=" + $v28.zone + ", балл " + $v28.score)

# ---------------- TC-29: выписка PDF разбирается ----------------
$p29 = "$script:AppRoot/demo/samples/vypiska_tranzit.pdf"
if (Test-Path -LiteralPath $p29) {
    $parsed29 = ConvertFrom-StatementFile -Bytes ([System.IO.File]::ReadAllBytes($p29)) -FileName 'vypiska_tranzit.pdf'
    $ok = $parsed29.ok -and $parsed29.statement.operations.Count -gt 100 -and $parsed29.statement.dateFrom -eq '2026-09-01'
    Assert-Case 'TC-29' 'Выписка PDF разбирается' $ok ("операций: " + $(if ($parsed29.ok) { $parsed29.statement.operations.Count } else { 0 }) + ", период с " + $(if ($parsed29.ok) { $parsed29.statement.dateFrom } else { '-' }))
} else {
    Write-Host "[SKIP] TC-29 образец PDF не найден" -ForegroundColor DarkYellow
}

# ---------------- TC-30: выписка TXT разбирается ----------------
$p30 = Join-Path ([System.IO.Path]::GetTempPath()) 'antirisk-stmt.txt'
$txt30 = "Дата;Сумма;Направление;Контрагент;Назначение платежа`r`n01.09.2026;100000.00;Приход;ООО Ромашка;Оплата по договору`r`n02.09.2026;40000.00;Расход;ООО Лютик;Оплата по счёту"
[System.IO.File]::WriteAllText($p30, $txt30, (New-Object System.Text.UTF8Encoding($true)))
$parsed30 = ConvertFrom-StatementFile -Bytes ([System.IO.File]::ReadAllBytes($p30)) -FileName 'stmt.txt'
$ok = $parsed30.ok -and $parsed30.statement.operations.Count -eq 2
Assert-Case 'TC-30' 'Выписка TXT разбирается' $ok ("операций: " + $(if ($parsed30.ok) { $parsed30.statement.operations.Count } else { 0 }))

# ---------------- TC-31: дата дд.мм.гггг читается верно ----------------
$d31 = ConvertTo-DateOrNull '01.09.2026'
$ok = ($null -ne $d31) -and ($d31.ToString('yyyy-MM-dd') -eq '2026-09-01')
Assert-Case 'TC-31' 'Русская дата разбирается как дд.мм.гггг' $ok ("01.09.2026 -> " + $(if ($d31) { $d31.ToString('yyyy-MM-dd') } else { 'null' }))

# ---------------- TC-32: пустое поле файла не ломает проверку ----------------
# Так браузер отправляет форму, когда файл не выбран: filename="" и 0 байт.
$mp32 = '------BOUND' + "`r`n" + 'Content-Disposition: form-data; name="inn"' + "`r`n`r`n" + '3625017613' + "`r`n" +
        '------BOUND' + "`r`n" + 'Content-Disposition: form-data; name="statement"; filename=""' + "`r`n`r`n" + "`r`n" +
        '------BOUND--' + "`r`n"
$parsed32 = Read-MultipartForm -Bytes ([System.Text.Encoding]::GetEncoding(28591).GetBytes($mp32)) -ContentType 'multipart/form-data; boundary=----BOUND'
$ok = ($parsed32.fields['inn'] -eq '3625017613') -and ($null -eq $parsed32.file)
Assert-Case 'TC-32' 'Пустое поле файла не считается файлом' $ok ("inn=" + $parsed32.fields['inn'] + ", file=" + $(if ($null -eq $parsed32.file) { 'нет' } else { $parsed32.file.fileName }))

# ---------------- TC-33: PDF от другого генератора (reportlab/1С) ----------------
# Второй формат PDF: сжатие ASCII85+Flate, однобайтные коды в CMap,
# текст в скобках ( ... ) с восьмеричными escape, /Font ссылкой, y растёт вверх.
$p33 = "$script:AppRoot/demo/samples/vypiska_reportlab.pdf"
if (Test-Path -LiteralPath $p33) {
    $parsed33 = ConvertFrom-StatementFile -Bytes ([System.IO.File]::ReadAllBytes($p33)) -FileName 'vypiska_reportlab.pdf'
    $ok = $parsed33.ok -and $parsed33.statement.operations.Count -ge 2
    Assert-Case 'TC-33' 'PDF от reportlab/1С разбирается' $ok ("операций: " + $(if ($parsed33.ok) { $parsed33.statement.operations.Count } else { 0 }) + ", " + $parsed33.reason)
} else {
    Write-Host "[SKIP] TC-33 образец reportlab-PDF не найден" -ForegroundColor DarkYellow
}

# ---------------- TC-34: ЧЕККО — карточка организации в структуру платформы ----------------
# Синтетический ответ повторяет реальную структуру api.checko.ru/v2/company
# (снята зондом), сеть не используется.
$origChecko = ${function:Invoke-Checko}
function Invoke-Checko {
    param([Parameter(Mandatory)][string]$Method, [hashtable]$Params = @{})
    if ($Method -ne 'company') { return $null }
    return @{
        'ОГРН' = '1027700132195'; 'ИНН' = '7707083893'; 'КПП' = '773601001'
        'НаимСокр' = 'ООО "НЕВСКИЙ"'; 'НаимПолн' = 'ООО "НЕВСКИЙ" (полное)'
        'ДатаРег' = '1991-06-20'
        'Статус' = @{ 'Код' = '002'; 'Наим' = 'Не действует' }
        'ЮрАдрес' = @{ 'АдресРФ' = 'г. Санкт-Петербург, ул. Восстания, д. 18'; 'Недост' = $false; 'МассАдрес' = @('1027700057428') }
        'ОКВЭД' = @{ 'Код' = '64.19'; 'Наим' = 'Денежное посредничество прочее' }
        'УстКап' = @{ 'Сумма' = 10000 }
        'СЧР' = '5'
        'Руковод' = @( @{ 'ФИО' = 'Тыщенко Павел Батырбекович'; 'ИНН' = '781130470489'; 'Недост' = $false; 'МассРуковод' = $false; 'СвязРуковод' = @('1159102031230') } )
        'Учред' = @{ 'ФЛ' = @( @{ 'ФИО' = 'Греф Герман Оскарович'; 'ИНН' = '770303580308'; 'Доля' = @{ 'Процент' = 100 } } ); 'РосОрг' = @(); 'ИнОрг' = @() }
        'НедобПост' = $false; 'МассРуковод' = $false; 'МассУчред' = $false
        'ЕФРСБ' = @()
    }
}
$c34 = Get-CheckoCompanyCard -Inn '7707083893'
Set-Item -Path function:Invoke-Checko -Value $origChecko
$ok = ($null -ne $c34) -and ($c34.status -eq 'LIQUIDATED') -and ($c34.director.fio -eq 'Тыщенко Павел Батырбекович') -and (@($c34.founders).Count -eq 1) -and ($c34.founders[0].fio -eq 'Греф Герман Оскарович') -and ([double]$c34.founders[0].share -eq 100) -and ($c34.addressMass -eq 1) -and ($c34.massDirector -eq 2) -and ($c34.hasFedresurs -eq $true) -and ($c34.partial -eq $true)
Assert-Case 'TC-34' 'ЧЕККО: карточка организации маппится в структуру платформы' $ok ("статус=" + $c34.status + ", директор=" + $c34.director.fio + ", учредителей=" + @($c34.founders).Count + ", массаДиректор=" + $c34.massDirector)

# ---------------- TC-35: bank-checkup — банкротство и намерение должника ----------------
$company35 = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }; hasFedresurs = $false }
$reg35 = @{
    bankruptcy = @{ total = 1; items = @( @{ date = '2026-10-01'; title = 'Введено наблюдение'; caseNumber = 'А40-12345/2026' } ) }
    fedresurs = @{ total = 3; items = @(
        @{ date = '2026-12-30'; kindCode = 'CreditorIntentionGoToCourt'; title = 'Намерение кредитора обратиться в суд с заявлением о банкротстве'; publishedBySubject = $true },
        @{ date = '2026-12-29'; kindCode = 'DebtorIntentionGoToCourt'; title = 'Намерение должника обратиться в суд с заявлением о банкротстве'; publishedBySubject = $false }
    ) }
    legalCases = @{ total = 7; totalClaim = 1234567 }
    enforcements = @{ total = 2; totalDebt = 555000; items = @() }
}
$m35 = Merge-BankCheckupRegistry -Company $company35 -Registry $reg35
$ok = $m35.ok -and $company35.fedresurs.bankruptcy -and ($company35.fedresurs.caseNumber -eq 'А40-12345/2026') -and (-not $company35.fedresurs.intent) -and $company35.hasFedresurs -and ($m35.legalCases -eq 7) -and ($m35.enforcements -eq 2)
Assert-Case 'TC-35' 'bank-checkup: банкротство из реестра, намерение только должника' $ok ("банкротство=" + $company35.fedresurs.bankruptcy + ", намерение=" + $company35.fedresurs.intent + ", дело=" + $company35.fedresurs.caseNumber)

$company35b = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' } }
$reg35b = @{ fedresurs = @{ total = 1; items = @( @{ date = '2026-12-01'; kindCode = 'DebtorIntentionGoToCourt'; title = 'Намерение должника обратиться в суд с заявлением о банкротстве'; publishedBySubject = $true } ) } }
$m35b = Merge-BankCheckupRegistry -Company $company35b -Registry $reg35b
Assert-Case 'TC-35b' 'bank-checkup: намерение должника (publishedBySubject=true) зажигает IB-20' ($company35b.fedresurs.intent -eq $true) ("intent=" + $company35b.fedresurs.intent)

# ---------------- TC-36: маршрутизация дополнительных источников ----------------
# Ключ ЧЕККО включает ЧЕККО (ключ агрегатора не отключает его — основной контур
# в сборке не подключён); без ключа ЧЕККО источник выключен.
$origApiKey = ${function:Get-ApiKey}
function Get-ApiKey { param([string]$Name) if ($Name -eq 'checko') { return 'test-checko-key' } return '' }
$route1 = Test-UseCheckoForCompany
function Get-ApiKey { param([string]$Name) if ($Name -eq 'checko') { return 'test-checko-key' }; if ($Name -eq 'aggregator') { return 'test-agg-key' }; return '' }
$route2 = Test-UseCheckoForCompany
function Get-ApiKey { param([string]$Name) if ($Name -eq 'aggregator') { return 'test-agg-key' }; return '' }
$route3 = Test-UseCheckoForCompany
Set-Item -Path function:Get-ApiKey -Value $origApiKey
Assert-Case 'TC-36' 'Источник ЧЕККО работает при ключе ЧЕККО (ключ агрегатора не отключает его)' ($route1 -and $route2 -and (-not $route3)) ("ключ ЧЕККО=" + $route1 + ", ЧЕККО+агрегатор=" + $route2 + ", только агрегатор=" + $route3)

# ---------------- TC-37: дата рождения из шага «Уточнение данных» ----------------
# Синтетическая карточка: у руководителя (он же учредитель) нет даты рождения;
# передаём дату через Options['birthDates'] — лицо должно получить полную проверку.
$synth37 = @{
    inn = '7701234560'; ogrn = '1157746012345'; kpp = '770101001'
    name = 'ООО «Тест-Уточнение»'; shortName = 'Тест-Уточнение'
    status = 'ACTIVE'; statusText = 'Действующая'; registrationDate = '2015-03-17'
    address = 'г. Москва'; addressMass = 0; okved = '49.41'; okvedName = 'Перевозки'
    charterCapital = 10000; employees = 5
    director = @{ fio = 'Тестов Тест Тестович'; inn = '770100112233'; birthDate = ''; share = 0 }
    founders = @( @{ fio = 'Тестов Тест Тестович'; inn = '770100112233'; birthDate = ''; share = 100; type = 'person' } )
    invalidEntries = @(); liquidation = $false; massDirector = 1; massFounder = 0; phoneCount = 0
    financials = @{}
    tax = @{ burden = 0; industryBurden = 0; vatShare = 0; avgSalary = 0; industrySalary = 0; regime = ''; lastReportYear = 0 }
    fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
    partial = $true
}
$pre37 = @{ status = 'ok'; company = $synth37; reason = ''; mode = 'live' }
$r37 = Invoke-FullCheck -Inn '7701234560' -WithStatement $false -Options @{ preResolved = $pre37; birthDates = @{ 'INN:770100112233' = '1980-01-02' } }
$p37 = @($r37.verdict.persons) | Select-Object -First 1
$fact37 = @($r37.check.facts) | Where-Object { $_.code -eq 'P.BIRTHDATE' } | Select-Object -Last 1
$ok = ($null -ne $p37) -and ($p37.birthDate -eq '1980-01-02') -and ($p37.birthKnown -eq $true) -and ($p37.amlStatus -eq 'clear') -and ($null -ne $fact37) -and ($fact37.source -eq 'Указано пользователем')
Assert-Case 'TC-37' 'Дата рождения из формы «Уточнение данных» даёт полную проверку лица' $ok ("ДР=" + $p37.birthDate + ", aml=" + $p37.amlStatus + ", источник факта=" + $fact37.source)

# ---------------- TC-38: шаг «Уточнение данных» — список лиц организации ----------------
$comp38 = @{
    director = @{ fio = 'Добрынин Сергей Анатольевич'; inn = '366219106125'; birthDate = '' }
    founders = @(
        @{ fio = 'Неволько Евгений Владимирович'; inn = '362903728190'; birthDate = ''; type = 'person'; share = 100 },
        @{ fio = ''; inn = ''; birthDate = ''; type = 'legal'; name = 'ООО «Учредитель»'; innLegal = '7701004455'; share = 0 }
    )
}
$pl38 = Get-CompanyPersonsList -Company $comp38
$miss38 = @($pl38 | Where-Object { -not $_.birthKnown }).Count
$ok = (@($pl38).Count -eq 2) -and ($miss38 -eq 2) -and ($pl38[0].role -eq 'director') -and ($pl38[1].role -eq 'founder') -and ($pl38[0].key -eq 'INN:366219106125')
Assert-Case 'TC-38' 'Шаг уточнения: в списке лиц руководитель и учредители-физлица без дат рождения' $ok ("лиц=" + @($pl38).Count + ", без ДР=" + $miss38)

# ---------------- итог ----------------
Write-Host ""
Write-Host ("  " + ('-' * 70)) -ForegroundColor DarkGray
Write-Host ("  ИТОГО: пройдено {0} из {1}, провалено {2}" -f $script:Passed, ($script:Passed + $script:Failed), $script:Failed) -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Yellow' })
Write-Host ""

# сохранение протокола
$proto = @{
    generatedAt = (Get-UtcNowIso)
    passed      = $script:Passed
    failed      = $script:Failed
    results     = $script:Results
}
Write-JsonFile (Join-Path $script:AppRoot 'reports/protocol.json') $proto
Write-Host ("  Протокол: reports/protocol.json") -ForegroundColor DarkGray
Write-Host ""

exit $(if ($script:Failed -eq 0) { 0 } else { 1 })
