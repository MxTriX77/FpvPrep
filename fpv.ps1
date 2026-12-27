# FPV PREP console engine. Started by FPV.cmd.
#   bind "NAME"                 find the drone on USB and show what it is. Writes nothing.
#   bind "NAME" -n              the same, and first saves a new profile from the standard set
#   info, bind "NAME" -info     what the drone's chip says about itself. Writes nothing.
#   status                      full check: health and rates. Writes nothing.
#   motors [-N]                 motor check, N seconds
#   set rates / set throttle    write the type's saved stick settings / its throttle curve (else the standard one)
#   set name X                  change the name the drone shows on its OSD
#   set liftoff N [-p NAME]     the OSD throttle at lift-off; refits the type's curve outside 30-50
#   set sticks on|off           show or hide the stick pictures on the OSD
#   yaw more, pitch roll less   adjust the bound drone; the change is remembered for the type
#   yaw more -drone             the same for this drone only, the type's profile stays as it is
# All text and command words come from lang\<Lang>.ps1; this file holds only the logic.
# Every exchange with the drone goes through bf.ps1, which refuses anything about switches,
# channels, receiver, failsafe or pins before the port is opened.
param(
    [string]$Lang = 'en',
    [string]$Run,
    [string]$DataRoot,      # where presets\ and quads\ live; defaults to this folder
    [switch]$NoMain         # define everything but do not start: used by tests\sim.ps1
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $DataRoot) { $DataRoot = $root }
$bf = Join-Path $root 'bf.ps1'
$quads = Join-Path $DataRoot 'quads'
$presets = Join-Path $DataRoot 'presets'
foreach ($dir in $quads, $presets) { if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null } }

$script:STR = & (Join-Path $root "lang\$Lang.ps1")
function T([string]$key) {
    $s = $script:STR[$key]
    if ($null -eq $s) { return "<$key>" }
    if ($args.Count) { return ($s -f $args) }
    return $s
}

$WIDTH = 72
$fancy = -not [Console]::IsOutputRedirected
if (-not $fancy) { [Console]::OutputEncoding = [Text.Encoding]::UTF8 }

# ---------------------------------------------------------------- screen
# Glyphs are built from code points so this file stays plain ASCII.
$LIT = [string][char]0x2593; $SHD = [string][char]0x2591; $BLK = [string][char]0x2588
$TEE = [string][char]0x251C + [string][char]0x2500
$IND = ' ' * 5       # sub-lines sit under the step text
$script:pending = $false; $script:col = 62; $script:frame = 0
# The version, raised with every published change: the last number for each step (a fix, a new or
# changed command), the middle one for a bigger round of work, the first when the way of working
# changes (2.0: bind became a session). History in the README.
$VERSION = '2.17.2'
$script:cur = $null       # the drone bound in this window: id, name, craft
$script:boundId = ''      # its whole chip id
# several commands on one line: $batch while a && group runs; $bad: the command just run failed or was
# declined, so the rest of the line stops; $settle: the drone is restarting after the command before
$script:batch = $null; $script:bad = $false; $script:settle = $false; $script:talked = $false; $script:atomic = $false
$script:motorLog = ''

# A step line stays open while its work runs; the next thing printed closes it with a mark
function Close-Pending([string]$status = 'OK') {
    if (-not $script:pending) { return }
    $script:pending = $false
    $color = @{ OK = 'Green'; WARN = 'Yellow'; FAIL = 'Red' }[$status]
    $text = @{ OK = (T 'st_ok'); WARN = (T 'st_warn'); FAIL = (T 'st_fail') }[$status]
    if ($fancy) { [Console]::CursorLeft = $script:col; Write-Host (' ' * 9) -NoNewline; [Console]::CursorLeft = $script:col }
    Write-Host ' [' -ForegroundColor DarkGray -NoNewline
    Write-Host $text -ForegroundColor $color -NoNewline
    Write-Host ']' -ForegroundColor DarkGray
}
function Tick {
    if (-not ($fancy -and $script:pending)) { return }
    $w = 6; $p = $script:frame % (2 * $w - 2); if ($p -ge $w) { $p = 2 * $w - 2 - $p }; $script:frame++
    $s = ''; for ($k = 0; $k -lt $w; $k++) { if ($k -eq $p) { $s += $LIT } else { $s += $SHD } }
    [Console]::CursorLeft = $script:col
    Write-Host " [$s]" -ForegroundColor Cyan -NoNewline
}
function Busy([int]$ms) {
    if (-not $fancy) { Start-Sleep -Milliseconds $ms; return }
    for ($t = 0; $t -lt $ms; $t += 90) { Tick; Start-Sleep -Milliseconds 90 }
}
function Type-Out([string]$t, [string]$color) {
    if (-not $fancy) { Write-Host $t -ForegroundColor $color -NoNewline; return }
    for ($k = 0; $k -lt $t.Length; $k += 4) { Write-Host $t.Substring($k, [Math]::Min(4, $t.Length - $k)) -ForegroundColor $color -NoNewline; Start-Sleep -Milliseconds 8 }
}
# While a && group works out its changes only what changes is shown: no steps, lists or bars
function Planning { return ($script:batch -and $script:batch.plan) }
function Step([string]$t, [switch]$Plain) {
    if ((Planning) -and -not $Plain) { return }
    Close-Pending
    Write-Host '  >> ' -ForegroundColor Cyan -NoNewline
    Type-Out $t 'White'
    if ($Plain) { Write-Host ''; return }
    $d = $script:col - 5 - $t.Length - 1; if ($d -lt 2) { $d = 2 }
    Write-Host (' ' + ('.' * $d)) -ForegroundColor DarkGray -NoNewline
    if ($fancy) { $script:col = [Console]::CursorLeft }
    $script:pending = $true
}
function Item([string]$t) { if (Planning) { return }; Close-Pending; Write-Host "$IND$TEE " -ForegroundColor DarkCyan -NoNewline; Write-Host $t -ForegroundColor Gray }
function Ok([string]$t)   { if (Planning) { return }; Close-Pending; Write-Host "$IND[+] $t" -ForegroundColor Green }
function Note([string]$t) { Close-Pending; Write-Host "$IND[i] $t" -ForegroundColor DarkGray }
function Warn([string]$t) { Close-Pending 'WARN'; Write-Host "$IND[!] $t" -ForegroundColor Yellow }
function Usage([string]$t) { $script:bad = $true; Note $t }   # how to type it: the command did nothing
function Fail([string]$t) { $script:bad = $true; Close-Pending 'FAIL'; Write-Host "$IND[x] $t" -ForegroundColor Red }
function Kv([string]$l, [string]$r, [string]$color = 'Cyan') {
    if ((Planning) -and $l -eq (T 'kv_drone')) { return }   # the same drone for the whole group
    Close-Pending
    $d = $WIDTH - $IND.Length - $l.Length - $r.Length - 2; if ($d -lt 2) { $d = 2 }
    Write-Host "$IND$l " -ForegroundColor Gray -NoNewline
    Write-Host ('.' * $d) -ForegroundColor DarkGray -NoNewline
    Write-Host " $r" -ForegroundColor $color
}
# Everything healthy is packed tight: label grey, value green, about four to a line
function Chips([string[]]$pairs) {
    Close-Pending
    if ($pairs.Count -eq 0) { return }
    $x = 0; Write-Host $IND -NoNewline
    for ($i = 0; $i -lt $pairs.Count; $i += 2) {
        $len = $pairs[$i].Length + 1 + $pairs[$i + 1].Length + 3
        if ($x + $len - 3 -gt ($WIDTH - $IND.Length + 3) -and $x -gt 0) { Write-Host ''; Write-Host $IND -NoNewline; $x = 0 }
        Write-Host "$($pairs[$i]) " -ForegroundColor Gray -NoNewline
        Write-Host "$($pairs[$i + 1])   " -ForegroundColor Green -NoNewline
        $x += $len
    }
    Write-Host ''
}
function Bar([string]$text, [string]$bg) {
    if (Planning) { return }
    Close-Pending
    $t = "  $text"; if ($t.Length -lt $WIDTH) { $t = $t + (' ' * ($WIDTH - $t.Length)) }
    Write-Host '  ' -NoNewline; Write-Host $t -ForegroundColor Black -BackgroundColor $bg
}
function Rule([string]$label) {
    if (Planning) { Close-Pending; Write-Host "  $($script:batch.n)  " -ForegroundColor DarkCyan -NoNewline; Write-Host $label -ForegroundColor White; return }
    Close-Pending; Write-Host ''; Bar $label 'DarkCyan'
}
function Read-Answer { return $Host.UI.ReadLine() }
function Ask([string]$q) {
    Close-Pending
    Write-Host "$IND[?] $q $(T 'yn') " -ForegroundColor Yellow -NoNewline
    $yes = "$(Read-Answer)" -match (T 'yes_rx'); if (-not $yes) { $script:bad = $true }; return $yes
}
function Took($clock) { return ((T 'sec') -f $clock.Elapsed.TotalSeconds) }

# ---------------------------------------------------------------- verdict
# Severity everywhere: 0 fine, 1 remarks, 2 do not fly.
function Verdict([int]$sev, [string]$who, [string]$good, $clock) {
    Write-Host ''
    if ($sev -ge 2) { $script:bad = $true; Bar (T 'v_fail' $who (Took $clock)) 'Red' }
    elseif ($sev -eq 1) { Bar (T 'v_warn' $who (Took $clock)) 'Yellow' }
    else { Bar (T 'v_good' $who $good (Took $clock)) 'Green' }
}
function Log([string]$t) {
    if (Planning) { $script:batch.log += $t; return }   # kept until the drone has confirmed
    Add-Content -Path (Join-Path $quads 'log.txt') -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $t) -Encoding utf8
}

# bf.ps1 speaks English; its errors are mapped to the console's language here
function Local-Error([string]$m) {
    foreach ($e in $script:STR['errors']) { if ($m -match $e[0]) { return ($e[1] -f $m, $Matches[1], $Matches[2]) } }
    return $m
}

# ---------------------------------------------------------------- drone I/O
# Ports that can be a drone right now: Windows' list also keeps ports that are gone (four COM4
# entries with nothing plugged in, on the workshop PC), Bluetooth links and built-in ports. The
# same check is in bf.ps1, which explains it.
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
function Wait-Port([int]$seconds = 15) {
    for ($i = 0; $i -lt $seconds * 10; $i++) {
        if ((Drone-Ports).Count -gt 0) { return $true }
        Tick; Start-Sleep -Milliseconds 100
    }
    return $false
}
# With no port after the wait: is something plugged in that Windows could not start (bad cable or
# contact), or a drone in firmware-flashing mode (it has no serial port then)? English, like
# bf.ps1's messages, and mapped to the console's language the same way. Empty when nothing is seen.
function Usb-Hint {
    try {
        $usb = @(Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE 'USB%'")
        foreach ($u in $usb) { if ($u.DeviceID -match 'VID_(0483|2E3C)&PID_DF11') { return 'Drone in DFU mode.' } }
        # only what looks like a drone: a device that failed to say what it is (Windows lists it as
        # VID_0000, "Unknown USB Device"), or a flight controller's or USB-serial chip with an
        # error. Not any other gadget with a missing driver, not one switched off on purpose (22).
        foreach ($u in $usb) {
            $c = [int]$u.ConfigManagerErrorCode
            if ($c -ne 0 -and $c -ne 22 -and $u.DeviceID -match 'VID_(0000|0483|2E3C|10C4|1A86|0403)') { return "USB device failed to start (code $c)." }
        }
    } catch { }
    return ''
}

# bf.ps1 runs on a second thread so the scanner on the open step line keeps moving
function Run-BF([string[]]$commands, [bool]$save) {
    $ps = [powershell]::Create()
    try {
        [void]$ps.AddCommand($bf).AddParameter('Commands', $commands)
        if ($save) { [void]$ps.AddParameter('Save', $true) }
        if ($script:requireId) { [void]$ps.AddParameter('RequireId', $script:requireId) }
        if ($script:atomic) { [void]$ps.AddParameter('AllOrNothing', $true) }
        $h = $ps.BeginInvoke()
        while (-not $h.IsCompleted) { Tick; Start-Sleep -Milliseconds 90 }
        $res = $ps.EndInvoke($h)
        if ($ps.Streams.Error.Count) { throw $ps.Streams.Error[0].Exception }
        return ($res | ForEach-Object { "$_" }) -join "`n"
    } finally { $ps.Dispose() }
}

# One bf.ps1 session. Every session ends with the drone restarting, so wait for it first.
function Talk([string[]]$commands, [switch]$Save, [switch]$AfterReboot) {
    # the command before this one on the same line left the drone restarting
    if ($script:settle) { $AfterReboot = $true; $script:settle = $false }
    $script:talked = $true
    if ($AfterReboot) { Busy 2000 }
    if (-not (Wait-Port 15)) { $h = Usb-Hint; if ($h) { throw $h }; throw 'No drone on USB.' }
    if ($AfterReboot) { Busy 3000 }
    for ($try = 1; $try -le 6; $try++) {
        try { return (Run-BF $commands ([bool]$Save)) }
        catch {
            if ("$($_.Exception.Message) $($_.Exception.InnerException.Message)" -notmatch 'in use by|USB not working|No serial|not functioning|port is closed') { throw }
            if ($try -eq 6) { throw }
            Busy 2000
        }
    }
}

function Lines([string]$text) { $text -split "`r?`n" | ForEach-Object { $_.Trim() } }

# The name a drone's records are kept under: the first 8 characters of its chip id. They are not its
# own, two real drones can share them; the one that comes second goes by its whole id. The first copy
# of a drone (its "before" listing) holds the whole id and says whose the short one is.
function Drone-Key([string]$full) {
    if ($full.Length -le 8) { return $full }
    $short = $full.Substring(0, 8)
    $owners = @(Get-ChildItem $quads -Filter "*_${short}_before.txt" | ForEach-Object { ([regex]::Match((Get-Content $_.FullName -Raw), 'mcu_id (\w+)')).Groups[1].Value } | Where-Object { $_ })
    if ($owners.Count -and $owners -notcontains $full) { return $full }
    return $short
}

# What a command inside a && group reads: the drone's one reading with the changes queued so far
function Batch-View {
    $r = $script:batch.real; $d = @{}; foreach ($k in $r.Keys) { $d[$k] = $r[$k] }
    $v = @{}; foreach ($k in $r.vals.Keys) { $v[$k] = $r.vals[$k] }
    foreach ($k in $script:batch.sets.Keys) { if ($v.ContainsKey($k)) { $v[$k] = "$($script:batch.sets[$k])" } }
    $d.vals = $v
    if ($script:batch.sets.Contains('craft_name')) { $d.craft = @("$($script:batch.sets['craft_name'])" -split '\s+')[0] }
    # as a real reading does: the curve the drone holds (will hold) is remembered for set liftoff
    $held = Thr-Get $v; if ($r.id -and $held) { $script:seenThr[$r.id] = $held }
    return $d
}

# Whether the drone answered to the end. "diff all" closes with the line save, and after the last
# setting of "dump" comes the bare prompt (the same in Betaflight 4.0 to 2026.6, by its source).
function Whole-Answer([string]$raw) {
    $marks = '^save$', '^#?\s*dump$', '^rateprofile \d+$', '^set \w+ = ', '^#$'; $n = 0
    foreach ($l in ($raw -split "`r?`n")) { if ($n -lt $marks.Count -and $l.Trim() -match $marks[$n]) { $n++ } }
    return ($n -eq $marks.Count)
}
# Reads the drone in one session:
#   status, dshot_telemetry_info   health facts (only with -Health)
#   diff all                       what goes to disk, plus id, name, firmware
#   dump                           the real current values, including ones still at firmware
#                                  default, which diff does not list
# Values come from the active PID profile and the active rate profile.
function Read-Drone([switch]$AfterReboot, [switch]$Health) {
    if ($script:batch -and $script:batch.real -and -not $script:batch.flush) { return (Batch-View) }
    $cmds = @('diff all', 'dump'); if ($Health) { $cmds = @('status', 'dshot_telemetry_info') + $cmds }
    $raw = Talk $cmds -AfterReboot:$AfterReboot
    # Half an answer is read again, twice at most: on 2026-10-15 a drone answered "diff all" and nothing
    # to "dump", and its arrival record was saved empty. Then the command stops; only the reading back
    # after a write goes on, and whatever is missing there is reported as not confirmed.
    for ($visit = 1; -not (Whole-Answer $raw); $visit++) {
        Log "reading $visit answered only in part"
        if ($visit -eq 3) { if ($AfterReboot) { break }; throw 'The drone answered only in part.' }
        Warn (T 'w_part'); Step (T 's_again')
        $raw = Talk $cmds -AfterReboot
    }
    $all = @($raw -split "`r?`n")
    $iDiff = -1; $iDump = -1
    for ($i = 0; $i -lt $all.Count; $i++) {
        if ($iDiff -lt 0 -and $all[$i] -match '^(#\s*)?diff all\s*$') { $iDiff = $i }
        if ($all[$i] -match '^(#\s*)?dump\s*$') { $iDump = $i }
    }
    if ($iDiff -lt 0) { $iDiff = 0 }
    $head = ''; if ($iDiff -gt 0) { $head = ($all[0..($iDiff - 1)] -join "`n") }
    $diff = $raw; $dump = @()
    if ($iDump -gt $iDiff) { $diff = ($all[$iDiff..($iDump - 1)] -join "`n"); $dump = $all[$iDump..($all.Count - 1)] }

    $master = @{}; $prof = @{}; $rate = @{}; $sec = 'm'; $n = '0'; $actP = $null; $actR = $null; $restore = ''
    foreach ($l in $dump) {
        $l = $l.Trim()
        if ($l -match '^# restore original (rate)?profile') { $restore = 'p'; if ($Matches[1]) { $restore = 'r' }; continue }
        if ($l -match '^profile (\d+)$') { if ($restore -eq 'p') { $actP = $Matches[1]; $restore = '' } else { $sec = 'p'; $n = $Matches[1]; if (-not $prof[$n]) { $prof[$n] = @{} } }; continue }
        if ($l -match '^rateprofile (\d+)$') { if ($restore -eq 'r') { $actR = $Matches[1]; $restore = '' } else { $sec = 'r'; $n = $Matches[1]; if (-not $rate[$n]) { $rate[$n] = @{} } }; continue }
        if ($l -match '^set (\w+) = (.*)$') {
            if ($sec -eq 'm') { $master[$Matches[1]] = $Matches[2].Trim() }
            elseif ($sec -eq 'p') { $prof[$n][$Matches[1]] = $Matches[2].Trim() }
            else { $rate[$n][$Matches[1]] = $Matches[2].Trim() }
        }
    }
    if ($null -eq $actP) { $actP = @($prof.Keys | Sort-Object)[0] }
    if ($null -eq $actR) { $actR = @($rate.Keys | Sort-Object)[0] }
    $vals = @{}
    foreach ($k in $master.Keys) { $vals[$k] = $master[$k] }
    if ($actP -and $prof[$actP]) { foreach ($k in $prof[$actP].Keys) { $vals[$k] = $prof[$actP][$k] } }
    if ($actR -and $rate[$actR]) { foreach ($k in $rate[$actR].Keys) { $vals[$k] = $rate[$actR][$k] } }

    # The throttle curve of every OTHER rate profile, from the diff (a value it does not list is the
    # firmware default: mid 50, expo 0). Used to recover a curve an old version of this tool overwrote
    # in the active profile.
    $thr = @{}; $rp = $null; $actDiff = '0'; $restoring = $false
    foreach ($line in ($diff -split "`r?`n")) {
        $line = $line.Trim()
        if ($line -match '^# restore original rateprofile') { $restoring = $true; continue }
        if ($line -match '^rateprofile (\d+)$') {
            if ($restoring) { $actDiff = $Matches[1]; $restoring = $false; $rp = $null } else { $rp = $Matches[1]; $thr[$rp] = @{ mid = '50'; expo = '0' } }
            continue
        }
        if ($rp -and $line -match '^set thr_mid = (\d+)') { $thr[$rp].mid = $Matches[1] }
        if ($rp -and $line -match '^set thr_expo = (\d+)') { $thr[$rp].expo = $Matches[1] }
    }
    $otherThr = @($thr.Keys | Where-Object { $_ -ne $actDiff } | ForEach-Object { "$($thr[$_].mid)/$($thr[$_].expo)" } | Sort-Object -Unique)
    $full = ([regex]::Match($diff, 'mcu_id (\w{8,})')).Groups[1].Value
    $id = Drone-Key $full
    # the throttle curve each drone held when last read (after a write too): for set liftoff, when
    # the type has no other drone on record
    $held = Thr-Get $vals; if ($id -and $held) { $script:seenThr[$id] = $held }

    $fw = ([regex]::Match($diff, 'Betaflight / \S+ \(\S+\) (\S+)')).Groups[1].Value
    # which of the two throttle curves this drone has; a version not checked is kept by its name
    if ($id) {
        $hov = $null -ne $vals['thr_hover']
        if ($hov -and $fw -match '^(2025\.12|2026\.6)\.') { $script:thrKind[$id] = 'newer' }
        elseif (-not $hov -and $fw -notmatch '^20\d\d\.') { $script:thrKind[$id] = 'older' }
        else { $script:thrKind[$id] = $(if ($fw) { $fw } else { '(?)' }) }
    }

    $d = @{
        head  = $head; diff = $diff; vals = $vals; otherThr = $otherThr
        id    = $id; full = $full
        craft = ([regex]::Match($diff, 'craft_name = (\S+)')).Groups[1].Value
        fw    = $fw
        # frame type; diff lists it only when it is not the firmware default, quad X
        mixer = $(if ($diff -match '(?m)^\s*mixer (\w+)') { $Matches[1] } else { 'QUADX' })
    }
    if ($script:batch -and -not $script:batch.flush) { $script:batch.real = $d }
    $script:lastRead = $d
    return $d
}

# ---------------------------------------------------------------- saved settings
# presets\<NAME>.txt holds a quad type's settings; presets\drones\<id>.txt one drone's tweaks.
# Both are lines of "set key = value".
function Read-Settings([string]$file) {
    $h = [ordered]@{}
    if (Test-Path $file) { foreach ($l in (Get-Content $file -Encoding UTF8)) { if ($l -match '^\s*set (\w+) = (.+?)\s*$') { $h[$Matches[1]] = $Matches[2] } } }
    return $h
}
function Write-Settings([string]$file, $add, [string[]]$header) {
    $cur = @($header); if (Test-Path $file) { $cur = @(Get-Content $file -Encoding UTF8) }
    $cur = @($cur | Where-Object { -not ($_ -match '^\s*set (\w+) = ' -and $add.Contains($Matches[1])) })
    Set-Content $file ($cur + @($add.Keys | ForEach-Object { "set $_ = $($add[$_])" })) -Encoding utf8
}
function Pairs($h) { return (($h.Keys | ForEach-Object { "$_=$($h[$_])" }) -join '; ') }
function Save-Preset([string]$name, $add) {
    $h = @("# Saved settings for '$name'. Created by FPV PREP on $(Get-Date -Format 'yyyy-MM-dd').")
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file)) {
        # a new type starts from the standard set, so its file is complete on its own
        $all = Read-Settings $stdFile; foreach ($k in $add.Keys) { $all[$k] = $add[$k] }; $add = $all
    }
    Write-Settings $file $add $h
    # the D pair is kept under one naming only (see Pid-For): the names just saved replace the other
    $drop = ''; if ($add.Contains('d_max_roll')) { $drop = 'min' } elseif ($add.Contains('d_min_roll')) { $drop = 'max' }
    if ($drop) { Set-Content $file @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch "^\s*set d_${drop}_(roll|pitch) = " }) -Encoding utf8 }
    Log "$name preset updated: $(Pairs $add)"
}
# What this drone should have: its type's settings with its own tweaks on top. A type with no
# file of its own gets the standard set (presets\_default.txt), flagged as std.
$stdFile = Join-Path $presets '_default.txt'
function Wanted([string]$name, [string]$id) {
    $want = [ordered]@{}
    $src = Join-Path $presets "$name.txt"
    $std = (-not (Test-Path $src)) -and (Test-Path $stdFile)
    if ($std) { $src = $stdFile }
    $p = Read-Settings $src; foreach ($k in $p.Keys) { $want[$k] = $p[$k] }
    $o = Read-Settings (Join-Path $presets "drones\$id.txt"); foreach ($k in $o.Keys) { $want[$k] = $o[$k] }
    return @{ want = $want; own = $o; hasPreset = (Test-Path $src); std = $std }
}
# The throttle curve a type flies with: its own (or a per-drone file's), else the standard start
# curve. @(mid, expo), or nothing when neither names one.
$script:seenThr = @{}
# Betaflight has two throttle curves. Up to 4.5 it is thr_mid and thr_expo. From 2025.12 on the curve
# is bent through a hover point (thr_mid on the stick, thr_hover in power), and the same two numbers
# mean something else: thr_mid 100 with thr_hover 50 gives 50 % power at FULL stick. A curve here is
# @(mid, expo) for the older kind and @(mid, expo, hover) for the newer. A type's curve is kept in the
# older numbers (the newer only when typed by hand on such a drone), every step is worked out on them,
# and Thr-For turns it into the drone's own kind just before it is written. The newer kind was checked
# in the source of 2025.12.1, 2025.12.2 and 2026.6.0-rc2; any other version is refused.
$script:thrKind = @{}   # by drone id: 'older', 'newer', or the version that is not known
function Thr-Newer([string]$id) { return ($script:thrKind[$id] -eq 'newer') }
function Thr-Refused([string]$id) {
    if ($script:thrKind[$id] -in $null, 'older', 'newer') { return $false }
    Fail (T 'f_thrnewer' $script:thrKind[$id])
    return $true
}
# The curve named by a set of values, or nothing; as text (mid / expo, or mid / hover / expo); as settings
function Thr-Get($h) {
    if ($null -eq $h['thr_mid'] -or $null -eq $h['thr_expo']) { return }
    if ($null -ne $h['thr_hover']) { return @([int]$h['thr_mid'], [int]$h['thr_expo'], [int]$h['thr_hover']) }
    return @([int]$h['thr_mid'], [int]$h['thr_expo'])
}
function Thr-Text($c) { if ($c.Count -gt 2) { return "$($c[0]) / $($c[2]) / $($c[1])" }; return "$($c[0]) / $($c[1])" }
function Thr-Plan($c) {
    $p = [ordered]@{ thr_mid = $c[0] }; if ($c.Count -gt 2) { $p['thr_hover'] = $c[2] }; $p['thr_expo'] = $c[1]
    return $p
}
function Thr-Of([string]$name, [string]$id) {
    foreach ($h in @((Wanted $name $id).want, (Read-Settings $stdFile))) { $c = Thr-Get $h; if ($c) { return $c } }
}
# Keeps a curve with the type; one in the older numbers takes a typed thr_hover out of the profile
function Save-Curve([string]$name, $c) { Save-Preset $name (Thr-Plan $c); if ($c.Count -lt 3) { Drop-Hover $name } }
# Power at full stick, in %: always 100 on the older kind, less on the newer when thr_mid is 100
function Thr-Top($c) { return [int]((Thr-Table @c)[-1] / 10) }
function Drop-Hover([string]$name) {
    $file = Join-Path $presets "$name.txt"
    Set-Content $file @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch '^\s*set thr_hover = ' }) -Encoding utf8
}
# A confirmed change always becomes part of the type's saved settings: no question asked
function Remember([string]$name, $add) {
    Save-Preset $name $add
    Ok (T 'ok_remembered' $name.ToUpper())
}
# The other way, for a command with -drone: written to this drone, the profile left as it is
function Own-Only([string]$what) {
    Log "$what drone only"
    if (Planning) { Note (T 'n_own') } else { Ok (T 'ok_drone_only') }
}
# Writes a set of values (plus extra raw commands), then reads back. True when all are in.
function Write-And-Verify([string]$name, [string]$id, $set, [string[]]$more) {
    if ($script:batch -and -not $script:batch.flush) {
        # a setting this drone does not have would be refused by it: known now, so stop now
        $absent = @($set.Keys | Where-Object { $null -eq $script:batch.real.vals[$_] })
        if ($absent.Count) { Fail (T 'f_bfabsent' ($absent -join ', ')); return $false }
        foreach ($k in $set.Keys) { $script:batch.sets[$k] = $set[$k] }
        # sound: the last word on the buzzer counts; the beacon lines stay
        if (@($more | Where-Object { $_ -match '^beeper' }).Count) { $script:batch.more = @($script:batch.more | Where-Object { $_ -notmatch '^beeper' }) }
        foreach ($m in $more) { if ($script:batch.more -notcontains $m) { $script:batch.more += $m } }
        $script:batch.name = $name; $script:batch.id = $id
        [void](Batch-View)
        return $true
    }
    $cmds = @($set.Keys | ForEach-Object { "set $_ = $($set[$_])" }) + @($more)
    # for undo, noted before the write: one that is not confirmed can be taken back too
    $old = [ordered]@{}; foreach ($k in $set.Keys) { $v = $script:lastRead.vals[$k]; if ($null -ne $v -and "$v" -cne "$($set[$k])") { $old[$k] = "$v" } }
    $script:wrote = @{ id = $id; full = $script:boundId; old = $old; beeps = [bool]($more -match '^beeper') }
    Step (T 's_write')
    # the cable may have moved to another drone since the reading: bf.ps1 checks the id before it
    # writes, and the reading back is taken only from the same drone. A && group is all or nothing:
    # if the drone refuses one of its lines, none is saved.
    $script:requireId = $script:boundId; $script:atomic = [bool]$script:batch
    try { $out = Talk $cmds -Save -AfterReboot } finally { $script:requireId = $null; $script:atomic = $false }
    if ($out -match 'REJECTED') {
        Fail (T 'f_rejected')
        # only the refused lines, which bf.ps1 lists at the end, and what the drone says it allows
        $said = @(Lines $out); $at = 0; for ($i = 0; $i -lt $said.Count; $i++) { if ($said[$i] -match 'REJECTED') { $at = $i } }
        @($said[$at..($said.Count - 1)] | Where-Object { $_ -match '^(set|beeper|beacon) ' }) + @($said | Where-Object { $_ -match '^(Allowed|String length)' }) | Select-Object -Unique | Select-Object -First 6 | ForEach-Object { Item $_ }
        # refused lines changed nothing; of a group none was saved
        if ($script:batch) { Note (T 'n_batchnone'); $old.Clear() } else { foreach ($l in $said[$at..($said.Count - 1)]) { if ($l -match '^set (\w+) = ') { $old.Remove($Matches[1]) } } }
        Log "$name $id REJECTED"; return $false
    }
    Step (T 's_verify')
    $after = Read-Drone -AfterReboot
    if ($after.id -and $after.id -ne $id) { Fail (T 'f_otherdrone' $after.id $id); return $false }
    Set-Content (Join-Path $quads "$(Get-Date -Format 'yyyy-MM-dd')_${name}_${id}_after.txt") $after.diff -Encoding utf8
    foreach ($k in @($old.Keys)) { if ("$($after.vals[$k])" -ceq $old[$k]) { $old.Remove($k) } }
    $missing = @($set.Keys | Where-Object { "$($after.vals[$_])" -ne "$($set[$_])" })
    if ($missing.Count) { Fail (T 'f_missing' $missing.Count); $missing | ForEach-Object { Item (T 'i_missing' $_ $set[$_] $after.vals[$_]) }; return $false }
    if ($set.Count) { Ok (T 'ok_confirmed' $set.Count) }
    if ($more -match '^beeper') {
        $wantOff = [bool]($more -match '^beeper -'); $isOff = [bool]((Lines $after.diff) -match '^beeper -')
        if ($wantOff -ne $isOff) { Warn (T 'w_snd_unconf') } elseif ($isOff) { Ok (T 'ok_snd') } else { Ok (T 'ok_snd_on') }
    }
    return $true
}

# ---------------------------------------------------------------- what the chip says
# The "status" block as values. Betaflight prints it one way up to 4.5 ("GYRO=X, ACC=Y",
# "Voltage: 3381 * 0.01V") and another from 2025.12 on ("GYRO: (1) X enabled", "ACC: Y",
# "Voltage: 33.81V"); both were checked in its source. Used by status and by info. A value the
# drone does not give is empty.
function Fc-Facts([string]$h) {
    $f = @{}
    foreach ($k in 'GYRO', 'ACC', 'BARO', 'MAG') { $f[$k] = ([regex]::Match($h, "(?m)(?:^|, )$k(?:=|: )(\w+)")).Groups[1].Value }
    $m = [regex]::Matches($h, '(?m)(?<=^GYRO: .*)\(\d\) (\w+)( enabled)?')
    if ($m.Count) { $f.GYRO = (@($m | Where-Object { $_.Groups[2].Success }) + @($m))[0].Groups[1].Value }
    foreach ($k in @($f.Keys)) { if ($f[$k] -eq 'NONE') { $f[$k] = '' } }
    if ($h -match 'MCU:? (.+?) (?:Clock|CLK)=(\d+)MHz') { $f.mcu = $Matches[1]; $f.mhz = $Matches[2] }
    if ($h -match 'Core temp=(\d+)') { $f.temp = [int]$Matches[1] }
    if ($h -match 'CPU:(\d+)%') { $f.cpu = [int]$Matches[1] }
    if ($h -match 'GYRO rate: (\d+)') { $f.rate = [int]$Matches[1] }
    if ($h -match 'I2C Errors: (\d+)|I2C=\d+ \((\d+) errors\)') { $f.i2c = [int]"$($Matches[1])$($Matches[2])" }
    if ($h -match 'Voltage: (?:(\d+) \* 0\.01V|(\d+)\.(\d\d)V) \((\d+)S battery') {
        $f.cells = [int]$Matches[4]; $f.volts = [int]"$($Matches[1])$($Matches[2])$($Matches[3])" / 100
        # USB alone gives a few volts; a flight battery is more than 5
        if ($f.cells -gt 0 -and $f.volts -gt 5) { $f.per = $f.volts / $f.cells }
    }
    if ($h -match '(?m)^OSD: (\S+)(?: \((\d+) x (\d+)\))?') { $f.osd = $Matches[1]; if ($Matches[2]) { $f.grid = "$($Matches[2]) x $($Matches[3])" } }
    if ($h -match 'FLASH: JEDEC ID=\S+ (\d+)M') { $f.flash = $Matches[1] }
    if ($h -match 'SD card: Manufacturer \S+ (\d+)kB') { $f.sd = [Math]::Round([double]$Matches[1] / 1048576, 1) }
    if ($h -match '(?:size: |CONFIG: \w+ \()(\d+)(?:, max available: |b / )(\d+)') { $f.cfgUsed = [int]$Matches[1]; $f.cfgAll = [int]$Matches[2] }
    if ($h -match '(?m)^GPS: (connected|NOT CONNECTED)') { $f.gps = $Matches[1] }
    return $f
}
# One row per thing the chip can tell: the board, its sensors, power, motors, OSD, memory.
# Flight settings are not here (status and status -diff show them), and switches, channels,
# receiver, failsafe, pins and ports are never shown at all. A row with nothing to say is left out.
# -Short: straight after bind, which has already shown the name and the firmware.
function Info-Rows($d, [switch]$Short) {
    $f = Fc-Facts $d.head; $v = $d.vals; $dot = [Globalization.CultureInfo]::InvariantCulture
    $row = { param($label, $value) if ("$value") { Kv (T $label) $value } }
    $own = { param($x) if ("$x" -notin '-', '""') { "$x".Trim('"') } }   # a name not set is "-" (4.5) or "" (newer)
    & $row 'kv_chipid' ([regex]::Match($d.diff, 'mcu_id (\w+)')).Groups[1].Value
    if (-not $Short) { & $row 'kv_craft' (& $own $v['craft_name']) }
    & $row 'kv_pilot' (& $own $v['pilot_name'])
    & $row 'kv_board' (@('board_name', 'manufacturer_id' | ForEach-Object { ([regex]::Match($d.diff, "(?m)^\s*$_ (\S+)")).Groups[1].Value } | Where-Object { $_ }) -join ', ')
    if ($f.mcu) {
        $txt = "$($f.mcu), $($f.mhz) $(T 'unit_mhz')"
        if ($null -ne $f.temp) { $txt += ", $($f.temp) C" }
        if ($null -ne $f.cpu) { $txt += ", $(T 'v_load' $f.cpu)" }
        & $row 'kv_mcu' $txt
    }
    # "4.5.2 (GF 1.0.2) Nov 13 2025 / 09:52:11 (6d7fd4b)": version, a builder's own mark, date, source
    if ($d.diff -match 'Betaflight / \S+ \(\S+\) (\S+(?: \([^)]*\))?) (\w{3} +\d+ \d{4}) / \S+ \((\w+)\)') {
        $built = $Matches[2] -replace ' +', ' '; if ($Matches[3] -ne 'norevision') { $built += ", $($Matches[3])" }
        if (-not $Short -or $Matches[1] -ne $d.fw) { & $row 'kv_fw' $Matches[1] }
        & $row 'kv_built' $built
    }
    & $row 'kv_gyro' $(if ($f.GYRO) { $f.GYRO } else { T 'v_none' })
    $acc = $f.ACC; if ($acc -and "$($v['acc_calibration'])" -match ',0$') { $acc += ", $(T 'v_uncal')" } elseif (-not $acc) { $acc = (T 'v_none') }
    & $row 'kv_acc' $acc
    & $row 'kv_baro' $(if ($f.BARO) { $f.BARO } else { T 'v_none' })
    & $row 'kv_mag' $f.MAG
    if ($f.rate) { $txt = "$($f.rate)"; if ([int]$v['pid_process_denom'] -gt 0) { $txt += " / $([int]($f.rate / [int]$v['pid_process_denom']))" }; & $row 'kv_loop' "$txt $(T 'unit_hz')" }
    if ($null -ne $f.i2c) { & $row 'kv_i2c' "$($f.i2c)" }
    & $row 'kv_batt' $(if ($f.per) { "$($f.cells)S, $($f.volts.ToString('0.0', $dot)) $(T 'unit_v'), $(T 'v_percell' $f.per.ToString('0.00', $dot))" } else { T 'v_nobatt' })
    $motors = Motor-Rows $d.head
    $txt = $d.mixer; if ($motors.Count) { $txt += ", $(T 'v_motors' $motors.Count)" }
    if ($d.mixer -eq 'QUADX') { $txt += ", $(if ("$($v['yaw_motors_reversed'])" -match '^(ON|1|TRUE)$') { T 'v_propsout' } else { T 'v_propsin' })" }
    & $row 'kv_frame' $txt
    if ($v['motor_pwm_protocol']) { $txt = $v['motor_pwm_protocol']; if ($v['dshot_bidir'] -eq 'ON') { $txt += ", $(T 'v_bidir')" }; & $row 'kv_motsig' $txt }
    if ($f.per -and $motors.Count) { & $row 'kv_escs' "$(@($motors | Where-Object { [double]$_.Groups[5].Value -lt 50 }).Count)/$($motors.Count)" }
    & $row 'kv_osd' (@($f.osd, $f.grid, $v['vcd_video_system'] | Where-Object { $_ }) -join ', ')
    if ([int]$v['vtx_freq'] -gt 0) { & $row 'kv_vtx' "$($v['vtx_freq']) $(T 'unit_mhz')" }
    if ($f.gps) { & $row 'kv_gps' $(if ($f.gps -eq 'connected') { T 'v_conn' } else { T 'v_nobatt' }) }
    & $row 'kv_flash' $(if ($f.flash) { "$($f.flash) $(T 'unit_mb')" } elseif ($f.sd) { "SD, $($f.sd.ToString($dot)) $(T 'unit_gb')" } else { T 'v_none' })
    if ($f.cfgAll) { & $row 'kv_cfgmem' (T 'v_of' ($f.cfgUsed / 1024).ToString('0.0', $dot) ($f.cfgAll / 1024).ToString('0', $dot)) }
}

# ---------------------------------------------------------------- health check
# Reads only what the same session already fetched: the "status" block, the ESC telemetry
# table with motors at rest, and the config values. Returns the severity.
function Health($d) {
    Step (T 'h_step')
    $h = $d.head; $f = Fc-Facts $h; $chips = @(); $sev = 0
    $problems = @()   # each: severity, line to print

    if (-not $f.GYRO) { $problems += , @(2, (T 'h_nogyro')) }
    elseif (-not $f.ACC) { $problems += , @(1, (T 'h_noacc')) }
    elseif ("$($d.vals['acc_calibration'])" -match ',0$') { $problems += , @(1, (T 'h_acc_uncal')) }
    else { $chips += (T 'chip_sensors'), (T 'chip_ok') }

    if ($null -ne $f.cpu) { if ($f.cpu -gt 75) { $problems += , @(1, (T 'h_cpu' $f.cpu)) } else { $chips += (T 'chip_cpu'), "$($f.cpu)%" } }
    if ($f.i2c -gt 0) { $problems += , @(1, (T 'h_i2c' $f.i2c)) }
    if ($f.temp -gt 85) { $problems += , @(1, (T 'h_temp' $f.temp)) }

    $hasBatt = [bool]$f.per
    if ($hasBatt) {
        $perTxt = $f.per.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
        if ($f.per -lt 3.3) { $problems += , @(2, (T 'h_batt_crit' $f.cells $perTxt)) }
        elseif ($f.per -lt 4.05) { $problems += , @(1, (T 'h_batt_low' $f.cells $perTxt)) }
        else { $chips += (T 'chip_batt'), "$($f.cells)S $perTxt $(T 'unit_v')" }
    } else { $problems += , @(1, (T 'h_nobatt')) }

    $flags = @(); if ($h -match 'Arming disable flags:\s*(.*)') { $flags = @($Matches[1].Trim() -split '\s+' | Where-Object { $_ }) }
    # a radio that is off is not a remark (user, 2026-10-16): it is often off during prep. Linked shows as a chip.
    if (-not ($flags -contains 'RXLOSS')) { $chips += (T 'chip_radio'), (T 'chip_linked') }

    # ESCs at rest. Only meaningful with the battery in; a silent ESC is a caution here and a
    # hard failure only when a motor run confirms it.
    $rows = Motor-Rows $h
    if ($hasBatt -and $rows.Count -ge 1) {
        $dead = @($rows | Where-Object { [double]$_.Groups[5].Value -ge 50 } | ForEach-Object { $_.Groups[1].Value })
        if ($dead.Count) { foreach ($m in $dead) { $problems += , @(1, (T 'h_esc' $m)) } }
        else { $chips += (T 'chip_escs'), "$($rows.Count)/$($rows.Count)" }
    }

    # Why it would refuse to arm. Transient and bench-normal reasons are left out.
    $ignore = @('CLI', 'MSP', 'RXLOSS', 'BOOTGRACE', 'CALIB', 'NOPREARM', 'NOGYRO')
    if ($flags -contains 'RXLOSS') { $ignore += 'FAILSAFE', 'BADRX' }   # these only follow from the radio being off
    if (-not $hasBatt) { $ignore += 'RPMFILTER', 'DSHOT_TELEM', 'DSHOT_BBANG' }
    $blockers = @()
    foreach ($flag in $flags) {
        if ($ignore -contains $flag) { continue }
        if ($flag -eq 'ARMSWITCH') { $problems += , @(2, (T 'arm_ARMSWITCH')); continue }
        $txt = $script:STR["arm_$flag"]; if (-not $txt) { $txt = $flag }
        $blockers += $txt
    }
    if ($blockers.Count) { $problems += , @(1, (T 'h_arm' ($blockers -join '; '))) }

    foreach ($p in $problems) { if ($p[0] -gt $sev) { $sev = $p[0] } }
    Close-Pending (@('OK', 'WARN', 'FAIL')[$sev])
    Chips $chips
    foreach ($p in $problems) { if ($p[0] -ge 2) { Fail $p[1] } else { Warn $p[1] } }
    return $sev
}

# ---------------------------------------------------------------- motor check
# The ESC speed report (dshot_telemetry_info): one row per motor, "N  type  eRPM  RPM  Hz  invalid%".
# Only the last report in the text counts, and it has as many rows as the drone has motors:
# 4 on a quad, 8 on an over/under octo (Betaflight mixer OCTOX8, seen on real drones 2026-10-14).
function Motor-Rows([string]$text) {
    $all = @([regex]::Matches($text, '(?m)^\s*(\d{1,2})\s+\S+\s+(\d+)\s+(\d+)\s+(\d+)\s+([\d.]+)%'))
    for ($i = $all.Count - 1; $i -ge 0; $i--) { if ($all[$i].Groups[1].Value -eq '1') { return @($all[$i..($all.Count - 1)]) } }
    return @()
}
# Motors compared with each other: all of them, or on 8 motors each layer of 4 on its own,
# because over/under layers often carry different motors and props and never turn alike.
function Motor-Groups([int]$n) {
    # the leading comma keeps PowerShell from unrolling the list of groups on the way out
    if ($n -eq 8) { return , (@(, @(0, 1, 2, 3)) + @(, @(4, 5, 6, 7))) }
    return , @(, @(0..($n - 1)))
}
# All motors together at the lowest throttle that turns them. Props on or off is the pilot's call; the run is the same. Returns the severity.
# $secs: how long they turn, 1 to 10. The run lasts as long as the speed readings in between take,
# about three quarters of a second each, so the time is approximate.
function Motor-Check([int]$secs = 1, [switch]$AfterReboot) {
    $secs = [Math]::Min(10, [Math]::Max(1, $secs))
    Step (T 'm_step' $secs)
    $cmds = @('status', 'motor 255 1050', 'dshot_telemetry_info')
    for ($n = [int][Math]::Round($secs / 0.75) - 1; $n -gt 0; $n--) { $cmds += 'dshot_telemetry_info' }
    $cmds += 'motor 255 1000'
    $out = Talk $cmds -AfterReboot:$AfterReboot
    $rows = Motor-Rows $out
    if ($rows.Count -lt 1) { Fail (T 'm_noread'); $script:motorLog = 'motors: no readout'; return 1 }
    $rpm = @($rows | ForEach-Object { [int]$_.Groups[3].Value })
    $max = ($rpm | Measure-Object -Maximum).Maximum; $min = ($rpm | Measure-Object -Minimum).Minimum
    $dead = @(); $noisy = @()
    foreach ($m in $rows) {
        if ([int]$m.Groups[3].Value -eq 0) { $dead += $m.Groups[1].Value }
        elseif ([double]$m.Groups[5].Value -ge 1) { $noisy += $m.Groups[1].Value }
    }
    $groups = Motor-Groups $rows.Count
    $uneven = @()   # @(first, last, percent) for every group whose speeds differ too much
    foreach ($g in $groups) {
        $gr = @($g | ForEach-Object { $rpm[$_] }); $avg = ($gr | Measure-Object -Average).Average
        if ($avg -gt 0 -and -not @($gr | Where-Object { $_ -eq 0 }).Count) {
            $sp = (($gr | Measure-Object -Maximum).Maximum - ($gr | Measure-Object -Minimum).Minimum) / $avg * 100
            if ($sp -gt 15) { $uneven += , @(($g[0] + 1), ($g[-1] + 1), [int]$sp) }
        }
    }
    $stopped = $out -match 'all motors: 0'
    $sev = 0; if ($noisy.Count -or $uneven.Count -or -not $stopped) { $sev = 1 }; if ($dead.Count) { $sev = 2 }
    Close-Pending (@('OK', 'WARN', 'FAIL')[$sev])

    # bars: each motor against the fastest of its own group, a blank line between groups
    for ($gi = 0; $gi -lt $groups.Count; $gi++) {
        if ($gi -gt 0) { Write-Host '' }
        $gmax = (@($groups[$gi] | ForEach-Object { $rpm[$_] }) | Measure-Object -Maximum).Maximum
        foreach ($i in $groups[$gi]) {
            $m = $rows[$i]; $v = [int]$m.Groups[3].Value; $err = [double]$m.Groups[5].Value
            $on = 0; if ($gmax -gt 0) { $on = [int][Math]::Round(20 * $v / ($gmax * 1.1)) }
            Write-Host "$IND$(T 'm_row' $m.Groups[1].Value)  " -ForegroundColor Gray -NoNewline
            Write-Host ($LIT * $on) -ForegroundColor Green -NoNewline
            Write-Host ($SHD * (20 - $on)) -ForegroundColor DarkGray -NoNewline
            Write-Host ("  {0,5} {1}" -f $v, (T 'unit_rpm')) -ForegroundColor Cyan -NoNewline
            $ec = 'DarkGray'; if ($err -ge 1) { $ec = 'Yellow' }
            Write-Host ("   " + (T 'm_err' $err)) -ForegroundColor $ec
        }
    }
    foreach ($n in $dead) { Fail (T 'm_dead' $n) }
    foreach ($n in $noisy) { Warn (T 'm_noisy' $n) }
    foreach ($u in $uneven) { if ($groups.Count -gt 1) { Warn (T 'm_spread_grp' $u[0] $u[1] $u[2]) } else { Warn (T 'm_spread' $u[2]) } }
    if (-not $stopped) { Warn (T 'm_nostop') }
    if ($sev -eq 0) { Chips (T 'chip_motors'), (T 'chip_even'), (T 'chip_after'), (T 'chip_stopped') }
    $script:motorLog = "motors sev=$sev rpm=$min-$max"
    return $sev
}

# Quiet run: one motor at a time, $secs each, at about half the idle of the normal run, so the
# pilot can see which way each one turns. On a quad X the screen says where each motor sits and
# which way it should turn, from the drone's own yaw_motors_reversed (off = props in: 1 and 4
# clockwise, 2 and 3 counter-clockwise, seen from above; on = all the other way). Other frames get
# numbers only. A motor that does not start this slow is only a remark: big motors may need more.
$script:MOTOR_SLOW = 1025   # CLI motor value: 1000 stop, 2000 full; the normal run is 1050
function Motor-Quiet([int]$secs = 2) {
    $secs = [Math]::Min(10, [Math]::Max(1, $secs))
    $mx = "$($script:cur.mixer)"; if (-not $mx) { $mx = 'QUADX' }
    $count = 4; if ($mx -match '^OCTO') { $count = 8 } elseif ($mx -match '^(HEX|Y6)') { $count = 6 }
    Step (T 'm_qstep' $count $secs)
    $reads = [Math]::Max(1, [int][Math]::Round($secs / 0.75))
    $cmds = @()
    for ($i = 0; $i -lt $count; $i++) {
        $cmds += "motor $i $($script:MOTOR_SLOW)"; for ($r = 0; $r -lt $reads; $r++) { $cmds += 'dshot_telemetry_info' }; $cmds += "motor $i 1000"
    }
    $cmds += 'motor 255 1000'
    $out = Talk $cmds
    # each motor's own stretch of the reply, from its start command to the next
    $marks = @([regex]::Matches($out, "(?m)^#?\s*motor (\d) $($script:MOTOR_SLOW)\s*$"))
    if ($marks.Count -lt $count) { Fail (T 'm_noread'); $script:motorLog = 'motors quiet: no readout'; return 1 }
    $stopped = $out -match 'all motors: 0'
    $rows = @(); $dead = @()
    for ($i = 0; $i -lt $count; $i++) {
        $end = $out.Length; if ($i + 1 -lt $marks.Count) { $end = $marks[$i + 1].Index }
        $part = $out.Substring($marks[$i].Index, $end - $marks[$i].Index)
        $r = @(Motor-Rows $part | Where-Object { $_.Groups[1].Value -eq "$($i + 1)" })
        if (-not $r.Count) { Fail (T 'm_noread'); $script:motorLog = 'motors quiet: no readout'; return 1 }
        $v = [int]$r[0].Groups[3].Value; $rows += $v; if ($v -eq 0) { $dead += ($i + 1) }
    }
    $sev = 0; if ($dead.Count -or -not $stopped) { $sev = 1 }
    Close-Pending (@('OK', 'WARN')[$sev])
    $rev = "$($script:cur.yawrev)" -match '^(ON|1|TRUE)$'
    for ($i = 0; $i -lt $count; $i++) {
        Write-Host "$IND$(T 'm_row' ($i + 1))  " -ForegroundColor Gray -NoNewline
        if ($mx -eq 'QUADX' -and $count -eq 4) {
            $cw = ($i -eq 0 -or $i -eq 3) -xor $rev
            Write-Host ("{0,-16}" -f (T "m_pos$($i + 1)")) -ForegroundColor Gray -NoNewline
            Write-Host ("{0,-20}" -f (T (@('m_ccw', 'm_cw')[[int]$cw]))) -ForegroundColor Yellow -NoNewline
        }
        Write-Host ("{0,5} {1}" -f $rows[$i], (T 'unit_rpm')) -ForegroundColor Cyan
    }
    foreach ($n in $dead) { Warn (T 'm_qdead' $n) }
    if (-not $stopped) { Warn (T 'm_nostop') }
    $script:motorLog = "motors quiet sev=$sev rpm=$($rows -join ',')"
    return $sev
}

# ---------------------------------------------------------------- request parsing
# Splits what follows a command word into: quad name, motor mode, leftover words.
# Name: the first word after the command, in any letters and any case; quotes only if it has spaces.
function Parse-Target([string]$rest) {
    $low = $rest.ToLower()
    $motor = 'none'
    if ($low -match $script:STR['rx_quiet_flag']) { $motor = 'silent' }
    if ($low -match $script:STR['rx_full_flag']) { $motor = 'full' }
    $clean = $rest -replace ('(?i)' + $script:STR['rx_flag_strip']), ' '
    $name = ''
    if ($clean -match '^\s*["«]([^"»]+)["»]') { $name = $Matches[1]; $clean = $clean.Substring($Matches[0].Length) }
    elseif ($clean -match '^\s*(\S+)(\s|$)') { $name = $Matches[1]; $clean = $clean.Substring($Matches[0].Length) }
    return @{ name = $name; motor = $motor; free = @($clean -split '\s+' | Where-Object { $_ }) }
}
# bind -ls: choose the quad name from the saved profiles, right on the command line. The command
# row itself shows the name being chosen (FPV:\> bind NAME) and a short list opens under it;
# up/down move, typing narrows the list, Enter binds, Esc leaves. The list is wiped afterwards,
# so the screen reads as if the name had been typed. Newest profile first.
# Pick-Profile is the keyboard part alone, so tests can stand in for it.
function Saved-Profiles {
    return @(Get-ChildItem $presets -Filter '*.txt' -File | Where-Object { $_.BaseName -ne '_default' } | Sort-Object LastWriteTime -Descending | ForEach-Object BaseName)
}
function Pick-Profile($names) {
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $null }
    $show = 6; $filter = ''; $sel = 0; $result = $null
    $fg = [Console]::ForegroundColor; $bg = [Console]::BackgroundColor
    $rowY = [Console]::CursorTop - 1                     # the command row the user just typed
    $height = [Math]::Min($show, $names.Count) + 1       # the list and one line of keys
    for ($i = 0; $i -lt $height; $i++) { [Console]::WriteLine() }   # make room, scrolling if needed
    $top = [Console]::CursorTop - $height; $rowY = $top - 1
    $width = [Math]::Max(20, [Console]::BufferWidth - 1)
    # text goes through the host, which writes Unicode (Cyrillic names); [Console]::Write does not
    $say = { param([string]$text, [string]$color, [switch]$Sel)
        $f = $color; $b = $bg; if ($Sel) { $f = 'White'; $b = 'DarkCyan' }
        Write-Host $text -NoNewline -ForegroundColor $f -BackgroundColor $b }
    $put = { param([int]$y, [string]$text, [string]$color, [switch]$Sel)
        [Console]::SetCursorPosition(0, $y); & $say $text $color -Sel:$Sel }
    [Console]::CursorVisible = $false
    try {
        while ($true) {
            $list = @($names | Where-Object { $_.ToLower().Contains($filter.ToLower()) })
            if ($sel -ge $list.Count) { $sel = [Math]::Max(0, $list.Count - 1) }
            $first = [Math]::Max(0, [Math]::Min($sel - $show + 1, $list.Count - $show))
            # the command row: the prompt, the verb, and the name being chosen
            & $put $rowY (' ' * $width) 'Gray'
            & $put $rowY '  FPV' 'Cyan'; & $say ':\> ' 'Green'
            & $say "$($script:STR['test_words'].bind) " $fg
            $now = ''; if ($list.Count) { $now = $list[$sel] }
            & $say $now 'Yellow'
            if ($filter) { & $say "   /$filter" 'DarkGray' }
            for ($i = 0; $i -lt $height - 1; $i++) {
                $j = $first + $i
                & $put ($top + $i) (' ' * $width) 'Gray'
                if ($j -lt $list.Count) {
                    if ($j -eq $sel) { & $put ($top + $i) '        > ' 'Yellow'; & $say " $($list[$j]) " 'White' -Sel }
                    else { & $put ($top + $i) "          $($list[$j])" 'Gray' }
                }
            }
            & $put ($top + $height - 1) (' ' * $width) 'Gray'
            & $put ($top + $height - 1) "        $(T 'ls_keys')" 'DarkGray'

            $k = [Console]::ReadKey($true); $code = [int]$k.KeyChar
            if ($k.Key -eq 'Escape' -or $code -eq 27) { break }
            if ($k.Key -eq 'Enter' -or $code -eq 13) { if ($list.Count) { $result = $list[$sel] }; break }
            if ($k.Key -eq 'UpArrow') { if ($sel -gt 0) { $sel-- }; continue }
            if ($k.Key -eq 'DownArrow' -or $k.Key -eq 'Tab') { if ($sel -lt $list.Count - 1) { $sel++ }; continue }
            if ($k.Key -eq 'Backspace') { if ($filter) { $filter = $filter.Substring(0, $filter.Length - 1); $sel = 0 }; continue }
            if ($k.KeyChar -and -not [char]::IsControl($k.KeyChar)) { $filter += $k.KeyChar; $sel = 0 }
        }
    } finally {
        # wipe the list, leave the command row as if the name had been typed
        for ($i = 0; $i -lt $height; $i++) { & $put ($top + $i) (' ' * $width) 'Gray' }
        & $put $rowY (' ' * $width) 'Gray'
        & $put $rowY '  FPV' 'Cyan'; & $say ':\> ' 'Green'
        # the row as if typed: in the window's own text colour, like every typed command
        $tail = '-ls'; if ($script:STR['opt_ls_word']) { $tail = $script:STR['opt_ls_word'] }; if ($result) { $tail = $result }; & $say "$($script:STR['test_words'].bind) $tail" $fg
        [Console]::ForegroundColor = $fg; [Console]::BackgroundColor = $bg; [Console]::CursorVisible = $true
        [Console]::SetCursorPosition(0, $rowY + 1)
    }
    return $result
}
function Do-BindList([switch]$Info) {
    $names = Saved-Profiles
    if (-not $names.Count) { Usage (T 'n_noprofiles'); return }
    $pick = Pick-Profile $names
    if (-not $pick) { $script:bad = $true; return }
    if ($pick -match '\s') { $pick = "`"$pick`"" }
    Do-Bind $pick -Info:$Info
}
function Last-Name {
    $f = Join-Path $quads 'last.txt'
    if (Test-Path $f) { return "$(Get-Content $f -TotalCount 1 -Encoding UTF8)".Trim() }
    return ''
}
# The session (user, 2026-10-15): bind starts it, and every command that writes to a drone or uses
# a profile works only on the drone bound in this window. The firmware's own name says nothing
# about which profile a drone belongs to, so nothing is guessed: no bind, or another drone on the
# cable, and the command stops. The same drone unplugged and plugged back in is fine; it is
# recognised by its id, not by the cable. A new window starts with no session.
function Need-Bind {
    if ($script:cur) { return $true }
    Fail (T 'f_nobind'); return $false
}
function Name-For([string]$id) {
    if (-not $script:cur) { Fail (T 'f_nobind'); return $null }
    if ($id -and $script:cur.id -ne $id) { Fail (T 'f_otherdrone' $id $script:cur.id); return $null }
    return $script:cur.name
}
function Acquire {
    if ($script:batch -and $script:batch.real -and -not $script:batch.flush) { return $true }
    Step (T 's_find')
    if (-not (Wait-Port 15)) { $h = Usb-Hint; if ($h) { Fail (Local-Error $h) } else { Fail (T 'f_nousb') }; return $false }
    return $true
}

# ---------------------------------------------------------------- bind
# Find the drone on USB and show what it is. Nothing more: the check is "status", and nothing
# is written to the drone.
# bind only reads: it shows the drone and records how it arrived. It never writes to it.
# With -n it first saves a new profile under the name, a copy of the standard set.
# With -info it also shows what the chip says about itself, read in the same session.
function Do-Bind([string]$rest, [switch]$New, [switch]$Info) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $r = Parse-Target $rest
    $name = $r.name; if (-not $name -and -not $New) { $name = Last-Name }
    if (-not $name -or ($New -and $name -match '^-')) { Fail (T 'f_which'); return }
    $NAME = $name.ToUpper()

    Rule (T 'r_bind' $NAME)
    if ($New) {
        if (Test-Path (Join-Path $presets "$NAME.txt")) { Fail (T 'f_haveprofile' $NAME); return }
        Save-Preset $NAME ([ordered]@{})
        Undo-Mark   # a profile made here is part of the bind, not a change to take back
        Ok (T 'ok_newprofile' $NAME)
    }
    if (-not (Acquire)) { return }
    Step (T 's_read')
    $d = Read-Drone -Health:$Info
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $seen = @(Get-ChildItem $quads -Filter "*_${id}_*").Count -gt 0
    # the first copy of a drone is the record of how it arrived; a later bind must not overwrite it
    if (-not @(Get-ChildItem $quads -Filter "*_${id}_before.txt").Count) {
        Set-Content (Join-Path $quads "$(Get-Date -Format 'yyyy-MM-dd')_${name}_${id}_before.txt") $d.diff -Encoding utf8
    }
    Save-Orig $d
    Set-Content (Join-Path $quads 'last.txt') $name -Encoding utf8
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    $script:boundId = $d.full
    if ($script:batch) { $script:batch.bound = $true }

    Kv (T 'kv_id') $id
    Kv (T 'kv_craft') $d.craft
    Kv (T 'kv_fw') $d.fw
    if ($seen) { Kv (T 'kv_seen') (T 'seen_yes') 'Yellow' } else { Kv (T 'kv_seen') (T 'seen_no') }
    if ($Info) { Info-Rows $d -Short }
    if ($r.free.Count) { Note (T 'n_skipped' ($r.free -join ' ')) }
    if ($r.motor -ne 'none') { Note (T 'n_bindmotor') }
    Log "$name $id bind"
    Write-Host ''
    Bar (T 'b_bound' "$NAME $id" (Took $clock)) 'Green'
}

# ---------------------------------------------------------------- set
# set controls: write the type's saved stick settings (plus this drone's own tweaks).
# set name X: see Do-Name. ("fix" is still accepted as the old word for "set".)
function Do-Fix([string]$rest) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $low = $rest.ToLower()
    # set rates (also the older set controls) and set throttle are separate (user, 2026-12-09:
    # "sometimes im not sure about the throttle curve, but i always want to have the rates fixed")
    $ctl = $low -match $script:STR['rx_ctl']; $thr = $low -match $script:STR['rx_setthr']
    if (-not ($ctl -or $thr)) { Usage (T 'n_fixwhat'); return }
    $what = @(); if ($ctl) { $what += (T 'w_ctl') }; if ($thr) { $what += (T 'w_thr') }

    Rule (T 'r_fix' ($what -join ' + '))
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    Kv (T 'kv_drone') "$NAME $id"

    $todo = [ordered]@{}
    $w = Wanted $name $id
    if (($ctl -or $thr) -and -not $w.hasPreset) { Fail (T 'f_nopreset' $NAME); return }
    if ($thr -and (Thr-Refused $id)) { if (-not $ctl) { return }; $thr = $false }
    if ($thr) {
        # the throttle curve only: the profile's (or a per-drone file's), else the standard start
        # curve, the same for every type until its lift-off is known (user, 2026-12-17: "i use this
        # set throttle for all drones")
        $tc = Thr-Of $name $id
        $one = @('thr_mid', 'thr_expo' | Where-Object { $w.want.Contains($_) })
        if ($one.Count -eq 1 -and -not (Thr-Newer $id)) {   # a hand-made profile naming one number: only that one
            $todo[$one[0]] = $w.want[$one[0]]
            Kv (T 'kv_thr') "$($one[0]) $($d.vals[$one[0]]) -> $($todo[$one[0]])"
        }
        elseif ($tc) {
            Thr-Band $name
            $tc = Thr-For $tc (Thr-Newer $id)
            $todo = Thr-Plan $tc
            $held = Thr-Get $d.vals; if ($held) { Kv (T 'kv_thr') "$(Thr-Text $held) -> $(Thr-Text $tc)" }
        }
        else {
            Note (T 'n_nothrsaved' $NAME)
            if (-not $ctl) { return }
            $thr = $false
        }
    }
    if ($ctl) {
        # Always written in full, whether or not the drone already has the values: the command is
        # the decision (user, 2026-10-09: "write and apply rates regardless"). The throttle curve
        # is left out: that is set throttle.
        $ctlSet = Pid-For $w.want $d.vals
        foreach ($k in $ctlSet.Keys) { if ($k -notin 'thr_mid', 'thr_expo', 'thr_hover') { $todo[$k] = $ctlSet[$k] } }
        $level = Stiff-Level $name
        if ($level -ne 0 -and $null -ne $d.vals['p_roll']) {
            $pw = Pid-Wanted (Pid-Base $d $name) $level
            foreach ($k in $pw.Keys) { $todo[$k] = $pw[$k] }
            Kv (T 'kv_level') (Signed $level) 'Yellow'
        }
        $stk = Sticks-Saved $name
        if ($stk) { $sp = Sticks-Plan $d ($stk -eq 'on'); if ($sp) { foreach ($k in $sp.Keys) { $todo[$k] = $sp[$k] } } }
        $hor = Mark-Saved $name 'horizon'
        if ($hor) { $hp = Horizon-Plan $d ($hor -eq 'on'); if ($hp) { foreach ($k in $hp.Keys) { $todo[$k] = $hp[$k] } } }
        Step (T 's_ctl' $todo.Count) -Plain; foreach ($k in $todo.Keys) { Item "$k = $($todo[$k])" }
    }
    # sound: the choice kept with the type ("# sound: on|off", from the set sound of versions up to 2.15)
    # goes with the rates. On is the buzzer as a whole; the motor beacon is only ever switched off (bf.ps1 refuses it on).
    $sndWant = ''
    if ($ctl) { $sndWant = Mark-Saved $name 'sound' }
    $sound = @()
    if ($sndWant -eq 'off') { $sound = @('beeper -ALL', 'beacon -RX_LOST', 'beacon -RX_SET'); Step (T 's_snd' (T 'w_off').ToLower()) -Plain }
    if ($sndWant -eq 'on') { $sound = @('beeper ALL'); Step (T 's_snd' (T 'w_on').ToLower()) -Plain }

    $done = @(); if ($ctl) { $done += (T 'done_ctl') }; if ($thr) { $done += (T 'done_thr') }
    Orig-Add $d $todo.Keys
    $ok = Write-And-Verify $name $id $todo $sound
    Log "$name $id fix $($done -join '+') ok=$ok"
    Write-Host ''
    if ($ok) { Bar (T 'b_fixed' "$NAME $id" ($done -join ', ') (Took $clock)) 'Green' }
    else { Bar (T 'b_problems') 'Yellow' }
}

# set name X: change the name the drone shows on its OSD (Betaflight's craft_name).
# Plain Latin only, because that is all the OSD font has; 16 characters is the firmware's limit.
function Do-Name([string]$new) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $new = $new.Trim().Trim('"').Trim()
    if (-not $new) { Usage (T 'n_namewhat'); return }
    Rule (T 'r_name')
    if ($new.Length -gt 16 -or $new -notmatch '^[A-Za-z0-9 _.\-]+$') { Fail (T 'f_badname'); return }
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    Kv (T 'kv_osdname') "$($d.craft) -> $new"
    $pos = $d.vals['osd_craft_name_pos']
    if ($null -ne $pos -and (([int]$pos) -band 0x3800) -eq 0) { Warn (T 'w_name_hidden') }
    $type = Name-For $id; if (-not $type) { return }
    if (-not (Write-And-Verify $type $id ([ordered]@{ craft_name = $new }) @())) {
        Log "$id name NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($script:cur -and $script:cur.id -eq $id) { $script:cur.craft = $new }
    Log "$id name '$($d.craft)' -> '$new'"
    Write-Host ''
    Bar (T 'b_named' "$new $id" (Took $clock)) 'Green'
}
# set sticks on / off: the two small stick pictures on the OSD (Betaflight's stick overlay), side
# by side at the bottom centre. Their size is fixed by the firmware: 7 x 5 characters each.
# Written to the plugged-in drone and kept with its quad type. Drawn for a Mode 2 radio.
# What to write for the stick pictures on this drone's screen; $null if its firmware has none
function Sticks-Plan($d, [bool]$on) {
    $lp = $d.vals['osd_stick_overlay_left_pos']; $rp = $d.vals['osd_stick_overlay_right_pos']
    if ($null -eq $lp -or $null -eq $rp) { return $null }
    $plan = [ordered]@{}
    if (-not $on) {
        # hidden in every OSD profile, position kept
        $plan['osd_stick_overlay_left_pos'] = ([int]$lp) -band (-bnot 0x3800)
        $plan['osd_stick_overlay_right_pos'] = ([int]$rp) -band (-bnot 0x3800)
        return $plan
    }
    # screen size in characters: analog is 30 wide with 13 rows sure to be visible
    $cols = 30; $rows = 13
    if ("$($d.vals['vcd_video_system'])" -eq 'PAL') { $rows = 16 }
    if ("$($d.vals['vcd_video_system'])" -eq 'HD' -and [int]$d.vals['osd_canvas_width'] -gt 30) { $cols = [int]$d.vals['osd_canvas_width']; $rows = [int]$d.vals['osd_canvas_height'] }
    $y = $rows - 6; $mid = [int]($cols / 2)
    $place = { param([int]$x, $old) ($x -band 0x1F) -bor (($x -band 0x20) -shl 5) -bor (($y -band 0x1F) -shl 5) -bor 0x3800 -bor (([int]$old) -band 0xC000) }
    $plan['osd_stick_overlay_left_pos'] = & $place ($mid - 8) $lp
    $plan['osd_stick_overlay_right_pos'] = & $place ($mid + 1) $rp
    if ($null -ne $d.vals['osd_stick_overlay_radio_mode']) { $plan['osd_stick_overlay_radio_mode'] = 2 }
    return $plan
}
# A choice kept with the quad type as a "# key: value" line in its settings file
function Mark-Saved([string]$name, [string]$key) {
    $file = Join-Path $presets "$name.txt"
    if (Test-Path $file) { $m = (Get-Content $file -Encoding UTF8 | Select-String -Pattern "^# ${key}:\s*(\w+)" | Select-Object -First 1); if ($m) { return $m.Matches[0].Groups[1].Value } }
    return ''
}
function Set-Mark-Saved([string]$name, [string]$key, [string]$val) {
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file)) { Save-Preset $name ([ordered]@{}) }
    $cur = @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch "^# ${key}:" })
    $head = @($cur | Where-Object { $_ -match '^#' }); $rest = @($cur | Where-Object { $_ -notmatch '^#' })
    Set-Content $file ($head + "# ${key}: $val" + $rest) -Encoding utf8
    Log "$name $key $val"
}
# The sticks choice ("# sticks: on") is one of them: set controls gives it to every drone of the type.
function Sticks-Saved([string]$name) { return (Mark-Saved $name 'sticks') }
function Set-Sticks-Saved([string]$name, [bool]$on) { $val = 'off'; if ($on) { $val = 'on' }; Set-Mark-Saved $name 'sticks' $val }
function Do-Sticks([string]$rest) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $on = $rest -match $script:STR['rx_on']; $off = $rest -match $script:STR['rx_off']
    if (-not ($on -or $off)) { Usage (T 'n_stickswhat'); return }
    $word = (T 'w_on'); if ($off) { $word = (T 'w_off') }
    Rule (T 'r_sticks' $word)
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $plan = Sticks-Plan $d $on
    if ($null -eq $plan) { Fail (T 'f_nosticks'); return }
    Kv (T 'kv_sticks') $word.ToLower()
    $type = Name-For $id
    if (-not $type) { return }
    if (-not (Write-And-Verify $type $id $plan @())) {
        Log "$id sticks NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($script:droneOnly) { Own-Only "$type $id sticks on=$([bool]$on)" } else { Set-Sticks-Saved $type ([bool]$on); Ok (T 'ok_remembered' $type.ToUpper()) }
    Write-Host ''
    Bar (T 'b_sticks' $id $word (Took $clock)) 'Green'
}
# set horizon on / off: the artificial horizon line on the OSD. Only its visibility changes; it
# stays where the drone has it (the screen centre unless the builder moved it). Kept with the type.
function Horizon-Plan($d, [bool]$on) {
    $pos = $d.vals['osd_ah_pos']
    if ($null -eq $pos) { return $null }
    $v = ([int]$pos) -band (-bnot 0x3800); if ($on) { $v = ([int]$pos) -bor 0x3800 }
    return [ordered]@{ osd_ah_pos = $v }
}
function Do-Horizon([string]$rest) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $on = $rest -match $script:STR['rx_on']; $off = $rest -match $script:STR['rx_off']
    if (-not ($on -or $off)) { Usage (T 'n_horizonwhat'); return }
    $word = (T 'w_on'); if ($off) { $word = (T 'w_off') }
    Rule (T 'r_horizon' $word)
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $plan = Horizon-Plan $d $on
    if ($null -eq $plan) { Fail (T 'f_nohorizon'); return }
    Kv (T 'kv_horizon') $word.ToLower()
    $type = Name-For $id
    if (-not $type) { return }
    if (-not (Write-And-Verify $type $id $plan @())) {
        Log "$id horizon NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    $val = 'off'; if ($on) { $val = 'on' }
    if ($script:droneOnly) { Own-Only "$type $id horizon $val" } else { Set-Mark-Saved $type 'horizon' $val; Ok (T 'ok_remembered' $type.ToUpper()) }
    Write-Host ''
    Bar (T 'b_horizon' $id $word (Took $clock)) 'Green'
}
# ---------------------------------------------------------------- yaw / pitch / roll  more / less
# Steps: roll and pitch 10 deg/s at centre and 30 at full stick, yaw 10 and 40, $times over
# (the direction word said twice is two steps). Only for drones whose rates are in the ACTUAL format.
# Throttle is not an axis here; it has its own command below.
# One axis $times steps on: near centre (rc_rate) and full stick (srate), both in tens of deg/s
function Axis-Next([string]$a, [int]$c0, [int]$m0, [int]$dir, [int]$times) {
    $base = 3; if ($a -eq 'yaw') { $base = 4 }
    $c1 = [Math]::Min(30, [Math]::Max(1, $c0 + $dir * $times))
    $m1 = [Math]::Min(100, [Math]::Max($c1 + 1, $m0 + $dir * $base * $times))
    return @($c1, $m1)
}
function Do-Tune([string[]]$axes, [int]$dir, [int]$times) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $word = (T 'w_more'); if ($dir -lt 0) { $word = (T 'w_less') }
    Rule (T 'r_tune' (($axes | ForEach-Object { T "ax_$_" }) -join ' + ') $word)
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readrates')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if ("$($d.vals['rates_type'])" -ne 'ACTUAL') { Fail (T 'f_notactual' $d.vals['rates_type']); return }

    $plan = [ordered]@{}
    foreach ($a in $axes) {
        if ($null -eq $d.vals["${a}_rc_rate"] -or $null -eq $d.vals["${a}_srate"]) { Fail (T 'f_noaxis' $a); return }
        $base = 3; if ($a -eq 'yaw') { $base = 4 }
        $c0 = [int]$d.vals["${a}_rc_rate"]; $m0 = [int]$d.vals["${a}_srate"]
        $c1, $m1 = Axis-Next $a $c0 $m0 $dir $times
        $label = (T "ax_$a").ToLower()
        if ($c1 -ne $c0) { $plan["${a}_rc_rate"] = $c1; Kv (T 'kv_centre' $label) "$($c0 * 10) -> $($c1 * 10) $(T 'unit_dps')" }
        if ($m1 -ne $m0) { $plan["${a}_srate"] = $m1; Kv (T 'kv_full' $label) "$($m0 * 10) -> $($m1 * 10) $(T 'unit_dps')" }
        if ($c1 -eq $c0 -and $m1 -eq $m0) { Note (T 'n_limit' $label) }
    }
    if ($plan.Count -eq 0) { Note (T 'n_nochange'); return }

    # no question here: the command itself is the decision, and the opposite word undoes it
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id tune NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($script:droneOnly) { Own-Only "$name $id tune" } else { Remember $name $plan }
    Log "$name $id tune $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}

# ---------------------------------------------------------------- set controls -m: rates by hand
# A full-screen editor over the console (the alternate screen, so what was on screen comes back
# when it closes). It opens on the values the drone holds now. Up/down move between values,
# digits type, left/right step a value or switch where it is written: this drone only, or this
# drone and the type's profile. Enter writes, Esc leaves without writing.
# Edit-Screen is the keyboard part alone, so tests can stand in for it.
function Edit-Screen($fields, [string]$who, [string]$NAME, [string]$title = (T 'ed_title')) {
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $null }
    try {
        Add-Type -Namespace FpvPrep -Name Vt -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n); [DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint m); [DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint m);' -ErrorAction SilentlyContinue
        $hOut = [FpvPrep.Vt]::GetStdHandle(-11); $mode = 0; [void][FpvPrep.Vt]::GetConsoleMode($hOut, [ref]$mode); [void][FpvPrep.Vt]::SetConsoleMode($hOut, $mode -bor 4)
    } catch { }
    $esc = [char]27; $row = 0; $fresh = $true; $toProfile = -not $script:droneOnly; $msg = ''; $result = $null
    $fg = [Console]::ForegroundColor; $bg = [Console]::BackgroundColor
    [Console]::Write("$esc[?1049h$esc[2J"); [Console]::CursorVisible = $false
    try {
        while ($true) {
            [Console]::SetCursorPosition(0, 0)
            # text goes through the host, which writes Unicode (Cyrillic labels); [Console]::Write does not
            $put = { param([string]$text, [string]$color = 'Gray', [switch]$Sel)
                $f = $color; $b = $bg; if ($Sel) { $f = 'White'; $b = 'DarkCyan' }
                Write-Host $text -NoNewline -ForegroundColor $f -BackgroundColor $b }
            $end = { [Console]::Write("$esc[K`n") }
            & $end
            & $put "  $title" 'White'; & $put "  //  $who" 'Cyan'; & $end
            & $put ('  ' + ('-' * $WIDTH)) 'DarkGray'; & $end; & $end
            # the row being edited: a marker in front, a lit box, and the real cursor after its digits
            $curX = -1; $curY = 0
            for ($i = 0; $i -lt $fields.Count; $i++) {
                $f = $fields[$i]; $here = ($i -eq $row)
                if ($i -gt 0 -and $f.group -ne $fields[$i - 1].group) { & $end }
                if ($here) { & $put '  >> ' 'Yellow'; & $put ("{0,-28}" -f $f.label) 'White' } else { & $put ("     {0,-28}" -f $f.label) 'Gray' }
                if ($here) {
                    & $put '[' 'Yellow'; & $put (" {0,4}" -f $f.text) 'White' -Sel
                    $curX = [Console]::CursorLeft; $curY = [Console]::CursorTop
                    & $put ' ' 'White' -Sel; & $put ']' 'Yellow'
                    & $put " $($f.unit)" 'Gray'; & $put "   $(T 'ed_range' $f.min $f.max)" 'DarkGray'
                } else { & $put ("[ {0,4} ]" -f $f.text) 'Cyan'; & $put " $($f.unit)" 'DarkGray' }
                & $end
            }
            & $end
            # where to write: two choices side by side, the chosen one marked
            $here = ($row -eq $fields.Count)
            if ($here) { & $put '  >> ' 'Yellow'; & $put ("{0,-28}" -f (T 'ed_target')) 'White' } else { & $put ("     {0,-28}" -f (T 'ed_target')) 'Gray' }
            foreach ($opt in @(@($true, (T 'ed_profile' $NAME)), @($false, (T 'ed_drone')))) {
                $on = ($opt[0] -eq $toProfile); $mark = '( )'; if ($on) { $mark = '(*)' }
                if ($on -and $here) { & $put "$mark $($opt[1])" 'White' -Sel } elseif ($on) { & $put "$mark $($opt[1])" 'Yellow' } else { & $put "$mark $($opt[1])" 'DarkGray' }
                & $put '    '
            }
            & $end; & $end
            & $put "     $msg" 'Red'; & $end; & $end
            & $put ('  ' + ('-' * $WIDTH)) 'DarkGray'; & $end
            & $put "  $(T 'ed_keys')" 'DarkGray'; & $end
            [Console]::Write("$esc[J")
            if ($curX -ge 0) { [Console]::SetCursorPosition($curX, $curY); [Console]::CursorVisible = $true } else { [Console]::CursorVisible = $false }

            $k = [Console]::ReadKey($true); $msg = ''
            $onField = $row -lt $fields.Count
            $code = [int]$k.KeyChar   # typed-in keys can arrive as a character with no key name
            if ($k.Key -eq 'Escape' -or $code -eq 27) { break }
            if ($k.Key -eq 'Enter' -or $code -eq 13 -or ($k.Key -eq 'S' -and ($k.Modifiers -band [ConsoleModifiers]::Control))) {
                $msg = Edit-Check $fields
                if (-not $msg) { $result = @{ toProfile = $toProfile }; break }
                continue
            }
            if ($k.Key -eq 'UpArrow') { $row = ($row + $fields.Count) % ($fields.Count + 1); $fresh = $true; continue }
            if ($k.Key -eq 'DownArrow' -or $k.Key -eq 'Tab' -or $code -eq 9) { $row = ($row + 1) % ($fields.Count + 1); $fresh = $true; continue }
            if ($k.Key -eq 'LeftArrow' -or $k.Key -eq 'RightArrow') {
                $sign = 1; if ($k.Key -eq 'LeftArrow') { $sign = -1 }
                if (-not $onField) { $toProfile = -not $toProfile; continue }
                $f = $fields[$row]; $v = 0; [void][int]::TryParse($f.text, [ref]$v)
                $f.text = "$([Math]::Min($f.max, [Math]::Max($f.min, $v + $sign * $f.step)))"; $fresh = $true; continue
            }
            if ($onField -and $k.Key -eq 'Backspace') { $f = $fields[$row]; if ($f.text.Length) { $f.text = $f.text.Substring(0, $f.text.Length - 1) }; $fresh = $false; continue }
            if ($onField -and $k.KeyChar -match '^\d$') {
                $f = $fields[$row]; if ($fresh) { $f.text = '' }
                if ($f.text.Length -lt 4) { $f.text += $k.KeyChar }; $fresh = $false; continue
            }
        }
    } finally {
        [Console]::ForegroundColor = $fg; [Console]::BackgroundColor = $bg
        [Console]::CursorVisible = $true; [Console]::Write("$esc[?1049l")
    }
    return $result
}
# '' when every value is usable, else what is wrong with the first one that is not
function Edit-Check($fields) {
    foreach ($f in $fields) {
        $v = 0
        if (-not [int]::TryParse($f.text, [ref]$v) -or $v -lt $f.min -or $v -gt $f.max) { return (T 'ed_bad' $f.label $f.min $f.max) }
    }
    foreach ($a in 'roll', 'pitch', 'yaw') {
        $c = $fields | Where-Object { $_.key -eq "${a}_rc_rate" }; $m = $fields | Where-Object { $_.key -eq "${a}_srate" }
        if ($c -and $m -and [int]$m.text -le [int]$c.text) { return (T 'ed_bad_full' $m.label) }
    }
    $h = @{}; foreach ($f in $fields) { $h[$f.key] = $f.text }
    if ($null -ne $h['thr_hover']) { $top = Thr-Top (Thr-Get $h); if ($top -lt 100) { return (T 'f_thrtop' $top) } }
    return ''
}
# $only: the axes to show (yaw -m, pitch roll -m); none = all three (set controls -m)
function Do-Edit([string[]]$only = @()) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_edit')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readrates')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if ("$($d.vals['rates_type'])" -ne 'ACTUAL') { Fail (T 'f_notactual' $d.vals['rates_type']); return }
    $fields = @()
    foreach ($a in 'roll', 'pitch', 'yaw') {
        if ($only.Count -and $only -notcontains $a) { continue }
        $label = (T "ax_$a").ToLower()
        if ($null -eq $d.vals["${a}_rc_rate"] -or $null -eq $d.vals["${a}_srate"] -or $null -eq $d.vals["${a}_expo"]) { Fail (T 'f_noaxis' $a); return }
        # rates are stored in tens of degrees a second and shown in degrees a second
        $fields += @{ key = "${a}_rc_rate"; group = $a; label = (T 'kv_centre' $label); unit = (T 'unit_dps'); mul = 10; step = 10; min = 10; max = 500; text = "$([int]$d.vals["${a}_rc_rate"] * 10)" }
        $fields += @{ key = "${a}_srate"; group = $a; label = (T 'kv_full' $label); unit = (T 'unit_dps'); mul = 10; step = 10; min = 20; max = 1000; text = "$([int]$d.vals["${a}_srate"] * 10)" }
        $fields += @{ key = "${a}_expo"; group = $a; label = (T 'ed_expo' $label); unit = ''; mul = 1; step = 5; min = 0; max = 100; text = "$([int]$d.vals["${a}_expo"])" }
    }
    $r = Edit-Screen $fields "$NAME $id" $NAME
    if ($null -eq $r) { Note (T 'n_nothing'); return }
    $plan = [ordered]@{}
    foreach ($f in $fields) {
        $v = [int][Math]::Round([int]$f.text / $f.mul)
        $shown = "$([int]$d.vals[$f.key] * $f.mul)"; $now = "$($v * $f.mul)"
        $plan[$f.key] = $v
        if ($shown -ne $now) { $touched = $true; Kv $f.label "$shown -> $now $($f.unit)".TrimEnd() }
    }
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id edit NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($r.toProfile) { Remember $name $plan } else { Ok (T 'ok_drone_only') }
    Log "$name $id edit profile=$($r.toProfile) $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}
# ---------------------------------------------------------------- throttle softer / sharper
# "Softer" means smoother regular flight (user, 2026-12-10: "less punch during regular flight...
# the flight should be smooth, while my fingers give more positions physically"; when that and a
# higher lift-off disagree, smooth flight wins). Betaflight's throttle has no sensitivity setting
# of its own: how much power a small stick movement adds is the steepness of the curve there. So
# on the same 11-point table the firmware builds, the command measures the PUNCH of a curve: the
# most power any 10 % of stick adds between lift-off and cruise. Softer picks, among all curves
# the firmware takes (thr_mid and thr_expo both free), one with about 1 % less punch per step;
# stiffer one with about 1 % more. Only curves that put lift-off between 30 and 45 % of the stick
# (the pilot's own range; up to 50 for a curve that is there already) and leave no nearly dead part in regular flight are chosen. Among equals
# the one with lift-off nearest to where it is now. Full stick is always full power (the firmware
# table ends at 1000), so what regular flight gains, the last part of the stick pays: the pilot
# accepted that. The starting point is the profile's curve when it names one, else the standard
# start curve (presets\_default.txt), else the drone's own.
$thrLift = 500; $thrCruise = 850   # of 1000: where a loaded 10-13 inch quad lifts off, and cruises
# A type whose lift-off power is known (set liftoff) is measured around its own number instead:
# cruise 1.7 x lift-off, but never more than 70 % of the way from lift-off to full power. At 50 %
# lift-off that is the built-in 500 / 850, so the two agree where they meet. Without the number a
# type keeps the built-in band.
function Thr-Band([string]$name) {
    $script:thrLift = 500; $script:thrCruise = 850
    $p = 0; if ($name) { $p = [int](Mark-Saved $name 'liftoff') }
    if ($p -gt 0) { $script:thrLift = 10 * $p; $script:thrCruise = [int][Math]::Round([Math]::Min(17 * $p, 10 * $p + 0.7 * (1000 - 10 * $p))) }
}
# The firmware's throttle table: power 0..1000 at stick 0, 10, .. 100 % (older kind, same integer
# maths), or at 12 even points (newer kind: two bends that meet at the hover point)
function Thr-Table([int]$mid, [int]$expo, [int]$hover = -1) {
    $tbl = @()
    if ($hover -ge 0) {
        $tm = $mid / 100; $th = $hover / 100; $te = $expo / 100
        for ($i = 0; $i -le 11; $i++) {
            $x = $i / 11
            if ($x -gt $tm) { $u = ($x - $tm) / (1 - $tm); $pw = $th + (1 - $th) * $u * (1 - $te * (1 - $u)) }
            else { $u = 0; if ($tm -gt 0) { $u = $x / $tm }; $pw = $th * $u * (1 + $te * (1 - $u)) }
            $tbl += [int][Math]::Round(1000 * $pw)
        }
        return $tbl
    }
    for ($i = 0; $i -le 10; $i++) {
        $tmp = 10 * $i - $mid; $y = 1
        if ($tmp -gt 0) { $y = 100 - $mid } elseif ($tmp -lt 0) { $y = $mid }
        $tbl += 10 * $mid + [Math]::Truncate($tmp * (100 - $expo + [Math]::Truncate($expo * ($tmp * $tmp) / ($y * $y))) / 10)
    }
    return $tbl
}
# Stick position, in %, where a table reaches a power
function Thr-Stick($tbl, [double]$power) {
    $n = $tbl.Count - 1
    for ($i = 0; $i -lt $n; $i++) {
        if ($tbl[$i + 1] -ge $power) {
            $rise = $tbl[$i + 1] - $tbl[$i]
            if ($rise -le 0) { return 100.0 * $i / $n }
            return 100.0 * $i / $n + 100.0 / $n * ($power - $tbl[$i]) / $rise
        }
    }
    return 100.0
}
# Power, 0..1000, at a stick position in %: the firmware goes in straight lines between the points
function Thr-Power($tbl, [double]$stick) {
    $n = $tbl.Count - 1
    $i = [Math]::Min($n - 1, [Math]::Floor($stick * $n / 100))
    return $tbl[$i] + ($tbl[$i + 1] - $tbl[$i]) * ($stick - 100.0 * $i / $n) * $n / 100
}
# A curve in the drone's own kind. The other kind is matched, not copied: from a few near guesses, the
# numbers are moved until no small move brings the two closer. What counts (Thr-Band first): the power
# at each stick position, double from lift-off to cruise; the stick position of lift-off, also with
# 10 % less and more cargo power; no nearly dead part there (under 3 % power per 10 % stick). Full
# stick must stay full power.
$thrMatched = @{}
function Thr-For($c, [bool]$newer) {
    if (($c.Count -gt 2) -eq $newer) { return $c }
    $key = "$($c -join '/') $newer $thrLift/$thrCruise"
    if ($script:thrMatched.Contains($key)) { return $script:thrMatched[$key] }
    $src = Thr-Table @c
    $at = @(); $goal = @(); $heavy = @()
    for ($s = 5; $s -lt 100; $s += 5) { $q = Thr-Power $src $s; $at += $s; $goal += $q; $heavy += $(if ($q -ge 0.8 * $thrLift -and $q -le $thrCruise) { 2 } else { 1 }) }
    $seg = 10; if ($newer) { $seg = 11 }
    $cell = @($at | ForEach-Object { [int][Math]::Floor($_ * $seg / 100) }); $part = @(for ($k = 0; $k -lt $at.Count; $k++) { $at[$k] * $seg / 100 - $cell[$k] })
    $loads = @($thrLift, (0.9 * $thrLift), (1.1 * $thrLift)); $lifts = @($loads | ForEach-Object { Thr-Stick $src $_ })
    if ($newer) { $bend = [Math]::Min(100, [int](1.5 * $c[1])); $starts = @($c[0], $bend, $c[0]), @([int]$lifts[0], $bend, [int]($thrLift / 10)), @([int](0.8 * $lifts[0]), 70, [int](0.09 * $thrLift)) }
    else { $starts = @([int](($c[0] + $c[2]) / 2), [int]($c[1] / 1.5)), @([int]$lifts[0], [int]($c[1] / 1.5)) }
    $hs = @(0); if ($newer) { $hs = 0, -1, 1 }
    $best = $null; $low = [double]::MaxValue; $seen = @{}
    foreach ($start in $starts) { $near = $start; $bar = [double]::MaxValue
    foreach ($step in 16, 8, 4, 2, 1) {
        do {
            $moved = $false; $mid0, $expo0, $hover0 = $near
            foreach ($dm in 0, -1, 1) { foreach ($de in 0, -1, 1) { foreach ($dh in $hs) {
                $try = @(($mid0 + $step * $dm), ($expo0 + $step * $de)); if ($newer) { $try += $hover0 + $step * $dh }
                if (@($try | Where-Object { $_ -lt 0 -or $_ -gt 100 }).Count) { continue }
                if ($newer -and $try[0] -eq 100 -and $try[2] -ne 100) { continue }
                $tag = $try -join '/'; if ($seen.Contains($tag)) { continue }; $seen[$tag] = 1
                $tt = Thr-Table @try; $sum = 0.0
                for ($k = 0; $k -lt $at.Count; $k++) {
                    $i = $cell[$k]; $gap = $heavy[$k] * ($tt[$i] + ($tt[$i + 1] - $tt[$i]) * $part[$k] - $goal[$k]) / 10
                    $sum += $gap * $gap * $gap * $gap
                }
                for ($k = 0; $k -lt 3; $k++) { $gap = (Thr-Stick $tt $loads[$k]) - $lifts[$k]; if ($k -eq 0) { $gap *= 2 }; $sum += $gap * $gap * $gap * $gap }
                for ($k = 0; $k -lt $seg; $k++) {
                    $rise = ($tt[$k + 1] - $tt[$k]) * $seg / 100
                    if ($rise -lt 3 -and $tt[$k + 1] -gt $loads[1] -and $tt[$k] -lt $thrCruise) { $sum += 1000 * (3 - $rise) }
                }
                if ($sum -lt $bar) { $bar = $sum; $near = $try; $moved = $true }
            } } }
        } while ($moved)
    }
    if ($bar -lt $low) { $low = $bar; $best = $near } }
    $script:thrMatched[$key] = $best
    return $best
}
# Regular flight on a table: @(punch, dullest) = the most and the least power (of 1000) any 10 %
# of stick adds between lift-off and cruise. Dullest under 30 is a part that hardly answers.
function Thr-Shape($tbl) {
    $max = 0; $min = 1000
    for ($i = 0; $i -lt 10; $i++) {
        if ($tbl[$i + 1] -gt $thrLift -and $tbl[$i] -lt $thrCruise) { $r = $tbl[$i + 1] - $tbl[$i]; if ($r -gt $max) { $max = $r }; if ($r -lt $min) { $min = $r } }
    }
    return @($max, $min)
}
# Every curve the commands may choose, for the current band: @(mid, expo, punch, lift-off stick x 10).
# Lift-off 20 to 50 % of stick: softer keeps to 30 and up, stiffer may go below 30 so that it can
# take a builder's low lift-off curve back. 101 x 101 curves, worked out once per band and kept.
$thrLadders = @{}
function Thr-Ladder {
    $key = "$thrLift/$thrCruise"
    if ($script:thrLadders.Contains($key)) { return ,$script:thrLadders[$key] }
    $list = New-Object System.Collections.Generic.List[object]
    $tbl = New-Object int[] 11
    for ($m = 0; $m -le 100; $m++) {
        for ($e = 0; $e -le 100; $e++) {
            for ($i = 0; $i -le 10; $i++) {
                $tmp = 10 * $i - $m; $y = 1
                if ($tmp -gt 0) { $y = 100 - $m } elseif ($tmp -lt 0) { $y = $m }
                $tbl[$i] = 10 * $m + [Math]::Truncate($tmp * (100 - $e + [Math]::Truncate($e * ($tmp * $tmp) / ($y * $y))) / 10)
            }
            $lift = Thr-Stick $tbl $thrLift
            if ($lift -lt 20 -or $lift -gt 50) { continue }
            $sh = Thr-Shape $tbl
            if ($sh[1] -lt 30 -or 5 * $sh[1] -lt 2 * $sh[0]) { continue }
            $list.Add(@($m, $e, $sh[0], [int][Math]::Round(10 * $lift)))
        }
    }
    $script:thrLadders[$key] = $list
    return ,$list
}
# throttle -m: the same editor on the two numbers of the throttle curve the drone holds now.
# Written as typed; saved to the profile, both values go to every drone of the type.
function Do-ThrEdit {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_thredit')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readthr')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if (Thr-Refused $id) { return }
    if ($null -eq $d.vals['thr_mid'] -or $null -eq $d.vals['thr_expo']) { Fail (T 'f_nothr'); return }
    $held = Thr-Get $d.vals; $now = Thr-Plan $held
    $fields = @($now.Keys | ForEach-Object { @{ key = $_; group = 'thr'; label = (T "ed_$($_ -replace '_')"); unit = ''; mul = 1; step = 5; min = 0; max = 100; text = "$($now[$_])" } })
    $r = Edit-Screen $fields "$NAME $id" $NAME (T 'ed_thrtitle')
    if ($null -eq $r) { Note (T 'n_nothing'); return }
    $plan = [ordered]@{}; foreach ($f in $fields) { $plan[$f.key] = [int]$f.text }
    $typed = Thr-Get $plan
    Kv (T 'kv_thr') "$(Thr-Text $held) -> $(Thr-Text $typed)"
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id throttle edit NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($r.toProfile) { Save-Curve $name $typed; Ok (T 'ok_remembered' $NAME) } else { Ok (T 'ok_drone_only') }
    Log "$name $id throttle edit profile=$($r.toProfile) $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}
# The curve $times throttle steps away: $dir 1 softer, -1 stiffer. Returns @(mid, expo); the same
# curve back means the end of the range. Each step aims at 1 % (10 of 1000) less or more punch.
function Thr-Next([int]$mid, [int]$expo, [int]$dir, [int]$times) {
    $ladder = Thr-Ladder
    for ($n = 0; $n -lt [Math]::Max(1, $times); $n++) {
        $tbl = Thr-Table $mid $expo
        $p0 = (Thr-Shape $tbl)[0]; $lift0 = 10 * (Thr-Stick $tbl $thrLift)
        # at least half a step on. Then nearest to one full step on AND to lift-off 2.5 % of stick
        # higher (softer) or lower (stiffer), 1 of punch weighed as 1 % of stick; then the least
        # change to the two numbers. Stiffer never lifts off higher. No step moves lift-off more
        # than 5 % of stick (user, 2026-12-10, after stiffer twice jumped from 42 to 20); a curve
        # outside the range is counted from the range's nearer end.
        $goal = $p0 - 10 * $dir
        $floor = 300; if ($dir -lt 0) { $floor = 200 }
        # up to 45 on its own; a curve already at 45-50 (set liftoff puts heavy types there) may stay there
        $top = [Math]::Max(450, [Math]::Min(500, $lift0))
        $aim = [Math]::Min($top, [Math]::Max($floor, $lift0 + 25 * $dir))
        $from = [Math]::Min($top, [Math]::Max($floor, $lift0))
        $pick = $null; $score = $null
        foreach ($c in $ladder) {
            if ($dir * ($p0 - $c[2]) -lt 5 -or $c[3] -lt $floor -or $c[3] -gt $top -or [Math]::Abs($c[3] - $from) -gt 50) { continue }
            if ($dir -lt 0 -and ($c[3] -gt $lift0 + 10 -or $c[2] -gt $p0 + 20)) { continue }   # stiffer: at most two steps of punch at once
            $s = @(([Math]::Abs($c[2] - $goal) + [Math]::Abs($c[3] - $aim) / 10), ([Math]::Abs($c[0] - $mid) + [Math]::Abs($c[1] - $expo)), 0)
            $better = $null -eq $score
            for ($k = 0; -not $better -and $k -lt 3; $k++) { if ($s[$k] -lt $score[$k]) { $better = $true } elseif ($s[$k] -gt $score[$k]) { break } }
            if ($better) { $pick = $c; $score = $s }
        }
        if ($null -eq $pick) { break }
        $mid = $pick[0]; $expo = $pick[1]
    }
    return @($mid, $expo)
}
function Do-Throttle([int]$dir, [int]$times) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $word = (T 'w_softer'); if ($dir -lt 0) { $word = (T 'w_stiffer') }
    Rule (T 'r_thr' $word)
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readthr')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if (Thr-Refused $id) { return }
    if ($null -eq $d.vals['thr_mid'] -or $null -eq $d.vals['thr_expo']) { Fail (T 'f_nothr'); return }

    $held = Thr-Get $d.vals
    # from the type's curve (its own, else the standard start curve), whatever this drone holds:
    # set throttle first is not needed. The step is taken on the older numbers, then written in the
    # drone's own kind
    $tc = Thr-Of $name $id; if (-not $tc) { $tc = $held }
    Thr-Band $name
    # with -drone from the curve this drone holds, when that is not the type's
    if ($script:droneOnly -and (Thr-Text (Thr-For $tc (Thr-Newer $id))) -ne (Thr-Text $held)) { $tc = $held }
    $mid, $expo = Thr-For $tc $false
    $nm, $ne = Thr-Next $mid $expo $dir $times

    if ($nm -eq $mid -and $ne -eq $expo) { Note (T 'n_limit' (T 'kv_thr')); return }
    $to = Thr-For @($nm, $ne) (Thr-Newer $id)
    Kv (T 'kv_thr') "$(Thr-Text $held) -> $(Thr-Text $to)"

    # no question, as with the axes: the opposite word goes back. Always the whole curve, so the
    # profile's is complete on its own.
    $plan = Thr-Plan $to
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id throttle NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($script:droneOnly) { Own-Only "$name $id throttle" } else { Save-Curve $name @($nm, $ne); Ok (T 'ok_remembered' $NAME) }
    Log "$name $id throttle $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}

# The curve for a known lift-off power P (%): of the curves softer / stiffer may choose, the one
# with the least punch from lift-off to cruise that lifts off at 35-50 on the stick, and still
# lifts off between 25 and 55 when the cargo changes the lift-off power by 10 % either way
# (2.5-3.7 kg all-up is about +-19 % thrust, so about +-10 % power). Of the curves about as smooth
# (half a step of punch, and no more power per stick at lift-off itself) it takes the one with
# lift-off nearest to 47: the pilot wants a heavy drone to lift off at 45-50 (2026-12-27). Light
# types stay at 35-40, where they are smoothest. @(mid, expo, punch, lift-off x 10), or nothing.
function Thr-Fit([int]$p) {
    $ladder = Thr-Ladder; $ok = @(); $least = $null; $hover = $null
    foreach ($c in @($ladder | Where-Object { $_[3] -ge 350 } | Sort-Object { $_[2] })) {
        if ($null -ne $least -and $c[2] -gt $least + 5) { break }
        $t = Thr-Table $c[0] $c[1]
        if ((Thr-Stick $t (9 * $p)) -lt 25 -or (Thr-Stick $t ([Math]::Min(1000, 11 * $p))) -gt 55) { continue }
        $l = Thr-Stick $t (10 * $p); $h = (Thr-Power $t ($l + 5)) - (Thr-Power $t ($l - 5))
        if ($null -eq $least) { $least = $c[2] }
        if ($c[2] -eq $least -and ($null -eq $hover -or $h -lt $hover)) { $hover = $h }
        $ok += , @($c, $h)
    }
    $best = $null; $bs = $null
    foreach ($x in $ok) {
        if ($x[1] -gt $hover + 0.001) { continue }
        $c = $x[0]; $s = @([Math]::Abs($c[3] - 470), $c[2])
        if ($null -eq $bs -or $s[0] -lt $bs[0] -or ($s[0] -eq $bs[0] -and $s[1] -lt $bs[1])) { $best = $c; $bs = $s }
    }
    return $best
}
# The curve in a saved copy of a drone. Copies are diff listings: a value left out is the firmware's
# default (50 / 0, and 50 for thr_hover). Nothing for a firmware whose curve is not known.
function Thr-Copy([string]$file) {
    $lines = @(Get-Content $file -Encoding UTF8); $v = Config-Values $lines
    $fw = ([regex]::Match(($lines -join "`n"), 'Betaflight / \S+ \(\S+\) (\S+)')).Groups[1].Value
    $def = @{ thr_mid = '50'; thr_expo = '0' }
    if ($fw -match '^(2025\.12|2026\.6)\.') { $def['thr_hover'] = '50' } elseif ($fw -match '^20\d\d\.') { return }
    foreach ($k in $def.Keys) { if ($null -eq $v[$k]) { $v[$k] = $def[$k] } }
    return (Thr-Get $v)
}
# The saved copies of a type's drones, newest first: @{ id; at; after; file }
function Type-Copies([string]$name) {
    $rx = '^\d{4}-\d\d-\d\d_' + [regex]::Escape($name) + '_([0-9a-f]{8,})_(before|after)\.txt$'
    return @(Get-ChildItem $quads -File -Filter '*.txt' | Sort-Object LastWriteTime -Descending | ForEach-Object { if ($_.Name -match $rx) { @{ id = $Matches[1]; after = ($Matches[2] -eq 'after'); at = $_.LastWriteTime; file = $_.FullName } } })
}
# The curves the drone the pilot flew may have had, likeliest first: what each drone of the type held
# when it was last in this tool, within 3 days of the latest. Those only bound and never set up come
# after the others, those set up in the last 20 minutes last (a batch is prepared in a row, then
# flown), and one only just bound for the first time does not count at all. One entry per curve.
function Thr-Flown([string]$name) {
    $now = Get-Date; $ids = @{}; $list = @()
    # a drone's newest copy made after writing; the one from its first bind only if it was never written
    foreach ($c in @(Type-Copies $name | Sort-Object { [int](-not $_.after) }, { -$_.at.Ticks })) {
        if ($ids[$c.id]) { continue }; $ids[$c.id] = $true
        $c.fresh = ($now - $c.at).TotalMinutes -lt 20
        if ($c.fresh -and -not $c.after) { continue }
        $list += $c
    }
    $list = @($list | Sort-Object { [int]$_.fresh }, { [int](-not $_.after) }, { -$_.at.Ticks })
    $out = @(); $texts = @{}
    foreach ($c in $list) {
        if ($c.at -lt $list[0].at.AddDays(-3)) { continue }
        $c.curve = Thr-Copy $c.file
        if (-not $c.curve -or $texts["$($c.curve)"]) { continue }
        $texts["$($c.curve)"] = $true; $out += $c
    }
    return $out
}
# Lift-off power, in %, from the pilot's stick number: @{ p; curve; at (when that drone was set up) }.
# The drone that was flown is gone, and the one on the cable has another curve, so the number is read
# on what the type's drones held. (Until 2.15 it was read on the drone on the cable: 28 meant 52 %
# on one and 40 % on the next, and the type got a curve for a drone half as heavy.)
#   the same number as last time   the same flight, typed again for the next drone: nothing is read
#   the likeliest drone's curve    if that agrees with the saved power within the cargo's 10 %, or if
#                                  no other curve was in use
#   else                           the pilot is asked which drone it was
function Lift-Power([string]$name, [string]$id, [int]$at, $else) {
    $read = { param($c) [Math]::Max(1, [int][Math]::Round((Thr-Power (Thr-Table @c) $at) / 10)) }
    $old = [int]"0$(Mark-Saved $name 'liftoff')"
    $m = [regex]::Match(((Get-Content (Join-Path $presets "$name.txt") -Encoding UTF8 -ErrorAction SilentlyContinue) -join "`n"), '(?m)^# liftoff at: (\d+) on ([\d/]+)')
    if ($old -and $m.Success) {
        if ([int]$m.Groups[1].Value -eq $at) { return @{ p = $old; curve = @($m.Groups[2].Value -split '/' | ForEach-Object { [int]$_ }) } }
    }
    $flown = @(Thr-Flown $name)
    foreach ($c in $flown) { $c.p = & $read $c.curve }
    if ($flown.Count -and $old -and [Math]::Abs($flown[0].p - $old) -le [Math]::Max(2, $old / 10)) { return $flown[0] }
    if ($old -and -not $m.Success) {
        # saved before 2.15.1, without the number: if any drone of the type gives that power for it, it is the same one
        foreach ($f in (Type-Copies $name)) { $c = Thr-Copy $f.file; if ($c -and [Math]::Abs((& $read $c) - $old) -le 1) { return @{ p = $old; curve = $c } } }
    }
    if (-not $flown.Count) { if ($else) { return @{ p = (& $read $else); curve = $else } }; return }
    $pick = $flown[0]
    if (@($flown | Where-Object { [Math]::Abs($_.p - $pick.p) -gt 2 }).Count) {
        $n = 0
        foreach ($c in $flown) { $n++; $who = $c.id; if ($c.id -eq $id) { $who = T 'v_thisdrone' }; Kv "$n   $who" (T 'v_flown' (Thr-Text $c.curve) $c.at.ToString('dd.MM HH:mm')) }
        Write-Host "$IND[?] $(T 'q_flown' $n) " -ForegroundColor Yellow -NoNewline
        $a = "$(Read-Answer)".Trim(); if ($a -match '^\d$' -and [int]$a -ge 1 -and [int]$a -le $n) { $pick = $flown[[int]$a - 1] }
    }
    return $pick
}
# set liftoff N [-p NAME]: after a flight the pilot gives the OSD throttle number at lift-off. That
# number is stick position; Lift-Power turns it into motor power on the curve the drone flew with,
# and the power is kept in the profile as "# liftoff: P", the number and its curve beside it. Power is
# what the drone and its cargo need, so it stays true when the curve changes; throttle softer /
# stiffer then measure around it (Thr-Band). If the type's curve puts that lift-off outside 30-50 on
# the stick, the type gets the fitted curve (Thr-Fit) in its profile; set throttle then puts it on
# each drone. Writes nothing to a drone.
function Do-Liftoff([string]$rest, [string]$name) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    if (-not $name -and ($pm = [regex]::Match($rest, '(?i)(^|\s)-' + (Opt 'p') + '\s+("([^"]+)"|(\S+))')).Success) { $name = "$($pm.Groups[3].Value)$($pm.Groups[4].Value)"; $rest = $rest.Remove($pm.Index, $pm.Length) }
    if ($rest.Trim() -notmatch '^(\d{1,3})\s*%?$' -or [int]$Matches[1] -lt 1 -or [int]$Matches[1] -gt 100) { Usage (T 'n_liftwhat'); return }
    $at = [int]$Matches[1]
    $who = ''; $id = ''
    if (-not $name) { if (-not (Need-Bind)) { return }; $name = $script:cur.name; $id = $script:cur.id; $who = " $id" }
    $NAME = $name.ToUpper()
    Rule (T 'r_liftoff' $at)
    if ($who -and (Thr-Refused $id)) { return }
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file) -and -not $who) { Fail (T 'f_nopreset' $NAME); return }
    $tc = Thr-Of $name ''
    # with no other drone of the type on record: the curve of the one on the cable, offline the type's
    $else = $tc; if ($who -and $script:seenThr[$id]) { $else = $script:seenThr[$id] }
    Kv (T 'kv_drone') "$NAME$who"
    $r = Lift-Power $name $id $at $else
    if (-not $r) { Fail (T 'f_pnothr'); return }
    $p = $r.p
    $on = Thr-Text $r.curve; if ($r.at) { $on = T 'v_flown' $on $r.at.ToString('dd.MM HH:mm') }
    Kv (T 'kv_flown') $on
    $old = Mark-Saved $name 'liftoff'
    $was = ''; if ($old -and [int]$old -ne $p) { $was = "$(T 'v_power' $old) -> " }
    Kv (T 'kv_liftoff') "$at % $(T 'v_stick') = $was$(T 'v_power' $p)"
    Set-Mark-Saved $name 'liftoff' $p
    Set-Mark-Saved $name 'liftoff at' "$at on $($r.curve -join '/')"
    # where the type's curve puts that lift-off. A type still on the standard start curve (made only
    # to be safe for the first flight), or one whose curve puts it outside the pilot's 30-50, gets a
    # fitted curve; a curve of its own in range is the pilot's tuning and stays.
    if ($tc) {
        # shown in the numbers of the drone on the cable (offline: those of the profile)
        Thr-Band $name
        $newer = $tc.Count -gt 2; if ($who) { $newer = Thr-Newer $id }
        $own = Thr-For $tc $newer
        $lift = [int][Math]::Round((Thr-Stick (Thr-Table @own) (10 * $p)))
        $onStart = "$tc" -eq "$(Thr-Get (Read-Settings $stdFile))"
        if ($onStart -or $lift -lt 30 -or $lift -gt 50) {
            $fit = Thr-Fit $p
            if ($fit) {
                $fit = @($fit[0], $fit[1]); $to = Thr-For $fit $newer
                Save-Curve $name $fit
                Kv (T 'kv_thr') "$(Thr-Text $own) -> $(Thr-Text $to)" 'Yellow'
                Kv (T 'kv_liftat') "$lift -> $([int][Math]::Round((Thr-Stick (Thr-Table @to) (10 * $p)))) % $(T 'v_stick')"
                Note (T 'n_setthr')
            } else { Warn (T 'w_nofit' $lift) }
        } else { Kv (T 'kv_liftat') "$lift % $(T 'v_stick')"; Note (T 'n_liftstays') }
    }
    Ok (T 'ok_remembered' $NAME)
    Write-Host ''
    Bar (T 'b_liftoff' $NAME $p (Took $clock)) 'Green'
}

# set -p NAME <tuning words>: the same tuning words, applied to a saved profile with no drone and
# no USB (user, 2026-10-15: "making changes offline right in the profile"). Rates and the
# throttle curve step from the values in the file; pid moves the profile's level. Every drone of
# that name gets the result on its next set controls. Outside the session: no drone is involved.
function Do-ProfileTune([string]$name, [string]$what) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $NAME = $name.ToUpper()
    $file = Join-Path $presets "$name.txt"
    $low = $what.ToLower().Trim()
    if ($low -match $script:STR['rx_liftoff']) { Do-Liftoff $low.Substring($Matches[0].Length) $name; return }
    if (-not (Test-Path $file)) { Rule (T 'r_ptune' $NAME $what.ToUpper()); Fail (T 'f_nopreset' $NAME); return }
    $own = Read-Settings $file
    $plan = [ordered]@{}
    if ($low -match $script:STR['rx_pid']) {
        $rest = $low.Substring($Matches[0].Length); $dir = 0
        if ($rest -match $script:STR['rx_stiffer']) { $dir = Times $rest 'rx_stiffer' } elseif ($rest -match $script:STR['rx_softer']) { $dir = -(Times $rest 'rx_softer') }
        if (-not $dir) { Usage (T 'n_pidwhat'); return }
        Rule (T 'r_ptune' $NAME $what.ToUpper())
        $old = Stiff-Level $name; $new = [Math]::Max(-2, [Math]::Min(3, $old + $dir))
        if ($new -eq $old) { Note (T 'n_stifflimit' (Signed $old)); return }
        Kv (T 'kv_level') "$(Signed $old) -> $(Signed $new)"
        Write-Host "$IND[!] $(T 'w_risky')" -ForegroundColor Yellow
        if (-not (Ask (T 'q_apply'))) { Note (T 'n_nothing'); return }
        Set-Stiff-Level $name $new
    }
    elseif ($low -match $script:STR['rx_thr']) {
        $rest = $low.Substring($Matches[0].Length); $dir = 0
        if ($rest -match $script:STR['rx_thr_softer']) { $dir = 1; $times = Times $rest 'rx_thr_softer' } elseif ($rest -match $script:STR['rx_thr_sharper']) { $dir = -1; $times = Times $rest 'rx_thr_sharper' }
        if (-not $dir) { Usage (T 'n_thrwhat'); return }
        Rule (T 'r_ptune' $NAME $what.ToUpper())
        # the profile's curve, else the standard start curve its drones get from set throttle
        $tc = Thr-Of $name ''
        if (-not $tc) { Fail (T 'f_pnothr'); return }
        Thr-Band $name
        $mid, $expo = Thr-For $tc $false
        $nm, $ne = Thr-Next $mid $expo $dir $times
        if ($nm -eq $mid -and $ne -eq $expo) { Note (T 'n_limit' (T 'kv_thr')); return }
        Kv (T 'kv_thr') "$(Thr-Text $tc) -> $nm / $ne"
        $plan['thr_mid'] = $nm; $plan['thr_expo'] = $ne; Drop-Hover $name
    }
    else {
        $axes = @(); foreach ($a in 'yaw', 'pitch', 'roll') { if ($low -match $script:STR["rx_$a"]) { $axes += $a } }
        $dir = 0; $times = 1
        if ($low -match $script:STR['rx_more']) { $dir = 1; $times = Times $low 'rx_more' } elseif ($low -match $script:STR['rx_less']) { $dir = -1; $times = Times $low 'rx_less' }
        if (-not $axes.Count -or -not $dir) { Usage (T 'n_ptunewhat'); return }
        Rule (T 'r_ptune' $NAME $what.ToUpper())
        if ($own['rates_type'] -and "$($own['rates_type'])" -ne 'ACTUAL') { Fail (T 'f_notactual' $own['rates_type']); return }
        foreach ($a in $axes) {
            if ($null -eq $own["${a}_rc_rate"] -or $null -eq $own["${a}_srate"]) { Fail (T 'f_noaxis' $a); return }
            $c0 = [int]$own["${a}_rc_rate"]; $m0 = [int]$own["${a}_srate"]
            $c1, $m1 = Axis-Next $a $c0 $m0 $dir $times
            $label = (T "ax_$a").ToLower()
            if ($c1 -ne $c0) { $plan["${a}_rc_rate"] = $c1; Kv (T 'kv_centre' $label) "$($c0 * 10) -> $($c1 * 10) $(T 'unit_dps')" }
            if ($m1 -ne $m0) { $plan["${a}_srate"] = $m1; Kv (T 'kv_full' $label) "$($m0 * 10) -> $($m1 * 10) $(T 'unit_dps')" }
            if ($c1 -eq $c0 -and $m1 -eq $m0) { Note (T 'n_limit' $label) }
        }
        if (-not $plan.Count) { Note (T 'n_nochange'); return }
    }
    if ($plan.Count) { Save-Preset $name $plan }
    Ok (T 'ok_remembered' $NAME)
    Log "$name profile tune '$what' $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_ptuned' $NAME (Took $clock)) 'Green'
}
# rm NAME: delete a saved profile, after asking. A copy is kept in quads\ so a slip can be undone
# by hand. The standard set can't be removed. No drone and no session involved.
function Do-RemoveProfile([string]$name) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    if (-not $name) { Usage (T 'n_removewhat'); return }
    $NAME = $name.ToUpper()
    Rule (T 'r_remove' $NAME)
    if ($name -eq '_default') { Fail (T 'f_noremove_std'); return }
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file)) { Fail (T 'f_nopreset' $NAME); return }
    if (-not (Ask (T 'q_remove' $NAME))) { Note (T 'n_nothing'); return }
    $keep = "removed_$(Get-Date -Format 'yyyy-MM-dd_HHmm')_$name.txt"
    Copy-Item $file (Join-Path $quads $keep) -Force
    [IO.File]::Delete($file)
    Note (T 'n_removed_copy' $keep)
    Log "$name profile removed, copy $keep"
    Write-Host ''
    Bar (T 'b_removed' $NAME (Took $clock)) 'Green'
}
# ---------------------------------------------------------------- pid stiffer / pid softer
# Scales roll and pitch P, I and D together, 10 % of the drone's ORIGINAL values per level,
# between -2 and +3. Why relative and not calculated outright: an absolute PID worked out from
# assumed inertia and thrust lands a factor of 2-3 away from a real tune, but the change a
# payload makes is bounded: 40-100 % more inertia against about 35 % more motor gain at the
# higher hover throttle leaves the loop 4-32 % weaker than when the drone was tuned empty.
# The level is kept per quad type ("# stiffness: N" in its settings file); each drone's original
# values are recorded the first time it is touched, so levels never compound.
$pidKeys = 'p_roll', 'i_roll', 'd_roll', 'd_min_roll', 'd_max_roll', 'p_pitch', 'i_pitch', 'd_pitch', 'd_min_pitch', 'd_max_pitch'
# D is a pair of numbers, named one way up to Betaflight 4.5 and the other way round from 2025.12 on:
#   4.5      d_roll is the UPPER one, d_min_roll the lower (switched off at 0 or not below d_roll)
#   2025.12  d_roll is the LOWER one, d_max_roll the upper (switched off when not above d_roll)
# What the firmware does between the two is the same (pid.c, pid_init.c of 4.5.2, 2025.12.5 and
# 2026.6.0-rc2). Returns the settings with the pair under the names this drone has.
function Pid-For($h, $vals) {
    $out = [ordered]@{}; foreach ($k in $h.Keys) { $out[$k] = $h[$k] }
    foreach ($a in 'roll', 'pitch') {
        $has = 'd_min'; $needs = 'd_max'; if ($null -eq $vals["d_max_$a"]) { $has = 'd_max'; $needs = 'd_min' }
        if ($null -eq $vals["${needs}_$a"] -or $null -eq $h["d_$a"] -or $null -eq $h["${has}_$a"]) { continue }
        $one = [int]$h["d_$a"]; $two = [int]$h["${has}_$a"]
        $low = $one; $up = $two; if ($has -eq 'd_min') { $low = $two; $up = $one }
        if ($low -le 0 -or $low -ge $up) { $low = $one; $up = $one }   # switched off: D is d_roll alone
        $out.Remove("${has}_$a")
        if ($needs -eq 'd_max') { $out["d_$a"] = $low; $out["d_max_$a"] = $up } else { $out["d_$a"] = $up; $out["d_min_$a"] = $low }
    }
    return $out
}
function Pid-Base($d, [string]$type = '') {
    if ($type) {
        # PID values typed into the type's profile (pid -m) come first: levels scale from those
        $own = Read-Settings (Join-Path $presets "$type.txt"); $typed = [ordered]@{}
        foreach ($k in $pidKeys) { if ($own.Contains($k)) { $typed[$k] = $own[$k] } }
        if ($typed.Count) { return (Pid-For $typed $d.vals) }
    }
    # a newer drone has a record of its own: one under the older names is from before a change of
    # firmware
    $file = Join-Path $quads "pid0_$($d.id).txt"
    if ($null -ne $d.vals['d_max_roll']) { $file = Join-Path $quads "pid0_$($d.id)_dmax.txt" }
    if (-not (Test-Path $file)) {
        $src = $d.vals; if ($script:batch -and $script:batch.real) { $src = $script:batch.real.vals }
        $h = [ordered]@{}; foreach ($k in $pidKeys) { if ($null -ne $src[$k]) { $h[$k] = $src[$k] } }
        Write-Settings $file $h @('# PID values this drone had when first seen')
    }
    return (Read-Settings $file)
}
function Pid-Wanted($base, [int]$level) {
    $h = [ordered]@{}
    foreach ($k in $base.Keys) { $h[$k] = [int][Math]::Round([int]$base[$k] * (1 + 0.1 * $level), [MidpointRounding]::AwayFromZero) }
    return $h
}
function Stiff-Level([string]$name) {
    $file = Join-Path $presets "$name.txt"
    if (Test-Path $file) { $m = (Get-Content $file -Encoding UTF8 | Select-String -Pattern '^# stiffness:\s*(-?\d+)' | Select-Object -First 1); if ($m) { return [int]$m.Matches[0].Groups[1].Value } }
    return 0
}
function Set-Stiff-Level([string]$name, [int]$level) {
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file)) { Save-Preset $name ([ordered]@{}) }
    $cur = @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch '^# stiffness:' })
    $head = @($cur | Where-Object { $_ -match '^#' }); $rest = @($cur | Where-Object { $_ -notmatch '^#' })
    Set-Content $file ($head + "# stiffness: $level" + $rest) -Encoding utf8
    Log "$name stiffness level $level"
}
function Signed([int]$n) { if ($n -gt 0) { return "+$n" }; return "$n" }

# pid -m: the same editor on the PID values the drone holds now (roll and pitch P, I, D, D min or
# D max; yaw P and I). The pilot's own numbers, written as typed. Saved to the profile they become what
# every drone of the type gets and what pid stiffer / softer scales from, and the level goes back to 0.
function Do-PidEdit {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_pidedit')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readpid')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if ($null -eq $d.vals['p_roll'] -or $null -eq $d.vals['p_pitch']) { Fail (T 'f_nopid'); return }
    [void](Pid-Base $d)   # keep the record of how the drone arrived before anything is typed over it
    $fields = @()
    foreach ($a in 'roll', 'pitch', 'yaw') {
        $parts = @(@('p', 'P'), @('i', 'I'), @('d', 'D'), @('d_min', 'D min'), @('d_max', 'D max')); if ($a -eq 'yaw') { $parts = @(@('p', 'P'), @('i', 'I')) }
        foreach ($pt in $parts) {
            $key = "$($pt[0])_$a"
            if ($null -eq $d.vals[$key]) { continue }
            $fields += @{ key = $key; group = $a; label = "$((T "ax_$a").ToLower()) $($pt[1])"; unit = ''; mul = 1; step = 1; min = 0; max = 250; text = "$([int]$d.vals[$key])" }
        }
    }
    $r = Edit-Screen $fields "$NAME $id" $NAME (T 'ed_pidtitle')
    if ($null -eq $r) { Note (T 'n_nothing'); return }
    $plan = [ordered]@{}
    foreach ($f in $fields) {
        $plan[$f.key] = [int]$f.text
        if ("$([int]$d.vals[$f.key])" -ne "$([int]$f.text)") { Kv $f.label "$([int]$d.vals[$f.key]) -> $([int]$f.text)" }
    }
    Write-Host "$IND[!] $(T 'w_risky')" -ForegroundColor Yellow
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id pid edit NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($r.toProfile) { Save-Preset $name $plan; Set-Stiff-Level $name 0; Ok (T 'ok_remembered' $NAME) } else { Ok (T 'ok_drone_only') }
    Log "$name $id pid edit profile=$($r.toProfile) $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}
function Do-Stiff([int]$dir) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $word = (T 'w_stiffer'); if ($dir -lt 0) { $word = (T 'w_softer') }
    Rule (T 'r_stiff' $word)
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readpid')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id
    if (-not $name) { return }
    $NAME = $name.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if ($null -eq $d.vals['p_roll'] -or $null -eq $d.vals['p_pitch']) { Fail (T 'f_nopid'); return }

    $base = Pid-Base $d $name
    $old = Stiff-Level $name
    if ($script:droneOnly) {   # from the level this drone holds, when it holds one
        foreach ($n in @($old) + @(-2..3)) {
            $at = Pid-Wanted $base $n
            if (-not @($at.Keys | Where-Object { "$($d.vals[$_])" -ne "$($at[$_])" }).Count) { $old = $n; break }
        }
    }
    $new = [Math]::Max(-2, [Math]::Min(3, $old + $dir))
    if ($new -eq $old) { Note (T 'n_stifflimit' (Signed $old)); return }
    $want = Pid-Wanted $base $new
    foreach ($a in 'roll', 'pitch') {
        if ($null -ne $d.vals["d_max_$a"]) {   # d_roll is the lower D here, so the upper one is shown too
            $ks = "p_$a", "i_$a", "d_$a", "d_max_$a"
            Kv (T 'df_pidmax' (T "ax_$a").ToLower()) "$(($ks | ForEach-Object { $d.vals[$_] }) -join ' / ') -> $(($ks | ForEach-Object { $want[$_] }) -join ' / ')"
            continue
        }
        Kv (T 'kv_pid' (T "ax_$a").ToLower()) "$($d.vals["p_$a"]) / $($d.vals["i_$a"]) / $($d.vals["d_$a"]) -> $($want["p_$a"]) / $($want["i_$a"]) / $($want["d_$a"])"
    }
    Kv (T 'kv_level') "$(Signed $old) -> $(Signed $new)"
    Write-Host "$IND[!] $(T 'w_risky')" -ForegroundColor Yellow
    if (-not (Ask (T 'q_apply'))) { Note (T 'n_nothing'); return }

    $todo = [ordered]@{}; foreach ($k in $want.Keys) { if ("$($d.vals[$k])" -ne "$($want[$k])") { $todo[$k] = $want[$k] } }
    $script:cur = @{ id = $id; name = $name; craft = $d.craft; mixer = $d.mixer; yawrev = "$($d.vals['yaw_motors_reversed'])" }
    if ($todo.Count -and -not (Write-And-Verify $name $id $todo @())) {
        Log "$name $id stiffness NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($script:droneOnly) { Own-Only "$name $id stiffness level $new" } else { Set-Stiff-Level $name $new; Ok (T 'ok_remembered' $NAME) }
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}

# ---------------------------------------------------------------- bfset
# bfset WORD: list the drone's Betaflight settings with WORD in their name. Reads only.
# bfset NAME=VALUE: write any one of them, Betaflight's own name and value, and keep it with the
# quad type, so set rates gives it to every drone of the type. With -p PROFILE: the saved profile
# only, no drone needed.
# What is open is decided here by exact name: flight feel, the OSD, names and blackbox content.
# Anything else is refused before USB is touched: switches, channels, receiver, failsafe, arming,
# motor outputs, ports, the video transmitter, and any setting a custom firmware adds (what it does
# is not known). bf.ps1's own refusals still stand behind this. Not in the list on purpose:
# rates_type (every rate this tool writes is in ACTUAL numbers) and simplified_* (the firmware does
# nothing with them until a second command applies them).
$BFOPEN = @{}
foreach ($k in (@'
abs_control_cutoff abs_control_error_limit abs_control_gain abs_control_limit acro_trainer_angle_limit acro_trainer_debug_axis
acro_trainer_gain acro_trainer_lookahead_ms angle_earth_ref angle_feedforward angle_feedforward_smoothing_ms angle_limit
angle_p_gain anti_gravity_cutoff_hz anti_gravity_gain anti_gravity_p_gain blackbox_disable_acc blackbox_disable_alt
blackbox_disable_bat blackbox_disable_debug blackbox_disable_gps blackbox_disable_gyro blackbox_disable_gyrounfilt
blackbox_disable_mag blackbox_disable_motors blackbox_disable_pids blackbox_disable_rc blackbox_disable_rpm blackbox_disable_rssi
blackbox_disable_setpoint blackbox_high_resolution blackbox_mode blackbox_sample_rate craft_name d_max_advance d_max_gain
d_max_pitch d_max_roll d_max_yaw d_min_pitch d_min_roll d_min_yaw d_pitch d_roll d_yaw deadband dshot_bidir dterm_lpf1_dyn_expo
dterm_lpf1_dyn_max_hz dterm_lpf1_dyn_min_hz dterm_lpf1_static_hz dterm_lpf1_type dterm_lpf2_static_hz dterm_lpf2_type
dterm_notch_cutoff dterm_notch_hz dyn_idle_d_gain dyn_idle_i_gain dyn_idle_max_increase dyn_idle_min_rpm dyn_idle_p_gain
dyn_idle_start_increase dyn_notch_count dyn_notch_max_hz dyn_notch_min_hz dyn_notch_q f_pitch f_roll f_yaw feedforward_averaging
feedforward_boost feedforward_jitter_factor feedforward_max_rate_limit feedforward_smooth_factor feedforward_transition
gyro_lpf1_dyn_expo gyro_lpf1_dyn_max_hz gyro_lpf1_dyn_min_hz gyro_lpf1_static_hz gyro_lpf1_type gyro_lpf2_static_hz
gyro_lpf2_type gyro_notch1_cutoff gyro_notch1_hz gyro_notch2_cutoff gyro_notch2_hz horizon_delay_ms horizon_ignore_sticks
horizon_level_strength horizon_limit_degrees horizon_limit_sticks i_pitch i_roll i_yaw integrated_yaw_relax iterm_limit
iterm_relax iterm_relax_cutoff iterm_relax_type iterm_rotation iterm_windup level_race_mode p_pitch p_roll p_yaw pilot_name
pitch_expo pitch_rate_limit pitch_rc_rate pitch_srate profile_name quickrates_rc_expo rateprofile_name rc_smoothing
rc_smoothing_auto_factor rc_smoothing_auto_factor_throttle rc_smoothing_debug_axis rc_smoothing_feedforward_cutoff
rc_smoothing_setpoint_cutoff rc_smoothing_throttle_cutoff roll_expo roll_rate_limit roll_rc_rate roll_srate
rpm_filter_fade_range_hz rpm_filter_harmonics rpm_filter_lpf_hz rpm_filter_min_hz rpm_filter_q rpm_filter_weights thr_corr_angle
thr_corr_value thr_expo thr_hover thr_mid throttle_boost throttle_boost_cutoff throttle_limit_percent throttle_limit_type tpa_breakpoint
tpa_low_always tpa_low_breakpoint tpa_low_rate tpa_mode tpa_rate vbat_sag_compensation vbat_sag_lpf_period yaw_deadband yaw_expo
yaw_lowpass_hz yaw_rate_limit yaw_rc_rate yaw_srate
osd_ah_invert osd_ah_max_pit osd_ah_max_rol osd_ah_pos osd_ah_sbar_pos osd_alt_alarm osd_altitude_pos
osd_anti_gravity_pos osd_avg_cell_voltage_pos osd_battery_usage_pos osd_camera_frame_height osd_camera_frame_pos
osd_camera_frame_width osd_canvas_height osd_canvas_width osd_cap_alarm osd_compass_bar_pos osd_core_temp_alarm osd_core_temp_pos
osd_craft_name_pos osd_craftname_msgs osd_crosshairs_pos osd_current_pos osd_debug_pos osd_disarmed_pos osd_distance_alarm
osd_efficiency_pos osd_esc_current_alarm osd_esc_rpm_alarm osd_esc_rpm_freq_pos osd_esc_rpm_pos osd_esc_temp_alarm
osd_esc_tmp_pos osd_flight_dist_pos osd_flip_arrow_pos osd_flymode_pos osd_framerate_hz osd_g_force_pos osd_gps_lap_best3_pos
osd_gps_lap_curr_pos osd_gps_lap_prev_pos osd_gps_lat_pos osd_gps_lon_pos osd_gps_sats_pos osd_gps_sats_show_pdop
osd_gps_speed_pos osd_home_dir_pos osd_home_dist_pos osd_link_quality_alarm osd_link_quality_pos osd_link_tx_power_pos
osd_log_status_pos osd_logo_on_arming osd_logo_on_arming_duration osd_mah_drawn_pos osd_menu_background osd_motor_diag_pos
osd_nheading_pos osd_nvario_pos osd_pid_pitch_pos osd_pid_profile_name_pos osd_pid_roll_pos osd_pid_yaw_pos
osd_pidrate_profile_pos osd_pilot_name_pos osd_pit_ang_pos osd_power_pos osd_profile osd_profile_1_name osd_profile_2_name
osd_profile_3_name osd_profile_name_pos osd_rate_profile_name_pos osd_ready_mode_pos osd_remaining_time_estimate_pos
osd_rol_ang_pos osd_rsnr_alarm osd_rsnr_pos osd_rssi_alarm osd_rssi_dbm_alarm osd_rssi_dbm_pos osd_rssi_pos osd_rtc_date_time_pos
osd_show_spec_prearm osd_stat_avg_cell_value osd_stat_bitmask osd_stick_overlay_left_pos osd_stick_overlay_radio_mode
osd_stick_overlay_right_pos osd_sys_bitrate_pos osd_sys_delay_pos osd_sys_distance_pos osd_sys_fan_speed_pos
osd_sys_goggle_dvr_pos osd_sys_goggle_voltage_pos osd_sys_lq_pos osd_sys_vtx_dvr_pos osd_sys_vtx_temp_pos osd_sys_vtx_voltage_pos
osd_sys_warnings_pos osd_throttle_pos osd_tim1 osd_tim2 osd_tim_1_pos osd_tim_2_pos osd_total_flights_pos osd_units
osd_up_down_reference_pos osd_use_quick_menu osd_vbat_pos osd_vtx_channel_pos osd_warn_bitmask osd_warnings_pos osd_wh_drawn_pos
'@ -split '\s+')) { if ($k) { $BFOPEN[$k] = $true } }
# each drone's own: written to the drone, never kept with the type
$BFOWN = 'craft_name', 'pilot_name'
# Keeps one setting with the type. $have: the values the others hold now. PID and the throttle curve
# are kept whole, as pid -m and throttle -m do, because the rest of the tool steps from whole sets.
function Bf-Keep([string]$name, [string]$key, [string]$val, $have) {
    $add = [ordered]@{}
    $set = @(); if ($pidKeys -contains $key) { $set = $pidKeys } elseif ($key -match '^thr_(mid|expo|hover)$') { $set = 'thr_mid', 'thr_hover', 'thr_expo' }
    foreach ($k in $set) { if ($null -ne $have[$k]) { $add[$k] = $have[$k] } }
    $add[$key] = $val
    Save-Preset $name $add
    if ($add.Contains('thr_mid') -and -not $add.Contains('thr_hover')) { Drop-Hover $name }
    if ($pidKeys -contains $key) { Set-Stiff-Level $name 0 }
    # an earlier "set horizon" / "set sticks" choice would write over the value just typed
    $mark = ''; if ($key -eq 'osd_ah_pos') { $mark = 'horizon' } elseif ($key -match '^osd_stick_overlay_') { $mark = 'sticks' }
    if ($mark) { $file = Join-Path $presets "$name.txt"; Set-Content $file @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch "^# ${mark}:" }) -Encoding utf8 }
    Ok (T 'ok_remembered' $name.ToUpper())
}
# One number of a newer throttle curve: refused when full stick would no longer be full power
function Bf-Top([string]$key, [string]$val, $have) {
    if ($key -notmatch '^thr_(mid|expo|hover)$' -or $null -eq $have['thr_hover']) { return $false }
    $h = @{ thr_mid = $have['thr_mid']; thr_expo = $have['thr_expo']; thr_hover = $have['thr_hover'] }; $h[$key] = $val
    $top = Thr-Top (Thr-Get $h); if ($top -ge 100) { return $false }
    Fail (T 'f_thrtop' $top); return $true
}
# The value as typed, checked against the one in place. The firmware reads a mistyped number
# ("4O") as 4 and a word as 0 without a complaint, so that is caught here. $false: refused, said so.
function Bf-Value([string]$key, [string]$val, $now) {
    if ($val -notmatch '^[\x20-\x7E]+$') { Fail (T 'f_bfchars'); return $false }
    if ($key -match 'name$' -or "$now" -notmatch '^-?\d+$') { return $val }
    if ($val -notmatch '^-?\d{1,9}$') { Fail (T 'f_bfnum' $key $val); return $false }
    return "$([int]$val)"
}
function Do-Bfset([string]$rest) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $name = ''
    if (($pm = [regex]::Match($rest, '(?i)(^|\s)-' + (Opt 'p') + '\s+("([^"]+)"|([^-\s]\S*))\s*$')).Success) { $name = "$($pm.Groups[3].Value)$($pm.Groups[4].Value)"; $rest = $rest.Remove($pm.Index) }
    $rest = $rest.Trim() -replace '(?i)^set\s+', ''   # a line copied out of Betaflight
    if ($rest -notmatch '^(\w+)\s*(=\s*(\S.*))?$') { Usage (T 'n_bfwhat'); return }
    $key = $Matches[1].ToLower(); $val = "$($Matches[3])"
    $NAME = $name.ToUpper(); $file = Join-Path $presets "$name.txt"
    Rule (T 'r_bfset' $key)
    if ($val -and -not $BFOPEN[$key]) { Fail (T 'f_bflocked' $key); return }
    if ($name -and -not (Test-Path $file)) { Fail (T 'f_nopreset' $NAME); return }

    # look up
    if (-not $val) {
        if ($name) { $vals = Read-Settings $file; $who = $NAME }
        else {
            if (-not (Acquire)) { return }
            Step (T 's_readonly')
            $d = Read-Drone
            if (-not $d.id) { Fail (T 'f_noread'); return }
            $vals = $d.vals; $who = $d.id
            if ($script:cur -and $script:cur.id -eq $d.id) { $who = "$($script:cur.name.ToUpper()) $($d.id)" }
        }
        $hits = @($vals.Keys | Where-Object { $BFOPEN[$_] -and $_.Contains($key) } | Sort-Object)
        if (-not $hits.Count) { Note (T 'n_bfnone' $key); return }
        foreach ($k in ($hits | Select-Object -First 30)) { Kv $k "$($vals[$k])" }
        if ($hits.Count -gt 30) { Note (T 'n_bfmore' ($hits.Count - 30)) }
        Write-Host ''
        Bar (T 'b_bflist' $who $hits.Count) 'DarkCyan'
        return
    }

    # the saved profile only
    if ($name) {
        if ($BFOWN -contains $key) { Fail (T 'f_bfown' $key); return }
        $have = Read-Settings $file
        if ($pidKeys -contains $key) {
            $typed = [ordered]@{}; foreach ($k in $pidKeys) { if ($have.Contains($k)) { $typed[$k] = $have[$k] } }
            if (-not $typed.Count) { Fail (T 'f_bfpid' $NAME); return }
            # the profile holds the D pair under one naming only (see Pid-For)
            $pair = ''; if ($key -match '^d_min_') { $pair = $key -replace 'min', 'max' } elseif ($key -match '^d_max_') { $pair = $key -replace 'max', 'min' }
            if ($pair -and $typed.Contains($pair)) { Fail (T 'f_bfdpair' $NAME $pair $key); return }
            $have = Pid-Wanted $typed (Stiff-Level $name)
        }
        elseif ($key -match '^thr_(mid|expo|hover)$') {
            $tc = Thr-Of $name ''; if ($tc) { $have = Thr-Plan $tc }
            if ($key -eq 'thr_hover' -and -not $have.Contains('thr_hover')) { Fail (T 'f_bfhover' $NAME); return }
        }
        $old = '-'; if ($null -ne $have[$key]) { $old = "$($have[$key])" }
        $val = Bf-Value $key $val $old; if ($val -eq $false) { return }
        if (Bf-Top $key $val $have) { return }
        Kv $key "$old -> $val"
        if ($key -match '^(vbat_sag_compensation|throttle_limit_)') { Warn (T 'w_bfpower') }
        Bf-Keep $name $key $val $have
        Note (T 'n_bfunchecked')
        Log "$name profile bfset $key=$val"
        Write-Host ''
        Bar (T 'b_ptuned' $NAME (Took $clock)) 'Green'
        return
    }

    # the bound drone, and its type
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $type = Name-For $id; if (-not $type) { return }
    $NAME = $type.ToUpper()
    Kv (T 'kv_drone') "$NAME $id"
    if ($null -eq $d.vals[$key]) { Fail (T 'f_bfabsent' $key); return }
    if ($key -match '^thr_(mid|expo|hover)$' -and (Thr-Refused $id)) { return }
    if ($key -match '^(roll|pitch|yaw)_(rc_rate|srate|expo)$' -and "$($d.vals['rates_type'])" -ne 'ACTUAL') { Fail (T 'f_notactual' $d.vals['rates_type']); return }
    $val = Bf-Value $key $val $d.vals[$key]; if ($val -eq $false) { return }
    if (Bf-Top $key $val $d.vals) { return }
    Kv $key "$($d.vals[$key]) -> $val"
    if ($key -match '^(vbat_sag_compensation|throttle_limit_)') { Warn (T 'w_bfpower') }
    if ($BFOWN -contains $key) { $pos = $d.vals["osd_${key}_pos"]; if ($null -ne $pos -and (([int]$pos) -band 0x3800) -eq 0) { Warn (T 'w_name_hidden') } }
    if ($pidKeys -contains $key) { [void](Pid-Base $d) }   # the record of how the drone arrived
    Orig-Add $d @($key)
    if (-not (Write-And-Verify $type $id ([ordered]@{ $key = $val }) @())) {
        Log "$type $id bfset $key=$val NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    if ($BFOWN -contains $key) { if ($key -eq 'craft_name') { $script:cur.craft = $val }; Ok (T 'ok_drone_only') } elseif ($script:droneOnly) { Own-Only "$type $id bfset" } else { Bf-Keep $type $key $val $d.vals }
    Log "$type $id bfset $key '$($d.vals[$key])' -> '$val'"
    Write-Host ''
    Bar (T 'b_done' "$NAME $id" (Took $clock)) 'Green'
}

# ---------------------------------------------------------------- motors, status, help
function Do-Motors([int]$secs = 1, [switch]$Quiet) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_motors')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    $script:requireId = $script:boundId   # bf.ps1 checks the id before anything spins
    try { if ($Quiet) { $sev = Motor-Quiet $secs } else { $sev = Motor-Check $secs } } finally { $script:requireId = $null }
    Log "motors only: $($script:motorLog)"
    Verdict $sev (T 'r_motors') (T 'good_motors') $clock
}

# What the bound drone's chip says about itself. Changes nothing.
function Do-Info {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_info')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readonly')
    $d = Read-Drone -Health
    if (-not $d.id) { Fail (T 'f_noread'); return }
    $name = Name-For $d.id; if (-not $name) { return }
    $who = "$($name.ToUpper()) $($d.id)"
    Kv (T 'kv_drone') $who
    Info-Rows $d
    Log "$who info"
    Write-Host ''
    Bar (T 'b_info' $who (Took $clock)) 'DarkCyan'
}

# The full check of the plugged-in drone: rates and health. Changes nothing.
function Do-Status {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_status')
    if (-not (Acquire)) { return }
    Step (T 's_readonly')
    $d = Read-Drone -Health
    if (-not $d.id) { Fail (T 'f_noread'); return }
    # free of the session: a look at whatever drone is on the cable, saying whether it is the bound one
    $who = $d.id; $bound = ($script:cur -and $script:cur.id -eq $d.id)
    if ($bound) { $who = "$($script:cur.name.ToUpper()) $($d.id)" }
    Kv (T 'kv_drone') $who
    if (-not $bound) { Note (T 'n_notbound') }
    if ("$($d.vals['rates_type'])" -eq 'ACTUAL') {
        foreach ($a in 'roll', 'pitch', 'yaw') { Kv (T 'kv_rates' (T "ax_$a").ToLower()) "$([int]$d.vals["${a}_rc_rate"] * 10) / $([int]$d.vals["${a}_srate"] * 10) $(T 'unit_dps')" }
    } else { Kv (T 'kv_ratefmt') "$($d.vals['rates_type'])" 'Yellow' }
    $sev = Health $d
    Log "$who status sev=$sev"
    Verdict $sev $who (T 'good_status') $clock
}

# ---------------------------------------------------------------- status -diff, restore
# What the tool can change on a drone, and so what is compared with how the drone arrived.
$trackKeys = @('rates_type') + @('roll', 'pitch', 'yaw' | ForEach-Object { "${_}_rc_rate"; "${_}_srate"; "${_}_expo" }) +
             'thr_mid', 'thr_hover', 'thr_expo', 'p_roll', 'i_roll', 'd_roll', 'd_min_roll', 'd_max_roll', 'p_pitch', 'i_pitch', 'd_pitch', 'd_min_pitch', 'd_max_pitch', 'p_yaw', 'i_yaw',
             'deadband', 'yaw_deadband', 'rc_smoothing_auto_factor', 'vbat_sag_compensation', 'feedforward_transition', 'feedforward_jitter_factor', 'feedforward_boost',
             'osd_stick_overlay_left_pos', 'osd_stick_overlay_right_pos', 'osd_stick_overlay_radio_mode', 'osd_ah_pos', 'craft_name'
# The values of a config listing, taken from its active PID profile and active rate profile
function Config-Values($lines) {
    $master = @{}; $prof = @{}; $rate = @{}; $sec = 'm'; $n = '0'; $actP = $null; $actR = $null; $restore = ''
    foreach ($l in $lines) {
        $l = "$l".Trim()
        if ($l -match '^# restore original (rate)?profile') { $restore = 'p'; if ($Matches[1]) { $restore = 'r' }; continue }
        if ($l -match '^profile (\d+)$') { if ($restore -eq 'p') { $actP = $Matches[1]; $restore = '' } else { $sec = 'p'; $n = $Matches[1]; if (-not $prof[$n]) { $prof[$n] = @{} } }; continue }
        if ($l -match '^rateprofile (\d+)$') { if ($restore -eq 'r') { $actR = $Matches[1]; $restore = '' } else { $sec = 'r'; $n = $Matches[1]; if (-not $rate[$n]) { $rate[$n] = @{} } }; continue }
        if ($l -match '^set (\w+) = (.*)$') {
            if ($sec -eq 'm') { $master[$Matches[1]] = $Matches[2].Trim() } elseif ($sec -eq 'p') { $prof[$n][$Matches[1]] = $Matches[2].Trim() } else { $rate[$n][$Matches[1]] = $Matches[2].Trim() }
        }
    }
    if ($null -eq $actP) { $actP = @($prof.Keys | Sort-Object)[0] }
    if ($null -eq $actR) { $actR = @($rate.Keys | Sort-Object)[0] }
    $vals = @{}
    foreach ($k in $master.Keys) { $vals[$k] = $master[$k] }
    if ($actP -and $prof[$actP]) { foreach ($k in $prof[$actP].Keys) { $vals[$k] = $prof[$actP][$k] } }
    if ($actR -and $rate[$actR]) { foreach ($k in $rate[$actR].Keys) { $vals[$k] = $rate[$actR][$k] } }
    return $vals
}
# How the drone arrived: quads\orig_<id>.txt, written at its first bind from the full reading.
# A drone bound by an older version has only its saved "before" listing, which leaves out values
# that were at firmware default; those stay unknown and are neither compared nor restored.
function Save-Orig($d) {
    $file = Join-Path $quads "orig_$($d.id).txt"
    if (Test-Path $file) { return }
    $h = [ordered]@{}; foreach ($k in $trackKeys) { if ($null -ne $d.vals[$k]) { $h[$k] = $d.vals[$k] } }
    Write-Settings $file $h @('# What this drone held when it was first bound')
}
# A setting outside the tracked ones (bfset, or a bfset line in the profile) joins that record just
# before it is first written, so status -diff shows it and restore puts it back.
function Orig-Add($d, $keys) {
    $h = Orig-Values $d.id; if ($null -eq $h) { return }
    $new = @($keys | Where-Object { $trackKeys -notcontains $_ -and -not $h.Contains($_) -and $null -ne $d.vals[$_] })
    if (-not $new.Count) { return }
    foreach ($k in $new) { $h[$k] = $d.vals[$k] }
    Write-Settings (Join-Path $quads "orig_$($d.id).txt") $h @('# What this drone held when it was first bound')
}
function Orig-Values([string]$id) {
    $file = Join-Path $quads "orig_$id.txt"
    $before = @(Get-ChildItem $quads -Filter "*_${id}_before.txt" | Sort-Object LastWriteTime | Select-Object -First 1)
    $v = @{}; if ($before.Count) { $v = Config-Values (Get-Content $before[0].FullName -Encoding UTF8) }
    if (Test-Path $file) { $h = Read-Settings $file }
    elseif ($before.Count) { $h = [ordered]@{}; foreach ($k in $trackKeys) { if ($null -ne $v[$k]) { $h[$k] = $v[$k] } } }
    else { return $null }
    # a record made before this tool knew thr_hover: the first listing has it, unless it was at the
    # firmware's default, 50
    if ((Thr-Newer $id) -and -not $h.Contains('thr_hover')) { $h['thr_hover'] = $(if ($null -ne $v['thr_hover']) { $v['thr_hover'] } else { '50' }) }
    # the same for d_max_roll and d_max_pitch, 40 and 46 by default. A record under the older names is
    # not from this firmware: roll and pitch PID then stay unknown, neither compared nor restored
    if ((Thr-Newer $id) -and $before.Count -and -not $h.Contains('d_min_roll')) {
        foreach ($m in @(@('d_max_roll', '40'), @('d_max_pitch', '46'))) { if (-not $h.Contains($m[0])) { $h[$m[0]] = $(if ($null -ne $v[$m[0]]) { $v[$m[0]] } else { $m[1] }) } }
    }
    return $h
}
# The rows of the comparison: a label, the settings behind it, and how to show their values
function Diff-Rows([bool]$hover, [bool]$dmax) {
    $rows = @()
    $dps = (T 'unit_dps')
    $vis = { param($v) if ((([int]$v) -band 0x3800) -ne 0) { (T 'w_on').ToLower() } else { (T 'w_off').ToLower() } }
    foreach ($a in 'roll', 'pitch', 'yaw') {
        $label = (T "ax_$a").ToLower()
        $rows += @{ label = (T 'kv_rates' $label); keys = @("${a}_rc_rate", "${a}_srate"); show = { param($h, $k) "$([int]$h[$k[0]] * 10) / $([int]$h[$k[1]] * 10) $dps" }.GetNewClosure() }
        $rows += @{ label = (T 'ed_expo' $label); keys = @("${a}_expo"); show = { param($h, $k) "$($h[$k[0]])" } }
    }
    $tk = @('thr_mid', 'thr_expo'); if ($hover) { $tk = @('thr_mid', 'thr_hover', 'thr_expo') }
    $rows += @{ label = (T 'kv_thr'); keys = $tk; show = { param($h, $k) (($k | ForEach-Object { $h[$_] }) -join ' / ') }; kind = 'thr' }
    $lbl = 'df_pid4'; $pair = 'd_min'; if ($dmax) { $lbl = 'df_pidmax'; $pair = 'd_max' }
    foreach ($a in 'roll', 'pitch') { $rows += @{ label = (T $lbl (T "ax_$a").ToLower()); keys = @("p_$a", "i_$a", "d_$a", "${pair}_$a"); show = { param($h, $k) (($k | ForEach-Object { $h[$_] }) -join ' / ') }; kind = 'pid' } }
    $rows += @{ label = (T 'df_pid2' (T 'ax_yaw').ToLower()); keys = @('p_yaw', 'i_yaw'); show = { param($h, $k) "$($h[$k[0]]) / $($h[$k[1]])" } }
    $rows += @{ label = (T 'df_deadband'); keys = @('deadband', 'yaw_deadband'); show = { param($h, $k) "$($h[$k[0]]) / $($h[$k[1]])" } }
    $rows += @{ label = (T 'df_smooth'); keys = @('rc_smoothing_auto_factor'); show = { param($h, $k) "$($h[$k[0]])" } }
    $rows += @{ label = (T 'df_sag'); keys = @('vbat_sag_compensation'); show = { param($h, $k) "$($h[$k[0]]) %" } }
    $rows += @{ label = (T 'df_ff'); keys = @('feedforward_transition', 'feedforward_jitter_factor', 'feedforward_boost'); show = { param($h, $k) (($k | ForEach-Object { $h[$_] }) -join ' / ') } }
    $rows += @{ label = (T 'kv_sticks'); keys = @('osd_stick_overlay_left_pos'); show = { param($h, $k) & $vis $h[$k[0]] }.GetNewClosure() }
    $rows += @{ label = (T 'kv_horizon'); keys = @('osd_ah_pos'); show = { param($h, $k) & $vis $h[$k[0]] }.GetNewClosure() }
    $rows += @{ label = (T 'kv_osdname'); keys = @('craft_name'); show = { param($h, $k) "$($h[$k[0]])" } }
    return $rows
}
# Settings written with bfset have no label of their own: one row each, under Betaflight's name
function Raw-Rows($h) {
    return @($h.Keys | Where-Object { $trackKeys -notcontains $_ } | ForEach-Object { @{ label = $_; keys = @($_); show = { param($v, $k) "$($v[$k[0]])" } } })
}
# In words, where the change is a whole number of the tool's own steps: "2 x softer"
function Diff-Steps($row, $orig, $now) {
    if ($row.kind -eq 'thr' -and $row.keys.Count -eq 2 -and $null -ne $orig['thr_mid'] -and $null -ne $now['thr_mid']) {
        # walk the tool's own steps from the arrival curve; a match within 10 steps is said in words
        $to = "$($now['thr_mid'])/$($now['thr_expo'])"
        foreach ($dir in 1, -1) {
            $m = [int]$orig['thr_mid']; $e = [int]$orig['thr_expo']
            for ($n = 1; $n -le 10; $n++) {
                $nm, $ne = Thr-Next $m $e $dir 1
                if ($nm -eq $m -and $ne -eq $e) { break }
                $m = $nm; $e = $ne
                if ("$m/$e" -eq $to) {
                    $word = (T 'w_softer'); if ($dir -lt 0) { $word = (T 'w_stiffer') }
                    return (T 'df_times' $n $word.ToLower())
                }
            }
        }
    }
    if ($row.kind -eq 'pid') {
        $base = [ordered]@{}; foreach ($k in $row.keys) { $base[$k] = $orig[$k] }
        foreach ($lvl in -2, -1, 1, 2, 3) {
            $w = Pid-Wanted $base $lvl
            if (-not @($row.keys | Where-Object { "$($w[$_])" -ne "$($now[$_])" }).Count) {
                $word = (T 'w_stiffer'); if ($lvl -lt 0) { $word = (T 'w_softer') }
                return (T 'df_times' ([Math]::Abs($lvl)) $word.ToLower())
            }
        }
    }
    return ''
}
# Compares the drone with how it arrived. Returns the rows with .old, .new and .changed filled in.
function Diff-Compare($d, $orig) {
    $rows = @(Diff-Rows ($null -ne $d.vals['thr_hover']) ($null -ne $d.vals['d_max_roll'])) + @(Raw-Rows $orig)
    foreach ($r in $rows) {
        $known = -not @($r.keys | Where-Object { $null -eq $orig[$_] -or $null -eq $d.vals[$_] }).Count
        $r.known = $known; $r.changed = $false
        if (-not $known) { continue }
        $r.old = & $r.show $orig $r.keys; $r.new = & $r.show $d.vals $r.keys
        $r.changed = [bool]@($r.keys | Where-Object { "$($orig[$_])" -ne "$($d.vals[$_])" }).Count
        if ($r.changed) { $r.steps = Diff-Steps $r $orig $d.vals }
    }
    return $rows
}
# One row: an unchanged value dim; a changed one marked in front, old -> new, the new value lit
function Diff-Line($r) {
    Close-Pending
    if (-not $r.changed) {
        $dots = $WIDTH - $IND.Length - $r.label.Length - $r.new.Length - 2; if ($dots -lt 2) { $dots = 2 }
        Write-Host "$IND$($r.label) " -ForegroundColor DarkGray -NoNewline
        Write-Host ('.' * $dots) -ForegroundColor DarkGray -NoNewline
        Write-Host " $($r.new)" -ForegroundColor Gray
        return
    }
    $tail = ''; if ($r.steps) { $tail = "  $($r.steps)" }
    $dots = $WIDTH - $IND.Length - $r.label.Length - $r.old.Length - $r.new.Length - $tail.Length - 8; if ($dots -lt 2) { $dots = 2 }
    Write-Host '  => ' -ForegroundColor Yellow -NoNewline   # not >>, which is how a step line starts
    Write-Host "$($r.label) " -ForegroundColor White -NoNewline
    Write-Host ('.' * $dots) -ForegroundColor DarkGray -NoNewline
    Write-Host " $($r.old)" -ForegroundColor DarkGray -NoNewline
    Write-Host ' -> ' -ForegroundColor Yellow -NoNewline
    Write-Host " $($r.new) " -ForegroundColor Black -BackgroundColor Yellow -NoNewline
    Write-Host $tail -ForegroundColor Yellow
}
# status -p NAME [-diff]: what a saved profile holds, read from its file. No drone, no USB.
# With -diff it is set against the standard set: what was tuned away from it is marked.
function Do-Profile([string]$name, [bool]$diff) {
    if (-not $name) { $name = Last-Name }
    if (-not $name) { Fail (T 'f_which'); return }
    $NAME = $name.ToUpper()
    Rule (T 'r_profile' $NAME)
    $file = Join-Path $presets "$name.txt"
    if (-not (Test-Path $file)) { Fail (T 'f_nopreset' $NAME); return }
    $own = Read-Settings $file; $std = Read-Settings $stdFile
    $rows = @()
    foreach ($r in (@(Diff-Rows ($own.Contains('thr_hover')) ($own.Contains('d_max_roll'))) + @(Raw-Rows $own))) {
        if (@($r.keys | Where-Object { $null -eq $own[$_] }).Count) { continue }
        $r.new = & $r.show $own $r.keys; $r.old = '-'; $r.changed = $false
        if ($diff) {
            $inStd = -not @($r.keys | Where-Object { $null -eq $std[$_] }).Count
            if ($inStd) { $r.old = & $r.show $std $r.keys }
            $r.changed = (-not $inStd) -or [bool]@($r.keys | Where-Object { "$($std[$_])" -ne "$($own[$_])" }).Count
        }
        $rows += $r
    }
    # the choices kept as lines of their own: PID level, sticks, horizon, sound
    $level = Stiff-Level $name
    foreach ($m in @(@((T 'kv_level'), $(if ($level -ne 0) { Signed $level } else { '' })), @((T 'kv_sticks'), (Mark-Saved $name 'sticks')), @((T 'kv_horizon'), (Mark-Saved $name 'horizon')), @((T 'done_snd'), (Mark-Saved $name 'sound')), @((T 'kv_liftoff'), $(if (Mark-Saved $name 'liftoff') { (T 'v_power' (Mark-Saved $name 'liftoff')) } else { '' })))) {
        if (-not $m[1]) { continue }
        $val = $m[1]; if ($val -eq 'on') { $val = (T 'w_on').ToLower() } elseif ($val -eq 'off') { $val = (T 'w_off').ToLower() }
        $rows += @{ label = $m[0]; new = $val; old = '-'; changed = $diff; steps = '' }
    }
    foreach ($r in $rows) { Diff-Line $r }
    Write-Host ''
    $n = @($rows | Where-Object { $_.changed }).Count
    if ($diff -and $n) { Bar (T 'pf_diff_bar' $NAME $n $rows.Count) 'Yellow' } elseif ($diff) { Bar (T 'pf_same_bar' $NAME) 'Green' } else { Bar (T 'pf_bar' $NAME $rows.Count) 'DarkCyan' }
}
function Do-Diff {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_diff')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readonly')
    $d = Read-Drone
    if (-not $d.id) { Fail (T 'f_noread'); return }
    $name = Name-For $d.id; if (-not $name) { return }
    Thr-Band $name
    $who = "$($name.ToUpper()) $($d.id)"
    Kv (T 'kv_drone') $who
    $orig = Orig-Values $d.id
    if ($null -eq $orig) { Fail (T 'df_none'); return }
    $rows = @(Diff-Compare $d $orig | Where-Object { $_.known })
    foreach ($r in $rows) { Diff-Line $r }
    $n = @($rows | Where-Object { $_.changed }).Count
    Write-Host ''
    if ($n) { Bar (T 'df_bar' $who $n $rows.Count (Took $clock)) 'Yellow' } else { Bar (T 'df_same_bar' $who (Took $clock)) 'Green' }
}
# restore: write back what the drone held when it was first bound. The drone only; the profile
# is not touched.
function Do-Restore {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Rule (T 'r_restore')
    if (-not (Need-Bind)) { return }
    if (-not (Acquire)) { return }
    Step (T 's_readdrone')
    $d = Read-Drone
    $id = $d.id
    if (-not $id) { Fail (T 'f_noread'); return }
    $name = Name-For $id; if (-not $name) { return }
    $who = "$($name.ToUpper()) $id"
    Kv (T 'kv_drone') $who
    $orig = Orig-Values $id
    if ($null -eq $orig) { Fail (T 'df_none'); return }
    $rows = @(Diff-Compare $d $orig | Where-Object { $_.changed })
    if (-not $rows.Count) { Note (T 'n_restore_same'); return }
    $plan = [ordered]@{}
    foreach ($r in $rows) {
        Kv $r.label "$($r.new) -> $($r.old)" 'Yellow'
        foreach ($k in $r.keys) { if ("$($orig[$k])" -ne "$($d.vals[$k])") { $plan[$k] = $orig[$k] } }
    }
    if (-not (Ask (T 'q_apply'))) { Note (T 'n_nothing'); return }
    if (-not (Write-And-Verify $name $id $plan @())) {
        Log "$name $id restore NOT CONFIRMED"
        Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
    }
    Log "$name $id restore $(Pairs $plan)"
    Write-Host ''
    Bar (T 'b_restored' $who (Took $clock)) 'Green'
}
# ---------------------------------------------------------------- undo
# One step back: the last change made in this window, on the drone and in the profiles, returns to the
# exact values from before it (user, 2026-12-27). Nothing is worked out: throttle stiffer does not
# always lead back to where softer started. What it needs is noted while a command runs: the values
# it overwrote on the drone (Write-And-Verify) and the profiles as they were (Run-Unit).
$script:undo = $null                          # the last change: @{ typed; drone = @{ id; full; old; beeps }; files }
$script:wrote = $null; $script:kept = @{}     # the command now running: what it overwrote, and the profiles before it
# Every profile byte for byte, by file name
function Profile-Bytes {
    $h = @{}
    if (Test-Path $presets) { foreach ($f in [IO.Directory]::GetFiles($presets, '*.txt')) { $h[[IO.Path]::GetFileName($f)] = '=' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($f)) } }
    return $h
}
function Undo-Mark { $script:wrote = $null; $script:kept = Profile-Bytes }
# Runs one command, or one && group, and remembers it if it changed anything
function Run-Unit([string[]]$parts) {
    Undo-Mark
    if ($parts.Count -gt 1) { Run-Batch $parts } else { Dispatch-One $parts[0] }
    $now = Profile-Bytes; $files = @()
    foreach ($f in @(@($script:kept.Keys) + @($now.Keys) | Sort-Object -Unique)) {
        if ("$($script:kept[$f])" -cne "$($now[$f])") { $files += @{ file = $f; name = [IO.Path]::GetFileNameWithoutExtension($f).ToUpper(); old = "$($script:kept[$f])"; now = "$($now[$f])" } }
    }
    $drone = $null; if ($script:wrote -and $script:wrote.old.Count) { $drone = $script:wrote }
    if ($drone -or $files.Count) { $script:undo = @{ typed = $parts -join ' && '; drone = $drone; files = $files } }
}
# The settings in $keys, from what is there now to what was there before
function Undo-Rows($is, $was, $keys) {
    $left = @($keys)
    foreach ($r in (Diff-Rows ($null -ne $is['thr_hover']) ($null -ne $is['d_max_roll']))) {
        if (-not @($r.keys | Where-Object { $keys -contains $_ }).Count -or @($r.keys | Where-Object { $null -eq $is[$_] -or $null -eq $was[$_] }).Count) { continue }
        Kv $r.label "$(& $r.show $is $r.keys) -> $(& $r.show $was $r.keys)" 'Yellow'
        $left = @($left | Where-Object { $r.keys -notcontains $_ })
        if ($r.keys -contains 'osd_stick_overlay_left_pos') { $left = @($left | Where-Object { $_ -notlike 'osd_stick_overlay_*' }) }
    }
    foreach ($k in $left) { $a = $is[$k]; if ($null -eq $a) { $a = '-' }; $b = $was[$k]; if ($null -eq $b) { $b = '-' }; Kv $k "$a -> $b" 'Yellow' }
}
function Do-Undo {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $u = $script:undo
    if (-not $u) { Note (T 'n_noundo'); return }
    $typed = $u.typed; if ($typed.Length -gt 50) { $typed = $typed.Substring(0, 47) + '...' }
    Rule (T 'r_undo' $typed)
    try {
        # a profile that something else has changed since (another window, an editor) is not overwritten
        $now = Profile-Bytes
        foreach ($f in $u.files) { if ("$($now[$f.file])" -cne $f.now) { Fail (T 'f_undofile' $f.name); return } }
        $who = (@($u.files | ForEach-Object { $_.name }) -join ', ')
        if ($u.drone) {
            if (-not (Need-Bind)) { return }
            if ($u.drone.full -ne $script:boundId) { Fail (T 'f_undodrone' $u.drone.id); return }
            if (-not (Acquire)) { return }
            Step (T 's_readdrone')
            $d = Read-Drone
            $id = $d.id
            if (-not $id) { Fail (T 'f_noread'); return }
            $name = Name-For $id; if (-not $name) { return }
            $who = "$($name.ToUpper()) $id"
            Kv (T 'kv_drone') $who
            $plan = [ordered]@{}; $was = @{}; foreach ($k in $d.vals.Keys) { $was[$k] = $d.vals[$k] }
            foreach ($k in $u.drone.old.Keys) { if ("$($d.vals[$k])" -cne $u.drone.old[$k]) { $plan[$k] = $u.drone.old[$k]; $was[$k] = $u.drone.old[$k] } }
            if ($plan.Count) {
                Undo-Rows $d.vals $was @($plan.Keys)
                if (-not (Write-And-Verify $name $id $plan @())) {
                    Log "$name $id undo NOT CONFIRMED"
                    Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
                }
            }
            if ($u.drone.beeps) { Note (T 'n_undobeeps') }
        }
        foreach ($f in $u.files) {
            $file = Join-Path $presets $f.file; $is = Read-Settings $file; $level = Stiff-Level $f.name; $lift = Mark-Saved $f.name 'liftoff'
            if ($f.old) { [IO.File]::WriteAllBytes($file, [Convert]::FromBase64String($f.old.Substring(1))) } else { [IO.File]::Delete($file) }
            if (-not $u.drone -and $f.old -and $f.now) {   # nothing was shown for the drone: show it from the profile
                $was = Read-Settings $file
                Undo-Rows $is $was @(@($is.Keys) + @($was.Keys) | Select-Object -Unique | Where-Object { "$($is[$_])" -ne "$($was[$_])" })
                if ((Stiff-Level $f.name) -ne $level) { Kv (T 'kv_level') "$(Signed $level) -> $(Signed (Stiff-Level $f.name))" 'Yellow' }
                $back = Mark-Saved $f.name 'liftoff'; if ($back -ne $lift) { Kv (T 'kv_liftoff') "$(T 'v_power' $lift) -> $(if ($back) { T 'v_power' $back } else { '-' })" 'Yellow' }
            }
            if ($f.old) { Ok (T 'ok_undofile' $f.name) } else { Ok (T 'ok_undogone' $f.name) }
        }
        $script:undo = $null
        Log "$who undo: $($u.typed)"
        Write-Host ''
        Bar (T 'b_undone' $who (Took $clock)) 'Green'
    }
    finally { Undo-Mark }   # its own writes are not a change to take back
}
# Splits a text into lines of at most $max characters, at spaces.
function Wrap-Text([string]$s, [int]$max) {
    $out = @(); $cur = ''
    foreach ($word in ($s -split ' ')) {
        if ($cur -and ($cur.Length + 1 + $word.Length) -gt $max) { $out += $cur; $cur = $word } elseif ($cur) { $cur += " $word" } else { $cur = $word }
    }
    return , @($out + $cur)
}
function Help {
    Rule (T 'r_help')
    Write-Host ''
    # The column is as wide as the ordinary commands; a longer one (over 48) puts its words on
    # the next line. Words wrap at the window's edge and go on in their own column.
    $lens = @($script:STR['help'] | Where-Object { $_.Count -eq 2 } | ForEach-Object { $_[0].TrimEnd().Length })
    $wide = (@($lens | Where-Object { $_ -le 48 }) | Measure-Object -Maximum).Maximum + 3
    $screen = 100; try { if ([Console]::WindowWidth -gt 40) { $screen = [Console]::WindowWidth } } catch { }
    $room = [Math]::Max(24, $screen - 1 - $IND.Length - $wide)
    $gap = ' ' * ($IND.Length + $wide)
    foreach ($h in $script:STR['help']) {
        if ($h.Count -eq 0) { Write-Host ''; continue }
        if ($h.Count -eq 1) { Note $h[0]; continue }
        # the command word in cyan, its options in yellow, the brackets and slashes between them dim
        $c0 = $h[0].TrimEnd(); $long = $c0.Length -ge $wide
        $cmd = $c0; if (-not $long) { $cmd = $c0.PadRight($wide) }
        $cut = $cmd.IndexOf('['); if ($cut -lt 0) { $cut = $cmd.Length }
        Write-Host $IND -NoNewline; Write-Host $cmd.Substring(0, $cut) -ForegroundColor Cyan -NoNewline; foreach ($piece in [regex]::Split($cmd.Substring($cut), '([\[\]/])')) { $pc = 'Yellow'; if ($piece -match '^[\[\]/]$') { $pc = 'DarkGray' }; Write-Host $piece -ForegroundColor $pc -NoNewline }
        if ($long -and $h[1]) { Write-Host ''; Write-Host $gap -NoNewline }
        $parts = Wrap-Text $h[1] $room
        Write-Host $parts[0] -ForegroundColor Gray
        for ($i = 1; $i -lt $parts.Count; $i++) { Write-Host ($gap + $parts[$i]) -ForegroundColor Gray }
    }
}

# ---------------------------------------------------------------- dispatch
# A direction word said more than once is that many steps at once: "yaw more more" is two.
function Times([string]$text, [string]$key) { return [Math]::Max(1, [regex]::Matches($text, $script:STR[$key]).Count) }
# Option words after the dash (-m, -p, -ls) come from the language file's 'opt' table, so each
# language can have its own; without an entry the English word is the only one.
function Opt([string]$k) { $o = $script:STR['opt']; if ($o -and $o[$k]) { return "(?:$($o[$k]))" }; return "(?:$k)" }
function Opt-M([string]$text) { return $text -match ('(?i)(^|\s)-' + (Opt 'm') + '(\s|$)') }
# -drone: this drone only, the type's profile stays as it is. Taken out of the line before the line
# is read, so it may stand anywhere outside "quotes".
$script:droneOnly = $false
function Take-Own([string]$line) {
    $script:droneOnly = $false
    $found = @([regex]::Matches($line, '(?i)"[^"]*"?|\u00AB[^\u00BB]*\u00BB?|(?<own>(?<=^|\s)-' + (Opt 'drone') + '(?=\s|$))') | Where-Object { $_.Groups['own'].Success })
    [array]::Reverse($found)
    foreach ($m in $found) { $line = $line.Remove($m.Index, $m.Length); $script:droneOnly = $true }
    return $line
}
# ---------------------------------------------------------------- several commands on one line
#   a && b   settings only: the drone is read once, every change is worked out on that reading (each
#            command sees the ones before it), written and saved once, read back once. All or
#            nothing: if a command is refused, or the drone does not confirm, no profile changes. A
#            bind may stand in front.
#   a | b    one after the other, each with its own visit to the drone; stops at the first that
#            fails. An editor left with Esc changed nothing and the line goes on.
# && binds tighter:  bind X | set rates && yaw more | status. Neither sign counts inside "quotes".
# The signs are in the language file: another keyboard layout types others with the same keys.
function Split-Line([string]$line) {
    $stages = @(); $parts = @(); $part = ''
    foreach ($m in [regex]::Matches($line, '(?s)(?<text>"[^"]*"?|\u00AB[^\u00BB]*\u00BB?)|(?<and>' + $script:STR['rx_and'] + ')|(?<then>' + $script:STR['rx_then'] + ')|.')) {
        if ($m.Groups['and'].Success) { $parts += $part.Trim(); $part = '' }
        elseif ($m.Groups['then'].Success) { $parts += $part.Trim(); $part = ''; $stages += , @($parts); $parts = @() }
        else { $part += $m.Value }
    }
    $parts += $part.Trim(); $stages += , @($parts)
    return , $stages
}
# One && group. The profiles are worked on as a copy and put in place only after the drone has
# confirmed, so the order is the same as for one command: drone first, profile after.
function Run-Batch([string[]]$parts) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $realPresets = $presets; $realStd = $stdFile; $cur0 = $null; $seen0 = $null; $done = $false
    $work = Join-Path $env:TEMP "fpvprep_batch_$PID"
    # real: the one reading; sets, more: what is to be written; log: lines kept until it is confirmed
    $script:batch = @{ real = $null; sets = [ordered]@{}; more = @(); log = @(); flush = $false; plan = $false; n = 0; bound = $false }
    try {
        $first = 0
        if ((Kind-Of $parts[0]) -eq 'bind') {
            # not part of the all or nothing: the bind stays. Its reading is the group's one reading.
            Dispatch-One $parts[0]
            if ($script:bad -or -not $script:batch.bound) { $script:bad = $true; return }
            $first = 1
        }
        if (Test-Path $work) { [IO.Directory]::Delete($work, $true) }
        Copy-Item $realPresets $work -Recurse
        $script:presets = $work; $script:stdFile = Join-Path $work (Split-Path $realStd -Leaf)
        if ($script:cur) { $cur0 = $script:cur.Clone() }; $seen0 = $script:seenThr.Clone()
        Write-Host ''
        $script:batch.plan = $true
        for ($i = $first; $i -lt $parts.Count; $i++) {
            $script:batch.n = $i + 1 - $first
            Dispatch-One $parts[$i]
            if ($script:bad) { Note (T 'n_batchstop' $parts[$i]); return }
        }
        $script:batch.plan = $false
        if ($script:batch.sets.Count -or $script:batch.more.Count) {
            $script:batch.flush = $true
            if (-not (Write-And-Verify $script:batch.name $script:batch.id $script:batch.sets $script:batch.more)) {
                Log "$($script:batch.name) $($script:batch.id) NOT CONFIRMED: $($parts -join ' && ')"
                Note (T 'n_batchkeep')
                Write-Host ''; Bar (T 'b_problems') 'Yellow'; return
            }
        }
        $changed = @()
        foreach ($f in @(Get-ChildItem $work -Filter '*.txt' -File)) {
            $to = Join-Path $realPresets $f.Name
            if (-not (Test-Path $to) -or [IO.File]::ReadAllText($to) -cne [IO.File]::ReadAllText($f.FullName)) { Copy-Item $f.FullName $to -Force; $changed += $f.BaseName.ToUpper() }
        }
        $done = $true
        foreach ($l in $script:batch.log) { Log $l }
        if ($changed.Count) { Ok (T 'ok_remembered' ($changed -join ', ')) }
        $who = $changed -join ', '; if ($script:batch.id) { $who = "$($script:batch.name.ToUpper()) $($script:batch.id)" }
        Write-Host ''
        Bar (T 'b_done' $who (Took $clock)) 'Green'
    }
    catch { $script:batch.plan = $false; Fail (Local-Error $_.Exception.Message); Note (T 'n_batchkeep') }
    finally {
        $script:presets = $realPresets; $script:stdFile = $realStd
        if (-not $done -and $null -ne $seen0) { $script:cur = $cur0; $script:seenThr = $seen0 }
        $script:batch = $null
        if (Test-Path $work) { [IO.Directory]::Delete($work, $true) }
        Close-Pending; Write-Host ''
    }
}
function Dispatch([string]$line) {
    $stages = Split-Line $line
    if ($stages.Count -eq 1 -and $stages[0].Count -eq 1) { Run-Unit @($line); return }
    # the whole line is checked before any of it runs
    $why = ''
    foreach ($st in $stages) {
        for ($i = 0; $i -lt $st.Count -and -not $why; $i++) {
            $k = Kind-Of $st[$i]
            if ($k -eq 'empty') { $why = T 'f_lineempty' }
            elseif ($k -eq 'unknown') { $why = T 'f_lineunknown' $st[$i] }
            elseif ($k -eq 'bad') { $why = T 'f_linebad' $st[$i] }
            elseif ($k -eq 'exit') { $why = T 'f_lineexit' $st[$i] }
            elseif ($st.Count -gt 1 -and $k -ne 'set' -and -not ($k -eq 'bind' -and $i -eq 0)) { $why = T 'f_lineand' $st[$i] }
        }
    }
    if ($why) { Fail $why; Note (T 'n_linenot'); Write-Host ''; return }
    $script:settle = $false; $rest = @($stages | ForEach-Object { $_ -join ' && ' })
    for ($s = 0; $s -lt $stages.Count; $s++) {
        $script:bad = $false; $script:talked = $false
        Run-Unit $stages[$s]
        if ($script:bad) {
            if ($s -lt $stages.Count - 1) { Note (T 'n_linestop' ($rest[($s + 1)..($stages.Count - 1)] -join ' | ')); Write-Host '' }
            break
        }
        if ($script:talked) { $script:settle = $true }
    }
    $script:settle = $false
}
# What a typed command means. Every branch says its kind and what it does; Kind-Of asks only for the
# kind, Dispatch-One does it, so the two cannot disagree.
#   set      writes settings, to the drone, a profile or both: may share a visit (&&)
#   bind     a bind that reads the drone;   edit  a full-screen editor
#   other    reads, spins the motors, removes, restores, undoes
#   bad      a known command that is not complete;   unknown
# -OneDrone marks the commands that know -drone; with any other one it is refused, not ignored.
function Go([string]$kind, [scriptblock]$do, [switch]$OneDrone) {
    if ($script:droneOnly -and -not $OneDrone -and $kind -notin 'bad', 'unknown') { $kind = 'bad'; $do = { Usage (T 'n_dwhat') } }
    if ($script:asking) { $script:kind = $kind } else { & $do }
}
function Route([string]$line, [string]$low) {
    # an empty screen with the prompt on its first line, as cls does; the bound drone stays bound
    if ($low -match $script:STR['rx_clear']) { Go 'other' { if ($fancy) { Clear-Host } }; return }
    if ($low -match $script:STR['rx_bind']) {
        $rest = $line.Trim().Substring($Matches[0].Length)
        $im = [regex]::Match($rest, '(?i)(^|\s)-' + (Opt 'info') + '(?=\s|$)'); $inf = $im.Success
        if ($inf) { $rest = $rest.Remove($im.Index, $im.Length) }
        if ($rest -match ('(?i)^\s*-' + (Opt 'ls') + '\s*$')) { Go 'other' { Do-BindList -Info:$inf } }
        elseif (($nm = [regex]::Match($rest, '(?i)(^|\s)-' + (Opt 'n') + '(?=\s|$)')).Success) { Go 'bind' { Do-Bind $rest.Remove($nm.Index, $nm.Length) -New -Info:$inf } }
        else { Go 'bind' { Do-Bind $rest -Info:$inf } }
    }
    elseif ($low -match $script:STR['rx_bfset']) {
        $rest = $line.Trim().Substring($Matches[0].Length)
        if ($rest -match '=\s*\S') { Go 'set' { Do-Bfset $rest } -OneDrone:($rest -notmatch ('(?i)\s-' + (Opt 'p') + '\s')) } else { Go 'other' { Do-Bfset $rest } }   # only looks a name up
    }
    elseif ($low -match $script:STR['rx_fix']) {
        $rest = $line.Trim().Substring($Matches[0].Length)
        # "set roll_srate = 30" is a Betaflight line, not set rates
        if ($rest -match '^\s*\w+\s*=') { Go 'bad' { Usage (T 'n_usebfset' $rest.Trim()) } }
        elseif ($rest -match ('(?i)^\s*-' + (Opt 'p') + '\s+("([^"]+)"|(\S+))\s*(.*)$')) { Go 'set' { Do-ProfileTune "$($Matches[2])$($Matches[3])" $Matches[4] } }
        elseif ($rest.ToLower() -match $script:STR['rx_liftoff']) { Go 'set' { Do-Liftoff $rest.Substring($Matches[0].Length) } }
        elseif ($rest.ToLower() -match $script:STR['rx_name']) { Go 'set' { Do-Name $rest.Substring($Matches[0].Length) } -OneDrone }
        elseif ($rest.ToLower() -match $script:STR['rx_sticks']) { Go 'set' { Do-Sticks $rest.ToLower().Substring($Matches[0].Length) } -OneDrone }
        elseif ($rest.ToLower() -match $script:STR['rx_ctl'] -and (Opt-M $rest)) { Go 'edit' { Do-Edit } -OneDrone }
        elseif ($rest.ToLower() -match $script:STR['rx_setthr'] -and (Opt-M $rest)) { Go 'edit' { Do-ThrEdit } -OneDrone }
        elseif ($rest.ToLower() -match $script:STR['rx_horizon']) { Go 'set' { Do-Horizon $rest.ToLower().Substring($Matches[0].Length) } -OneDrone }
        elseif ($rest.ToLower() -match "$($script:STR['rx_ctl'])|$($script:STR['rx_setthr'])") { Go 'set' { Do-Fix $rest } -OneDrone }
        else { Go 'bad' { Do-Fix $rest } }
    }
    elseif ($low -notmatch $script:STR['rx_status'] -and $low -notmatch $script:STR['rx_remove'] -and ($pm = [regex]::Match($line, '(?i)(^|\s)-' + (Opt 'p') + '\s+("([^"]+)"|([^-\s]\S*))')).Success) {
        # tuning words with -p NAME anywhere ("yaw more -p NAME"): the saved profile, as set -p NAME
        Go 'set' { Do-ProfileTune "$($pm.Groups[3].Value)$($pm.Groups[4].Value)" $line.Remove($pm.Index, $pm.Length).Trim() }
    }
    elseif ($low -match $script:STR['rx_fix_short']) { Go 'set' { Do-Fix $line } -OneDrone }   # the bare word, without "set"
    elseif ($low -match $script:STR['rx_pid']) {
        # checked before the axis words, so "pid softer" is never read as an axis command
        $rest = $low.Substring($Matches[0].Length)
        if (Opt-M $rest) { Go 'edit' { Do-PidEdit } -OneDrone }
        elseif ($rest -match $script:STR['rx_stiffer']) { Go 'set' { Do-Stiff (Times $rest 'rx_stiffer') } -OneDrone }
        elseif ($rest -match $script:STR['rx_softer']) { Go 'set' { Do-Stiff (-(Times $rest 'rx_softer')) } -OneDrone }
        else { Go 'bad' { Usage (T 'n_pidwhat') } }
    }
    elseif ($low -match $script:STR['rx_thr']) {
        # its own words too, and also ahead of the axis words
        $rest = $low.Substring($Matches[0].Length)
        if (Opt-M $rest) { Go 'edit' { Do-ThrEdit } -OneDrone }
        elseif ($rest -match $script:STR['rx_thr_softer']) { Go 'set' { Do-Throttle 1 (Times $rest 'rx_thr_softer') } -OneDrone }
        elseif ($rest -match $script:STR['rx_thr_sharper']) { Go 'set' { Do-Throttle -1 (Times $rest 'rx_thr_sharper') } -OneDrone }
        else { Go 'bad' { Usage (T 'n_thrwhat') } }
    }
    elseif ($low -match $script:STR['rx_help']) { Go 'other' { Help } }
    elseif ($low -match $script:STR['rx_info']) { Go 'other' { Do-Info } }
    elseif ($low -match $script:STR['rx_status']) {
        # -p NAME: a saved profile, no drone needed. The name keeps the letters as typed.
        if ($line -match ('(?i)(^|\s)-' + (Opt 'p') + '(\s+("([^"]+)"|([^-\s]\S*)))?(\s|$)')) { $of = "$($Matches[4])$($Matches[5])"; Go 'other' { Do-Profile $of ([bool]($low -match $script:STR['rx_diff'])) } }
        elseif ($low -match $script:STR['rx_diff']) { Go 'other' { Do-Diff } } else { Go 'other' { Do-Status } }
    }
    elseif ($low -match $script:STR['rx_restore']) { Go 'other' { Do-Restore } }
    elseif ($low -match $script:STR['rx_undo']) { Go 'other' { Do-Undo } }
    elseif ($low -match $script:STR['rx_remove']) {
        $rest = $line.Trim().Substring($Matches[0].Length)
        # rm NAME (the older rm -p NAME still works)
        if ($rest -match ('(?i)^\s*(-' + (Opt 'p') + '\s+)?("([^"]+)"|([^-\s]\S*))\s*$')) { Go 'other' { Do-RemoveProfile "$($Matches[3])$($Matches[4])" } } else { Go 'bad' { Usage (T 'n_removewhat') } }
    }
    else {
        $axes = @()
        foreach ($a in 'yaw', 'pitch', 'roll') { if ($low -match $script:STR["rx_$a"]) { $axes += $a } }
        $dir = 0; $times = 1
        if ($low -match $script:STR['rx_more']) { $dir = 1; $times = Times $low 'rx_more' } elseif ($low -match $script:STR['rx_less']) { $dir = -1; $times = Times $low 'rx_less' }

        if ($axes.Count -and (Opt-M $low)) { Go 'edit' { Do-Edit $axes } -OneDrone }
        elseif ($axes.Count -and $dir) { Go 'set' { Do-Tune $axes $dir $times } -OneDrone }

        elseif ($low -match $script:STR['rx_motor']) {
            $q = $low -match ('(?i)(^|\s)-' + (Opt 'q') + '(\s|$)')
            $s = 1; if ($q) { $s = 2 }; if ($low -match '(\d+)') { $s = [int]$Matches[1] }
            Go 'other' { Do-Motors $s -Quiet:$q }
        }
        else { Go 'unknown' { Fail (T 'f_unknowncmd') } }
    }
}
function Kind-Of([string]$line) {
    $line = Take-Own $line
    $low = $line.ToLower().Trim()
    if (-not $low) { return 'empty' }
    if ($low -match $script:STR['rx_exit']) { return 'exit' }
    $script:asking = $true; $script:kind = ''
    try { Route $line $low } finally { $script:asking = $false }
    return $script:kind
}
function Dispatch-One([string]$line) {
    $line = Take-Own $line
    $low = $line.ToLower().Trim()
    try {
        if (-not $low) { return }
        Route $line $low
        if ($low -match $script:STR['rx_clear']) { return }   # the prompt goes on the first line
    } catch { Fail (Local-Error $_.Exception.Message) }
    Close-Pending
    if (-not (Planning)) { Write-Host '' }
}

# ---------------------------------------------------------------- start
function Banner {
    $build = (Get-Item (Join-Path $root 'fpv.ps1')).LastWriteTime.ToString('yyyyMMdd')   # {0} in the banner text, {1} is $VERSION
    Write-Host ''
    foreach ($b in $script:STR['banner']) {
        for ($i = 0; $i -lt $b.Count; $i += 2) {
            Write-Host ($b[$i] -f $build, $VERSION) -ForegroundColor $b[$i + 1] -NoNewline:($i + 2 -lt $b.Count)
        }
    }
    Write-Host ('  ' + ('-' * $WIDTH)) -ForegroundColor DarkGray
    Write-Host ''
}

if ($NoMain) { return }
if ($Run) { foreach ($l in ($Run -split '\s*;;\s*')) { Dispatch $l }; return }

Clear-Host
Banner
$rows = @(, @((T 'kv_saved'), ((Get-ChildItem $presets -Filter '*.txt' | ForEach-Object { if ($_.BaseName -eq '_default') { T 'preset_std' } else { $_.BaseName } }) -join ', ')))
if (Last-Name) { $rows += , @((T 'kv_last'), (Last-Name)) }
foreach ($row in $rows) { Kv $row[0] $row[1]; if ($fancy) { Start-Sleep -Milliseconds 60 } }
Write-Host ''
Write-Host "$IND$(T 'warn_bf')" -ForegroundColor Yellow
Note (T 'note_help')
Write-Host ''
while ($true) {
    Write-Host '  FPV' -ForegroundColor Cyan -NoNewline
    Write-Host ':\> ' -ForegroundColor Green -NoNewline
    $line = $Host.UI.ReadLine()
    if ($null -eq $line -or $line.Trim() -match $script:STR['rx_exit']) { break }
    Dispatch $line
}
