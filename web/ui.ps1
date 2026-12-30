# -*- coding: utf-8 -*-
# CSS и общие элементы интерфейса.

function Get-Css {
    return @'
:root { --navy:#1B3A5C; --orange:#F56920; --bg:#f5f8fb; --line:#d6dee6; --muted:#6b7a8f; }
* { box-sizing: border-box; }
body { font-family: Arial, Helvetica, sans-serif; font-size: 14px; color: #1f2933; margin: 0; background: var(--bg); }
header { background: var(--navy); color: #fff; padding: 14px 24px; display: flex; align-items: center; gap: 14px; }
header .brand { color: #F56920; font-weight: bold; letter-spacing: 1px; font-size: 13px; }
header h1 { font-size: 17px; margin: 0; font-weight: normal; }
header nav { margin-left: auto; display: flex; gap: 16px; }
header nav a { color: #cfe1f2; text-decoration: none; font-size: 13px; }
header nav a:hover { color: #fff; text-decoration: underline; }
main { max-width: 1080px; margin: 0 auto; padding: 26px 24px 60px; }
h2 { color: var(--navy); font-size: 19px; margin: 0 0 14px; }
h3 { color: var(--navy); font-size: 15px; margin: 22px 0 8px; }
.card { background: #fff; border: 1px solid var(--line); padding: 20px 22px; margin-bottom: 16px; }
.muted { color: var(--muted); font-size: 13px; }
.small { font-size: 12px; color: var(--muted); }
label { display: block; font-size: 13px; color: #44546a; margin: 12px 0 4px; }
input[type=text], input[type=password] { width: 100%; padding: 9px 11px; border: 1px solid var(--line); font-size: 15px; font-family: inherit; }
input[type=text]:focus, input[type=password]:focus { outline: 2px solid #9cc0e0; border-color: #7aa7ce; }
input.wide { font-size: 17px; padding: 12px 14px; }
button, .btn { background: var(--navy); color: #fff; border: 0; padding: 11px 22px; font-size: 14px; cursor: pointer; text-decoration: none; display: inline-block; }
button:hover, .btn:hover { background: #274d73; }
.btn-ghost { background: #fff; color: var(--navy); border: 1px solid var(--navy); }
.btn-ghost:hover { background: #eef4fa; }
.btn-orange { background: var(--orange); }
.btn-orange:hover { background: #e15c14; }
.row { display: flex; gap: 12px; align-items: flex-end; }
.row .grow { flex: 1; }
table { border-collapse: collapse; width: 100%; font-size: 13px; margin: 8px 0 14px; }
th { background: var(--navy); color: #fff; text-align: left; padding: 8px 10px; font-weight: bold; font-size: 12.5px; }
td { border: 1px solid var(--line); padding: 8px 10px; vertical-align: top; background: #fff; }
tr:nth-child(even) td { background: #f6f9fc; }
.badge { display: inline-block; padding: 4px 12px; border-radius: 3px; color: #fff; font-weight: bold; font-size: 13px; }
.zone-low { background: #2E7D32; }
.zone-medium { background: #B26A00; }
.zone-high { background: #B5541F; }
.zone-stop { background: #8E1B1B; }
.score-big { font-size: 42px; font-weight: bold; color: var(--navy); line-height: 1; }
.score-row { display: flex; align-items: center; gap: 22px; margin: 8px 0 4px; }
.note { background: #FDF0E7; border-left: 3px solid var(--orange); padding: 10px 14px; margin: 10px 0; font-size: 13px; }
.ok { background: #edf5ee; border-left: 3px solid #2E7D32; padding: 10px 14px; margin: 10px 0; font-size: 13px; }
.err { background: #fdecea; border-left: 3px solid #c62828; padding: 10px 14px; margin: 10px 0; font-size: 13px; }
.grid2 { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
.tile { background: #fff; border: 1px solid var(--line); padding: 14px 16px; }
.tile .n { font-size: 20px; font-weight: bold; color: var(--navy); }
.tile .l { font-size: 12px; color: var(--muted); margin-top: 3px; }
.steps { display: flex; gap: 8px; margin-bottom: 20px; }
.step { flex: 1; padding: 10px 12px; border: 1px solid var(--line); background: #fff; font-size: 12.5px; color: var(--muted); }
.step.done { border-color: #2E7D32; color: #2E7D32; background: #f1f8f2; }
.step.active { border-color: var(--navy); color: var(--navy); font-weight: bold; background: #eef4fa; }
.step.stop { border-color: #8E1B1B; color: #8E1B1B; background: #fbf0f0; font-weight: bold; }
.fired-mark { color: #B5541F; font-weight: bold; }
.clean-mark { color: #2E7D32; }
.advice { border: 1px solid var(--line); padding: 10px 14px; margin: 8px 0; background: #fff; }
.advice .t { font-weight: bold; color: var(--navy); margin-bottom: 3px; }
.tabs { display: flex; gap: 6px; margin-bottom: 12px; }
.tab { padding: 6px 14px; border: 1px solid var(--line); background: #fff; font-size: 13px; color: var(--navy); text-decoration: none; }
.tab.active { background: var(--navy); color: #fff; border-color: var(--navy); }
footer { text-align: center; color: var(--muted); font-size: 12px; padding: 20px; }
.demo-hint { font-size: 12.5px; color: var(--muted); margin-top: 14px; line-height: 1.7; }
.demo-hint code { background: #eef4fa; padding: 1px 6px; font-size: 12.5px; }
'@
}

function Get-PageShell {
    param([string]$Title, [string]$Content, [string]$Active = '')
    $nav = @"
    <header>
      <div class="brand">АНТИРИСК</div>
      <h1>$Title</h1>
      <nav>
        <a href="/" $(if ($Active -eq 'home') { 'style="color:#fff;font-weight:bold"' })>Новая проверка</a>
        <a href="/history" $(if ($Active -eq 'history') { 'style="color:#fff;font-weight:bold"' })>Журнал проверок</a>
        <a href="/settings" $(if ($Active -eq 'settings') { 'style="color:#fff;font-weight:bold"' })>Настройки и ключи</a>
      </nav>
    </header>
    <main>$Content</main>
    <footer>Прототип «АнтиРиск» · демонстрационные данные · <span id="ver"></span></footer>
"@
    return @"
<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8"><title>$Title — АнтиРиск</title>
<link rel="stylesheet" href="/static/style.css">
</head><body>$nav</body></html>
"@
}
