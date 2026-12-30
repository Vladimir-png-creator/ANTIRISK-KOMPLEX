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
  <table><tr><th style="width:7%">Код</th><th style="width:26%">Показатель</th><th>Факт</th><th style="width:18%">Порог</th><th style="width:6%">Вес</th></tr>$rows</table>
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
  <table><tr><th style="width:7%">Код</th><th style="width:40%">Проверка</th><th>Факт</th></tr>$rows</table>
</div>
"@
    }

    # ---------- выписка ----------
    $stmtBlock = ''
    if ($null -ne $v.statement -and $v.statement.available) {
        $st = $v.statement
        $crossRows = ''
        foreach ($c in $st.crossCheck) {
            $crossRows += "<tr><td>$([System.Net.WebUtility]::HtmlEncode($c.name))</td><td>$(Format-MoneyShort $c.amount)</td><td>$([System.Net.WebUtility]::HtmlEncode(($c.flags -join ', ')))</td></tr>"
        }
        $beneRows = ''
        foreach ($b in $st.beneficiaries) {
            $beneRows += "<tr><td>$([System.Net.WebUtility]::HtmlEncode($b.name))</td><td>$([System.Net.WebUtility]::HtmlEncode($b.reason))</td></tr>"
        }
        $declaredRow = ''
        if ($st.cleanRevenue.declaredRevenue -gt 0) {
            $declaredRow = "<tr><td>Отчётность по ГИР БО</td><td>$(Format-Money $st.cleanRevenue.declaredRevenue)</td></tr><tr><td>Отношение выручки к отчётности</td><td><b>$($st.cleanRevenue.ratio)</b></td></tr>"
        }
        $stmtBlock = @"
<div class="card">
  <h3 style="margin-top:0">Анализ банковской выписки</h3>
  <div class="grid2">
    <div class="tile"><div class="n">$(Format-MoneyShort $st.metrics.sumIn)</div><div class="l">Кредитовый оборот · период $(Format-DateRu $st.dateFrom) — $(Format-DateRu $st.dateTo)</div></div>
    <div class="tile"><div class="n">$(Format-MoneyShort $st.cleanRevenue.cleanRevenue)</div><div class="l">Очищенная выручка (исключено $([math]::Round($st.cleanRevenue.excludedShare*100,1))% поступлений)</div></div>
  </div>
  <table>
    <tr><th>Показатель</th><th style="width:28%">Значение</th></tr>
    <tr><td>Дебетовый оборот</td><td>$(Format-Money $st.metrics.sumOut)</td></tr>
    <tr><td>Очищенная выручка</td><td><b>$(Format-Money $st.cleanRevenue.cleanRevenue)</b></td></tr>
    $declaredRow
    <tr><td>Уникальных плательщиков</td><td>$($st.metrics.payers)</td></tr>
    <tr><td>Доля быстрых списаний (2 дня)</td><td>$([math]::Round($st.metrics.fastShare*100,1))%</td></tr>
    <tr><td>Доля налогов в обороте</td><td>$([math]::Round($st.metrics.taxShare*100,2))%</td></tr>
    <tr><td>Доля наличных снятий</td><td>$([math]::Round($st.metrics.cashShare*100,1))%</td></tr>
    <tr><td>Концентрация на крупнейшем контрагенте</td><td>$([math]::Round($st.metrics.concentration*100,1))%</td></tr>
  </table>
  <h3>Кросс-проверка контрагентов по рискам</h3>
  <table><tr><th>Контрагент</th><th style="width:20%">Сумма</th><th style="width:28%">Признаки</th></tr>$crossRows</table>
  <h3>Возможные бенефициары</h3>
  <table><tr><th>Кандидат</th><th>Основание</th></tr>$beneRows</table>
</div>
"@
    } elseif ($null -ne $v.statement) {
        $stmtBlock = '<div class="card"><h3 style="margin-top:0">Анализ банковской выписки</h3><div class="note">Выписка не предоставлена либо не найдена. Транзитный профиль не оценивался.</div></div>'
    }

    # ---------- полнота данных ----------
    $coverageBlock = @"
<div class="card">
  <h3 style="margin-top:0">Полнота данных</h3>
  <div>Покрытие источников: <b>$([math]::Round($v.coverage*100,1))%</b></div>
"@
    if ($v.notChecked.Count -gt 0) {
        $coverageBlock += '<div class="note"><b>Не проверено:</b> ' + (Get-HtmlEncoded (($v.notChecked | ForEach-Object { $_.code + ' (' + $_.title + ')' }) -join '; ')) + '</div>'
    }
    if ($v.notApplicable.Count -gt 0) {
        $coverageBlock += '<div class="small" style="margin-top:8px">Неприменимо: ' + (Get-HtmlEncoded (($v.notApplicable | ForEach-Object { $_.code }) -join ', ')) + '</div>'
    }
    $coverageBlock += '</div>'

    # ---------- рекомендации ----------
    $adviceBlock = ''
    if ($v.advice.Count -gt 0) {
        $items = ''
        foreach ($a in $v.advice) {
            $items += '<div class="advice"><div class="t">' + (Get-HtmlEncoded $a.title) + '</div><div>' + (Get-HtmlEncoded $a.text) + '</div></div>'
        }
        $adviceBlock = "<div class=`"card`"><h3 style=`"margin-top:0`">Рекомендации</h3>$items</div>"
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
    $content = $head + $stopsBlock + $personsBlock + $foundersBlock + $firedBlock + $cleanBlock + $stmtBlock + $coverageBlock + $adviceBlock + $buttons
    return (Get-PageShell -Title 'Результат проверки' -Content $content -HideNav $true)
}

function Build-HistoryPage {
    $store = Get-Checks
    $rows = ''
    $items = @($store.items)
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
        }
    }
    $content = @"
<div class="card">
  <h2 style="margin-top:0">Журнал проверок</h2>
  <table><tr><th style="width:14%">ИНН</th><th>Организация</th><th style="width:8%">Балл</th><th style="width:16%">Зона</th><th style="width:14%">Дата</th><th style="width:10%"></th></tr>$rows</table>
  <p class="legal-back"><a class="btn btn-ghost btn-sm" href="/">На главную</a></p>
</div>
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
