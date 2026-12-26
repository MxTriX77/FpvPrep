# Talks to a Betaflight flight controller over its USB serial CLI.
#   .\bf.ps1 -Commands 'diff all' -OutFile quad1.txt      read config
#   .\bf.ps1 -Commands (Get-Content base.txt) -Save        apply settings and save
# The FC reboots at the end either way (that is how Betaflight leaves CLI mode).
param(
    [string]$Port,
    [string[]]$Commands = @('status'),
    [string]$OutFile,
    [switch]$Save,
    [switch]$AllOrNothing,   # with -Save: if the FC refuses any line, save none of them
    [string]$RequireId   # only run on the drone with this chip id (the one bound in the console)
)

$ErrorActionPreference = 'Stop'

# Hard limit: this tool changes flight feel only. Anything that could alter switches, channels,
# output pins, receiver or failsafe behaviour is refused before the port is even opened.
$forbidden = '^(defaults|aux|adjrange|rxrange|rxfail|map|resource|serial|feature|servo|smix|mmix|timer|dma|vtx|vtxtable|led|color|flash_erase|msc|bind_rx|bl|escprog)\b' +
             '|^beacon\s+[^-\s]|^beeper\s+(?!-|ALL\s*$)\S' +   # beeps: off by name (-NAME), or the buzzer back on as a whole (beeper ALL); the motor beacon only off
             '|^set\s+(failsafe|pinio|serialrx|rx_|rssi|max_aux|servo|channel_forwarding|gps_rescue|box_user)'
$blocked = @($Commands | ForEach-Object { $_.Trim() } | Where-Object { $_ -match $forbidden })
if ($blocked.Count) { throw "Refused, not a flight-feel setting: $($blocked -join ' | ')" }

# Why the drone with chip id $got is not the one wanted; empty when it is. The whole id counts: two
# real drones can share its first 8 characters, and then both are named in full.
function Other-Drone([string]$got, [string]$want) {
    if ($got.StartsWith($want)) { return '' }
    $a = $got; $b = $want
    if ($got.Length -ge 8 -and $want.Length -ge 8 -and $got.Substring(0, 8) -ne $want.Substring(0, 8)) { $a = $got.Substring(0, 8); $b = $want.Substring(0, 8) }
    return "Different drone: $a (bound: $b)"
}

function Open-Port([string]$name) {
    $p = New-Object System.IO.Ports.SerialPort $name, 115200, 'None', 8, 'One'
    $p.DtrEnable = $true; $p.RtsEnable = $true; $p.ReadTimeout = 200; $p.NewLine = "`n"
    try { $p.Open() } catch { $p.Dispose(); throw }
    return $p
}
# Ports that can be a drone right now. Windows' own list keeps ports that are gone: on the
# workshop PC it held four COM4 entries with nothing plugged in, and opening one fails with "file
# not found", which used to come out as "busy, close Betaflight" even across restarts. It also
# holds Bluetooth links and built-in ports, never a drone (a Bluetooth port can hang on open).
# QueryDosDevice says whether the port exists now and what is behind it. The same check is in
# fpv.ps1 (Drone-Ports), which waits for the drone.
function Drone-Ports {
    if (-not ('FpvW.K' -as [type])) {
        Add-Type -Namespace FpvW -Name K -MemberDefinition '[DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern uint QueryDosDevice(string name, System.Text.StringBuilder target, int max);'
    }
    $sb = New-Object System.Text.StringBuilder 512; $out = @()
    foreach ($n in @([System.IO.Ports.SerialPort]::GetPortNames() | Select-Object -Unique)) {
        [void]$sb.Clear()
        if ([FpvW.K]::QueryDosDevice($n, $sb, 512) -eq 0) { continue }
        if ("$sb" -match '\\Device\\(BthModem|Serial)\d') { continue }
        $out += $n
    }
    return ,$out
}
# Why a port would not open: in use by another program, gone, or the USB side not working
function Port-Why($e) {
    $x = $e; while ($x.InnerException) { $x = $x.InnerException }
    if ($x -is [System.UnauthorizedAccessException]) { return 'inuse' }
    if ($x -is [System.IO.FileNotFoundException] -or "$($x.Message)" -match 'does not exist|Could not find') { return 'gone' }
    return 'broken'
}
# Programs that hold a drone's port while connected, if one is running (the web configurator in a
# browser cannot be told apart from any other browser, so it is only named in the message)
function Port-Holders {
    $rx = 'betaflight|inav|emuflight|expresslrs|edgetx|blheli|esc-configurator|bluejay|putty|termite|realterm|arduino'
    try { return @(Get-Process | Where-Object { $_.ProcessName -match $rx } | ForEach-Object { $_.ProcessName } | Select-Object -Unique) } catch { return @() }
}
function Open-Failed([string[]]$names, [string[]]$why, [string]$detail) {
    if ($why -contains 'inuse') {
        $who = Port-Holders
        if ($who.Count) { throw "$($names -join ', ') is in use by $($who -join ', ')." }
        throw "$($names -join ', ') is in use by another program."
    }
    if ($why -contains 'broken') { throw "USB not working on $($names -join ', '): $detail" }
    throw 'No serial port found. Is the drone plugged in by USB?'
}
$sp = $null
if ($Port) {
    try { $sp = Open-Port $Port }
    catch { Open-Failed @($Port) @(Port-Why $_.Exception) $_.Exception.Message }
} else {
    # Each flight controller gets its own port number in Windows. Wait a little for the list to
    # settle; if several real ports remain, try flight controllers' USB serial (ST or Artery chip)
    # first, newest number first, and take the first that opens.
    $ports = @()
    for ($try = 0; $try -lt 10; $try++) {
        $ports = Drone-Ports
        if ($ports.Count -eq 1) { break }
        Start-Sleep -Milliseconds 500
    }
    if ($ports.Count -eq 0) { throw 'No serial port found. Is the drone plugged in by USB?' }
    $newest = { param($list) @($list | Sort-Object { [int]($_ -replace '\D') } -Descending) }
    $pick = $ports
    if ($ports.Count -gt 1) {
        $fc = @(); $present = @()
        try {
            foreach ($u in @(Get-CimInstance Win32_PnPEntity -Filter "Name LIKE '%(COM%'")) {
                if ($u.Name -notmatch '\((COM\d+)\)') { continue }
                $com = $Matches[1]; if ($ports -notcontains $com) { continue }
                if ($u.DeviceID -match 'VID_(0483|2E3C)') { $fc += $com } else { $present += $com }
            }
        } catch { }
        $pick = @(@(& $newest $fc) + @(& $newest $present) + @(& $newest $ports) | Select-Object -Unique)
    }
    $why = @(); $detail = ''
    foreach ($name in $pick) { try { $sp = Open-Port $name; $Port = $name; break } catch { $sp = $null; $why += Port-Why $_.Exception; $detail = $_.Exception.Message } }
    if (-not $sp) { Open-Failed $pick $why $detail }
}
# Read until the line has been quiet for $idleMs
function Read-Reply([int]$idleMs = 600, [int]$maxMs = 30000) {
    $sb = New-Object System.Text.StringBuilder
    $total = [Diagnostics.Stopwatch]::StartNew()
    $idle = [Diagnostics.Stopwatch]::StartNew()
    while ($idle.ElapsedMilliseconds -lt $idleMs -and $total.ElapsedMilliseconds -lt $maxMs) {
        if ($sp.BytesToRead -gt 0) {
            [void]$sb.Append($sp.ReadExisting())
            $idle.Restart()
        } else {
            Start-Sleep -Milliseconds 20
        }
    }
    $sb.ToString()
}

try {
    Start-Sleep -Milliseconds 300
    $sp.DiscardInBuffer()
    $sp.Write('#')
    $banner = Read-Reply
    for ($try = 1; $banner -notmatch 'CLI' -and $try -le 3; $try++) {
        # A session cut off by the cable leaves a drone that stays powered (battery in) in command
        # mode: it only echoes the '#', and it stays so until it is powered off. Clear whatever
        # half line it holds (backspaces) and ask for a fresh prompt (Ctrl-L): nothing is run.
        $sp.Write(([string][char]127) * 260 + [char]12)
        $again = Read-Reply
        if ($again -match '#\s*$') {
            # a motor run cut off the same way would still be turning: stop it
            $sp.WriteLine('motor 255 1000'); [void](Read-Reply)
            $banner = 'CLI (already in command mode)'; break
        }
        # or it is still starting up: ask again
        Start-Sleep -Milliseconds 1000
        $sp.Write('#'); $banner = Read-Reply
    }
    if ($banner -notmatch 'CLI') { throw "No CLI answer on $Port." }

    # the drone must be the one bound in the console: its id is read before anything is sent.
    # Another one is let go with exit, or it would stay in command mode until it is powered off.
    if ($RequireId) {
        $sp.WriteLine('mcu_id'); $m = [regex]::Match((Read-Reply), 'mcu_id (\w{8,})')
        if (-not $m.Success) { $sp.WriteLine('diff all'); $m = [regex]::Match((Read-Reply 1500), 'mcu_id (\w{8,})') }
        $no = 'Could not read the drone id.'; if ($m.Success) { $no = Other-Drone $m.Groups[1].Value $RequireId }
        if ($no) { $sp.WriteLine('exit'); Start-Sleep -Milliseconds 500; throw $no }
    }

    $log = New-Object System.Text.StringBuilder
    $problems = @()
    foreach ($c in $Commands) {
        $c = $c.Trim()
        if (-not $c -or $c.StartsWith('#') -or $c -eq 'save' -or $c -eq 'exit') { continue }
        $sp.WriteLine($c)
        $idleMs = 600
        if ($c -match '^(diff|dump)') { $idleMs = 1500 }
        $reply = Read-Reply $idleMs
        [void]$log.Append($reply)
        if ($reply -match '(?i)###\s*ERROR|invalid (name|value|argument)|unknown command|parse error|not allowed|out of range') { $problems += $c }
    }

    # leaving with exit drops whatever was set
    $keep = $Save -and -not ($AllOrNothing -and $problems.Count)
    if ($keep) { $sp.WriteLine('save') } else { $sp.WriteLine('exit') }
    Start-Sleep -Milliseconds 500

    $text = $log.ToString()
    if ($OutFile) { Set-Content -Path $OutFile -Value $text -Encoding utf8 }
    $text
    if ($problems.Count) {
        Write-Output "`n### REJECTED BY THE FC ($($problems.Count)):"
        $problems | ForEach-Object { Write-Output "   $_" }
    }
    if ($keep) { Write-Output "`n### Saved. FC is rebooting." } else { Write-Output "`n### Nothing saved. FC is rebooting." }
}
finally {
    # If a motor command was part of this run, make sure nothing is left spinning
    if ($sp.IsOpen -and ($Commands -match '^\s*motor\s')) { try { $sp.WriteLine('motor 255 1000') } catch {} }
    # The FC is already rebooting here, so the port can vanish under us; that is fine
    try { if ($sp.IsOpen) { $sp.Close() } } catch {}
    # always let go of the port, even one that vanished mid-session: a handle left open keeps a
    # dead port in Windows' list, which is how two ports showed up after a drone dropped off
    try { if ($sp) { $sp.Dispose() } } catch {}
}
