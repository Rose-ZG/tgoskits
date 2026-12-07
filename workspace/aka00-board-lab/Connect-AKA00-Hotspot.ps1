param([switch]$SelfTest)

$ErrorActionPreference = 'Stop'
$binaryHash = 'c0890d2e9478e78a687d3a7a624b4567a8c9c51837fe8a7ed45996e08cb7b71f'

function Get-Pmk([byte[]]$Password, [byte[]]$Ssid) {
    # WPA2 uses the exact SSID bytes, including SSIDs shorter than eight bytes.
    $hash = [Security.Cryptography.HMACSHA1]::new($Password)
    $saltBlock = [byte[]]::new($Ssid.Length + 4)
    $key = [byte[]]::new(32)
    $step = $null
    $block = $null
    try {
        [Array]::Copy($Ssid, $saltBlock, $Ssid.Length)
        for ($index = 1; $index -le 2; $index++) {
            $saltBlock[$saltBlock.Length - 1] = $index
            $step = $hash.ComputeHash($saltBlock)
            $block = [byte[]]$step.Clone()
            for ($round = 1; $round -lt 4096; $round++) {
                $next = $hash.ComputeHash($step)
                [Array]::Clear($step, 0, $step.Length)
                $step = $next
                for ($i = 0; $i -lt $block.Length; $i++) {
                    $block[$i] = $block[$i] -bxor $step[$i]
                }
            }
            $offset = ($index - 1) * $block.Length
            [Array]::Copy($block, 0, $key, $offset, [Math]::Min($block.Length, $key.Length - $offset))
            [Array]::Clear($step, 0, $step.Length)
            [Array]::Clear($block, 0, $block.Length)
        }
        return ,$key
    } catch {
        [Array]::Clear($key, 0, $key.Length)
        throw
    } finally {
        if ($null -ne $step) { [Array]::Clear($step, 0, $step.Length) }
        if ($null -ne $block) { [Array]::Clear($block, 0, $block.Length) }
        $hash.Dispose()
    }
}

if ($SelfTest) {
    $vectors = @{
        IEEE = 'f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e'
        ROSE = '6cbbca13cf9d89eff61e34dad9d1dd9f822bb0c4412bc1b3ad42fa69ad16e169'
    }
    foreach ($name in $vectors.Keys) {
        $key = Get-Pmk ([Text.Encoding]::ASCII.GetBytes('password')) ([Text.Encoding]::ASCII.GetBytes($name))
        try {
            $actual = [BitConverter]::ToString($key).Replace('-', '').ToLowerInvariant()
            if ($actual -ne $vectors[$name]) { throw "WPA2 self-test failed for SSID $name." }
        } finally { [Array]::Clear($key, 0, $key.Length) }
    }
    'WPA2 key derivation self-tests passed for IEEE and ROSE.'
    return
}

function Wait-Serial([string]$Pattern, [int]$Seconds) {
    $reply = ''
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
        $reply += $serial.ReadExisting()
        if ($reply -match $Pattern) { return $reply }
        if ($reply.Length -gt 8192) { $reply = $reply.Substring($reply.Length - 4096) }
        Start-Sleep -Milliseconds 25
    }
    throw 'The board did not respond in time. No further commands were sent.'
}

$ssid = Read-Host 'iPhone hotspot name (SSID)'
$ssidBytes = [Text.Encoding]::UTF8.GetBytes($ssid)
if ($ssidBytes.Length -lt 1 -or $ssidBytes.Length -gt 32 -or $ssid -match '[\x00-\x1f\x7f]') {
    throw 'Enter a hotspot name of 1 to 32 UTF-8 bytes, without control characters.'
}
$protected = Read-Host 'iPhone hotspot password' -AsSecureString
$pointer = [IntPtr]::Zero
$password = $null
$key = $null
$wire = $null
$serial = $null

try {
    if ($protected.Length -lt 8 -or $protected.Length -gt 63) {
        throw 'Enter a WPA2 password of 8 to 63 printable ASCII characters.'
    }
    $password = [byte[]]::new($protected.Length)
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($protected)
    for ($i = 0; $i -lt $password.Length; $i++) {
        $charCode = [Runtime.InteropServices.Marshal]::ReadInt16($pointer, 2 * $i)
        if ($charCode -lt 32 -or $charCode -gt 126) {
            throw 'The WPA2 password must use printable ASCII characters.'
        }
        $password[$i] = $charCode
    }
    $key = Get-Pmk $password $ssidBytes
    [Array]::Clear($password, 0, $password.Length)
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    $pointer = [IntPtr]::Zero

    $wire = [byte[]]::new(65)
    $hex = [Text.Encoding]::ASCII.GetBytes('0123456789abcdef')
    for ($i = 0; $i -lt $key.Length; $i++) {
        $wire[2 * $i] = $hex[$key[$i] -shr 4]
        $wire[2 * $i + 1] = $hex[$key[$i] -band 15]
    }
    $wire[64] = 13
    [Array]::Clear($key, 0, $key.Length)

    $encodedSsid = [Convert]::ToBase64String($ssidBytes)
    $serial = [IO.Ports.SerialPort]::new('COM11', 115200, 'None', 8, 'One')
    $serial.Handshake = 'None'
    $serial.DtrEnable = $false
    $serial.RtsEnable = $false
    $serial.WriteTimeout = 1000
    $serial.Open()
    $serial.Write([string][char]13)
    $null = Wait-Serial 'AKA00_RO_SHELL#' 4

    $command = 'cd /tmp/aka-wifi.XXFNMbkc && printf "{0}  wifi-station\n" | sha256sum -c && timeout 82 ./wifi-station "$(printf %s {1} | base64 -d)"; printf "\nAKA_STA_EXIT=%d\n" "$?"' -f $binaryHash, $encodedSsid
    $serial.Write($command + [char]13)
    $ready = Wait-Serial '(?m)^AKA_PMK_READY\r?$|^AKA_STA_EXIT=[0-9]+\r?$' 8
    if ($ready -notmatch '(?m)^AKA_PMK_READY\r?$') {
        throw 'The board did not enter no-echo credential input.'
    }
    $serial.Write($wire, 0, $wire.Length)
    [Array]::Clear($wire, 0, $wire.Length)

    $result = Wait-Serial '(?m)^AKA_STA_EXIT=[0-9]+\r?$' 84
    if ($result -notmatch '(?m)^AKA_STA_EXIT=0\r?$') {
        $detail = [regex]::Match($result, 'AKA_WIFI_FAIL (mode|SSID|PMK|commit) errno=[0-9]+')
        if ($detail.Success) { throw $detail.Value }
        throw 'WPA2 configuration did not complete. No further commands were sent.'
    }
    'WPA2 station configuration was accepted. Check the assigned IPv4 address over COM11.'
} finally {
    if ($null -ne $serial) { $serial.Dispose() }
    if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    if ($null -ne $password) { [Array]::Clear($password, 0, $password.Length) }
    if ($null -ne $key) { [Array]::Clear($key, 0, $key.Length) }
    if ($null -ne $wire) { [Array]::Clear($wire, 0, $wire.Length) }
    $protected.Dispose()
}
