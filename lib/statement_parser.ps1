# -*- coding: utf-8 -*-
# Разбор загруженной банковской выписки: CSV и XLSX.
# На выходе — объект той же структуры, что demo/statements.json:
#   @{ inn, name, bank, account, dateFrom, dateTo, openingBalance,
#      closingBalance, operations = @(@{date, amount, direction,
#      counterparty, counterpartyInn, purpose, isOwn}) }

function ConvertFrom-BytesToText {
    param([byte[]]$Bytes)

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }

    # BOM
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }

    # Пробуем строгий UTF-8; не получилось — считаем, что это Windows-1251.
    try {
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        return $strict.GetString($Bytes)
    } catch {
        try {
            return [System.Text.Encoding]::GetEncoding(1251).GetString($Bytes)
        } catch {
            return [System.Text.Encoding]::UTF8.GetString($Bytes)
        }
    }
}

function Get-CellText {
    param($Cell)
    if ($null -eq $Cell) { return '' }
    return ([string]$Cell).Trim().Trim('"')
}

function ConvertFrom-CsvLine {
    param([string]$Line, [string]$Delimiter)

    $res = @()
    $sb = New-Object System.Text.StringBuilder
    $inQuotes = $false
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $ch = $Line[$i]
        if ($ch -eq '"') {
            if ($inQuotes -and ($i + 1) -lt $Line.Length -and $Line[$i + 1] -eq '"') { [void]$sb.Append('"'); $i++; continue }
            $inQuotes = -not $inQuotes
            continue
        }
        if ($ch -eq $Delimiter -and -not $inQuotes) {
            $res += $sb.ToString(); [void]$sb.Clear(); continue
        }
        [void]$sb.Append($ch)
    }
    $res += $sb.ToString()
    return ,$res
}

# --- XLSX: читаем zip-контейнер и первый лист ---
function Read-XlsxRows {
    param([byte[]]$Bytes)

    try { Add-Type -AssemblyName System.IO.Compression.FileSystem } catch { }
    # На части установок PowerShell 5.1 Add-Type не подгружает типы ZipArchive —
    # догружаем сборки напрямую из .NET Framework (иначе XLSX молча не читается).
    if (-not ('System.IO.Compression.ZipArchive' -as [type])) {
        foreach ($dll in @('System.IO.Compression.dll', 'System.IO.Compression.FileSystem.dll')) {
            foreach ($dir in @('Framework64', 'Framework')) {
                $cand = Join-Path $env:windir ("Microsoft.NET\$dir\v4.0.30319\$dll")
                if (Test-Path -LiteralPath $cand) {
                    try { [System.Reflection.Assembly]::LoadFrom($cand) | Out-Null } catch { }
                }
            }
        }
    }

    $ms = New-Object System.IO.MemoryStream(, $Bytes)
    $zip = $null
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read)
    } catch {
        return $null
    }

    $shared = @()
    $entry = $zip.GetEntry('xl/sharedStrings.xml')
    if ($null -ne $entry) {
        $sr = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
        $xmlText = $sr.ReadToEnd(); $sr.Close()
        try {
            [xml]$doc = $xmlText
            foreach ($si in $doc.sst.si) {
                $txt = ''
                if ($null -ne $si.t) { $txt = [string]$si.t }
                if ($null -ne $si.r) { foreach ($r in $si.r) { $txt += [string]$r.t } }
                $shared += $txt
            }
        } catch { }
    }

    # первый лист
    $sheetEntry = $null
    foreach ($e in $zip.Entries) {
        if ($e.FullName -match '^xl/worksheets/sheet\d+\.xml$') { $sheetEntry = $e; break }
    }
    if ($null -eq $sheetEntry) { $zip.Dispose(); return $null }

    $sr2 = New-Object System.IO.StreamReader($sheetEntry.Open(), [System.Text.Encoding]::UTF8)
    $sheetXml = $sr2.ReadToEnd(); $sr2.Close()
    $zip.Dispose()

    $rows = @()
    try {
        [xml]$sheet = $sheetXml
        foreach ($rowNode in $sheet.worksheet.sheetData.row) {
            $cells = @()
            foreach ($c in $rowNode.c) {
                $colRef = [string]$c.r
                $colIdx = 0
                if ($colRef -match '^([A-Z]+)') {
                    $letters = $Matches[1]
                    for ($k = 0; $k -lt $letters.Length; $k++) {
                        $colIdx = $colIdx * 26 + ([int][char]$letters[$k] - 64)
                    }
                    $colIdx = $colIdx - 1
                }
                while ($cells.Count -le $colIdx) { $cells += '' }
                $val = ''
                if ($c.t -eq 's') {
                    # строка из sharedStrings
                    $idx = [int]$c.v
                    if ($idx -lt $shared.Count) { $val = $shared[$idx] }
                } elseif ($c.t -eq 'inlineStr') {
                    # openpyxl и часть банковских отчётов пишут строки «встроенно»: <is><t>…</t></is>
                    if ($null -ne $c.is -and $null -ne $c.is.t) { $val = [string]$c.is.t }
                } elseif ($c.t -eq 'str') {
                    $val = [string]$c.v
                } else {
                    $val = [string]$c.v
                }
                $cells[$colIdx] = $val
            }
            $rows += ,$cells
        }
    } catch {
        return $null
    }
    return ,$rows
}

# --- таблица (строки) -> операции ---

function ConvertFrom-TableToStatement {
    param([array]$Rows, [string]$SourceName = '')

    if ($Rows.Count -eq 0) { return @{ ok = $false; reason = 'Файл пустой или не содержит таблицы' } }

    # 1. находим строку заголовков: где есть и «дата», и «сумма»
    $headerIdx = -1
    for ($i = 0; $i -lt [Math]::Min(40, $Rows.Count); $i++) {
        $line = ($Rows[$i] -join ' ').ToLower()
        if (($line -match 'дат') -and ($line -match 'сумм|оборот')) { $headerIdx = $i; break }
    }
    if ($headerIdx -lt 0) {
        return @{ ok = $false; reason = 'В файле не найдена строка заголовков (нужны колонки «Дата» и «Сумма»)' }
    }

    $header = @()
    foreach ($h in $Rows[$headerIdx]) { $header += ([string]$h).Trim().ToLower() }

    $colDate = -1; $colSum = -1; $colIn = -1; $colOut = -1; $colDir = -1
    $colCp = -1; $colCpInn = -1; $colPurpose = -1

    for ($i = 0; $i -lt $header.Count; $i++) {
        $h = $header[$i]
        if ($colDate -lt 0 -and $h -match 'дата') { $colDate = $i }
        elseif ($colSum -lt 0 -and $h -match '^сумма') { $colSum = $i }
        elseif ($colIn -lt 0 -and $h -match 'приход|поступлен|зачислен|дебет') { $colIn = $i }
        elseif ($colOut -lt 0 -and $h -match 'расход|списан|кредит') { $colOut = $i }
        elseif ($colDir -lt 0 -and $h -match 'направлен|вид операции|тип') { $colDir = $i }
        elseif ($colCp -lt 0 -and $h -match 'контрагент|плательщик|получатель|наименование') { $colCp = $i }
        elseif ($colCpInn -lt 0 -and $h -match 'инн') { $colCpInn = $i }
        elseif ($colPurpose -lt 0 -and $h -match 'назначен|комментар|содержание') { $colPurpose = $i }
    }

    if ($colDate -lt 0) { return @{ ok = $false; reason = 'В заголовке не найдена колонка «Дата»' } }
    if ($colSum -lt 0 -and $colIn -lt 0 -and $colOut -lt 0) {
        return @{ ok = $false; reason = 'В заголовке не найдена колонка суммы (Сумма, Приход или Расход)' }
    }

    $ops = @()
    $skipped = 0
    for ($r = $headerIdx + 1; $r -lt $Rows.Count; $r++) {
        $row = $Rows[$r]
        if ($null -eq $row -or $row.Count -eq 0) { continue }
        $joined = ($row -join ' ').Trim()
        if (-not $joined) { continue }
        if ($joined -match '^\s*(итого|всего|оборот|остаток)' -or $joined -match '^\s*итого') { continue }

        $dateRaw = Get-CellText $row[$colDate]
        $d = ConvertTo-DateOrNull $dateRaw
        if ($null -eq $d) { $skipped++; continue }

        $amount = 0.0
        $direction = ''
        if ($colIn -ge 0 -and $colOut -ge 0) {
            $inV = [double](Get-Num ((Get-CellText $row[$colIn])) 0)
            $outV = [double](Get-Num ((Get-CellText $row[$colOut])) 0)
            if ($inV -gt 0) { $amount = $inV; $direction = 'in' }
            elseif ($outV -gt 0) { $amount = $outV; $direction = 'out' }
        } elseif ($colSum -ge 0) {
            $raw = Get-CellText $row[$colSum]
            $neg = $raw -match '^\s*-'
            $numText = ($raw -replace '\s', '') -replace '[^0-9,.\-]', '' -replace ',', '.'
            $amount = [Math]::Abs([double](Get-Num $numText 0))
            if ($colDir -ge 0) {
                $dv = (Get-CellText $row[$colDir]).ToLower()
                if ($dv -match 'расход|списан|дебет') { $direction = 'out' } else { $direction = 'in' }
            } elseif ($neg) { $direction = 'out' } else { $direction = 'in' }
        }

        if ($amount -le 0) { $skipped++; continue }

        $cp = ''
        if ($colCp -ge 0 -and $colCp -lt $row.Count) { $cp = Get-CellText $row[$colCp] }
        $cpInn = ''
        if ($colCpInn -ge 0 -and $colCpInn -lt $row.Count) { $cpInn = Get-CellText $row[$colCpInn] }
        $purpose = ''
        if ($colPurpose -ge 0 -and $colPurpose -lt $row.Count) { $purpose = Get-CellText $row[$colPurpose] }

        $isOwn = $false
        if ($purpose -match '(?i)собственн|между своими счет|перевод собственных') { $isOwn = $true }

        $ops += @{
            date           = $d.ToString('yyyy-MM-dd')
            amount         = [math]::Round($amount, 2)
            direction      = $direction
            counterparty   = $cp
            counterpartyInn = ($cpInn -replace '\s', '')
            purpose        = $purpose
            isOwn          = $isOwn
        }
    }

    if ($ops.Count -eq 0) {
        return @{ ok = $false; reason = 'В файле не найдено ни одной операции с суммой и датой' }
    }

    # --- реквизиты выписки из шапки ---
    $topText = ''
    for ($i = 0; $i -lt [Math]::Min($headerIdx + 10, $Rows.Count); $i++) { $topText += (($Rows[$i] -join ' ') + "`n") }

    $ownerInn = ''
    if ($topText -match '(?i)ИНН\s*(?:владельца|клиента|организации)?\s*[:\s]\s*(\d{10,12})') { $ownerInn = $Matches[1] }
    $account = ''
    if ($topText -match '(?i)сч[её]т[:\s]*([0-9]{20})') { $account = $Matches[1] }
    if (-not $account -and $topText -match '\b(\d{20})\b') { $account = $Matches[1] }
    $bank = ''
    # «Банк: ПАО Сбербанк» — строкой, а не по всей шапке (жадный матч уходил в конец)
    foreach ($rowTop in $Rows) {
        $joinedTop = ($rowTop -join ' ').Trim()
        if ($joinedTop -match '(?i)банк[^:]*[:;]?\s*((?:ПАО|ОАО|ЗАО|АО|Банк|банк)[^\r\n;]{2,60})') {
            $bank = $Matches[1].Trim()
            break
        }
    }
    if (-not $bank) {
        foreach ($rowTop in $Rows) {
            $joinedTop = ($rowTop -join ' ').Trim()
            if ($joinedTop -match '(?i)^(ПАО|ОАО|ЗАО|АО)\s+([А-Яа-яA-Za-z0-9\- ]{2,40})') {
                $bank = $joinedTop.Trim(); break
            }
        }
    }
    $ownerName = ''
    if ($topText -match '(?i)(?:владелец|клиент|наименование)[^:]*:\s*([^\r\n]{3,120})') { $ownerName = $Matches[1].Trim() }

    $dates = @()
    foreach ($o in $ops) { $dates += $o.date }
    $sorted = @($dates | Sort-Object)
    $dateFrom = $sorted[0]
    $dateTo = $sorted[$sorted.Count - 1]

    $openBal = 0.0
    if ($topText -match '(?i)входящ[^\d\-]*([\d\s\.,]+)') {
        $v = ($Matches[1] -replace '\s', '') -replace ',', '.'
        $openBal = [double](Get-Num ($v -replace '[^0-9.\-]', '') 0)
    }
    $closeBal = 0.0
    if ($topText -match '(?i)исходящ[^\d\-]*([\d\s\.,]+)') {
        $v = ($Matches[1] -replace '\s', '') -replace ',', '.'
        $closeBal = [double](Get-Num ($v -replace '[^0-9.\-]', '') 0)
    }
    if ($closeBal -eq 0) {
        $sumIn = 0.0; $sumOut = 0.0
        foreach ($o in $ops) { if ($o.direction -eq 'in') { $sumIn += $o.amount } else { $sumOut += $o.amount } }
        $closeBal = $openBal + $sumIn - $sumOut
    }

    $statement = @{
        inn            = $ownerInn
        name           = $ownerName
        bank           = $bank
        account        = $account
        dateFrom       = $dateFrom
        dateTo         = $dateTo
        openingBalance = [math]::Round($openBal, 2)
        closingBalance = [math]::Round($closeBal, 2)
        operations     = $ops
        declaredRevenue = 0
        source         = 'upload'
        sourceName     = $SourceName
    }

    return @{ ok = $true; statement = $statement; skipped = $skipped; reason = '' }
}

# Точка входа: байты файла -> statement
function ConvertFrom-StatementFile {
    param([byte[]]$Bytes, [string]$FileName = '')

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return @{ ok = $false; reason = 'Файл пустой' } }

    # PDF: начинается с %PDF
    $isPdf = ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0x25 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x44 -and $Bytes[3] -eq 0x46)
    if ($isPdf) {
        $pdfText = Get-PdfText -Bytes $Bytes
        if ([string]::IsNullOrWhiteSpace($pdfText)) {
            return @{ ok = $false; reason = ('Не удалось извлечь текст из PDF. Возможные причины: ' +
                'файл сканированный (нужен OCR), защищён паролем или сформирован нестандартным генератором. ' +
                'Попробуйте выгрузить выписку в XLSX или CSV.') }
        }
        # Строки из PDF уже разбиты на ячейки табуляцией (один блок BT..ET —
        # одна ячейка). Делим по табуляции и НЕ трогаем пробелы.
        $lines = @($pdfText -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
        $rows = @()
        foreach ($ln in $lines) {
            $cells = @($ln -split "`t" | ForEach-Object { $_.Trim() })
            $rows += ,$cells
        }
        $res = ConvertFrom-TableToStatement -Rows $rows -SourceName $FileName
        if (-not $res.ok) {
            # Диагностика: текст из PDF извлечён, но таблица не распознана.
            # Покажем начало — по нему видно, что именно пришло.
            $sample = ($lines | Select-Object -First 4) -join ' | '
            if ($sample.Length -gt 200) { $sample = $sample.Substring(0, 200) + '…' }
            $res.reason = $res.reason + '. Извлечённый текст: ' + $sample
        }
        return $res
    }

    $isZip = ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0x50 -and $Bytes[1] -eq 0x4B)

    if ($isZip) {
        $rows = Read-XlsxRows -Bytes $Bytes
        if ($null -eq $rows) { return @{ ok = $false; reason = 'Не удалось прочитать XLSX: файл повреждён или это не Excel' } }
        return (ConvertFrom-TableToStatement -Rows $rows -SourceName $FileName)
    }

    # CSV / TXT
    $text = ConvertFrom-BytesToText -Bytes $Bytes
    if ([string]::IsNullOrWhiteSpace($text)) { return @{ ok = $false; reason = 'Файл пустой или не текстовый' } }

    $lines = @($text -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
    if ($lines.Count -lt 2) { return @{ ok = $false; reason = 'В файле меньше двух строк' } }

    # Разделитель определяем по строке-заголовку: где больше колонок.
    $head = $lines[0]
    foreach ($ln in $lines) {
        if ($ln -match '(?i)дат' -and $ln -match 'сумм') { $head = $ln; break }
    }

    $delim = ';'
    $best = ($head -split ';').Count
    if (($head -split ',').Count -gt $best) { $delim = ','; $best = ($head -split ',').Count }
    if (([char]9 -in $head.ToCharArray()) -and (($head -split "`t").Count -ge $best)) { $delim = "`t" }

    $rows = @()
    if ($best -ge 3) {
        foreach ($ln in $lines) { $rows += ,(ConvertFrom-CsvLine -Line $ln -Delimiter $delim) }
    } else {
        # Текст с выравниванием пробелами: колонки разделены 2+ пробелами.
        $rows = ConvertFrom-FixedWidthLines -Lines $lines
    }

    return (ConvertFrom-TableToStatement -Rows $rows -SourceName $FileName)
}

# Текст, где колонки выровнены пробелами (частая форма TXT-выписки).
# Делим по группам из двух и более пробелов; одиночные пробелы остаются в значении.
function ConvertFrom-FixedWidthLines {
    param([array]$Lines)

    $rows = @()
    foreach ($ln in $Lines) {
        $clean = $ln.TrimEnd()
        if (-not $clean.Trim()) { $rows += ,@(''); continue }

        # сохраняем позиции начала колонок по строке заголовка
        $cells = @()
        $parts = $clean -split '\s{2,}'
        foreach ($p in $parts) { $cells += $p.Trim() }
        $rows += ,$cells
    }
    return ,$rows
}

# ---------------- PDF ----------------
# Распаковка zlib-потока. DeflateStream в .NET не понимает 2-байтный заголовок
# zlib (0x78 0x9C) — его срезаем. Если поток не сжат, возвращаем как есть.
# ---------- распаковка потоков PDF ----------
# В PDF поток может быть сжат цепочкой фильтров: [/ASCII85Decode /FlateDecode].
# Это делают reportlab, 1С и часть банковских генераторов. Наш образец из
# Chrome — просто FlateDecode, поэтому сначала проверяем описание потока.

function ConvertFrom-Ascii85 {
    param([string]$Text)

    # <~ ... ~> — форма Adobe; без <~ — «сырая» (Chrome/reportlab пишут свою)
    $t = $Text.Trim()
    $t = $t -replace '^<~', '' -replace '~>$', ''
    $t = ($t -replace '\s', '')

    $out = New-Object System.Collections.Generic.List[byte]
    $tuple = @()
    foreach ($ch in $t.ToCharArray()) {
        $c = [int][char]$ch
        if ($c -eq 122 -and $tuple.Count -eq 0) {          # 'z' = четыре нуля
            for ($k = 0; $k -lt 4; $k++) { $out.Add(0) }
            continue
        }
        if ($c -lt 33 -or $c -gt 117) { continue }
        $tuple += ($c - 33)
        if ($tuple.Count -eq 5) {
            $n = 0
            [long]$acc = 0
            foreach ($v in $tuple) { $acc = $acc * 85 + $v }
            $out.Add([byte](($acc -shr 24) -band 0xFF))
            $out.Add([byte](($acc -shr 16) -band 0xFF))
            $out.Add([byte](($acc -shr 8) -band 0xFF))
            $out.Add([byte]($acc -band 0xFF))
            $tuple = @()
        }
    }
    if ($tuple.Count -gt 1) {
        $pad = 5 - $tuple.Count
        for ($k = 0; $k -lt $pad; $k++) { $tuple += 84 }
        [long]$acc = 0
        foreach ($v in $tuple) { $acc = $acc * 85 + $v }
        $bytes4 = @([byte](($acc -shr 24) -band 0xFF), [byte](($acc -shr 16) -band 0xFF),
                    [byte](($acc -shr 8) -band 0xFF), [byte]($acc -band 0xFF))
        for ($k = 0; $k -lt (4 - $pad); $k++) { $out.Add($bytes4[$k]) }
    }
    return ,$out.ToArray()
}

# zlib-поток: DeflateStream в .NET не понимает 2-байтный заголовок zlib
function Expand-ZlibBytes {
    param([byte[]]$Bytes)

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    try {
        $offset = 0
        if ($Bytes.Length -gt 2 -and $Bytes[0] -eq 0x78) { $offset = 2 }
        $len = $Bytes.Length - $offset
        if ($len -le 0) { return '' }
        $slice = New-Object byte[] $len
        [Array]::Copy($Bytes, $offset, $slice, 0, $len)
        $ms = New-Object System.IO.MemoryStream(, $slice)
        $ds = New-Object System.IO.Compression.DeflateStream($ms, [System.IO.Compression.CompressionMode]::Decompress)
        $sr = New-Object System.IO.StreamReader($ds, [System.Text.Encoding]::GetEncoding(28591))
        $out = $sr.ReadToEnd()
        $sr.Close(); $ds.Dispose(); $ms.Dispose()
        return $out
    } catch {
        return ''
    }
}

# Распаковка потока с учётом цепочки фильтров объекта.
function Expand-PdfStream {
    param([string]$Body, [string]$StreamText)

    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $data = $latin.GetBytes($StreamText)

    $a85 = $false
    if ($Body -match '/ASCII85Decode') { $a85 = $true }

    if ($a85) {
        $decoded = ConvertFrom-Ascii85 -Text $StreamText
        if ($null -ne $decoded -and $decoded.Length -gt 0) { $data = $decoded }
    }

    $out = Expand-ZlibBytes -Bytes $data
    if (-not $out -and $a85) {
        # иногда после ASCII85 данные вообще не сжаты
        $out = $latin.GetString($data)
    }
    return $out
}

# ---------- ToUnicode ----------

# CMap из объекта ToUnicode -> таблица code -> символ (ключ — код, значение — char).
# Длина кода (1 или 2 байта) определяется по codespacerange: у reportlab/1С
# коды однобайтные (<00> <7F>), у Chrome — двухбайтные (<0000> <FFFF>).
function Get-CMapInfo {
    param([string]$CmapText)

    $info = @{ map = @{}; codeBytes = 2 }
    if ([string]::IsNullOrWhiteSpace($CmapText)) { return $info }

    # длина кода из codespacerange
    $csr = [regex]::Match($CmapText, '<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>')
    if ($csr.Success) {
        $n = $csr.Groups[1].Value.Length
        if ($n -ge 2 -and $n -le 4) { $info.codeBytes = [int]($n / 2) }
        elseif ($n -eq 1) { $info.codeBytes = 1 }
    }

    $map = @{}
    foreach ($sec in [regex]::Matches($CmapText, '(?s)beginbfchar(.*?)endbfchar')) {
        foreach ($m in [regex]::Matches($sec.Groups[1].Value, '<([0-9A-Fa-f]{2,8})>\s*<([0-9A-Fa-f]{2,8})>')) {
            $code = [Convert]::ToInt32($m.Groups[1].Value, 16)
            $uni = [Convert]::ToInt32($m.Groups[2].Value, 16)
            $map[$code] = [char]$uni
        }
    }
    foreach ($sec in [regex]::Matches($CmapText, '(?s)beginbfrange(.*?)endbfrange')) {
        foreach ($m in [regex]::Matches($sec.Groups[1].Value, '<([0-9A-Fa-f]{2,8})>\s*<([0-9A-Fa-f]{2,8})>\s*<([0-9A-Fa-f]{2,8})>')) {
            $from = [Convert]::ToInt32($m.Groups[1].Value, 16)
            $to = [Convert]::ToInt32($m.Groups[2].Value, 16)
            $start = [Convert]::ToInt32($m.Groups[3].Value, 16)
            if ($to -lt $from -or ($to - $from) -gt 60000) { continue }
            for ($c = $from; $c -le $to; $c++) { $map[$c] = [char]($start + ($c - $from)) }
        }
    }
    $info.map = $map
    return $info
}

# Текст из шестнадцатеричной строки <...> с учётом длины кода.
function ConvertFrom-PdfHexText {
    param([string]$Hex, $CMapInfo)

    $out = ''
    $cb = 2
    $map = $null
    if ($null -ne $CMapInfo) { $cb = [int]$CMapInfo.codeBytes; $map = $CMapInfo.map }
    $step = $cb * 2
    for ($i = 0; $i + $step - 1 -lt $Hex.Length; $i += $step) {
        $code = [Convert]::ToInt32($Hex.Substring($i, $step), 16)
        if ($null -ne $map -and $map.ContainsKey($code)) { $out += $map[$code] }
        elseif ($code -eq 32) { $out += ' ' }
    }
    return $out
}

# Текст из строки в скобках ( ... ) с восьмеричными escape — формат reportlab/1С.
function ConvertFrom-PdfLiteralText {
    param([string]$Literal, $CMapInfo)

    $bytes = New-Object System.Collections.Generic.List[int]
    $i = 0
    $len = $Literal.Length
    while ($i -lt $len) {
        $ch = $Literal[$i]
        if ($ch -eq '\' -and ($i + 1) -lt $len) {
            $nxt = $Literal[$i + 1]
            if ($nxt -match '[0-7]') {
                # восьмеричный код: до трёх цифр
                $oct = ''
                $j = $i + 1
                while ($j -lt $len -and $oct.Length -lt 3 -and $Literal[$j] -match '[0-7]') { $oct += $Literal[$j]; $j++ }
                $bytes.Add([Convert]::ToInt32($oct, 8))
                $i = $j
                continue
            }
            if ($nxt -eq 'n') { $bytes.Add(10); $i += 2; continue }
            if ($nxt -eq 'r') { $bytes.Add(13); $i += 2; continue }
            if ($nxt -eq 't') { $bytes.Add(9); $i += 2; continue }
            $bytes.Add([int][char]$nxt); $i += 2; continue
        }
        $bytes.Add([int][char]$ch)
        $i++
    }

    $cb = 2
    $map = $null
    if ($null -ne $CMapInfo) { $cb = [int]$CMapInfo.codeBytes; $map = $CMapInfo.map }

    $out = ''
    if ($cb -eq 1) {
        foreach ($b in $bytes) {
            if ($null -ne $map -and $map.ContainsKey($b)) { $out += $map[$b] }
            elseif ($b -eq 32) { $out += ' ' }
        }
    } else {
        for ($k = 0; $k + 1 -lt $bytes.Count; $k += 2) {
            $code = $bytes[$k] * 256 + $bytes[$k + 1]
            if ($null -ne $map -and $map.ContainsKey($code)) { $out += $map[$code] }
            elseif ($code -eq 32) { $out += ' ' }
        }
    }
    return $out
}

function Get-PdfText {
    param([byte[]]$Bytes)

    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $raw = $latin.GetString($Bytes)

    $objs = @{}
    foreach ($m in [regex]::Matches($raw, '(?s)(\d+)\s+0\s+obj(.*?)endobj')) {
        $objs[$m.Groups[1].Value] = $m.Groups[2].Value
    }

    # 1. карты ToUnicode по номеру объекта
    $cmapByObj = @{}
    foreach ($num in $objs.Keys) {
        $body = $objs[$num]
        if ($body -notmatch 'stream') { continue }
        $sm = [regex]::Match($body, '(?s)stream\r?\n(.*?)endstream')
        if (-not $sm.Success) { continue }
        $txt = Expand-PdfStream -Body $body -StreamText $sm.Groups[1].Value
        if ($txt -and $txt -match 'beginbfchar|beginbfrange') {
            $cmapByObj[$num] = Get-CMapInfo -CmapText $txt
        }
    }

    # 2. имя шрифта (/F4 или /F1+0) -> карта
    #    Словарь /Font бывает двух видов: inline <</F4 4 0 R>> и ссылка
    #    /Font 1 0 R (так пишет reportlab и 1С) — надо поддержать оба.
    $fontDicts = @()
    foreach ($fm in [regex]::Matches($raw, '(?s)/Font\s*<<(.*?)>>')) {
        $fontDicts += $fm.Groups[1].Value
    }
    foreach ($fr in [regex]::Matches($raw, '/Font\s+(\d+)\s+0\s+R')) {
        $fnum = $fr.Groups[1].Value
        if ($objs.ContainsKey($fnum)) {
            $inner = [regex]::Match($objs[$fnum], '(?s)<<(.*?)>>')
            if ($inner.Success) { $fontDicts += $inner.Groups[1].Value }
        }
    }

    $fontMapByName = @{}
    foreach ($dictText in $fontDicts) {
        foreach ($nm in [regex]::Matches($dictText, '/([A-Za-z0-9\+\-]+)\s+(\d+)\s+0\s+R')) {
            $fname = $nm.Groups[1].Value
            $fobj = $nm.Groups[2].Value
            if (-not $objs.ContainsKey($fobj)) { continue }
            $tu = [regex]::Match($objs[$fobj], '/ToUnicode\s+(\d+)\s+0\s+R')
            if ($tu.Success) {
                $tunum = $tu.Groups[1].Value
                if ($cmapByObj.ContainsKey($tunum)) { $fontMapByName[$fname] = $cmapByObj[$tunum] }
            }
        }
    }

    # 3. контент: ячейка = блок BT..ET (так печатают Chrome, Word, 1С).
    #    Строка может быть и в hex <...>, и в скобках ( ... ) — берём оба вида.
    $fragments = @()
    $patBlock = '(?s)BT(.*?)ET'
    $patPos   = '([-0-9.]+)\s+([-0-9.]+)\s+([-0-9.]+)\s+([-0-9.]+)\s+([-0-9.]+)\s+([-0-9.]+)\s+Tm'
    $patTf    = '/([A-Za-z0-9\+\-]+)\s+([0-9.]+)\s+Tf'
    $patRun   = '<([0-9A-Fa-f]+)>\s*Tj|\(((?:[^()\\]|\\.)*)\)\s*Tj|\[(.*?)\]\s*TJ'

    # Идём по ОБЪЕКТАМ, а не по голым потокам: фильтры (/ASCII85Decode и др.)
    # описаны в объекте, и без них поток не распаковать.
    foreach ($num in $objs.Keys) {
        $objBody = $objs[$num]
        if ($objBody -notmatch 'stream') { continue }
        # Перед endstream перевод строки может ОТСУТСТВОВАТЬ (reportlab, 1С):
        # поток заканчивается сразу на "~>" или на байте данных.
        $sm = [regex]::Match($objBody, '(?s)stream\r?\n(.*?)endstream')
        if (-not $sm.Success) { continue }
        $content = Expand-PdfStream -Body $objBody -StreamText $sm.Groups[1].Value
        if (-not $content -or $content -notmatch 'BT') { continue }

        foreach ($blk in [regex]::Matches($content, $patBlock)) {
            $bt = $blk.Groups[1].Value

            $bx = 0.0; $by = 0.0; $inverted = $false
            $pm = [regex]::Match($bt, $patPos)
            if ($pm.Success) {
                $bx = [double]$pm.Groups[5].Value
                $by = [double]$pm.Groups[6].Value
                # Tm … 1 0 0 -1 x y → координата y растёт ВНИЗ (Chrome, Word, 1С).
                # Tm … 1 0 0  1 x y → y растёт ВВЕРХ (reportlab). От этого зависит
                # порядок строк при сборке.
                if ([double]$pm.Groups[4].Value -lt 0) { $inverted = $true }
            }

            $curMap = $null
            $tfm = [regex]::Match($bt, $patTf)
            if ($tfm.Success) {
                $fn = $tfm.Groups[1].Value
                if ($fontMapByName.ContainsKey($fn)) { $curMap = $fontMapByName[$fn] }
            }

            $text = ''
            foreach ($tm in [regex]::Matches($bt, $patRun)) {
                if ($tm.Groups[1].Success) { $text += ConvertFrom-PdfHexText -Hex $tm.Groups[1].Value -CMapInfo $curMap }
                elseif ($tm.Groups[2].Success) { $text += ConvertFrom-PdfLiteralText -Literal $tm.Groups[2].Value -CMapInfo $curMap }
                elseif ($tm.Groups[3].Success) {
                    foreach ($p in [regex]::Matches($tm.Groups[3].Value, '<([0-9A-Fa-f]+)>|\(((?:[^()\\]|\\.)*)\)')) {
                        if ($p.Groups[1].Success) { $text += ConvertFrom-PdfHexText -Hex $p.Groups[1].Value -CMapInfo $curMap }
                        elseif ($p.Groups[2].Success) { $text += ConvertFrom-PdfLiteralText -Literal $p.Groups[2].Value -CMapInfo $curMap }
                    }
                }
            }
            if ($text.Trim()) { $fragments += @{ x = $bx; y = $by; text = $text.Trim(); inv = $inverted } }
        }
    }

    if ($fragments.Count -eq 0) { return '' }

    # ---------- сборка строк ----------
    # Каждый блок BT..ET — уже готовая ячейка таблицы. Собираем ячейки одной
    # строки (по y) и раскладываем по x через табуляцию.
    $sb = New-Object System.Text.StringBuilder
    $anyInverted = @($fragments | Where-Object { $_.inv }).Count -gt 0
    if ($anyInverted) {
        # y растёт вниз: строка тем выше, чем меньше y
        $sortedFrag = @($fragments | Sort-Object -Property @{Expression={$_.y}}, @{Expression={$_.x}})
    } else {
        # y растёт вверх (reportlab): строка тем выше, чем БОЛЬШЕ y
        $sortedFrag = @($fragments | Sort-Object -Property @{Expression={$_.y}; Descending=$true}, @{Expression={$_.x}})
    }

    $curRow = @()
    $rowY = $null
    foreach ($f in $sortedFrag) {
        if ($null -eq $rowY) { $rowY = $f.y; $curRow = @($f); continue }
        if ([Math]::Abs($f.y - $rowY) -le 1.5) { $curRow += $f }
        else {
            $cells = @($curRow | Sort-Object -Property @{Expression={$_.x}} | ForEach-Object { $_.text.Trim() })
            [void]$sb.Append((@($cells | Where-Object { $_ -ne '' }) -join "`t") + "`n")
            $curRow = @($f); $rowY = $f.y
        }
    }
    if ($curRow.Count -gt 0) {
        $cells = @($curRow | Sort-Object -Property @{Expression={$_.x}} | ForEach-Object { $_.text.Trim() })
        [void]$sb.Append((@($cells | Where-Object { $_ -ne '' }) -join "`t") + "`n")
    }

    return $sb.ToString()
}
