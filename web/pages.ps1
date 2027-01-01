# -*- coding: utf-8 -*-
# Страницы веб-визарда.

function Build-HomePage {
    param([string]$Error = '')

    $errHtml = ''
    if ($Error) { $errHtml = '<div class="err">' + (Get-HtmlEncoded $Error) + '</div>' }

    $content = @"
<section class="search-block">
  <h2 class="section-title">Проверка контрагента</h2>
  <p class="section-hint">Введите ИНН юридического лица или индивидуального предпринимателя. Проверка выполняется по трём модулям: юрлицо, связанные физические лица, банковская выписка.</p>
  $errHtml
  <form method="post" action="/" enctype="multipart/form-data" class="search-form">
    <div>
      <label for="inn">ИНН</label>
      <input type="text" id="inn" name="inn" class="input" placeholder="10 или 12 цифр" maxlength="12" autofocus required inputmode="numeric" pattern="\d{10}|\d{12}">
    </div>
    <div>
      <label for="statement">Банковская выписка (PDF, XLSX, CSV или TXT) — необязательно</label>
      <input type="file" id="statement" name="statement" accept=".pdf,.xlsx,.csv,.txt" style="width:100%;padding:6px 0;font-size:13px">
      <div class="field-hint" style="margin-top:4px">
        Если файл приложен — модуль 3 посчитает транзитный профиль, чистую выручку,
        кросс-проверку контрагентов и бенефициаров. Нужны колонки: Дата, Сумма
        (или Приход/Расход), Контрагент, Назначение платежа. Минимальный период — 90 дней.
        PDF должен быть текстовым (не сканом).
      </div>
    </div>
    <button type="submit" class="btn-primary">Проверить</button>
    <input type="hidden" id="statementJson" name="statementJson" value="">
    <div id="stmt-msg" class="field-hint" style="text-align:center"></div>
  </form>
</section>

<script src="/js/ba-core.js"></script>
<script>
(function () {
  var form = document.querySelector('form');
  if (!form) return;
  function normDate(v) {
    var s = String(v || '').trim();
    var m = /^(\d{2})\.(\d{2})\.(\d{4})/.exec(s);
    if (m) return m[3] + '-' + m[2] + '-' + m[1];
    if (/^\d{4}-\d{2}-\d{2}/.test(s)) return s.slice(0, 10);
    return s;
  }
  async function extractPdf(buf) {
    var m = await import('/js/pdfjs/pdf.min.mjs');
    var lib = (m && m.getDocument) ? m : (m.default || m);
    var gwo = lib.GlobalWorkerOptions || (m && m.GlobalWorkerOptions);
    if (gwo) gwo.workerSrc = '/js/pdfjs/pdf.worker.min.mjs';
    var doc = await lib.getDocument({ data: new Uint8Array(buf), isEvalSupported: false }).promise;
    var pages = [];
    for (var i = 1; i <= doc.numPages; i++) {
      var page = await doc.getPage(i);
      var tc = await page.getTextContent();
      var line = '';
      var items = (tc && tc.items) || [];
      for (var k = 0; k < items.length; k++) {
        var it = items[k];
        if (typeof it.str === 'string') line += it.str;
        if (it.hasEOL) line += '\n';
      }
      pages.push(line);
    }
    try { await doc.destroy(); } catch (e) {}
    return pages;
  }
  async function parseStatement(file) {
    if (typeof BA === 'undefined') throw new Error('ba-core.js не загружен');
    var buf = await file.arrayBuffer();
    var ext = String(file.name).split('.').pop().toLowerCase();
    var isPdf = (ext === 'pdf');
    if (!isPdf && buf.byteLength >= 5) {
      var h = new Uint8Array(buf, 0, 5);
      if (h[0] === 0x25 && h[1] === 0x50 && h[2] === 0x44 && h[3] === 0x46 && h[4] === 0x2D) isPdf = true;
    }
    if (!isPdf && (ext === 'xlsx' || ext === 'xls')) return null;
    var textPages = [];
    if (isPdf) { textPages = await extractPdf(buf); }
    else {
      var dec = BA.decodeText(new Uint8Array(buf));
      textPages = [dec && dec.text != null ? dec.text : String(dec || '')];
    }
    var rawText = textPages.join('\n');
    var det = BA.detect(rawText, file.name);
    if (!det || !det.format) return null;
    var parser = BA.getParser(det.format);
    if (!parser) return null;
    var res = parser.parse(textPages, {});
    var ops = (res.ops || []).map(function (o) {
      var dir = (o.direction === 'credit' || o.direction === 'in') ? 'in' : 'out';
      return {
        date: normDate(o.date),
        amount: Number(o.amount) || 0,
        direction: dir,
        counterparty: o.counterparty || '',
        counterpartyInn: o.counterpartyInn || '',
        purpose: o.purpose || '',
        isOwn: false
      };
    });
    if (!ops.length) return null;
    var dFrom = null, dTo = null;
    for (var j = 0; j < ops.length; j++) {
      var dd = ops[j].date;
      if (!dd) continue;
      if (!dFrom || dd < dFrom) dFrom = dd;
      if (!dTo || dd > dTo) dTo = dd;
    }
    var hd = res.header || {};
    return {
      inn: hd.clientInn || '',
      name: hd.clientName || '',
      bank: hd.bank || '',
      account: hd.account || '',
      dateFrom: dFrom || '',
      dateTo: dTo || '',
      openingBalance: 0,
      closingBalance: 0,
      operations: ops,
      declaredRevenue: 0,
      source: 'upload',
      sourceName: file.name,
      bankFormat: det.format || ''
    };
  }
  form.addEventListener('submit', function (ev) {
    var input = document.getElementById('statement');
    if (!input || !input.files || !input.files.length) return;
    var file = input.files[0];
    ev.preventDefault();
    var msg = document.getElementById('stmt-msg');
    if (msg) msg.textContent = 'Разбор выписки в браузере…';
    parseStatement(file).then(function (stmt) {
      if (stmt) document.getElementById('statementJson').value = JSON.stringify(stmt);
      form.submit();
    }).catch(function (e) {
      if (msg) msg.textContent = 'Браузерный разбор не удался: ' + (e && e.message ? e.message : e) + '. Пробую серверный разбор…';
      form.submit();
    });
  });
})();
</script>
"@
    return (Get-PageShell -Title 'Новая проверка' -Content $content -Active 'home')
}

function Build-NotFoundPage {
    $content = '<div class="card"><h2>Не найдено</h2><p>Проверка с указанным идентификатором не существует.</p><p><a class="btn btn-ghost" href="/">На главную</a></p></div>'
    return (Get-PageShell -Title 'Не найдено' -Content $content)
}

function Build-ErrorPage {
    param([string]$Message)
    $content = '<div class="card"><h2>Ошибка</h2><div class="err">' + (Get-HtmlEncoded $Message) + '</div><p><a class="btn btn-ghost" href="/">На главную</a></p></div>'
    return (Get-PageShell -Title 'Ошибка' -Content $content)
}

# Шаг «Уточнение данных»: организация уже определена, показаны ЕИО и учредители.
# Для лиц без даты рождения — поля ввода; можно продолжить без дат.
function Build-PersonsFormPage {
    param(
        [string]$Token = '',
        [string]$Inn = '',
        [string]$SubjectName = '',
        [object[]]$Persons = @(),
        [bool]$WithStatement = $false
    )

    $rows = ''
    $i = 0
    foreach ($p in @($Persons)) {
        if ($null -eq $p) { continue }
        $roleText = 'учредитель'
        if ([string]$p.role -eq 'director') { $roleText = 'руководитель (ЕИО)' }
        $bdCell = ''
        if ($p.birthKnown -and $p.birthDate) {
            $bdCell = '<b>' + (Get-HtmlEncoded ([string]$p.birthDate)) + '</b>'
            if ($p.birthFromOpen) { $bdCell += '<div class="small">найдено по ФИО, требует подтверждения</div>' }
            else { $bdCell += '<div class="small">уже известна</div>' }
        } else {
            $bdCell = '<input type="date" name="birth_' + $i + '" value="" style="padding:5px 6px;font-size:13px">' +
                      '<input type="hidden" name="pkey_' + $i + '" value="' + (Get-HtmlEncoded ([string]$p.key)) + '">'
        }
        $rows += '<tr><td>' + (Get-HtmlEncoded ([string]$p.fio)) + '</td><td>' + $roleText + '</td><td>' + (Get-HtmlEncoded ([string]$p.inn)) + '</td><td>' + $bdCell + '</td></tr>'
        $i++
    }

    $subjHtml = ''
    if ($SubjectName -or $Inn) {
        $subjHtml = '<div class="small" style="margin-bottom:10px">Организация: <b>' + (Get-HtmlEncoded $SubjectName) + '</b> · ИНН ' + (Get-HtmlEncoded $Inn) + '</div>'
    }
    $stmtNote = ''
    if ($WithStatement) { $stmtNote = '<div class="note">Выписка приложена — она будет учтена в итоговом отчёте.</div>' }

    $content = @"
<div class="card">
  <h2 style="margin-top:0">Уточнение данных для проверки</h2>
  $subjHtml
  <p class="muted">Организация определена, найдены связанные лица. Для полной проверки (перечень 115-ФЗ, реестр дисквалифицированных) нужна дата рождения. Если даты нет под рукой — нажмите «Продолжить без дат»: эти проверки будут помечены «не проверено».</p>
  $stmtNote
  <form method="post" action="/persons">
    <input type="hidden" name="token" value="$([System.Net.WebUtility]::HtmlEncode($Token))">
    <table>
      <tr><th>ФИО</th><th style="width:22%">Роль</th><th style="width:20%">ИНН</th><th style="width:32%">Дата рождения</th></tr>
      $rows
    </table>
    <div style="margin-top:16px;display:flex;gap:10px;flex-wrap:wrap">
      <button type="submit" class="btn-primary" style="width:auto">Продолжить проверку</button>
      <button type="submit" name="skip" value="1" class="btn btn-ghost">Продолжить без дат</button>
    </div>
  </form>
  <p class="legal-back"><a class="btn btn-ghost btn-sm" href="/">На главную</a></p>
</div>
"@
    return (Get-PageShell -Title 'Уточнение данных' -Content $content)
}

function Get-ZoneClass {
    param([string]$Zone)
    switch ($Zone) {
        'low'    { return 'zone-low' }
        'medium' { return 'zone-medium' }
        'high'   { return 'zone-high' }
        'stop'   { return 'zone-stop' }
    }
    return 'zone-low'
}

function Build-CheckPage {
    param($Check)

    $v = $Check.verdict
    if ($null -eq $v) {
        return (Get-PageShell -Title 'Проверка' -Content '<div class="card">Проверка не завершена.</div>')
    }

    # После чтения из JSON одиночный элемент перестаёт быть массивом:
    # .Count тогда возвращает число полей объекта. Нормализуем коллекции.
    $v.persons = ConvertTo-List $v.persons
    $v.fired = ConvertTo-List $v.fired
    $v.clean = ConvertTo-List $v.clean
    $v.notChecked = ConvertTo-List $v.notChecked
    $v.notApplicable = ConvertTo-List $v.notApplicable
    $v.advice = ConvertTo-List $v.advice
    $v.stopFactors = ConvertTo-List $v.stopFactors

    $zone = [string]$v.zone
    $zoneName = Format-ZoneName $zone
    $zoneClass = Get-ZoneClass $zone

    # ---------- шаги ----------
    $hasStop = ($zone -eq 'stop')
    $steps = @"
<div class="steps">
  <div class="step $(if ($hasStop) { 'stop' } else { 'done' })">1 · Юрлицо<br>$(if ($hasStop) { 'стоп-фактор' } else { 'пройдено' })</div>
  <div class="step $(if ($hasStop) { 'stop' } else { 'done' })">2 · Физлица<br>$(if ($hasStop) { 'не выполнялось' } elseif ($v.persons.Count -gt 0) { $v.persons.Count.ToString() + ' чел.' } else { 'нет лиц' })</div>
  <div class="step $(if ($hasStop) { 'stop' } elseif ($null -ne $v.statement -and $v.statement.available) { 'done' } else { '' })">3 · Выписка<br>$(if ($hasStop) { 'не выполнялось' } elseif ($null -ne $v.statement -and $v.statement.available) { 'проанализирована' } else { 'не предоставлена' })</div>
  <div class="step active">4 · Вердикт<br>$zoneName</div>
</div>
"@

    # ---------- шапка вердикта ----------
    $scoreBlock = ''
    if ($hasStop) {
        $scoreBlock = '<div class="score-row"><span class="badge zone-stop" style="font-size:15px;padding:6px 16px">СТОП</span><div><b>Проверка прекращена: сработал стоп-фактор</b><div class="small">Скоринг не рассчитывался</div></div></div>'
    } else {
        $scoreBlock = '<div class="score-row"><span class="score-big">' + [string]$v.score + '</span><span class="muted" style="font-size:18px">/ 100</span><span class="badge ' + $zoneClass + '" style="font-size:14px;padding:5px 14px">' + (Get-HtmlEncoded $zoneName) + '</span></div>'
        if ($v.coverageApplied) {
            $scoreBlock += '<div class="note">Поправка на полноту: часть источников недоступна, балл поднят до нижней границы средней зоны.</div>'
        }
    }

    $subjectName = ''
    if ($null -ne $v.subject) { $subjectName = $v.subject.name }
    $inn = [string]$v.inn

    $head = @"
<div class="card">
  <div class="small">Отчёт № $($v.verdictId) · $(Format-DateRu $v.checkedAt) · методика $($v.methodVersion)</div>
  <h2 style="margin-top:6px">$([System.Net.WebUtility]::HtmlEncode($subjectName))</h2>
  <div class="small">ИНН $inn</div>
  $scoreBlock
</div>
"@

    # ---------- стоп-факторы ----------
    $stopsBlock = ''
    if ($hasStop -and $v.stopFactors.Count -gt 0) {
        $rows = ''
        foreach ($s in $v.stopFactors) {
            $rows += "<tr><td><b>$([System.Net.WebUtility]::HtmlEncode($s.code))</b></td><td>$([System.Net.WebUtility]::HtmlEncode($s.title))</td><td>$([System.Net.WebUtility]::HtmlEncode($s.fact))</td><td>$([System.Net.WebUtility]::HtmlEncode($s.source))</td></tr>"
        }
        $stopsBlock = "<div class=`"card`"><h3 style=`"margin-top:0`">Стоп-факторы</h3><table><tr><th style=`"width:8%`">Код</th><th style=`"width:30%`">Основание</th><th>Факт</th><th style=`"width:18%`">Источник</th></tr>$rows</table></div>"
    }

    # ---------- описание организации и основные показатели ----------
    $orgBlock = ''
    if ($null -ne $v.subject) {
        $s = $v.subject
        $sType = [string](Get-Prop $s 'type')
        $sIsIp = ($sType -eq 'ip' -or $sType -eq 'ie')
        $sOgrn = [string](Get-Prop $s 'ogrn')
        $sKpp = [string](Get-Prop $s 'kpp')
        $sInn = [string](Get-Prop $s 'inn')
        if (-not $sInn) { $sInn = $inn }
        $sStatus = [string](Get-Prop $s 'statusText')
        if (-not $sStatus) {
            $stCode = [string](Get-Prop $s 'status')
            if ($stCode -eq 'ACTIVE') { $sStatus = 'Действующая' }
            elseif ($stCode -eq 'LIQUIDATING') { $sStatus = 'В стадии ликвидации' }
            elseif ($stCode -eq 'LIQUIDATED') { $sStatus = 'Прекратила деятельность' }
            else { $sStatus = '—' }
        }
        $sRegRaw = [string](Get-Prop $s 'registrationDate')
        $sRegTxt = Format-DateRu $sRegRaw
        $sAddress = [string](Get-Prop $s 'address')
        if (-not $sAddress) { $sAddress = '—' }
        $addrLabel = 'Юридический адрес'
        if ($sIsIp) { $addrLabel = 'Адрес' }
        $sOkved = [string](Get-Prop $s 'okved')
        $sOkvedName = [string](Get-Prop $s 'okvedName')
        $okvedTxt = '—'
        if ($sOkved -or $sOkvedName) {
            $okvedTxt = Get-HtmlEncoded $sOkved
            if ($sOkved -and $sOkvedName) { $okvedTxt += ' ' }
            $okvedTxt += Get-HtmlEncoded $sOkvedName
        }
        $sDirFio = [string](Get-Prop $s 'directorFio')
        $sDirInn = [string](Get-Prop $s 'directorInn')
        if ($sIsIp) {
            $dirCell = '<span class="small">Не применяется для ИП</span>'
        } elseif ($sDirFio) {
            $dirCell = Get-HtmlEncoded $sDirFio
            if ($sDirInn) { $dirCell += '<br><span class="small">ИНН ' + (Get-HtmlEncoded $sDirInn) + '</span>' }
        } else {
            $dirCell = '—'
        }
        $ogrnLabel = 'ОГРН'
        if ($sIsIp) { $ogrnLabel = 'ОГРНИП' }
        $ogrnCell = '—'
        if ($sOgrn) {
            $ogrnCell = Get-HtmlEncoded $sOgrn
            if ($sRegTxt -ne '—') { $ogrnCell += '<br><span class="small">от ' + (Get-HtmlEncoded $sRegTxt) + '</span>' }
        }
        $innKpp = Get-HtmlEncoded $sInn
        if ($sKpp) { $innKpp += ' / ' + (Get-HtmlEncoded $sKpp) }

        # учредители: ФИО или наименование, доля, ИНН
        $flList = @()
        $flV = Get-Prop $s 'founders'
        if ($null -ne $flV) { $flList = @($flV) }
        $fItems = @()
        foreach ($f in $flList) {
            if ($null -eq $f) { continue }
            $ft = [string](Get-Prop $f 'type')
            $fname = ''; $finn = ''
            if ($ft -eq 'person') {
                $fname = [string](Get-Prop $f 'fio')
                $finn = [string](Get-Prop $f 'inn')
            } else {
                $fname = [string](Get-Prop $f 'name')
                $finn = [string](Get-Prop $f 'innLegal')
            }
            if (-not $fname) { continue }
            $fshare = Get-Prop $f 'share'
            $item = Get-HtmlEncoded $fname
            if ($null -ne $fshare -and [double]$fshare -gt 0) {
                $item += ' — ' + ([double]$fshare).ToString('0.##') + '%'
            }
            if ($finn) { $item += '<br><span class="small">ИНН ' + (Get-HtmlEncoded $finn) + '</span>' }
            $fItems += $item
        }
        if ($fItems.Count -gt 0) { $foundersCell = ($fItems -join '<br>') }
        elseif ($sIsIp) { $foundersCell = '<span class="small">Не применяется для ИП</span>' }
        else { $foundersCell = '<span class="small">Сведений нет</span>' }

        $empVal = Get-Prop $s 'employees'
        if ($sIsIp) { $empCell = '<span class="small">не применимо (ИП)</span>' }
        elseif ($null -ne $empVal -and [double]$empVal -gt 0) { $empCell = [string]([int]$empVal) + '<br><span class="small">среднесписочная</span>' }
        else { $empCell = '<span class="small">нет данных</span>' }

        $capVal = Get-Prop $s 'charterCapital'
        if ($null -ne $capVal -and [double]$capVal -gt 0) { $capCell = Get-HtmlEncoded (Format-MoneyWhole $capVal) }
        else { $capCell = '—' }

        $massVal = Get-Prop $s 'massDirector'
        if ($sIsIp) { $massCell = '<span class="small">не применимо (ИП)</span>' }
        elseif ($null -ne $massVal -and [int]$massVal -gt 0) {
            $massCell = [string]([int]$massVal)
            if ([int]$massVal -gt 1) { $massCell += '<br><span class="small">признак массовости</span>' }
            else { $massCell += '<br><span class="small">по данным карточки</span>' }
        } else { $massCell = '—' }

        $linkedCount = 0
        $lkV = Get-Prop $s 'linkedOrgs'
        if ($null -ne $lkV) { foreach ($g in @($lkV)) { if ($null -ne $g) { $linkedCount++ } } }
        $linkedCell = [string]$linkedCount
        if ($linkedCount -eq 0) { $linkedCell = '<span class="small">не выявлено</span>' }

        $orgSummaryHtml = Get-HtmlEncoded (Get-OrgSummaryText $s)
        $orgRows1 = @"
      <div class="org-row"><div class="org-k">$ogrnLabel</div><div class="org-v">$ogrnCell</div></div>
      <div class="org-row"><div class="org-k">Руководитель</div><div class="org-v">$dirCell</div></div>
      <div class="org-row"><div class="org-k">$addrLabel</div><div class="org-v">$(Get-HtmlEncoded $sAddress)</div></div>
      <div class="org-row"><div class="org-k">Основной вид деятельности</div><div class="org-v">$okvedTxt</div></div>
"@
        $orgRows2 = @"
      <div class="org-row"><div class="org-k">ИНН / КПП</div><div class="org-v">$innKpp</div></div>
      <div class="org-row"><div class="org-k">Учредители</div><div class="org-v">$foundersCell</div></div>
      <div class="org-row"><div class="org-k">Численность</div><div class="org-v">$empCell</div></div>
      <div class="org-row"><div class="org-k">Уставный капитал</div><div class="org-v">$capCell</div></div>
"@
        $orgRows3 = @"
      <div class="org-row"><div class="org-k">Статус</div><div class="org-v">$(Get-HtmlEncoded $sStatus)</div></div>
      <div class="org-row"><div class="org-k">Дата регистрации</div><div class="org-v">$(Get-HtmlEncoded $sRegTxt)</div></div>
      <div class="org-row"><div class="org-k">Организаций под руководством</div><div class="org-v">$massCell</div></div>
      <div class="org-row"><div class="org-k">Связанные организации</div><div class="org-v">$linkedCell</div></div>
"@
        $orgTiles = ''
        foreach ($ind in (Get-OrgKeyIndicators $s)) {
            if ($null -eq $ind) { continue }
            $orgTiles += '<div class="tile org-tile"><div class="cap">' + (Get-HtmlEncoded ([string]$ind.label)) +
                '</div><div class="n">' + (Get-HtmlEncoded ([string]$ind.value)) +
                '</div><div class="sub">' + (Get-HtmlEncoded ([string]$ind.sub)) + '</div></div>'
        }
        $orgBlock = @"
<div class="card">
  <h3 style="margin-top:0">Описание организации и основные показатели</h3>
  <div class="org-summary">$orgSummaryHtml</div>
  <div class="org-req">
    <div class="org-col">$orgRows1</div>
    <div class="org-col">$orgRows2</div>
    <div class="org-col">$orgRows3</div>
  </div>
  <h4 class="org-subtitle">Основные показатели</h4>
  <div class="grid4">$orgTiles</div>
</div>
"@
    }

    # ---------- лизинг ----------
    $leasingBlock = ''
    $lz = $null
    if ($null -ne $v.subject) { $lz = Get-Prop $v.subject 'leasing' }
    if ($null -ne $lz) {
        $lzItems = @()
        foreach ($it in (Get-PropList $lz 'items')) { if ($null -ne $it) { $lzItems += $it } }
        $lzTotal = [int](Get-Prop $lz 'totalConcluded')
        $lzActive = [int](Get-Prop $lz 'active')
        $lzStopped = [int](Get-Prop $lz 'stopped')
        $lzEarly = [int](Get-Prop $lz 'earlyStopped')
        $lzSrc = [string](Get-Prop $lz 'source')
        $maxEnd = $null
        foreach ($it in $lzItems) {
            $ed = ConvertTo-DateOrNull ([string](Get-Prop $it 'endDate'))
            if ($null -ne $ed -and ($null -eq $maxEnd -or $ed -gt $maxEnd)) { $maxEnd = $ed }
        }
        $termVal = '—'
        if ($null -ne $maxEnd) { $termVal = 'до ' + $maxEnd.ToString('dd.MM.yyyy') }
        $lessorNames = @(); $hiddenCnt = 0
        foreach ($it in $lzItems) {
            if ([bool](Get-Prop $it 'lessorHidden')) { $hiddenCnt++; continue }
            $ln = [string](Get-Prop $it 'lessorName')
            if ($ln -and ($lessorNames -notcontains $ln)) { $lessorNames += $ln }
        }
        $lessorText = '—'
        if ($lessorNames.Count -gt 0) { $lessorText = ($lessorNames -join '; ') }
        elseif ($hiddenCnt -gt 0) { $lessorText = 'Сведения скрыты (ПП РФ №5)' }
        $lzSub = 'по данным Федресурса'
        if ($lzEarly -gt 0) { $lzSub = 'досрочно: ' + $lzEarly }
        $lzTiles = '<div class="grid4">' +
            '<div class="tile org-tile"><div class="cap">Всего заключено</div><div class="n">' + $lzTotal + '</div><div class="sub">договоров лизинга</div></div>' +
            '<div class="tile org-tile"><div class="cap">Действующих</div><div class="n">' + $lzActive + '</div><div class="sub">без прекращения</div></div>' +
            '<div class="tile org-tile"><div class="cap">Прекращённых</div><div class="n">' + $lzStopped + '</div><div class="sub">' + (Get-HtmlEncoded $lzSub) + '</div></div>' +
            '<div class="tile org-tile"><div class="cap">Срок</div><div class="n" style="font-size:16px">' + (Get-HtmlEncoded $termVal) + '</div><div class="sub">максимальный срок действующих</div></div>' +
            '</div>'
        $lzAlert = ''
        if ($lzEarly -gt 0) { $lzAlert += '<div class="err"><b>АЛЯРМ: досрочное прекращение лизинга.</b> Прекращено ранее предусмотренного срока: ' + $lzEarly + '.</div>' }
        $lzCheckoStops = [int](Get-Prop $lz 'checkoStops')
        if ($lzCheckoStops -gt 0 -and $lzEarly -eq 0) {
            $sd = (Get-PropList $lz 'checkoStopDates')
            $noteTxt = 'По ЧЕККО прекращено договоров: ' + $lzCheckoStops
            if ($sd.Count -gt 0) { $noteTxt += ' (даты: ' + (@($sd | ForEach-Object { Format-DateRu $_ }) -join ', ') + ')' }
            $noteTxt += '. Детали и предусмотренный срок в API-ASSIST не получены — проверьте на Федресурсе.'
            $lzAlert += '<div class="note">' + (Get-HtmlEncoded $noteTxt) + '</div>'
        }
        $lzRows = ''
        foreach ($it in $lzItems) {
            $cn = [string](Get-Prop $it 'contractNumber')
            if (-not $cn) { $cn = [string](Get-Prop $it 'messageNumber') }
            $cd = [string](Get-Prop $it 'contractDate')
            $docTxt = Get-HtmlEncoded $cn
            if ($cd) { $docTxt += '<br><span class="small">от ' + (Get-HtmlEncoded (Format-DateRu $cd)) + '</span>' }
            $sdIt = [string](Get-Prop $it 'startDate'); $edIt = [string](Get-Prop $it 'endDate')
            $termTxt = (Get-HtmlEncoded (Format-DateRu $sdIt)) + ' — ' + (Get-HtmlEncoded (Format-DateRu $edIt))
            $st = [string](Get-Prop $it 'status')
            $early = [bool](Get-Prop $it 'early')
            $stopD = [string](Get-Prop $it 'stopDate')
            $stTxt = 'действует'; $stCls = 'zone-low'
            $ckIt = [string](Get-Prop $it 'closeKind')
            if ($st -ne 'active' -or $stopD) {
                if ($early -or $ckIt -eq 'early') { $stTxt = 'прекращён досрочно'; $stCls = 'zone-stop' }
                elseif ($ckIt -eq 'planned') { $stTxt = 'Плановое завершение ДЛ'; $stCls = 'zone-low' }
                else { $stTxt = 'прекращён'; $stCls = 'zone-high' }
            }
            if ($st -eq 'expired' -and -not $stopD -and -not $early) { $stTxt = 'истёк срок'; $stCls = 'zone-medium' }
            if ($stopD) { $termTxt += '<br><span class="small">прекращён: ' + (Get-HtmlEncoded (Format-DateRu $stopD)) + '</span>' }
            $ln = [string](Get-Prop $it 'lessorName')
            if ([bool](Get-Prop $it 'lessorHidden') -or -not $ln) { $ln = 'Сведения скрыты (ПП РФ №5)' }
            elseif ([bool](Get-Prop $it 'lessorByContract')) { $ln += ' (определено по номеру ДФА)' }
            $lzRows += '<tr><td>' + $docTxt + '</td><td>' + $termTxt + '</td><td><span class="badge ' + $stCls + '">' + $stTxt + '</span></td><td>' + (Get-HtmlEncoded $ln) + '</td></tr>'
        }
        $lzTable = ''
        if ($lzRows) {
            $lzTable = '<div class="table-scroll"><table><tr><th style="width:22%">Договор</th><th style="width:27%">Срок</th><th style="width:17%">Статус</th><th>Лизинговая компания</th></tr>' + $lzRows + '</table></div>'
        }
        $leasingBlock = '<div class="card"><h3 style="margin-top:0">Лизинг</h3>' + $lzAlert + $lzTiles +
            '<div class="org-summary" style="margin-top:12px"><b>Лизинговая компания:</b> ' + (Get-HtmlEncoded $lessorText) + '</div>' +
            $lzTable + '<div class="small" style="margin-top:6px">Источник: ' + (Get-HtmlEncoded $lzSrc) + '; Федресурс (ЕФРСФДЮЛ).</div></div>'
    }

    # ---------- связанные лица ----------
    $personsBlock = ''
    if ($v.persons.Count -gt 0) {
        $rows = ''
        foreach ($p in @($v.persons)) {
            $pZone = '—'; $pScore = '—'; $pClass = ''
            if ($p.stopFactors.Count -gt 0) { $pZone = 'Стоп'; $pClass = 'zone-stop' }
            elseif ($p.indicators.Count -gt 0) {
                $psc = Get-ScoreResult -IndicatorResults $p.indicators -Coverage 1.0
                $pZone = Format-ZoneName $psc.zone
                $pScore = [string]$psc.score
                $pClass = Get-ZoneClass $psc.zone
            }
            $roleText = $p.role
            if ($p.role -eq 'director') { $roleText = 'руководитель' }
            elseif ($p.role -eq 'founder') { $roleText = 'учредитель' }
            $bdRaw = [string]$p.birthDate
            $bdCell = ''
            if ($bdRaw) {
                $bdCell = [System.Net.WebUtility]::HtmlEncode($bdRaw)
            } else {
                # даты рождения нет — можно указать и перепроверить (POST /recheck)
                $pidVal = [string]$p.personId
                if (-not $pidVal) {
                    if ($p.inn) { $pidVal = 'INN:' + [string]$p.inn }
                    else { $pidVal = 'P:' + (Get-Sha256 ([string]$p.fio)).Substring(0,12) }
                }
                $bdCell = '<form method="post" action="/recheck" style="margin:0;display:flex;gap:6px;align-items:center">' +
                          '<input type="hidden" name="inn" value="' + (Get-HtmlEncoded $inn) + '">' +
                          '<input type="hidden" name="personId" value="' + (Get-HtmlEncoded $pidVal) + '">' +
                          '<input type="date" name="birthDate" required style="padding:3px 5px;font-size:12px">' +
                          '<button type="submit" class="btn btn-ghost btn-sm" style="padding:4px 8px;font-size:12px">Проверить</button>' +
                          '</form>'
            }
            $badge = ''
            if ($pZone -ne '—') { $badge = '<span class="badge ' + $pClass + '">' + (Get-HtmlEncoded $pZone) + '</span>' }
            $rows += "<tr><td>$([System.Net.WebUtility]::HtmlEncode($p.fio))</td><td>$roleText</td><td>$bdCell</td><td>$pScore</td><td>$badge</td></tr>"
        }
        $personsBlock = "<div class=`"card`"><h3 style=`"margin-top:0`">Связанные физические лица</h3><table><tr><th>ФИО</th><th style=`"width:16%`">Роль</th><th style=`"width:16%`">Дата рождения</th><th style=`"width:10%`">Балл</th><th style=`"width:18%`">Зона</th></tr>$rows</table></div>"
    }

    # ---------- проверка физических лиц по источникам (live) ----------
    $personSourcesBlock = ''
    $psRows = ''
    foreach ($p in @($v.persons)) {
        $psrcList = @()
        if ($null -ne $p.sources) { $psrcList = @($p.sources) }
        foreach ($s in $psrcList) {
            if ($null -eq $s) { continue }
            $stCode = [string]$s.status
            $stTxt = 'не проверялось'
            $stCls = ''
            if ($stCode -eq 'found') { $stTxt = 'выявлено'; $stCls = ' style="color:#8E1F1F;font-weight:600"' }
            elseif ($stCode -eq 'not_found') { $stTxt = 'не выявлено' }
            elseif ($stCode -eq 'error') { $stTxt = 'ошибка источника'; $stCls = ' style="color:#C77700"' }
            $detailHtml = [System.Net.WebUtility]::HtmlEncode([string]$s.detail)
            if ([string]$s.link) {
                $lk = [System.Net.WebUtility]::HtmlEncode([string]$s.link)
                $detailHtml += '<div class="small"><a href="' + $lk + '" target="_blank" rel="noopener">' + $lk + '</a></div>'
            }
            $psRows += '<tr><td>' + [System.Net.WebUtility]::HtmlEncode([string]$p.fio) + '</td><td>' +
                [System.Net.WebUtility]::HtmlEncode([string]$s.title) + '</td><td' + $stCls + '>' + $stTxt +
                '</td><td>' + $detailHtml + '</td></tr>'
        }
    }
    if ($psRows) {
        $personSourcesBlock = '<div class="card"><h3 style="margin-top:0">Проверка физических лиц по источникам</h3>' +
            '<div class="table-scroll"><table><tr><th style="width:20%">ФИО</th><th style="width:22%">Источник</th><th style="width:14%">Результат</th><th>Подробности</th></tr>' +
            $psRows + '</table></div></div>'
    }

    # ---------- учредители (из карточки организации: ЕГРЮЛ / ЧЕККО) ----------
    $foundersBlock = ''
    $foundersList = @()
    if ($null -ne $v.subject) {
        $fl = Get-Prop $v.subject 'founders'
        if ($null -ne $fl) { $foundersList = @($fl) }
    }
    $frows = ''
    foreach ($f in $foundersList) {
        if ($null -eq $f) { continue }
        $ftype = [string](Get-Prop $f 'type')
        $fname = ''; $finn = ''
        if ($ftype -eq 'person') { $fname = [string](Get-Prop $f 'fio'); $finn = [string](Get-Prop $f 'inn') }
        else { $fname = [string](Get-Prop $f 'name'); $finn = [string](Get-Prop $f 'innLegal') }
        if (-not $fname) { continue }
        $share = Get-Prop $f 'share'
        $shareTxt = ''
        if ($null -ne $share -and [double]$share -gt 0) { $shareTxt = ([double]$share).ToString('0.##') + '%' }
        $typeTxt = 'физлицо'; if ($ftype -ne 'person') { $typeTxt = 'юрлицо' }
        $frows += '<tr><td>' + (Get-HtmlEncoded $fname) + '</td><td>' + $typeTxt + '</td><td>' + (Get-HtmlEncoded $finn) + '</td><td>' + $shareTxt + '</td></tr>'
    }
    if ($frows) {
        $foundersBlock = '<div class="card"><h3 style="margin-top:0">Учредители</h3><table><tr><th>Учредитель</th><th style="width:12%">Тип</th><th style="width:22%">ИНН</th><th style="width:10%">Доля</th></tr>' + $frows + '</table></div>'
    }

    # ---------- возможные бенефициары (учредители-физлица из карточки организации) ----------
    # Показывается сразу после блока «Учредители». Для записей журнала,
    # сохранённых до появления verdict.beneficiaries, список строится по founders.
    $beneficiariesBlock = ''
    $beneList = Get-Prop $v 'beneficiaries'
    if ($null -eq $beneList) { $beneList = @(Find-Beneficiaries -Statement $null -Company $v.subject) }
    $beneRows = ''
    foreach ($b in @($beneList)) {
        if ($null -eq $b) { continue }
        $bname = [string](Get-Prop $b 'name')
        if (-not $bname) { continue }
        $binn = [string](Get-Prop $b 'inn')
        $breason = [string](Get-Prop $b 'reason')
        $beneRows += '<tr><td>' + (Get-HtmlEncoded $bname) + '</td><td>' + (Get-HtmlEncoded $binn) + '</td><td>' + (Get-HtmlEncoded $breason) + '</td></tr>'
    }
    if ($beneRows) {
        $beneficiariesBlock = '<div class="card"><h3 style="margin-top:0">Возможные бенефициары</h3><table><tr><th>Кандидат</th><th style="width:22%">ИНН</th><th style="width:40%">Основание</th></tr>' + $beneRows + '</table><p class="small" style="margin:8px 0 0">Определяются из учредителей организации (физические лица) по данным карточки ЕГРЮЛ / ЧЕККО; доля — в уставном капитале.</p></div>'
    }

    # ---------- связанные компании (группа): тот же руководитель / учредители ----------
    # Строится из subject.linkedOrgs (карточка ЧЕККО); для записей журнала,
    # сохранённых до появления verdict.groupCompanies, используется запасной путь.
    $groupBlock = ''
    $grpList = Get-Prop $v 'groupCompanies'
    if ($null -eq $grpList) { $grpList = @(Get-GroupCompanies -Company $v.subject) }
    $grpRows = ''
    foreach ($g in @($grpList)) {
        if ($null -eq $g) { continue }
        $gname = [string](Get-Prop $g 'name')
        $ginn = [string](Get-Prop $g 'inn')
        $gogrn = [string](Get-Prop $g 'ogrn')
        if (-not $gname) { $gname = $ginn }
        if (-not $gname) { $gname = $gogrn }
        if (-not $gname) { continue }
        $grels = @()
        $grv = Get-Prop $g 'relations'
        if ($null -ne $grv) { $grels = @($grv) }
        $gstatus = [string](Get-Prop $g 'statusText')
        if (-not $gstatus) { $gstatus = '—' }
        $grpRows += '<tr><td>' + (Get-HtmlEncoded $gname) + '</td><td>' + (Get-HtmlEncoded $ginn) + '</td><td>' + (Get-HtmlEncoded ($grels -join '; ')) + '</td><td>' + (Get-HtmlEncoded $gstatus) + '</td></tr>'
    }
    if ($grpRows) {
        $groupBlock = '<div class="card"><h3 style="margin-top:0">Связанные компании (группа)</h3><table><tr><th>Компания</th><th style="width:14%">ИНН</th><th style="width:36%">Связь</th><th style="width:18%">Статус</th></tr>' + $grpRows + '</table><p class="small" style="margin:8px 0 0">Организации, связанные с проверяемой через её руководителя и учредителей (данные карточки ЕГРЮЛ / ЧЕККО); статусы уточняются по ЧЕККО.</p></div>'
    }

    # ---------- судебные споры (арбитраж): данные bank-checkup ----------
    $arbBlock = ''
    $arb = Get-Prop $v.subject 'arbitration'
    if ($null -ne $arb -and [bool](Get-Prop $arb 'checked')) {
        $arbRows = ''
        foreach ($c in (ConvertTo-List (Get-Prop $arb 'items'))) {
            if ($null -eq $c) { continue }
            $cnum = [string](Get-Prop $c 'number')
            $curl = [string](Get-Prop $c 'url')
            $crole = [string](Get-Prop $c 'role')
            $roleTxt = $crole
            if ($crole -match '(?i)defend|ответч') { $roleTxt = 'ответчик' }
            elseif ($crole -match '(?i)plain|ист') { $roleTxt = 'истец' }
            $numCell = Get-HtmlEncoded $cnum
            if ($curl) { $numCell = '<a href="' + (Get-HtmlEncoded $curl) + '" target="_blank" rel="noopener">' + (Get-HtmlEncoded $cnum) + '</a>' }
            $arbRows += '<tr><td>' + $numCell + '</td><td>' + (Get-HtmlEncoded (Format-DateRu ([string](Get-Prop $c 'date')))) + '</td><td>' + (Get-HtmlEncoded ([string](Get-Prop $c 'court'))) + '</td><td>' + (Get-HtmlEncoded $roleTxt) + '</td><td>' + (Format-Money ([double](Get-Prop $c 'claim'))) + '</td><td>' + (Get-HtmlEncoded ([string](Get-Prop $c 'outcome'))) + '</td></tr>'
        }
        if ($arbRows) {
            $defCntArb = [int](Get-Prop $arb 'defendantCount')
            $defSumArb = [double](Get-Prop $arb 'defendantSum')
            $defActArb = [int](Get-Prop $arb 'defendantActive')
            $plCntArb = [int](Get-Prop $arb 'plaintiffCount')
            $arbSummary = 'Всего дел: ' + [int](Get-Prop $arb 'total') + '; в качестве ответчика: ' + $defCntArb + ' на сумму ' + (Format-Money $defSumArb) + ' (в производстве: ' + $defActArb + '); в качестве истца: ' + $plCntArb + '.'
            $arbSrc = [string](Get-Prop $arb 'source')
            if (-not $arbSrc) { $arbSrc = 'bank-checkup' }
            $arbSrcTxt = $arbSrc
            if ($arbSrc -eq 'API-ASSIST') { $arbSrcTxt = 'API-ASSIST (агрегатор)' }
            $arbBlock = '<div class="card"><h3 style="margin-top:0">Судебные споры (арбитраж)</h3><p class="muted" style="margin:0 0 6px">' + (Get-HtmlEncoded $arbSummary) + '</p><div class="table-scroll"><table><tr><th>Дело</th><th style="width:10%">Дата</th><th style="width:22%">Суд</th><th style="width:10%">Роль</th><th style="width:16%">Сумма требований</th><th>Результат</th></tr>' + $arbRows + '</table></div><p class="small" style="margin:8px 0 0">Источник: ' + (Get-HtmlEncoded $arbSrcTxt) + '; картотека арбитражных дел.</p></div>'
        }
    }

    # ---------- исполнительные производства (ФССП): агрегатор API-ASSIST или bank-checkup ----------
    $fsspBlock = ''
    $enf = Get-Prop $v.subject 'enforcements'
    if ($null -ne $enf -and [bool](Get-Prop $enf 'checked')) {
        $enfRows = ''
        $enfAct = 0
        $enfStop = 0
        foreach ($e in (ConvertTo-List (Get-Prop $enf 'items'))) {
            if ($null -eq $e) { continue }
            $enum = [string](Get-Prop $e 'number')
            $edoc = [string](Get-Prop $e 'document')
            $numCell = Get-HtmlEncoded $enum
            if ($edoc -and $enum) { $numCell = '<span title="' + (Get-HtmlEncoded $edoc) + '">' + (Get-HtmlEncoded $enum) + '</span>' }
            $eSt = Format-EnforcementStatus $e
            $eStCode = [string](Get-Prop $e 'status')
            if ($eStCode -eq 'active') { $enfAct++ } elseif ($eStCode -eq 'stopped') { $enfStop++ }
            $enfRows += '<tr><td>' + $numCell + '</td><td>' + (Get-HtmlEncoded (Format-DateRu ([string](Get-Prop $e 'date')))) + '</td><td>' + (Get-HtmlEncoded ([string](Get-Prop $e 'department'))) + '</td><td>' + (Get-HtmlEncoded ([string](Get-Prop $e 'subject'))) + '</td><td>' + (Format-Money ([double](Get-Prop $e 'debt'))) + '</td><td>' + (Format-Money ([double](Get-Prop $e 'remaining'))) + '</td><td>' + (Get-HtmlEncoded $eSt) + '</td></tr>'
        }
        if ($enfRows) {
            $enfSum = ''
            if (($enfAct + $enfStop) -gt 0) { $enfSum = '; действующих: ' + $enfAct + '; окончено/прекращено: ' + $enfStop }
            $enfSummary = 'Всего производств: ' + [int](Get-Prop $enf 'total') + $enfSum + '; общая задолженность: ' + (Format-Money ([double](Get-Prop $enf 'totalDebt'))) + '; остаток задолженности: ' + (Format-Money ([double](Get-Prop $enf 'remainingDebt'))) + '.'
            $enfSrc = [string](Get-Prop $enf 'source')
            if (-not $enfSrc) { $enfSrc = 'bank-checkup' }
            $enfSrcTxt = $enfSrc
            if ($enfSrc -eq 'API-ASSIST') { $enfSrcTxt = 'API-ASSIST (агрегатор)' }
            $fsspBlock = '<div class="card"><h3 style="margin-top:0">Исполнительные производства (ФССП)</h3><p class="muted" style="margin:0 0 6px">' + (Get-HtmlEncoded $enfSummary) + '</p><div class="table-scroll fssp"><table><tr><th>Производство</th><th style="width:9%">Дата</th><th style="width:14%">Подразделение</th><th>Предмет исполнения</th><th style="width:10%">Сумма долга</th><th style="width:9%">Остаток</th><th style="width:22%">Дата, причина окончания или прекращения ИП (основание)</th></tr>' + $enfRows + '</table></div><p class="small" style="margin:8px 0 0">Источник: ' + (Get-HtmlEncoded $enfSrcTxt) + '; ФССП, исполнительные производства. Наведите на номер производства — документ-основание.</p></div>'
        }
    }

    # ---------- сработавшие индикаторы ----------
    $firedBlock = ''
    if ($v.fired.Count -gt 0) {
        $rows = ''
        foreach ($i in $v.fired) {
            $rows += "<tr><td><b>$($i.code)</b></td><td>$([System.Net.WebUtility]::HtmlEncode($i.title))</td><td>$([System.Net.WebUtility]::HtmlEncode($i.fact))</td><td>$([System.Net.WebUtility]::HtmlEncode($i.threshold))</td><td>$($i.p)</td></tr>"
        }
        $firedBlock = @"
<div class="card">
  <h3 style="margin-top:0">Сработавшие индикаторы <span class="muted" style="font-weight:normal">($($v.fired.Count))</span></h3>
  <div class="table-scroll"><table><tr><th style="width:7%">Код</th><th style="width:26%">Показатель</th><th>Факт</th><th style="width:18%">Порог</th><th style="width:6%">Вес</th></tr>$rows</table></div>
  <div class="small">Модель «счёт признаков»: балл = 20 × число значимых сработавших признаков (p ≥ 0,15), максимум 100. Слабые признаки идут в наблюдения и на балл не влияют.</div>
</div>
"@
    }

    # ---------- проверено и чисто ----------
    $cleanBlock = ''
    if ($v.clean.Count -gt 0) {
        $rows = ''
        foreach ($i in $v.clean) { $rows += "<tr><td><b>$($i.code)</b></td><td>$([System.Net.WebUtility]::HtmlEncode($i.title))</td><td>$([System.Net.WebUtility]::HtmlEncode($i.fact))</td></tr>" }
        $cleanBlock = @"
<div class="card">
  <h3 style="margin-top:0">Проверено, признак не выявлен <span class="muted" style="font-weight:normal">($($v.clean.Count))</span></h3>
  <div class="table-scroll"><table><tr><th style="width:7%">Код</th><th style="width:40%">Проверка</th><th>Факт</th></tr>$rows</table></div>
</div>
"@
    }

    # ---------- выписка ----------
    $stmtBlock = ''
    if ($null -ne $v.statement -and $v.statement.available) {
        $st = $v.statement
        # помесячная выручка: новый формат — по методике «Анализ банковской выписки»
        # (monthlyIn — очищенная выручка по оплате без НДС; monthlyExcluded — исключённые
        # поступления); старые записи журнала — прежний формат monthly.
        $monthlyBlock = ''
        $cr = $st.cleanRevenue
        $hasNewClean = ($null -ne (Get-Prop $cr 'monthlyIn'))
        $monthlyList = ConvertTo-List (Get-Prop $cr 'monthly')
        if ($hasNewClean) {
            $revScriptAdded = $false

            # --- блок «Очищенная выручка» ---
            $inList = ConvertTo-List (Get-Prop $cr 'monthlyIn')
            $inMonthsRows = ''
            foreach ($m in $inList) {
                if ($null -eq $m) { continue }
                $inMonthsRows += "<tr><td>$(Format-MonthDot ([string]$m.month))</td><td><b>$(Format-Money $m.sum)</b></td><td>$([int]$m.ops)</td></tr>"
            }
            if ($inMonthsRows) {
                $totalNet = [double]$cr.gross - [double]$cr.vat
                $inMonthsRows += "<tr><td><b>Всего</b></td><td><b>$(Format-Money $totalNet)</b></td><td><b>$($cr.inOpsCount)</b></td></tr>"
                $inMonthsHtml = "<table><tr><th>Месяц</th><th style=`"width:22%`">Сумма</th><th style=`"width:16%`">Операций</th></tr>$inMonthsRows</table>"
            } else {
                $inMonthsHtml = '<div class="muted" style="padding:12px">Нет данных.</div>'
            }

            $inOpsList = @()
            foreach ($o in (ConvertTo-List (Get-Prop $cr 'inOps'))) { if ($null -ne $o) { $inOpsList += $o } }
            $inOpsRows = ''
            foreach ($o in $inOpsList) {
                $oDate = Format-DateRu ([string](Get-Prop $o 'date'))
                if ($oDate -eq '—') { $oDate = '' }
                $oNetVal = Get-Prop $o 'net'
                if ($null -eq $oNetVal) { $oNetVal = Get-Prop $o 'amount' }
                $oNet = [double]$oNetVal
                $oCp = [string](Get-Prop $o 'counterparty'); if (-not $oCp) { $oCp = '—' }
                $oInn = [string](Get-Prop $o 'counterpartyInn'); if (-not $oInn) { $oInn = '—' }
                $oPurpose = [string](Get-Prop $o 'purpose'); if (-not $oPurpose) { $oPurpose = '—' }
                $inOpsRows += '<tr><td>' + (Get-HtmlEncoded $oDate) + '</td><td><b>+' + (Format-Money $oNet) + '</b></td><td>' +
                    (Get-HtmlEncoded $oCp) + '</td><td>' + (Get-HtmlEncoded $oInn) + '</td><td>' + (Get-HtmlEncoded $oPurpose) + '</td></tr>'
            }
            if ($inOpsRows) {
                $inOpsHtml = '<div class="table-scroll"><table><tr><th style="width:11%">Дата</th><th style="width:15%">Сумма</th><th style="width:22%">Контрагент</th><th style="width:14%">ИНН</th><th>Назначение</th></tr>' + $inOpsRows + '</table></div>'
            } else {
                $inOpsHtml = '<div class="muted" style="padding:12px">Нет операций.</div>'
            }

            if ($inList.Count -gt 0 -or $inOpsList.Count -gt 0) {
                $monthlyBlock += @"
<div class="rev-block">
  <div class="rev-head">
    <h3 style="margin:0">Очищенная выручка</h3>
    <div class="rev-tabs">
      <button type="button" class="rev-tab active" data-rev="in" data-view="months">По месяцам</button>
      <button type="button" class="rev-tab" data-rev="in" data-view="ops">По операциям</button>
    </div>
  </div>
  <div id="rev-in-months" class="rev-area">$inMonthsHtml</div>
  <div id="rev-in-ops" class="rev-area" style="display:none">$inOpsHtml</div>
</div>
"@
                $revScriptAdded = $true
            }

            # --- блок «Исключено из очищенной выручки» ---
            $exList = ConvertTo-List (Get-Prop $cr 'monthlyExcluded')
            $exMonthsRows = ''
            $exOpsTotal = 0
            foreach ($m in $exList) {
                if ($null -eq $m) { continue }
                $exOpsTotal += [int]$m.ops
                $exMonthsRows += "<tr><td>$(Format-MonthDot ([string]$m.month))</td><td>$(Format-Money $m.sum)</td><td>$([int]$m.ops)</td></tr>"
            }
            if ($exMonthsRows) {
                $exMonthsRows += "<tr><td><b>Всего</b></td><td><b>$(Format-Money $cr.excluded)</b></td><td><b>$exOpsTotal</b></td></tr>"
                $exMonthsHtml = "<table><tr><th>Месяц</th><th style=`"width:22%`">Сумма</th><th style=`"width:16%`">Операций</th></tr>$exMonthsRows</table>"
            } else {
                $exMonthsHtml = '<div class="muted" style="padding:12px">Нет данных.</div>'
            }

            $exOpsList = @()
            foreach ($o in (ConvertTo-List (Get-Prop $cr 'excludedOps'))) { if ($null -ne $o) { $exOpsList += $o } }
            $exOpsRows = ''
            foreach ($o in $exOpsList) {
                $oDate = Format-DateRu ([string](Get-Prop $o 'date'))
                if ($oDate -eq '—') { $oDate = '' }
                $oAmt = [double](Get-Prop $o 'amount')
                $oCp = [string](Get-Prop $o 'counterparty'); if (-not $oCp) { $oCp = '—' }
                $oInn = [string](Get-Prop $o 'counterpartyInn'); if (-not $oInn) { $oInn = '—' }
                $oPurpose = [string](Get-Prop $o 'purpose'); if (-not $oPurpose) { $oPurpose = '—' }
                $oReason = [string](Get-Prop $o 'reason')
                $exOpsRows += '<tr><td>' + (Get-HtmlEncoded $oDate) + '</td><td><b>+' + (Format-Money $oAmt) + '</b></td><td>' +
                    (Get-HtmlEncoded $oCp) + '</td><td>' + (Get-HtmlEncoded $oInn) + '</td><td>' + (Get-HtmlEncoded $oPurpose) + '</td><td>' +
                    (Get-HtmlEncoded $oReason) + '</td></tr>'
            }
            if ($exOpsRows) {
                $exOpsHtml = '<div class="table-scroll"><table><tr><th style="width:10%">Дата</th><th style="width:13%">Сумма</th><th style="width:18%">Контрагент</th><th style="width:12%">ИНН</th><th>Назначение</th><th style="width:20%">Причина исключения</th></tr>' + $exOpsRows + '</table></div>'
            } else {
                $exOpsHtml = '<div class="muted" style="padding:12px">Нет операций.</div>'
            }

            if ($exList.Count -gt 0 -or $exOpsList.Count -gt 0) {
                $monthlyBlock += @"
<div class="rev-block">
  <div class="rev-head">
    <h3 style="margin:0">Исключено из очищенной выручки</h3>
    <div class="rev-tabs">
      <button type="button" class="rev-tab active" data-rev="out" data-view="months">По месяцам</button>
      <button type="button" class="rev-tab" data-rev="out" data-view="ops">По операциям</button>
    </div>
  </div>
  <div id="rev-out-months" class="rev-area">$exMonthsHtml</div>
  <div id="rev-out-ops" class="rev-area" style="display:none">$exOpsHtml</div>
</div>
"@
                $revScriptAdded = $true
            }

            if ($revScriptAdded) {
                $monthlyBlock += @'

<script>
(function(){
  var buttons = document.querySelectorAll('.rev-tab');
  for (var i = 0; i < buttons.length; i++) {
    buttons[i].addEventListener('click', function(){
      var rev = this.getAttribute('data-rev');
      var view = this.getAttribute('data-view');
      var group = document.querySelectorAll('.rev-tab[data-rev="' + rev + '"]');
      for (var j = 0; j < group.length; j++) { group[j].classList.remove('active'); }
      this.classList.add('active');
      var m = document.getElementById('rev-' + rev + '-months');
      var o = document.getElementById('rev-' + rev + '-ops');
      if (m) { m.style.display = (view === 'months') ? '' : 'none'; }
      if (o) { o.style.display = (view === 'ops') ? '' : 'none'; }
    });
  }
})();
</script>
'@
            }
        } elseif ($monthlyList.Count -gt 0) {
            $mRows = ''
            foreach ($m in $monthlyList) {
                if ($null -eq $m) { continue }
                $mRows += "<tr><td>$(Format-MonthRu ([string]$m.month))</td><td>$(Format-Money $m.sumIn)</td><td>$(Format-Money $m.excluded)</td><td><b>$(Format-Money $m.cleanRevenue)</b></td></tr>"
            }
            $monthlyBlock = "<h3>Очищенная выручка поступлений по месяцам</h3>`n  <table><tr><th>Месяц</th><th style=`"width:22%`">Поступления</th><th style=`"width:18%`">Исключено</th><th style=`"width:22%`">Очищенная выручка</th></tr>$mRows</table>"
        }

        # кросс-проверка: новый формат @{incoming; outgoing}; старые записи журнала — массив
        $cc = $st.crossCheck
        $ccIn = Get-Prop $cc 'incoming'
        $ccOut = Get-Prop $cc 'outgoing'
        $ccLegacy = ($null -eq $ccIn -and $null -eq $ccOut)
        if ($ccLegacy) { $ccOut = $cc }
        # ConvertTo-List возвращает массив одним объектом (,@()), поэтому не через
        # конвейер с Where-Object (иначе список станет вложенным массивом).
        $ccInList = @()
        foreach ($x in (ConvertTo-List $ccIn)) { if ($null -ne $x) { $ccInList += $x } }
        $ccOutList = @()
        foreach ($x in (ConvertTo-List $ccOut)) { if ($null -ne $x) { $ccOutList += $x } }
        $crossBlock = ''
        if ($ccInList.Count -gt 0 -or $ccOutList.Count -gt 0) {
            $crossBlock = '<h3>Кросс-проверка контрагентов по рискам</h3>'
            $ccSections = @()
            if ($ccLegacy) { $ccSections += @{ title = ''; list = $ccOutList } }
            else {
                $ccSections += @{ title = 'ТОП-5 поступлений'; list = $ccInList }
                $ccSections += @{ title = 'ТОП-5 списаний'; list = $ccOutList }
            }
            foreach ($sec in $ccSections) {
                if (@($sec.list).Count -eq 0) { continue }
                if ($sec.title) { $crossBlock += "<h4 style=`"margin:14px 0 6px;font-size:14px;color:#16304A`">$([System.Net.WebUtility]::HtmlEncode($sec.title))</h4>" }
                $crossBlock += '<table><tr><th>Контрагент</th><th style="width:15%">ИНН</th><th style="width:18%">Сумма</th><th style="width:27%">Признаки</th></tr>'
                foreach ($c in $sec.list) {
                    $rt = [string]$c.riskText
                    if (-not $rt) { $rt = [string]($c.flags -join ', ') }
                    $cInn = [string]$c.inn
                    if (-not $cInn) { $cInn = '—' }
                    $crossBlock += "<tr><td>$([System.Net.WebUtility]::HtmlEncode($c.name))</td><td>$([System.Net.WebUtility]::HtmlEncode($cInn))</td><td>$(Format-MoneyShort $c.amount)</td><td>$([System.Net.WebUtility]::HtmlEncode($rt))</td></tr>"
                }
                $crossBlock += '</table>'
            }
        }
        $declaredRow = ''
        if ($cr.declaredRevenue -gt 0) {
            $declaredRow = "<tr><td>Отчётность по ГИР БО</td><td>$(Format-Money $cr.declaredRevenue)</td></tr><tr><td>Отношение выручки к отчётности</td><td><b>$($cr.ratio)</b></td></tr>"
        }
        # плитка, расшифровка и строки таблицы очищенной выручки:
        # новый формат (методика анализатора) либо старый (записи журнала до 2.3.0)
        $cleanTileLabel = 'Очищенная выручка (исключено ' + [math]::Round($cr.excludedShare*100,1) + '% поступлений)'
        $cleanSummary = ''
        $cleanRows = "<tr><td>Очищенная выручка</td><td><b>$(Format-Money $cr.cleanRevenue)</b></td></tr>"
        if ($hasNewClean) {
            $cleanTileLabel = 'Очищенная выручка'
            $bits = 'В выручке (с НДС): ' + (Format-Money $cr.gross)
            if ([double]$cr.vat -gt 0) { $bits += ' · НДС: −' + (Format-Money $cr.vat) }
            if ([double]$cr.deductionsSum -gt 0) { $bits += ' · возвраты/бонусы покупателям: −' + (Format-Money $cr.deductionsSum) }
            $bits += ' · очищенная выручка: ' + (Format-Money $cr.cleanRevenue)
            $cleanSummary = "<div class=`"note`">$bits</div>"
            $cleanRows = "<tr><td>В выручке (с НДС)</td><td>$(Format-Money $cr.gross)</td></tr>" +
                "<tr><td>НДС в выручке</td><td>$(Format-Money $cr.vat)</td></tr>" +
                "<tr><td>Возвраты и бонусы покупателям</td><td>$(Format-Money $cr.deductionsSum)</td></tr>" +
                "<tr><td>Очищенная выручка</td><td><b>$(Format-Money $cr.cleanRevenue)</b></td></tr>"
        }
        $stmtBlock = @"
<div class="card">
  <h3 style="margin-top:0">Анализ банковской выписки</h3>
  <div class="grid2">
    <div class="tile"><div class="n">$(Format-MoneyShort $st.metrics.sumIn)</div><div class="l">Кредитовый оборот · период $(Format-DateRu $st.dateFrom) — $(Format-DateRu $st.dateTo)</div></div>
    <div class="tile"><div class="n">$(Format-MoneyShort $cr.cleanRevenue)</div><div class="l">$cleanTileLabel</div></div>
  </div>
  $cleanSummary
  <table>
    <tr><th>Показатель</th><th style="width:28%">Значение</th></tr>
    <tr><td>Дебетовый оборот</td><td>$(Format-Money $st.metrics.sumOut)</td></tr>
    $cleanRows
    $declaredRow
    <tr><td>Уникальных плательщиков</td><td>$($st.metrics.payers)</td></tr>
    <tr><td>Доля быстрых списаний (2 дня)</td><td>$([math]::Round($st.metrics.fastShare*100,1))%</td></tr>
    <tr><td>Доля налогов в обороте</td><td>$([math]::Round($st.metrics.taxShare*100,2))%</td></tr>
    <tr><td>Доля наличных снятий</td><td>$([math]::Round($st.metrics.cashShare*100,1))%</td></tr>
    <tr><td>Концентрация на крупнейшем контрагенте</td><td>$([math]::Round($st.metrics.concentration*100,1))%</td></tr>
  </table>
  $monthlyBlock
  $crossBlock
</div>
"@
    } elseif ($null -ne $v.statement) {
        $stmtBlock = '<div class="card"><h3 style="margin-top:0">Анализ банковской выписки</h3><div class="note">Выписка не предоставлена либо не найдена. Транзитный профиль не оценивался.</div></div>'
    }

    # ---------- рекомендации ----------
    $adviceBlock = ''
    if ($v.advice.Count -gt 0) {
        $items = ''
        foreach ($a in $v.advice) {
            if ($null -eq $a) { continue }
            # Устаревшая рекомендация «Проверка неполная» в отчёт не выводится
            # (в т.ч. в записях журнала, сохранённых до её удаления).
            if ([string]$a.title -eq 'Проверка неполная') { continue }
            $items += '<div class="advice"><div class="t">' + (Get-HtmlEncoded $a.title) + '</div><div>' + (Get-HtmlEncoded $a.text) + '</div></div>'
        }
        if ($items) {
            $adviceBlock = "<div class=`"card`"><h3 style=`"margin-top:0`">Рекомендации</h3>$items</div>"
        }
    }

    # ---------- кнопки ----------
    $buttons = @"
<div class="card">
  <a class="btn btn-orange" href="/report.pdf?id=$($v.checkId)">Скачать PDF</a>
  <a class="btn btn-ghost" href="/">Новая проверка</a>
  <div class="small" style="margin-top:12px">Хеш снимка фактов: <code>$($v.evidenceHash.Substring(0,24))…</code></div>
</div>
"@

    # WEB-отчёт: шапка организации + вердикт + связанные лица + индикаторы и т.д.
    # Верхние плашки (навигация и шаги 1–4) на странице отчёта не показываем.
    $content = $head + $stopsBlock + $orgBlock + $leasingBlock + $personsBlock + $personSourcesBlock + $foundersBlock + $beneficiariesBlock + $groupBlock + $arbBlock + $fsspBlock + $firedBlock + $cleanBlock + $stmtBlock + $adviceBlock + $buttons
    return (Get-PageShell -Title 'Результат проверки' -Content $content -HideNav $true)
}

function Build-HistoryPage {
    param([string]$Notice = '')

    $retentionDays = Get-JournalRetentionDays
    [void](Remove-OldChecks)
    $store = Get-Checks
    $rows = ''
    $items = @($store.items)
    $count = 0
    if ($items.Count -eq 0) {
        $rows = '<tr><td colspan="6" class="muted">Проверок пока нет.</td></tr>'
    } else {
        $sorted = @($items | Sort-Object -Property startedAt -Descending)
        foreach ($c in $sorted) {
            $zone = '—'; $score = '—'; $cls = ''
            if ($null -ne $c.verdict) {
                $zone = Format-ZoneName ([string]$c.verdict.zone)
                $cls = Get-ZoneClass ([string]$c.verdict.zone)
                if ($null -ne $c.verdict.score) { $score = [string]$c.verdict.score }
            }
            $name = ''
            if ($null -ne $c.subject) { $name = $c.subject.shortName }
            $rows += "<tr><td>$([System.Net.WebUtility]::HtmlEncode($c.inn))</td><td>$([System.Net.WebUtility]::HtmlEncode($name))</td><td>$score</td><td><span class=`"badge $cls`">$([System.Net.WebUtility]::HtmlEncode($zone))</span></td><td>$(Format-DateRu $c.startedAt)</td><td><a href=`"/check?id=$($c.checkId)`">открыть</a></td></tr>"
            $count++
        }
    }

    $noticeHtml = ''
    if ($Notice) { $noticeHtml = '<div class="ok">' + (Get-HtmlEncoded $Notice) + '</div>' }

    $clearHtml = ''
    if ($count -gt 0) {
        $clearHtml = '<form method="post" action="/history/clear" id="clearJournalForm" style="margin:0"><button type="submit" class="btn btn-danger btn-sm" id="clearJournalBtn">Очистить журнал</button></form>'
    }

    $content = @"
<div class="card">
  <h2 style="margin-top:0">Журнал проверок</h2>
  $noticeHtml
  <table><tr><th style="width:14%">ИНН</th><th>Организация</th><th style="width:8%">Балл</th><th style="width:16%">Зона</th><th style="width:14%">Дата</th><th style="width:10%"></th></tr>$rows</table>
  <div class="journal-actions">
    <a class="btn btn-ghost btn-sm" href="/">На главную</a>
    $clearHtml
  </div>
  <p class="small" style="margin:12px 0 0">Записи журнала старше $retentionDays дн. удаляются автоматически. Очистка журнала не удаляет сохранённые отчёты (HTML, PDF, JSON) в папке reports.</p>
</div>
<script>
(function () {
  var f = document.getElementById('clearJournalForm');
  if (!f) return;
  f.addEventListener('submit', function (e) {
    if (!confirm('Очистить журнал проверок? Все записи журнала будут удалены. Сохранённые отчёты (HTML, PDF, JSON) останутся.')) { e.preventDefault(); return; }
    var b = document.getElementById('clearJournalBtn');
    if (b) { b.disabled = true; b.textContent = 'Очищаю…'; }
  });
})();
</script>
"@
    return (Get-PageShell -Title 'Журнал проверок' -Content $content -Active 'history')
}

function Build-SettingsPage {
    param([bool]$Saved = $false)

    $s = Get-Settings
    $agg = ''
    $fed = ''
    $aml = ''
    $checko = ''
    $bcEmail = ''
    $bcPass = ''
    if ($null -ne $s.keys) {
        if ($s.keys['aggregator']) { $agg = [string]$s.keys['aggregator'] }
        if ($s.keys['fedresurs']) { $fed = [string]$s.keys['fedresurs'] }
        if ($s.keys['aml']) { $aml = [string]$s.keys['aml'] }
        if ($s.keys['checko']) { $checko = [string]$s.keys['checko'] }
        if ($s.keys['bankCheckupEmail']) { $bcEmail = [string]$s.keys['bankCheckupEmail'] }
        if ($s.keys['bankCheckupPassword']) { $bcPass = [string]$s.keys['bankCheckupPassword'] }
    }
    $savedHtml = ''
    if ($Saved) { $savedHtml = '<div class="ok">Настройки сохранены.</div>' }

    $content = @"
<div class="card">
  <h2 style="margin-top:0">Настройки и ключи источников</h2>
  <p class="muted">Ключи хранятся локально в файле data/settings.json и не попадают в отчёты и журналы.</p>
  $savedHtml
  <form method="post" action="/settings">
    <h3 style="margin-top:14px">Основные API-ключи</h3>
    <label for="aggregator">Ключ агрегатора (ФССП, арбитраж, суды)</label>
    <input type="text" id="aggregator" name="aggregator" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($agg))">
    <label for="fedresurs">Ключ ЕФРСБ (прод-контур)</label>
    <input type="text" id="fedresurs" name="fedresurs" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($fed))">
    <label for="aml">Ключ перечней 115-ФЗ</label>
    <input type="text" id="aml" name="aml" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($aml))">
    <h3 style="margin-top:24px">Дополнительные источники</h3>
    <p class="muted">Если задан ключ ЧЕККО — карточка организации (руководитель, учредители, массовость) берётся из ЧЕККО; если заданы логин и пароль bank-checkup.com — оттуда берутся ЕФРСБ/банкротство, арбитраж и ФССП. Основной контур (агрегатор) в сборке пока не подключён.</p>
    <label for="checko">Ключ API ЧЕККО (api.checko.ru)</label>
    <input type="text" id="checko" name="checko" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($checko))">
    <label for="bankCheckupEmail">bank-checkup.com — логин (email)</label>
    <input type="text" id="bankCheckupEmail" name="bankCheckupEmail" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($bcEmail))">
    <label for="bankCheckupPassword">bank-checkup.com — пароль</label>
    <input type="password" id="bankCheckupPassword" name="bankCheckupPassword" placeholder="не задан" value="$([System.Net.WebUtility]::HtmlEncode($bcPass))" autocomplete="off">
    <div style="margin-top:18px"><button type="submit">Сохранить</button></div>
  </form>
  <div class="note" style="margin-top:16px"><b>Как это работает.</b> При заданном ключе ЧЕККО карточка организации (реквизиты, руководитель, учредители, недостоверность, массовость) берётся из ЧЕККО; при заданных логине и пароле bank-checkup.com — ЕФРСБ и банкротство, арбитраж, ФССП. Основные ключи (агрегатор, ЕФРСБ, 115-ФЗ) зарезервированы под основной контур, пока он не подключён. Если ключи дополнительных источников не заданы — используется открытый ЕГРЮЛ (только реквизиты), остальные блоки помечаются «не проверено» и влияют на покрытие.</div>
  <p class="legal-back"><a class="btn btn-ghost btn-sm" href="/">На главную</a></p>
</div>
"@
    return (Get-PageShell -Title 'Настройки' -Content $content -Active 'settings')
}


function Build-ExitPage {
    $content = @"
<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Работа завершена — АНТИРИСК</title>
<link rel="stylesheet" href="/static/style.css">
</head><body>
  <main style="text-align:center;padding-top:80px">
    <div class="card" style="max-width:560px;margin:0 auto;text-align:center">
      <h2>Работа программы завершена</h2>
      <p class="muted">Сервер остановлен, окно браузера можно закрыть.</p>
      <p class="small" style="margin-top:18px">Чтобы начать снова — запустите start.bat.</p>
    </div>
  </main>
  <script>setTimeout(function () { try { window.close(); } catch (e) {} }, 500);</script>
</body></html>
"@
    return $content
}


function Build-UpdatePage {
    param($Check = $null)

    $cur = Get-HtmlEncoded ([string]$script:AppVersion)
    $relUrl = Get-HtmlEncoded ([string]$script:UpdateReleasesUrl)

    $resultHtml = ''
    if ($null -ne $Check) {
        if ($Check.ok) {
            if ($Check.available) {
                $link = ''
                if ($Check.url) {
                    $link = ' <a class="btn btn-orange btn-sm" href="' + (Get-HtmlEncoded ([string]$Check.url)) + '" target="_blank" rel="noopener">Открыть релиз</a>'
                }
                $when = ''
                if ($Check.published) {
                    $pd = [string]$Check.published
                    if ($pd.Length -ge 10) { $pd = $pd.Substring(0, 10) }
                    $when = ' от ' + (Get-HtmlEncoded $pd)
                }
                $resultHtml = '<div class="note"><b>Доступна новая версия ' + (Get-HtmlEncoded ([string]$Check.version)) + '</b>' + $when + '. Скачайте релиз на GitHub.' + $link + '</div>'
            } else {
                $resultHtml = '<div class="ok">Установлена последняя версия (' + $cur + '). Новых обновлений нет.</div>'
            }
        } else {
            $resultHtml = '<div class="err">Не удалось проверить обновления: ' + (Get-HtmlEncoded ([string]$Check.error)) + '</div>'
        }
    }

    $content = @"
<section class="search-block">
  <h2 class="section-title">Проверки обновлений</h2>
  <p class="section-hint">Текущая версия программы: <b>$cur</b>. Проверка выполняется по опубликованным релизам на GitHub.</p>
  $resultHtml
  <form method="post" action="/update" class="search-form">
    <button type="submit" class="btn-primary">Проверить обновления</button>
  </form>
  <p class="small" style="margin-top:16px">Релизы: <a href="$relUrl" target="_blank" rel="noopener">$relUrl</a></p>
  <p class="legal-back"><a class="btn btn-ghost btn-sm" href="/">На главную</a></p>
</section>
"@
    return (Get-PageShell -Title 'Проверки обновлений' -Content $content)
}
