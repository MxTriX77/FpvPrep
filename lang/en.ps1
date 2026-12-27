# English text and command words for fpv.ps1. Returns one table.
# Keys starting with rx_ are regular expressions matched against the lower-cased input line.
@{
    # ---- marks, prompts, units
    st_ok = ' OK '; st_warn = 'WARN'; st_fail = 'FAIL'
    yn = '[Y/N]'; yes_rx = '^\s*[Yy]'
    sec = '{0:0.0} s'; unit_rpm = 'rpm'; unit_dps = 'deg/s'; unit_v = 'V'; unit_hz = 'Hz'; unit_mhz = 'MHz'; unit_mb = 'MB'; unit_gb = 'GB'

    # ---- command words
    rx_bind   = '^(bind|connect|connected)(\s+|$)'
    rx_fix    = '^(set|fix)(\s+|$)'
    rx_bfset = '^bfset(\s+|$)'
    rx_fix_short = '^(controls|rates)(\s+|$)'
    rx_name = '^(name)(\s+|$)'
    rx_sticks = '^(sticks?)(\s+|$)'; rx_on = '\b(on|show)\b'; rx_off = '\b(off|hide)\b'
    rx_horizon = '^(horizon([\s_]*bar)?)(\s+|$)'
    rx_and = '&&'; rx_then = '\|'   # between commands on one line: one shared save, one after the other
    rx_help   = '^(help|\?)$'
    rx_status = '^(status)\b'
    rx_clear = '^(clear|cls)$'
    rx_info = '^(info)$'
    rx_diff = '(^|\s)-?-?(diff|d)(\s|$)'
    rx_restore = '^(restore)$'
    rx_undo = '^(undo)$'
    rx_remove = '^(rm|rem|remove|del|delete)(\s+|$)'
    rx_exit   = '^(exit|quit|q)$'
    rx_motor  = 'motor'
    rx_full   = 'full|long'
    rx_quiet_flag = '(--)?(quiet|silent)[\s_-]*(motors?|check)'
    rx_full_flag  = '(--)?full[\s_-]*(motors?|check)'
    rx_flag_strip = '(--)?(quiet|silent|full|no)[\s_-]*(motors?|check)|--bf'
    rx_ctl = 'control|rates?|sticks?'
    rx_setthr = '\b(throttle|thr)\b'
    rx_yaw = '\b(yaw)\b'; rx_pitch = '\b(pitch)\b'; rx_roll = '\b(roll)\b'
    rx_more = '\b(more|faster|sharper|higher|up)\b'
    rx_less = '\b(less|slower|softer|lower|down)\b'

    # ---- build: the folder and launcher of this language's release
    release = @{ folder = 'CONFIGURATOR'; launcher = 'CONFIG.cmd' }

    # ---- start screen
    banner = @(
        @('  FPVPREP {1}', 'White', '  --  Betaflight pre-flight utility', 'Gray'),
        @('  build {0}   link to the drone: USB, 115200 baud, 8N1', 'DarkGray'),
        @('', 'DarkGray'),
        @('  writes flight feel only. switches, channels, failsafe: never written.', 'DarkYellow')
    )
    kv_saved = 'saved settings'; kv_last = 'last quad'
    warn_bf = '[!!] keep the Betaflight program closed'
    note_help = 'help - commands'
    mock_bar = 'MOCK  //  pretend drone  //  nothing is read from or written to USB'
    mock_note = 'each  status  goes round: healthy, with remarks, faulty'

    # ---- shared steps and failures
    s_find = 'acquiring drone on USB'
    f_nousb = 'no drone on USB. Re-seat the cable and try again.'
    w_part = 'the drone answered only in part'
    s_again = 'reading it again'
    f_noread = 'could not read the drone. Re-plug it and retry; if the Betaflight program is open, close it.'
    f_unknowncmd = 'unknown command. type  help'
    # several commands on one line
    f_lineempty = 'a command is missing next to && or |'
    f_lineunknown = 'unknown command:  {0}'
    f_linebad = 'not complete:  {0}'
    f_lineexit = 'works only on its own:  {0}'
    f_lineand = '&& joins only commands that change settings. this one goes with | :  {0}'
    n_linenot = 'nothing was run.'
    n_linestop = 'stopped. not run:  {0}'
    n_batchstop = 'stopped at:  {0}.  nothing was written, to the drone or the profile.'
    n_batchnone = 'none of the group was saved on the drone.'
    n_batchkeep = 'no profile was changed.'
    kv_id = 'drone id'; kv_craft = 'calls itself'; kv_fw = 'firmware'; kv_seen = 'bound before'
    seen_yes = 'YES'; seen_no = 'no - new drone'
    kv_drone = 'drone'
    errors = @(
        @('Different drone: (\w+) \(bound: (\w+)\)', 'a different drone is connected ({1}); the bound one is {2}. bind it first.'),
        @('Could not read the drone id', 'could not read the drone''s id, so nothing was run.'),
        @('port is closed|does not exist', 'the drone dropped off USB in the middle. Check the cable, then run the command again.'),
        @('No serial port|No drone on USB', 'no drone on USB. Re-seat the cable.'),
        @('is in use by another program', 'the port is held by another program: Betaflight, a web configurator tab in a browser, or another drone tool. Close it or press Disconnect in it; if nothing is open, re-plug the drone.'),
        @('is in use by (.+)\.$', 'the port is held by {1}. Close it or press Disconnect in it.'),
        @('USB not working', 'the drone is on USB but its port does not work. Re-plug it; if it repeats, try another cable or USB socket.'),
        @('DFU mode', 'the drone is in firmware-flashing mode (DFU), so it has no port. Unplug it and plug it back in without holding the boot button.'),
        @('USB device failed to start', 'something is plugged in, but Windows could not start it: a bad cable or contact. Re-plug it, or try another cable or USB socket.'),
        @('is busy', 'the port is busy. Close the Betaflight program or press Disconnect in it.'),
        @('Several ports', 'this PC has several serial ports and I cannot pick one: {0}'),
        @('Refused', 'refused: that is not a flight-feel setting. {0}'),
        @('answered only in part', 'the drone answered only in part, three times in a row. Re-plug it and run the command again.'),
        @('No CLI answer', 'the drone does not answer. Re-plug it and retry; if the Betaflight program is open, close it.')
    )

    # ---- bind
    r_bind = 'BIND {0}'
    r_ptune = 'PROFILE {0}  //  {1}'
    n_ptunewhat = 'set -p NAME  then  yaw / pitch / roll more / less,  throttle softer / stiffer,  pid stiffer / softer'
    f_pnothr = 'this profile has no throttle curve yet. Give it one with a drone first: throttle softer, or throttle -m.'
    b_ptuned = '{0}  //  PROFILE SAVED  //  {1}'
    f_nobind = 'no drone was bound. bind NAME first.'
    f_otherdrone = 'a different drone is connected ({0}); the bound one is {1}. bind it first.'
    n_notbound = 'not the bound drone'
    ls_keys = 'up/down choose   type to narrow   Enter bind   Esc cancel'
    n_noprofiles = 'no saved profiles yet'
    s_read = 'reading config'
    f_haveprofile = '{0} already has a profile, nothing changed. to bind:  bind "{0}"'
    ok_newprofile = 'new profile {0}, from the standard set'
    f_which = 'which quad? type:  bind "NAME"'
    preset_std = 'standard for heavy 10/13 inch quads'
    n_skipped = "did not understand: '{0}'"
    n_bindmotor = 'for the motors:  motors'
    b_bound = '{0}  //  BOUND  //  {1}'
    good_status = 'READY'

    # ---- health check
    h_step = 'checking the drone'
    chip_sensors = 'sensors'; chip_ok = 'ok'; chip_cpu = 'cpu'; chip_batt = 'battery'
    chip_radio = 'radio'; chip_linked = 'linked'; chip_escs = 'ESCs'
    h_nogyro = 'no gyro detected'
    h_noacc = 'no accelerometer'
    h_acc_uncal = 'accelerometer not calibrated'
    h_cpu = 'processor load {0}%'
    h_i2c = 'sensor bus errors: {0}'
    h_temp = 'processor {0} C'
    h_nobatt = 'battery not connected'
    h_batt_low = 'battery {0}S {1} V - not full'
    h_batt_crit = 'battery {0}S {1} V - flat'
    h_radio_off = 'radio not linked'
    h_esc = 'ESC {0} is not answering'
    h_arm = 'will not arm: {0}'
    arm_ARMSWITCH = 'THE ARM SWITCH IS ON'
    arm_THROTTLE = 'throttle stick is not at the bottom'
    arm_ANGLE = 'the drone is tilted too far'
    arm_LOAD = 'processor overloaded'
    arm_ACC_CALIB = 'accelerometer calibration needed'
    arm_MOTOR_PROTO = 'motor protocol not configured'
    arm_RPMFILTER = 'RPM filter has no motor data'
    arm_DSHOT_TELEM = 'no telemetry from the ESCs'
    arm_DSHOT_BBANG = 'motor signal output not working'
    arm_REBOOT_REQD = 'a reboot is required'
    arm_FAILSAFE = 'failsafe is active'
    arm_BADRX = 'radio signal just came back'
    arm_BOXFAILSAFE = 'failsafe switch is on'
    arm_RUNAWAY = 'runaway takeoff protection tripped'
    arm_CRASH = 'crash detection tripped'
    arm_PARALYZE = 'paralyze mode is on'
    arm_GPS = 'waiting for GPS'
    arm_RESCUE_SW = 'rescue switch is on'

    # ---- verdict
    v_fail = '{0}  //  DO NOT FLY  //  {1}'
    v_warn = '{0}  //  REMARKS  //  {1}'
    v_good = '{0}  //  {1}  //  {2}'

    # ---- motor check
    r_motors = 'MOTORS'; good_motors = 'OK'
    m_step = 'spinning motors: all four, {0} s, idle'
    m_noread = 'no speed readout from the motors. Is the battery plugged in?'
    m_row = 'motor {0}'; m_err = 'err {0}%'
    m_dead = 'motor {0} did not turn'
    m_noisy = 'motor {0}: noisy signal'
    m_spread = 'motors differ by {0}%'
    m_spread_grp = 'motors {0}-{1} differ by {2}%'
    m_nostop = 'motor stop not confirmed'
    m_qstep = 'one motor at a time, slow: {0} x {1} s, turn seen from above'
    m_pos1 = 'rear right'; m_pos2 = 'front right'; m_pos3 = 'rear left'; m_pos4 = 'front left'
    m_cw = 'clockwise'; m_ccw = 'counter-clockwise'
    m_qdead = 'motor {0} did not start this slow'
    chip_motors = 'motors'; chip_even = 'even'; chip_after = 'after run'; chip_stopped = 'stopped'

    # ---- fix
    n_fixwhat = 'set what?   set rates   /   set throttle   /   set name NAME   /   set sticks on'
    f_bindfirst = 'bind to a drone first:  bind "NAME"'
    r_fix = 'SET  //  {0}'; w_ctl = 'RATES'; w_thr = 'THROTTLE'
    s_readdrone = 'reading the drone'
    f_nopreset = 'no saved settings for {0}'
    r_sticks = 'SET  //  STICKS {0}'; w_on = 'ON'; w_off = 'OFF'
    n_stickswhat = 'set sticks on   /   set sticks off'
    f_nosticks = 'this firmware has no stick picture for the OSD'
    kv_sticks = 'sticks on the OSD'
    b_sticks = '{0}  //  STICKS {1}  //  {2}'
    r_horizon = 'SET  //  HORIZON {0}'
    n_horizonwhat = 'set horizon on   /   set horizon off'
    f_nohorizon = 'this firmware has no horizon line for the OSD'
    kv_horizon = 'horizon on the OSD'
    b_horizon = '{0}  //  HORIZON {1}  //  {2}'
    r_name = 'SET  //  NAME'
    n_namewhat = 'which name?   set name NAME   /   set sticks on'
    f_badname = 'name: Latin letters, digits, space and _ . - only, up to 16 characters'
    kv_osdname = 'name on the OSD'
    w_name_hidden = 'the name is not shown on this drone''s OSD'
    b_named = '{0}  //  NAME SET  //  {1}'
    n_nothing = 'nothing changed.'
    s_ctl = 'rates: {0} values'
    n_nothrsaved = 'profile {0} has no throttle curve: the drone keeps its own. give it one: throttle softer / stiffer, or throttle -m'
    s_snd = 'sound: {0}'
    s_write = 'writing to drone and saving'
    s_verify = 'drone restarting, reading back'
    f_rejected = 'the drone rejected a line:'
    f_missing = 'values that did not stick: {0}'
    i_missing = '{0} : wanted {1}, the drone has {2}'
    ok_confirmed = 'confirmed: {0} of {0} values are in the drone'
    ok_snd = 'beeps are off'; ok_snd_on = 'beeps are on'
    w_snd_unconf = 'could not confirm the sound setting'
    done_ctl = 'rates'; done_thr = 'throttle'; done_snd = 'sound'
    b_fixed = '{0}  //  SET: {1}  //  {2}'
    b_problems = 'PROBLEMS  //  see above'

    # ---- yaw / pitch / roll  more / less
    r_tune = 'TUNE  //  {0} {1}'
    ax_yaw = 'YAW'; ax_pitch = 'PITCH'; ax_roll = 'ROLL'
    w_more = 'MORE'; w_less = 'LESS'
    s_readrates = 'reading current rates'
    f_unknown = 'do not know what quad this is. first:  bind "NAME"'
    f_notactual = "this drone's rates are in '{0}' format, not ACTUAL. Axis tuning does not work on it."
    f_noaxis = 'rates for {0} not found in the config.'
    n_limit = '{0}: already at the limit'
    kv_centre = '{0}, near centre'; kv_full = '{0}, full stick'
    n_nochange = 'nothing to change.'
    q_apply = 'apply?'
    ok_remembered = 'remembered for every {0}.'
    b_done = '{0}  //  DONE  //  {1}'
    r_bfset = 'BFSET  //  {0}'
    n_bfwhat = 'bfset WORD   lists settings   /   bfset SETTING=VALUE   writes one'
    n_usebfset = 'for a Betaflight setting type:   bfset {0}'
    n_bfnone = 'no setting with "{0}" in its name that this tool can change'
    n_bfmore = '{0} more. Type more of the name'
    n_bfunchecked = 'the value was not checked: no drone'
    f_bflocked = 'bfset does not change "{0}". To look up a name:   bfset WORD'
    f_bfabsent = 'this drone has no setting "{0}"'
    f_bfnum = '{0} takes a whole number, not "{1}"'
    f_bfchars = 'Latin letters, digits and signs only'
    f_bfown = '{0} is for one drone, not for a profile. Bind the drone and write it there'
    f_bfpid = 'the profile of {0} has no PID numbers of its own. Do it with the drone on USB'
    f_bfdpair = 'the PID of {0} is kept with {1}, it has no {2}'
    w_bfpower = 'this can take away full throttle power. Check lift-off before a loaded flight'
    b_bflist = '{0}  //  SETTINGS: {1}'

    # ---- set controls -m: the editor
    r_edit = 'SET  //  CONTROLS BY HAND'
    ed_title = 'CONTROLS BY HAND'; ed_pidtitle = 'PID BY HAND'; r_pidedit = 'PID  //  BY HAND'
    ed_thrtitle = 'THROTTLE CURVE BY HAND'; r_thredit = 'THROTTLE  //  BY HAND'; ed_thrmid = 'throttle mid'; ed_thrhover = 'throttle hover'; ed_threxpo = 'throttle expo'
    ed_expo = '{0}, expo'
    ed_target = 'write to'
    ed_drone = 'this drone only'
    ed_profile = 'this drone + profile {0}'
    ed_keys = 'up/down move   digits type   left/right change   Enter save   Esc cancel'
    ed_range = '{0} to {1}'
    ed_bad = '{0}: must be {1} to {2}'
    ed_bad_full = '{0}: must be above near centre'
    ok_drone_only = 'written to this drone only.'
    n_own = 'this drone only, the profile stays as it is'
    n_dwhat = '-drone is for this drone only: with yaw / pitch / roll, throttle, pid, set sticks, set horizon, bfset. not with -p'

    # ---- throttle softer / throttle sharper
    rx_thr = '^(throttle|thr)(\s+|$)'
    rx_thr_softer = '\b(softer|soften)\b'
    rx_thr_sharper = '\b(stiffer|sharper|sharpen)\b'
    n_thrwhat = 'throttle softer   /   throttle stiffer'
    r_thr = 'THROTTLE  //  {0}'
    s_readthr = 'reading the throttle curve'
    f_nothr = 'throttle curve not found in the config'
    f_thrnewer = 'Betaflight {0}: this tool does not know its throttle curve. throttle not touched'
    f_thrtop = 'full stick would give only {0} % power. thr_mid 100 needs thr_hover 100'
    f_bfhover = 'the curve of {0} is kept in thr_mid and thr_expo, it has no thr_hover'
    kv_thr = 'throttle curve'
    # ---- set liftoff N
    rx_liftoff = '^(lift[\s-]*off)(\s+|$)'
    n_liftwhat = 'set liftoff N   (N: the OSD throttle at lift-off, 1 to 100)'
    r_liftoff = 'SET  //  LIFT-OFF AT {0} %'
    kv_liftoff = 'lift-off'; v_power = '{0} % power'; v_stick = 'stick'
    b_liftoff = '{0}  //  LIFT-OFF {1} % POWER  //  {2}'
    kv_liftat = 'lift-off on the type''s curve'; n_setthr = 'set throttle puts it on each drone'
    n_liftstays = 'within 30-50 already: the curve stays'
    kv_flown = 'flown with'; v_flown = '{0}, set up {1}'; v_thisdrone = 'this drone'; q_flown = 'which one did you fly? [1-{0}, Enter = 1]'
    w_nofit = 'lift-off at {0} on the stick, and no curve fits it: the type''s curve is kept'

    # ---- pid stiffer / pid softer
    rx_pid = '^(pid)(\s+|$)'
    rx_stiffer = '\b(stiffer)\b'
    rx_softer = '\b(softer)\b'
    n_pidwhat = 'pid stiffer   /   pid softer'
    r_stiff = 'PID  //  {0}'; w_stiffer = 'STIFFER'; w_softer = 'SOFTER'
    s_readpid = 'reading PID'
    f_nopid = 'PID not found in the config'
    kv_pid = '{0} P / I / D'; kv_level = 'stiffness'
    n_stifflimit = 'stiffness {0}: at the limit'
    w_risky = 'a little risky: it may help, or it may make things slightly worse'

    # ---- info
    r_info = 'INFO'; b_info = '{0}  //  INFO  //  {1}'
    kv_chipid = 'chip id'; kv_pilot = 'pilot name'; kv_board = 'board'; kv_mcu = 'processor'; kv_built = 'firmware built'
    kv_gyro = 'gyro'; kv_acc = 'accelerometer'; kv_baro = 'barometer'; kv_mag = 'compass'
    kv_loop = 'gyro / PID loop'; kv_i2c = 'sensor bus errors'; kv_batt = 'battery'
    kv_frame = 'frame'; kv_motsig = 'motor signal'; kv_escs = 'ESCs answering'
    kv_osd = 'OSD'; kv_vtx = 'video transmitter setting'; kv_gps = 'GPS'; kv_flash = 'blackbox memory'; kv_cfgmem = 'settings memory'
    v_none = 'none'; v_uncal = 'not calibrated'; v_load = 'load {0}%'; v_percell = '{0} V per cell'; v_nobatt = 'not connected'; v_conn = 'connected'
    v_motors = '{0} motors'; v_propsin = 'props in'; v_propsout = 'props out'; v_bidir = 'two-way'; v_of = '{0} of {1} KB'

    # ---- status
    r_status = 'STATUS'
    r_diff = 'STATUS  //  DIFF'
    r_profile = 'STATUS  //  PROFILE {0}'
    pf_bar = '{0}  //  PROFILE  //  {1} rows'
    pf_diff_bar = '{0}  //  DIFFERS FROM THE STANDARD: {1} of {2}'
    pf_same_bar = '{0}  //  SAME AS THE STANDARD'
    df_none = 'no saved copy of how this drone arrived'
    df_bar = '{0}  //  CHANGED: {1} of {2}  //  {3}'
    df_same_bar = '{0}  //  AS IT ARRIVED  //  {1}'
    df_pid4 = '{0} P / I / D / Dmin'; df_pidmax = '{0} P / I / D / Dmax'; df_pid2 = '{0} P / I'
    df_deadband = 'deadband, sticks / yaw'
    df_smooth = 'stick smoothing'
    df_sag = 'battery sag compensation'
    df_ff = 'feedforward, fade / jitter / boost'
    df_times = '{0} x {1}'
    r_restore = 'RESTORE'
    r_remove = 'REMOVE  //  PROFILE {0}'
    n_removewhat = 'rm NAME'
    f_noremove_std = 'the standard set cannot be removed'
    q_remove = 'remove the profile {0}?'
    n_removed_copy = 'a copy is kept: quads\{0}'
    b_removed = '{0}  //  PROFILE REMOVED  //  {1}'
    n_restore_same = 'nothing to restore: the drone is as it arrived.'
    # ---- undo
    r_undo = 'UNDO  //  {0}'
    n_noundo = 'nothing to undo: nothing was changed in this window, or it is already undone.'
    f_undodrone = 'the last change was made on another drone ({0}). bind that one first.'
    f_undofile = 'something else has changed the profile {0} since. nothing was undone.'
    ok_undofile = 'the profile {0} is as it was before.'
    ok_undogone = 'the profile {0} did not exist before and is gone again.'
    n_undobeeps = 'the beeps stay as they are.'
    b_undone = '{0}  //  UNDONE  //  {1}'
    b_restored = '{0}  //  RESTORED  //  {1}'
    s_readonly = 'reading config (nothing is changed)'
    kv_rates = '{0}, centre / full stick'; kv_ratefmt = 'rates format'

    # ---- help: two items = command and what it does, one item = a note, none = blank line
    r_help = 'COMMANDS'
    help = @(
        @('bind [ NAME / -n NAME / -ls ] [ -info ]', 'find the drone on USB; -n: create a new profile from the standard set; -ls: choose from saved profiles; -info: also what is in it'),
        @('info', 'what is in the bound drone: board, firmware, sensors, battery, motors, OSD, memory'),
        @('status [ -p NAME ] [ -diff ]', 'check the drone; -diff: what changed; -p: a saved profile, no drone'),
        @('motors [ -N ] [ -q ]', 'motor run for N seconds, 1 if not given; -q: one at a time, very slow, to see which way each turns'),
        @(),
        @('set rates [ -m ]', 'write the profile''s rates, PID level and OSD choices; -m: type the rates by hand'),
        @('set throttle [ -m ]', 'write the profile''s throttle curve, or the standard one; -m: type it by hand'),
        @('set sticks [ on / off ] [ -drone ]', 'stick pictures on the OSD'),
        @('set horizon [ on / off ] [ -drone ]', 'horizon line on the OSD'),
        @('set name NAME', 'change the name shown on the OSD'),
        @('bfset [ WORD / SETTING=VALUE ] [ -drone / -p NAME ]', 'any Betaflight setting for flight, OSD or names: look it up by a word, or write it'),
        @('set liftoff N [ -p NAME ]', 'after a flight, the OSD throttle at lift-off; outside 30-50 the type gets a curve fitted to it'),
        @(),
        @('yaw / pitch / roll  [ more / less / -m ] [ -drone / -p NAME ]', 'rates; -m: type them by hand'),
        @('throttle [ softer / stiffer / -m ] [ -drone / -p NAME ]', 'throttle curve; -m: type it by hand'),
        @('pid [ stiffer / softer / -m ] [ -drone / -p NAME ]', 'roll and pitch PID, 10% a step; -m: type them by hand. risky'),
        @('say the word again for a bigger step:  yaw more more'),
        @('-drone: this drone only, the profile stays;  -p NAME: the saved profile only, no drone needed'),
        @('A && B: settings only, all written in one save;  A | B: one after the other'),
        @(),
        @('rm NAME', 'remove a saved profile'),
        @('undo', 'take back the last change, drone and profile'),
        @('restore', 'put the drone back as it arrived'),
        @('clear', 'clear the screen'),
        @('help / exit', '')
    )
    # ---- the lines tests\sim.ps1 types, so the same test runs in every language
    test_words = @{
        bind = 'bind'; bind_none = 'bind'; unknown = 'make it pretty'; status = 'status'
        fix_ctl = 'set rates'; fix_all = 'set rates throttle'; set_thr = 'set throttle'; set_thr_edit = 'set throttle -m'; old_ctl = 'set controls'; old_snd = 'set sound off'; old_snd_short = 'sound off'; old_radio = 'radio'; old_fix = 'fix controls'; set_name = 'set name'; sticks_on = 'set sticks on'; sticks_off = 'set sticks off'; sticks = 'set sticks'
        yaw_more = 'yaw more'; roll_more = 'roll more'; roll_less = 'roll less'; pr_less = 'pitch roll less'
        motors = 'motors'; motors_full = 'motors -3'; motors_quiet = 'motors -q'
        fix_short = 'controls'; pid = 'pid'; pid_stiffer = 'pid stiffer'; pid_softer = 'pid softer'; bare_stiffer = 'stiffer'; thr_more = 'throttle more'; thr_softer = 'throttle softer'; thr_sharper = 'throttle stiffer'; edit = 'set rates -m'; pid_edit = 'pid -m'; thr_edit = 'throttle -m'; yaw_edit = 'yaw -m'; pr_edit = 'pitch roll -m'; diff = 'status -diff'; prof = 'status -p'; bind_ls = 'bind -ls'; bind_new = 'bind -n'; clear = 'clear'; info = 'info'; opt_info = '-info'; opt_drone = '-drone'; ptune = 'set -p'; rem = 'rm'; restore = 'restore'; undo = 'undo'; hor_on = 'set horizon on'; hor_off = 'set horizon off'; liftoff = 'set liftoff'; bfset = 'bfset'; set_raw = 'set'; odd_name = 'heavy'; help = 'help'; exit = 'exit'
    }
}
