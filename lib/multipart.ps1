# -*- coding: utf-8 -*-
# Разбор multipart/form-data для HttpListener (PowerShell его не разбирает).

# Разбор multipart/form-data: возвращает @{ fields = @{}; file = @{name; fileName; bytes; contentType} }
function Read-MultipartForm {
    param([byte[]]$Bytes, [string]$ContentType)

    $out = @{ fields = @{}; file = $null }
    if ($null -eq $Bytes -or [string]::IsNullOrWhiteSpace($ContentType)) { return $out }

    $m = [regex]::Match($ContentType, 'boundary="?([^";]+)"?')
    if (-not $m.Success) { return $out }
    $boundary = '--' + $m.Groups[1].Value

    # Работаем по латин-1: байты не искажаются, кириллица в именах полей
    # восстанавливается отдельным декодированием значений UTF-8.
    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $raw = $latin.GetString($Bytes)

    # ВАЖНО: .Split(строка) в .NET Framework (PowerShell 5.1) трактует аргумент
    # как массив СИМВОЛОВ — граница режется посимвольно, поля теряются.
    # Оператор -split работает с регулярным выражением одинаково в 5.1 и 7.
    $parts = $raw -split [regex]::Escape($boundary)
    foreach ($p in $parts) {
        if ($p.Trim() -eq '' -or $p.Trim() -eq '--') { continue }
        $idx = $p.IndexOf("`r`n`r`n")
        if ($idx -lt 0) { continue }
        $head = $p.Substring(0, $idx)
        $data = $p.Substring($idx + 4)
        # убрать завершающий CRLF части
        if ($data.EndsWith("`r`n")) { $data = $data.Substring(0, $data.Length - 2) }

        $nameMatch = [regex]::Match($head, 'name="([^"]*)"')
        if (-not $nameMatch.Success) { continue }
        $fieldName = $nameMatch.Groups[1].Value

        $fnMatch = [regex]::Match($head, 'filename="([^"]*)"')
        if ($fnMatch.Success) {
            $fileBytes = $latin.GetBytes($data)
            $fname = $fnMatch.Groups[1].Value
            # Пустое поле выбора файла браузер отправляет как filename="" и 0 байт.
            # Это «файл не выбран», а не ошибка.
            if (-not [string]::IsNullOrWhiteSpace($fname) -and $fileBytes.Length -gt 0) {
                $out.file = @{
                    name     = $fieldName
                    fileName = $fname
                    bytes    = $fileBytes
                }
            }
        } else {
            $val = [System.Text.Encoding]::UTF8.GetString($latin.GetBytes($data))
            $out.fields[$fieldName] = $val
        }
    }
    return $out
}
