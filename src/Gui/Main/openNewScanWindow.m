function openNewScanWindow()
%OPENNEWSCANWINDOW SmarAct MCS2 window, opened by the "new" button.
%   Its own gate to the stage: talks to the SmarAct API directly and does
%   not use the old GUI or ClassMCS2's move code.
%   Step 1 (19 Dec 2026): state.  Step 2 (19 Dec 2026): absolute GO / HALT.
%
%   LIVE (always visible, 2 Hz, 4 Hz while moving): position, target and
%   channel-state lamps for X, Y, Z, plus warnings and the device state.
%   MOTION tab: X/Y/Z absolute targets (um), GO and HALT; per axis a
%   [-] [step nm] [+] row; "Requires confirmation" checkbox (default on).
%     GO: for each axis, move mode = closed-loop absolute and SA_CTL_Move.
%     All three axes start together (each at the controller's current
%     velocity; GO does not change it). GO returns at once; the live view
%     shows the motion.
%     -/+: one axis moves by the step (nm) from its current MEASURED
%     position, sent the same way (closed-loop absolute to pos -/+ step).
%     If the checkbox is on, GO and every step ask first.
%     Refused (nothing sent) during a scan, while an axis moves, if an
%     axis is not referenced, or if a target is outside the main GUI's
%     soft limits (ClassMCS2.ReturnLimits) or the hard limits.
%   HALT / HALT ALL (header, always visible): SA_CTL_Stop on X, Y, Z.
%     Never disabled, also works during a scan (emergency).
%   SETTINGS / TRIGGERS tabs: read when the window opens and on Refresh.
%
%   Safety:
%   * During a new Strip scan/move, read-only live monitoring continues at
%     4 Hz. GO and steps stay disabled; HALT remains available.
%   * During an original StageScanner scan, live reads remain paused and
%     the last values are greyed under the "SCAN RUNNING" banner.
%   * Besides GO (move mode + move) and HALT (stop), only
%     SA_CTL_GetProperty_* calls are used.
%   * Calls go to the DLL directly with the stage's open handle (not
%     ClassMCS2.SendCommand), so a failed call shows a message instead of
%     opening a Retry/Abort dialog. The lab's 5 ms gap before every
%     command (ClassMCS2.COMM_DELAY) is kept.
%   * Property codes and bits are from SmarActControlConstants.h
%     (identical in C:\SmarAct\MCS2\SDK and SDK2).
%   Only one window is open at a time; "new" again brings it to the front.
%   After each live read the position is kept on the figure (appdata
%   'lastPos', um, and 'lastPosTime') for the strip scan window.

    WINDOW_TAG = 'NV_LAB_newScanWindow';
    TICK_PERIOD = 0.25;     % s; live read every tick while moving (4 Hz),
    IDLE_EVERY = 2;         % every 2nd tick when idle (2 Hz)
    MOVE_MODE_CL_ABSOLUTE = 0;  % SA_CTL_MOVE_MODE_CL_ABSOLUTE
    BIT_MOVING = uint32(hex2dec('1'));      % SA_CTL_CH_STATE_BIT_ACTIVELY_MOVING
    BIT_REFERENCED = uint32(hex2dec('80')); % SA_CTL_CH_STATE_BIT_IS_REFERENCED
    LIB = 'MCS2';           % ClassMCS2.LIB_ALIAS
    AXES = 'XYZ';
    CHANNELS = [0 1 2];     % ClassMCS2: x -> 0, y -> 1, z -> 2
    PM2UM = 1e-6;

    % ---- property keys (SmarActControlConstants.h) ----
    K.DEVICE_NAME          = hex2dec('020F003D');   % s
    K.DEVICE_SERIAL        = hex2dec('020F005E');   % s
    K.NUMBER_OF_CHANNELS   = hex2dec('020F0017');   % i32
    K.DEVICE_STATE         = hex2dec('020F000F');   % i32
    K.POSITIONER_TYPE_NAME = hex2dec('0302003D');   % s
    K.AMPLIFIER_ENABLED    = hex2dec('0302000D');   % i32
    K.CONTROL_OPTIONS      = hex2dec('0302005D');   % i32 (positioner control options)
    K.FOLLOWING_ERROR      = hex2dec('03020055');   % i64 pm
    K.MOVE_MODE            = hex2dec('03050087');   % i32
    K.CHANNEL_STATE        = hex2dec('0305000F');   % i32
    K.POSITION             = hex2dec('0305001D');   % i64 pm
    K.TARGET_POSITION      = hex2dec('0305001E');   % i64 pm
    K.HOLD_TIME            = hex2dec('03050028');   % i32 ms
    K.MOVE_VELOCITY        = hex2dec('03050029');   % i64 pm/s
    K.MOVE_ACCELERATION    = hex2dec('0305002B');   % i64 pm/s^2
    K.MAX_CL_FREQUENCY     = hex2dec('0305002F');   % i32 Hz
    K.RANGE_LIMIT_MIN      = hex2dec('02040020');   % i64 pm
    K.RANGE_LIMIT_MAX      = hex2dec('02040021');   % i64 pm
    K.IO_MODULE_OPTIONS    = hex2dec('0603005D');   % i32
    K.DEV_INPUT_TRIG_MODE  = hex2dec('060D0087');   % i32
    K.DEV_INPUT_TRIG_COND  = hex2dec('060D005A');   % i32
    K.OUT_TRIG_MODE        = hex2dec('060E0087');   % i32
    K.OUT_TRIG_POLARITY    = hex2dec('060E005B');   % i32
    K.OUT_TRIG_PULSE_WIDTH = hex2dec('060E005C');   % i32 ns
    K.POS_COMP_START       = hex2dec('060E0058');   % i64 pm
    K.POS_COMP_INCREMENT   = hex2dec('060E0059');   % i64 pm
    K.POS_COMP_DIRECTION   = hex2dec('060E0026');   % i32
    K.POS_COMP_LIMIT_MIN   = hex2dec('060E0020');   % i64 pm
    K.POS_COMP_LIMIT_MAX   = hex2dec('060E0021');   % i64 pm

    % ---- channel state bits ----
    LAMP_BITS  = [hex2dec('1'), hex2dec('2'), hex2dec('40'), hex2dec('80'), hex2dec('80000'), hex2dec('20')];
    LAMP_NAMES = {'Moving', 'Closed loop', 'Calibrated', 'Referenced', 'In position', 'Sensor'};
    FAULT_BITS  = [hex2dec('100'), hex2dec('200'), hex2dec('400'), hex2dec('800'), hex2dec('2000'), hex2dec('4000'), hex2dec('20000')];
    FAULT_NAMES = {'end stop', 'range limit', 'following limit', 'movement failed', 'overload', 'over temperature', 'positioner fault'};
    BUSY_BITS  = [hex2dec('4'), hex2dec('8'), hex2dec('10')];
    BUSY_NAMES = {'calibrating', 'referencing', 'move delayed'};
    DEV_BITS  = [hex2dec('2'), hex2dec('4'), hex2dec('100'), hex2dec('1000'), hex2dec('10000')];
    DEV_NAMES = {'movement locked', 'amplifier locked', 'internal comm failure', 'streaming', 'EEPROM busy'};

    % ---- enum names ----
    MOVE_MODES  = {0,'closed-loop absolute'; 1,'closed-loop relative'; 2,'scan absolute'; 3,'scan relative'; 4,'step (open loop)'; 5,'CL waveform'; 6,'OL waveform'};
    OUT_MODES   = {0,'constant'; 1,'position compare'; 2,'target reached'; 3,'actively moving'; 4,'in position'; 6,'in range'};
    POLARITIES  = {0,'active low'; 1,'active high'};
    DIRECTIONS  = {0,'forward'; 1,'backward'; 2,'either'};
    IN_MODES    = {0,'disabled'; 1,'emergency stop'; 2,'stream'; 3,'command group'; 4,'event'; 5,'amplifier lock'};
    CONDITIONS  = {0,'rising'; 1,'falling'; 2,'either'};

    % ---- colours ----
    C_ON    = [0.20 0.70 0.30];
    C_MOVE  = [0.15 0.50 0.95];
    C_OFF   = [0.82 0.82 0.82];
    C_RED   = [0.85 0.15 0.15];
    C_AMBER = [0.95 0.60 0.10];
    C_TEXT  = [0.10 0.10 0.10];
    C_GREY  = [0.60 0.60 0.60];

    % ---- one window only ----
    old = findall(groot, 'Type', 'figure', 'Tag', WINDOW_TAG);
    if ~isempty(old)
        try
            figure(old(1));
        catch
            old(1).Visible = 'on';
        end
        return
    end

    % =================== build the window ===================
    fig = uifigure('Name', 'new - SmarAct MCS2', 'Tag', WINDOW_TAG, ...
        'Position', [150 120 900 640], 'Color', [0.97 0.97 0.98]);
    root = uigridlayout(fig, [4 1], 'RowHeight', {38, 0, 'fit', '1x'}, ...
        'Padding', [12 10 12 12], 'RowSpacing', 8);

    % header (HALT ALL is always visible here)
    hdr = uigridlayout(root, [1 6], 'ColumnWidth', {'fit', 18, 'fit', '1x', 'fit', 120}, ...
        'Padding', [0 0 0 0], 'ColumnSpacing', 8);
    uilabel(hdr, 'Text', 'SmarAct MCS2', 'FontSize', 18, 'FontWeight', 'bold');
    lampConn = uilamp(hdr, 'Color', C_OFF);
    lblConn = uilabel(hdr, 'Text', 'connecting...', 'FontSize', 13);
    lblDevice = uilabel(hdr, 'Text', '', 'FontSize', 12, 'FontColor', C_GREY);
    lblUpdated = uilabel(hdr, 'Text', '', 'FontSize', 12, 'FontColor', C_GREY, ...
        'HorizontalAlignment', 'right');
    uibutton(hdr, 'Text', 'HALT ALL', 'FontSize', 14, 'FontWeight', 'bold', ...
        'FontColor', 'white', 'BackgroundColor', C_RED, ...
        'Tooltip', 'Stop X, Y and Z now (SA_CTL_Stop)', 'ButtonPushedFcn', @(~,~) haltAll());

    % scan banner (row height 0 when hidden)
    lblScan = uilabel(root, 'Text', 'SCAN RUNNING  -  live paused, showing the last values', ...
        'FontSize', 14, 'FontWeight', 'bold', 'FontColor', [0.35 0.2 0], ...
        'BackgroundColor', [1 0.85 0.35], 'HorizontalAlignment', 'center');

    % live panel
    livePanel = uipanel(root, 'Title', 'Live', 'FontWeight', 'bold', 'FontSize', 13, ...
        'BackgroundColor', 'white');
    nCols = 3 + numel(LAMP_NAMES) + 1;
    live = uigridlayout(livePanel, [5 nCols], ...
        'RowHeight', {22, 34, 34, 34, 22}, ...
        'ColumnWidth', [{40, 135, 135}, repmat({62}, 1, numel(LAMP_NAMES)), {'1x'}], ...
        'Padding', [10 6 10 6], 'RowSpacing', 4, 'ColumnSpacing', 6, 'BackgroundColor', 'white');
    heads = [{'Axis', 'Position (µm)', 'Target (µm)'}, LAMP_NAMES, {'Warnings'}];
    % (build-loop names iCol/iAx/iLamp: nested functions below share
    % variables with this function, so they must not reuse a/b)
    for iCol = 1:nCols
        hHead = uilabel(live, 'Text', heads{iCol}, 'FontSize', 11, 'FontColor', C_GREY, ...
            'HorizontalAlignment', ternary(iCol >= 4 && iCol < nCols, 'center', ...
                ternary(iCol == 2 || iCol == 3, 'right', 'left')));
        hHead.Layout.Row = 1; hHead.Layout.Column = iCol;
    end
    lblPos = gobjects(1, 3); lblTgt = gobjects(1, 3); lblWarn = gobjects(1, 3);
    lamps = gobjects(3, numel(LAMP_NAMES));
    for iAx = 1:3
        iRow = iAx + 1;
        hAx = uilabel(live, 'Text', AXES(iAx), 'FontSize', 18, 'FontWeight', 'bold');
        hAx.Layout.Row = iRow; hAx.Layout.Column = 1;
        lblPos(iAx) = uilabel(live, 'Text', '---', 'FontSize', 18, 'FontWeight', 'bold', ...
            'FontName', 'Consolas', 'HorizontalAlignment', 'right');
        lblPos(iAx).Layout.Row = iRow; lblPos(iAx).Layout.Column = 2;
        lblTgt(iAx) = uilabel(live, 'Text', '---', 'FontSize', 14, 'FontName', 'Consolas', ...
            'FontColor', [0.35 0.35 0.35], 'HorizontalAlignment', 'right');
        lblTgt(iAx).Layout.Row = iRow; lblTgt(iAx).Layout.Column = 3;
        for iLamp = 1:numel(LAMP_NAMES)
            lampCell = uigridlayout(live, [1 1], 'Padding', [20 6 20 6], 'BackgroundColor', 'white');
            lampCell.Layout.Row = iRow; lampCell.Layout.Column = 3 + iLamp;
            lamps(iAx, iLamp) = uilamp(lampCell, 'Color', C_OFF);
            lamps(iAx, iLamp).Tooltip = LAMP_NAMES{iLamp};
        end
        lblWarn(iAx) = uilabel(live, 'Text', '', 'FontSize', 12, 'WordWrap', 'on');
        lblWarn(iAx).Layout.Row = iRow; lblWarn(iAx).Layout.Column = nCols;
    end
    lblDevState = uilabel(live, 'Text', 'Device: -', 'FontSize', 12, 'FontColor', C_GREY);
    lblDevState.Layout.Row = 5; lblDevState.Layout.Column = [1 nCols];

    % tabs
    lowerGrid = uigridlayout(root, [2 1], 'RowHeight', {'1x', 28}, 'Padding', [0 0 0 0], 'RowSpacing', 6);
    tg = uitabgroup(lowerGrid);

    % ---- Motion tab ----
    tabMot = uitab(tg, 'Title', 'Motion', 'BackgroundColor', 'white');
    % columns: axis | go-to field | um | limits | [-] | step | nm | [+] | spacer | buttons
    gMot = uigridlayout(tabMot, [6 10], ...
        'RowHeight', {22, 36, 36, 36, 26, '1x'}, ...
        'ColumnWidth', {34, 150, 26, 140, 40, 90, 24, 40, '1x', 150}, ...
        'Padding', [12 10 12 10], 'RowSpacing', 8, 'ColumnSpacing', 8, 'BackgroundColor', 'white');
    motHeads = {'Axis', 'Go to (µm, absolute)', '', 'Allowed (main GUI limits)'};
    for iCol = 1:numel(motHeads)
        hHead = uilabel(gMot, 'Text', motHeads{iCol}, 'FontSize', 11, 'FontColor', C_GREY);
        hHead.Layout.Row = 1; hHead.Layout.Column = iCol;
    end
    hHead = uilabel(gMot, 'Text', 'Step from current position (nm)', 'FontSize', 11, ...
        'FontColor', C_GREY, 'HorizontalAlignment', 'center');
    hHead.Layout.Row = 1; hHead.Layout.Column = [5 8];
    edtGo = gobjects(1, 3); lblLim = gobjects(1, 3);
    edtStep = gobjects(1, 3); btnMinus = gobjects(1, 3); btnPlus = gobjects(1, 3);
    for iAx = 1:3
        iRow = iAx + 1;
        hAx = uilabel(gMot, 'Text', AXES(iAx), 'FontSize', 18, 'FontWeight', 'bold');
        hAx.Layout.Row = iRow; hAx.Layout.Column = 1;
        edtGo(iAx) = uieditfield(gMot, 'numeric', 'Value', 0, 'ValueDisplayFormat', '%.4f', ...
            'FontSize', 16, 'FontName', 'Consolas', 'HorizontalAlignment', 'right');
        edtGo(iAx).Layout.Row = iRow; edtGo(iAx).Layout.Column = 2;
        hUnit = uilabel(gMot, 'Text', 'µm', 'FontSize', 14);
        hUnit.Layout.Row = iRow; hUnit.Layout.Column = 3;
        lblLim(iAx) = uilabel(gMot, 'Text', '-', 'FontSize', 12, 'FontColor', C_GREY);
        lblLim(iAx).Layout.Row = iRow; lblLim(iAx).Layout.Column = 4;
        btnMinus(iAx) = uibutton(gMot, 'Text', char(8722), 'FontSize', 20, 'FontWeight', 'bold', ...
            'Tooltip', sprintf('Move %s by minus the step', AXES(iAx)), ...
            'ButtonPushedFcn', @(~,~) stepPressed(iAx, -1));
        btnMinus(iAx).Layout.Row = iRow; btnMinus(iAx).Layout.Column = 5;
        edtStep(iAx) = uieditfield(gMot, 'numeric', 'Value', 100, 'ValueDisplayFormat', '%g', ...
            'Limits', [0 Inf], 'LowerLimitInclusive', 'off', ...
            'FontSize', 15, 'FontName', 'Consolas', 'HorizontalAlignment', 'center');
        edtStep(iAx).Layout.Row = iRow; edtStep(iAx).Layout.Column = 6;
        hUnit = uilabel(gMot, 'Text', 'nm', 'FontSize', 13);
        hUnit.Layout.Row = iRow; hUnit.Layout.Column = 7;
        btnPlus(iAx) = uibutton(gMot, 'Text', '+', 'FontSize', 20, 'FontWeight', 'bold', ...
            'Tooltip', sprintf('Move %s by plus the step', AXES(iAx)), ...
            'ButtonPushedFcn', @(~,~) stepPressed(iAx, +1));
        btnPlus(iAx).Layout.Row = iRow; btnPlus(iAx).Layout.Column = 8;
    end
    btnCopy = uibutton(gMot, 'Text', 'Copy current position', 'FontSize', 12, ...
        'ButtonPushedFcn', @(~,~) copyCurrent());
    btnCopy.Layout.Row = 2; btnCopy.Layout.Column = 10;
    btnGo = uibutton(gMot, 'Text', 'GO', 'FontSize', 18, 'FontWeight', 'bold', ...
        'FontColor', 'white', 'BackgroundColor', C_ON, ...
        'Tooltip', 'Move X, Y, Z to the absolute positions', ...
        'ButtonPushedFcn', @(~,~) goPressed());
    btnGo.Layout.Row = 3; btnGo.Layout.Column = 10;
    btnHalt = uibutton(gMot, 'Text', 'HALT', 'FontSize', 18, 'FontWeight', 'bold', ...
        'FontColor', 'white', 'BackgroundColor', C_RED, ...
        'Tooltip', 'Stop X, Y and Z now (SA_CTL_Stop)', 'ButtonPushedFcn', @(~,~) haltAll());
    btnHalt.Layout.Row = 4; btnHalt.Layout.Column = 10;
    chkConfirm = uicheckbox(gMot, 'Text', 'Requires confirmation', 'Value', true, 'FontSize', 12, ...
        'Tooltip', 'Ask before every GO and every step');
    chkConfirm.Layout.Row = 5; chkConfirm.Layout.Column = 10;
    lblMotMsg = uilabel(gMot, 'Text', '', 'FontSize', 13, 'WordWrap', 'on', ...
        'VerticalAlignment', 'top');
    lblMotMsg.Layout.Row = 6; lblMotMsg.Layout.Column = [1 10];

    tabSet = uitab(tg, 'Title', 'Settings', 'BackgroundColor', 'white');
    tabTrg = uitab(tg, 'Title', 'Triggers', 'BackgroundColor', 'white');
    gSet = uigridlayout(tabSet, [2 1], 'RowHeight', {'1x', 'fit'}, 'BackgroundColor', 'white');
    tblSet = uitable(gSet, 'ColumnName', {'Property', 'X', 'Y', 'Z'}, 'RowName', {}, ...
        'ColumnWidth', {230, '1x', '1x', '1x'}, 'FontSize', 12);
    lblSetNote = uilabel(gSet, 'Text', '', 'FontSize', 11, 'FontColor', C_GREY, 'WordWrap', 'on');
    gTrg = uigridlayout(tabTrg, [2 1], 'RowHeight', {'1x', 'fit'}, 'BackgroundColor', 'white');
    tblTrg = uitable(gTrg, 'ColumnName', {'Property', 'X', 'Y', 'Z'}, 'RowName', {}, ...
        'ColumnWidth', {230, '1x', '1x', '1x'}, 'FontSize', 12);
    lblTrgDev = uilabel(gTrg, 'Text', '', 'FontSize', 12, 'WordWrap', 'on');

    foot = uigridlayout(lowerGrid, [1 2], 'ColumnWidth', {'1x', 150}, 'Padding', [0 0 0 0]);
    lblSettingsTime = uilabel(foot, 'Text', 'Settings not read yet', 'FontSize', 11, 'FontColor', C_GREY);
    uibutton(foot, 'Text', 'Refresh settings', 'ButtonPushedFcn', @(~,~) refreshSettings());

    % =================== timer ===================
    t = timer('Name', 'NV_LAB_newScanWindowTimer', 'Period', TICK_PERIOD, ...
        'ExecutionMode', 'fixedSpacing', 'BusyMode', 'drop', ...
        'TimerFcn', @(~,~) safeTick());
    fig.CloseRequestFcn = @(~,~) closeWindow();
    wasScanning = false;
    tickCount = 0;
    lastBanner = [];
    lastGoBusy = [];
    anyMoving = false;          % from the last live read
    motionActive = false;       % a GO was sent and the axes are not yet still
    lastPos = nan(1, 3);        % um, from the last live read
    fieldsFilled = false;       % GO fields get the current position once
    refreshSettings();
    updateLimitsText();
    start(t);

    % =================== live update ===================
    function safeTick()
        try
            tick();
        catch err
            if isvalid(fig)
                lblConn.Text = ['update error: ' err.message];
            end
        end
    end

    function tick()
        if ~isvalid(fig)
            return
        end
        tickCount = tickCount + 1;
        policy = monitorPolicy();
        showScanBanner(policy.ScanActive, policy.ReadLive);
        updateGoEnable();
        if ~policy.PollNow && ~wasScanning
            return      % idle: 2 Hz; moving or new scan: every tick (4 Hz)
        end
        wasScanning = wasScanning || policy.ScanActive;
        if ~policy.ReadLive; return; end
        [id, msg] = stageHandle();
        if isempty(id)
            setConn(C_RED, msg);
            anyMoving = false; motionActive = false;
            lastPos(:) = NaN;
            publishPos();
            updateGoEnable();
            return
        end
        anyFail = false;
        movingNow = false;
        io = struct('Position',@(ch) readI64(id,ch,K.POSITION), ...
            'Target',@(ch) readI64(id,ch,K.TARGET_POSITION), ...
            'State',@(ch) readI32(id,ch,K.CHANNEL_STATE), ...
            'Device',@() readI32(id,0,K.DEVICE_STATE));
        live = newStripScanMonitorRead(io,getappdata(groot,'NV_LAB_newStripScanTelemetry'), ...
            getappdata(groot,'NV_LAB_newStripScanLease'),id,now);
        for a = 1:3
            ok1 = live.PositionOK(a); ok2 = live.TargetOK(a); ok3 = live.StateOK(a);
            updateProperty(lblPos(a),'Text',numOrNa(live.Position(a),ok1,'%.4f'));
            updateProperty(lblTgt(a),'Text',numOrNa(live.Target(a),ok2,'%.4f'));
            anyFail = anyFail || ~(ok1 && ok2 && ok3);
            if ok1
                lastPos(a) = live.Position(a);
            else
                lastPos(a) = NaN;
            end
            if ok3
                st = live.State(a);
                movingNow = movingNow || bitand(st, BIT_MOVING) ~= 0;
                for b = 1:numel(LAMP_BITS)
                    on = bitand(st, uint32(LAMP_BITS(b))) ~= 0;
                    if on
                        updateProperty(lamps(a,b),'Color',ternary(b == 1,C_MOVE,C_ON));
                    else
                        updateProperty(lamps(a,b),'Color',C_OFF);
                    end
                end
                faults = FAULT_NAMES(arrayfun(@(x) bitand(st, uint32(x)) ~= 0, FAULT_BITS));
                busy = BUSY_NAMES(arrayfun(@(x) bitand(st, uint32(x)) ~= 0, BUSY_BITS));
                if ~isempty(faults)
                    updateProperty(lblWarn(a),'Text',strjoin([faults,busy],', '));
                    updateProperty(lblWarn(a),'FontColor',C_RED);
                elseif ~isempty(busy)
                    updateProperty(lblWarn(a),'Text',strjoin(busy,', '));
                    updateProperty(lblWarn(a),'FontColor',C_AMBER);
                else
                    updateProperty(lblWarn(a),'Text','ok');
                    updateProperty(lblWarn(a),'FontColor',C_GREY);
                end
            else
                set(lamps(a, :), 'Color', C_OFF);
                lblWarn(a).Text = 'state n/a';
                lblWarn(a).FontColor = C_RED;
            end
        end
        dst = live.DeviceState; okd = live.DeviceOK;
        if okd
            flags = DEV_NAMES(arrayfun(@(x) bitand(dst, uint32(x)) ~= 0, DEV_BITS));
            if isempty(flags)
                updateProperty(lblDevState,'Text','Device: ok');
                updateProperty(lblDevState,'FontColor',C_GREY);
            else
                updateProperty(lblDevState,'Text',['Device: ' strjoin(flags,', ')]);
                updateProperty(lblDevState,'FontColor',C_RED);
            end
        else
            lblDevState.Text = 'Device: state n/a';
            lblDevState.FontColor = C_RED;
        end
        if anyFail
            setConn(C_AMBER, 'connected - some reads failed');
        else
            setConn(C_ON, 'connected');
        end
        updateProperty(lblUpdated,'Text',['updated ' char(datetime('now','Format','HH:mm:ss'))]);
        publishPos(live.PositionTime);

        % motion bookkeeping
        anyMoving = movingNow;
        if motionActive && ~movingNow
            motionActive = false;
            if startsWith(lblMotMsg.Text, 'Moving')
                showMotMsg(sprintf('Done. Now at X %.4f, Y %.4f, Z %.4f µm.', lastPos), C_TEXT);
            end
        end
        if ~fieldsFilled && all(~isnan(lastPos))
            copyCurrent();
            fieldsFilled = true;
        end
        updateGoEnable();

        if wasScanning && ~isScanning()
            wasScanning = false;
            refreshSettings();      % a scan may have changed trigger settings
        end
    end

    function showScanBanner(on, readLive)
        if isequal(lastBanner,[on readLive]); return; end
        lastBanner = [on readLive];
        if readLive
            set(lblPos,'FontColor',C_TEXT);
            set(lblTgt,'FontColor',[0.35 0.35 0.35]);
        end
        if on
            root.RowHeight{2} = 30;
            if readLive
                lblScan.Text = 'STAGE BUSY  -  live monitoring; GO and steps locked';
            else
                lblScan.Text = 'SCAN RUNNING  -  live paused, showing the last values';
                set([lblPos lblTgt], 'FontColor', C_GREY);
                setConn(C_AMBER, 'scan running - no stage commands sent');
            end
        else
            root.RowHeight{2} = 0;
        end
    end

    function publishPos(stamp)
        % The last read position for the strip scan window's "Get current
        % centre" (it reads this instead of calling the controller).
        setappdata(fig, 'lastPos', lastPos);
        if nargin < 1; stamp = now; end
        setappdata(fig, 'lastPosTime', datetime(stamp,'ConvertFrom','datenum'));
    end

    function setConn(color, txt)
        updateProperty(lampConn,'Color',color);
        updateProperty(lblConn,'Text',txt);
    end

    function updateProperty(control, property, value)
        if ~isequal(control.(property),value); control.(property) = value; end
    end

    % =================== motion ===================
    function updateGoEnable()
        busy = isScanning() || anyMoving || motionActive;
        if isequal(lastGoBusy,busy); return; end
        lastGoBusy = busy;
        if busy
            set([btnGo btnMinus btnPlus], 'Enable', 'off');
            btnGo.BackgroundColor = C_OFF;
        else
            set([btnGo btnMinus btnPlus], 'Enable', 'on');
            btnGo.BackgroundColor = C_ON;
        end
    end

    function showMotMsg(txt, color)
        lblMotMsg.Text = txt;
        lblMotMsg.FontColor = color;
    end

    function copyCurrent()
        for i = 1:3
            if ~isnan(lastPos(i))
                edtGo(i).Value = round(lastPos(i), 4);
            end
        end
    end

    function [negLim, posLim, ok] = getLimits()
        % Main GUI soft limits, clipped to the hard limits.
        ok = false;
        negLim = ClassMCS2.NEGATIVE_HARD_LIMITS;
        posLim = ClassMCS2.POSITIVE_HARD_LIMITS;
        stage = getObjByName(ClassMCS2.NAME);
        if isempty(stage)
            return
        end
        try
            [sNeg, sPos] = stage.ReturnLimits('xyz');
        catch
            return
        end
        if numel(sNeg) ~= 3 || numel(sPos) ~= 3
            return
        end
        negLim = max(sNeg(:)', negLim);
        posLim = min(sPos(:)', posLim);
        ok = true;
    end

    function updateLimitsText()
        [negLim, posLim, ok] = getLimits();
        for i = 1:3
            if ok
                lblLim(i).Text = sprintf('%.1f ... %.1f', negLim(i), posLim(i));
            else
                lblLim(i).Text = 'limits not available';
            end
        end
    end

    function goPressed()
        % Absolute move of X, Y, Z to the GO fields.
        targets = [edtGo.Value];
        if any(~isfinite(targets))
            showMotMsg('Not sent: every axis needs a number.', C_RED);
            return
        end
        startMove(1:3, targets, false);
    end

    function stepPressed(ax, direction)
        % Relative move of one axis by -/+ its step (nm), from the current
        % measured position.
        stepNm = edtStep(ax).Value;
        if ~isfinite(stepNm) || stepNm <= 0
            showMotMsg(sprintf('Not sent: the %s step must be a positive number of nm.', AXES(ax)), C_RED);
            return
        end
        startMove(ax, direction * stepNm * 1e-3, true);     % nm -> um
    end

    function startMove(axIdx, values, isRelative)
        % Checks, optional confirmation, then closed-loop absolute moves of
        % the axes axIdx. values: absolute targets (um), or offsets (um)
        % from the current position when isRelative.
        if isScanning()
            showMotMsg('Not sent: a scan is running.', C_RED);
            return
        end
        if anyMoving || motionActive
            showMotMsg('Not sent: the stage is still moving.', C_RED);
            return
        end
        [id, msg] = stageHandle();
        if isempty(id)
            showMotMsg(['Not sent: ' msg], C_RED);
            return
        end
        [negLim, posLim, okLim] = getLimits();
        updateLimitsText();
        if ~okLim
            showMotMsg('Not sent: the soft limits could not be read from the stage object.', C_RED);
            return
        end

        % fresh state of the axes to move: not moving, referenced, position
        n = numel(axIdx);
        cur = nan(1, n);
        for j = 1:n
            i = axIdx(j);
            [st, okS] = readI32(id, CHANNELS(i), K.CHANNEL_STATE);
            [p, okP] = readI64(id, CHANNELS(i), K.POSITION);
            if ~(okS && okP)
                showMotMsg(sprintf('Not sent: could not read the state of %s.', AXES(i)), C_RED);
                return
            end
            st = uint32(typecast(int32(st), 'uint32'));
            if bitand(st, BIT_MOVING) ~= 0
                showMotMsg(sprintf('Not sent: %s is still moving.', AXES(i)), C_RED);
                return
            end
            if bitand(st, BIT_REFERENCED) == 0
                showMotMsg(sprintf('Not sent: %s is not referenced.', AXES(i)), C_RED);
                return
            end
            cur(j) = p * PM2UM;
        end
        if isRelative
            targets = cur + values;
        else
            targets = values;
        end

        % limits (main GUI soft limits, within the hard limits)
        bad = targets < negLim(axIdx) | targets > posLim(axIdx);
        if any(bad)
            parts = arrayfun(@(j) sprintf('%s %.4f (allowed %.1f ... %.1f)', AXES(axIdx(j)), ...
                targets(j), negLim(axIdx(j)), posLim(axIdx(j))), find(bad), 'UniformOutput', false);
            showMotMsg(['Not sent: outside the limits: ' strjoin(parts, '; ')], C_RED);
            return
        end

        % confirmation, if the checkbox asks for it
        if chkConfirm.Value
            moveLines = arrayfun(@(j) sprintf('%s:  %.4f  ->  %.4f   (%+.4f µm)', AXES(axIdx(j)), ...
                cur(j), targets(j), targets(j) - cur(j)), 1:n, 'UniformOutput', false);
            if isRelative
                head = 'Step this axis?';
            else
                head = 'Move the stage to these absolute positions?';
            end
            question = sprintf('%s\n\n%s', head, strjoin(moveLines, newline));
            if n > 1
                question = sprintf('%s\n\nAll axes start together.', question);
            end
            answer = uiconfirm(fig, question, 'Confirm move', 'Options', {'GO', 'Cancel'}, ...
                'DefaultOption', 2, 'CancelOption', 2, 'Icon', 'warning');
            if ~strcmp(answer, 'GO')
                showMotMsg('Cancelled - nothing sent.', C_GREY);
                return
            end
            if isScanning() || anyMoving || motionActive   % time passed in the dialog
                showMotMsg('Not sent: a scan started or the stage moved meanwhile.', C_RED);
                return
            end
        end

        % send: move mode closed-loop absolute, then move, for each axis
        motionActive = true;
        updateGoEnable();
        for j = 1:n
            i = axIdx(j);
            rc1 = sendCmd('SA_CTL_SetProperty_i32', id, CHANNELS(i), K.MOVE_MODE, int32(MOVE_MODE_CL_ABSOLUTE));
            rc2 = -1;
            if rc1 == 0
                rc2 = sendCmd('SA_CTL_Move', id, CHANNELS(i), int64(round(targets(j) / PM2UM)), 0);
            end
            if rc1 ~= 0 || rc2 ~= 0
                haltAll();
                showMotMsg(sprintf('Move of %s failed (error 0x%04X) - all axes were halted.', ...
                    AXES(i), max(rc1, rc2)), C_RED);
                return
            end
        end
        parts = arrayfun(@(j) sprintf('%s %.4f', AXES(axIdx(j)), targets(j)), 1:n, 'UniformOutput', false);
        showMotMsg(['Moving to ' strjoin(parts, ', ') ' µm ...'], C_MOVE);
    end

    function haltAll()
        % Stop X, Y, Z now. Never disabled; also during a scan.
        [id, msg] = stageHandle();
        if isempty(id)
            showMotMsg(['HALT not sent: ' msg], C_RED);
            return
        end
        failed = {};
        for i = 1:3
            if sendCmd('SA_CTL_Stop', id, CHANNELS(i), 0) ~= 0
                failed{end+1} = AXES(i); %#ok<AGROW>
            end
        end
        if isempty(failed)
            showMotMsg('HALTED: stop sent to X, Y, Z.', C_RED);
        else
            showMotMsg(['HALT: stop failed for ' strjoin(failed, ', ') ' - press again!'], C_RED);
        end
    end

    function rc = sendCmd(fcn, varargin)
        % One DLL call with the lab's 5 ms gap; returns the result code.
        commDelay();
        try
            rc = double(calllib(LIB, fcn, varargin{:}));
        catch
            rc = -1;
        end
    end

    % =================== settings ===================
    function refreshSettings()
        if ~isvalid(fig)
            return
        end
        if isScanning()
            lblSettingsTime.Text = 'Scan running - settings not read (press Refresh after the scan)';
            return
        end
        [id, msg] = stageHandle();
        if isempty(id)
            lblSettingsTime.Text = ['Settings not read: ' msg];
            return
        end
        fig.Pointer = 'watch'; drawnow;

        % device info
        name = readStr(id, 0, K.DEVICE_NAME);
        serial = readStr(id, 0, K.DEVICE_SERIAL);
        [nch, okn] = readI32(id, 0, K.NUMBER_OF_CHANNELS);
        lblDevice.Text = sprintf('%s   S/N %s   %s channels', name, serial, numOrNa(nch, okn, '%d'));

        % per-axis settings
        rowsSet = {'Positioner type'; 'Move mode'; 'Velocity (µm/s)'; 'Acceleration (µm/s²)'; ...
            'Hold time'; 'Max closed-loop frequency (Hz)'; 'Following error (µm)'; ...
            'Range limit (controller, µm)'; 'Soft limits (lab code, µm)'; 'Forced slip'; 'Amplifier'};
        dataSet = cell(numel(rowsSet), 4);
        dataSet(:, 1) = rowsSet;
        softNeg = []; softPos = [];
        try
            [softNeg, softPos] = getObjByName(ClassMCS2.NAME).ReturnLimits('xyz');
        catch
        end
        for a = 1:3
            ch = CHANNELS(a);
            col = a + 1;
            dataSet{1, col} = readStr(id, ch, K.POSITIONER_TYPE_NAME);
            [v, ok] = readI32(id, ch, K.MOVE_MODE);          dataSet{2, col} = enumOrNa(MOVE_MODES, v, ok);
            [v, ok] = readI64(id, ch, K.MOVE_VELOCITY);      dataSet{3, col} = zeroMeans(v * PM2UM, ok, '%.1f', 'no limit');
            [v, ok] = readI64(id, ch, K.MOVE_ACCELERATION);  dataSet{4, col} = zeroMeans(v * PM2UM, ok, '%.1f', 'off');
            [v, ok] = readI32(id, ch, K.HOLD_TIME);
            if ok && v == -1
                dataSet{5, col} = 'infinite';
            else
                dataSet{5, col} = zeroMeans(v, ok, '%d ms', '0 (no hold)');
            end
            [v, ok] = readI32(id, ch, K.MAX_CL_FREQUENCY);   dataSet{6, col} = numOrNa(v, ok, '%d');
            [v, ok] = readI64(id, ch, K.FOLLOWING_ERROR);    dataSet{7, col} = numOrNa(v * PM2UM, ok, '%.4f');
            [vmin, ok1] = readI64(id, ch, K.RANGE_LIMIT_MIN);
            [vmax, ok2] = readI64(id, ch, K.RANGE_LIMIT_MAX);
            if ok1 && ok2 && vmin == 0 && vmax == 0
                dataSet{8, col} = 'off';
            elseif ok1 && ok2
                dataSet{8, col} = sprintf('%.1f ... %.1f', vmin * PM2UM, vmax * PM2UM);
            else
                dataSet{8, col} = 'n/a';
            end
            if numel(softNeg) >= a && numel(softPos) >= a
                dataSet{9, col} = sprintf('%.1f ... %.1f', softNeg(a), softPos(a));
            else
                dataSet{9, col} = 'n/a';
            end
            [v, ok] = readI32(id, ch, K.CONTROL_OPTIONS);
            if ok
                dataSet{10, col} = ternary(bitand(uint32(typecast(int32(v), 'uint32')), uint32(8)) ~= 0, 'disabled', 'enabled');
            else
                dataSet{10, col} = 'n/a';
            end
            [v, ok] = readI32(id, ch, K.AMPLIFIER_ENABLED);  dataSet{11, col} = enumOrNa({0,'off'; 1,'on'}, v, ok);
        end
        tblSet.Data = dataSet;
        lblSetNote.Text = ['Hold time = how long the axis holds the target in closed loop after a move. ', ...
            'Soft limits are the lab code''s limits (ClassMCS2), not the controller''s.'];

        % per-axis triggers
        rowsTrg = {'Output trigger mode'; 'Polarity'; 'Pulse width (µs)'; ...
            'Pos-compare start (µm)'; 'Pos-compare increment (µm)'; 'Pos-compare direction'; ...
            'Pos-compare limits (µm)'};
        dataTrg = cell(numel(rowsTrg), 4);
        dataTrg(:, 1) = rowsTrg;
        for a = 1:3
            ch = CHANNELS(a);
            col = a + 1;
            [v, ok] = readI32(id, ch, K.OUT_TRIG_MODE);        dataTrg{1, col} = enumOrNa(OUT_MODES, v, ok);
            [v, ok] = readI32(id, ch, K.OUT_TRIG_POLARITY);    dataTrg{2, col} = enumOrNa(POLARITIES, v, ok);
            [v, ok] = readI32(id, ch, K.OUT_TRIG_PULSE_WIDTH); dataTrg{3, col} = numOrNa(double(v) / 1000, ok, '%g');
            [v, ok] = readI64(id, ch, K.POS_COMP_START);       dataTrg{4, col} = numOrNa(v * PM2UM, ok, '%.4f');
            [v, ok] = readI64(id, ch, K.POS_COMP_INCREMENT);   dataTrg{5, col} = numOrNa(v * PM2UM, ok, '%.4f');
            [v, ok] = readI32(id, ch, K.POS_COMP_DIRECTION);   dataTrg{6, col} = enumOrNa(DIRECTIONS, v, ok);
            [vmin, ok1] = readI64(id, ch, K.POS_COMP_LIMIT_MIN);
            [vmax, ok2] = readI64(id, ch, K.POS_COMP_LIMIT_MAX);
            if ok1 && ok2
                dataTrg{7, col} = sprintf('%.4f ... %.4f', vmin * PM2UM, vmax * PM2UM);
            else
                dataTrg{7, col} = 'n/a';
            end
        end
        tblTrg.Data = dataTrg;

        % device-level trigger / IO module
        [io, okio] = readI32(id, 0, K.IO_MODULE_OPTIONS);
        if okio
            io = uint32(typecast(int32(io), 'uint32'));
            ioTxt = sprintf('digital output %s, analog output %s, events %s', ...
                onOff(bitand(io, uint32(1))), onOff(bitand(io, uint32(4))), onOff(bitand(io, uint32(2))));
        else
            ioTxt = 'n/a';
        end
        [im, okm] = readI32(id, 0, K.DEV_INPUT_TRIG_MODE);
        [ic, okc] = readI32(id, 0, K.DEV_INPUT_TRIG_COND);
        lblTrgDev.Text = sprintf('Device:   IO module: %s.     Input trigger: %s, condition %s.', ...
            ioTxt, enumOrNa(IN_MODES, im, okm), enumOrNa(CONDITIONS, ic, okc));

        lblSettingsTime.Text = ['Settings read ' char(datetime('now', 'Format', 'HH:mm:ss'))];
        fig.Pointer = 'arrow';
    end

    % =================== helpers ===================
    function tf = isScanning()
        policy = monitorPolicy();
        tf = policy.ScanActive;
    end

    function policy = monitorPolicy()
        legacyScanning = false;
        scanner = getObjByName(StageScanner.NAME);
        if ~isempty(scanner) && isprop(scanner, 'mCurrentlyScanning')
            legacyScanning = logical(scanner.mCurrentlyScanning);
        end
        policy = newStripScanMonitorPolicy(legacyScanning, ...
            isappdata(groot, 'NV_LAB_newStripScanLease'), ...
            motionActive || anyMoving, tickCount, IDLE_EVERY);
    end

    function [id, msg] = stageHandle()
        % The open device handle of the lab's ClassMCS2 object (read only).
        id = []; msg = '';
        stage = getObjByName(ClassMCS2.NAME);
        if isempty(stage)
            msg = 'SmarAct (MCS2) not found';
            return
        end
        if ~libisloaded(LIB)
            msg = 'MCS2 library not loaded';
            return
        end
        w = warning('off', 'MATLAB:structOnObject');
        s = struct(stage);
        warning(w);
        if ~isfield(s, 'id') || isempty(s.id)
            msg = 'MCS2 handle not found';
            return
        end
        id = s.id;
    end

    function commDelay()
        d = tic;
        while toc(d) < ClassMCS2.COMM_DELAY
        end
    end

    function [v, ok] = readI32(id, ch, key)
        commDelay();
        [rc, v] = calllib(LIB, 'SA_CTL_GetProperty_i32', id, ch, key, 0, 1);
        ok = (rc == 0);
        v = double(v);
    end

    function [v, ok] = readI64(id, ch, key)
        commDelay();
        [rc, v] = calllib(LIB, 'SA_CTL_GetProperty_i64', id, ch, key, 0, 1);
        ok = (rc == 0);
        v = double(v);
    end

    function s = readStr(id, ch, key)
        commDelay();
        try
            [rc, s] = calllib(LIB, 'SA_CTL_GetProperty_s', id, ch, key, blanks(64), 64);
            if rc ~= 0
                s = 'n/a';
            else
                s = strtrim(char(s));
            end
        catch
            s = 'n/a';
        end
    end

    function closeWindow()
        if isvalid(t)
            stop(t);
            delete(t);
        end
        delete(fig);
    end
end

% =================== local functions ===================
function out = ternary(cond, a, b)
    if cond
        out = a;
    else
        out = b;
    end
end

function s = numOrNa(v, ok, fmt)
    if ok
        s = sprintf(fmt, v);
    else
        s = 'n/a';
    end
end

function s = zeroMeans(v, ok, fmt, zeroText)
    if ~ok
        s = 'n/a';
    elseif v == 0
        s = zeroText;
    else
        s = sprintf(fmt, v);
    end
end

function s = enumOrNa(table, v, ok)
    if ~ok
        s = 'n/a';
        return
    end
    idx = find(cell2mat(table(:, 1)) == v, 1);
    if isempty(idx)
        s = sprintf('unknown (%d)', v);
    else
        s = table{idx, 2};
    end
end

function s = onOff(bit)
    if bit ~= 0
        s = 'on';
    else
        s = 'off';
    end
end
