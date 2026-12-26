function motion = newStripScanStageInterface(parent)
% Adapter for the existing ClassMCS2.move / limits / HALT paths.
% Constructing this adapter never opens hardware or sends a command.
% Only Begin/Move/Read/Stop, called after the user's Scan/Move action, do so.
% The SmarAct motion callbacks are unchanged; its read-only monitor stays live.
    stage = [];
    scanner = [];
    deviceId = [];
    lease = [];
    stopped = false;
    listeners = {};
    controls = {};
    graphCallbacks = {};
    haltButton = [];
    active = false;
    emergencyHalted = false;
    controlledStop = false;
    startPosition = nan(1,3);
    allowHaltRecovery = false;
    lastTarget = nan(1, 3);
    lastPosition = nan(1,3);
    positionTime = [];
    monitorPositionTime = -Inf;
    pendingState = [];
    pendingTime = [];
    recent = NewStripScanSnapshotCache();
    timing = struct('StateReads',0,'PositionReads',0,'PropertyRpcMs',0, ...
        'CommandGapMs',0,'NativeMoves',0,'NativeMoveMs',0,'NativeMovesByAxis',zeros(1,3), ...
        'Checks',0,'CheckMs',0,'ReusedStateReads',0);
    LIB = 'MCS2';
    KEY = 'NV_LAB_newStripScanLease';
    motion = struct('Begin', @begin, 'Move', @move, 'Read', @read, 'State', @stateOnly, ...
        'Check', @check, 'Stop', @halt, 'End', @release, ...
        'StartPosition',@getStartPosition,'StopForReturn',@stopForReturn,'PrepareReturn',@prepareReturn, ...
        'Statistics',@statisticsSnapshot,'ReadyState',@recentState,'Yield',@yielded);

    function yielded()
        recent.invalidate();
        pendingState = [];
        pendingTime = [];
    end

    function value = statisticsSnapshot()
        value = timing; % Nested getter: never freeze the initial all-zero counters.
    end

    function position = getStartPosition()
        % A nested getter reads the shared value set by Begin. An anonymous
        % @() startPosition captures the initial NaNs when the adapter is built.
        position = startPosition;
    end

    function started = begin(plan)
        started = false;
        assert(~isappdata(groot, KEY), 'NewStripScan:Busy', 'Another new scan or move is active.');
        stage = getObjByName(ClassMCS2.NAME);
        scanner = getObjByName(StageScanner.NAME);
        assert(~isempty(stage) && ~isempty(scanner), 'NewStripScan:MissingStage', ...
            'Open the main GUI and connect the SmarAct stage first.');
        assert(~scanner.mCurrentlyScanning, 'NewStripScan:Busy', 'The main GUI is scanning.');
        assert(libisloaded(LIB), 'NewStripScan:Disconnected', 'MCS2 library is not loaded.');
        state = stageProperties();
        assert(~state.scanRunning, 'NewStripScan:Busy', 'A stage scan is already active.');
        assert(~state.tiltCorrectionEnable, 'NewStripScan:Tilt', ...
            'Disable tilt correction for a scan in physical XYZ coordinates.');
        deviceId = state.id;
        allowHaltRecovery = state.forceStop; % stageProperties returns scalar logical flags.
        checkOtherActivity();
        validateBounds(plan);
        initial = read();
        assert(~initial.Moving, 'NewStripScan:Busy', 'Wait for the current stage movement to finish.');

        % Read the existing preference; do not change the SmarAct window.
        sm = findall(groot, 'Type', 'figure', 'Tag', 'NV_LAB_newScanWindow');
        confirm = true;
        if ~isempty(sm)
            cb = findall(sm(1), '-property', 'Text', 'Text', 'Requires confirmation');
            if ~isempty(cb); confirm = cb(1).Value; end
            haltButton = findall(sm(1), '-property', 'Text', 'Text', 'HALT ALL');
        end
        if confirm
            names = 'XYZ';
            lines = cell(1, 3);
            for a = 1:3
                v = plan.Vectors{a};
                lines{a} = sprintf('%s: %.4f ... %.4f um', names(a), v(1), v(end));
            end
            label = plan.IntensityLabel;
            if strcmp(plan.Mode, 'move'); label = 'Move only; no acquisition'; end
            text = sprintf(['REAL stage movement; %s.\n\n%s\n\n' ...
                '%d points. Integration time: %g ms. Settle: %g ms.\nReturn to centre: %s.\n' ...
                'Stop Scan returns to the measured position at scan start; HALT cancels all motion.'], ...
                label, strjoin(lines, newline), plan.TotalPoints, plan.IntegrationMs, plan.SettleMs, ...
                BooleanHelper.boolToOnOff(plan.ReturnToCentre));
            if strcmp(parent.Tag, 'NV_LAB_stripScanWindow')
                answer = uiconfirm(parent, text, 'Confirm real stage movement', ...
                    'Options', {'GO', 'Cancel'}, 'DefaultOption', 2, 'CancelOption', 2, 'Icon', 'warning');
            else
                answer = questdlg(text, 'Confirm real stage movement', 'GO', 'Cancel', 'Cancel');
            end
            if ~strcmp(answer, 'GO'); return; end
        end
        % Recheck after the confirmation dialog, which dispatches callbacks.
        assert(isgraphics(parent), 'NewStripScan:Stopped', 'The scan setup was closed.');
        assert(~isappdata(groot, KEY) && ~scanner.mCurrentlyScanning, ...
            'NewStripScan:Busy', 'Another scan started while confirmation was open.');
        checkOtherActivity();
        validateBounds(plan);
        initial = read();
        assert(~initial.Moving, 'NewStripScan:Busy', 'The stage moved while confirmation was open.');
        startPosition = initial.Position;
        lease = tempname;
        setappdata(groot, KEY, lease);
        active = true;
        stopped = false;
        emergencyHalted = false;
        controlledStop = false;
        lastTarget(:) = NaN;
        try
            % Reserve the scan interlock. The SmarAct window refuses GO/steps
            % but continues read-only monitoring while this new lease exists.
            scanner.mCurrentlyScanning = true;
            lockMainGui();
            if ~isempty(haltButton)
                % Subscribe to the existing event; its callback is not replaced.
                buttons = [haltButton(:); findall(sm(1), '-property', 'ButtonPushedFcn', 'Text', 'HALT')];
                for h = reshape(buttons, 1, [])
                    listeners{end+1} = addlistener(h, 'ButtonPushed', @(~,~) latchHalt()); %#ok<AGROW>
                end
            end
            started = true;
        catch err
            release();
            rethrow(err)
        end
    end

    function checkOtherActivity()
        experiment = getObjByName(Experiment.current);
        assert(isempty(experiment) || isa(experiment, 'SpcmCounter') || ~experiment.isRunning, ...
            'NewStripScan:Busy', 'Stop the running experiment before moving the stage.');
        joystick = getObjByName(Joystick.NAME);
        assert(isempty(joystick) || ~joystick.isEnabled, ...
            'NewStripScan:Busy', 'Disable the joystick before scanning.');
    end

    function validateBounds(plan)
        [lo, hi] = stage.ReturnLimits('xyz');
        lo = max(lo(:)', ClassMCS2.NEGATIVE_HARD_LIMITS);
        hi = min(hi(:)', ClassMCS2.POSITIVE_HARD_LIMITS);
        assert(numel(lo) == 3 && numel(hi) == 3 && all(isfinite([lo hi])) && all(lo <= hi), ...
            'NewStripScan:Limits', 'Valid main GUI soft limits are required.');
        for a = 1:3
            v = plan.Vectors{a};
            assert(all(v >= lo(a) & v <= hi(a)) && plan.Centre(a) >= lo(a) && plan.Centre(a) <= hi(a), ...
                'NewStripScan:Limits', 'The scan/return position is outside the main GUI limits.');
        end
    end

    function check()
        phase = tic;
        assert(active && ~stopped && isappdata(groot, KEY) && isequal(getappdata(groot, KEY), lease), ...
            'NewStripScan:Stopped', 'Motion was stopped.');
        assert(isvalid(scanner) && scanner.mCurrentlyScanning, ...
            'NewStripScan:Stopped', 'The main GUI stopped the scan.');
        assert(isgraphics(parent), 'NewStripScan:Stopped', 'The scan setup was closed.');
        assert(isequal(stage, getObjByName(ClassMCS2.NAME)) && libisloaded(LIB), ...
            'NewStripScan:Disconnected', 'The stage was disconnected or replaced.');
        props = stageProperties();
        assert(~props.forceStop || allowHaltRecovery, 'NewStripScan:Stopped', 'The stage was halted.');
        assert(~props.scanRunning && isequal(props.id, deviceId), ...
            'NewStripScan:Busy', 'Another stage operation changed the controller.');
        assert(~props.tiltCorrectionEnable, 'NewStripScan:Tilt', 'Tilt correction changed during the scan.');
        checkOtherActivity();
        timing.Checks = timing.Checks+1;
        timing.CheckMs = timing.CheckMs+toc(phase)*1000;
    end

    function move(target)
        check();
        [lo, hi] = stage.ReturnLimits('xyz');
        lo = max(lo(:)', ClassMCS2.NEGATIVE_HARD_LIMITS);
        hi = min(hi(:)', ClassMCS2.POSITIVE_HARD_LIMITS);
        assert(all(isfinite(target)) && all(target >= lo & target <= hi) && stage.PointIsInRange('xyz', target), ...
            'NewStripScan:Limits', 'Movement is outside the current stage limits.');
        % One existing validated Move at a time. Its WaitFor pumps drawnow;
        % cancellation is checked between axes, so a HALT cannot start axis 2/3.
        names = 'xyz';
        pendingState = [];
        state = recentState();
        assert(~state.Moving, 'NewStripScan:Busy', 'Unexpected stage movement.');
        for a = 1:3
            check();
            % Compare requested commands, not noisy encoder readings. The first
            % point commands all axes; subsequent points only change targets.
            if target(a) ~= lastTarget(a) || ~state.InPosition(a) || allowHaltRecovery
                % Native Move pumps GUI events. Until a new snapshot is read,
                % the live monitor must query actual motion instead of reusing
                % a pre-move position or stationary state.
                monitorPositionTime = -Inf;
                recent.invalidate();
                if isappdata(groot,'NV_LAB_newStripScanTelemetry')
                    rmappdata(groot,'NV_LAB_newStripScanTelemetry');
                end
                % Move is the same validated driver implementation used by
                % move(), without emitting a legacy GUI refresh at every pixel.
                timing.NativeMoves = timing.NativeMoves+1;
                timing.NativeMovesByAxis(a) = timing.NativeMovesByAxis(a)+1;
                phase = tic;
                stage.Move(names(a), target(a));
                timing.NativeMoveMs = timing.NativeMoveMs+toc(phase)*1000;
                if stopped && controlledStop; return; end % Expected normal cancellation; no next scan axis.
                allowHaltRecovery = false; % the existing driver asks to recover from a previous HALT
                check();
                state = readSnapshot(false);
                assert(~state.Moving, 'NewStripScan:MoveFailed', ...
                    'The controller still reports movement after the existing movement wait.');
                lastTarget(a) = target(a);
                % In position may become true after the movement wait returns.
                % The scan runner polls that controller flag before settling.
            end
        end
        pendingState = state;
        pendingTime = tic;
    end

    function state = read()
        pendingState = [];
        state = readSnapshot(true);
    end

    function state = stateOnly()
        % Share only the just-completed move's arrival snapshot, once, within
        % the same fast callback. Settling/acquisition still get fresh checks.
        if ~isempty(pendingState) && toc(pendingTime) <= 0.005
            state = pendingState;
            pendingState = [];
        else
            pendingState = [];
            state = readSnapshot(false);
        end
    end

    function state = recentState()
        % A move/trigger can share a freshly validated snapshot in this callback.
        % Post-acquisition State and all full Read calls remain fresh hardware reads.
        [state,reused] = recent.take();
        if reused; timing.ReusedStateReads = timing.ReusedStateReads+1;
        else; state = readSnapshot(false); end
    end

    function state = readSnapshot(withPosition)
        withPosition = withPosition || isempty(positionTime) || toc(positionTime) >= 0.25;
        pos = lastPosition;
        moving = false;
        inPosition = false(1, 3);
        channelState = zeros(1,3,'uint32');
        if withPosition
            % Read XYZ positions first, then all readiness flags together. The
            % trigger snapshot must not age while further positions are queried.
            for a = 1:3
                commDelay();
                phase = tic;
                [rc, p] = calllib(LIB,'SA_CTL_GetProperty_i64',deviceId,a-1,hex2dec('0305001D'),0,1);
                timing.PositionReads = timing.PositionReads+1;
                timing.PropertyRpcMs = timing.PropertyRpcMs+toc(phase)*1000;
                assert(rc == 0,'NewStripScan:Read','Could not read the stage position.');
                pos(a) = double(p)*1e-6;
            end
            poseTime = now;
            poseClock = tic;
        end
        for a = 1:3
            commDelay();
            phase = tic;
            [rc, bits] = calllib(LIB, 'SA_CTL_GetProperty_i32', deviceId, a-1, hex2dec('0305000F'), 0, 1);
            timing.StateReads = timing.StateReads+1;
            timing.PropertyRpcMs = timing.PropertyRpcMs+toc(phase)*1000;
            assert(rc == 0, 'NewStripScan:Read', 'Could not read the stage state.');
            bits = typecast(int32(bits), 'uint32');
            channelState(a) = bits;
            assert(bitand(bits, uint32(hex2dec('80'))) ~= 0, ...
                'NewStripScan:Reference', 'All stage axes must be referenced.');
            faults = uint32(hex2dec('26F00')); % same fault flags as the SmarAct monitor
            assert(bitand(bits, faults) == 0, 'NewStripScan:StageFault', 'The stage reports a motion fault.');
            assert(bitand(bits, uint32(hex2dec('1C'))) == 0, ...
                'NewStripScan:Busy', 'An axis is calibrating/referencing or its move is delayed.');
            moving = moving || bitand(bits, uint32(1)) ~= 0;
            % Same controller "In position" indication as the SmarAct window.
            inPosition(a) = bitand(bits, uint32(hex2dec('80000'))) ~= 0;
        end
        state = struct('Position', pos, 'Moving', moving, 'InPosition', inPosition);
        if withPosition
            lastPosition = pos;
            positionTime = poseClock;
            monitorPositionTime = poseTime;
            setappdata(groot, 'NV_LAB_newStripScanPosition', struct('Position', pos, 'Time', poseTime));
        end
        if active
            % Display-only telemetry. Scan readiness never uses this cache.
            setappdata(groot,'NV_LAB_newStripScanTelemetry',struct( ...
                'Lease',lease,'DeviceId',deviceId,'Position',pos, ...
                'PositionTime',monitorPositionTime,'ChannelState',channelState,'StateTime',now));
        end
        recent.store(state);
    end

    function latchHalt()
        recent.invalidate();
        emergencyHalted = true;
        controlledStop = false;
        stopped = true;
        stage.Halt(); % latch in the existing driver too; existing button sends immediate STOP
    end

    function stopForReturn()
        % A regular controller stop, retaining the configured motion profile.
        % Never invoke the HALT button or set the driver's emergency latch.
        % The runner waits for Moving=false before issuing the validated return.
        if ~active; return; end
        recent.invalidate();
        controlledStop = ~emergencyHalted;
        stopped = true;
        sendStopCommands('NewStripScan:StopFailed','Normal stage stop failed; return is not allowed.');
    end

    function halt()
        if ~active; return; end
        recent.invalidate();
        stopped = true;
        emergencyHalted = true;
        controlledStop = false;
        stage.Halt();
        if ~isempty(haltButton) && isgraphics(haltButton(1))
            callback = haltButton(1).ButtonPushedFcn;
            callback(haltButton(1), []); % reuse existing immediate SA_CTL_Stop on XYZ
            monitor = ancestor(haltButton(1), 'figure');
            messages = findall(monitor, '-property', 'Text', '-regexp', 'Text', '^HALT: stop failed|^HALT not sent');
            assert(isempty(messages), 'NewStripScan:HaltFailed', 'STOP failed; check the SmarAct HALT status.');
        else
            % The monitor may have been closed during a scan. Keep the same
            % emergency stop available, without issuing a new movement.
            sendStopCommands('NewStripScan:HaltFailed','STOP failed; use the controller emergency stop.');
        end
    end

    function sendStopCommands(identifier, message)
        failures = [];
        for ch = 0:2
            commDelay();
            try
                rc = calllib(LIB,'SA_CTL_Stop',deviceId,ch,0);
            catch
                rc = -1;
            end
            failures(end+1) = rc; %#ok<AGROW>
        end
        assert(all(failures == 0),identifier,message);
    end

    function prepareReturn()
        recent.invalidate();
        assert(controlledStop && ~emergencyHalted, 'NewStripScan:Stopped', ...
            'Return cancelled by HALT or another stop.');
        props = stageProperties();
        assert(~props.forceStop, 'NewStripScan:Stopped', 'Return cancelled: the stage was halted.');
        controlledStop = false;
        stopped = false;
        allowHaltRecovery = false; % Never recover an emergency HALT automatically.
        lastTarget(:) = NaN; % An interrupted move may not have reached its previous target.
        check(); % Same ownership, connection and activity checks as every move.
    end

    function props = stageProperties()
        warnings = warning('off', 'MATLAB:structOnObject');
        restore = onCleanup(@() warning(warnings));
        props = struct(stage); % read-only access, as in the existing SmarAct window
        props = newStripScanStageFlags(props);
    end

    function lockMainGui()
        mains = findall(groot, 'Type', 'figure', '-regexp', 'Name', 'ImageNVC');
        for f = reshape(mains, 1, [])
            ui = findall(f, 'Type', 'uicontrol');
            for h = reshape(ui, 1, [])
                % Unlabelled controls may return numeric [] for String.
                % Only real text labels may be searched for a HALT button.
                if newStripScanIsHaltLabel(h.String); continue; end
                controls{end+1} = {h, h.Enable}; %#ok<AGROW>
                h.Enable = 'off';
            end
            % The old main image can otherwise still dispatch its Move-to callback.
            graphics = findall(f, '-property', 'ButtonDownFcn', '-property', 'PickableParts');
            for h = reshape(graphics, 1, [])
                if isprop(h, 'XData') || strcmp(h.Type, 'axes')
                    graphCallbacks{end+1} = {h, h.ButtonDownFcn, h.PickableParts}; %#ok<AGROW>
                    h.ButtonDownFcn = [];
                    h.PickableParts = 'none';
                end
            end
        end
    end

    function release()
        for i = 1:numel(listeners)
            if isvalid(listeners{i}); delete(listeners{i}); end
        end
        listeners = {};
        for i = 1:numel(controls)
            item = controls{i};
            if isgraphics(item{1}); item{1}.Enable = item{2}; end
        end
        controls = {};
        for i = 1:numel(graphCallbacks)
            item = graphCallbacks{i};
            if isgraphics(item{1})
                item{1}.ButtonDownFcn = item{2};
                item{1}.PickableParts = item{3};
            end
        end
        graphCallbacks = {};
        if active && isappdata(groot, KEY) && isequal(getappdata(groot, KEY), lease)
            if ~isempty(scanner) && isvalid(scanner); scanner.mCurrentlyScanning = false; end
            rmappdata(groot, KEY);
            if isappdata(groot,'NV_LAB_newStripScanTelemetry')
                rmappdata(groot,'NV_LAB_newStripScanTelemetry');
            end
        end
        active = false;
    end

    function commDelay()
        % Same inter-command gap as the original movement/monitor code.
        clock = tic;
        while toc(clock) < ClassMCS2.COMM_DELAY; end
        timing.CommandGapMs = timing.CommandGapMs+toc(clock)*1000;
    end
end
