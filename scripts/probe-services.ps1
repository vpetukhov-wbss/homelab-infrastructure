# Probe every homelab service over WireGuard from the owner's Windows laptop.
# Twin of scripts/probe-services.py (same list, same checks): keep the two in step.
# Each probe speaks the service's protocol far enough to see it answer, with no password:
# PostgreSQL asks for one (pg_hba admits this address), Redis and Sentinel say NOAUTH,
# RabbitMQ sends Connection.Start, SSH services show a banner, web services a status line.
# Vault's certificate is self-signed; this probe checks only that Vault answers.
#
# Run (Windows PowerShell 5.1 or later, WireGuard on):
#   powershell -ExecutionPolicy Bypass -File .\probe-services.ps1
# Output is in Bulgarian, for the owner. Nothing is written to disk.

$services = @(
  @('PostgreSQL, основна',  '10.44.0.2', 5432,  'postgres'),
  @('PostgreSQL, резервна', '10.44.0.3', 5432,  'postgres'),
  @('Redis node2',          '10.44.0.2', 6379,  'redis'),
  @('Redis node3',          '10.44.0.3', 6379,  'redis'),
  @('Sentinel node1',       '10.44.0.1', 26379, 'redis'),
  @('Sentinel node2',       '10.44.0.2', 26379, 'redis'),
  @('Sentinel node3',       '10.44.0.3', 26379, 'redis'),
  @('RabbitMQ',             '10.44.0.1', 5672,  'amqp'),
  @('RabbitMQ, уеб',        '10.44.0.1', 15672, 'http'),
  @('SFTP',                 '10.44.0.1', 2022,  'ssh'),
  @('Vault',                '10.44.0.1', 8200,  'https'),
  @('Edge (Caddy)',         '10.44.0.1', 80,    'http'),
  @('Gitea, уеб',           '10.44.0.3', 3000,  'http'),
  @('Gitea, SSH',           '10.44.0.3', 2223,  'ssh'),
  @('Хостинг за приложения','10.44.0.3', 8080,  'http')
)

function Read-Answer($stream) {
  $buf = New-Object byte[] 512
  try { $n = $stream.Read($buf, 0, $buf.Length) } catch { $n = 0 }
  if ($n -le 0) { return ,(New-Object byte[] 0) }
  return ,([byte[]]$buf[0..($n - 1)])
}

function As-Text($bytes, $skip) {
  if ($bytes.Length -le $skip) { return 'няма отговор' }
  $t = [Text.Encoding]::ASCII.GetString($bytes, $skip, $bytes.Length - $skip)
  $t = ($t -replace "`0", ' ').Trim()
  return ($t -split "`r?`n")[0]
}

function Send($stream, [byte[]]$bytes) { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush() }

function Test-Service($hostName, $port, $kind) {
  $client = New-Object Net.Sockets.TcpClient
  try {
    $wait = $client.BeginConnect($hostName, $port, $null, $null)
    if (-not $wait.AsyncWaitHandle.WaitOne(4000)) { return @($false, 'няма връзка (изтече времето)') }
    $client.EndConnect($wait)
    $stream = $client.GetStream()
    $stream.ReadTimeout = 4000
    switch ($kind) {
      'postgres' {
        $body = [byte[]](0, 3, 0, 0) + [Text.Encoding]::ASCII.GetBytes("user`0postgres`0database`0postgres`0`0")
        $len = [BitConverter]::GetBytes([int]($body.Length + 4)); [Array]::Reverse($len)
        Send $stream ([byte[]]($len + $body))
        $a = Read-Answer $stream
        if ($a.Length -gt 0 -and $a[0] -eq 82) { return @($true, 'иска парола: пуска твоя адрес') }
        return @($false, 'отказва: ' + (As-Text $a 5))
      }
      'redis' {
        Send $stream ([Text.Encoding]::ASCII.GetBytes("PING`r`n"))
        $t = As-Text (Read-Answer $stream) 0
        return @(($t.StartsWith('-NOAUTH') -or $t -eq '+PONG'), $t)
      }
      'amqp' {
        Send $stream ([byte[]](65, 77, 81, 80, 0, 0, 9, 1))
        $a = Read-Answer $stream
        if ($a.Length -gt 0 -and $a[0] -eq 1) { return @($true, 'Connection.Start') }
        return @($false, 'неочакван отговор')
      }
      'ssh' {
        $t = As-Text (Read-Answer $stream) 0
        return @($t.StartsWith('SSH-'), $t)
      }
      default {
        if ($kind -eq 'https') {
          $accept = [Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $true }
          $tls = New-Object Net.Security.SslStream($stream, $false, $accept)
          $tls.ReadTimeout = 4000
          $tls.AuthenticateAsClient($hostName, $null, [Security.Authentication.SslProtocols]::Tls12, $false)
          $stream = $tls
          $path = '/v1/sys/health'
        } else { $path = '/' }
        Send $stream ([Text.Encoding]::ASCII.GetBytes("GET $path HTTP/1.0`r`nHost: $hostName`r`n`r`n"))
        $t = As-Text (Read-Answer $stream) 0
        return @($t.StartsWith('HTTP/'), $t)
      }
    }
  } catch {
    return @($false, $_.Exception.Message)
  } finally {
    $client.Close()
  }
}

Write-Host ''
Write-Host '  Проверка на услугите през WireGuard' -ForegroundColor Cyan
Write-Host ''
$ok = 0
foreach ($s in $services) {
  $r = Test-Service $s[1] $s[2] $s[3]
  $where = '{0}:{1}' -f $s[1], $s[2]
  if ($r[0]) { $ok++; Write-Host ('  OK  ') -ForegroundColor Green -NoNewline }
  else { Write-Host ('  НЕ  ') -ForegroundColor Red -NoNewline }
  Write-Host ('{0,-22} {1,-16} {2}' -f $s[0], $where, $r[1])
}
Write-Host ''
$total = $services.Count
if ($ok -eq $total) {
  Write-Host "  Всичките $total работят. Пиши на Claude: готово" -ForegroundColor Green
} elseif ($ok -eq 0) {
  Write-Host '  Нищо не отговаря. Включи WireGuard (HomeLab) и пусни пак.' -ForegroundColor Red
} else {
  Write-Host "  Работят $ok от $total. Пиши на Claude кои са с НЕ." -ForegroundColor Yellow
}
Write-Host ''
