# 매일 새벽 가계부 자동 수집 (작업 스케줄러가 실행)
# 1단계 collect.py(Claude 없음): 수집·중복 확인·포인트·새 달 → 판단이 필요한 새 건이 있을 때만 2단계 Claude
Set-Location (Split-Path $PSScriptRoot -Parent)
$log = "$HOME\.config\ledger\daily.log"
# 윈도우 기본 인코딩(cp949)으로 한글 json/출력이 깨지지 않게
$env:PYTHONUTF8 = "1"; $env:PYTHONIOENCODING = "utf-8"
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)  # claude 출력(UTF-8)을 daily.log에 그대로
# 무인 실행용 장기 토큰 (claude setup-token, 사용자 환경변수, 2026-12-03 설정, 1년)
if (-not $env:CLAUDE_CODE_OAUTH_TOKEN) { $env:CLAUDE_CODE_OAUTH_TOKEN = [Environment]::GetEnvironmentVariable('CLAUDE_CODE_OAUTH_TOKEN', 'User') }
if (-not $env:ASIDE_CDP) { $env:ASIDE_CDP = "http://127.0.0.1:9222" }
# 하루 한 번만. 05:15에 PC가 절전(모던 스탠바이)이면 실행을 놓친다 (2026-11-29 누락)
# → 작업 스케줄러에 로그온·잠금해제 트리거도 걸어 두고, 오늘 이미 돌았으면 여기서 끝낸다
$mark = "$HOME\.config\ledger\last_run.txt"
$today = Get-Date -Format 'yyyy-MM-dd'
if ((Test-Path $mark) -and ((Get-Content $mark -Raw).Trim() -eq $today)) { exit 0 }
if ((Get-Date).Hour -lt 5) { exit 0 }  # 새벽 5시 전 잠금해제는 무시 (05:15 정규 실행에 맡김)
[IO.File]::WriteAllText($mark, $today)
"==== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Out-File -Append -Encoding utf8 $log
# Aside가 업데이트 등으로 디버깅 포트 없이 다시 켜져 있으면 포트를 붙여 다시 켠다 (2026-11-19: 이것 때문에 수집 실패)
# 포트는 열려 있는데 응답이 멈춘 경우도 있다 (2026-11-22) → 실제로 붙어 보고 안 되면 다시 켠다
node cdp_probe.js | Out-Null
if ($LASTEXITCODE -ne 0) {
  "Aside 디버깅 포트 없음 → 다시 켬" | Out-File -Append -Encoding utf8 $log
  Get-Process aside -ErrorAction SilentlyContinue | ? { $_.Path -like '*Program Files*' } | Stop-Process -Force
  Start-Sleep 3
  Start-Process "C:\Program Files\Aside\Application\Aside.exe" "--remote-debugging-port=9222"
  Start-Sleep 15
}
python collect.py 2>&1 | Out-File -Append -Encoding utf8 $log
$rc = $LASTEXITCODE
$web = Join-Path (Split-Path (Get-Location) -Parent) "ledger-web"
if ($rc -eq 10) {
  "---- Antigravity (새 건 분류) $(Get-Date -Format 'HH:mm:ss')" | Out-File -Append -Encoding utf8 $log
  $prompt = Get-Content -Raw -Encoding UTF8 "windows\routine_prompt.txt"
  # 사용자 PC에서 무인 실행 → Antigravity CLI(agy) stdin 파이프 모드 (2026-12-08 전환; PowerShell 5.1 따옴표 분할 방지)
  # 경고(로그인 만료 예고 등)는 stderr → 텔레그램엔 안 보내고 로그에만 (2026-12-03)
  [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
  $OutputEncoding          = [Text.UTF8Encoding]::new($false)
  $errf = "$HOME\.config\ledger\claude_err.txt"
  $agy = "$env:LOCALAPPDATA\agy\bin\agy.exe"
  $out = ($prompt | & $agy --add-dir $web --dangerously-skip-permissions --print-timeout 5m 2>$errf) | Out-String
  $agyRc = $LASTEXITCODE
  # (원래 Claude 실행 줄 — 되돌릴 수 있게 주석 보존)
  # $out = claude -p $prompt --model sonnet --add-dir $web --allowedTools "Bash,Read,Edit,Write,Glob,Grep" 2>$errf | Out-String
  if (Test-Path $errf) { Get-Content $errf | Out-File -Append -Encoding utf8 $log }
  $out | Out-File -Append -Encoding utf8 $log
  # 보고는 스크립트가 직접 보낸다
  # 텔레그램은 보고만. 질문은 세션에서 묻는다 (사용자 지시 2026-11-17, 2026-11-30 재지시)
  # → 질문·표·물음표 줄은 빼고, 질문 건수만 스크립트가 붙인다
  $lines = $out -split "`r?`n" | ? { $_.Trim() -and $_ -notmatch '질문|\?|^\s*\|' } | Select-Object -First 15
  $nq = @(python collect.py questions 2>$null | ? { $_ -like '- *' }).Count
  $msg = "가계부 새벽 수집 완료`n" + ($lines -join "`n")
  if ($nq -gt 0) { $msg += "`n(확인할 것 ${nq}건은 Antigravity 세션에서 물어볼게요)" }
  if ($msg.Length -gt 3500) { $msg = $msg.Substring(0, 3500) + " …" }
  if ($agyRc -ne 0 -or -not $out.Trim()) { $msg = "가계부 새벽 수집: 분류 단계 실패 - daily.log 확인 필요`n" + $out.Trim() }
  $mf = "$HOME\.config\ledger\tg_msg.txt"
  [IO.File]::WriteAllText($mf, $msg, [Text.UTF8Encoding]::new($false))
  python tg.py --file $mf 2>&1 | Out-File -Append -Encoding utf8 $log
} elseif ($rc -ne 0 -and $rc -ne 3 -and $rc -ne 4) {
  python tg.py "가계부 새벽 수집 오류 (코드 $rc) - daily.log 확인 필요" 2>&1 | Out-File -Append -Encoding utf8 $log
}
# 쿠팡 반품·취소 확인: 매달 둘째 주 일요일·말일에만 (날짜 판단은 스크립트 안에서, Claude 없음)
"---- 쿠팡 반품 확인 $(Get-Date -Format 'HH:mm:ss')" | Out-File -Append -Encoding utf8 $log
python coupang_returns.py 2>&1 | Out-File -Append -Encoding utf8 $log
# 가계부 원본(ledger-web/data/*.json)이 바뀌었으면 GitHub에 올림. 엑셀은 2주마다 따로.
$pub = Join-Path $web "tools\publish.ps1"
if (Test-Path $pub) {
  "---- 웹 올리기 $(Get-Date -Format 'HH:mm:ss')" | Out-File -Append -Encoding utf8 $log
  powershell -NoProfile -ExecutionPolicy Bypass -File $pub 2>&1 | Out-File -Append -Encoding utf8 $log
}
