# Offline test of fpv.ps1 against a simulated flight controller.
#   powershell -ExecutionPolicy Bypass -File tests\sim.ps1 [-Lang en] [-Show]
# No USB and no real data: bf.ps1 is replaced by the pretend flight controller in simfc.ps1,
# and presets\ and quads\ live in a temporary folder.
param([string]$Lang = 'en', [switch]$Show)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$data = Join-Path $env:TEMP "fpvprep_sim_$PID"
New-Item -ItemType Directory -Force (Join-Path $data 'presets') | Out-Null
Set-Content (Join-Path $data 'presets\SIM.txt') -Encoding utf8 -Value @(
    "# Saved settings for 'SIM'.",
    'set roll_rc_rate = 5', 'set roll_srate = 25', 'set roll_expo = 45',
    'set pitch_rc_rate = 5', 'set pitch_srate = 25', 'set pitch_expo = 45',
    'set yaw_rc_rate = 9', 'set yaw_srate = 30', 'set yaw_expo = 20',
    'set thr_expo = 25', 'set deadband = 3', 'set yaw_deadband = 3',
    'set rc_smoothing_auto_factor = 60', 'set f_roll = 40', 'set f_pitch = 40')

. (Join-Path $repo 'fpv.ps1') -Lang $Lang -DataRoot $data -NoMain
. (Join-Path $PSScriptRoot 'simfc.ps1')

# ---------------------------------------------------------------- stand-ins for the USB side
$script:sent = @(); $script:saves = 0; $script:runs = 0; $script:answers = @()
$script:swapTo = $null; $script:swapIn = 0   # the drone the cable moves to, after this many more sessions
$bfAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'bf.ps1'), [ref]$null, [ref]$null)
$rule = $bfAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Other-Drone' }, $true)
if ($rule) { Invoke-Expression $rule.Extent.Text }
function Wait-Port([int]$seconds = 15) { return $true }
function Busy([int]$ms) { }
function Run-BF([string[]]$commands, [bool]$save) {
    if ($script:swapTo) { if ($script:swapIn -le 0) { $script:fc = $script:swapTo; $script:swapTo = $null } else { $script:swapIn-- } }
    # bf.ps1's own id check (-RequireId), with its own rule: before anything is sent
    if ($script:requireId) { $no = Other-Drone $script:fc.id $script:requireId; if ($no) { throw $no } }
    $script:sent += $commands; $script:runs++
    $o = Fc-Session $commands $save ([bool]$script:atomic)
    if ($save -and -not ($script:atomic -and $o -match 'REJECTED')) { $script:saves++ }
    return $o }
function Read-Answer { $a = 'n'; if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1) }; Write-Host $a; return $a }

# Runs one console line and returns everything it printed as text
function Line([string]$text, [string[]]$answers = @()) {
    $script:answers = @($answers)
    $recs = & { Dispatch $text } 6>&1
    $sb = New-Object Text.StringBuilder
    foreach ($r in $recs) {
        if ($r -isnot [System.Management.Automation.InformationRecord]) { continue }
        [void]$sb.Append($r.MessageData.Message); if (-not $r.MessageData.NoNewLine) { [void]$sb.Append("`n") }
    }
    $t = $sb.ToString()
    if ($Show) { Write-Host $t }
    return $t
}
$script:pass = 0; $script:fail = 0
function Check([string]$what, [bool]$ok) {
    if ($ok) { $script:pass++; if ($Show) { Write-Host "  pass  $what" -ForegroundColor Green } }
    else { $script:fail++; Write-Host "  FAIL  $what" -ForegroundColor Red }
}
function Val([string]$k) { foreach ($sec in 'master', 'profile', 'rates') { if ($script:fc[$sec].Contains($k)) { return $script:fc[$sec][$k] } }; return $null }
function Has([string]$text, [string]$key) { return $text.Contains((T $key)) }
function Preset([string]$name) { return (Get-Content (Join-Path $data "presets\$name.txt") -Raw) }
# A command with its direction word said $n times: "yaw more" -> "yaw more more"
function Again([string]$cmd, [int]$n) { return $cmd + ((' ' + ($cmd -split ' ')[-1]) * ($n - 1)) }
$C = $script:STR['test_words']   # the command words of the language under test
$green = "$(T 'r_motors')  //  $(T 'good_motors')"

# ---------------------------------------------------------------- bind and status
$script:fc = New-FC

$o = Line $C.bind_none
Check 'bind with no name and no history asks which quad' (Has $o 'f_which')
$o = Line $C.unknown
Check 'an unknown line is reported, nothing is sent' ((Has $o 'f_unknowncmd') -and $script:sent.Count -eq 0)
$o = Line $C.status
Check 'status works before any bind' ($o.Contains('5150aaaa') -and $o.Contains((T 'chip_sensors')) -and $o.Contains("8S 4.23 $(T 'unit_v')") -and $o.Contains('4/4') -and $o.Contains((T 'good_status')))

$before = $script:saves
$o = Line "$($C.bind) SIM"
Check 'bind shows the drone and says bound' ($o.Contains('5150aaaa') -and $o.Contains('SIM20') -and $o.Contains('4.5.0') -and $o.Contains((T 'seen_no')) -and $o.Contains(((T 'b_bound') -f 'SIM 5150aaaa', '').Substring(0, 20)))
Check 'bind says nothing about saved settings' (-not $o.Contains((T 'preset_std')) -and -not ($o -match '\b15\b'))
Check 'bind does not run the health check' (-not (Has $o 'h_step'))
Check 'bind writes nothing to the drone' ($script:saves -eq $before -and (Val 'roll_srate') -eq '15')
$copy = Get-ChildItem (Join-Path $data 'quads') -Filter '*_SIM_5150aaaa_before.txt'
Check 'bind saves a config copy without the dump' ($copy.Count -eq 1 -and -not ((Get-Content $copy.FullName -Raw) -match 'thr_mid'))
Check 'bind remembers the quad name' ((Last-Name) -eq 'SIM')

$o = Line $C.status
Check 'status shows rates, the health check and a green verdict' ($o.Contains('70 / 150') -and (Has $o 'h_step') -and $o.Contains((T 'good_status')))
Check 'status shows nothing about throttle' (-not ($o -match '(?i)\bthr|throttle') -and -not $o.ToLower().Contains($C.thr_more.Split(' ')[0]))
Check 'status says nothing about saved settings' (-not $o.Contains((T 'preset_std')) -and -not ($o -match '\b15\b'))
Check 'no line carries a clock time' (-not ($o -match '\d\d:\d\d:\d\d'))

# ---------------------------------------------------------------- fix
$o = Line $C.fix_all
Check 'fix controls writes all 15 values' ((Val 'roll_srate') -eq '25' -and (Val 'yaw_srate') -eq '30' -and (Val 'thr_expo') -eq '25' -and (Val 'deadband') -eq '3' -and (Val 'f_pitch') -eq '40' -and (Val 'rc_smoothing_auto_factor') -eq '60')
Check 'fix controls confirms by reading back' ($o.Contains((T 'ok_confirmed' 15)) -and $o.Contains((T 'done_ctl')))
Check 'fix controls saves an after copy' (@(Get-ChildItem (Join-Path $data 'quads') -Filter '*_SIM_5150aaaa_after.txt').Count -eq 1)
$before = $script:saves
$o = Line $C.fix_all
Check 'fix controls always writes in full, even when the drone already has the values' ($script:saves -eq $before + 1 -and $o.Contains((T 'ok_confirmed' 15)))
$o = Line "$($C.bind) SIM"
Check 'a second bind does not overwrite the first copy of the drone' (@(Get-ChildItem (Join-Path $data 'quads') -Filter '*_5150aaaa_before.txt').Count -eq 1 -and (Get-Content $copy.FullName -Raw) -match 'set roll_srate = 15')
$o = Line $C.fix_short
Check 'the bare word works as set rates' ($o.Contains((T 'r_fix' (T 'w_ctl'))) -and $o.Contains((T 'ok_confirmed' 14)))
$was = Preset 'SIM'; $before = $script:sent.Count
$o = Line $C.old_snd; $o2 = Line $C.old_snd_short
Check 'set sound is gone: it says what set can do, and nothing is sent or saved' ((Has $o 'n_fixwhat') -and (Has $o2 'f_unknowncmd') -and $script:sent.Count -eq $before -and (Preset 'SIM') -eq $was -and $script:fc.beeps)
$o = Line $C.old_radio; Check 'radio is gone too' (Has $o 'f_unknowncmd')
$o = Line $C.fix_ctl
Check 'a type with no saved sound choice: set rates leaves the beeps alone' ($script:fc.beeps -and -not (Has $o 'ok_snd') -and -not (Has $o 'ok_snd_on'))
Set-Mark-Saved 'SIM' 'sound' 'on'; $o = Line $C.fix_ctl
Check 'a sound choice saved by an older version is still written: on' ($script:fc.beeps -and (Has $o 'ok_snd_on') -and $script:sent -contains 'beeper ALL')
Set-Mark-Saved 'SIM' 'sound' 'off'; $o = Line $C.fix_all
Check 'and off' (-not $script:fc.beeps -and (Has $o 'ok_snd'))
# a file of one drone's own values (made by hand, by its id) is written on top of the type's
New-Item -ItemType Directory -Force (Join-Path $data 'presets\drones') | Out-Null
Set-Content (Join-Path $data 'presets\drones\5150aaaa.txt') -Encoding utf8 -Value @('# this drone only', 'set thr_mid = 100', 'set thr_expo = 100')
$o = Line $C.fix_all
Check 'one drone''s own values are written on top of the type''s' ((Val 'thr_mid') -eq '100' -and (Val 'thr_expo') -eq '100' -and (Val 'roll_srate') -eq '25')
[IO.File]::Delete((Join-Path $data 'presets\drones\5150aaaa.txt'))
$script:fc.rates.thr_mid = '50'; $script:fc.rates.thr_expo = '25'
Check 'the standard set switches battery sag compensation off' ((Get-Content (Join-Path $repo 'presets\_default.txt') -Raw) -match '(?m)^set vbat_sag_compensation = 0\s*$')
$sc = Read-Settings (Join-Path $repo 'presets\_default.txt'); $st = Thr-Table ([int]$sc['thr_mid']) ([int]$sc['thr_expo'])
$ls = @(20..68 | Where-Object { $_ % 4 -eq 0 } | ForEach-Object { Thr-Stick $st (10 * $_) })
Check 'the standard start curve lifts off between 14 and 60 on the stick for lift-off powers of 20-68 %' ($ls.Count -eq 13 -and ($ls | Measure-Object -Minimum).Minimum -ge 13.5 -and ($ls | Measure-Object -Maximum).Maximum -le 60.5 -and $st[10] -eq 1000)

# ---------------------------------------------------------------- axis tuning
$o = Line $C.yaw_more @('y')
Check 'yaw more steps centre by 10 and full stick by 40' ((Val 'yaw_rc_rate') -eq '10' -and (Val 'yaw_srate') -eq '34' -and $o.Contains('90 -> 100') -and $o.Contains('300 -> 340'))
Check 'an axis change is applied and remembered without any question' ((Preset 'SIM') -match 'set yaw_srate = 34' -and -not ((Preset 'SIM') -match 'set yaw_srate = 30') -and -not $o.Contains((T 'yn')))
$o = Line $C.pr_less @('y')
Check 'pitch roll less: one step on both axes' ((Val 'roll_rc_rate') -eq '4' -and (Val 'pitch_rc_rate') -eq '4' -and (Val 'roll_srate') -eq '22' -and (Val 'pitch_srate') -eq '22')
$before = $script:saves
$o = Line $C.thr_more
Check 'throttle with no direction lists the two choices and writes nothing' ((Has $o 'n_thrwhat') -and $script:saves -eq $before -and (Val 'thr_expo') -eq '25')
$script:fc.rates.rates_type = 'BETAFLIGHT'
$before = $script:saves
$o = Line $C.yaw_more @('y')
Check 'axis tuning refuses rates that are not ACTUAL' ($script:saves -eq $before -and $o.Contains('BETAFLIGHT'))
$script:fc.rates.rates_type = 'ACTUAL'

# ---------------------------------------------------------------- pid stiffer / softer
$o = Line $C.bare_stiffer
Check 'the bare word is not a command' (Has $o 'f_unknowncmd')
$o = Line $C.pid
Check 'pid alone lists the two choices' (Has $o 'n_pidwhat')
$o = Line $C.pid_stiffer @('n')
Check 'pid stiffer shows old and new, the risk line, and asks' ($o.Contains('65 / 20 / 70 -> 72 / 22 / 77') -and $o.Contains('60 / 20 / 65 -> 66 / 22 / 72') -and (Has $o 'w_risky') -and (Val 'p_roll') -eq '65')
$o = Line $C.pid_stiffer @('y')
Check 'pid stiffer raises roll and pitch P, I, D by 10 %' ((Val 'p_roll') -eq '72' -and (Val 'i_roll') -eq '22' -and (Val 'd_roll') -eq '77' -and (Val 'd_min_roll') -eq '66' -and (Val 'p_pitch') -eq '66' -and (Val 'd_pitch') -eq '72')
Check 'the level is stored with the type' ((Preset 'SIM') -match '# stiffness: 1')
$o = Line $C.pid_stiffer @('y'); $o = Line $C.pid_stiffer @('y')
Check 'three steps are 30 % of the original, not compounded' ((Val 'p_roll') -eq '85' -and (Val 'd_roll') -eq '91' -and (Val 'p_pitch') -eq '78')
$before = $script:saves
$o = Line $C.pid_stiffer @('y')
Check 'a fourth step is refused at the limit' ($script:saves -eq $before -and (Val 'p_roll') -eq '85')
$o = Line $C.pid_softer @('y')
Check 'pid softer steps back down' ((Val 'p_roll') -eq '78' -and (Preset 'SIM') -match '# stiffness: 2')
Check 'yaw PID and feedforward are never touched' ((Val 'f_roll') -eq '40' -and -not ($script:sent -match '^set (p|i|d)_yaw'))

# ---------------------------------------------------------------- motors
$o = Line $C.motors
Check 'motors: four rows, healthy, green' ($o.Contains('1200') -and $o.Contains('1210') -and $o.Contains($green) -and -not $script:fc.running)
Check 'motors always sends the stop command' ($script:sent -contains 'motor 255 1000')
$script:fc.rpm = @(1200, 1195, 0, 1210)
$n0 = $script:sent.Count; $o = Line $C.motors_full
Check 'motors -3 runs for about three seconds: four speed readings, and says 3 s' (@($script:sent | Select-Object -Skip $n0 | Where-Object { $_ -eq 'dshot_telemetry_info' }).Count -eq 4 -and $o.Contains((T 'm_step' 3)))
Check 'a motor that does not turn is red: do not fly' ($o.Contains((T 'm_dead' 3)) -and $o.Contains(((T 'v_fail') -f (T 'r_motors'), '').Substring(0, 16)))
$script:fc.rpm = @(1200, 1195, 900, 1210)
$o = Line $C.motors
Check 'uneven motors are a remark' ($o.Contains(((T 'm_spread') -f 28).Substring(0, 12)) -and -not $o.Contains($green))
# quiet run: one motor at a time, slower than the normal run, which way each should turn
$script:fc.rpm = @(1200, 1195, 1188, 1210); $script:fc.escErr = @(0, 0, 0, 0)
$n0 = $script:sent.Count; $o = Line $C.motors_quiet
$qs = @($script:sent | Select-Object -Skip $n0)
Check 'motors -q starts each motor on its own, slower than the normal run, and never all at once' ((($qs | Where-Object { $_ -match '^motor [0-3] 1025$' }).Count -eq 4) -and -not ($qs -contains 'motor 255 1050') -and ($qs -contains 'motor 255 1000') -and -not $script:fc.running)
Check 'motors -q: two seconds each by default, three speed readings per motor' (@($qs | Where-Object { $_ -eq 'dshot_telemetry_info' }).Count -eq 12 -and $o.Contains((T 'm_qstep' 4 2)))
Check 'motors -q on a quad X with props in: 1 and 4 clockwise, 2 and 3 counter-clockwise' ($o -match ("(?m)" + [regex]::Escape((T 'm_row' 1)) + '\s+' + [regex]::Escape((T 'm_pos1'))  + '\s+' + [regex]::Escape((T 'm_cw')) + '\s') -and $o -match ("(?m)" + [regex]::Escape((T 'm_row' 2)) + '\s+' + [regex]::Escape((T 'm_pos2'))  + '\s+' + [regex]::Escape((T 'm_ccw')) + '\s') -and $o -match ("(?m)" + [regex]::Escape((T 'm_row' 4)) + '\s+' + [regex]::Escape((T 'm_pos4'))  + '\s+' + [regex]::Escape((T 'm_cw')) + '\s') -and $o.Contains($green))
$script:cur.yawrev = 'ON'
$o = Line $C.motors_quiet
Check 'motors -q with the motors reversed (props out): every direction flips' ($o -match ("(?m)" + [regex]::Escape((T 'm_row' 1)) + '\s+' + [regex]::Escape((T 'm_pos1'))  + '\s+' + [regex]::Escape((T 'm_ccw')) + '\s') -and $o -match ("(?m)" + [regex]::Escape((T 'm_row' 2)) + '\s+' + [regex]::Escape((T 'm_pos2'))  + '\s+' + [regex]::Escape((T 'm_cw')) + '\s'))
$script:cur.yawrev = 'OFF'
$script:fc.rpm = @(1200, 0, 1188, 1210)
$n0 = $script:sent.Count; $o = Line "$($C.motors_quiet) 1"
Check 'motors -q: a motor that does not start this slow is a remark, not red; seconds still count' ($o.Contains((T 'm_qdead' 2)) -and -not $o.Contains($green) -and -not $o.Contains(((T 'v_fail') -f (T 'r_motors'), '').Substring(0, 16)) -and @($script:sent | Select-Object -Skip $n0 | Where-Object { $_ -eq 'dshot_telemetry_info' }).Count -eq 4)
$script:fc.rpm = @(1200, 1195, 1188, 1210)
# an over/under octo (mixer OCTOX8): eight motors report; the smaller bottom layer turns faster
# than the top, so each layer of four is compared only with itself
$script:fc.rpm = @(1390, 1386, 1400, 1394, 1820, 1810, 1835, 1828); $script:fc.escErr = @(0, 0, 0, 0, 0, 0, 0, 0)
$o = Line $C.motors
Check 'eight motors: eight rows, two layers each even, green' (@([regex]::Matches($o, ((T 'm_row' 0) -replace '0', '\d'))).Count -eq 8 -and $o.Contains('1835') -and $o.Contains($green))
$script:fc.rpm = @(1390, 1386, 1400, 1394, 1820, 0, 1835, 1828)
$o = Line $C.motors
Check 'a motor of the second layer that does not turn is red' ($o.Contains((T 'm_dead' 6)) -and $o.Contains(((T 'v_fail') -f (T 'r_motors'), '').Substring(0, 16)))
$script:fc.rpm = @(1390, 1386, 1400, 1394, 1820, 1400, 1835, 1828)
$o = Line $C.motors
Check 'an uneven layer is named in the remark' ($o.Contains((T 'm_spread_grp' 5 8 0).Substring(0, 12)) -and -not $o.Contains((T 'm_spread_grp' 1 4 0).Substring(0, 12)) -and -not $o.Contains($green))
# the frame type comes from the drone at bind: an octo runs all eight one by one, numbers only
$script:fc.mixer = 'OCTOX8'
$o = Line "$($C.bind) SIM"
$n0 = $script:sent.Count; $o = Line $C.motors_quiet
Check 'motors -q on an octo: the bind read the frame, eight motors one by one, no directions guessed' ($script:cur.mixer -eq 'OCTOX8' -and @($script:sent | Select-Object -Skip $n0 | Where-Object { $_ -match '^motor [0-7] 1025$' }).Count -eq 8 -and -not $o.Contains((T 'm_ccw')) -and $o.Contains((T 'm_qstep' 8 2)))
$script:fc.mixer = $null
$o = Line "$($C.bind) SIM"
$o = Line $C.status
Check 'status counts every ESC at rest: 8/8' ($o.Contains('8/8'))
$script:fc.escErr = @(0, 0, 0, 0, 0, 0, 0, 0)
$script:fc.rpm = @(1200, 1195, 1188, 1210)

# ---------------------------------------------------------------- health check
$script:fc.volts = 2960; $script:fc.flags = 'RXLOSS CLI THROTTLE'; $script:fc.master.acc_calibration = '0,0,0,0'
$o = Line $C.status
Check 'status lists battery, accelerometer and arming remarks, but not a radio that is off' ($o.Contains((T 'h_batt_low' 8 '3.70')) -and -not (Has $o 'h_radio_off') -and (Has $o 'h_acc_uncal') -and $o.Contains((T 'arm_THROTTLE')))
Check 'remarks make the verdict yellow, not red' ($o.Contains(((T 'v_warn') -f 'SIM 5150aaaa', '').Substring(0, 24)))
$script:fc.volts = 3381; $script:fc.flags = 'ARMSWITCH CLI'; $script:fc.master.acc_calibration = '58,7,-6,1'
$o = Line $C.status
Check 'an arm switch left on is red' ((Has $o 'arm_ARMSWITCH') -and $o.Contains(((T 'v_fail') -f 'SIM 5150aaaa', '').Substring(0, 24)))
$script:fc.volts = 0; $script:fc.cells = 0; $script:fc.flags = 'RPMFILTER DSHOT_TELEM CLI'
$o = Line $C.status
Check 'no battery: said once, ESC flags not reported as faults' ((Has $o 'h_nobatt') -and -not $o.Contains((T 'arm_RPMFILTER')) -and -not $o.Contains('4/4'))
$script:fc.volts = 3381; $script:fc.cells = 8; $script:fc.flags = 'CLI'
$script:fc.escErr = @(0, 100, 0, 0)
$o = Line $C.status
Check 'a silent ESC at rest is a remark' ($o.Contains((T 'h_esc' 2)) -and $o.Contains(((T 'v_warn') -f 'SIM 5150aaaa', '').Substring(0, 24)))
$script:fc.escErr = @(0, 0, 0, 0)
$script:fc.gyro = 'NONE'
$o = Line $C.status
Check 'no gyro is red' ((Has $o 'h_nogyro') -and $o.Contains(((T 'v_fail') -f 'SIM 5150aaaa', '').Substring(0, 24)))
$script:fc.gyro = 'ICM42688P'

# ---------------------------------------------------------------- other drones and types
$script:fc = New-FC '77bb00112233445566778899'
$o = Line $C.bind_none
Check 'bind with no name uses the last quad type' ($o.Contains('77bb0011') -and $o.Contains('SIM'))
$o = Line $C.fix_all
Check 'the next drone gets the type''s rates and its stiffness level' ((Val 'roll_srate') -eq '22' -and (Val 'yaw_srate') -eq '34' -and (Val 'thr_expo') -eq '25' -and (Val 'p_roll') -eq '78' -and (Val 'd_pitch') -eq '78')

$script:fc = New-FC 'c0ffee001122334455667788' 'OTHER'
$o = Line "$($C.bind) SIM"
$o = Line $C.fix_all
Check 'a drone whose own name differs from its type is set without any question' ((Val 'roll_srate') -eq '22' -and -not $o.Contains((T 'yn')))

# set name: the name the drone shows on its OSD
$before = $script:saves
$o = Line "$($C.set_name) Bird_7"
Check 'set name writes the OSD name and confirms it' ((Val 'craft_name') -eq 'Bird_7' -and $o.Contains('OTHER -> Bird_7') -and $o.Contains((T 'ok_confirmed' 1)) -and $script:saves -eq $before + 1)
$o = Line "$($C.bind) SIM"
Check 'bind then shows the new name' ($o.Contains('Bird_7'))
$before = $script:saves
$o = Line "$($C.set_name) a_name_that_is_far_too_long"
Check 'a name over 16 characters is refused and nothing is written' ((Has $o 'f_badname') -and $script:saves -eq $before -and (Val 'craft_name') -eq 'Bird_7')
$o = Line "$($C.set_name) bad;name"
Check 'a name with other characters is refused' ((Has $o 'f_badname') -and $script:saves -eq $before)
$o = Line $C.set_name
Check 'set name with no name says how to use it' ((Has $o 'n_namewhat') -and $script:saves -eq $before)
$o = Line $C.old_fix
Check 'the old word for set still works' ($o.Contains((T 'r_fix' (T 'w_ctl'))) -and $o.Contains((T 'done_ctl')))
$script:fc = New-FC 'abcdef001122334455667788' 'NEWQ1'
$o = Line "$($C.bind) NEWQ"
$o = Line $C.fix_all
Check 'a new type: fix controls says so and writes nothing' ($o.Contains((T 'f_nopreset' 'NEWQ')) -and (Val 'roll_srate') -eq '15')
$o = Line $C.yaw_more @('y')
Check 'a new type: a confirmed change creates its saved settings' ((Test-Path (Join-Path $data 'presets\NEWQ.txt')) -and (Preset 'NEWQ') -match 'set yaw_srate = 19')
Add-Content (Join-Path $data 'presets\NEWQ.txt') 'set no_such_setting = 1'
$o = Line $C.fix_all
Check 'a line the drone rejects is reported, not hidden' ((Has $o 'f_rejected') -and (Has $o 'b_problems'))

# a type with no file of its own, once the standard set exists
Set-Content (Join-Path $data 'presets\_default.txt') -Encoding utf8 -Value @(
    '# standard set', 'set rates_type = ACTUAL', 'set roll_rc_rate = 5', 'set roll_srate = 25', 'set yaw_srate = 27',
    'set thr_mid = 43', 'set thr_expo = 40', 'set deadband = 4')
$script:fc = New-FC 'dddd00001111222233334444' 'ZED7'
$o = Line "$($C.bind) ZED"
$o = Line $C.fix_all
Check 'fix controls writes the standard set to it' ((Val 'roll_srate') -eq '25' -and (Val 'thr_mid') -eq '43' -and (Val 'thr_expo') -eq '40' -and (Val 'deadband') -eq '4')
$o = Line $C.yaw_more @('y')
Check 'a change for a new type starts its file from the standard set' ((Preset 'ZED') -match 'set thr_mid = 43' -and (Preset 'ZED') -match 'set yaw_srate = 31')
$script:fc = New-FC 'eeee00001111222233334444' 'ZED7'
$o = Line "$($C.bind) ZED"; $o = Line $C.fix_all
Check 'the next drone of that type gets the standard set plus the change' ((Val 'thr_mid') -eq '43' -and (Val 'yaw_srate') -eq '31' -and (Val 'roll_srate') -eq '25')

# a name may be typed in any case and any letters, without quotes
$script:fc = New-FC 'f00d00001111222233334444' 'ZED7'
$o = Line "$($C.bind) zed"
Check 'a lower-case name is accepted and finds the same type' ($o.Contains('f00d0000') -and $o.Contains('ZED') -and (Last-Name) -eq 'zed')
$o = Line "$($C.bind) $($C.odd_name)"
Check 'a lower-case name in the console language is accepted' ($o.Contains($C.odd_name.ToUpper()) -and (Last-Name) -eq $C.odd_name)
# a profile that names no throttle curve: set throttle gives its drones the standard start curve
Set-Content (Join-Path $data 'presets\THR.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-FC 'cccc11110000222233334444' 'THR20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'; $script:fc.otherThr = @('100', '100')
$o = Line "$($C.bind) THR"; $o = Line $C.fix_all
Check 'a profile with no curve of its own gets the standard start curve' ((Val 'thr_mid') -eq '43' -and (Val 'thr_expo') -eq '40' -and $o.Contains('100 / 100 -> 43 / 40') -and (Val 'roll_srate') -eq '25')
# a type whose saved settings name a throttle curve: every drone of the type gets that curve
Set-Content (Join-Path $data 'presets\CRV.txt') -Encoding utf8 -Value @('# with its own throttle curve', 'set roll_srate = 25', 'set thr_mid = 100', 'set thr_expo = 78')
$script:fc = New-FC 'dddd11110000222233334444' 'CRV20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'; $script:fc.otherThr = @('100', '100')
$o = Line "$($C.bind) CRV"; $o = Line $C.fix_all
Check 'a throttle curve named in a type''s settings is written' ((Val 'thr_mid') -eq '100' -and (Val 'thr_expo') -eq '78' -and (Val 'roll_srate') -eq '25')
$script:fc = New-FC 'eeee11110000222233334444' 'CRV20'
$script:fc.rates.thr_mid = '45'; $script:fc.rates.thr_expo = '40'; $script:fc.otherThr = @('100', '100')
$o = Line "$($C.bind) CRV"; $o = Line $C.fix_all
Check 'and it is what a drone with the old tool''s curve gets, not the builder''s' ((Val 'thr_mid') -eq '100' -and (Val 'thr_expo') -eq '78')

# ---------------------------------------------------------------- throttle softer / stiffer
# softer = smoother regular flight: less punch (the most power 10 % of stick adds between lift-off
# and cruise), with lift-off kept between 30 and 45 % of the stick. Both curve numbers may move.
# The firmware's own table is the yardstick, so that is checked first.
Check 'the throttle table is the firmware''s' (((Thr-Table 100 100) -join ' ') -eq '0 271 488 657 784 875 936 973 992 999 1000' -and ((Thr-Table 45 40) -join ' ') -eq '0 156 270 354 420 480 543 620 716 837 1000' -and ((Thr-Table 50 0) -join ' ') -eq '0 100 200 300 400 500 600 700 800 900 1000')
function Punch([int]$m, [int]$e) { return (Thr-Shape (Thr-Table $m $e))[0] }
function LiftAt([int]$m, [int]$e) { return (Thr-Stick (Thr-Table $m $e) $thrLift) }
function Curve { return "$(Val 'thr_mid')/$(Val 'thr_expo')" }
$o = Line $C.thr_softer
Check 'throttle softer picks a smoother curve, both numbers, and writes it with no question' ((Curve) -eq '97/55' -and $o.Contains('100 / 78 -> 97 / 55') -and -not $o.Contains((T 'yn')))
Check 'a full step less punch, lift-off moved up into 30..45 % of the stick' ((Punch 97 55) -le (Punch 100 78) - 10 -and (LiftAt 97 55) -ge 30 -and (LiftAt 97 55) -gt (LiftAt 100 78))
Check 'the new curve is in the type''s profile, both values' ((Preset 'CRV') -match 'set thr_expo = 55' -and (Preset 'CRV') -match 'set thr_mid = 97' -and -not ((Preset 'CRV') -match 'set thr_expo = 78'))
$o = Line $C.thr_sharper
Check 'throttle stiffer goes back the other way: more punch, lift-off lower' ((Curve) -eq '99/58' -and (Punch 99 58) -gt (Punch 97 55) -and (LiftAt 99 58) -lt (LiftAt 97 55) -and (Preset 'CRV') -match 'set thr_expo = 58')
$m1, $e1 = Thr-Next 99 58 1 1; $m2, $e2 = Thr-Next $m1 $e1 1 1
$o = Line (Again $C.thr_softer 2)
Check 'the word said twice is two steps at once' ((Curve) -eq "$m2/$e2" -and $o.Contains("99 / 58 -> $m2 / $e2"))
$o = Line (Again $C.thr_softer 10)
$lad = Thr-Ladder; $smooth = @($lad | Where-Object { $_[3] -ge 300 } | ForEach-Object { $_[2] } | Measure-Object -Minimum).Minimum
Check 'softer ends on a curve within half a step of the smoothest there is, lift-off in 30..45' ((Punch (Val 'thr_mid') (Val 'thr_expo')) -lt $smooth + 5 -and (LiftAt (Val 'thr_mid') (Val 'thr_expo')) -ge 30 -and (LiftAt (Val 'thr_mid') (Val 'thr_expo')) -le 45)
$before = $script:saves; $at = Curve; $o = Line $C.thr_softer
Check 'and then says so and writes nothing' ($script:saves -eq $before -and (Curve) -eq $at -and $o.Contains((T 'n_limit' (T 'kv_thr'))))
$m0, $e0 = $at -split '/'; $o = Line $C.thr_sharper
Check 'from the smoothest point stiffer goes back: more punch, lift-off not higher' ((Punch (Val 'thr_mid') (Val 'thr_expo')) -ge (Punch $m0 $e0) + 5 -and (LiftAt (Val 'thr_mid') (Val 'thr_expo')) -le (LiftAt $m0 $e0) + 1)
$script:fc = New-FC 'ffff11110000222233334444' 'CRV20'
Set-Content (Join-Path $data 'presets\CRV.txt') -Encoding utf8 -Value @('# with its own throttle curve', 'set roll_srate = 25', 'set thr_mid = 100', 'set thr_expo = 78')
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '60'; $script:fc.otherThr = @('100', '100')
$o = Line "$($C.bind) CRV"; $o = Line $C.thr_softer
Check 'the profile''s curve is the starting point, not what this drone happens to hold' ((Curve) -eq '97/55' -and $o.Contains('100 / 60 -> 97 / 55'))
# a type with no curve in its profile starts from the drone's own
$script:fc = New-FC 'aaaa22220000222233334444' 'MID20'
Set-Content (Join-Path $data 'presets\MID.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc.rates.thr_mid = '50'; $script:fc.rates.thr_expo = '20'
Thr-Band 'NOSUCH'; $mm, $me = Thr-Next 43 40 1 1
$o = Line "$($C.bind) MID"; $o = Line $C.thr_softer
Check 'a type with no curve saved starts from the standard start curve, not the drone''s own' ((Curve) -eq "$mm/$me" -and $o.Contains("50 / 20 -> $mm / $me") -and "$mm/$me" -ne '43/40' -and (Val 'roll_srate') -eq '15')
Check 'a profile that had no curve now names both values' ((Preset 'MID') -match "set thr_mid = $mm" -and (Preset 'MID') -match "set thr_expo = $me")
$o = Line (Again $C.thr_softer 10)
$sh = Thr-Shape (Thr-Table (Val 'thr_mid') (Val 'thr_expo'))
Check 'and softer never leaves a nearly dead part, nor a part far punchier than the rest' ($sh[1] -ge 30 -and 5 * $sh[1] -ge 2 * $sh[0])

# ---------------------------------------------------------------- set sticks on / off
$script:fc = New-FC 'dddd22220000222233334444' 'STK20'
$o = Line "$($C.bind) STK"; $o = Line $C.sticks_on
Check 'set sticks on puts both pictures at the bottom centre, visible, Mode 2' ((Val 'osd_stick_overlay_left_pos') -eq '14567' -and (Val 'osd_stick_overlay_right_pos') -eq '14576' -and (Val 'osd_stick_overlay_radio_mode') -eq '2' -and (Val 'roll_srate') -eq '15')
$o = Line $C.sticks_off
Check 'set sticks off hides them and keeps their place' ((Val 'osd_stick_overlay_left_pos') -eq '231' -and (Val 'osd_stick_overlay_right_pos') -eq '240')
$script:fc = New-FC 'eeee22220000222233334444' 'STK21'
$o = Line "$($C.bind) STK"; $o = Line $C.sticks_on; $o = Line $C.sticks_off; $o = Line $C.sticks_on
$script:fc = New-FC 'ffff22220000222233334444' 'STK22'
$o = Line "$($C.bind) STK"; $o = Line $C.fix_all
Check 'the choice is kept with the type: set controls gives the next drone its sticks' ((Preset 'STK') -match '# sticks: on' -and -not ((Preset 'STK') -match '# sticks: off') -and (Val 'osd_stick_overlay_left_pos') -eq '14567' -and (Val 'osd_stick_overlay_radio_mode') -eq '2')
$before = $script:saves; $o = Line $C.sticks
Check 'set sticks alone lists the two choices' ((Has $o 'n_stickswhat') -and $script:saves -eq $before)
$script:fc.master.Remove('osd_stick_overlay_left_pos'); $o = Line $C.sticks_on
Check 'a firmware without the stick picture is said so, nothing written' ((Has $o 'f_nosticks') -and $script:saves -eq $before)

# ---------------------------------------------------------------- set horizon on / off
$script:fc = New-FC 'aaaa33330000222233334444' 'HOR20'
$o = Line "$($C.bind) HOR"; $o = Line $C.hor_on
Check 'set horizon on shows the horizon line where it is and keeps the choice with the type' ((Val 'osd_ah_pos') -eq '14542' -and (Preset 'HOR') -match '# horizon: on')
$script:fc = New-FC 'bbbb33330000222233334444' 'HOR21'
$o = Line "$($C.bind) HOR"; $o = Line $C.fix_all
Check 'set controls gives the next drone of the type its horizon' ((Val 'osd_ah_pos') -eq '14542')
$o = Line $C.hor_off
Check 'set horizon off hides it' ((Val 'osd_ah_pos') -eq '206' -and (Preset 'HOR') -match '# horizon: off')

# ---------------------------------------------------------------- set controls -m: rates by hand
# the keyboard part is stood in for: it types new values into the fields and says where to write
$script:typed = @{}; $script:toProfile = $true; $script:opened = $null
function Edit-Screen($fields, [string]$who, [string]$NAME, [string]$title) {
    $script:opened = @($fields | ForEach-Object { "$($_.key)=$($_.text)" })
    if ($script:typed.Contains('cancel')) { return $null }
    foreach ($f in $fields) { if ($script:typed.Contains($f.key)) { $f.text = $script:typed[$f.key] } }
    return @{ toProfile = $script:toProfile }
}
Set-Content (Join-Path $data 'presets\EDT.txt') -Encoding utf8 -Value @('# rates only', 'set yaw_srate = 24')
$script:fc = New-FC 'cccc33330000222233334444' 'EDT20'
$o = Line "$($C.bind) EDT"
$script:typed = @{ roll_rc_rate = '60'; roll_srate = '300'; roll_expo = '35' }; $script:toProfile = $false
$o = Line $C.edit
Check 'the editor opens on what the drone holds now' ($script:opened -contains 'roll_rc_rate=70' -and $script:opened -contains 'yaw_srate=150' -and $script:opened -contains 'pitch_expo=0' -and $script:opened.Count -eq 9)
Check 'typed values are written and read back' ((Val 'roll_rc_rate') -eq '6' -and (Val 'roll_srate') -eq '30' -and (Val 'roll_expo') -eq '35' -and (Val 'yaw_srate') -eq '15' -and $o.Contains('70 -> 60') -and $o.Contains((T 'ok_confirmed' 9)))
Check 'drone only: the profile is left as it was' ((Has $o 'ok_drone_only') -and -not ((Preset 'EDT') -match 'roll_srate'))
$script:typed = @{ yaw_srate = '260' }; $script:toProfile = $true
$o = Line $C.edit
Check 'drone and profile: the values go into the type''s file too' ((Val 'yaw_srate') -eq '26' -and (Preset 'EDT') -match 'set yaw_srate = 26' -and (Preset 'EDT') -match 'set roll_srate = 30')
$script:typed = @{ cancel = 1 }; $before = $script:saves
$o = Line $C.edit
Check 'leaving the editor without saving writes nothing' ($script:saves -eq $before -and (Has $o 'n_nothing'))
$chk = @(@{ key = 'roll_rc_rate'; label = 'a'; min = 10; max = 500; text = '300' }, @{ key = 'roll_srate'; label = 'b'; min = 20; max = 1000; text = '200' }, @{ key = 'pitch_rc_rate'; label = 'c'; min = 10; max = 500; text = '50' }, @{ key = 'pitch_srate'; label = 'd'; min = 20; max = 1000; text = '220' }, @{ key = 'yaw_rc_rate'; label = 'e'; min = 10; max = 500; text = '80' }, @{ key = 'yaw_srate'; label = 'f'; min = 20; max = 1000; text = '240' })
Check 'full stick below near centre is refused, and so is a value out of range' ((Edit-Check $chk) -eq (T 'ed_bad_full' 'b') -and (& { $chk[0].text = '5'; Edit-Check $chk }) -eq (T 'ed_bad' 'a' 10 500))

# ---------------------------------------------------------------- pid -m: PID by hand
Set-Content (Join-Path $data 'presets\PDM.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-FC 'dddd33330000222233334444' 'PDM20'
$o = Line "$($C.bind) PDM"
$script:typed = @{ p_roll = '50'; d_pitch = '40' }; $script:toProfile = $false
$o = Line $C.pid_edit
Check 'pid -m opens on the drone''s PID and writes what is typed' ($script:opened -contains 'p_roll=65' -and $script:opened -contains 'd_min_pitch=60' -and (Val 'p_roll') -eq '50' -and (Val 'd_pitch') -eq '40' -and (Val 'i_roll') -eq '20' -and $o.Contains('65 -> 50') -and (Has $o 'w_risky') -and -not ((Preset 'PDM') -match 'p_roll'))
$script:typed = @{ p_roll = '60' }; $script:toProfile = $true
$o = Line $C.pid_edit
Check 'saved to the profile the typed PID stays there, level 0' ((Val 'p_roll') -eq '60' -and (Preset 'PDM') -match 'set p_roll = 60' -and (Preset 'PDM') -match '# stiffness: 0')
$script:fc = New-FC 'eeee33330000222233334444' 'PDM21'
$o = Line "$($C.bind) PDM"; $o = Line $C.fix_all
Check 'set controls gives the next drone of the type the typed PID' ((Val 'p_roll') -eq '60' -and (Val 'd_pitch') -eq '40')
$o = Line $C.pid_stiffer @('y')
Check 'pid stiffer then scales from the typed values' ((Val 'p_roll') -eq '66' -and (Preset 'PDM') -match '# stiffness: 1' -and (Preset 'PDM') -match 'set p_roll = 60')

# ---------------------------------------------------------------- the direction word more than once
Set-Content (Join-Path $data 'presets\TWO.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-FC 'cccc22220000222233334444' 'TWO20'
$o = Line "$($C.bind) TWO"; $o = Line (Again $C.yaw_more 2)
Check 'yaw more more is two steps at once' ((Val 'yaw_rc_rate') -eq '9' -and (Val 'yaw_srate') -eq '23' -and $o.Contains('70 -> 90') -and $o.Contains('150 -> 230'))
$o = Line (Again $C.pid_stiffer 2) @('y')
Check 'pid stiffer stiffer is two levels at once' ((Val 'p_roll') -eq '78' -and (Preset 'TWO') -match '# stiffness: 2')
$o = Line (Again $C.pid_stiffer 4) @('y')
Check 'more words than there are levels left stops at the last level' ((Val 'p_roll') -eq '85' -and (Preset 'TWO') -match '# stiffness: 3')
# ---------------------------------------------------------------- throttle -m: the curve by hand
Set-Content (Join-Path $data 'presets\THM.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-FC 'bbbb44440000222233334444' 'THM20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'
$o = Line "$($C.bind) THM"
$script:typed = @{ thr_expo = '65' }; $script:toProfile = $true
$o = Line $C.thr_edit
Check 'throttle -m opens on the drone''s curve, writes what is typed and saves both values' ($script:opened -contains 'thr_mid=100' -and $script:opened -contains 'thr_expo=100' -and $script:opened.Count -eq 2 -and (Val 'thr_expo') -eq '65' -and (Val 'thr_mid') -eq '100' -and $o.Contains('100 / 100 -> 100 / 65') -and (Preset 'THM') -match 'set thr_mid = 100' -and (Preset 'THM') -match 'set thr_expo = 65')
$script:typed = @{ thr_expo = '101' }
Check 'a value outside 0 to 100 is refused by the editor' ((Edit-Check @(@{ key = 'thr_mid'; label = 'm'; min = 0; max = 100; text = '100' }, @{ key = 'thr_expo'; label = 'e'; min = 0; max = 100; text = '101' })) -eq (T 'ed_bad' 'e' 0 100))
$script:typed = @{}

# ---------------------------------------------------------------- yaw -m, pitch roll -m: one axis by hand
$script:fc = New-FC 'cccc44440000222233334444' 'THM21'
$o = Line "$($C.bind) THM"
$script:typed = @{ yaw_srate = '300' }; $script:toProfile = $false
$o = Line $C.yaw_edit
Check 'yaw -m shows only yaw and writes what is typed' (($script:opened -join ' ') -eq 'yaw_rc_rate=70 yaw_srate=150 yaw_expo=0' -and (Val 'yaw_srate') -eq '30' -and (Val 'roll_srate') -eq '15' -and $o.Contains((T 'ok_confirmed' 3)))
$script:typed = @{ cancel = 1 }
$o = Line $C.pr_edit
Check 'pitch roll -m shows those two axes' ($script:opened.Count -eq 6 -and -not (($script:opened -join ' ') -match 'yaw'))
$script:typed = @{}

# ---------------------------------------------------------------- status -diff and restore
Set-Content (Join-Path $data 'presets\DIF.txt') -Encoding utf8 -Value @('# rates and a curve', 'set roll_rc_rate = 5', 'set roll_srate = 22', 'set thr_mid = 100', 'set thr_expo = 100')
$script:fc = New-FC 'aaaa44440000222233334444' 'DIF20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'; $script:fc.otherThr = @('100', '100')
$o = Line "$($C.bind) DIF"; $before = $script:saves; $o = Line $C.diff
Check 'status -diff on an untouched drone: every value, nothing marked, nothing written' ((Has $o 'r_diff') -and $o.Contains('70 / 150') -and $o.Contains(((T 'df_same_bar') -f 'DIF aaaa4444', '').Substring(0, 24)) -and -not $o.Contains('=> ') -and $script:saves -eq $before)
$o = Line $C.fix_all; $o = Line (Again $C.thr_softer 2); $o = Line $C.pid_stiffer @('y'); $o = Line $C.diff
Check 'a changed value is marked and shown old -> new' ($o.Contains('=> ') -and ($o -match '70 / 150 \S+\s+->\s+50 / 220') -and $o.Contains(((T 'df_bar') -f 'DIF aaaa4444', 4, 0, '').Substring(0, 30)))
Check 'steps are said in words: 2 x softer, 1 x stiffer' ($o.Contains((T 'df_times' 2 (T 'w_softer').ToLower())) -and $o.Contains((T 'df_times' 1 (T 'w_stiffer').ToLower())) -and ($o -match '100 / 100\s+->\s+94 / 47'))
$before = $script:saves; $o = Line $C.restore @('n')
Check 'restore lists what it will put back and asks first' ($o.Contains('50 / 220') -and (Has $o 'q_apply') -and $script:saves -eq $before -and (Val 'roll_srate') -eq '22')
$o = Line $C.restore @('y')
Check 'restore puts the drone back as it arrived' ((Val 'roll_rc_rate') -eq '7' -and (Val 'roll_srate') -eq '15' -and (Val 'thr_expo') -eq '100' -and (Val 'p_roll') -eq '65' -and (Val 'd_pitch') -eq '65' -and $o.Contains(((T 'b_restored') -f 'DIF aaaa4444', '').Substring(0, 24)))
Check 'and leaves the profile alone' ((Preset 'DIF') -match 'set thr_mid = 94' -and (Preset 'DIF') -match 'set thr_expo = 47' -and (Preset 'DIF') -match '# stiffness: 1')
$before = $script:saves; $o = Line $C.restore @('y')
Check 'a second restore has nothing to do' ((Has $o 'n_restore_same') -and $script:saves -eq $before)
[IO.File]::Delete((Join-Path $data 'quads\orig_aaaa4444.txt'))
$o = Line $C.fix_all; $o = Line $C.diff
Check 'a drone bound by an older version is compared with its saved before listing' ($o.Contains('=> ') -and ($o -match '100 / 100\s+->\s+94 / 47') -and -not $o.Contains('50 / 220'))

# ---------------------------------------------------------------- status -p NAME: a saved profile, no drone
$n0 = $script:sent.Count; $o = Line "$($C.prof) dif"
Check 'status -p NAME shows what the profile holds without touching USB' ($script:sent.Count -eq $n0 -and $o.Contains((T 'r_profile' 'DIF')) -and $o.Contains('50 / 220') -and $o.Contains('94 / 47') -and $o.Contains('+1') -and -not $o.Contains('=> '))
$o = Line "$($C.prof) DIF -diff"
Check 'with -diff it is set against the standard and what differs is marked' ($script:sent.Count -eq $n0 -and $o.Contains('=> ') -and ($o -match '->\s+94 / 47') -and $o.Contains(((T 'pf_diff_bar') -f 'DIF', 0, 0).Substring(0, 12)))
$o = Line "$($C.prof) NOSUCH"
Check 'a name with no profile is said so' ($o.Contains((T 'f_nopreset' 'NOSUCH')) -and $script:sent.Count -eq $n0)

# ---------------------------------------------------------------- bind -ls: choose a saved profile
# the keyboard part is stood in for: it picks a name from the list it is given
$script:offered = $null; $script:choice = 'GO'
function Pick-Profile($names) { $script:offered = @($names); if ($script:choice) { return ($names | Where-Object { $_ -eq $script:choice } | Select-Object -First 1) }; return $null }
$script:fc = New-FC 'abab55550000222233334444' 'LS20'
$o = Line $C.bind_ls
Check 'bind -ls offers the saved profiles, not the standard set' ($script:offered -contains 'DIF' -and $script:offered -contains 'CRV' -and -not ($script:offered -contains '_default'))
$script:choice = 'DIF'; $before = $script:saves
$o = Line $C.bind_ls
Check 'the chosen name is bound, and nothing is written' ($o.Contains('abab5555') -and $o.Contains('DIF') -and (Last-Name) -eq 'DIF' -and $script:saves -eq $before)
$script:choice = $null; Set-Content (Join-Path $data 'quads\last.txt') 'ZED' -Encoding utf8
$o = Line $C.bind_ls
Check 'leaving the list binds nothing' ((Last-Name) -eq 'ZED' -and -not $o.Contains('abab5555'))

# ---------------------------------------------------------------- linking: no drone, ports that won't open
# the USB side is stood in for: no port appears, and Usb-Hint says what Windows sees
function Wait-Port([int]$seconds = 15) { return $false }
function Usb-Hint { return $script:hint }
$script:hint = ''; $o = Line $C.status
Check 'no port at all: no drone on USB' ((Has $o 'f_nousb'))
$script:hint = 'Drone in DFU mode.'; $o = Line $C.status
Check 'a drone in flashing mode is named as such' ($o.Contains((Local-Error 'Drone in DFU mode.')) -and $o -match 'DFU' -and -not (Has $o 'f_nousb'))
$script:hint = 'USB device failed to start (code 43).'; $o = Line $C.status
Check 'a device Windows could not start points at the cable, not at Betaflight' ($o.Contains((Local-Error 'USB device failed to start (code 43).')) -and $o -notmatch 'Betaflight')
function Wait-Port([int]$seconds = 15) { return $true }
Check 'a port that will not open is said by its real cause, Betaflight only when another program holds it' ((Local-Error 'USB not working on COM5: x') -notmatch 'Betaflight' -and (Local-Error 'COM5 is in use by betaflight-configurator.') -match 'betaflight-configurator' -and (Local-Error 'COM5 is in use by another program.') -match 'Betaflight' -and (Local-Error 'No serial port found. Is the drone plugged in by USB?') -notmatch 'Betaflight')
$n0 = $script:sent.Count; $script:tries = 0
function Run-BF([string[]]$commands, [bool]$save) { $script:tries++; throw 'COM5 is in use by another program.' }
function Busy([int]$ms) { }
$o = Line $C.status
Check 'a port in use is tried again a few times, then said so' ($script:tries -eq 6 -and $o.Contains((Local-Error 'COM5 is in use by another program.')))
function Run-BF([string[]]$commands, [bool]$save) {
    if ($script:swapTo) { if ($script:swapIn -le 0) { $script:fc = $script:swapTo; $script:swapTo = $null } else { $script:swapIn-- } }
    if ($script:requireId) { $no = Other-Drone $script:fc.id $script:requireId; if ($no) { throw $no } }
    $script:sent += $commands; $script:runs++
    $o = Fc-Session $commands $save ([bool]$script:atomic)
    if ($save -and -not ($script:atomic -and $o -match 'REJECTED')) { $script:saves++ }
    return $o }
# ---------------------------------------------------------------- the session: bind first, this drone only
$script:cur = $null   # as in a window just opened
$script:fc = New-FC 'cdcd66660000222233334444' 'SES20'
$n0 = $script:sent.Count; $o = Line $C.fix_all
Check 'with nothing bound, a writing command stops before touching USB' ((Has $o 'f_nobind') -and $script:sent.Count -eq $n0)
$o = Line $C.motors
Check 'and so does the motor run' ((Has $o 'f_nobind') -and $script:sent.Count -eq $n0)
$o = Line $C.status
Check 'status still looks at any drone, and says it is not the bound one' ($o.Contains('cdcd6666') -and (Has $o 'n_notbound') -and (Has $o 'h_step'))
$o = Line "$($C.prof) DIF"
Check 'a saved profile can be read with nothing bound' ($o.Contains((T 'r_profile' 'DIF')) -and -not (Has $o 'f_nobind'))
$o = Line "$($C.bind) SES"
$script:fc = New-FC 'cdcd66660000222233334444' 'SES20'   # the same drone, unplugged and plugged back in
$before = $script:saves; $o = Line $C.fix_all
Check 'the same drone plugged back in carries on: it is known by its id' ($script:saves -eq $before + 1 -and -not (Has $o 'f_otherdrone'))
$script:fc = New-FC 'efef66660000222233334444' 'SES21'   # another drone on the cable
$before = $script:saves; $n0 = $script:sent.Count
$o = Line $C.fix_all
Check 'another drone on the cable: stopped, named, nothing written' ($o.Contains((T 'f_otherdrone' 'efef6666' 'cdcd6666')) -and $script:saves -eq $before)
$n0 = $script:sent.Count; $o = Line $C.motors
Check 'the motor run checks the id itself and nothing spins' (-not (@($script:sent | Select-Object -Skip $n0) -contains 'motor 255 1050') -and $o.Contains('efef6666') -and $o.Contains('cdcd6666'))
$o = Line $C.yaw_more
Check 'tuning words are locked the same way' ($o.Contains((T 'f_otherdrone' 'efef6666' 'cdcd6666')) -and $script:saves -eq $before)
$o = Line $C.restore @('y')
Check 'and so is restore' ($o.Contains((T 'f_otherdrone' 'efef6666' 'cdcd6666')) -and $script:saves -eq $before)
$o = Line "$($C.bind) SES"; $o = Line $C.motors
Check 'after binding the new drone everything works on it' ($o.Contains('1210') -and -not (Has $o 'f_otherdrone'))
# ---------------------------------------------------------------- drones mixed up
# the first 8 characters of a chip id are not its own: two real drones can share them
Set-Content (Join-Path $data 'presets\TWN.txt') -Encoding utf8 -Value @('# rates only', '# stiffness: 1', 'set roll_srate = 25')
$one = New-FC 'acdc11110000222233334444' 'TWN20'; $two = New-FC 'acdc11115555666677778888' 'TWN21'; $long = $two.id
$two.profile.p_roll = '100'; $two.rates.roll_srate = '18'
$script:fc = $one; $o = Line "$($C.bind) TWN"; $o = Line $C.fix_ctl
$script:fc = $two; $before = $script:saves; $n0 = $script:sent.Count
$o = (Line $C.yaw_more) + (Line $C.restore @('y'))
Check 'a drone whose id starts the same is still another drone: nothing is written to it' ($o.Contains((T 'f_otherdrone' $long 'acdc1111')) -and $script:saves -eq $before)
$n0 = $script:sent.Count; $o = Line $C.motors
Check 'and its motors do not spin: both ids are shown whole' ($script:sent.Count -eq $n0 -and $o.Contains($long) -and $o.Contains('acdc11110000222233334444'))
$o = Line "$($C.bind) TWN"
Check 'bound, it is a new drone under its whole id, with a first copy of its own' ($o.Contains($long) -and (Has $o 'seen_no') -and @(Get-ChildItem (Join-Path $data 'quads') -Filter "*_${long}_before.txt").Count -eq 1 -and (Test-Path (Join-Path $data "quads\orig_$long.txt")))
$o = Line $C.fix_ctl
Check 'its PID level is worked from its own PID' ((Val 'p_roll') -eq '110' -and (Val 'roll_srate') -eq '25')
$o = Line $C.restore @('y')
Check 'restore gives it back its own values' ((Val 'p_roll') -eq '100' -and (Val 'roll_srate') -eq '18')
$script:fc = $one; $o = Line "$($C.bind) TWN"; $was = Val 'p_roll'; $o2 = Line $C.restore @('y')
Check 'the first of the two keeps its short id and its records' ($o -match 'acdc1111(?!\w)' -and (Has $o 'seen_yes') -and $was -eq '72' -and (Val 'p_roll') -eq '65' -and (Val 'roll_srate') -eq '15')
# the cable moves to another drone in the middle of a command
Set-Content (Join-Path $data 'presets\SWP.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25', 'set yaw_srate = 15')
$mine = New-FC 'adad11110000222233334444' 'SWP20'; $other = New-FC 'bdbd22220000222233334444' 'SWP21'
$script:fc = $mine; $o = Line "$($C.bind) SWP"; $was = Preset 'SWP'; $before = $script:saves
$script:swapTo = $other; $script:swapIn = 1; $o = Line $C.yaw_more
Check 'moved between the reading and the writing: the other drone is not written, the profile stays' ($script:fc.id -eq $other.id -and $other.rates.yaw_srate -eq '15' -and $script:saves -eq $before -and (Preset 'SWP') -eq $was -and $o.Contains((T 'f_otherdrone' 'bdbd2222' 'adad1111')))
$script:fc = $mine; $script:swapTo = $other; $script:swapIn = 2; $o = Line $C.yaw_more
$copy = @(Get-ChildItem (Join-Path $data 'quads') -Filter '*_adad1111_after.txt' | ForEach-Object { Get-Content $_.FullName -Raw }) -join ''
Check 'moved before the reading back: not taken for a confirmation, and not saved as this drone''s copy' ($mine.rates.yaw_srate -eq '19' -and (Preset 'SWP') -eq $was -and $o.Contains((T 'f_otherdrone' 'bdbd2222' 'adad1111')) -and -not (Has $o 'ok_remembered') -and -not $copy.Contains($other.id))
# bf.ps1 itself, on a pretend port: what it sends, in order, and what it refuses
$bfText = (Get-Content (Join-Path $repo 'bf.ps1') -Raw) -replace 'function Open-Port\(', "function Open-Port([string]`$n) { return `$global:fakePort }`nfunction Open-Real(" -replace '-Milliseconds \d{3,4}', '-Milliseconds 5' -replace 'idleMs = \d+', 'idleMs = 60' -replace 'Read-Reply 1500', 'Read-Reply 60'
function Bf-Run([string]$drone, [string]$want, [bool]$knows, [bool]$all, [string]$refused = '-') {
    $global:fake = @{ out = ''; got = @(); drone = $drone; knows = $knows; refused = $refused }
    $global:fakePort = New-Object psobject -Property @{ IsOpen = $true }
    $global:fakePort | Add-Member ScriptProperty BytesToRead { $global:fake.out.Length }
    $global:fakePort | Add-Member ScriptMethod ReadExisting { $t = $global:fake.out; $global:fake.out = ''; $t }
    $global:fakePort | Add-Member ScriptMethod DiscardInBuffer { $global:fake.out = '' }
    $global:fakePort | Add-Member ScriptMethod Write { param($t) if ($t -eq '#') { $global:fake.out = "Entering CLI Mode, type 'exit' to return`r`n# " } }
    $global:fakePort | Add-Member ScriptMethod WriteLine { param($t) $global:fake.got += $t
        $a = ''; if ($t -eq 'mcu_id' -and -not $global:fake.knows) { $a = '###ERROR: UNKNOWN COMMAND###' } elseif ($t -in 'mcu_id', 'diff all') { $a = "mcu_id $($global:fake.drone)" } elseif ($t -eq $global:fake.refused) { $a = '###ERROR IN set: INVALID VALUE###' }
        $global:fake.out += "$t`r`n$a`r`n# " }
    $global:fakePort | Add-Member ScriptMethod Close { }; $global:fakePort | Add-Member ScriptMethod Dispose { }
    $err = ''; try { [void](& ([scriptblock]::Create($bfText)) -Port 'COM99' -Commands 'set yaw_srate = 19' -Save -AllOrNothing:$all -RequireId $want) } catch { $err = "$($_.Exception.Message)" }
    return "$($global:fake.got -join ', ') | $err"
}
Check 'bf.ps1 asks the drone for its id, then writes and saves' ((Bf-Run $one.id $one.id $true) -eq 'mcu_id, set yaw_srate = 19, save | ')
Check 'bf.ps1 leaves another drone alone, even one whose id starts the same, and lets it go' ((Bf-Run $two.id $one.id $true) -eq "mcu_id, exit | Different drone: $($two.id) (bound: $($one.id))" -and (Bf-Run $other.id $one.id $true) -eq 'mcu_id, exit | Different drone: bdbd2222 (bound: acdc1111)')
Check 'bf.ps1 finds the id in the config where the firmware has no mcu_id command' ((Bf-Run $one.id $one.id $false) -eq 'mcu_id, diff all, set yaw_srate = 19, save | ')
Check 'bf.ps1 writes nothing when the id cannot be read' ((Bf-Run '' $one.id $true) -eq 'mcu_id, diff all, exit | Could not read the drone id.')
# ---------------------------------------------------------------- several commands on one line
Set-Content (Join-Path $data 'presets\LNA.txt') -Encoding utf8 -Value @('# rates and a curve', 'set roll_srate = 25', 'set yaw_srate = 15', 'set thr_mid = 100', 'set thr_expo = 78')
Set-Content (Join-Path $data 'presets\LNB.txt') -Encoding utf8 -Value @('# rates only', 'set roll_rc_rate = 5', 'set roll_srate = 18', 'set deadband = 7')
$lna = Preset 'LNA'
$script:waits = @(); function Busy([int]$ms) { $script:waits += $ms }
function New-Line-Drone { $script:fc = New-FC 'cafe11110000222233334444' 'LNA20'; Set-Content (Join-Path $data 'presets\LNA.txt') $lna -Encoding utf8 -NoNewline; $o = Line "$($C.bind) LNA"; $script:runs = 0; $script:waits = @(); $script:sent = @() }
function Fc-Text { return (@(foreach ($sec in 'master', 'profile', 'rates') { foreach ($k in $script:fc[$sec].Keys) { "$k=$($script:fc[$sec][$k])" } }) + "beeps=$($script:fc.beeps)") -join ' ' }
$four = @($C.fix_ctl, $C.set_thr, $C.yaw_more, $C.pid_stiffer)
New-Line-Drone; $before = $script:saves; foreach ($l in $four) { $o = Line $l @('y') }
$byHand = Fc-Text; $handFile = Preset 'LNA'; $handRuns = $script:runs
Check 'typed one by one the four settings take four saves' ($script:saves -eq $before + 4 -and $handRuns -eq 12)
New-Line-Drone; $before = $script:saves; $o = Line ($four -join ' && ') @('y')
Check 'joined with && they are one save and one reading back, with the same result on the drone and in the profile' ($script:saves -eq $before + 1 -and $script:runs -eq 3 -and (Fc-Text) -eq $byHand -and (Preset 'LNA') -eq $handFile)
Check 'the group ends in one confirmation, and waits for the drone''s restart no more than one setting does' ($o.Contains((T 'b_done' 'LNA cafe1111' '').Substring(0, 24)) -and ($script:waits -join ' ') -eq '2000 3000 2000 3000')
New-Line-Drone; $o = Line "$($C.yaw_more)&&$($C.yaw_more)"; $a = Val 'yaw_srate'; New-Line-Drone; $o = Line (Again $C.yaw_more 2)
Check 'a later command starts from what the one before it left; spaces do not matter' ($a -eq (Val 'yaw_srate') -and $a -eq '23')
$script:fc = New-FC 'cafe22220000222233334444' 'LNB20'; $script:cur = $null; $script:runs = 0; $before = $script:saves
$o = Line "$($C.bind) LNB && $($C.fix_ctl) && $($C.sticks_on)"
Check 'a bind in front: its reading is the group''s reading' ($script:cur.name -eq 'LNB' -and (Val 'deadband') -eq '7' -and (Preset 'LNB') -match '# sticks: on' -and $script:runs -eq 3 -and $script:saves -eq $before + 1)

# all or nothing
New-Line-Drone; $before = $script:saves; $fc0 = Fc-Text; $o = Line "$($C.yaw_more) && $($C.bfset) serialrx_provider=1 && $($C.roll_more)"
Check 'a refused command in a group: nothing is written, to the drone or the profile' ($script:saves -eq $before -and $script:runs -eq 1 -and (Fc-Text) -eq $fc0 -and (Preset 'LNA') -eq $lna -and $o.Contains((T 'n_batchstop' "$($C.bfset) serialrx_provider=1")) -and -not (Has $o 'ok_remembered'))
$o = Line "$($C.yaw_more) && $($C.pid_stiffer)" @('n')
Check 'No to the PID question drops the whole group' ($script:saves -eq $before -and (Fc-Text) -eq $fc0 -and (Preset 'LNA') -eq $lna)
New-Line-Drone; $o = Line "$($C.yaw_more) && $($C.bfset) tpa_rate=500"
Check 'a value the drone itself refuses: it saves none of the group' ((Has $o 'f_rejected') -and $o.Contains('set tpa_rate = 500') -and -not $o.Contains('set yaw_srate') -and (Fc-Text) -eq $fc0 -and (Preset 'LNA') -eq $lna -and (Has $o 'n_batchnone') -and (Has $o 'n_batchkeep'))
New-Line-Drone; $mine = $script:fc; $script:swapTo = New-FC 'beef11110000222233334444' 'LNX'; $script:swapIn = 1
$o = Line "$($C.yaw_more) && $($C.roll_more)"
Check 'the cable moved to another drone before the save: neither drone nor the profile changes' ($script:fc.id -like 'beef*' -and $script:fc.rates.yaw_srate -eq '15' -and $mine.rates.yaw_srate -eq '15' -and (Preset 'LNA') -eq $lna -and (Has $o 'n_batchkeep'))
New-Line-Drone; $script:swapTo = New-FC 'beef11110000222233334444' 'LNX'; $script:swapIn = 2; $o = Line "$($C.yaw_more) && $($C.roll_more)"
Check 'not confirmed by the reading back: the profile stays, and the session too' ((Preset 'LNA') -eq $lna -and $script:cur.name -eq 'LNA' -and (Has $o 'b_problems') -and $presets -notmatch 'batch')
New-Line-Drone; $o = Line ("$(Again $C.yaw_more 100) && $(Again $C.yaw_more 2) && $($C.roll_more)")
Check 'a command already at its limit is passed over, the rest is written' ($o.Contains((T 'n_limit' (T 'ax_yaw').ToLower())) -and (Val 'roll_srate') -eq '18')
$script:runs = 0; $o = Line "$($C.ptune) LNA $($C.yaw_more) && $($C.ptune) LNB $($C.roll_more)"
Check 'saved profiles only: no drone is touched' ($script:runs -eq 0 -and (Preset 'LNB') -match 'set roll_srate = 21')

# lines refused before anything runs
New-Line-Drone; $fc0 = Fc-Text; $started = @()
foreach ($l in "$($C.yaw_more) && ", "&& $($C.yaw_more)", "$($C.yaw_more) && && $($C.roll_more)", "$($C.status) |", '|', "$($C.yaw_more) && $($C.unknown)", "$($C.yaw_more) | $($C.unknown)", "$($C.yaw_more) | $($C.pid)", "$($C.yaw_more) | $($C.exit)",
    "$($C.yaw_more) && $($C.status)", "$($C.yaw_more) && $($C.motors)", "$($C.yaw_more) && $($C.info)", "$($C.yaw_more) && $($C.restore)", "$($C.yaw_more) && $($C.rem) LNB", "$($C.yaw_more) && $($C.edit)", "$($C.yaw_more) && $($C.pid_edit)", "$($C.yaw_more) && $($C.bfset) tpa", "$($C.bind_ls) && $($C.yaw_more)", "$($C.yaw_more) && $($C.bind) LNB") {
    $o = Line $l; if (-not (Has $o 'n_linenot') -or $script:runs -ne 0) { $started += $l }
}
Check "a line that cannot run as a whole does not start: $($started -join ' ; ')" ($started.Count -eq 0 -and (Fc-Text) -eq $fc0 -and (Preset 'LNA') -eq $lna)
$o = Line "$($C.bfset) pilot_name=A&B && $($C.bfset) craft_name=`"X && Y`""
Check 'one & and a sign inside quotes belong to the text' ((Val 'pilot_name') -eq 'A&B' -and (Val 'craft_name') -match '^"?X && Y"?$')

# one after the other
New-Line-Drone; $before = $script:saves; $o = Line "$($C.yaw_more) | $($C.roll_more) | $($C.status)"
Check '| runs the commands in order, each with its own visit' ($script:saves -eq $before + 2 -and (Val 'yaw_srate') -eq '19' -and (Val 'roll_srate') -eq '18' -and $o.Contains((T 'good_status')) -and $script:runs -eq 7)
Check 'between two of them the only wait is for the drone''s restart' (($script:waits -join ' ') -eq ((@('2000 3000') * 6) -join ' '))
New-Line-Drone; $o = Line "$($C.prof) LNA | $($C.status)"
Check 'no wait after a command that left the drone alone' ($script:waits.Count -eq 0 -and $script:runs -eq 1)
New-Line-Drone; $script:cur = $null; $before = $script:saves; $o = Line "$($C.fix_ctl) | $($C.yaw_more) | $($C.status)"
Check 'a failed command stops the line and says what was left' ((Has $o 'f_nobind') -and $script:runs -eq 0 -and $o.Contains((T 'n_linestop' "$($C.yaw_more) | $($C.status)")))
New-Line-Drone; $script:fc.gyro = 'NONE'; $o = Line "$($C.status) | $($C.motors)"
Check 'a red verdict stops the line: the motors do not run' (-not (@($script:sent) -match '^motor'))
New-Line-Drone; $script:fc.volts = 2960; $o = Line "$($C.status) | $($C.motors)"
Check 'a yellow one does not, and the motors start with no question (user, 2026-12-26)' ([bool](@($script:sent) -match '^motor') -and $o.Contains($green))
New-Line-Drone; $script:typed = @{ cancel = 1 }; $o = Line "$($C.edit) | $($C.thr_edit) | $($C.pid_edit) | $($C.yaw_more)"
Check 'editors left with Esc change nothing and the line goes on' ((Val 'yaw_srate') -eq '19' -and (Val 'roll_srate') -eq '15' -and -not $o.Contains((T 'n_linestop' '')))
New-Line-Drone; $script:typed = @{ roll_srate = '300' }; $script:toProfile = $true; $o = Line "$($C.edit) | $($C.yaw_more)"
Check 'an editor saved with Enter: written, and the line goes on' ((Val 'roll_srate') -eq '30' -and (Val 'yaw_srate') -eq '19'); $script:typed = @{}
$script:choice = $null; New-Line-Drone; $o = Line "$($C.bind_ls) | $($C.yaw_more)"
Check 'no name chosen in the list of profiles: the line stops' ((Val 'yaw_srate') -eq '15' -and $script:runs -eq 0)
New-Line-Drone; $before = $script:saves; $o = Line "$($C.bind) LNA | $($C.fix_ctl) && $($C.yaw_more) | $($C.status)"
Check 'both signs in one line: && binds tighter' ($script:saves -eq $before + 1 -and $script:runs -eq 5 -and (Val 'yaw_srate') -eq '19' -and $o.Contains((T 'good_status')))
if ('??' -match "^($(T 'rx_and'))`$") {
    New-Line-Drone; $before = $script:saves; $o = Line "$($C.fix_ctl) ?? $($C.yaw_more) / $($C.status)"
    Check 'the same keys on another keyboard layout, ?? and /, mean the same' ($script:saves -eq $before + 1 -and (Val 'yaw_srate') -eq '19' -and $o.Contains((T 'good_status')))
}
Check 'the whole group reaches bf.ps1 as one session that saves all or nothing' ((Bf-Run $one.id $one.id $true $true) -eq 'mcu_id, set yaw_srate = 19, save | ' -and (Bf-Run $one.id $one.id $true $true 'set yaw_srate = 19') -eq 'mcu_id, set yaw_srate = 19, exit | ' -and (Bf-Run $one.id $one.id $true $false 'set yaw_srate = 19') -eq 'mcu_id, set yaw_srate = 19, save | ')
function Busy([int]$ms) { }
# ---------------------------------------------------------------- set -p NAME: a saved profile changed offline
$n0 = $script:sent.Count; $s0 = $script:saves
$o = Line "$($C.ptune) dif $($C.roll_more)"
Check 'set -p NAME roll more steps the profile, no drone touched' ((Preset 'DIF') -match 'set roll_rc_rate = 6' -and (Preset 'DIF') -match 'set roll_srate = 25' -and $o.Contains('50 -> 60') -and $script:sent.Count -eq $n0 -and $script:saves -eq $s0)
Thr-Band 'NOSUCH'; $m2, $e2 = Thr-Next 94 47 1 2
$o = Line "$($C.ptune) DIF $(Again $C.thr_softer 2)"
Check 'throttle softer twice on the profile''s own curve' ((Preset 'DIF') -match "set thr_mid = $m2" -and (Preset 'DIF') -match "set thr_expo = $e2" -and $o.Contains("94 / 47 -> $m2 / $e2") -and $script:sent.Count -eq $n0)
$o = Line "$($C.ptune) DIF $($C.pid_stiffer)" @('y')
Check 'pid stiffer moves the profile''s level, after asking' ((Preset 'DIF') -match '# stiffness: 2' -and (Has $o 'w_risky') -and $script:sent.Count -eq $n0)
Thr-Band 'TWO'; $tm, $te = Thr-Next 43 40 1 1
$o = Line "$($C.ptune) TWO $($C.thr_softer)"
Check 'offline, a profile with no throttle curve steps from the standard start curve' ((Preset 'TWO') -match "set thr_mid = $tm" -and (Preset 'TWO') -match "set thr_expo = $te" -and $o.Contains("43 / 40 -> $tm / $te") -and $script:sent.Count -eq $n0)
$o = Line "$($C.ptune) NOSUCH $($C.yaw_more)"
Check 'a name with no profile is said so, nothing created' ($o.Contains((T 'f_nopreset' 'NOSUCH')) -and -not (Test-Path (Join-Path $data 'presets\NOSUCH.txt')))
$script:cur = $null; $o = Line "$($C.ptune) DIF $($C.roll_less)"
Check 'it needs no bind' ((Preset 'DIF') -match 'set roll_rc_rate = 5' -and -not (Has $o 'f_nobind'))
# the same with the option after the tuning words, in the language's own option word
$popt = '-p'; if ($script:STR['opt']) { $popt = '-' + ("$($script:STR['opt'].p)" -split '\|')[-1] }
$o = Line "$($C.roll_more) $popt DIF"
Check 'roll more -p NAME also changes the profile, no drone touched' ((Preset 'DIF') -match 'set roll_rc_rate = 6' -and $o.Contains('50 -> 60') -and $script:sent.Count -eq $n0)

# ---------------------------------------------------------------- rm NAME: remove a saved profile
$o = Line "$($C.rem) CRV" @('n')
Check 'rm asks first, and no means nothing is removed' ($o.Contains((T 'q_remove' 'CRV').Substring(0, 10)) -and (Test-Path (Join-Path $data 'presets\CRV.txt')))
$o = Line "$($C.rem) CRV" @('y')
Check 'yes removes it and keeps a copy' (-not (Test-Path (Join-Path $data 'presets\CRV.txt')) -and @(Get-ChildItem (Join-Path $data 'quads') -Filter 'removed_*_CRV.txt').Count -eq 1 -and $o.Contains(((T 'b_removed') -f 'CRV', '').Substring(0, 12)))
$o = Line "$($C.rem) _default" @('y')
Check 'the standard set cannot be removed' ((Has $o 'f_noremove_std') -and (Test-Path (Join-Path $data 'presets\_default.txt')))
$s0 = Test-Path (Join-Path $data 'presets\MID.txt'); $o = Line "$($C.rem) -p MID" @('y')
Check 'the older rm -p NAME still works' ($s0 -and -not (Test-Path (Join-Path $data 'presets\MID.txt')))
$o = Line "$($C.rem) NOSUCH" @('y')
Check 'a name with no profile is said so' ($o.Contains((T 'f_nopreset' 'NOSUCH')))

# ---------------------------------------------------------------- bind -n NAME: a new profile from the standard set
$s0 = $script:saves; $o = Line "$($C.bind_new) fresh"
$std = @(Get-Content (Join-Path $data 'presets\_default.txt') | Where-Object { $_ -match '^set ' }); $got = @(Get-Content (Join-Path $data 'presets\FRESH.txt') | Where-Object { $_ -match '^set ' })
Check 'bind -n NAME saves the standard set under the name' ($std.Count -and ($std -join ';') -eq ($got -join ';') -and $o.Contains((T 'ok_newprofile' 'FRESH')))
Check 'and binds the drone under it, writing nothing to it' ($o.Contains(((T 'b_bound') -f "FRESH $($script:cur.id)", '').Substring(0, 12)) -and $script:cur.name -eq 'FRESH' -and $script:saves -eq $s0)
Add-Content (Join-Path $data 'presets\FRESH.txt') 'set thr_mid = 99'; $script:cur = $null
$o = Line "$($C.bind_new) FRESH"
Check 'a name that has a profile is refused and left as it is' ($o.Contains((T 'f_haveprofile' 'FRESH')) -and (Preset 'FRESH') -match 'thr_mid = 99' -and -not $script:cur)
$o = Line "$($C.bind) FRESH2 -N"
Check 'the option may follow the name, in either case' ((Test-Path (Join-Path $data 'presets\FRESH2.txt')) -and $script:cur.name -eq 'FRESH2')
$n0 = @(Get-ChildItem (Join-Path $data 'presets')).Count; $o = Line $C.bind_new; $o2 = Line "$($C.bind_new) -ls"
Check 'with no name it asks which, and creates nothing' ((Has $o 'f_which') -and (Has $o2 'f_which') -and @(Get-ChildItem (Join-Path $data 'presets')).Count -eq $n0)

# ---------------------------------------------------------------- set liftoff N: throttle softer / stiffer around the type's own lift-off
Thr-Band 'NOSUCH'
Check 'a type with no lift-off number keeps the built-in band' ($thrLift -eq 500 -and $thrCruise -eq 850)
Set-Content (Join-Path $data 'presets\LOW.txt') -Encoding utf8 -Value @('# a low-hover type', 'set roll_srate = 25', 'set thr_mid = 12', 'set thr_expo = 82')
$n0 = $script:sent.Count; $script:cur = $null
$o = Line "$($C.liftoff) 35 $popt LOW"
Check 'set liftoff N -p NAME turns the stick number into power on the profile''s curve, no drone' ((Preset 'LOW') -match '# liftoff: 17' -and $o.Contains((T 'v_power' 17)) -and $script:sent.Count -eq $n0 -and -not (Has $o 'f_nobind'))
$o = Line $C.liftoff; $o2 = Line "$($C.liftoff) 0 $popt LOW"
Check 'with no number, or a wrong one, it says how and saves nothing' ((Has $o 'n_liftwhat') -and (Has $o2 'n_liftwhat') -and (Preset 'LOW') -match '# liftoff: 17')
$script:fc = New-FC 'cccc77770000222233334444' 'LOW20'
$script:fc.rates.thr_mid = '12'; $script:fc.rates.thr_expo = '82'
$o = Line "$($C.bind) LOW"; $n0 = $script:sent.Count
$o = Line "$($C.liftoff) 45"
Check 'a type with no other drone on record: the curve of the bound one is used and the old number is shown' ((Preset 'LOW') -match '# liftoff: 22' -and -not ((Preset 'LOW') -match '# liftoff: 17') -and $o.Contains("$(T 'v_power' 17) -> $(T 'v_power' 22)") -and $script:sent.Count -eq $n0)
Check 'a curve of the type''s own that puts lift-off in 30-50 is kept, and it says so' ((Preset 'LOW') -match 'set thr_expo = 82' -and (Has $o 'n_liftstays') -and -not $o.Contains((T 'n_setthr')) -and $o.Contains((T 'kv_liftat')))
Thr-Band 'LOW'
Check 'the band follows the lift-off: 1.7 x, at most 70 % of the way to full' ($thrLift -eq 220 -and $thrCruise -eq 374)
Thr-Band 'NOSUCH'
$o = Line $C.thr_softer
Check 'throttle softer then measures punch around that lift-off' ((Curve) -eq '17/90' -and $o.Contains('12 / 82 -> 17 / 90') -and (Preset 'LOW') -match 'set thr_expo = 90')
$o = Line $C.thr_sharper
Check 'stiffer goes back the other way' ((Punch (Val 'thr_mid') (Val 'thr_expo')) -gt (Punch 17 90) -and (LiftAt (Val 'thr_mid') (Val 'thr_expo')) -le (LiftAt 17 90) + 1)
Set-Content (Join-Path $data 'presets\LOW.txt') -Encoding utf8 -Value @('# a low-hover type', '# liftoff: 22', 'set roll_srate = 25', 'set thr_mid = 12', 'set thr_expo = 82')
$n0 = $script:sent.Count; $o = Line "$($C.thr_softer) $popt LOW"
Check 'the offline -p path uses the lift-off too' ((Preset 'LOW') -match 'set thr_expo = 90' -and $o.Contains('12 / 82 -> 17 / 90') -and $script:sent.Count -eq $n0)
$o = Line (Again $C.thr_softer 3)
Thr-Band 'NOSUCH'; $builtin = (Thr-Next 12 82 1 4) -join '/'
Check 'and it ends where that lift-off is smoothest, not where the built-in band would' ((Curve) -eq '17/70' -and (Preset 'LOW') -match 'set thr_mid = 17' -and $builtin -ne '17/70')
Set-Content (Join-Path $data 'presets\JMP.txt') -Encoding utf8 -Value @('# a low-hover type', '# liftoff: 26', 'set roll_srate = 25', 'set thr_mid = 12', 'set thr_expo = 62')
$o = Line "$($C.thr_sharper) $popt JMP"; $o2 = Line "$($C.thr_sharper) $popt JMP"
Check 'no step moves lift-off more than 5 on the stick: here stiffer stops after one' ((Preset 'JMP') -match 'set thr_mid = 5' -and (Preset 'JMP') -match 'set thr_expo = 47' -and $o.Contains('12 / 62 -> 5 / 47') -and $o2.Contains((T 'n_limit' (T 'kv_thr'))))
$o = Line "$($C.prof) LOW"
Check 'status -p shows the lift-off power' ($o.Contains((T 'kv_liftoff')) -and $o.Contains((T 'v_power' 22)))
Set-Content (Join-Path $data 'presets\NOC.txt') -Encoding utf8 -Value @('# no throttle curve', 'set roll_srate = 25')
$o = Line "$($C.liftoff) 30 $popt NOC"; $np = [int][Math]::Round((Thr-Power (Thr-Table 43 40) 30) / 10)
Thr-Band 'NOC'; $f0 = Thr-Fit $np
Check 'a type still on the standard start curve gets a fitted curve after its first lift-off, even in 30-50' ((Preset 'NOC') -match "# liftoff: $np" -and (Preset 'NOC') -match "set thr_mid = $($f0[0])" -and (Preset 'NOC') -match "set thr_expo = $($f0[1])" -and $o.Contains("43 / 40 -> $($f0[0]) / $($f0[1])"))
Set-Content (Join-Path $data 'presets\NOC.txt') -Encoding utf8 -Value @('# no throttle curve', 'set roll_srate = 25')
$script:fc = New-FC 'dddd77770000222233334444' 'NOC20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'
$o = Line "$($C.bind) NOC"; $n0 = $script:sent.Count; $o = Line "$($C.liftoff) 30"
Thr-Band 'NOC'; $fit = Thr-Fit 66; $ft = Thr-Table $fit[0] $fit[1]
Check 'with a bound drone the curve it flew with is read, not the profile''s' ((Preset 'NOC') -match '# liftoff: 66' -and $script:sent.Count -eq $n0)
Check 'lift-off outside 30-50 on the type''s curve gives the type a fitted curve' ((Preset 'NOC') -match "set thr_mid = $($fit[0])" -and (Preset 'NOC') -match "set thr_expo = $($fit[1])" -and $o.Contains("43 / 40 -> $($fit[0]) / $($fit[1])") -and $o.Contains((T 'n_setthr')))
Check 'the fitted curve of a heavy type lifts off at 45-50, and at 25-55 with 10 % more or less cargo' ((Thr-Stick $ft 660) -ge 45 -and (Thr-Stick $ft 660) -le 50 -and (Thr-Stick $ft 594) -ge 25 -and (Thr-Stick $ft 726) -le 55)
# the case that happened: a type's curve made for a light reading, flown on a drone still on its builder's curve
Set-Content (Join-Path $data 'presets\HVY.txt') -Encoding utf8 -Value @('# wrong lift-off', '# liftoff: 26', 'set roll_srate = 25', 'set thr_mid = 18', 'set thr_expo = 77')
$script:fc = New-FC 'eeee77770000222233334444' 'HVY20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '25'
$o = Line "$($C.bind) HVY"; $o = Line "$($C.liftoff) 42"
$h = Read-Settings (Join-Path $data 'presets\HVY.txt'); $ht = Thr-Table ([int]$h['thr_mid']) ([int]$h['thr_expo'])
Check 'flown at 42 on the builder''s 100 / 25 is 52 % power, and the type''s 18 / 77 (lift-off 75) is replaced' ((Preset 'HVY') -match '# liftoff: 52' -and $o.Contains('75 ->') -and (Thr-Stick $ht 520) -ge 35 -and (Thr-Stick $ht 520) -le 50)
foreach ($p in 20, 24, 40, 62, 68) { Thr-Band ''; $script:thrLift = 10 * $p; $script:thrCruise = [int][Math]::Round([Math]::Min(17 * $p, 10 * $p + 0.7 * (1000 - 10 * $p))); $f = Thr-Fit $p
    Check "a curve fits a lift-off of $p % power" ($null -ne $f -and $f[3] -ge 350 -and $f[3] -le 500 -and ($p -gt 24 -or $f[3] -le 410) -and ($p -lt 62 -or $f[3] -ge 450)) }
# a type with no file at all: the lift-off number creates it, and it still counts as on the start curve
$script:fc = New-FC 'ffff77770000222233334444' 'NEWT20'
$script:fc.rates.thr_mid = '43'; $script:fc.rates.thr_expo = '40'
$o = Line "$($C.bind) NEWT"; $o = Line "$($C.liftoff) 35"
$nq = [int][Math]::Round((Thr-Power (Thr-Table 43 40) 35) / 10); Thr-Band 'NEWT'; $f1 = Thr-Fit $nq
Check 'a type with no profile yet gets the fitted curve too' ((Preset 'NEWT') -match "# liftoff: $nq" -and (Preset 'NEWT') -match "set thr_mid = $($f1[0])" -and (Preset 'NEWT') -match "set thr_expo = $($f1[1])" -and $o.Contains((T 'n_setthr')))

# the number belongs to the drone that was flown. That one is gone, and the one on the cable holds the builder's curve
function Age([string]$id, [double]$hours) { $then = (Get-Date).AddHours(-$hours); foreach ($f in @(Get-ChildItem (Join-Path $data 'quads') -Filter "*_${id}_*.txt")) { $f.LastWriteTime = $then } }
function On-Cable([string]$id, $mid, $expo) { $script:fc = New-FC "${id}0000222233334444" 'BIRD'; $script:fc.rates.thr_mid = "$mid"; $script:fc.rates.thr_expo = "$expo" }
$flw = Join-Path $data 'presets\FLW.txt'
Set-Content $flw -Encoding utf8 -Value @('# a wrong lift-off, and a curve made for it', '# liftoff: 40', 'set roll_srate = 25', 'set thr_mid = 58', 'set thr_expo = 25')
On-Cable 'f1a10001' 100 70; $o = Line "$($C.bind) FLW"; $o = Line $C.set_thr; Age 'f1a10001' 5
On-Cable 'f1a10002' 100 70; $o = Line "$($C.bind) FLW"; $n0 = $script:sent.Count
$o = Line "$($C.liftoff) 60"; $f6 = Read-Settings $flw; $c6 = "$($f6['thr_mid'])/$($f6['thr_expo'])"; $l6 = Thr-Stick (Thr-Table ([int]$f6['thr_mid']) ([int]$f6['thr_expo'])) 600
Check 'lift-off is read on the curve of the drone flown before, not of the fresh one on the cable' ((Preset 'FLW') -match '# liftoff: 60' -and (Preset 'FLW') -match '# liftoff at: 60 on 58/25' -and $o.Contains((T 'kv_flown')) -and $o.Contains('58 / 25') -and -not (Has $o 'q_flown') -and $script:sent.Count -eq $n0)
Check 'a heavy type then gets a curve that lifts off at 45-50' ($c6 -ne '58/25' -and $l6 -ge 45 -and $l6 -le 50)
$o = Line $C.set_thr
Check 'and set throttle puts it on the drone' ((Curve) -eq $c6)
$was = Preset 'FLW'; On-Cable 'f1a10003' 100 70; $o = Line "$($C.bind) FLW"; $o = Line "$($C.liftoff) 60"
Check 'the same number typed for the next drone changes nothing, though the last one now holds another curve' ((Preset 'FLW') -eq $was -and -not (Has $o 'q_flown'))
On-Cable 'f1a10004' 100 70; $o = Line "$($C.bind) FLW && $($C.liftoff) 60 && $($C.set_thr)"
Check 'bind, set liftoff and set throttle on one line do the same' ((Preset 'FLW') -eq $was -and (Curve) -eq $c6 -and $script:fc.id -eq 'f1a100040000222233334444')
$h = 4; foreach ($i in 'f1a10004', 'f1a10003', 'f1a10002', 'f1a10001') { Age $i $h; $h += 0.1 }   # a few minutes apart, the last one set up is the newest
On-Cable 'f1a10005' 100 70; $o = Line "$($C.bind) FLW"; $o = Line "$($C.liftoff) $([int]$l6)"
Check 'the next flight, on the new curve, gives the same power and the curve stays' ((Preset 'FLW') -match '# liftoff: (59|60|61)\s' -and (Preset 'FLW') -match "set thr_mid = $($f6['thr_mid'])\s" -and (Has $o 'n_liftstays') -and -not (Has $o 'q_flown'))
# two curves in use at once, and no saved power to tell them apart
$two = Join-Path $data 'presets\DUO.txt'; $t2 = @('# two curves in use', 'set roll_srate = 25', 'set thr_mid = 51', 'set thr_expo = 22')
Set-Content $two $t2 -Encoding utf8
On-Cable 'f2a10001' 100 25; $o = Line "$($C.bind) DUO"; $o = Line $C.fix_ctl; Age 'f2a10001' 30
On-Cable 'f2a10002' 100 25; $o = Line "$($C.bind) DUO"; $o = Line $C.set_thr; Age 'f2a10002' 5
On-Cable 'f2a10003' 100 70; $o = Line "$($C.bind) DUO"; $o = Line "$($C.liftoff) 28" @('2')
Check 'two curves in use: it asks which drone was flown, and the one just bound is not offered' ($o.Contains((T 'q_flown' 2)) -and $o.Contains('51 / 22') -and $o.Contains('100 / 25') -and -not $o.Contains('100 / 70') -and (Preset 'DUO') -match '# liftoff: 37' -and (Preset 'DUO') -match '# liftoff at: 28 on 100/25')
Set-Content $two $t2 -Encoding utf8; $o = Line "$($C.liftoff) 38" @('')
Check 'Enter takes the drone set up last' ((Preset 'DUO') -match '# liftoff at: 38 on 51/22')
# a test drone that came back: it is the one set up last, so its own curve is read
On-Cable 'f2a10004' 90 30; $o = Line "$($C.bind) DUO"; $o = Line $C.fix_ctl; Age 'f2a10004' 1
Set-Content $two $t2 -Encoding utf8; $o = Line "$($C.bind) DUO"; $o = Line "$($C.liftoff) 45" @('')
Check 'a test drone bound again after its flight is read on its own curve' ((Preset 'DUO') -match '# liftoff at: 45 on 90/30' -and $o.Contains((T 'v_thisdrone')))
# a light type whose curve lifts off high: softer goes on to the smoothest, it does not stop up there
Thr-Band 'NOSUCH'; $script:thrLift = 220; $script:thrCruise = 374; $m1 = Thr-Next 12 82 1 9; $p1 = Punch $m1[0] $m1[1]; $l1 = LiftAt $m1[0] $m1[1]
$script:thrLift = 600; $script:thrCruise = 880; $m2 = Thr-Next 81 48 1 1; $l2 = LiftAt $m2[0] $m2[1]; Thr-Band 'NOSUCH'
Check 'softer reaches the smoothest curve of a light type, and leaves a heavy one lifting off at 45-50' ($p1 -le 75 -and $l1 -ge 30 -and $l1 -le 45 -and $l2 -ge 44 -and $l2 -le 50)
# profiles saved before the number was kept
Set-Content (Join-Path $data 'presets\OLD.txt') -Encoding utf8 -Value @('# saved by 2.15', '# liftoff: 25', 'set roll_srate = 25', 'set thr_mid = 14', 'set thr_expo = 52')
On-Cable 'f3a10001' 50 0; $o = Line "$($C.bind) OLD"; $o = Line $C.set_thr; Age 'f3a10001' 5
On-Cable 'f3a10002' 50 0; $o = Line "$($C.bind) OLD"; $o = Line "$($C.liftoff) 25"
Check 'an older profile: the old number typed again is still the same power' ((Preset 'OLD') -match '# liftoff: 25\s' -and (Preset 'OLD') -match 'set thr_mid = 14\s' -and (Preset 'OLD') -match '# liftoff at: 25 on 50/0')

# ---------------------------------------------------------------- set rates and set throttle are separate
Set-Content (Join-Path $data 'presets\SPL.txt') -Encoding utf8 -Value @('# rates and a curve', 'set roll_srate = 25', 'set thr_mid = 100', 'set thr_expo = 70')
$script:fc = New-FC 'eeee99990000222233334444' 'SPL20'
$script:fc.rates.thr_mid = '100'; $script:fc.rates.thr_expo = '100'
$o = Line "$($C.bind) SPL"; $n0 = $script:sent.Count
$o = Line $C.fix_ctl
Check 'set rates writes the rates and leaves the throttle curve alone' ((Val 'roll_srate') -eq '25' -and (Val 'thr_expo') -eq '100' -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set thr_') -and $o.Contains((T 'done_ctl')))
$script:fc.rates.roll_srate = '15'; $n0 = $script:sent.Count
$o = Line $C.old_ctl
Check 'the older set controls is set rates now' ((Val 'roll_srate') -eq '25' -and (Val 'thr_expo') -eq '100' -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set thr_'))
$script:fc.rates.roll_srate = '15'; $n0 = $script:sent.Count
$o = Line $C.set_thr
Check 'set throttle writes only the profile''s throttle curve' ((Val 'thr_mid') -eq '100' -and (Val 'thr_expo') -eq '70' -and (Val 'roll_srate') -eq '15' -and $o.Contains('100 / 100 -> 100 / 70') -and $o.Contains((T 'done_thr')) -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set roll_'))
Set-Content (Join-Path $data 'presets\SPL.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$o = Line $C.set_thr
Check 'set throttle on a profile with no curve writes the standard start curve' ((Val 'thr_mid') -eq '43' -and (Val 'thr_expo') -eq '40' -and $o.Contains('100 / 70 -> 43 / 40'))
$script:typed = @{ thr_expo = '55' }; $script:toProfile = $true
$o = Line $C.set_thr_edit
Check 'set throttle -m opens the throttle editor' ($script:opened -contains 'thr_expo=40' -and (Val 'thr_expo') -eq '55')
$script:typed = @{}

# ---------------------------------------------------------------- the newer Betaflight's throttle curve
# From 2025.12 on the curve has a third number, thr_hover, and the older two mean something else. The
# type's curve stays in the older numbers; the drone gets the closest curve of its own kind.
$real = '2026.6.0-rc2 Sep  9 2026 / 18:26:35 (norevision) MSP API: 1.48'
function New-Newer([string]$id, [string]$craft) { $f = New-FC $id $craft; Set-Newer $f $real; return $f }
function Curve3 { return "$(Val 'thr_mid') / $(Val 'thr_hover') / $(Val 'thr_expo')" }
Check 'the newer curve is worked out as the firmware does (numbers done by hand)' (((Thr-Table 30 70 22) -join ' ') -match '^0 99 170 213 246 298 369 45[89] 566 692 837 1000$' -and (Thr-Table 100 25 50)[-1] -eq 500 -and ((Thr-Table 50 0 50) -join ' ') -eq '0 91 182 273 364 455 545 636 727 818 909 1000')
foreach ($p in 25, 30, 39, 50, 62) {
    $script:thrLift = 10 * $p; $script:thrCruise = [int][Math]::Round([Math]::Min(17 * $p, 10 * $p + 0.7 * (1000 - 10 * $p)))
    $f = Thr-Fit $p; $ok = $true
    foreach ($crv in @(@($f[0], $f[1]), (Thr-Next $f[0] $f[1] 1 1), (Thr-Next $f[0] $f[1] -1 1))) {
        $was = Thr-Table @crv; $n = Thr-For $crv $true; $now = Thr-Table @n
        if ($now[-1] -ne 1000 -or [Math]::Abs((Thr-Stick $was (10 * $p)) - (Thr-Stick $now (10 * $p))) -gt 1.5) { $ok = $false }
        for ($s = 0; $s -le 100; $s += 2) { if ([Math]::Abs((Thr-Power $was $s) - (Thr-Power $now $s)) -gt 40) { $ok = $false } }
    }
    Check "lift-off at $p % power: fitted, softer and stiffer keep lift-off, power and full stick on the newer curve" $ok
}
Set-Content (Join-Path $data 'presets\NFW.txt') -Encoding utf8 -Value @('# rates and a curve', 'set roll_srate = 25', 'set thr_mid = 100', 'set thr_expo = 48')
$script:fc = New-Newer 'abab99990000222233334444' 'NFW20'
$o = Line "$($C.bind) NFW"; $was = Preset 'NFW'; Thr-Band 'NFW'; $w3 = Thr-Text (Thr-For @(100, 48) $true)
$o = Line $C.status
Check 'newer firmware prints its status another way: gyro and battery are still read, and the verdict is green' (-not (Has $o 'h_nogyro') -and -not (Has $o 'h_nobatt') -and $o.Contains("8S 4.23 $(T 'unit_v')") -and $o.Contains((T 'good_status')))
$g = $script:fc.gyro; $script:fc.gyro = 'NONE'; $script:fc.volts = 2960; $o = Line $C.status
Check 'newer firmware: a missing gyro and a low battery are still caught' ((Has $o 'h_nogyro') -and $o.Contains((T 'h_batt_low' 8 '3.70')))
$script:fc.gyro = $g; $script:fc.volts = 3381
$n0 = $script:sent.Count; $o = Line $C.fix_ctl
Check 'newer firmware: set rates leaves all three numbers alone' ((Val 'roll_srate') -eq '25' -and (Curve3) -eq '50 / 50 / 0' -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set thr_'))
$o = Line $C.set_thr
Check 'newer firmware: set throttle writes the type''s curve in the drone''s own numbers' ((Curve3) -eq $w3 -and $o.Contains("50 / 50 / 0 -> $w3") -and $o.Contains((T 'done_thr')) -and (Preset 'NFW') -eq $was)
Check 'newer firmware: full stick is full power' ((Thr-Table ([int](Val 'thr_mid')) ([int](Val 'thr_expo')) ([int](Val 'thr_hover')))[-1] -eq 1000)
$o = Line $C.diff
Check 'newer firmware: status -diff shows the arrival curve and the new one' ($o.Contains("50 / 50 / 0 ->  $w3"))
$o = Line $C.restore @('y')
Check 'newer firmware: restore puts all three numbers back' ((Curve3) -eq '50 / 50 / 0')
# a record from before the tool knew thr_hover
$of = Join-Path $data 'quads\orig_abab9999.txt'; Set-Content $of @(Get-Content $of | Where-Object { $_ -notmatch 'thr_hover' }) -Encoding utf8
$o = Line $C.set_thr; $o = Line $C.restore @('y')
Check 'newer firmware: an older arrival record without thr_hover is restored in full too' ((Curve3) -eq '50 / 50 / 0' -and -not ((Get-Content $of -Raw) -match 'thr_hover = (?!50)'))
$script:fc.rates.roll_srate = '15'; $o = Line $C.fix_all
Check 'newer firmware: set rates throttle writes both' ((Val 'roll_srate') -eq '25' -and (Curve3) -eq $w3)
# a new type, from its first flight: lift-off read on the builder's straight curve
$script:fc = New-Newer 'acac99990000222233335555' 'NFL20'
$o = Line "$($C.bind) NFL"; $o = Line $C.fix_ctl; $o = Line $C.yaw_more; $n0 = $script:sent.Count
$o = Line "$($C.liftoff) 25"; Thr-Band 'NFL'; $f = Thr-Fit 25; $w3 = Thr-Text (Thr-For @($f[0], $f[1]) $true)
Check 'newer firmware: set liftoff reads 25 on the straight curve as 25 % power and fits the type''s curve' ((Preset 'NFL') -match '# liftoff: 25' -and (Preset 'NFL') -match "set thr_mid = $($f[0])\s" -and (Preset 'NFL') -match "set thr_expo = $($f[1])\s" -and $o.Contains("-> $w3") -and $script:sent.Count -eq $n0)
$o = Line $C.set_thr; $tt = Thr-Table ([int](Val 'thr_mid')) ([int](Val 'thr_expo')) ([int](Val 'thr_hover'))
Check 'newer firmware: set throttle then lifts off at 35-41, at 25-50 with 10 % more or less cargo' ((Curve3) -eq $w3 -and (Thr-Stick $tt 250) -ge 35 -and (Thr-Stick $tt 250) -le 41 -and (Thr-Stick $tt 225) -ge 25 -and (Thr-Stick $tt 275) -le 50)
$at0 = Thr-Stick $tt 250; $o = Line "$($C.liftoff) $([int]$at0)"
Check 'newer firmware: lift-off read again on the new curve is the same power, and the curve stays' ((Preset 'NFL') -match '# liftoff: 2[456]' -and (Preset 'NFL') -match "set thr_mid = $($f[0])\s")
Set-Mark-Saved 'NFL' 'liftoff' 25
$o = Line $C.thr_softer; Thr-Band 'NFL'; $s1 = Thr-Next $f[0] $f[1] 1 1; $tt = Thr-Table ([int](Val 'thr_mid')) ([int](Val 'thr_expo')) ([int](Val 'thr_hover'))
Check 'newer firmware: throttle softer steps the type''s curve and writes the drone''s numbers' ((Curve3) -eq (Thr-Text (Thr-For $s1 $true)) -and $o.Contains("$w3 -> $(Curve3)") -and (Preset 'NFL') -match "set thr_mid = $($s1[0])\s" -and -not ((Preset 'NFL') -match 'thr_hover') -and [Math]::Abs((Thr-Stick $tt 250) - $at0) -le 6)
# by hand: the drone's three numbers, kept as typed
$script:typed = @{ thr_mid = '30'; thr_hover = '22'; thr_expo = '70' }; $script:toProfile = $true; $script:opened = $null
$o = Line $C.thr_edit; $script:typed = @{}
Check 'newer firmware: throttle -m opens all three numbers and keeps what is typed' ($script:opened.Count -eq 3 -and (Curve3) -eq '30 / 22 / 70' -and (Preset 'NFL') -match 'set thr_hover = 22')
$o = Line "$($C.prof) NFL"
Check 'status -p shows a typed curve with its hover number' ($o.Contains('30 / 22 / 70'))
Check 'the editor refuses a curve without full power at full stick' ((Edit-Check @(@{ key = 'thr_mid'; label = 'm'; min = 0; max = 100; text = '100' }, @{ key = 'thr_hover'; label = 'h'; min = 0; max = 100; text = '50' }, @{ key = 'thr_expo'; label = 'e'; min = 0; max = 100; text = '25' })) -eq (T 'f_thrtop' 50))
$n0 = $script:saves; $o = Line "$($C.bfset) thr_mid=100"
Check 'bfset refuses it too' ($o.Contains((T 'f_thrtop' 22)) -and $script:saves -eq $n0 -and (Curve3) -eq '30 / 22 / 70')
$o = Line "$($C.bfset) thr_hover=24"
Check 'bfset writes thr_hover and keeps the whole curve with the type' ((Curve3) -eq '30 / 24 / 70' -and (Preset 'NFL') -match 'set thr_hover = 24' -and (Preset 'NFL') -match 'set thr_mid = 30\s')
$o = Line "$($C.bfset) thr_hover=24 $popt NFW"; $o2 = Line "$($C.bfset) thr_hover=23 $popt NFL"
Check 'bfset -p: thr_hover only where the profile has one' ($o.Contains((T 'f_bfhover' 'NFW')) -and -not ((Preset 'NFW') -match 'thr_hover') -and (Preset 'NFL') -match 'set thr_hover = 23')
$held = Get-Content (Join-Path $data 'presets\NFL.txt') -Encoding UTF8
$o = Line $C.thr_softer
Check 'newer firmware: softer goes on from a typed curve, back in the older numbers' ($o -match '30 / 24 / 70 -> \d+ / \d+ / \d+' -and -not ((Preset 'NFL') -match 'thr_hover') -and (Curve3) -ne '30 / 24 / 70')
# the same type on 4.5: typed newer numbers are matched back, thr_hover is never sent
Set-Content (Join-Path $data 'presets\NFL.txt') -Encoding utf8 -Value $held
$script:fc = New-FC 'adad99990000222233334444' 'NFL21'; $n0 = $script:sent.Count
$o = Line "$($C.bind) NFL"; $o = Line $C.set_thr; $tt = Thr-Table ([int](Val 'thr_mid')) ([int](Val 'thr_expo'))
Check 'a drone on 4.5 gets its own two numbers from a curve typed on a newer one' ($o.Contains((T 'done_thr')) -and -not (@($script:sent | Select-Object -Skip $n0) -match 'thr_hover') -and [Math]::Abs((Thr-Stick $tt 250) - (Thr-Stick (Thr-Table 30 70 23) 250)) -le 2)
$o = Line "$($C.thr_softer) $popt NFL"
Check 'softer -p on a typed newer curve saves the older numbers' (-not ((Preset 'NFL') -match 'thr_hover') -and $o -match '30 / 23 / 70 -> \d+ / \d+')
$script:fc = New-FC 'aeae99990000222233334444' 'NFW21'
$o = Line "$($C.bind) NFW"; $o = Line $C.set_thr
Check 'a drone on 4.5 gets the type''s curve exactly as before' ((Curve) -eq '100/48')
# a version this tool has not been checked with: the throttle is left alone
$script:fc = New-Newer 'afaf99990000222233334444' 'NFW22'; $script:fc.fw = '2027.3.1 Mar  9 2027 / 18:26:35 (norevision) MSP API: 1.50'
$o = Line "$($C.bind) NFW"; $was = Preset 'NFW'; $no = (T 'f_thrnewer' '2027.3.1'); $n0 = $script:saves
$script:typed = @{ thr_expo = '55' }; $script:opened = @()
foreach ($cmd in $C.set_thr, $C.thr_softer, $C.thr_sharper, $C.thr_edit, $C.set_thr_edit, "$($C.liftoff) 35", "$($C.bfset) thr_mid=90", "$($C.bfset) thr_hover=40", "$($C.bfset) thr_expo=30") {
    $o = Line $cmd
    Check "unknown version: '$cmd' is refused, drone and profile untouched" ($o.Contains($no) -and $script:saves -eq $n0 -and (Curve3) -eq '50 / 50 / 0' -and (Preset 'NFW') -eq $was -and -not $script:opened.Count)
}
$script:typed = @{}; $n0 = $script:sent.Count
$o = Line $C.fix_all
Check 'unknown version: set rates throttle writes the rates, leaves the curve and says so' ((Val 'roll_srate') -eq '25' -and (Curve3) -eq '50 / 50 / 0' -and $o.Contains($no) -and $o -match ": $(T 'done_ctl')  //" -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set thr_'))
$o = Line "$($C.bfset) thr_expo"
Check 'unknown version: the curve can still be looked up' ($o -match 'thr_expo \.+ 0')
$script:fc.fw = ''; $o = Line $C.set_thr
Check 'refused too when the version cannot be read' ($o.Contains((T 'f_thrnewer' '(?)')) -and (Curve3) -eq '50 / 50 / 0')
$script:fc.fw = $real; $script:fc.rates.Remove('thr_hover'); $o = Line $C.set_thr
Check 'refused when a newer version shows no thr_hover' ($o.Contains((T 'f_thrnewer' '2026.6.0-rc2')) -and (Curve) -eq '50/0')
$script:fc.fw = '4.6.0 Apr 28 2024'; $script:fc.rates.thr_hover = '50'; $o = Line $C.set_thr
Check 'refused when an older version shows one' ($o.Contains((T 'f_thrnewer' '4.6.0')) -and (Curve3) -eq '50 / 50 / 0')

# ---------------------------------------------------------------- the newer Betaflight's D pair
# Up to 4.5: d_roll upper, d_min_roll lower. From 2025.12 on: d_roll lower, d_max_roll upper.
# The pretend newer drone has 60 / 70 on roll and 60 / 65 on pitch.
function Pid4([string]$a, [string]$pair = 'd_max') { return "$(Val "p_$a") / $(Val "i_$a") / $(Val "d_$a") / $(Val "${pair}_$a")" }
Set-Content (Join-Path $data 'presets\DMX.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-Newer 'baba11110000222233334444' 'DMX20'; $script:fc.profile.d_max_pitch = '46'; $script:fc.profile.d_pitch = '40'
$o = Line "$($C.bind) DMX"
$o = Line $C.pid_stiffer @('y')
Check 'newer firmware: pid stiffer raises both D numbers with P and I, and shows them' ((Pid4 'roll') -eq '72 / 22 / 66 / 77' -and (Pid4 'pitch') -eq '66 / 22 / 44 / 51' -and $o.Contains('65 / 20 / 60 / 70 -> 72 / 22 / 66 / 77') -and $o.Contains((T 'df_pidmax' (T 'ax_roll').ToLower())) -and (Preset 'DMX') -match '# stiffness: 1')
$o = Line (Again $C.pid_stiffer 2) @('y')
Check 'newer firmware: three steps are 30 % of the original, not compounded' ((Pid4 'roll') -eq '85 / 26 / 78 / 91')
$o = Line (Again $C.pid_softer 2) @('y'); $o = Line $C.diff
Check 'newer firmware: status -diff shows roll and pitch PID with both D numbers, in steps' ($o.Contains('65 / 20 / 60 / 70 ->  72 / 22 / 66 / 77') -and $o.Contains((T 'df_times' 1 (T 'w_stiffer').ToLower())) -and $o.Contains((T 'df_pidmax' (T 'ax_pitch').ToLower())) -and -not $o.Contains((T 'df_pid4' (T 'ax_roll').ToLower())))
$o = Line $C.restore @('y')
Check 'newer firmware: restore puts the PID back' ((Pid4 'roll') -eq '65 / 20 / 60 / 70' -and (Pid4 'pitch') -eq '60 / 20 / 40 / 46')
# a record from before the tool knew d_max: the first listing has it, unless it was at the default (pitch 46 here)
$of = Join-Path $data 'quads\orig_baba1111.txt'; Set-Content $of @(Get-Content $of | Where-Object { $_ -notmatch 'd_max' }) -Encoding utf8
$o = Line $C.fix_ctl; $lvl = "$(Pid4 'roll') $(Pid4 'pitch')"; $o = Line $C.restore @('y')
Check 'newer firmware: set rates applies the level, and an older arrival record is restored in full' ($lvl -eq '72 / 22 / 66 / 77 66 / 22 / 44 / 51' -and (Pid4 'roll') -eq '65 / 20 / 60 / 70' -and (Pid4 'pitch') -eq '60 / 20 / 40 / 46')
# typed by hand on the newer drone, then the type's next drone is on 4.5
$script:typed = @{ d_roll = '50'; d_max_roll = '64' }; $script:toProfile = $true; $script:opened = @()
$o = Line $C.pid_edit
Check 'newer firmware: pid -m opens both D numbers and keeps what is typed' ($script:opened -contains 'd_roll=60' -and $script:opened -contains 'd_max_roll=70' -and (Pid4 'roll') -eq '65 / 20 / 50 / 64' -and (Preset 'DMX') -match 'set d_max_roll = 64' -and -not ((Preset 'DMX') -match 'd_min'))
$o = Line "$($C.prof) DMX"
Check 'status -p shows the typed PID with both D numbers' ($o.Contains('65 / 20 / 50 / 64'))
$script:fc = New-FC 'baba22220000222233334444' 'DMX21'; $n0 = $script:sent.Count
$o = Line "$($C.bind) DMX"; $o = Line $C.fix_ctl
Check 'a drone on 4.5 gets PID typed on a newer one under its own names: the upper D stays the upper' ($o.Contains((T 'done_ctl')) -and (Pid4 'roll' 'd_min') -eq '65 / 20 / 64 / 50' -and (Pid4 'pitch' 'd_min') -eq '60 / 20 / 46 / 40' -and -not (@($script:sent | Select-Object -Skip $n0) -match 'd_max'))
$o = Line $C.pid_stiffer @('y')
Check 'a drone on 4.5: pid stiffer scales from them' ((Pid4 'roll' 'd_min') -eq '72 / 22 / 70 / 55')
# the other way: typed on 4.5, the next drone is on the newer firmware
$script:typed = @{ d_roll = '60'; d_min_roll = '48' }
$o = Line $C.pid_edit; $script:typed = @{}
Check 'typed on 4.5, the profile holds the older names only' ((Preset 'DMX') -match 'set d_min_roll = 48' -and -not ((Preset 'DMX') -match 'd_max'))
$script:fc = New-Newer 'baba33330000222233334444' 'DMX22'; $n0 = $script:sent.Count
$o = Line "$($C.bind) DMX"; $o = Line $C.fix_ctl
Check 'a newer drone gets PID typed on 4.5 under its own names' ($o.Contains((T 'done_ctl')) -and (Pid4 'roll') -eq '72 / 22 / 48 / 60' -and -not (@($script:sent | Select-Object -Skip $n0) -match 'd_min'))
$o = Line $C.pid_softer @('y')
Check 'a newer drone: pid softer scales from them' ((Pid4 'roll') -eq '65 / 20 / 43 / 54')
$new = @{ d_roll = '1'; d_pitch = '1'; d_max_roll = '1'; d_max_pitch = '1' }; $old = @{ d_roll = '1'; d_pitch = '1'; d_min_roll = '1'; d_min_pitch = '1' }
$a = Pid-For ([ordered]@{ d_roll = '40'; d_min_roll = '0'; d_pitch = '40'; d_min_pitch = '45' }) $new; $b = Pid-For ([ordered]@{ d_roll = '40'; d_max_roll = '0'; d_pitch = '40'; d_max_pitch = '40' }) $old
Check 'a D pair that is switched off stays off, at the same D' ("$($a.d_roll) $($a.d_max_roll) $($a.d_pitch) $($a.d_max_pitch)" -eq '40 40 40 40' -and "$($b.d_roll) $($b.d_min_roll) $($b.d_pitch) $($b.d_min_pitch)" -eq '40 40 40 40')
# bfset
$o = Line "$($C.bfset) d_max_roll=75"; $h = Read-Settings (Join-Path $data 'presets\DMX.txt')
Check 'bfset: one D number of a newer drone keeps the whole set with the type, under the newer names' ((Pid4 'roll') -eq '65 / 20 / 43 / 75' -and $h['d_max_roll'] -eq '75' -and $h['d_roll'] -eq '43' -and $h['p_pitch'] -eq '59' -and -not $h.Contains('d_min_roll') -and -not $h.Contains('d_min_pitch'))
$was = Preset 'DMX'; $o = Line "$($C.bfset) d_min_roll=30 $popt DMX"
Check 'bfset -p: refuses the D name the profile does not use' ($o.Contains((T 'f_bfdpair' 'DMX' 'd_max_roll' 'd_min_roll')) -and (Preset 'DMX') -eq $was)
$o = Line "$($C.bfset) d_max_roll=70 $popt DMX"
Check 'bfset -p: takes the one it does use' ((Preset 'DMX') -match 'set d_max_roll = 70')
# records left by a 4.5 drone whose id starts the same are not this drone's
Set-Content (Join-Path $data 'presets\DTW.txt') -Encoding utf8 -Value @('# rates only', 'set roll_srate = 25')
$script:fc = New-FC 'baba44440000222233334444' 'DTW20'; foreach ($k in 'p_roll', 'p_pitch') { $script:fc.profile[$k] = '99' }
$o = Line "$($C.bind) DTW"; $o = Line $C.pid_stiffer @('y'); $rec = Get-Content (Join-Path $data 'quads\pid0_baba4444.txt') -Raw
$script:fc = New-Newer 'baba44440000999988887777' 'DTW21'; $n0 = $script:sent.Count
$o = Line "$($C.bind) DTW"; $o = Line $C.fix_ctl
Check 'the same short id on other firmware: the level is worked from this drone''s own PID, the other record is left alone' ((Pid4 'roll') -eq '72 / 22 / 66 / 77' -and (Get-Content (Join-Path $data 'quads\pid0_baba4444.txt') -Raw) -eq $rec)
$o = Line $C.restore @('y')
Check 'the same short id on other firmware: restore gives back this drone''s own PID' ((Pid4 'roll') -eq '65 / 20 / 60 / 70' -and (Pid4 'pitch') -eq '60 / 20 / 60 / 65')

# ---------------------------------------------------------------- bfset: any open Betaflight setting
Set-Content (Join-Path $data 'presets\RAW.txt') -Encoding utf8 -Value @('# for bfset', 'set roll_srate = 25', 'set thr_mid = 60', 'set thr_expo = 30')
$script:fc = New-FC 'abcd11110000222233334444' 'RAW20'
$n0 = $script:sent.Count; $script:cur = $null
$o = Line "$($C.bfset) pilot_name=BIRD"
Check 'bfset does not write without a bind' ((Has $o 'f_nobind') -and $script:sent.Count -eq $n0)
$o = Line "$($C.bfset) name"
Check 'bfset WORD lists the settings with that word, bound or not, and writes nothing' ($o -match 'craft_name \.+ RAW20' -and $o -match 'pilot_name \.+ -' -and $o -match 'osd_pilot_name_pos' -and -not (@($script:sent | Select-Object -Skip $n0) -match '^set '))
$o = Line "$($C.bfset) provider"; $o2 = Line "$($C.bfset) angle"
Check 'a receiver setting and a custom firmware one are never listed' ($o.Contains((T 'n_bfnone' 'provider')) -and -not $o.Contains('CRSF') -and -not $o2.Contains('angle_custom_gf'))
$o = Line "$($C.bind) RAW"; $n0 = $script:sent.Count; $before = $script:saves
foreach ($k in 'serialrx_provider', 'angle_custom_gf', 'min_check', 'small_angle', 'motor_output_reordering', 'align_board_yaw', 'vtx_power', 'osd_aux_channel', 'rates_type', 'simplified_master_multiplier') {
    $o = Line "$($C.bfset) $k = 1"; Check "bfset refuses $k before the drone is touched" ($o.Contains((T 'f_bflocked' $k)) -and $script:sent.Count -eq $n0) }
$o = Line "$($C.bfset)"; $o2 = Line "$($C.bfset) tpa_rate 50"; $o3 = Line "$($C.bfset) tpa_rate="
Check 'bfset with nothing, with no =, or with no value says how to type it' ((Has $o 'n_bfwhat') -and (Has $o2 'n_bfwhat') -and (Has $o3 'n_bfwhat') -and $script:sent.Count -eq $n0)
$o = Line "$($C.set_raw) roll_srate = 30"
Check 'set NAME = VALUE points to bfset and does not run set rates' ($o.Contains((T 'n_usebfset' 'roll_srate = 30')) -and $script:sent.Count -eq $n0)
$o = Line "$($C.bfset) pilot_name=Bird 7"
Check 'bfset writes pilot_name to this drone' ((Val 'pilot_name') -ceq 'Bird 7' -and $o.Contains('- -> Bird 7') -and (Has $o 'ok_drone_only'))
Check 'a name is never kept with the type' (-not ((Preset 'RAW') -match 'pilot_name'))
$o = Line "$($C.bfset) set tpa_rate = 50"
Check 'a line copied from Betaflight works, and the value is kept with the type' ((Val 'tpa_rate') -eq '50' -and $o.Contains('65 -> 50') -and (Preset 'RAW') -match '(?m)^set tpa_rate = 50\s*$')
$o = Line "$($C.bfset) tpa_rate=500"
Check 'a value the drone refuses: its allowed range is shown, the profile is left alone' ((Has $o 'f_rejected') -and $o.Contains('Allowed range: 0 - 100') -and [regex]::Matches($o, 'set tpa_rate = 500').Count -eq 1 -and (Val 'tpa_rate') -eq '50' -and (Preset 'RAW') -match 'set tpa_rate = 50')
$n0 = $script:saves; $o = Line "$($C.bfset) tpa_rate=4O"
Check 'a mistyped number is caught before it is written' ($o.Contains((T 'f_bfnum' 'tpa_rate' '4O')) -and $script:saves -eq $n0)
$o = Line "$($C.bfset) osd_mah_drawn_pos=1"
Check 'an open setting this drone does not have is said so' ($o.Contains((T 'f_bfabsent' 'osd_mah_drawn_pos')) -and $script:saves -eq $n0)
$o = Line "$($C.bfset) tpa_mode=pd"
Check 'a word value is written' ((Val 'tpa_mode') -eq 'PD' -and (Preset 'RAW') -match 'set tpa_mode = pd')
$o = Line $C.diff
Check 'status -diff shows what bfset changed, with the old value' ($o -match 'tpa_rate \.+ 65 ->  50' -and $o -match 'pilot_name \.+ - ->  Bird 7')
$o = Line "$($C.prof) RAW"
Check 'status -p shows a bfset line of the profile' ($o -match 'tpa_rate \.+ 50')
$o = Line $C.restore @('y')
Check 'restore puts a bfset setting back' ((Val 'tpa_rate') -eq '65' -and (Val 'pilot_name') -eq '-')
$script:fc = New-FC 'abcd22220000222233334444' 'RAW21'
$o = Line "$($C.bind) RAW"; $o = Line $C.fix_ctl; $o2 = Line $C.diff
Check 'set rates gives a bfset setting to the next drone of the type, and status -diff knows its old value' ((Val 'tpa_rate') -eq '50' -and (Val 'pilot_name') -eq '-' -and $o2 -match 'tpa_rate \.+ 65 ->  50')
$o = Line "$($C.bfset) vbat_sag_compensation=100"
Check 'a setting that can take away full power is written with a warning' ((Val 'vbat_sag_compensation') -eq '100' -and (Has $o 'w_bfpower'))
$o = Line "$($C.bfset) thr_expo=35"
Check 'one half of the throttle curve keeps the whole curve with the type' ((Preset 'RAW') -match 'set thr_mid = 50' -and (Preset 'RAW') -match 'set thr_expo = 35')
Set-Stiff-Level 'RAW' 2; $o = Line "$($C.bfset) p_roll=80"; $h = Read-Settings (Join-Path $data 'presets\RAW.txt')
Check 'one PID number keeps the whole set with the type, level back to 0' ((Val 'p_roll') -eq '80' -and $h['p_roll'] -eq '80' -and $h['d_pitch'] -eq '65' -and (Stiff-Level 'RAW') -eq 0)
# the saved profile only
$n0 = $script:sent.Count
$o = Line "$($C.bfset) tpa_rate=40 $popt RAW"
Check 'bfset -p changes only the saved profile and says the value is unchecked' ((Preset 'RAW') -match 'set tpa_rate = 40' -and $o.Contains('50 -> 40') -and (Has $o 'n_bfunchecked') -and $script:sent.Count -eq $n0)
$o = Line "$($C.bfset) tpa $popt RAW"
Check 'bfset WORD -p lists from the saved profile' ($o -match 'tpa_rate \.+ 40' -and $script:sent.Count -eq $n0)
$o = Line "$($C.bfset) pilot_name=A $popt RAW"; $o2 = Line "$($C.bfset) tpa_rate=40 $popt NOSUCH"; $o3 = Line "$($C.bfset) min_check=1000 $popt RAW"
Check 'a name, an unknown profile and a closed setting are refused there' ($o.Contains((T 'f_bfown' 'pilot_name')) -and $o2.Contains((T 'f_nopreset' 'NOSUCH')) -and $o3.Contains((T 'f_bflocked' 'min_check')) -and -not ((Preset 'RAW') -match 'pilot_name|min_check'))
Set-Stiff-Level 'RAW' 1; $o = Line "$($C.bfset) i_roll=33 $popt RAW"; $h = Read-Settings (Join-Path $data 'presets\RAW.txt')
Check 'PID in the profile: the level is worked into the other numbers and goes back to 0' ($h['i_roll'] -eq '33' -and $h['p_roll'] -eq '88' -and (Stiff-Level 'RAW') -eq 0)
$o = Line "$($C.bfset) p_roll=50 $popt SPL"
Check 'PID in a profile with no PID of its own needs the drone' ($o.Contains((T 'f_bfpid' 'SPL')) -and -not ((Preset 'SPL') -match 'p_roll'))
$bad = @($BFOPEN.Keys | Where-Object { $_ -match 'rx|serial|failsafe|servo|arm(?!on)|switch|aux|chann|adjust|check|motor_|pinio|beeper|align|^vtx|telemetry|crsf|(?<!black)box|^gps|dshot_(?!bidir)|3d|runaway|launch' -and $_ -notmatch '^osd_(?!aux|rcch|adjust)' })
Check "nothing about switches, receiver, arming or outputs is open ($($BFOPEN.Count) open)" ($bad.Count -eq 0 -and $BFOPEN.Count -gt 250)

# ---------------------------------------------------------------- info
$script:cur = $null; $script:fc = New-FC 'abcd33330000222233334444' 'INF20'; $n0 = $script:sent.Count
$o = Line $C.info
Check 'info with nothing bound stops before the drone is touched' ((Has $o 'f_nobind') -and $script:sent.Count -eq $n0)
$o = Line "$($C.bind) INF"; $s0 = $script:saves; $n0 = $script:sent.Count; $o = Line $C.info
$old = 'abcd33330000222233334444', 'INF20', 'SIMF405, SIMU', "F40X, 168 $(T 'unit_mhz'), 44 C, $(T 'v_load' 51)", '4.5.0', 'Apr 28 2024, c155f58', 'ICM42688P', 'DPS310', "8000 / 4000 $(T 'unit_hz')", "8S, 33.8 $(T 'unit_v'), $(T 'v_percell' '4.23')", "QUADX, $(T 'v_motors' 4), $(T 'v_propsin')", "DSHOT300, $(T 'v_bidir')", '4/4', 'MAX7456, 30 x 16, AUTO', "5806 $(T 'unit_mhz')", "16 $(T 'unit_mb')", (T 'v_of' '3.8' '16')
$lost = @($old | Where-Object { -not $o.Contains($_) })
Check "info shows what the chip says ($($lost -join ' | '))" ($lost.Count -eq 0 -and $o.Contains(((T 'b_info') -f 'INF abcd3333', '').TrimEnd()))
Check 'info writes nothing and sends only the four reads' ($script:saves -eq $s0 -and ((@($script:sent | Select-Object -Skip $n0)) -join ',') -eq 'status,dshot_telemetry_info,diff all,dump')
Check 'info leaves out what the drone does not have, and never names the receiver or a port' (-not (Has $o 'kv_mag') -and -not (Has $o 'kv_pilot') -and -not $o.Contains('GPS') -and -not ($o -match 'CRSF|UART|RX'))
Check 'every line of info fits the console''s width' (@($o -split "`n" | Where-Object { $_.Length -gt 76 }).Count -eq 0)
$n0 = $script:sent.Count; $o = Line "$($C.bind) INF $($C.opt_info)"; $o2 = Line "$($C.bind) $($C.opt_info) INF"
Check 'bind NAME -info binds and shows the same in one session, in either order' ($o.Contains('SIMF405, SIMU') -and (Has $o 'kv_seen') -and $o.Contains(((T 'b_bound') -f 'INF abcd3333', '').TrimEnd()) -and $o2.Contains('SIMF405, SIMU') -and ($script:sent.Count - $n0) -eq 8 -and -not (Has $o 'n_skipped'))
Check 'bind NAME -info names the firmware and the drone once' ([regex]::Matches($o, '4\.5\.0').Count -eq 1 -and [regex]::Matches($o, 'INF20').Count -eq 1)
$script:fc.master.craft_name = 'A-1-'; $script:fc.master.pilot_name = 'Bird'; $o = Line $C.info
Check 'info shows a pilot name when there is one, and names as they are' ($o -match "$(T 'kv_craft') \.+ A-1-\s" -and $o -match "$(T 'kv_pilot') \.+ Bird\s")
$o = Line "$($C.bind_new) INFNEW $($C.opt_info)"
Check 'bind -n NAME -info saves the new profile and shows the info' ((Test-Path (Join-Path $data 'presets\INFNEW.txt')) -and $o.Contains('SIMF405, SIMU'))
$o = Line "$($C.bind) INF"; Check 'plain bind shows no info' (-not $o.Contains('SIMF405'))
$script:fc.id = 'ffff33330000222233334444'; $o = Line $C.info
Check 'info stops when another drone is on the cable' ($o.Contains((T 'f_otherdrone' 'ffff3333' 'abcd3333')) -and -not $o.Contains('SIMF405'))
$script:fc = New-Newer 'abcd44440000222233334444' 'INF21'; $script:fc.mcu = 'STM32H743'; $script:fc.fw = '4.5.2 (GF 1.0.2) Nov  3 2025 / 09:52:11 (norevision) MSP API: 1.46'; $script:fc.rates.Remove('thr_hover')
$o = Line "$($C.bind) INF $($C.opt_info)"
Check 'a builder''s own mark on the firmware is shown, a missing revision is not' ($o.Contains('4.5.2 (GF 1.0.2)') -and $o.Contains('Nov 3 2025') -and -not $o.Contains('norevision'))
$script:fc = New-Newer 'abcd55550000222233334444' 'INF22'; $script:fc.mcu = 'STM32H743'; $script:fc.mixer = 'OCTOX8'; $script:fc.rpm = @(1, 2, 3, 4, 5, 6, 7, 8); $script:fc.escErr = @(0) * 8
$script:fc.baro = ''; $script:fc.flash = 0; $script:fc.cells = 0; $script:fc.volts = 0; $script:fc.master.acc_calibration = '0,0,0,0'
$o = Line "$($C.bind) INF $($C.opt_info)"
Check 'newer firmware: the same rows, with none / not connected where there is nothing' ($o.Contains("STM32H743, 168 $(T 'unit_mhz'), 44 C") -and $o.Contains("ICM42688P, $(T 'v_uncal')") -and $o.Contains("OCTOX8, $(T 'v_motors' 8)") -and (Has $o 'v_nobatt') -and $o -match "$(T 'kv_baro') \.+ $(T 'v_none')" -and $o -match "$(T 'kv_flash') \.+ $(T 'v_none')" -and $o.Contains((T 'v_of' '3.8' '16')) -and -not (Has $o 'kv_escs'))

# ---------------------------------------------------------------- clear
$n0 = $script:sent.Count; $who = $script:cur.id; $script:cleared = 0; $was = $fancy; $fancy = $true
function Clear-Host { $script:cleared++ }
$o = (Line $C.clear) + (Line 'cls'); $fancy = $was
Check 'clear and cls empty the screen, print nothing, and the drone stays bound' ($script:cleared -eq 2 -and $o -eq '' -and $script:sent.Count -eq $n0 -and $script:cur.id -eq $who)

# ---------------------------------------------------------------- -drone: this drone only
$OD = $C.opt_drone
Set-Content (Join-Path $data 'presets\OWN.txt') -Encoding utf8 -Value @('# rates and a curve', '# stiffness: 1', 'set roll_srate = 25', 'set yaw_rc_rate = 12', 'set yaw_srate = 40', 'set thr_mid = 100', 'set thr_expo = 78')
$own = Preset 'OWN'
$script:fc = New-FC '0d0d11110000222233334444' 'OWN20'; $o = Line "$($C.bind) OWN"; $o = Line $C.fix_all; $arrived = "$(Val 'p_roll') $(Val 'p_pitch')"
$o = Line "$($C.yaw_more) $OD"
Check '-drone: the drone changes, the profile stays, and the screen says so' ((Val 'yaw_rc_rate') -eq '13' -and (Val 'yaw_srate') -eq '44' -and (Preset 'OWN') -ceq $own -and (Has $o 'ok_drone_only') -and -not $o.Contains((T 'ok_remembered' 'OWN')))
$w = $C.yaw_more -split ' '; $o = Line "$($w[0]) $($OD.ToUpper()) $($w[1])"; $o = Line "$OD $($C.yaw_more)"
Check '-drone may stand anywhere, in either case, and each time goes one step on from what the drone holds' ((Val 'yaw_rc_rate') -eq '15' -and (Val 'yaw_srate') -eq '52' -and (Preset 'OWN') -ceq $own)
$o = Line $C.fix_ctl
Check 'set rates puts the type''s values back on that drone' ((Val 'yaw_rc_rate') -eq '12' -and (Val 'yaw_srate') -eq '40' -and (Preset 'OWN') -ceq $own)
Thr-Band 'OWN'; $c1 = Thr-Next 100 78 1 1; $c2 = Thr-Next $c1[0] $c1[1] 1 1
$o = Line "$($C.thr_softer) $OD"; $h1 = Curve; $o = Line "$($C.thr_softer) $OD"
Check 'throttle softer -drone twice is two steps, and the type keeps its curve' ($h1 -eq ($c1 -join '/') -and (Curve) -eq ($c2 -join '/') -and (Preset 'OWN') -ceq $own -and (Has $o 'ok_drone_only'))
$o = Line $C.thr_softer
Check 'without -drone the step is the type''s own again, from the type''s curve' ((Curve) -eq ($c1 -join '/') -and (Preset 'OWN') -match "set thr_mid = $($c1[0])\s" -and $o.Contains((T 'ok_remembered' 'OWN')))
Set-Content (Join-Path $data 'presets\OWN.txt') $own -Encoding utf8 -NoNewline
$b = Pid-Base @{ id = '0d0d1111'; vals = $script:fc.profile }
$o = Line "$($C.pid_stiffer) $OD" @('y'); $l2 = Val 'p_roll'; $o = Line "$($C.pid_stiffer) $OD" @('y')
Check 'pid stiffer -drone twice: levels 2 and 3 on the drone, level 1 stays with the type' ($l2 -eq "$((Pid-Wanted $b 2)['p_roll'])" -and (Val 'p_roll') -eq "$((Pid-Wanted $b 3)['p_roll'])" -and $o.Contains('+2 -> +3') -and (Preset 'OWN') -ceq $own)
$was = Val 'p_roll'; $o = Line "$($C.pid_softer) $OD" @('n')
Check 'pid -drone still asks, and no means no' ((Val 'p_roll') -eq $was -and (Has $o 'n_nothing'))
$o = (Line "$($C.sticks_on) $OD") + (Line "$($C.hor_on) $OD")
Check 'sticks and horizon -drone: shown on this drone, no choice kept with the type' ((Val 'osd_stick_overlay_left_pos') -eq '14567' -and ([int](Val 'osd_ah_pos') -band 0x3800) -eq 0x3800 -and (Preset 'OWN') -ceq $own)
$o = Line "$($C.bfset) deadband=9 $OD"
Check 'bfset -drone writes the drone and not the profile' ((Val 'deadband') -eq '9' -and (Preset 'OWN') -ceq $own -and (Has $o 'ok_drone_only'))
$o = Line "$($C.fix_ctl) $OD"
Check 'set rates -drone is set rates: it never changed the profile' ((Val 'yaw_srate') -eq '40' -and (Preset 'OWN') -ceq $own)
$n0 = $script:sent.Count; $said = @()
foreach ($l in "$($C.yaw_more) $OD $popt OWN", "$($C.bfset) deadband=5 $popt OWN $OD", "$($C.liftoff) 40 $OD", "$($C.bind) OWN $OD", "$($C.motors) $OD", "$($C.rem) OWN $OD", "$($C.restore) $OD", "$($C.status) $OD") { $said += [int](Has (Line $l @('y')) 'n_dwhat') }
Check '-drone where it means nothing is refused: nothing is sent, saved or removed' (($said -join '') -eq '11111111' -and $script:sent.Count -eq $n0 -and (Preset 'OWN') -ceq $own)
Check 'inside quotes it is part of the name' ((Take-Own "$($C.bind) `"A $OD`"") -eq "$($C.bind) `"A $OD`"" -and -not $script:droneOnly)
$o = Line "$($C.yaw_more) $OD && $($C.roll_more)"
Check 'in a line joined with && it goes for its own command only' ((Val 'yaw_srate') -eq '44' -and (Val 'roll_srate') -eq '28' -and (Preset 'OWN') -match 'set roll_srate = 28' -and (Preset 'OWN') -match 'set yaw_srate = 40\s' -and (Has $o 'n_own'))
Set-Content (Join-Path $data 'presets\OWN.txt') $own -Encoding utf8 -NoNewline
$before = $script:saves; $o = Line "$($C.fix_ctl) && $($C.yaw_more) $OD && $($C.liftoff) 40 $OD"
Check 'one refused -drone in such a line and none of it runs' ($script:saves -eq $before -and (Has $o 'n_linenot') -and (Preset 'OWN') -ceq $own)
$o = Line "$($C.fix_ctl) | $($C.yaw_more) $OD | $($C.roll_more)"
Check 'in a line joined with | too, and the next command is remembered again' ((Val 'yaw_srate') -eq '44' -and (Preset 'OWN') -match 'set yaw_srate = 40\s' -and (Preset 'OWN') -match 'set roll_srate = 28')
$script:fc = New-FC '0d0d22220000222233334444' 'NEW20'; $o = Line "$($C.bind) OWNEW"; $o = Line "$($C.yaw_more) $OD"
Check 'a type with no profile yet does not get one from -drone' ((Has $o 'ok_drone_only') -and -not (Test-Path (Join-Path $data 'presets\OWNEW.txt')))
Set-Content (Join-Path $data 'presets\OWN.txt') $own -Encoding utf8 -NoNewline
$script:fc = New-Newer '0d0d33330000222233334444' 'OWN20'; $o = Line "$($C.bind) OWN"; $o = Line $C.set_thr; $t0 = Curve3
Thr-Band 'OWN'; $o = Line "$($C.thr_softer) $OD"; $t1 = Curve3; $x1 = Thr-Text (Thr-For $c1 $true); $o = Line "$($C.thr_softer) $OD"; $t2 = Curve3
$p0, $p1, $p2 = @($t0, $t1, $t2 | ForEach-Object { $n = [int[]]($_ -split ' / '); $tb = Thr-Table $n[0] $n[2] $n[1]; (Thr-Power $tb (Thr-Stick $tb 500)) | Out-Null; $mx = 0; for ($q = Thr-Stick $tb 500; $q -lt (Thr-Stick $tb 850) - 10; $q += 2) { $mx = [Math]::Max($mx, (Thr-Power $tb ($q + 10)) - (Thr-Power $tb $q)) }; $mx })
Check 'newer firmware: throttle softer -drone steps on from what the drone holds, softer each time' ($t1 -eq $x1 -and $t2 -ne $t1 -and $p1 -lt $p0 -and $p2 -lt $p1 -and (Preset 'OWN') -ceq $own)

# ---------------------------------------------------------------- an answer that comes back in part
# $halves: how the next answers are cut, one per visit; the last one marked ! goes on for ever
$script:halves = @(); $script:lose = $false; ${function:Whole-BF} = ${function:Run-BF}; function Busy([int]$ms) { $script:waits += $ms }
function Run-BF([string[]]$commands, [bool]$save) {
    $o = Whole-BF $commands ($save -and -not $script:lose); $how = ''
    if (-not $save -and $script:halves.Count) { $how = $script:halves[0]; if ($how -notlike '*!') { $script:halves = @($script:halves | Select-Object -Skip 1) } }
    switch ($how.TrimEnd('!')) {
        'nodump' { return $o.Substring(0, $o.IndexOf("`n# dump")) + "`n# " }   # as on 2026-10-15: the first half whole, its prompt, then nothing
        'first'  { return $o.Substring(0, [int]($o.IndexOf("`n# dump") / 2)) }
        'mid'    { return $o.Substring(0, $o.IndexOf("`nset p_pitch", $o.IndexOf("`n# dump"))) }
        'prompt' { return $o.TrimEnd(' ', '#') }
        'blank'  { return '' }
    }
    return $o }
Set-Content (Join-Path $data 'presets\HLF.txt') -Encoding utf8 -Value @('# rates, a PID level and both OSD choices', '# stiffness: 1', '# sticks: on', '# horizon: on', 'set roll_srate = 25', 'set yaw_srate = 15', 'set deadband = 4')
$hlf = Preset 'HLF'
function New-Half-Drone([string]$id = 'a1f00000', [string[]]$cuts = @()) { $script:halves = @(); $script:cur = $null; $script:fc = New-FC "${id}0222233334444" 'HLF20'; Set-Content (Join-Path $data 'presets\HLF.txt') $hlf -Encoding utf8 -NoNewline; $o = Line "$($C.bind) HLF"; $script:halves = $cuts; $script:runs = 0; $script:waits = @() }
New-Half-Drone; $o = Line $C.fix_ctl; $whole = Fc-Text
Check 'a whole answer is read once: set rates is three visits, as before' ($script:runs -eq 3 -and -not (Has $o 'w_part') -and (Val 'osd_stick_overlay_left_pos') -eq '14567' -and (Val 'p_roll') -ne '65')
$miss = @(); foreach ($how in 'nodump', 'first', 'mid', 'prompt', 'blank') {
    New-Half-Drone 'a1f00000' @($how); $o = Line $C.fix_ctl
    if (-not ($script:runs -eq 4 -and (Fc-Text) -eq $whole -and (Has $o 'w_part') -and (Has $o 's_again') -and $o.Contains((T 'ok_confirmed' '').Trim().Split(' ')[-1]))) { $miss += $how }
}
Check "an answer cut anywhere is read again, and set rates then writes everything it should ($($miss -join ', '))" (-not $miss.Count)
New-Half-Drone 'a1f00000' @('nodump'); $o = Line $C.fix_ctl
Check 'the second reading waits for the restart like any other visit' (($script:waits -join ' ') -eq '2000 3000 2000 3000 2000 3000')
$script:halves = @('nodump', 'mid'); $script:cur = $null; $script:fc = New-FC 'a1f111110222233334444' 'HLF20'; $script:runs = 0; $o = Line "$($C.bind) HLF"
$rec = Get-Content (Join-Path $data 'quads\orig_a1f11111.txt')
Check 'bind on the drone of 2026-10-15: read until whole, and its record of how it arrived is full' ($script:runs -eq 3 -and $script:cur.id -eq 'a1f11111' -and $rec -contains 'set roll_srate = 15' -and $rec -contains 'set p_roll = 65')
$script:halves = @('nodump!'); $script:cur = $null; $script:fc = New-FC 'a1f222220222233334444' 'HLF20'; $script:runs = 0; $o = Line "$($C.bind) HLF"
Check 'three part answers in a row: bind stops, says why, binds nothing and records nothing' ($script:runs -eq 3 -and $null -eq $script:cur -and $o.Contains((Local-Error 'The drone answered only in part.')) -and -not @(Get-ChildItem (Join-Path $data 'quads') -Filter '*a1f22222*').Count)
$miss = @(); foreach ($l in $C.fix_ctl, $C.set_thr, $C.yaw_more, $C.thr_softer, $C.pid_stiffer, $C.sticks_off, $C.hor_off, $C.restore, "$($C.set_name) Owl", "$($C.bfset) deadband=9", "$($C.yaw_more) && $($C.roll_more)", $C.status, $C.diff, $C.info) {
    New-Half-Drone 'a1f00000' @('nodump!'); $t0 = Fc-Text; $before = $script:saves; $o = Line $l @('y')
    if ($script:saves -ne $before -or $script:runs -ne 3 -or (Fc-Text) -ne $t0 -or (Preset 'HLF') -cne $hlf -or -not $o.Contains((Local-Error 'The drone answered only in part.'))) { $miss += $l }
}
Check "and no command goes on with half a reading: nothing written, no profile changed ($($miss -join ', '))" (-not $miss.Count)
New-Half-Drone 'a1f00000' @('', 'nodump'); $o = Line $C.yaw_more
Check 'a reading back that comes in part is read again and the change is confirmed' ($script:runs -eq 4 -and (Has $o 'w_part') -and (Val 'yaw_srate') -eq '19' -and (Preset 'HLF') -match 'set yaw_srate = 19')
New-Half-Drone 'a1f00000' @('', 'nodump!'); $o = Line $C.yaw_more
Check 'one that never comes whole is not confirmed: said so, and the profile stays' ($script:runs -eq 5 -and (Has $o 'b_problems') -and (Preset 'HLF') -cne ($hlf -replace 'yaw_srate = 15', 'yaw_srate = 19') -and (Preset 'HLF') -ceq $hlf)
New-Half-Drone 'a1f00000' @('nodump'); $before = $script:saves; $o = Line "$($C.fix_ctl) && $($C.yaw_more)"
Check 'a && line reads again too, and is still one save' ($script:runs -eq 4 -and $script:saves -eq $before + 1 -and (Val 'yaw_srate') -eq '19' -and (Val 'osd_stick_overlay_left_pos') -eq '14567')
Check 'the end is known on a real board''s line ends, and the word save elsewhere is not it' ((Whole-Answer "diff all`r`n# save configuration`r`nsave`r`n# dump`r`nrateprofile 0`r`n`r`n# rateprofile 0`r`nset thr_mid = 50`r`n`r`n# ") -and -not (Whole-Answer "diff all`r`n# save configuration`r`n# dump`r`nrateprofile 0`r`nset thr_mid = 50`r`n`r`n# "))

# ---------------------------------------------------------------- undo
Set-Content (Join-Path $data 'presets\UND.txt') -Encoding utf8 -Value @('# rates, a curve and the OSD choices', '# stiffness: 1', '# sticks: off', '# sound: off', '# liftoff: 40', 'set roll_rc_rate = 5', 'set roll_srate = 25', 'set yaw_rc_rate = 8', 'set yaw_srate = 15', 'set thr_mid = 97', 'set thr_expo = 55')
Set-Content (Join-Path $data 'presets\UNE.txt') -Encoding utf8 -Value @('# another type', 'set roll_rc_rate = 5', 'set roll_srate = 18')
$und = Profile-Bytes
function Und-Files { $p = Profile-Bytes; return (($p.Keys | Sort-Object | ForEach-Object { "$_$($p[$_])" }) -join '|') }
function Und-Drone { return (Fc-Text) -replace ' beeps=\w+$' }   # undo leaves the beeps alone
function New-Undo-Drone([string]$type = 'UND', [switch]$Newer, [string]$id = 'b2e00000') {
    foreach ($f in [IO.Directory]::GetFiles($presets, '*.txt')) { if (-not $und.Contains([IO.Path]::GetFileName($f))) { [IO.File]::Delete($f) } }
    foreach ($f in $und.Keys) { [IO.File]::WriteAllBytes((Join-Path $presets $f), [Convert]::FromBase64String($und[$f].Substring(1))) }
    $script:cur = $null; $script:undo = $null; $script:halves = @(); $script:typed = @{}
    if ($Newer) { $script:fc = New-Newer "${id}0222233334444" 'UND20' } else { $script:fc = New-FC "${id}0222233334444" 'UND20' }
    if ($type) { $o = Line "$($C.bind) $type" }
    $script:fc.rates.roll_srate = '19'; $script:fc.profile.p_pitch = '77'; $script:fc.master.craft_name = 'UND 7'   # tuned since: restore has work
    $script:runs = 0; $script:sent = @($script:sent) }
$C.undo_one = @($C.fix_ctl, $C.set_thr, $C.fix_all, "$($C.set_name) Owl", $C.sticks_on, $C.hor_on, $C.yaw_more, $C.roll_less, $C.pr_less, (Again $C.yaw_more 3), $C.thr_softer, $C.thr_sharper, $C.pid_stiffer, $C.pid_softer, $C.restore,
    "$($C.bfset) tpa_rate=50", "$($C.bfset) p_roll=50", "$($C.bfset) pilot_name=Kite", "$($C.liftoff) 20", $C.edit, $C.pid_edit, $C.thr_edit, $C.yaw_edit, "$($C.yaw_more) $OD", "$($C.pid_stiffer) $OD", "$($C.thr_softer) $OD", "$($C.bfset) deadband=9 $OD",
    "$($C.roll_more) $popt UNE", "$($C.pid_stiffer) $popt UND", "$($C.thr_softer) $popt UND", "$($C.liftoff) 60 $popt UND", "$($C.bfset) tpa_rate=40 $popt UNE", "$($C.rem) UNE",
    "$($C.fix_ctl) && $($C.yaw_more) && $($C.thr_softer) && $($C.sticks_on)", "$($C.bind) UNE && $($C.fix_all) && $($C.roll_more)", "$($C.yaw_more) $popt UND && $($C.roll_more) $popt UNE")
foreach ($way in @{ name = 'on Betaflight 4.5'; type = 'UND' }, @{ name = 'on 2026.6'; type = 'UND'; newer = $true }, @{ name = 'for a type with no profile yet'; type = 'UNF' }) {
    $miss = @(); $idle = @(); $n = 0
    foreach ($l in $C.undo_one) {
        New-Undo-Drone $way.type -Newer:([bool]$way.newer); $script:typed = @{ roll_srate = '300'; yaw_srate = '310'; p_roll = '44'; thr_expo = '33' }; $script:toProfile = $true
        $d0 = Und-Drone; $f0 = Und-Files; $o = Line $l @('y')
        $moved = (Und-Drone) -ne $d0 -or (Und-Files) -cne $f0; if (-not $moved) { $idle += $l; continue }
        $n++; $o = Line $C.undo
        if ((Und-Drone) -cne $d0 -or (Und-Files) -cne $f0 -or -not $o.Contains((T 'b_undone' '@' '').Split('@')[1].Substring(0, 12)) -or $null -ne $script:undo) { $miss += $l }
    }
    Check "undo $($way.name): after each of $n commands the drone and every profile are exactly as before ($($miss -join ' ; '))" (-not $miss.Count -and $n -ge 30)
    if ($Show) { Write-Host "    changed nothing here: $($idle -join ' ; ')" }
}
New-Undo-Drone; $script:typed = @{}; $o = Line $C.undo
Check 'undo with nothing changed says so and leaves the drone alone' ((Has $o 'n_noundo') -and $script:runs -eq 0)
$o = Line $C.yaw_more; $d1 = Und-Drone; $f1 = Und-Files; $o = Line $C.roll_more; $o = Line $C.status; $script:runs = 0; $o = Line $C.undo
Check 'undo takes back the last change only, whatever was only looked at since' ((Und-Drone) -eq $d1 -and (Und-Files) -ceq $f1 -and $script:runs -eq 3 -and $o.Contains($C.roll_more))
Check 'it shows what goes back to what' ($o.Contains('220') -and $o.Contains('190') -and $o.Contains((T 'ok_undofile' 'UND')))
$script:runs = 0; $o = Line $C.undo
Check 'a second undo has nothing left: one step' ((Has $o 'n_noundo') -and (Und-Drone) -eq $d1 -and $script:runs -eq 0)
$miss = @(); foreach ($l in "$($C.bfset) tpa_rate=500", $C.pid_stiffer, "$($C.roll_more) && $($C.bfset) tpa_rate=500", "$($C.bfset) yaw_srate=19", $C.unknown, $C.motors, "$($C.bind) UND", "$($C.bind_new) UNG") {
    New-Undo-Drone; $d0 = Und-Drone; $o = Line $C.yaw_more; $o = Line $l @('n'); $o = Line $C.undo; if ((Und-Drone) -ne $d0 -or (Preset 'UND') -notmatch 'yaw_srate = 15') { $miss += $l } }
Check "a command that was refused, declined or changed nothing does not take its place ($($miss -join ' ; '))" (-not $miss.Count)
New-Undo-Drone; $o = Line $C.yaw_more; $script:lose = $true; $o = Line $C.roll_more; $script:lose = $false; $said = Has $o 'b_problems'; $o = Line $C.undo
Check 'nor does a write the drone did not keep' ($said -and (Val 'yaw_srate') -eq '15' -and (Preset 'UND') -match 'yaw_srate = 15')
New-Undo-Drone; $o = Line "$($C.bind_new) UNG"
Check 'and a profile made by bind -n is not taken away' (Test-Path (Join-Path $presets 'UNG.txt'))
New-Undo-Drone; $o = Line "$($C.bind_new) UNG"; $g = Preset 'UNG'; New-Undo-Drone; $o = Line "$($C.bind_new) UNG && $($C.yaw_more)"; $g1 = Preset 'UNG'; $o = Line $C.undo
Check 'a change made in one line with bind -n goes back to the new profile, not to none' ($g1 -cne $g -and (Preset 'UNG') -ceq $g -and (Val 'yaw_srate') -eq '15')
New-Undo-Drone; $o = Line $C.yaw_more; $f1 = Und-Files; $mine = $script:fc; $script:fc = New-FC 'b2e000009999888877776666' 'TWIN'; $o = Line "$($C.bind) UND"; $script:runs = 0; $o = Line $C.undo
Check 'another drone bound, even one with the same short id: refused before it is touched' ($o.Contains((T 'f_undodrone' 'b2e00000')) -and $script:runs -eq 0 -and (Und-Files) -ceq $f1)
$script:fc = $mine; $o = Line "$($C.bind) UND"; $o = Line $C.undo
Check 'back on the right drone it still works' ((Val 'yaw_srate') -eq '15' -and (Preset 'UND') -match 'yaw_srate = 15')
New-Undo-Drone; $o = Line $C.yaw_more; $f1 = Und-Files; $mine = $script:fc; $script:fc = New-FC 'c3e000009999888877776666' 'OTHER'; $before = $script:saves; $o = Line $C.undo
Check 'another drone on the cable: refused, nothing written, the profile stays' ($o.Contains((T 'f_otherdrone' 'c3e00000' 'b2e00000')) -and $script:saves -eq $before -and (Und-Files) -ceq $f1)
$script:fc = $mine; $script:swapTo = New-FC 'c3e000009999888877776666' 'OTHER'; $script:swapIn = 1; $o = Line $C.undo
Check 'the cable moved between reading and writing: nothing written to the other drone, and undo can be typed again' ($script:saves -eq $before -and (Und-Files) -ceq $f1 -and $script:undo)
$script:fc = $mine; $o = Line $C.undo
Check 'typed again on the right one it goes back' ((Val 'yaw_srate') -eq '15' -and (Preset 'UND') -match 'yaw_srate = 15')
New-Undo-Drone; $d0 = Und-Drone; $f0 = Und-Files; $script:halves = @('', 'nodump!'); $o = Line $C.yaw_more; $was = Val 'yaw_srate'; $said = Has $o 'b_problems'; $script:halves = @(); $o = Line $C.undo
Check 'a write that was not confirmed is taken back too' ($said -and $was -eq '19' -and (Und-Drone) -eq $d0 -and (Und-Files) -ceq $f0)
New-Undo-Drone; $d0 = Und-Drone; $f0 = Und-Files; $o = Line $C.yaw_more; $f1 = Und-Files; $script:halves = @('', 'nodump!'); $o = Line $C.undo; $f2 = Und-Files; $said = Has $o 'b_problems'; $script:halves = @(); $o2 = Line $C.undo
Check 'an undo that is not confirmed says so and keeps the profile; the next one finishes it' ($said -and $f2 -ceq $f1 -and (Und-Drone) -eq $d0 -and (Und-Files) -ceq $f0 -and $null -eq $script:undo)
New-Undo-Drone; $o = Line $C.yaw_more; Add-Content (Join-Path $presets 'UND.txt') '# by hand' -Encoding utf8; $d1 = Und-Drone; $f1 = Und-Files; $script:runs = 0; $o = Line $C.undo
Check 'a profile something else has changed since is not overwritten, and the drone is left too' ($o.Contains((T 'f_undofile' 'UND')) -and (Und-Files) -ceq $f1 -and (Und-Drone) -eq $d1 -and $script:runs -eq 0)
New-Undo-Drone; $script:cur = $null; $f0 = Und-Files; $o = Line "$($C.roll_more) $popt UND"; $script:runs = 0; $o = Line $C.undo
Check 'a change to a saved profile only is undone with no bind and no drone' ((Und-Files) -ceq $f0 -and $script:runs -eq 0 -and $o.Contains('-> 50 / 250') -and $null -eq $script:undo)
New-Undo-Drone; $o = Line "$($C.pid_stiffer) $popt UND" @('y'); $o = Line $C.undo; $o2 = Line "$($C.liftoff) 60 $popt UND"; $o2 = Line $C.undo
Check 'a PID level and a lift-off number kept in the profile only: it shows them going back' ($o.Contains('+2 -> +1') -and $o2.Contains("-> $(T 'v_power' '40')"))
New-Undo-Drone; $d0 = Und-Drone; $o = Line "$($C.yaw_more) | $($C.roll_more) | $($C.undo) | $($C.status)"
Check 'in a line joined with | it takes back the command before it' ((Val 'yaw_srate') -eq '19' -and (Val 'roll_srate') -eq '19' -and $o.Contains((T 'r_undo' $C.roll_more)))
$before = $script:saves; $o = Line "$($C.yaw_more) && $($C.undo)"; $o2 = Line "$($C.undo) $OD"
Check 'with && or -drone it is refused before anything runs' ((Has $o 'n_linenot') -and (Has $o2 'n_dwhat') -and $script:saves -eq $before)
New-Undo-Drone; $script:fc.beeps = $true; $o = Line $C.fix_ctl; $o = Line $C.undo
Check 'the beeps stay as set rates left them, and it says so' (-not $script:fc.beeps -and (Has $o 'n_undobeeps'))
New-Undo-Drone; $o = Line $C.pid_stiffer @('y'); $p1 = Val 'p_roll'; $o = Line $C.undo; $o = Line $C.pid_stiffer @('y')
Check 'the same command after undo gives the same result' ((Val 'p_roll') -eq $p1)
New-Undo-Drone; $o = Line "$($C.set_name) und 7"; $was = Val 'craft_name'; $o = Line $C.undo
Check 'a name changed only in upper and lower case goes back too' ($was -ceq 'und 7' -and (Val 'craft_name') -ceq 'UND 7')
$C.Remove('undo_one')
$script:halves = @(); ${function:Run-BF} = ${function:Whole-BF}; function Busy([int]$ms) { }

# ---------------------------------------------------------------- the safety limit
# everything the console ever sent must pass bf.ps1's own guard
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'bf.ps1'), [ref]$null, [ref]$null)
$assign = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$forbidden' }, $true)
$forbidden = Invoke-Expression $assign.Right.Extent.Text
$blocked = @($script:sent | Sort-Object -Unique | Where-Object { $_.Trim() -match $forbidden })
Check "none of the $(@($script:sent | Sort-Object -Unique).Count) distinct commands sent is refused by bf.ps1" ($blocked.Count -eq 0)
Check 'nothing bfset opens is refused by bf.ps1' (@($BFOPEN.Keys | Where-Object { "set $_ = 1" -match $forbidden }).Count -eq 0)
Check 'bf.ps1 still refuses switch, channel and failsafe commands' (('aux 0 0 0 900 2100 0 0' -match $forbidden) -and ('set failsafe_delay = 5' -match $forbidden) -and ('rxfail 3 h' -match $forbidden) -and ('beacon RX_LOST' -match $forbidden) -and ('beeper RX_LOST' -match $forbidden) -and -not ('beeper ALL' -match $forbidden) -and ('defaults' -match $forbidden))
$shipped = @(Get-ChildItem (Join-Path $repo 'presets') -Filter '*.txt' | ForEach-Object { Get-Content $_.FullName } | Where-Object { $_ -and $_ -notmatch '^\s*#' })
Check "all $($shipped.Count) lines of the shipped settings files are plain 'set' lines the guard allows" (@($shipped | Where-Object { $_ -notmatch '^set \w+ = \S+$' -or $_ -match $forbidden }).Count -eq 0)

[IO.Directory]::Delete($data, $true)
Write-Host ''
Write-Host ("  {0}: {1} passed, {2} failed" -f $Lang, $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit $script:fail
