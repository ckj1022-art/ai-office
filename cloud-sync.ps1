param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'
$base = 'https://squtxrhlrtccprsnlfgo.supabase.co'
$publicKey = 'sb_publishable_0kwLpoKgAUIzSXMSm7hqkg_Z6LSv1YM'
$folder = Join-Path $PSScriptRoot '協作資料'
$taskPath = Join-Path $folder 'tasks.json'
$statePath = Join-Path $folder 'cloud-checkpoint.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Get-Hash([string]$text) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { return ([BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($text)))).Replace('-','').ToLowerInvariant() }
  finally { $sha.Dispose() }
}
function Read-Snapshot([string]$path) {
  $text = [IO.File]::ReadAllText($path)
  $obj = ConvertFrom-Json -InputObject $text
  if ($obj.schemaVersion -ne 1 -or $null -eq $obj.tasks -or $null -eq $obj.revision) { throw '任務 JSON 格式錯誤。' }
  return [pscustomobject]@{ Text=$text; Payload=$obj; Hash=(Get-Hash $text) }
}
function Write-Atomic([string]$path,[string]$text) {
  $tmp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
  [IO.File]::WriteAllText($tmp,$text,$utf8)
  try {
    if ([IO.File]::Exists($path)) {
      # 部分 Windows .NET 版本不接受空的備份路徑。
      $backup = "$path.$([guid]::NewGuid().ToString('N')).bak"
      [IO.File]::Replace($tmp,$path,$backup)
      [IO.File]::Delete($backup)
    } else { [IO.File]::Move($tmp,$path) }
  } finally { if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)} }
}
function Get-Plan([bool]$hasCloud,[bool]$hasCheckpoint,[bool]$localChanged,[bool]$cloudChanged) {
  if (!$hasCloud) { if ($hasCheckpoint) { return 'conflict' } else { return 'seed' } }
  if (!$hasCheckpoint) { return 'compare' }
  if ($localChanged -and $cloudChanged) { return 'conflict' }
  if ($localChanged) { return 'push' }
  if ($cloudChanged) { return 'pull' }
  return 'idle'
}
function Compare-Payload($a,$b){
  # 比較任務欄位，獨立於 JSON 屬性排列或空白。
  function Canon($x){
    if($null -eq $x){return $null}
    if($x -is [System.Collections.IDictionary]){$d=[ordered]@{};foreach($k in ($x.Keys|Sort-Object)){$d[$k]=Canon $x[$k]};return $d}
    if($x -is [pscustomobject]){$d=[ordered]@{};foreach($k in ($x.PSObject.Properties.Name|Sort-Object)){$d[$k]=Canon $x.$k};return $d}
    if($x -is [array]){return ,@($x|ForEach-Object {Canon $_})}
    return $x
  }
  $aa=Canon $a;$bb=Canon $b
  return ((ConvertTo-Json -InputObject $aa -Depth 100 -Compress) -ceq (ConvertTo-Json -InputObject $bb -Depth 100 -Compress))
}
if ($SelfTest) {
  $cases = @(
    @($false,$false,$false,$false,'seed'),
    @($true,$false,$true,$true,'compare'),
    @($true,$true,$true,$false,'push'),
    @($true,$true,$false,$true,'pull'),
    @($true,$true,$true,$true,'conflict'),
    @($true,$true,$false,$false,'idle'),
    @($false,$true,$false,$false,'conflict')
  )
  foreach($c in $cases){if ((Get-Plan $c[0] $c[1] $c[2] $c[3]) -ne $c[4]) {throw '決策測試失敗'}}
  $snapshot=Read-Snapshot $taskPath
  if (!$snapshot.Hash -or $snapshot.Payload.schemaVersion -ne 1) {throw '任務檔測試失敗'}
  $clone=ConvertFrom-Json (ConvertTo-Json -InputObject $snapshot.Payload -Depth 100)
  if(!(Compare-Payload $snapshot.Payload $clone)){throw '資料比較測試失敗'}
  $clone.tasks[0].title='不同標題'
  if(Compare-Payload $snapshot.Payload $clone){throw '資料差異測試失敗'}
  $testFile=Join-Path $folder ("atomic-test-"+[guid]::NewGuid().ToString('N')+".json")
  try {
    Write-Atomic $testFile '{"a":1}'
    Write-Atomic $testFile '{"a":2}'
    if([IO.File]::ReadAllText($testFile) -ne '{"a":2}'){throw '原子寫入測試失敗'}
  } finally {if([IO.File]::Exists($testFile)){[IO.File]::Delete($testFile)}}
  Write-Host 'PASS: 同步決策、JSON 比對、原始任務檔、實際原子建立/替換' -ForegroundColor Green
  return
}
function Call-Auth([string]$grantType,$body) {
  $json=ConvertTo-Json -InputObject $body -Compress
  return Invoke-RestMethod -Uri "$base/auth/v1/token?grant_type=$grantType" -Method Post -Headers @{apikey=$publicKey} -ContentType 'application/json; charset=utf-8' -Body $utf8.GetBytes($json) -TimeoutSec 30
}
function Set-Session($value) {
  if (!$value.access_token -or !$value.refresh_token -or !$value.user.id) {throw '登入回應不完整。'}
  $script:session=$value
  $script:expires=(Get-Date).AddSeconds([int]$value.expires_in)
}
function Ensure-Session {
  if ((Get-Date).AddMinutes(2) -ge $script:expires) {
    Set-Session (Call-Auth 'refresh_token' @{refresh_token=$script:session.refresh_token})
  }
}
function Call-Data([string]$route,[string]$method='Get',$body=$null) {
  Ensure-Session
  $headers=@{apikey=$publicKey;Authorization=('Bearer '+$script:session.access_token);Prefer='return=representation'}
  $params=@{Uri=($base+'/rest/v1/office_workspace'+$route);Method=$method;Headers=$headers;TimeoutSec=30}
  if ($null -ne $body) { $params.ContentType='application/json; charset=utf-8';$params.Body=$utf8.GetBytes((ConvertTo-Json -InputObject $body -Depth 100 -Compress)) }
  return Invoke-RestMethod @params
}
function Get-Remote {
  $rows=@(Call-Data '?select=version,payload,updated_at')
  if ($rows.Count -eq 0 -or ($rows.Count -eq 1 -and $null -eq $rows[0])) {return $null}
  if ($rows.Count -ne 1) {throw '雲端資料筆數異常，停止同步。'}
  return $rows[0]
}
function Set-Checkpoint($local,[long]$version) {
  $s=@{owner=$script:session.user.id;version=$version;hash=$local.Hash}
  Write-Atomic $statePath (ConvertTo-Json -InputObject $s)
}
function Get-Checkpoint {
  if (!(Test-Path -LiteralPath $statePath)) {return $null}
  $s=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($statePath))
  if ($s.owner -ne $script:session.user.id) {throw '目前登入帳號與同步紀錄不同。停止以保護原有資料。'}
  return $s
}
function Save-Remote($local,$remote) {
  if ($null -eq $remote) {
    $rows=@(Call-Data '' 'Post' @{version=1;payload=$local.Payload})
  } else {
    $v=[long]$remote.version
    $rows=@(Call-Data "?version=eq.$v" 'Patch' @{version=($v+1);payload=$local.Payload})
  }
  if ($rows.Count -ne 1 -or $null -eq $rows[0]) {throw '雲端版本已更新，未覆蓋。將重新檢查。'}
  Set-Checkpoint $local ([long]$rows[0].version)
}
function Save-Local($local,$remote) {
  if ((Read-Snapshot $taskPath).Hash -ne $local.Hash) {throw '本機檔案同時更新，未覆蓋。將重新檢查。'}
  Write-Atomic $taskPath ((ConvertTo-Json -InputObject $remote.payload -Depth 100)+"`n")
  Set-Checkpoint (Read-Snapshot $taskPath) ([long]$remote.version)
}
function Backup-Conflict($local,$remote) {
  $stamp=(Get-Date -Format 'yyyyMMdd-HHmmssfff')
  $lp=Join-Path $folder "conflict-$stamp-local.json"
  Write-Atomic $lp $local.Text
  Write-Host "本機備份：$lp" -ForegroundColor Yellow
  if ($null -ne $remote) {
    $rp=Join-Path $folder "conflict-$stamp-cloud.json"
    Write-Atomic $rp (ConvertTo-Json -InputObject $remote.payload -Depth 100)
    Write-Host "雲端備份：$rp" -ForegroundColor Yellow
  }
}
$lock=$null
try {
  if (!(Test-Path -LiteralPath $taskPath)) {throw "找不到任務檔：$taskPath"}
  $lock=[IO.File]::Open((Join-Path $folder 'cloud-sync.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
  Write-Host 'AI-Work 私人雲端同步（每 10 秒檢查一次）' -ForegroundColor Cyan
  $email=Read-Host '私人看板帳號 Email'
  $secure=Read-Host '私人看板密碼（不顯示、不儲存）' -AsSecureString
  $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { $password=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr); Set-Session (Call-Auth 'password' @{email=$email;password=$password}) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr);Remove-Variable password -ErrorAction SilentlyContinue;$secure.Dispose() }
  Write-Host '登入成功，請保持此視窗運作。按 Ctrl+C 可停止。' -ForegroundColor Green
  $lastError=''
  while ($true) {
    try {
      $local=Read-Snapshot $taskPath
      $remote=Get-Remote
      $checkpoint=Get-Checkpoint
      $plan=Get-Plan ($null -ne $remote) ($null -ne $checkpoint) ($null -ne $checkpoint -and $local.Hash -ne $checkpoint.hash) ($null -ne $checkpoint -and $null -ne $remote -and [long]$remote.version -ne [long]$checkpoint.version)
      if ($plan -eq 'compare') {
        if (Compare-Payload $local.Payload $remote.payload) {Set-Checkpoint $local ([long]$remote.version);$plan='idle';Write-Host '本機與雲端相同，已建立同步紀錄。'}
        else {$plan='conflict'}
      }
      if ($plan -eq 'conflict') {
        if ($null -ne $remote -and (Compare-Payload $local.Payload $remote.payload)) {Set-Checkpoint $local ([long]$remote.version);$plan='idle'}
        else {
          Backup-Conflict $local $remote
          Write-Host '偵測到兩邊資料不同，已停止自動覆蓋。請先比較備份。' -ForegroundColor Yellow
          $choice=Read-Host '手動確認：L 保留本機並更新雲端；C 保留雲端並更新本機；其它停止'
          if ($choice -eq 'L') {if ((Read-Snapshot $taskPath).Hash -ne $local.Hash) {throw '本機在確認期間已更新，請再次比較。'};Save-Remote $local $remote;Write-Host '已保留本機。';$plan='idle'}
          elseif ($choice -eq 'C' -and $null -ne $remote) {$latest=Get-Remote;if($null -eq $latest -or $latest.version -ne $remote.version){throw '雲端在確認期間已改變，請再次比較。'};Save-Local $local $remote;Write-Host '已保留雲端。';$plan='idle'}
          else {Write-Host '已停止；兩份資料均保留。';break}
        }
      }
      if ($plan -eq 'seed') {Save-Remote $local $null;Write-Host '已建立雲端任務，手機可登入查看。' -ForegroundColor Green}
      elseif ($plan -eq 'push') {Save-Remote $local $remote;Write-Host "$(Get-Date -Format HH:mm:ss) 已上傳本機任務"}
      elseif ($plan -eq 'pull') {Save-Local $local $remote;Write-Host "$(Get-Date -Format HH:mm:ss) 已接收雲端任務"}
      $lastError=''
    } catch {
      if ($lastError -ne $_.Exception.Message) {Write-Host "同步暫停：$($_.Exception.Message)" -ForegroundColor Yellow;$lastError=$_.Exception.Message}
    }
    Start-Sleep -Seconds 10
  }
} finally {
  if ($lock) {$lock.Dispose()}
  $script:session=$null
}