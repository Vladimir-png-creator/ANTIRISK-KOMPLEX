# -*- coding: utf-8 -*-
# CSS и общие элементы интерфейса (в стиле «АНТИРИСК ДЛЯ РАБОТЫ»).

$script:AppVersion = '2.8.0'
$script:UpdateRepo = 'Vladimir-png-creator/ANTIRISK-KOMPLEX'
$script:UpdateApiUrl = 'https://api.github.com/repos/' + $script:UpdateRepo + '/releases/latest'
$script:UpdateReleasesUrl = 'https://github.com/' + $script:UpdateRepo + '/releases'

function Get-Css {
    return @'
:root{
  --brand-dark:#0F3460; --brand-accent:#2E86DE; --ink:#1A1A1A; --muted:#666666;
  --line:#E3E9EF; --bg:#0d2c46; --card:#FFFFFF;
  --ok:#1E8E4E; --warn:#C77700; --bad:#C62828; --blue:#2E86DE;
  --radius:12px;
}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:flex;flex-direction:column;background-color:var(--bg);
  background-image:
    radial-gradient(1100px 640px at 18% -10%, rgba(105,196,232,.55) 0%, rgba(105,196,232,0) 62%),
    radial-gradient(900px 560px at 88% 8%, rgba(88,176,220,.42) 0%, rgba(88,176,220,0) 60%),
    radial-gradient(1200px 700px at 60% 118%, rgba(9,41,68,.72) 0%, rgba(9,41,68,0) 66%),
    linear-gradient(172deg,#4CABDA 0%, #3E9CD2 20%, #2E82BC 46%, #1F6396 72%, #14527E 100%);
  background-attachment:fixed;
  color:var(--ink);font-family:'Segoe UI','Segoe UI Variable',Roboto,'Helvetica Neue',Arial,sans-serif;font-size:15px;line-height:1.5;-webkit-font-smoothing:antialiased}
.wrap{max-width:960px;width:100%;margin:0 auto 60px;padding:0 20px;flex:1}

/* ---------- шапка: бренд слева, навигация справа сверху ---------- */
.header{max-width:960px;width:100%;margin:0 auto;padding:18px 20px 24px;text-align:left}
.top-nav{display:flex;justify-content:flex-end;align-items:center;gap:10px;flex-wrap:wrap;margin-bottom:16px}
.logo{display:flex;align-items:center;gap:20px}
.logo .icon{width:104px;height:116px;display:block;flex:none}
.brand{display:flex;flex-direction:column;justify-content:center}
.title{color:#FFFFFF;font-family:'Segoe UI','Segoe UI Variable',Tahoma,Arial,sans-serif;font-size:50px;font-weight:800;text-decoration:underline;letter-spacing:.5px;margin:0;line-height:1.05;text-shadow:0 2px 14px rgba(6,28,48,.35)}
.title .accent{color:#BFE0F5}
.subtitle{color:rgba(255,255,255,.92);font-family:Arial,'Helvetica Neue',sans-serif;font-size:14px;line-height:1.4;margin:8px 0 0;letter-spacing:.2px}
.subtitle .sub2{font-size:10px;display:block}

/* ---------- кнопки ---------- */
button,.btn{display:inline-flex;align-items:center;justify-content:center;gap:8px;background:var(--brand-dark);color:#fff;border:0;border-radius:8px;padding:12px 28px;font-size:15px;font-weight:600;font-family:inherit;cursor:pointer;transition:.15s;text-decoration:none}
button:hover,.btn:hover{background:#14406e}
.btn-ghost{background:var(--card);color:var(--ink);border:1.5px solid var(--line)}
.btn-ghost:hover{background:#F5F8FC}
.btn-orange{background:var(--brand-accent)}
.btn-orange:hover{background:#1F73C4}
.btn-danger{background:#9B2C2C}
.btn-danger:hover{background:#7F2323}
.btn-sm{padding:9px 18px;font-size:14px}
.journal-actions{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;margin-top:14px}
.update-btn{display:inline-flex;align-items:center;justify-content:center;text-decoration:none;background:#2F4360;color:#fff;border:1px solid rgba(255,255,255,.28);padding:10px 18px;font-size:13px;font-weight:700;letter-spacing:.04em;border-radius:10px;cursor:pointer;font-family:inherit;transition:.15s;white-space:nowrap;text-transform:uppercase}
.update-btn:hover{background:#3A5478;border-color:rgba(255,255,255,.45)}
.update-btn.shutdown-btn{background:#7A3131;border-color:#B46868}
.update-btn.shutdown-btn:hover{background:#8E3A3A}

/* ---------- карточка поиска / формы ---------- */
.search-block{max-width:600px;margin:0 auto 40px;padding:24px;background:var(--card);border-radius:var(--radius);box-shadow:0 4px 12px rgba(0,0,0,.08);border:1px solid #E6EBF1}
.section-title{font-size:18px;font-weight:700;color:var(--brand-dark);margin:0}
.section-hint{font-size:13px;color:var(--muted);margin:0 0 22px}
.search-form{display:flex;flex-direction:column;gap:16px}
.input,input[type=text],input[type=password]{width:100%;padding:12px 16px;border:1px solid var(--line);border-radius:8px;font-size:16px;font-family:inherit;color:var(--ink);background:var(--card);transition:.15s}
.input::placeholder{color:#9AA3AE}
.input:focus,input[type=text]:focus,input[type=password]:focus{outline:none;border-color:var(--brand-accent);box-shadow:0 0 0 3px rgba(46,134,222,.16)}
input[type=file]{font-size:13px}
.field-hint{font-size:12px;color:var(--muted);margin:-6px 2px 0;line-height:1.4}
.btn-primary{background:var(--brand-dark);color:#FFFFFF;padding:14px 24px;border-radius:8px;font-size:16px;font-family:inherit;font-weight:600;cursor:pointer;border:none;transition:.15s;width:100%}
.btn-primary:hover{background:#14406e}
label{display:block;font-size:13px;font-weight:600;color:var(--ink);margin:12px 0 4px}
.search-form label{margin:0 0 4px}
.small{font-size:12px;color:var(--muted)}
.muted{font-size:13px;color:var(--muted)}

/* ---------- карточки ---------- */
.card{background:var(--card);border:1px solid #E6EBF1;border-radius:var(--radius);padding:22px 24px;margin-bottom:16px;box-shadow:0 1px 3px rgba(0,0,0,.06)}
h2{font-size:15px;font-weight:700;color:var(--brand-dark);margin:0 0 14px}
h3{font-size:15px;font-weight:700;color:var(--brand-dark);margin:20px 0 8px}
table{width:100%;border-collapse:collapse;font-size:14px;margin:8px 0 14px}
th,td{padding:10px 12px;text-align:left;border-bottom:1px solid #EEF1F5;vertical-align:top}
tr th{background:#F2F6FB}
th{font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:#486076;font-weight:700}
/* таблица в окошке с прокруткой (арбитраж, ФССП); в печати разворачивается полностью */
.table-scroll{max-height:340px;overflow-y:auto;border:1px solid #E6EBF1;border-radius:10px;margin:8px 0 14px;background:#fff}
.table-scroll.fssp{max-height:220px}
.table-scroll table{margin:0}
.table-scroll tr th{position:sticky;top:0;z-index:1}
@media print{.table-scroll,.table-scroll.fssp{max-height:none;overflow:visible;border:0}}
.badge{display:inline-block;padding:4px 12px;border-radius:20px;color:#fff;font-weight:650;font-size:12px;white-space:nowrap}
.zone-low{background:#1E8E4E}
.zone-medium{background:#C77700}
.zone-high{background:#C62828}
.zone-stop{background:#8E1F1F}
.score-big{font-size:42px;font-weight:700;color:var(--brand-dark);line-height:1}
.score-row{display:flex;align-items:center;gap:22px;margin:8px 0 4px}
.note{background:#EAF3F9;border-left:3px solid var(--brand-accent);padding:10px 14px;margin:10px 0;font-size:13px;border-radius:6px}
.ok{background:#E6F5EC;border-left:3px solid var(--ok);padding:10px 14px;margin:10px 0;font-size:13px;border-radius:6px}
.err{background:#FDECEC;border-left:3px solid var(--bad);padding:10px 14px;margin:10px 0;font-size:13px;color:#8E1F1F;border-radius:6px}
.grid2{display:grid;grid-template-columns:1fr 1fr;gap:14px}
.tile{background:#fff;border:1px solid #E6EBF1;padding:14px 16px;border-radius:10px}
.tile .n{font-size:20px;font-weight:700;color:var(--brand-dark)}
.tile .l{font-size:12px;color:var(--muted);margin-top:3px}
.steps{display:flex;gap:8px;margin-bottom:20px}
.step{flex:1;padding:10px 12px;border:1px solid var(--line);background:#fff;font-size:12.5px;color:var(--muted);border-radius:10px}
.step.done{border-color:#9FD4AD;color:#1E7A34;background:#F2FBF4}
.step.active{border-color:var(--brand-dark);color:var(--brand-dark);font-weight:700;background:#F2F6FB}
.step.stop{border-color:#E6B3B3;color:#8E1F1F;background:#FDECEC;font-weight:700}
.fired-mark{color:var(--bad);font-weight:700}
.clean-mark{color:var(--ok)}
.advice{border:1px solid #E6EBF1;padding:10px 14px;margin:8px 0;background:#fff;border-radius:10px}
.advice .t{font-weight:700;color:var(--brand-dark);margin-bottom:3px}
.legal-back{margin:20px 0 0}
.row{display:flex;gap:12px;align-items:flex-end;flex-wrap:wrap}
.row .grow{flex:1}
/* очищенная выручка: вкладки «По месяцам / По операциям» */
.rev-block{border-top:1px solid #E6EBF1;margin-top:16px;padding-top:8px}
.rev-head{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin:6px 0 4px}
.rev-tabs{display:inline-flex;gap:6px}
.rev-tab{background:#fff;color:var(--brand-dark);border:1.5px solid var(--line);border-radius:8px;padding:5px 12px;font-size:12px;font-weight:600;line-height:1.2}
.rev-tab:hover{background:#F2F6FB}
.rev-tab.active{background:var(--brand-dark);color:#fff;border-color:var(--brand-dark)}
@media print{.rev-tabs{display:none}.rev-area{display:block !important}}

/* описание организации: реквизиты в три колонки и плитки показателей */
.org-summary{font-size:14px;line-height:1.65;color:#33414F;background:#F7FAFD;border:1px solid #E6EBF1;border-radius:10px;padding:12px 14px;margin:4px 0 16px}
.org-req{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px;margin-bottom:4px}
.org-col{display:flex;flex-direction:column;gap:10px}
.org-row{padding-bottom:8px;border-bottom:1px solid #EEF1F5}
.org-k{font-size:11.5px;font-weight:700;letter-spacing:.04em;text-transform:uppercase;color:#486076;margin-bottom:3px}
.org-v{font-size:13.5px;color:#1A1A1A;line-height:1.45;word-break:break-word}
.org-v .small{font-size:12px;color:var(--muted)}
.org-subtitle{margin:18px 0 4px;font-size:14px;color:#16304A}
.grid4{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:8px 0 4px}
.org-tile .cap{font-size:11.5px;font-weight:700;letter-spacing:.04em;text-transform:uppercase;color:#486076;margin-bottom:4px;line-height:1.3}
.org-tile .n{font-size:19px;font-weight:700;color:var(--brand-dark);line-height:1.25}
.org-tile .sub{font-size:12px;color:var(--muted);margin-top:3px;line-height:1.35}
@media(max-width:760px){.org-req{grid-template-columns:1fr}.grid4{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:420px){.grid4{grid-template-columns:1fr}}
@media print{.grid4{grid-template-columns:repeat(4,minmax(0,1fr))}}

/* ---------- подвал ---------- */
.site-foot{max-width:960px;width:100%;margin:0 auto;padding:0 20px 34px;text-align:center}
.site-foot .legal-link{font-size:13px;color:rgba(255,255,255,.85);text-decoration:none;border-bottom:1px solid rgba(255,255,255,.35);padding-bottom:1px;cursor:pointer}
.site-foot .legal-link:hover{color:#FFFFFF;border-bottom-color:#FFFFFF}
.site-foot .dot{margin:0 10px;color:rgba(255,255,255,.45)}
.site-foot .site-ver{display:block;margin-top:10px;font-size:12px;color:rgba(255,255,255,.55)}

/* ---------- модальные окна ---------- */
.modal-overlay{position:fixed;inset:0;background:rgba(5,14,24,.72);display:flex;align-items:center;justify-content:center;padding:24px;z-index:100}
.modal-overlay[hidden]{display:none}
.modal-card{max-width:620px;width:100%;max-height:78vh;overflow-y:auto;background:linear-gradient(180deg,#16304a 0%,#10243a 100%);border:1px solid rgba(127,168,204,.45);border-radius:16px;box-shadow:0 24px 64px rgba(0,0,0,.55);padding:22px 24px}
.modal-head{display:flex;align-items:flex-start;justify-content:space-between;gap:16px;margin-bottom:12px}
.modal-title{margin:0;font-size:20px;font-weight:700;color:#fff;letter-spacing:.3px}
.modal-close{background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.3);color:#fff;width:36px;height:36px;border-radius:10px;font-size:20px;line-height:1;cursor:pointer;flex:none;padding:0}
.modal-close:hover{background:rgba(255,255,255,.18)}
.modal-body{color:#c9d6e4;font-size:14px;line-height:1.65}
.modal-body p{margin:0 0 10px}
.modal-body p:last-child{margin-bottom:0}
.modal-body b{color:#eaf2fa}

@media(max-width:640px){
  .wrap{padding:0 14px}
  .header{padding:14px 14px 18px}
  .search-block{padding:18px}
  .title{font-size:32px}
  .subtitle{font-size:12px}
  .top-nav{margin-bottom:12px}
  .grid2{grid-template-columns:1fr}
}
'@
}

function Get-PageShell {
    param([string]$Title, [string]$Content, [string]$Active = '', [bool]$HideNav = $false)

    $ver = Get-HtmlEncoded ([string]$script:AppVersion)

    # На странице WEB-отчёта верхние кнопки навигации скрываются (HideNav = $true)
    $navHtml = '  <nav class="top-nav">' + "`r`n" +
               '    <a class="update-btn" href="/history">Журнал проверок</a>' + "`r`n" +
               '    <a class="update-btn" href="/settings">Настройки и ключи</a>' + "`r`n" +
               '    <a class="update-btn shutdown-btn" href="#" id="shutdownLink">Завершить работу</a>' + "`r`n" +
               '  </nav>'
    if ($HideNav) { $navHtml = '' }

    return @"
<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>$Title — АНТИРИСК</title>
<link rel="stylesheet" href="/static/style.css?v=4">
</head><body>
<header class="header">
$navHtml
  <div class="logo">
    <svg class="icon" width="104" height="116" viewBox="0 0 72 82" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <defs><linearGradient id="sg" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#2E5C8A"/><stop offset="100%" stop-color="#1B3A5C"/></linearGradient></defs>
      <path d="M36 2 L68 12 L68 42 C68 60 54 72 36 80 C18 72 4 60 4 42 L4 12 Z" fill="url(#sg)" stroke="#16304A" stroke-width="2"/>
      <path d="M36 8 L62 16 L62 42 C62 56 51 66 36 73 C21 66 10 56 10 42 L10 16 Z" fill="none" stroke="#7FA8CC" stroke-width="1.5" opacity="0.6"/>
      <path d="M22 40 L32 50 L50 30" fill="none" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    <div class="brand">
      <h1 class="title">АНТИРИСК <span class="accent">КОМПЛЕКС</span></h1>
      <p class="subtitle"><span class="sub1">КОМПЛЕКСНАЯ ПРОВЕРКА КОНТРАГЕНТА</span><br /><span class="sub2">ЮРИДИЧЕСКОЕ ЛИЦО · ИП · ВЫПИСКА</span></p>
    </div>
  </div>
</header>
<div class="wrap">$Content</div>
<footer class="site-foot">
  <div class="foot-links">
    <a class="legal-link" href="#" data-modal="legalModal">Правовые основания</a>
    <span class="dot">·</span>
    <a class="legal-link" href="#" data-modal="aboutModal">Сведения о продукте</a>
    <span class="dot">·</span>
    <a class="legal-link" href="/update">Проверки обновлений</a>
  </div>
  <span class="site-ver">версия $ver</span>
</footer>

<div class="modal-overlay" id="legalModal" hidden>
  <div class="modal-card" role="dialog" aria-modal="true" aria-labelledby="legalTitle">
    <div class="modal-head">
      <h3 class="modal-title" id="legalTitle">Правовые основания</h3>
      <button type="button" class="modal-close" data-close="legalModal" aria-label="Закрыть">×</button>
    </div>
    <div class="modal-body">
      <p>Исключительное право на программу «АНТИРИСК» принадлежит Рождественскому Владимиру Анатольевичу.</p>
      <p>Уведомление относится к программе «АНТИРИСК», её собственному исходному коду и документации.</p>
      <p>Без письменного разрешения правообладателя не допускаются копирование, изменение, распространение программы, передача её копий третьим лицам и развёртывание самостоятельных экземпляров, за исключением случаев, предусмотренных законом.</p>
      <p>Обычная работа через предоставленный веб-интерфейс, включая необходимую для неё загрузку файлов браузером, а также сохранение и использование сформированных отчётов разрешены в пределах предоставленного доступа. Доступ к сервису не означает передачу исключительного права на программу.</p>
      <p>Отдельное соглашение с правообладателем может разрешать дополнительные способы использования. Права, предоставленные законом и не допускающие ограничения договором, сохраняются.</p>
      <p>Сторонние библиотеки, шрифты, модели и другие компоненты сохраняют собственные лицензии и указания правообладателей. Настоящее уведомление их не изменяет и не устанавливает исключительных прав на сведения ФССП и данные пользователей.</p>
      <p>Проверки и использование полученных сведений допускаются только при наличии законных оснований.</p>
    </div>
  </div>
</div>

<div class="modal-overlay" id="aboutModal" hidden>
  <div class="modal-card" role="dialog" aria-modal="true" aria-labelledby="aboutTitle">
    <div class="modal-head">
      <h3 class="modal-title" id="aboutTitle">Сведения о продукте</h3>
      <button type="button" class="modal-close" data-close="aboutModal" aria-label="Закрыть">×</button>
    </div>
    <div class="modal-body">
      <p><b>АНТИРИСК</b> — проверка контрагента по ИНН: контрагент (юридическое лицо / ИП), связанные физические лица и банковская выписка сводятся в один вердикт — балл 0–100, зона риска и перечень сработавших признаков.</p>
      <p>Методика: счёт значимых признаков — балл = 20 × число сработавших признаков со значимостью p ≥ 0,15 (максимум 100). Зоны: низкая 0–14, средняя 15–54, высокая 55–100. Стоп-факторы проверяются до расчёта балла.</p>
      <p>Работает локально на этом компьютере: сервер слушает только localhost, данные никуда не отправляются.</p>
      <p>Состав: веб-визард проверки, HTML/PDF/JSON-отчёт, журнал проверок, настройки и ключи источников.</p>
    </div>
  </div>
</div>

<script>
(function () {
  var sd = document.getElementById('shutdownLink');
  if (sd) {
    sd.addEventListener('click', function (e) {
      e.preventDefault();
      if (!confirm('Завершить работу программы?')) return;
      sd.textContent = 'Завершаю…';
      location.href = '/exit';
    });
  }
  function openModal(id) { var m = document.getElementById(id); if (m) m.hidden = false; }
  Array.prototype.forEach.call(document.querySelectorAll('[data-modal]'), function (a) {
    a.addEventListener('click', function (e) { e.preventDefault(); openModal(a.getAttribute('data-modal')); });
  });
  Array.prototype.forEach.call(document.querySelectorAll('.modal-close'), function (b) {
    b.addEventListener('click', function () { var m = document.getElementById(b.getAttribute('data-close')); if (m) m.hidden = true; });
  });
  Array.prototype.forEach.call(document.querySelectorAll('.modal-overlay'), function (o) {
    o.addEventListener('click', function (e) { if (e.target === o) o.hidden = true; });
  });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') Array.prototype.forEach.call(document.querySelectorAll('.modal-overlay'), function (m) { m.hidden = true; });
  });
})();
</script>
</body></html>
"@
}
