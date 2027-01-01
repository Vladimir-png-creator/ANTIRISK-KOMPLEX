# -*- coding: utf-8 -*-
# Консольная проверка по ИНН: check.ps1 -Inn 7701234560 [-Statement]
param(
    [Parameter(Mandatory=$true)][string]$Inn,
    [switch]$Statement
)
$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $script:AppRoot
. (Join-Path $script:AppRoot 'lib/pipeline.ps1')
. (Join-Path $script:AppRoot 'lib/report.ps1')
Initialize-Store

$r = Invoke-FullCheck -Inn $Inn -WithStatement $Statement -Options @{ liveCrossCheck = $true }
if (-not $r.ok) {
    Write-Host ("Ошибка: " + $r.error) -ForegroundColor Red
    exit 1
}
$v = $r.verdict
$name = ''
if ($null -ne $v.subject) { $name = $v.subject.name }
Write-Host ""
Write-Host ("  " + $name) -ForegroundColor Cyan
Write-Host ("  ИНН " + $v.inn + " | методика " + $v.methodVersion) -ForegroundColor DarkGray
Write-Host ("  " + ('-' * 60)) -ForegroundColor DarkGray
if ($v.zone -eq 'stop') {
    Write-Host ("  ЗОНА: СТОП — скоринг не рассчитывался") -ForegroundColor Red
    foreach ($s in @($v.stopFactors)) { Write-Host ("    " + $s.code + " " + $s.title + " | " + $s.fact) }
} else {
    $color = switch ($v.zone) { 'low' { 'Green' } 'medium' { 'Yellow' } 'high' { 'Red' } default { 'Gray' } }
    Write-Host ("  БАЛЛ: " + $v.score + " / 100   " + (Format-ZoneName $v.zone).ToUpper()) -ForegroundColor $color
    Write-Host ("  Покрытие: " + [math]::Round($v.coverage*100,1) + "%") -ForegroundColor DarkGray
    $fired = @($v.fired)
    if ($fired.Count -gt 0) {
        Write-Host ""
        Write-Host ("  Сработало (" + $fired.Count + "):") -ForegroundColor DarkGray
        foreach ($i in $fired) {
            Write-Host ("    " + $i.code.PadRight(7) + $i.title)
            Write-Host ("            " + $i.fact + "  [q=" + $i.contribution + "]") -ForegroundColor DarkGray
        }
    }
}
$advice = @($v.advice)
if ($advice.Count -gt 0) {
    Write-Host ""
    Write-Host ("  Рекомендации:") -ForegroundColor DarkGray
    foreach ($a in $advice) {
        Write-Host ("    · " + $a.title + " — " + $a.text)
    }
}
Write-Host ""
$paths = Save-Report -Verdict $v -Check $r.check
Write-Host ("  Отчёт: " + $paths.html) -ForegroundColor DarkGray
Write-Host ""
