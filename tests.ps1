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
. (Join-Path $script:AppRoot 'lib/person_sources.ps1')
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
$needBlocks = @('Отчёт о проверке контрагента', 'Кто проверялся', 'Сработавшие индикаторы', 'Методика', 'Дисклеймер')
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

# ---------------- TC-39: кросс-проверка контрагентов — реальные данные и уровень риска ----------------
# Подменяем живой источник (Get-CounterpartyLiveInfo) — без выхода в сеть.
$orig39 = ${function:Get-CounterpartyLiveInfo}
function Get-CounterpartyLiveInfo {
    param([string]$Inn)
    if ($Inn -eq '7707083893') {
        return @{ found = $true; source = 'ЧЕККО'; inn = $Inn; name = 'ПАО СБЕРБАНК'; status = 'ACTIVE'; liquidation = $false; bankruptcy = $true; intent = $false; invalid = $false; addressMass = 0; massDirector = 0; massFounder = 0 }
    }
    if ($Inn -eq '7810981481') {
        return @{ found = $true; source = 'ЧЕККО'; inn = $Inn; name = 'ООО ТАЙМВЭБ.ТЕХ'; status = 'ACTIVE'; liquidation = $false; bankruptcy = $false; intent = $false; invalid = $false; addressMass = 0; massDirector = 0; massFounder = 0 }
    }
    if ($Inn -eq '7701234560') {
        return @{ found = $true; source = 'ЧЕККО'; inn = $Inn; name = 'ООО АДРЕС-МАСС'; status = 'ACTIVE'; liquidation = $false; bankruptcy = $false; intent = $false; invalid = $false; addressMass = 12; massDirector = 0; massFounder = 0 }
    }
    return $null
}
$st39 = @{ operations = @(
    @{ direction = 'out'; counterparty = 'ИВАНОВ ИВАН ИВАНОВИЧ'; counterpartyInn = ''; amount = 90000; purpose = 'выплата' },
    @{ direction = 'out'; counterparty = 'ПАО СБЕРБАНК'; counterpartyInn = '7707083893'; amount = 50000; purpose = 'оплата' },
    @{ direction = 'out'; counterparty = 'ООО "ТАЙМВЭБ.ТЕХ"'; counterpartyInn = '7810981481'; amount = 10000; purpose = 'оплата' },
    @{ direction = 'out'; counterparty = 'ООО "АДРЕС-МАСС"'; counterpartyInn = '7701234560'; amount = 7000; purpose = 'оплата' },
    @{ direction = 'out'; counterparty = 'ООО "ЛИКВИД"'; counterpartyInn = '7707083894'; amount = 5000; purpose = 'оплата' }
) }
$cc39 = Get-CounterpartyCrossCheck -Statement $st39 -Live
Set-Item -Path function:Get-CounterpartyLiveInfo -Value $orig39
$c39 = @{}
foreach ($x in @($cc39.outgoing)) { $c39[$x.name] = $x }
$r39fl = [string]$c39['ИВАНОВ ИВАН ИВАНОВИЧ'].riskText
$r39inv = [string]$c39['ООО "ЛИКВИД"'].riskText
$r39hi = [string]$c39['ПАО СБЕРБАНК'].riskText
$r39lo = [string]$c39['ООО "ТАЙМВЭБ.ТЕХ"'].riskText
$r39md = [string]$c39['ООО "АДРЕС-МАСС"'].riskText
$ok39a = ($c39['ИВАНОВ ИВАН ИВАНОВИЧ'].riskLevel -eq 'unknown') -and ($r39fl -eq 'Не проверялся: нет ИНН')
$ok39b = ($c39['ООО "ЛИКВИД"'].riskLevel -eq 'unknown') -and ($r39inv -eq 'Не проверялся: некорректный ИНН')
$ok39c = ($c39['ПАО СБЕРБАНК'].riskLevel -eq 'high') -and ($c39['ПАО СБЕРБАНК'].checked -eq $true) -and ($r39hi -match 'Высокий риск') -and ($r39hi -match 'банкротство')
$ok39d = ($c39['ООО "ТАЙМВЭБ.ТЕХ"'].riskLevel -eq 'low') -and ($c39['ООО "ТАЙМВЭБ.ТЕХ"'].riskScore -eq 0) -and ($r39lo -match 'Низкий риск')
$ok39e = ($c39['ООО "АДРЕС-МАСС"'].riskLevel -eq 'medium') -and ($r39md -match 'Средний риск') -and ($r39md -match 'массовый адрес')
$ok39f = (@($cc39.incoming).Count -eq 0)
Assert-Case 'TC-39' 'Кросс-проверка: реальный источник, уровни риска и «не проверялся» без ИНН' ($ok39a -and $ok39b -and $ok39c -and $ok39d -and $ok39e -and $ok39f) ("высокий=" + $r39hi + " | низкий=" + $r39lo + " | физлицо=" + $r39fl)

# ---------------- TC-40: кросс-проверка без Live не обращается к сети ----------------
$cc40 = Get-CounterpartyCrossCheck -Statement $st39
$all40 = $true
foreach ($x in (@($cc40.outgoing) + @($cc40.incoming))) { if ($x.checked -ne $false -or $x.riskLevel -ne 'unknown') { $all40 = $false } }
$s40 = @($cc40.outgoing | Where-Object { $_.inn -eq '7707083893' })
$ok40 = $all40 -and (@($s40).Count -eq 1) -and ($s40[0].riskText -eq 'Не проверялся: нет данных источника')
Assert-Case 'TC-40' 'Кросс-проверка без Live: ИНН-контрагенты «не проверялся: нет данных источника»' $ok40 ("записей=" + @($cc40.outgoing).Count + ", без сети=" + $all40)

# ---------------- TC-41: возможные бенефициары определяются из учредителей ----------------
# Учредитель-физлицо с долей 100% — кандидат; учредитель-юрлицо игнорируется;
# руководитель сам по себе (без доли) кандидатом не считается.
$comp41 = @{
    directorFio = 'Добрынин Сергей Анатольевич'; massDirector = 2
    founders = @(
        @{ type = 'person'; fio = 'Неволько Евгений Владимирович'; inn = '362903728190'; share = 100 },
        @{ type = 'legal'; name = 'ООО "Учредитель"'; innLegal = '7701004455'; share = 0 }
    )
}
$b41 = @(Find-Beneficiaries -Statement $null -Company $comp41)
$ok41a = (@($b41).Count -eq 1) -and ($b41[0].name -eq 'Неволько Евгений Владимирович') -and ($b41[0].inn -eq '362903728190') -and ([double]$b41[0].share -eq 100) -and ([string]$b41[0].reason -match 'учредитель') -and ([string]$b41[0].reason -match '100%')
$comp41dir = @{ directorFio = 'Иванов Иван Иванович'; massDirector = 3; founders = @() }
$b41dir = @(Find-Beneficiaries -Statement $null -Company $comp41dir)
$ok41b = (@($b41dir).Count -eq 0)
$comp41sort = @{ founders = @(
    @{ type = 'person'; fio = 'Второй Учредитель'; inn = ''; share = 40 },
    @{ type = 'person'; fio = 'Первый Учредитель'; inn = ''; share = 60 }
) }
$b41s = @(Find-Beneficiaries -Statement $null -Company $comp41sort)
$ok41c = (@($b41s).Count -eq 2) -and ($b41s[0].name -eq 'Первый Учредитель') -and ([double]$b41s[1].share -eq 40)
$ok41 = $ok41a -and $ok41b -and $ok41c
$detail41 = ''
if (@($b41).Count -gt 0) { $detail41 = [string]$b41[0].name + ' ' + [string]$b41[0].inn + ' — ' + [string]$b41[0].reason }
Assert-Case 'TC-41' 'Бенефициары: учредители-физлица из карточки (доля, ИНН), руководитель не кандидат' $ok41 ("кандидаты=" + @($b41).Count + ", " + $detail41 + "; порядок=" + (@($b41s | ForEach-Object { $_.name }) -join ' > '))

# ---------------- TC-42: журнал — автоочистка записей старше 3 дней ----------------
# Работаем во временной папке данных, реальный журнал не затрагивается.
$origDataDir42 = $script:DataDir
$origCache42 = $script:ChecksCache
$tmp42 = Join-Path $env:TEMP ('antirisk_tc42_' + [guid]::NewGuid().ToString('N'))
$script:DataDir = $tmp42
$script:ChecksCache = $null
Initialize-Store
$days42 = Get-JournalRetentionDays
$cFresh42 = New-Check -Inn '7701234560'
$cOld42 = New-Check -Inn '7701234560'
$cOld42.startedAt = (Get-Date).ToUniversalTime().AddDays(-4).ToString('yyyy-MM-ddTHH:mm:ssZ')
Save-Check $cOld42
$removed42 = Remove-OldChecks
$left42 = @((Get-Checks).items)
$leftIds42 = @($left42 | ForEach-Object { [string]$_.checkId })
$ok42a = ($removed42 -eq 1) -and ($left42.Count -eq 1) -and ($leftIds42[0] -eq $cFresh42.checkId)
# автоочистка срабатывает и сама — при создании новой проверки (New-Check)
$cOld42b = New-Check -Inn '7701234560'
$cOld42b.startedAt = (Get-Date).ToUniversalTime().AddDays(-4).ToString('yyyy-MM-ddTHH:mm:ssZ')
Save-Check $cOld42b
$cNew42 = New-Check -Inn '7701234560'
$left42b = @((Get-Checks).items)
$leftIds42b = @($left42b | ForEach-Object { [string]$_.checkId })
$ok42b = ($left42b.Count -eq 2) -and ($leftIds42b -notcontains $cOld42b.checkId) -and ($leftIds42b -contains $cNew42.checkId)
$ok42 = ($days42 -eq 3) -and $ok42a -and $ok42b
Assert-Case 'TC-42' 'Журнал: автоочистка удаляет записи старше 3 дней (явно и при новой проверке)' $ok42 ("срок=" + $days42 + " дн., удалено=" + $removed42 + ", осталось=" + $left42.Count + ", после New-Check=" + $left42b.Count)

# ---------------- TC-43: срок хранения из настроек storage.journalDays ----------------
$base43 = @((Get-Checks).items).Count
$s43 = Get-Settings
$s43['storage'] = @{ journalDays = 10 }
Save-Settings $s43
$cOld43 = New-Check -Inn '7712345671'
$cOld43.startedAt = (Get-Date).ToUniversalTime().AddDays(-5).ToString('yyyy-MM-ddTHH:mm:ssZ')
Save-Check $cOld43
$days43 = Get-JournalRetentionDays
$removed43a = Remove-OldChecks
$left43a = @((Get-Checks).items).Count
$removed43b = Remove-OldChecks -Days 3
$left43b = @((Get-Checks).items).Count
$ok43 = ($days43 -eq 10) -and ($removed43a -eq 0) -and ($left43a -eq ($base43 + 1)) -and ($removed43b -eq 1) -and ($left43b -eq $base43)
Assert-Case 'TC-43' 'Журнал: срок хранения берётся из storage.journalDays' $ok43 ("срок=" + $days43 + ", при 10 дн. удалено=" + $removed43a + ", при 3 дн. удалено=" + $removed43b)

# ---------------- TC-44: кнопка «Очистить журнал» — Clear-Checks ----------------
$cleared44 = Clear-Checks
$left44 = @((Get-Checks).items).Count
$cleared44b = Clear-Checks
$raw44 = [System.IO.File]::ReadAllText((Join-Path $tmp42 'checks.json'), [System.Text.Encoding]::UTF8)
$json44 = $raw44 | ConvertFrom-Json
$fileItems44 = 0
if ($null -ne $json44.items) { $fileItems44 = @($json44.items).Count }
$ok44 = ($cleared44 -eq $base43) -and ($left44 -eq 0) -and ($cleared44b -eq 0) -and ($fileItems44 -eq 0)
Assert-Case 'TC-44' 'Журнал: полная очистка (Clear-Checks) удаляет все записи из памяти и файла' $ok44 ("удалено=" + $cleared44 + ", осталось=" + $left44 + ", в файле=" + $fileItems44)

# вернуть реальную папку данных
$script:DataDir = $origDataDir42
$script:ChecksCache = $origCache42
try { Remove-Item -LiteralPath $tmp42 -Recurse -Force } catch { }

# ---------------- TC-45: кросс-проверка — ТОП-5 поступлений и ТОП-5 списаний ----------------
$ops45 = @()
$i45 = 1
foreach ($amt in @(700, 100, 500, 300, 900, 200, 400)) {
    $ops45 += @{ direction = 'in'; counterparty = ('ПЛАТЕЛЬЩИК ' + $i45); counterpartyInn = ''; amount = $amt; purpose = 'оплата' }
    $ops45 += @{ direction = 'out'; counterparty = ('ПОЛУЧАТЕЛЬ ' + $i45); counterpartyInn = ''; amount = ($amt * 10); purpose = 'оплата' }
    $i45++
}
$st45 = @{ operations = $ops45 }
$cc45 = Get-CounterpartyCrossCheck -Statement $st45
$in45 = @($cc45.incoming)
$out45 = @($cc45.outgoing)
$inAmts45 = @($in45 | ForEach-Object { [double]$_.amount })
$outAmts45 = @($out45 | ForEach-Object { [double]$_.amount })
$inDesc45 = $true; $outDesc45 = $true
for ($k = 1; $k -lt $inAmts45.Count; $k++) { if ($inAmts45[$k] -gt $inAmts45[$k - 1]) { $inDesc45 = $false } }
for ($k = 1; $k -lt $outAmts45.Count; $k++) { if ($outAmts45[$k] -gt $outAmts45[$k - 1]) { $outDesc45 = $false } }
$inNames45 = @($in45 | ForEach-Object { $_.name })
$ok45 = ($in45.Count -eq 5) -and ($out45.Count -eq 5) -and $inDesc45 -and $outDesc45 -and ($in45[0].name -eq 'ПЛАТЕЛЬЩИК 5') -and ($in45[4].name -eq 'ПЛАТЕЛЬЩИК 4') -and ($out45[0].name -eq 'ПОЛУЧАТЕЛЬ 5') -and ($outAmts45[0] -eq 9000) -and ($inNames45 -notcontains 'ПЛАТЕЛЬЩИК 2') -and ($inNames45 -notcontains 'ПЛАТЕЛЬЩИК 6')
Assert-Case 'TC-45' 'Кросс-проверка: ТОП-5 поступлений и ТОП-5 списаний, сортировка по сумме' $ok45 ("поступления: " + (($in45 | ForEach-Object { $_.name + '=' + $_.amount }) -join '; ') + " | списания: " + (($out45 | ForEach-Object { $_.name + '=' + $_.amount }) -join '; '))

# ---------------- TC-46: очищенная выручка — помесячная разбивка ----------------
$st46 = @{ dateFrom = '2026-01-01'; dateTo = '2026-02-28'; operations = @(
    @{ date = '2026-01-10'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 1000; purpose = 'оплата по договору' },
    @{ date = '2026-01-15'; direction = 'in'; counterparty = 'ПАО "БАНК"'; amount = 5000; purpose = 'кредит по договору' },
    @{ date = '2026-02-05'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 2000; purpose = 'оплата по договору' },
    @{ date = '2026-02-20'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 300; purpose = 'возврат оплаты' },
    @{ date = '2026-02-10'; direction = 'out'; counterparty = 'ООО "ПОСТАВЩИК"'; amount = 500; purpose = 'оплата по договору' }
) }
$m46 = Get-StatementMetrics -Statement $st46
$cr46 = Get-CleanRevenue -Statement $st46 -Metrics $m46
$monIn46 = @($cr46.monthlyIn)
$monEx46 = @($cr46.monthlyExcluded)
$ok46 = ($monIn46.Count -eq 2) -and ($monIn46[0].month -eq '2026-01') -and ($monIn46[1].month -eq '2026-02') -and ([double]$monIn46[0].sum -eq 1000) -and ([int]$monIn46[0].ops -eq 1) -and ([double]$monIn46[1].sum -eq 2000) -and ([int]$monIn46[1].ops -eq 1) -and ($monEx46.Count -eq 2) -and ($monEx46[0].month -eq '2026-01') -and ([double]$monEx46[0].sum -eq 5000) -and ([int]$monEx46[0].ops -eq 1) -and ($monEx46[1].month -eq '2026-02') -and ([double]$monEx46[1].sum -eq 300) -and ([int]$monEx46[1].ops -eq 1) -and ([double]$cr46.cleanRevenue -eq 3000) -and ([double]$cr46.gross -eq 3000) -and ([double]$cr46.vat -eq 0) -and ([double]$cr46.deductionsSum -eq 0)
Assert-Case 'TC-46' 'Очищенная выручка по месяцам (методика анализатора): янв 1000 / фев 2000, итог 3000; исключено янв 5000 / фев 300' $ok46 ("выручка: " + (($monIn46 | ForEach-Object { $_.month + ': ' + $_.sum + ' (' + $_.ops + ')' }) -join ' | ') + "; исключено: " + (($monEx46 | ForEach-Object { $_.month + ': ' + $_.sum + ' (' + $_.ops + ')' }) -join ' | '))

# ---------------- TC-47: быстрые списания на большой выписке — точность и скорость ----------------
# 1800 поступлений 01.03.2026 и 200 на 01.06.2026 (по 100), 2000 списаний 02.03.2026 (по 100).
# В окне 2 дня у поступлений 01.03 — все списания, у поступлений 01.06 — ноль.
# Ожидается fastShare = (1800 × 100) / 200000 = 0.9; старый двойной цикл здесь считался минутами.
$ops47 = New-Object System.Collections.ArrayList
for ($k = 0; $k -lt 1800; $k++) { [void]$ops47.Add(@{ date = '2026-03-01'; direction = 'in'; counterparty = 'ООО "П"'; amount = 100; purpose = 'оплата' }) }
for ($k = 0; $k -lt 200; $k++) { [void]$ops47.Add(@{ date = '2026-06-01'; direction = 'in'; counterparty = 'ООО "П"'; amount = 100; purpose = 'оплата' }) }
for ($k = 0; $k -lt 2000; $k++) { [void]$ops47.Add(@{ date = '2026-03-02'; direction = 'out'; counterparty = 'ООО "К"'; amount = 100; purpose = 'оплата' }) }
$st47 = @{ dateFrom = '2026-03-01'; dateTo = '2026-06-30'; operations = @($ops47) }
$sw47 = [System.Diagnostics.Stopwatch]::StartNew()
$m47 = Get-StatementMetrics -Statement $st47
$sw47.Stop()
$ok47 = ([math]::Abs([double]$m47.fastShare - 0.9) -lt 0.001) -and ($sw47.Elapsed.TotalSeconds -lt 15)
Assert-Case 'TC-47' 'Быстрые списания на 4000 операций: fastShare=0,9 и менее 15 с' $ok47 ("fastShare=" + $m47.fastShare + ", время=" + [math]::Round($sw47.Elapsed.TotalSeconds, 2) + " с")

# ---------------- TC-48: связанные компании (группа) извлекаются из карточки ЧЕККО ----------------
# Синтетическая карточка ЧЕККО: связи руководителя и учредителей (перечни ОГРН),
# учредитель-юрлицо; собственная организация (ОГРН 1157746012345) не попадает в список.
$origInvokeChecko48 = ${function:Invoke-Checko}
$script:synthCard48 = @{
    'ИНН' = '7701234560'; 'ОГРН' = '1157746012345'
    'НаимПолн' = 'ООО "Тест Групп"'; 'НаимСокр' = 'Тест Групп'
    'Статус' = @{ 'Наим' = 'Действует'; 'Код' = '001' }
    'ЮрАдрес' = @{ 'АдресРФ' = 'г. Москва'; 'Недост' = $false; 'МассАдрес' = $false }
    'ОКВЭД' = @{ 'Код' = '49.41'; 'Наим' = 'Перевозки' }
    'УстКап' = @{ 'Сумма' = 10000 }
    'СЧР' = 5
    'Руковод' = @(
        @{ 'ФИО' = 'Иванов Иван Иванович'; 'ИНН' = '770100112233'; 'Недост' = $false; 'МассРуковод' = $false; 'СвязРуковод' = @('1027700132195'); 'СвязУчред' = @('1027700132195') }
    )
    'Учред' = @{
        'ФЛ' = @(
            @{ 'ФИО' = 'Петров Пётр Петрович'; 'ИНН' = '770100112244'; 'Недост' = $false; 'Доля' = @{ 'Процент' = 75.0 }; 'СвязУчред' = @('1027700000001', '1157746012345'); 'СвязРуковод' = @('1027700000003') }
        )
        'РосОрг' = @(
            @{ 'НаимСокр' = 'ООО "Холдинг"'; 'ИНН' = '7707083893'; 'ОГРН' = '1027700000001'; 'Доля' = @{ 'Процент' = 25.0 } }
        )
        'ИнОрг' = @()
    }
}
function Invoke-Checko { param([Parameter(Mandatory)][string]$Method, [hashtable]$Params = @{}) return $script:synthCard48 }
$card48 = Get-CheckoCompanyCard -Inn '7701234560'
Set-Item -Path function:Invoke-Checko -Value $origInvokeChecko48
$lo48 = @($card48.linkedOrgs)
$lo48map = @{}
foreach ($o in $lo48) { if ($null -ne $o) { $lo48map[[string]$o.ogrn] = $o } }
$o1 = $lo48map['1027700132195']; $o2 = $lo48map['1027700000001']; $o3 = $lo48map['1027700000003']
$ok48 = ($lo48.Count -eq 3) -and (-not $lo48map.ContainsKey('1157746012345')) -and ($null -ne $o1) -and (@($o1.relations).Count -eq 2) -and (@($o1.relations) -contains 'руководитель — Иванов Иван Иванович') -and (@($o1.relations) -contains 'учредитель — Иванов Иван Иванович') -and ($null -ne $o2) -and ($o2.name -eq 'ООО "Холдинг"') -and ($o2.inn -eq '7707083893') -and (@($o2.relations).Count -eq 2) -and (@($o2.relations | Where-Object { $_ -like '*учредитель (юрлицо)*' }).Count -eq 1) -and ($null -ne $o3) -and (@($o3.relations) -contains 'руководитель — Петров Пётр Петрович')
$rel48 = ''
foreach ($o in $lo48) { if ($null -ne $o) { $rel48 += [string]$o.ogrn + '[' + (@($o.relations) -join '; ') + '] ' } }
Assert-Case 'TC-48' 'Связанные компании: связи руководителя/учредителей из карточки, без своей организации' $ok48 ("записей=" + $lo48.Count + ": " + $rel48)

# ---------------- TC-49: блок «Связанные компании (группа)» — статусы по ОГРН ----------------
$origGroupLive49 = ${function:Get-CompanyLiveInfoByOgrn}
function Get-CompanyLiveInfoByOgrn {
    param([string]$Ogrn)
    if ($Ogrn -eq '1027700132195') { return @{ found = $true; source = 'ЧЕККО'; inn = '7707083893'; name = 'ООО "РУСАВТО"'; status = 'LIQUIDATED'; liquidation = $true; bankruptcy = $false; intent = $false; invalid = $false; addressMass = 0; massDirector = 0; massFounder = 0 } }
    if ($Ogrn -eq '1027700000001') { return @{ found = $true; source = 'ЧЕККО'; inn = '7701234560'; name = 'ООО "ХОЛДИНГ"'; status = 'ACTIVE'; liquidation = $false; bankruptcy = $false; intent = $false; invalid = $true; addressMass = 0; massDirector = 0; massFounder = 0 } }
    return $null
}
$comp49 = @{ linkedOrgs = @(
    @{ ogrn = '1027700132195'; inn = ''; name = ''; relations = @('руководитель — Иванов Иван Иванович') },
    @{ ogrn = '1027700000001'; inn = ''; name = ''; relations = @('учредитель — Петров Пётр Петрович') },
    @{ ogrn = '1027700000003'; inn = ''; name = 'ООО "БЕЗ СВЯЗИ"'; relations = @('руководитель — Петров Пётр Петрович') }
) }
$grp49 = @(Get-GroupCompanies -Company $comp49 -Live)
$grp49off = @(Get-GroupCompanies -Company $comp49)
Set-Item -Path function:Get-CompanyLiveInfoByOgrn -Value $origGroupLive49
$ok49 = ($grp49.Count -eq 3) -and ($grp49[0].name -eq 'ООО "РУСАВТО"') -and ($grp49[0].inn -eq '7707083893') -and ($grp49[0].statusText -eq 'прекратила деятельность') -and ($grp49[0].checked -eq $true) -and ($grp49[1].statusText -eq 'действующая; недостоверные сведения ЕГРЮЛ') -and ($grp49[1].checked -eq $true) -and ($grp49[2].checked -eq $false) -and ($grp49[2].statusText -eq 'нет данных источника') -and ($grp49[2].name -eq 'ООО "БЕЗ СВЯЗИ"') -and (@($grp49off | Where-Object { $_.checked }).Count -eq 0) -and ($grp49off[0].statusText -eq 'не проверялся')
Assert-Case 'TC-49' 'Связанные компании: статусы по ОГРН (прекратила/действующая/недостоверные), без Live — не проверялся' $ok49 ("1: " + $grp49[0].name + ' — ' + $grp49[0].statusText + ' | 2: ' + $grp49[1].name + ' — ' + $grp49[1].statusText + ' | 3: ' + $grp49[2].statusText)

# ---------------- TC-50: арбитражные дела (bank-checkup) → IB-25 ----------------
# Синтетический реестр bank-checkup: 3 дела (2 ответчик, 1 истец). Проверяем разбор
# по ролям и срабатывание компанейского индикатора IB-25; без дел-ответчика — clean,
# без данных legalCases — notChecked.
$reg50 = @{ legalCases = @{ total = 3; totalClaim = 1722975; items = @(
    @{ number = 'А14-8835/2026'; date = '2026-05-25'; court = 'АС Воронежской области'; role = 'defendant'; claim = 1548600; active = $true; outcome = 'Дело рассматривается'; url = 'https://kad.arbitr.ru/Card/x' },
    @{ number = 'А53-15734/2025'; date = '2025-05-07'; court = 'АС Ростовской области'; role = 'defendant'; claim = 124375; active = $false; outcome = 'Требования удовлетворены'; url = '' },
    @{ number = 'А14-134/2023'; date = '2023-01-09'; court = 'АС Воронежской области'; role = 'plaintiff'; claim = 50000; active = $false; outcome = 'Отказано'; url = '' }
) } }
$comp50 = ConvertTo-HashtableDeep (Get-DemoCompany '7701234560')
$bc50 = Merge-BankCheckupRegistry -Company $comp50 -Registry $reg50
$arb50 = $comp50['legalCases']
$avail50 = Get-SourceAvailability
$ib25 = @(Get-LeIndicators -Company $comp50 -Avail $avail50 | Where-Object { $_.code -eq 'IB-25' })

$reg50b = @{ legalCases = @{ total = 1; totalClaim = 50000; items = @(
    @{ number = 'А14-134/2023'; date = '2023-01-09'; court = 'АС Воронежской области'; role = 'plaintiff'; claim = 50000; active = $false; outcome = 'Отказано'; url = '' }
) } }
$comp50b = ConvertTo-HashtableDeep (Get-DemoCompany '7701234560')
$bc50b = Merge-BankCheckupRegistry -Company $comp50b -Registry $reg50b
$ib25b = @(Get-LeIndicators -Company $comp50b -Avail $avail50 | Where-Object { $_.code -eq 'IB-25' })

$comp50c = ConvertTo-HashtableDeep (Get-DemoCompany '7701234560')
$bc50c = Merge-BankCheckupRegistry -Company $comp50c -Registry @{ }
$ib25c = @(Get-LeIndicators -Company $comp50c -Avail $avail50 | Where-Object { $_.code -eq 'IB-25' })

$ok50 = ($bc50.legalCases -eq 3) -and ([bool]$arb50.checked -eq $true) -and ([int]$arb50.defendantCount -eq 2) -and ([double]$arb50.defendantSum -eq 1672975) -and ([int]$arb50.defendantActive -eq 1) -and ([int]$arb50.plaintiffCount -eq 1) -and (@($arb50.items).Count -eq 3) -and ($ib25.Count -eq 1) -and ($ib25[0].status -eq 'fired') -and ([string]$ib25[0].fact -match 'ответчика: 2') -and ($ib25b.Count -eq 1) -and ($ib25b[0].status -eq 'clean') -and ($ib25c.Count -eq 1) -and ($ib25c[0].status -eq 'notChecked')
Assert-Case 'TC-50' 'Арбитраж bank-checkup: разбор ролей (ответчик/истец) и IB-25 (fired/clean/notChecked)' $ok50 ("ответчик: дел=" + [int]$arb50.defendantCount + ", сумма=" + [double]$arb50.defendantSum + ", активных=" + [int]$arb50.defendantActive + "; IB-25=" + $ib25[0].status + " — " + [string]$ib25[0].fact + " | без ответчика=" + $ib25b[0].status + " | без данных=" + $ib25c[0].status)

# ---------------- TC-51: IP-08 физлица — данные о судах или «не проверено» ----------------
$ip08f = Get-PersonCourtIndicator -DemoPerson @{ courts = @{ count = 2; amount = 500000 } }
$ip08c = Get-PersonCourtIndicator -DemoPerson @{ courts = @{ count = 0; amount = 0 } }
$ip08n = Get-PersonCourtIndicator -DemoPerson $null
$ok51 = ($ip08f.status -eq 'fired') -and ([string]$ip08f.fact -match 'ответчика: 2') -and ($ip08c.status -eq 'clean') -and ($ip08n.status -eq 'notChecked')
Assert-Case 'TC-51' 'IP-08 физлица: суды из данных, без данных — «не проверено» (а не «споров не выявлено»)' $ok51 ("с судами=" + $ip08f.status + " (" + [string]$ip08f.fact + ") | без судов=" + $ip08c.status + " | нет данных=" + $ip08n.status)

# ---------------- TC-52: очищенная выручка — эталонные правила анализатора ----------------
# Перенесённые из ANTIRISK-BANK (ba-core.js, 2.3.10) правила: категории операций,
# вычет НДС из назначения, возвраты/бонусы покупателям, техоперации и прочие доходы.
$cat52 = @(
    @{ p = 'Оплата по договору поставки № 350 за товар'; want = 'goods' },
    @{ p = 'Зачисление средств по операциям эквайринга'; want = 'ekvairing' },
    @{ p = 'Внесение наличных денежных средств'; want = 'cash' },
    @{ p = 'Налог на прибыль'; want = 'taxes' },
    @{ p = 'Комиссия за обслуживание счёта'; want = 'bank' },
    @{ p = 'Перевод собственных средств между счетами'; want = 'transfers' },
    @{ p = 'Заработная плата сотрудникам'; want = 'salary' },
    @{ p = 'Аренда помещения по договору'; want = 'goods' },
    @{ p = 'Удержан штраф по договору'; want = 'goods' },
    @{ p = 'Прочие поступления'; want = 'other' }
)
$catOk52 = $true
$catBad52 = @()
foreach ($c in $cat52) {
    $got = Get-BankOpCategory $c.p
    if ($got -ne $c.want) { $catOk52 = $false; $catBad52 += ($c.p + ': ' + $got + ' (ждали ' + $c.want + ')') }
}
$vatOk52 = ([double](Get-PurposeVatAmount 'Оплата по договору за товар, в том числе НДС 20% — 100 000,00') -eq 100000) -and ([double](Get-PurposeVatAmount 'В т.ч. НДС (5%) 49 928,91') -eq 49928.91) -and ([double](Get-PurposeVatAmount 'Оплата по договору без НДС') -eq 0)
$fltOk52 = (Test-CleanedTechOperation 'Возврат оплаты покупателю') -and (-not (Test-CleanedTechOperation 'Оплата по договору за товар')) -and (Test-OtherIncome 'Штраф за нарушение условий договора') -and (-not (Test-OtherIncome 'Удержан штраф по договору')) -and (Test-BuyerRefund 'Возврат оплаты покупателю') -and (-not (Test-BuyerRefund 'Возврат займа')) -and (Test-BuyerBonus 'Выплата премии покупателю за объём') -and (-not (Test-BuyerBonus 'Заработная плата сотрудникам'))

$st52 = @{ dateFrom = '2026-01-01'; dateTo = '2026-02-28'; operations = @(
    @{ date = '2026-01-10'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 1000; purpose = 'оплата по договору' },
    @{ date = '2026-01-15'; direction = 'in'; counterparty = 'ПАО "БАНК"'; amount = 5000; purpose = 'кредит по договору' },
    @{ date = '2026-02-05'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 2000; purpose = 'оплата по договору' },
    @{ date = '2026-02-20'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 300; purpose = 'возврат оплаты' },
    @{ date = '2026-02-10'; direction = 'out'; counterparty = 'ООО "ПОСТАВЩИК"'; amount = 500; purpose = 'оплата по договору' },
    @{ date = '2026-02-12'; direction = 'in'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 12000; purpose = 'оплата по договору, в том числе НДС 20% — 2 000,00' },
    @{ date = '2026-02-15'; direction = 'out'; counterparty = 'ООО "ЗАКАЗЧИК"'; amount = 250; purpose = 'возврат оплаты покупателю' }
) }
$cr52 = Get-CleanRevenue -Statement $st52 -Metrics (Get-StatementMetrics -Statement $st52)
$calcOk52 = ([double]$cr52.sumIn -eq 20300) -and ([double]$cr52.gross -eq 15000) -and ([double]$cr52.vat -eq 2000) -and ([double]$cr52.deductionsSum -eq 250) -and ([double]$cr52.cleanRevenue -eq 12750) -and ([int]$cr52.inOpsCount -eq 3) -and ([double]$cr52.excluded -eq 5300) -and (@($cr52.monthlyIn).Count -eq 2) -and ([double]$cr52.monthlyIn[0].sum -eq 1000) -and ([double]$cr52.monthlyIn[1].sum -eq 12000) -and ([int]$cr52.monthlyIn[1].ops -eq 2)
$ok52 = $catOk52 -and $vatOk52 -and $fltOk52 -and $calcOk52
Assert-Case 'TC-52' 'Очищенная выручка (методика анализатора): категории, НДС, возвраты/бонусы, техоперации' $ok52 ("категории=" + $catOk52 + ", НДС=" + $vatOk52 + ", фильтры=" + $fltOk52 + ", расчёт=" + $calcOk52 + " (gross=" + $cr52.gross + ", vat=" + $cr52.vat + ", ded=" + $cr52.deductionsSum + ", clean=" + $cr52.cleanRevenue + ")" + $(if ($catBad52.Count) { '; ошибки: ' + ($catBad52 -join '; ') } else { '' }))

# ---------------- TC-53: ФССП — исполнительные производства из bank-checkup и прокрутка таблиц ----------------
$company53 = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' } }
$reg53 = @{ enforcements = @{ total = 2; totalDebt = 125000.5; remainingDebt = 95000.25; items = @(
    @{ number = '416818/26/36060-ИП'; date = '2026-10-19'; department = 'ОСП по ВАШ'; subject = 'Штраф ГИБДД'; debt = 50000.25; remaining = 20000; document = 'Акт по делу об административном правонарушении 18810523260721711425 2026-07-21' },
    @{ number = '93280/26/36060-ИП'; date = '2026-03-19'; department = 'ОСП по ВАШ'; subject = 'Исполнительский сбор'; debt = 75000.25; remaining = 75000.25; document = 'Постановление судебного пристава-исполнителя' }
) } }
$m53 = Merge-BankCheckupRegistry -Company $company53 -Registry $reg53
$e53 = $company53['enforcements']
$ok53 = ($m53.enforcements -eq 2) -and ($e53.checked -eq $true) -and ($e53.total -eq 2) -and (@($e53.items).Count -eq 2) -and ($e53.items[0].number -eq '416818/26/36060-ИП') -and ($e53.items[0].department -eq 'ОСП по ВАШ') -and ($e53.items[0].subject -eq 'Штраф ГИБДД') -and ([double]$e53.totalDebt -eq 125000.5) -and ([double]$e53.remainingDebt -eq 95000.25) -and ([string]$e53.items[0].document -match 'Акт по делу') -and ([string]$e53.items[0].status -eq '') -and ([string]$e53.items[0].stopDate -eq '')
$company53b = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' } }
$m53b = Merge-BankCheckupRegistry -Company $company53b -Registry @{ fedresurs = @{ items = @() } }
$ok53b = ($m53b.enforcements -eq 0) -and (-not [bool]$company53b['enforcements'].checked)
$css53 = ''
try { . (Join-Path $script:AppRoot 'web/ui.ps1'); $css53 = Get-Css } catch { $css53 = '' }
$ok53css = ($css53 -match '\.table-scroll\{max-height:340px;overflow-y:auto') -and ($css53 -match '\.table-scroll tr th\{position:sticky;top:0') -and ($css53 -match '\.table-scroll\.fssp\{max-height:220px\}')
Assert-Case 'TC-53' 'ФССП: исполнительные производства из bank-checkup в subject.enforcements; прокрутка таблиц в CSS' ($ok53 -and $ok53b -and $ok53css) ("производств=" + @($e53.items).Count + ", предмет='" + $e53.items[0].subject + "', долг=" + $e53.totalDebt + ", без данных checked=" + $company53b['enforcements'].checked + ", CSS-прокрутка=" + $ok53css)

# ---------------- TC-54: агрегатор API-ASSIST — разбор арбитража, ФССП, ЕФРСБ (mock) ----------------
$script:OrigApiAssistGet = ${function:Invoke-ApiAssistGet}
function Invoke-ApiAssistGet {
    param([string]$Path, [hashtable]$Query = @{}, [int]$TimeoutSec = 40)
    if ($Path -eq '/parser/arbitr_api/search') {
        return @{ Success = 1; PagesCount = 1; Cases = @(
            @{ CaseId = 'id-1'; CaseNumber = 'А14-8835/2026'; CaseType = 'Г'; Court = 'АС Воронежской области'; StartDate = '2026-05-25';
               Plaintiffs = @(@{ Name = 'ООО "Большевик"'; Inn = '3631006391' }); Respondents = @(@{ Name = 'ООО "ДТП Онлайн"'; Inn = '3625017613' }) },
            @{ CaseId = 'id-2'; CaseNumber = 'А14-134/2023'; CaseType = 'Г'; Court = 'АС Воронежской области'; StartDate = '2023-01-09';
               Plaintiffs = @(@{ Name = 'ООО "ДТП Онлайн"'; Inn = '3625017613' }); Respondents = @(@{ Name = 'АО "МАКС"'; Inn = '7702019182' }) }
        ) }
    }
    if ($Path -eq '/parser/arbitr_api/details_by_number') {
        if ($Query['CaseNumber'] -eq 'А14-8835/2026') {
            return @{ Success = 1; Cases = @(@{ CaseNumber = 'А14-8835/2026'; State = 'Рассматривается в первой инстанции'; Finished = $false; CaseInstances = @(@{ InstanceEvents = @(
                @{ Date = '2026-06-01'; EventTypeName = 'Определение'; ClaimSum = 0 },
                @{ Date = '2026-05-25'; EventTypeName = 'Заявление'; EventContentTypeName = 'Исковое заявление'; ClaimSum = 1548600 }
            ) }) }) }
        }
        return @{ Success = 1; Cases = @(@{ CaseNumber = 'А14-134/2023'; State = 'Рассмотрение дела завершено'; Finished = $true; CaseInstances = @(@{ InstanceEvents = @(
            @{ Date = '2023-01-09'; EventTypeName = 'Заявление'; EventContentTypeName = 'Исковое заявление'; ClaimSum = 10215 },
            @{ Date = '2023-06-01'; EventTypeName = 'Исполнительные листы'; ClaimSum = 11800 }
        ) }) }) }
    }
    if ($Path -eq '/parser/fssp_api/search_ur_by_inn') {
        return @{ done = 1; total_rows_count = 2; total_pages_count = 1; loaded_pages_count = 1; result = @(
            @{ process_title = '93280/26/36060-ИП'; process_date = '2026-03-19'; department_title = 'ОСП по ВАШ'; document_title = 'Постановление № 36060/26/3666025'; subjects = @(@{ title = 'Исполнительский сбор' });
               stop_date = '2026-04-15'; stop_reason = 'Окончание исполнительного производства в связи с фактическим исполнением требований, содержащихся в исполнительном документе (п. 1 ч. 1 ст. 47)' },
            @{ process_title = '416818/26/36060-ИП'; process_date = '2026-10-19'; department_title = 'ОСП по ВАШ'; document_title = 'Акт по делу'; subjects = @(@{ title = 'Штраф ГИБДД' }) }
        ) }
    }
    if ($Path -eq '/parser/fedresurs_api/search_ur') { return @{ success = 1; total_count = 0; records = @() } }
    return $null
}
try {
    $arb54 = Get-ApiAssistArbitration -Inn '3625017613'
    $enf54 = Get-ApiAssistEnforcements -Inn '3625017613'
    $fed54 = Get-ApiAssistFedresurs -Inn '3625017613'
} finally {
    Set-Item -Path Function:Invoke-ApiAssistGet -Value $script:OrigApiAssistGet
}
$ok54arb = ($arb54.source -eq 'API-ASSIST') -and ($arb54.checked -eq $true) -and ($arb54.total -eq 2) -and ([int]$arb54.defendantCount -eq 1) -and ([double]$arb54.defendantSum -eq 1548600) -and ([int]$arb54.defendantActive -eq 1) -and ([int]$arb54.plaintiffCount -eq 1) -and ([double]$arb54.plaintiffSum -eq 10215) -and ($arb54.items[0].number -eq 'А14-8835/2026') -and ($arb54.items[0].url -eq 'https://kad.arbitr.ru/Card/id-1') -and ($arb54.items[0].outcome -eq 'Рассматривается в первой инстанции') -and ($arb54.items[0].active -eq $true) -and ($arb54.items[1].outcome -eq 'Рассмотрение дела завершено') -and ($arb54.items[1].active -eq $false)
$ok54enf = ($enf54.source -eq 'API-ASSIST') -and ($enf54.checked -eq $true) -and ($enf54.total -eq 2) -and (@($enf54.items).Count -eq 2) -and ($enf54.items[0].number -eq '416818/26/36060-ИП') -and ($enf54.items[0].subject -eq 'Штраф ГИБДД') -and ($enf54.items[0].department -eq 'ОСП по ВАШ') -and ($enf54.items[1].subject -eq 'Исполнительский сбор') -and ($enf54.items[0].status -eq 'active') -and ([string]$enf54.items[0].stopDate -eq '') -and ($enf54.items[1].status -eq 'stopped') -and ($enf54.items[1].stopDate -eq '2026-04-15') -and ([string]$enf54.items[1].stopReason -match 'фактическим исполнением')
$ok54fed = ($fed54.checked -eq $true) -and ($fed54.bankruptcy -eq $false) -and ($fed54.source -eq 'API-ASSIST')
Assert-Case 'TC-54' 'Агрегатор API-ASSIST (mock): арбитраж (роли, сумма первого иска, состояние), ФССП, ЕФРСБ' ($ok54arb -and $ok54enf -and $ok54fed) ("арбитраж=" + $ok54arb + " (ответчик=" + $arb54.defendantCount + " на " + $arb54.defendantSum + ", истец=" + $arb54.plaintiffCount + "); ФССП=" + $ok54enf + " (дел=" + @($enf54.items).Count + "); ЕФРСБ=" + $ok54fed)

# ---------------- TC-55: гибрид — агрегатор основной, bank-checkup добирает намерение (IB-20) и исход арбитража ----------------
$comp55 = ConvertTo-HashtableDeep (Get-DemoCompany '7701234560')
$comp55['legalCases'] = @{
    checked = $true; source = 'API-ASSIST'; total = 2; totalClaim = 1568815
    defendantCount = 1; defendantSum = 1548600; defendantActive = 1
    plaintiffCount = 1; plaintiffSum = 10215
    items = @(
        @{ number = 'А14-8835/2026'; date = '2026-05-25'; court = 'АС Воронежской области'; role = 'defendant'; claim = 1548600; outcome = 'Рассматривается в первой инстанции'; active = $true; url = 'https://kad.arbitr.ru/Card/id-1' },
        @{ number = 'А14-134/2023'; date = '2023-01-09'; court = 'АС Воронежской области'; role = 'plaintiff'; claim = 10215; outcome = 'Рассмотрение дела завершено'; active = $false; url = 'https://kad.arbitr.ru/Card/id-2' }
    )
}
$comp55['fedresurs'] = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' }
$comp55['hasFedresurs'] = $true
$tmp55 = @{ fedresurs = @{ bankruptcy = $false; intent = $false; procedure = ''; caseNumber = ''; date = '' } }
$reg55 = @{
    fedresurs = @{ items = @(
        @{ kindCode = 'DebtorIntentionGoToCourt'; title = 'Сообщение о намерении должника обратиться в арбитражный суд с заявлением о банкротстве'; publishedBySubject = $true; date = '2026-12-20' }
    ) }
    legalCases = @{ total = 2; totalClaim = 999999; items = @(
        @{ number = 'А14-8835/2026'; role = 'defendant'; claim = 1; outcome = 'Требования удовлетворены частично'; active = $true; url = '' },
        @{ number = 'А14-134/2023'; role = 'plaintiff'; claim = 1; outcome = 'В удовлетворении требований отказано'; active = $false; url = '' }
    ) }
}
$bc55 = Merge-BankCheckupRegistry -Company $tmp55 -Registry $reg55
$enr55 = Merge-BankCheckupEnrich -Company $comp55 -BankLegalCases $tmp55['legalCases'] -BankFedresurs $tmp55['fedresurs']
$ib20_55 = @(Get-LeIndicators -Company $comp55 -Avail (Get-SourceAvailability) | Where-Object { $_.code -eq 'IB-20' })
$enr55b = Merge-BankCheckupEnrich -Company $comp55 -BankLegalCases $tmp55['legalCases'] -BankFedresurs $tmp55['fedresurs']
$ok55 = ($bc55.ok -eq $true) -and ($enr55.intent -eq $true) -and ($enr55.bankruptcy -eq $false) -and ($enr55.outcomeFilled -eq 2) -and
        ([bool]$comp55['fedresurs'].intent -eq $true) -and
        ($comp55['legalCases'].source -eq 'API-ASSIST') -and ([int]$comp55['legalCases'].total -eq 2) -and
        ([int]$comp55['legalCases'].defendantCount -eq 1) -and ([double]$comp55['legalCases'].defendantSum -eq 1548600) -and
        ($comp55['legalCases'].items[0].outcome -eq 'Требования удовлетворены частично') -and
        ($comp55['legalCases'].items[1].outcome -eq 'В удовлетворении требований отказано') -and
        ($comp55['legalCases'].items[0].claim -eq 1548600) -and
        ($ib20_55.Count -eq 1) -and ($ib20_55[0].status -eq 'fired') -and
        ($enr55b.intent -eq $false) -and ($enr55b.outcomeFilled -eq 0)
Assert-Case 'TC-55' 'Гибрид: агрегатор основной, bank-checkup добирает намерение (IB-20) и исход арбитража' $ok55 ("intent=" + $enr55.intent + ", исходов=" + $enr55.outcomeFilled + ", источник=" + $comp55['legalCases'].source + ", сумма ответчика=" + $comp55['legalCases'].defendantSum + ", IB-20=" + $ib20_55[0].status + ", повтор=" + $enr55b.outcomeFilled)

# ---------------- TC-56: ФССП — статус производства (действующее / окончено или прекращено с основанием) и столбец в таблицах ----------------
$st56a = Format-EnforcementStatus @{ status = 'active'; stopDate = ''; stopReason = '' }
$st56b = Format-EnforcementStatus @{ status = 'stopped'; stopDate = '2026-04-15'; stopReason = 'Окончание исполнительного производства в связи с фактическим исполнением (п. 1 ч. 1 ст. 47)' }
$st56c = Format-EnforcementStatus @{ status = 'stopped'; stopDate = '2026-04-15'; stopReason = '' }
$st56d = Format-EnforcementStatus @{ status = 'stopped'; stopDate = ''; stopReason = 'Прекращение исполнительного производства (п. 4 ч. 1 ст. 46)' }
$st56e = Format-EnforcementStatus @{ status = ''; stopDate = ''; stopReason = '' }
$st56f = Format-EnforcementStatus @{ status = 'stopped'; stopDate = ''; stopReason = '' }
$ok56 = ($st56a -eq 'действующее') -and ($st56b -eq '15.04.2026 — Окончание исполнительного производства в связи с фактическим исполнением (п. 1 ч. 1 ст. 47)') -and ($st56c -eq '15.04.2026') -and ($st56d -eq 'Прекращение исполнительного производства (п. 4 ч. 1 ст. 46)') -and ($st56e -eq 'нет данных') -and ($st56f -eq 'прекращено')
$tmpl56 = ''
try {
    $tmpl56 = [System.IO.File]::ReadAllText((Join-Path $script:AppRoot 'web\pages.ps1'), [System.Text.Encoding]::UTF8) + [System.IO.File]::ReadAllText((Join-Path $script:AppRoot 'lib\report.ps1'), [System.Text.Encoding]::UTF8)
} catch { $tmpl56 = '' }
$ok56mark = ($tmpl56 -match 'Дата, причина окончания или прекращения ИП') -and ($tmpl56 -match 'table-scroll fssp') -and ($tmpl56 -match 'Format-EnforcementStatus')
Assert-Case 'TC-56' 'ФССП: статус производства (действующее / прекращено с основанием), столбец «Дата, причина окончания или прекращения ИП» и окошко с прокруткой' ($ok56 -and $ok56mark) ("действующее='" + $st56a + "', окончено='" + $st56b + "', без данных='" + $st56e + "', разметка=" + $ok56mark)

# ---------------- TC-57: вёрстка страницы и отчёта — прокрутка блоков, без «Полноты данных», логотип в отчёте ----------------
$page57 = ''
try {
    . (Join-Path $script:AppRoot 'web/ui.ps1')
    . (Join-Path $script:AppRoot 'web/pages.ps1')
    # Устаревшая рекомендация «Проверка неполная» (как в старых записях журнала)
    # не должна выводиться ни на странице, ни в отчёте.
    $rHigh.check.verdict.advice = @($rHigh.check.verdict.advice) + @(
        @{ kind = 'note'; title = 'Проверка неполная'; text = 'Не проверено индикаторов: 24 (IB-04, IB-07 и др.).' }
    )
    $page57 = [string](Build-CheckPage -Check $rHigh.check)
    $recs57 = @(Get-Recommendations -Verdict $rHigh.check.verdict)
} catch { $page57 = ''; $recs57 = @() }
$rep57 = [string](Build-ReportHtml -Verdict $rHigh.check.verdict -Check $rHigh.check)
$ok57page = ($page57.Length -gt 0) -and
    ($page57 -match 'table-scroll"><table><tr><th style="width:7%">Код</th><th style="width:26%">Показатель</th>') -and
    ($page57 -match 'table-scroll"><table><tr><th style="width:7%">Код</th><th style="width:40%">Проверка</th>') -and
    ($page57 -notmatch 'Полнота данных') -and ($page57 -notmatch 'по оплате, без НДС') -and
    ($page57 -notmatch 'Проверка неполная')
$ok57rep = ($rep57 -match 'class="rlogo"') -and ($rep57 -notmatch 'Полнота данных') -and ($rep57 -notmatch 'Граф связей') -and ($rep57 -notmatch 'по оплате, без НДС') -and ($rep57 -notmatch 'Проверка неполная')
$ok57gen = (@($recs57 | Where-Object { [string]$_.title -eq 'Проверка неполная' }).Count -eq 0)
Assert-Case 'TC-57' 'Страница: прокрутка «Сработавшие индикаторы» и «Проверено, признак не выявлен», без «Полноты данных» и «Проверки неполной»; отчёт: логотип, без «Графа связей», «Полноты данных» и «Проверки неполной»' ($ok57page -and $ok57rep -and $ok57gen) ("страница=" + $ok57page + ", отчёт=" + $ok57rep + ", формирование=" + $ok57gen)

# ---------------- TC-58..TC-61: live-проверка физлиц (mock) ----------------
$script:MockPersonTexts = @{}
$script:MockPersonApi = @{}

function Invoke-LivePersonMockCase {
    param(
        [string]$Fio,
        [string]$Inn,
        [string]$BirthDate,
        [hashtable]$MockTexts = @{},
        [hashtable]$MockApi = @{},
        [string]$InnCompany = '7701234560'
    )

    $script:MockPersonTexts = @{
        'terr-list'        = '<html></html>'
        'TerroristSearch'  = '{"recordsFiltered":0,"data":[]}'
        'minjust'          = '{"values":[]}'
        'disqualified-proc'= '{"rowCount":0,"data":[]}'
        'rom-search'       = '{"rowCount":0,"data":[]}'
        'disqualified.do'  = '<html></html>'
        'rom'              = '<html></html>'
        'checko'           = ''
    }
    foreach ($k in $MockTexts.Keys) { $script:MockPersonTexts[$k] = $MockTexts[$k] }

    $script:MockPersonApi = @{
        fedresurs = @{ success = 1; total_count = 0; records = @() }
        fssp      = @{ done = 1; result = @() }
        arbitr    = @{ Success = 1; PagesCount = 1; Cases = @() }
        arbdetail = $null
    }
    foreach ($k in $MockApi.Keys) { $script:MockPersonApi[$k] = $MockApi[$k] }

    $origExt = ${function:Invoke-ExternalHttp}
    $origApi = ${function:Invoke-ApiAssistGet}
    $origKey = ${function:Test-ApiKeyConfigured}

    Set-Item -Path function:Test-ApiKeyConfigured -Value {
        param([string]$Name)
        return $true
    }
    Set-Item -Path function:Invoke-ExternalHttp -Value {
        param([string]$Url, [string]$Method = 'GET', [string]$Body = '', [string]$ContentType = '',
              [System.Net.CookieContainer]$Cookies = $null, [hashtable]$Headers = $null, [int]$TimeoutSec = 30)
        $res = @{ ok = $true; status = 200; text = ''; error = '' }
        $t = $script:MockPersonTexts
        if ($Url -like '*fedsfm.ru/documents/terr-list*') { $res.text = $t['terr-list']; return $res }
        if ($Url -like '*fedsfm.ru/TerroristSearch*') { $res.text = $t['TerroristSearch']; return $res }
        if ($Url -like '*reestrs.minjust.gov.ru*') { $res.text = $t['minjust']; return $res }
        if ($Url -like '*disqualified-proc.json*') { $res.text = $t['disqualified-proc']; return $res }
        if ($Url -like '*disqualified.do*') { $res.text = $t['disqualified.do']; return $res }
        if ($Url -like '*rom/search-proc.json*') { $res.text = $t['rom-search']; return $res }
        if ($Url -like '*service.nalog.ru/rom/*') { $res.text = $t['rom']; return $res }
        if ($Url -like '*checko.ru/person/*') {
            if ($t['checko']) { $res.text = $t['checko']; return $res }
            $res.ok = $false; $res.status = 404; $res.text = ''; return $res
        }
        $res.ok = $false; $res.status = 0; $res.error = 'mock: unknown url'; return $res
    }
    Set-Item -Path function:Invoke-ApiAssistGet -Value {
        param([string]$Path, [hashtable]$Query = @{}, [int]$TimeoutSec = 40)
        $a = $script:MockPersonApi
        if ($Path -eq '/parser/fedresurs_api/search_fiz') { return $a['fedresurs'] }
        if ($Path -eq '/parser/fssp_api/search_fiz') { return $a['fssp'] }
        if ($Path -eq '/parser/arbitr_api/search') { return $a['arbitr'] }
        if ($Path -eq '/parser/arbitr_api/details_by_number') { if ($null -ne $a['arbdetail']) { return $a['arbdetail'] }; return $null }
        return $null
    }
    try {
        $chk = New-Check -Inn $InnCompany
        $pin = @{ fio = $Fio; inn = $Inn; birthDate = $BirthDate; role = 'director'; share = 0 }
        return (Invoke-PersonCheck -Check $chk -PersonInput $pin -Options @{ liveCrossCheck = $true })
    } finally {
        Set-Item -Path function:Invoke-ExternalHttp -Value $origExt
        Set-Item -Path function:Invoke-ApiAssistGet -Value $origApi
        Set-Item -Path function:Test-ApiKeyConfigured -Value $origKey
    }
}

# TC-58: все источники отработали, нарушений нет
$res58 = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02'
$src58 = @($res58.sources)
$ip58_06 = @($res58.indicators | Where-Object { $_.code -eq 'IP-06' })[0]
$ip58_08 = @($res58.indicators | Where-Object { $_.code -eq 'IP-08' })[0]
$ok58 = ($null -ne $res58) -and (@($res58.stopFactors).Count -eq 0) -and ($src58.Count -ge 7) -and
        ($res58.amlStatus -eq 'clear') -and ($ip58_06.status -eq 'clean') -and ($ip58_08.status -eq 'clean')
Assert-Case 'TC-58' 'Live-проверка физлица (mock): источники вызываются, стопов нет' $ok58 ("стопов=" + @($res58.stopFactors).Count + ", источников=" + $src58.Count + ", AML=" + $res58.amlStatus + ", IP-06=" + $ip58_06.status + ", IP-08=" + $ip58_08.status)

# TC-59: стоп-факторы от открытых источников (115-ФЗ, иноагенты, РДЛ, РОМ, ЕФРСБ, ст. 47 ФССП)
$r59a = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockTexts @{
    'TerroristSearch' = '{"recordsFiltered":1,"data":[{"FullName":"ИВАНОВ ИВАН ИВАНОВИЧ"}]}'
}
$r59b = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockTexts @{
    'minjust' = '{"values":[{"field_2_s":"ИВАНОВ ИВАН ИВАНОВИЧ","field_3_s":"решение","field_4_dt":"2024-05-10T00:00:00"}]}'
}
$r59c = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockTexts @{
    'disqualified-proc' = '{"rowCount":1,"data":[{"ФИО":"Иванов Иван Иванович","НаимОрг":"ООО Тест","Должность":"директор","ДисквСрок":"1 год","КвалификацияТекст":"ст. 5.27 КоАП","ДатаКонДискв":"2099-12-31"}]}'
}
$r59d = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockTexts @{
    'rom-search' = '{"rowCount":1,"data":[{"НаимОрг":"ООО Тест","ДатаРеш":"2026-01-10","НомРеш":"123"}]}'
}
$r59e = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockApi @{
    fedresurs = @{ success = 1; total_count = 1; records = @(@{ inn = '770100112233'; debtor = 'Иванов Иван Иванович' }) }
}
$r59f = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockApi @{
    fssp = @{ done = 1; result = @(@{
        process_title = '123/26/36060-ИП'; debtor_name = 'Иванов Иван Иванович'; debtor_dob = '1980-01-02';
        subjects = @(@{ title = 'Сумма долга'; sum = '1000' });
        stop_reason = 'Окончание исполнительного производства по ст. 47 ФЗ-229'
    }) }
}
$ok59 = ($r59a.stopFactors[0].code -eq 'IP-01') -and ($r59b.stopFactors[0].code -eq 'IP-13') -and
        ($r59c.stopFactors[0].code -eq 'IP-03') -and ($r59d.stopFactors[0].code -eq 'IP-14') -and
        ($r59e.stopFactors[0].code -eq 'IP-02') -and ($r59f.stopFactors[0].code -eq 'IP-02') -and
        ([string]$r59f.stopFactors[0].source -eq 'ФССП')
Assert-Case 'TC-59' 'Live-проверка физлица (mock): стопы IP-01, IP-13, IP-03, IP-14, IP-02 (ЕФРСБ и ФССП ст. 47)' $ok59 ("115-ФЗ=" + $r59a.stopFactors[0].code + ", иноагент=" + $r59b.stopFactors[0].code + ", РДЛ=" + $r59c.stopFactors[0].code + ", РОМ=" + $r59d.stopFactors[0].code + ", ЕФРСБ=" + $r59e.stopFactors[0].code + ", ФССП-ст47=" + $r59f.stopFactors[0].code)

# TC-60: балльные индикаторы IP-06 (ФССП) и IP-08 (арбитраж)
$arbCases60 = @(
    @{ CaseNumber = 'А1-1/2026'; CaseType = 'Г'; Court = 'АС Тест'; StartDate = '2026-01-10';
       Plaintiffs = @(@{ Name = 'Банк'; Inn = '7700000001' }); Respondents = @(@{ Name = 'Иванов Иван Иванович'; Inn = '770100112233' }) },
    @{ CaseNumber = 'А1-2/2026'; CaseType = 'Г'; Court = 'АС Тест'; StartDate = '2025-02-10';
       Plaintiffs = @(@{ Name = 'ООО Тест'; Inn = '7700000002' }); Respondents = @(@{ Name = 'Иванов Иван Иванович'; Inn = '770100112233' }) }
)
$res60 = Invoke-LivePersonMockCase -Fio 'Иванов Иван Иванович' -Inn '770100112233' -BirthDate '1980-01-02' -MockApi @{
    fssp = @{ done = 1; result = @(@{
        process_title = '999/26/36060-ИП'; debtor_name = 'Иванов Иван Иванович'; debtor_dob = '1980-01-02';
        subjects = @(@{ title = 'Сумма долга'; sum = '1500000' })
    }) }
    arbitr = @{ Success = 1; PagesCount = 1; Cases = $arbCases60 }
    arbdetail = @{ Success = 1; Cases = @(@{ CaseNumber = 'А1-1/2026'; State = 'Рассматривается'; Finished = $false;
        CaseInstances = @(@{ InstanceEvents = @(@{ Date = '2026-01-10'; ClaimSum = 250000 }) }) }) }
}
$i60_06 = @($res60.indicators | Where-Object { $_.code -eq 'IP-06' })[0]
$i60_08 = @($res60.indicators | Where-Object { $_.code -eq 'IP-08' })[0]
$ok60 = ($i60_06.status -eq 'fired') -and ([string]$i60_06.fact -match '1\s500\s000') -and
        ($i60_08.status -eq 'fired') -and ([string]$i60_08.fact -match 'ответчика: 2 дел') -and
        ([string]$i60_08.fact -match '500\s000') -and ([string]$i60_08.fact -match 'в производстве: 2')
Assert-Case 'TC-60' 'Live-проверка физлица (mock): IP-06 (ФССП > 1 млн) и IP-08 (ответчик в арбитраже)' $ok60 ("IP-06=" + $i60_06.status + " (" + $i60_06.fact + "); IP-08=" + $i60_08.status + " (" + $i60_08.fact + ")")

# TC-61: вывод источников физлиц в WEB-странице и в отчёте (PDF-шаблон)
$v61 = $r2.verdict
$v61.persons = @($res60)
$page61 = ''; $rep61 = ''
try {
    $page61 = [string](Build-CheckPage -Check $r2.check)
    $rep61 = [string](Build-ReportHtml -Verdict $v61 -Check $r2.check)
} catch { }
$ok61 = ($page61 -match 'Проверка физических лиц по источникам') -and ($rep61 -match 'Проверка физических лиц по источникам') -and
        ($page61 -match 'ФССП — исполнительные производства') -and ($rep61 -match 'ФССП — исполнительные производства') -and
        ($page61 -match 'ответчик — 2 дел') -and ($rep61 -match 'ответчик — 2 дел')
Assert-Case 'TC-61' 'Результаты проверки физлиц по источникам выводятся в WEB-странице и в отчёте (PDF)' $ok61 ("страница=" + ($page61 -match 'Проверка физических лиц по источникам') + ", отчёт=" + ($rep61 -match 'Проверка физических лиц по источникам'))

# ---------------- TC-62: очищенная выручка — операции для вкладки «По операциям» ----------------
$inOps62 = @($cr52.inOps)
$exOps62 = @($cr52.excludedOps)
$op62in = $inOps62 | Where-Object { [double]$_.amount -eq 1000 } | Select-Object -First 1
$op62ex = $exOps62 | Where-Object { [double]$_.amount -eq 5000 } | Select-Object -First 1
$op62tech = $exOps62 | Where-Object { [double]$_.amount -eq 300 } | Select-Object -First 1
$ok62 = ($inOps62.Count -eq 3) -and ($exOps62.Count -eq 2) -and ($null -ne $op62in) -and ($null -ne $op62ex) -and ($null -ne $op62tech) -and
        ([string]$op62in.date -eq '2026-01-10') -and ([string]$op62in.counterparty -eq 'ООО "ЗАКАЗЧИК"') -and
        ([string]$op62in.purpose -match 'оплата по договору') -and ([double]$op62in.net -eq 1000) -and
        ([string]$op62ex.reason -match 'не относится к выручке') -and ([string]$op62ex.purpose -match 'кредит') -and
        ([string]$op62tech.reason -match 'Техническая') -and
        ([string]$op62ex.counterparty -eq 'ПАО "БАНК"')
Assert-Case 'TC-62' 'Очищенная выручка: списки операций (inOps / excludedOps) с датой, контрагентом, назначением и причиной' $ok62 ("inOps=" + $inOps62.Count + ", excludedOps=" + $exOps62.Count + ", дата=" + [string]$op62in.date + ", причина=" + [string]$op62ex.reason)

# ---------------- TC-63: WEB — вкладки «По месяцам / По операциям», PDF-отчёт — только по месяцам ----------------
$r63 = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$page63 = ''
$rep63 = ''
try {
    $page63 = [string](Build-CheckPage -Check $r63.check)
    $rep63 = [string](Build-ReportHtml -Verdict $r63.verdict -Check $r63.check)
} catch { }
$ok63page = ($page63 -match 'data-rev="in"') -and ($page63 -match 'data-view="ops"') -and
            ($page63 -match 'id="rev-in-ops"') -and ($page63 -match 'id="rev-out-ops"') -and
            ($page63 -match 'По операциям') -and ($page63 -match 'Причина исключения') -and
            ($page63 -match 'rev-tab') -and ($page63 -match 'data-rev="out"')
$ok63rep = ($rep63 -match 'Очищенная выручка по месяцам') -and ($rep63 -match 'Исключено из очищенной выручки') -and
           (-not ($rep63 -match 'По операциям')) -and (-not ($rep63 -match 'Причина исключения')) -and
           (-not ($rep63 -match 'rev-in-ops'))
Assert-Case 'TC-63' 'WEB: вкладки «По месяцам / По операциям»; PDF-отчёт: только помесячные таблицы' ($ok63page -and $ok63rep) ("страница=" + $ok63page + ", отчёт=" + $ok63rep)

# ---------------- TC-64: кросс-проверка — колонка ИНН в WEB и отчёте ----------------
$r64 = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$cc64 = @{
    incoming = @(@{ name = 'ПАО "СБЕРБАНК"'; inn = '7707083893'; amount = 1000000; count = 3; riskText = 'Низкий риск: проверен, признаков не выявлено'; flags = @(); riskLevel = 'low'; riskScore = 0; checked = $true })
    outgoing = @(
        @{ name = 'ООО "КАРКАДЕ"'; inn = '3666000000'; amount = 500000; count = 2; riskText = 'Низкий риск: проверен, признаков не выявлено'; flags = @(); riskLevel = 'low'; riskScore = 0; checked = $true },
        @{ name = 'КАРАПУЗ МИХАИЛ ВИТАЛЬЕВИЧ'; inn = ''; amount = 100000; count = 1; riskText = 'Не проверялся: нет ИНН'; flags = @(); riskLevel = 'unknown'; riskScore = 0; checked = $false }
    )
}
if ($null -ne $r64.verdict.statement) { $r64.verdict.statement.crossCheck = $cc64 }
$page64 = ''; $rep64 = ''
try {
    $page64 = [string](Build-CheckPage -Check $r64.check)
    $rep64 = [string](Build-ReportHtml -Verdict $r64.verdict -Check $r64.check)
} catch { }
$ok64 = ($page64 -match 'Кросс-проверка контрагентов по рискам') -and ($page64 -match '>ИНН<') -and
        ($page64 -match '7707083893') -and ($page64 -match '3666000000') -and ($page64 -match 'КАРАПУЗ') -and
        ($rep64 -match 'Кросс-проверка контрагентов по рискам') -and ($rep64 -match '>ИНН<') -and
        ($rep64 -match '7707083893') -and ($rep64 -match '3666000000')
Assert-Case 'TC-64' 'Кросс-проверка контрагентов: колонка ИНН в WEB-странице и в отчёте (PDF)' $ok64 ("страница=" + ($page64 -match '>ИНН<') + ", отчёт=" + ($rep64 -match '>ИНН<') + ", Сбербанк=" + ($page64 -match '7707083893'))

# ---------------- TC-65: блок «Описание организации и основные показатели» перед «Связанными физическими лицами» ----------------
$r65 = Invoke-FullCheck -Inn '7701234560' -WithStatement $true
$page65 = ''; $rep65 = ''
try {
    $page65 = [string](Build-CheckPage -Check $r65.check)
    $rep65 = [string](Build-ReportHtml -Verdict $r65.verdict -Check $r65.check)
} catch { }
$iDesc65 = $page65.IndexOf('Описание организации и основные показатели')
$iPers65 = $page65.IndexOf('Связанные физические лица')
$ok65 = ($iDesc65 -ge 0) -and ($iPers65 -gt $iDesc65) -and
        ($page65 -match 'Вектор-Логистика — организация') -and
        ($page65 -match 'Деятельность автомобильного грузового транспорта') -and
        ($page65 -match 'ОГРН') -and ($page65 -match 'Уставный капитал') -and
        ($page65 -match 'Основные показатели') -and ($page65 -match 'Смирнов Андрей Петрович') -and
        ($rep65 -match 'Кто проверялся') -and ($rep65 -match 'Вектор-Логистика — организация') -and
        ($rep65 -match 'Основные показатели') -and ($rep65 -match 'Дата регистрации')
Assert-Case 'TC-65' 'Описание организации и основные показатели выводятся перед связанными физическими лицами в WEB и в отчёте (PDF)' $ok65 ("WEB: блок=" + ($iDesc65 -ge 0) + ", до связанных лиц=" + ($iPers65 -gt $iDesc65) + ", сводка=" + ($page65 -match 'Вектор-Логистика — организация') + "; PDF: показатели=" + ($rep65 -match 'Основные показатели'))

# ---------------- TC-66: лизинг — счётчики, срок, ЛК, алярм досрочного прекращения ----------------
$origApi66 = ${function:Invoke-ApiAssistGet}
$origCheko66 = ${function:Invoke-Checko}
$origTestAgg66 = ${function:Test-ApiKeyConfigured}
$origTestChk66 = ${function:Test-CheckoConfigured}
function Test-ApiKeyConfigured { param([string]$Name) return $true }
function Test-CheckoConfigured { return $true }
function Invoke-ApiAssistGet {
    param([string]$Path, [hashtable]$Query = @{}, [int]$TimeoutSec = 15)
    if ($Path -eq '/parser/fedresurs_zalog_api/') {
        return @{ success = 1; total_messages_count = 2; total_pages_count = 1; messages = @(
            @{ number = '1'; publish_date = '2024-01-10'; type = 'Заключение договора финансовой аренды (лизинга)'; contract_number = 'Л-001'; contract_date = '2024-01-09'; start_date = '2024-01-09'; end_date = '2029-01-09'; stop_date = ''; stop_reason = ''; publisher = @{ name = 'ООО "ЛК Тест"'; inn = '7700000001' }; subjects = @(@{ classifier_name = 'Автомобили' }) },
            @{ number = '2'; publish_date = '2024-02-10'; type = 'Заключение договора финансовой аренды (лизинга)'; contract_number = 'Л-002'; contract_date = '2024-02-09'; start_date = '2024-02-09'; end_date = '2029-02-09'; stop_date = '2025-06-01'; stop_reason = 'Расторжение по соглашению сторон'; publisher = @{ name = 'Сведения скрыты в соответствии с требованиями постановления Правительства РФ от 12.01.2018 г. №5'; inn = '' }; subjects = @(@{ classifier_name = 'Автомобили' }) }
        ) }
    }
    return $null
}
function Invoke-Checko {
    param([string]$Method, [hashtable]$Params = @{})
    if ($Method -eq 'fedresurs') {
        return @{ Записи = @(
            @{ Тип = 'FinancialLeaseContract'; ТипНаим = 'Заключение договора финансовой аренды (лизинга)'; Дата = '2024-01-10'; GUID = 'g1' },
            @{ Тип = 'FinancialLeaseContract'; ТипНаим = 'Заключение договора финансовой аренды (лизинга)'; Дата = '2024-02-10'; GUID = 'g2' },
            @{ Тип = 'StopFinancialLeaseContract2'; ТипНаим = 'Прекращение договора финансовой аренды (лизинга)'; Дата = '2025-06-01'; GUID = 'g3' }
        ) }
    }
    return $null
}
try { $lease66 = Get-LeasingInfo -Inn '3625017613' } catch { $lease66 = $null } finally {
    Set-Item -Path Function:Invoke-ApiAssistGet -Value $origApi66
    Set-Item -Path Function:Invoke-Checko -Value $origCheko66
    Set-Item -Path Function:Test-ApiKeyConfigured -Value $origTestAgg66
    Set-Item -Path Function:Test-CheckoConfigured -Value $origTestChk66
}
$ok66a = ($null -ne $lease66) -and ($lease66.totalConcluded -eq 2) -and ($lease66.active -eq 1) -and ($lease66.stopped -eq 1) -and ($lease66.earlyStopped -eq 1) -and (@($lease66.items).Count -eq 2)
$r66 = Invoke-FullCheck -Inn '7701234560' -WithStatement $false
if ($null -ne $lease66) {
    if ($r66.verdict.subject -is [System.Collections.IDictionary]) { $r66.verdict.subject['leasing'] = $lease66 }
    else { Add-Member -InputObject $r66.verdict.subject -NotePropertyName leasing -NotePropertyValue $lease66 -Force }
}
$page66 = ''; $rep66 = ''
try {
    $page66 = [string](Build-CheckPage -Check $r66.check)
    $rep66 = [string](Build-ReportHtml -Verdict $r66.verdict -Check $r66.check)
} catch { }
$ok66b = ($page66 -match 'Лизинг') -and ($page66 -match 'Всего заключено') -and ($page66 -match 'Действующих') -and ($page66 -match 'Прекращённых') -and ($page66 -match 'АЛЯРМ') -and ($page66 -match 'ЛК Тест') -and ($page66 -match 'Л-002')
$ok66c = ($rep66 -match 'Лизинг') -and ($rep66 -match 'АЛЯРМ') -and ($rep66 -match 'ЛК Тест') -and ($rep66 -match 'Л-002')
Assert-Case 'TC-66' 'Лизинг: счётчики, срок, лизинговая компания, алярм досрочного прекращения в WEB и PDF' ($ok66a -and $ok66b -and $ok66c) ("счётчики=" + $ok66a + ", WEB=" + $ok66b + ", PDF=" + $ok66c)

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
