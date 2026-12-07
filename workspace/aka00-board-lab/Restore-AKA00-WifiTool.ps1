$ErrorActionPreference='Stop'
$bytes=[IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'aka00-wifi-station.c'))
$sha=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
if ($sha -ne '91e934cba8baf6d600268968c69e43ef1975dc517e9e80abb8979694573a6890') {throw 'Unexpected source hash'}
$b64=[Convert]::ToBase64String($bytes)
$p='/tmp/aka-wifi.XXFNMbkc'
$s=[IO.Ports.SerialPort]::new('COM11',115200,'None',8,'One')
$s.DtrEnable=$false; $s.RtsEnable=$false; $s.WriteTimeout=1000
function Wait-Result([string]$pattern,[int]$seconds) {
 $all='';$t=[Diagnostics.Stopwatch]::StartNew()
 while($t.Elapsed.TotalSeconds -lt $seconds) {
  $all+=$s.ReadExisting()
  if($all -match $pattern){return $all}
  Start-Sleep -Milliseconds 15
 }
 throw 'Serial result timed out'
}
try {
 $s.Open()
 $s.Write([string][char]13)
 $null=Wait-Result 'AKA00_RO_SHELL#' 4
 $line='if awk ''$2=="/" && $4=="ro" {r=1} $2=="/tmp" && $3=="tmpfs" {t=1} END {exit !(r&&t)}'' /proc/mounts && test -r /proc/sys/kernel/random/boot_id && (umask 077; mkdir /tmp/aka-wifi.XXFNMbkc && cd /tmp/aka-wifi.XXFNMbkc && set -C && : > upload.b64); then printf "\nAKA_SOURCE_READY\n"; fi'
 $s.Write($line+[char]13)
 $null=Wait-Result '(?m)^AKA_SOURCE_READY\r?$' 6
 for($i=0;$i -lt $b64.Length;$i+=360) {
  $piece=$b64.Substring($i,[Math]::Min(360,$b64.Length-$i))
  $tag="AKA_SRC_$i"
  $s.Write("printf '%s' '$piece' >> $p/upload.b64 && printf '\n$tag\n'"+[char]13)
  $null=Wait-Result "(?m)^$tag\r?$" 5
 }
 $line='cd /tmp/aka-wifi.XXFNMbkc && umask 077 && set -C && base64 -d upload.b64 > wifi-station.c && test "$(wc -c < wifi-station.c)" -eq {0} && printf "{1}  wifi-station.c\n" | sha256sum -c && printf "AKA_SRC_HASH_OK\n" && export TMPDIR=/tmp/aka-wifi.XXFNMbkc && test ! -e wifi-station && test ! -L wifi-station && timeout 25 gcc -D_GNU_SOURCE -B/usr/libexec/gcc/riscv64-alpine-linux-musl/15.2.0/ -B/usr/lib/gcc/riscv64-alpine-linux-musl/15.2.0/ -B/usr/bin/ -std=c11 -O2 -Wall -Wextra -Werror -fdiagnostics-color=never wifi-station.c -o wifi-station && chmod 700 wifi-station && ./wifi-station --self-test && printf "AKA_BINARY %s\n" "$(sha256sum wifi-station)"; printf "\nAKA_BUILD_END\n"' -f $bytes.Length,$sha
 $s.Write($line+[char]13)
 $result=Wait-Result '(?m)^AKA_BUILD_END\r?$' 35
 ($result -split '\r?\n') | Where-Object {$_ -match '^AKA_|error:|undefined reference|cannot'}
 if($result -notmatch '(?m)^AKA_WIFI_SELF_TEST_OK\r?$' -or $result -notmatch '(?m)^AKA_SRC_HASH_OK\r?$' -or $result -notmatch '(?m)^AKA_BINARY c0890d2e9478e78a687d3a7a624b4567a8c9c51837fe8a7ed45996e08cb7b71f  wifi-station\r?$'){throw 'On-board integrity or self-test failed'}
} finally {$s.Dispose()}
