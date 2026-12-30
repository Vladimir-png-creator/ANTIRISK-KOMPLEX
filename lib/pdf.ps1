# -*- coding: utf-8 -*-
# Печать HTML в PDF через headless-браузер.

function Get-PdfBrowser {
    $candidates = @()
    if ($env:OS -eq 'Windows_NT') {
        $candidates += @(
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
        )
    }
    $cmd = Get-Command chromium, chromium-browser, google-chrome, msedge, chrome -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { $candidates += $cmd.Source }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Save-HtmlToPdf {
    param([string]$HtmlPath, [string]$PdfPath)

    $browser = Get-PdfBrowser
    if ($null -eq $browser) {
        return @{ ok = $false; reason = 'Браузер для печати в PDF не найден (Edge или Chrome)' }
    }
    if (Test-Path -LiteralPath $PdfPath) { Remove-Item -LiteralPath $PdfPath -Force }

    $uri = ([System.Uri]$HtmlPath).AbsoluteUri

    # Аргументы без кавычек: при ArgumentList кавычки стали бы частью пути.
    # Кавычки добавляются только при сборке строки Arguments (PowerShell 5.1).
    $argList = @('--headless=new', '--disable-gpu', '--no-first-run', '--no-pdf-header-footer',
                 ('--print-to-pdf=' + $PdfPath), $uri)
    if (-not ($env:OS -eq 'Windows_NT')) { $argList = @('--no-sandbox') + $argList }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $browser
        # PowerShell 5.1 (.NET Framework): ArgumentList отсутствует, нужна строка Arguments.
        $hasArgList = $psi.PSObject.Properties['ArgumentList'] -ne $null
        if ($hasArgList) {
            foreach ($a in $argList) { $psi.ArgumentList.Add($a) }
        } else {
            $quoted = @()
            foreach ($a in $argList) {
                if ($a -match '\s' -or $a -match '^--print-to-pdf=') { $quoted += ('"' + $a + '"') }
                else { $quoted += $a }
            }
            $psi.Arguments = ($quoted -join ' ')
        }
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $p.WaitForExit(60000) | Out-Null
    } catch {
        return @{ ok = $false; reason = ('Ошибка запуска браузера: ' + $_.Exception.Message) }
    }

    if ((Test-Path -LiteralPath $PdfPath) -and ((Get-Item $PdfPath).Length -gt 500)) {
        return @{ ok = $true; path = $PdfPath }
    }
    return @{ ok = $false; reason = 'PDF не сформирован (файл отсутствует или пустой)' }
}
