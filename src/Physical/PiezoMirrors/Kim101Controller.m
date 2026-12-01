classdef Kim101Controller < handle
    % Kim101Controller - one Thorlabs KIM101 K-Cube (4-channel piezo inertia
    % driver, e.g. for PIM1 mirror mounts), through the Kinesis .NET API.
    %
    % Positions are the KIM101's open-loop STEP COUNTERS (int32). There is
    % no encoder: the counter is what the controller has commanded, it is
    % reset to 0 when the cube is power-cycled, and the real angle per step
    % differs between directions and between actuators.
    %
    % Channels are numbered 1..4 as printed on the cube (Kinesis Channel1..4).
    %
    %   c = Kim101Controller(struct('serial','97103198'));
    %   c = Kim101Controller(struct('serial','sim1','dummy',true));   % no hardware
    %   p = c.getPosition(1);  c.moveTo(1, p+100);  c.moveBy(2, -50);
    %
    % Created 2026-11-23 for Setup 4 (new code; does not use or change
    % prod\Physical\MirrorStage\ClassKim101.m).

    properties (Constant)
        KINESIS_DIR = 'C:\Program Files\Thorlabs\Kinesis\';
        N_CHANNELS = 4;
    end

    properties (SetAccess = private)
        serial              % char, serial number of the cube
        nickname            % char, label from the json
        isDummy = false     % true = simulated, no hardware
        device              % Kinesis KCubeInertialMotor object ([] in dummy)
        channelEnums        % .NET Array of InertialMotorStatus.MotorChannels
        stepRate = [500 500 500 500]  % steps/s per channel, used for timeouts
        timeoutMarginMs = 3000
    end

    properties (Access = private)
        dummyPos = zeros(1, 4)   % simulated counters
        % Non-blocking moves (startMoveTo / isMoving), one entry per channel.
        % NaN target = no move pending.
        pendTarget = nan(1, 4)   % counter value the move should end at
        pendStart  = zeros(1, 4, 'uint64') % tic value when the move started
        pendLastPos = zeros(1, 4)          % last counter read while moving
        pendLastChg = zeros(1, 4, 'uint64')% tic value of the last counter change
        pendFrom   = zeros(1, 4) % counter when the move started
        lastPos = nan(1, 4)      % last counter read per channel (NaN = none yet)
        lastPosT = zeros(1, 4, 'uint64')   % tic value of that reading
    end

    properties
        stallSec = 2   % non-blocking move: counter unchanged this long = finished
        % Dummy only, for tests: the next readings of a channel return 0 (as the
        % real cube once did right after a Stop), 1x4 counts of readings.
        dummyZeroReads = zeros(1, 4)
    end

    methods
        function obj = Kim101Controller(cfg)
            % cfg fields: serial (required), nickname, dummy,
            %             pollingMs (250), stepRate, stepAcceleration
            %             (scalar or 1x4; [] = keep the cube's settings)
            if ~isfield(cfg, 'serial') || isempty(cfg.serial)
                error('Kim101Controller:config', 'KIM101 config needs a "serial".');
            end
            obj.serial   = Kim101Controller.toChar(cfg.serial);
            obj.nickname = Kim101Controller.field(cfg, 'nickname', obj.serial);
            obj.isDummy  = logical(Kim101Controller.field(cfg, 'dummy', false));
            pollingMs    = Kim101Controller.field(cfg, 'pollingMs', 250);

            if obj.isDummy
                fprintf('KIM101 %s (%s): DUMMY mode, no hardware.\n', obj.nickname, obj.serial);
            else
                obj.connect(pollingMs);
            end

            rate = Kim101Controller.field(cfg, 'stepRate', []);
            acc  = Kim101Controller.field(cfg, 'stepAcceleration', []);
            if ~isempty(rate) || ~isempty(acc)
                obj.setDriveParameters(rate, acc);
            else
                obj.readStepRate();
            end
        end

        function delete(obj)
            obj.disconnect();
        end

        function disconnect(obj)
            if isempty(obj.device), return; end
            try
                obj.device.StopPolling();
                obj.device.Disconnect();
            catch err
                warning('Kim101Controller:disconnect', ...
                    'KIM101 %s: disconnect failed: %s', obj.serial, err.message);
            end
            obj.device = [];
        end

        % ---------------- position ----------------
        function pos = getPosition(obj, ch)
            % Step counter of channel ch (1..4); ch may be a vector.
            % A reading that jumped further than the cube can have stepped
            % since the last one (the real cube once returned 0 right after a
            % Stop, and a relative move computed from it went the wrong way)
            % is read again, for up to 0.5 s.
            obj.checkChannel(ch);
            pos = zeros(size(ch));
            for k = 1:numel(ch)
                c = ch(k);
                v = obj.readRaw(c);
                if ~isnan(obj.lastPos(c))
                    for attempt = 1:10
                        maxJump = max(obj.stepRate(c), 1) * toc(obj.lastPosT(c)) * 1.5 + 50;
                        if abs(v - obj.lastPos(c)) <= maxJump, break; end
                        if attempt == 10
                            warning('Kim101Controller:jump', ['KIM101 %s ch%d: the counter jumped from %d to %d ' ...
                                'and stays there (moved by hand or by another program?): using it.'], ...
                                obj.serial, c, obj.lastPos(c), v);
                            break
                        end
                        pause(0.05);
                        v = obj.readRaw(c);
                    end
                end
                obj.lastPos(c) = v;
                obj.lastPosT(c) = tic;
                pos(k) = v;
            end
        end

        function moveTo(obj, ch, target)
            % Blocking absolute move of one channel to step count `target`.
            obj.checkChannel(ch);
            target = round(target);
            if abs(target) > intmax('int32')
                error('Kim101Controller:range', 'Target %g outside int32.', target);
            end
            dist = abs(target - obj.getPosition(ch));
            if dist == 0, return; end
            timeoutMs = obj.timeoutFor(ch, dist);
            if obj.isDummy
                obj.dummyPos(ch) = target;
            else
                obj.device.MoveTo(obj.chEnum(ch), int32(target), timeoutMs);
            end
            obj.lastPos(ch) = target;              % the jump is on purpose: check the reading against the target
            obj.lastPosT(ch) = tic;
            got = obj.getPosition(ch);
            if got ~= target
                warning('Kim101Controller:notReached', ...
                    'KIM101 %s ch%d: asked %d, counter reads %d.', obj.serial, ch, target, got);
            end
        end

        function moveBy(obj, ch, delta)
            % Blocking relative move (steps). Implemented as moveTo so the
            % end point is exact (no jog-size rounding).
            obj.moveTo(ch, obj.getPosition(ch) + round(delta));
        end

        % ---------------- non-blocking moves (for GUIs) ----------------
        function startMoveTo(obj, ch, target)
            % Start an absolute move of one channel and return at once.
            % Poll isMoving(ch) until it returns false. Do not start a
            % second move on the same cube while one is running.
            obj.checkChannel(ch);
            if ~isscalar(ch), error('Kim101Controller:channel', 'startMoveTo takes one channel.'); end
            target = round(target);
            if abs(target) > intmax('int32')
                error('Kim101Controller:range', 'Target %g outside int32.', target);
            end
            cur = obj.getPosition(ch);
            if cur == target, obj.pendTarget(ch) = NaN; return; end
            t = tic;
            obj.pendTarget(ch) = target;
            obj.pendStart(ch)  = t;
            obj.pendLastPos(ch) = cur;
            obj.pendLastChg(ch) = t;
            obj.pendFrom(ch) = cur;
            if ~obj.isDummy
                % waitTimeout = 0: Kinesis sends the command and returns.
                obj.device.MoveTo(obj.chEnum(ch), int32(target), 0);
            end
        end

        function tf = isMoving(obj, ch)
            % True while a move started by startMoveTo on channel ch is
            % running. Ends when the counter reaches the target, when it
            % stops changing for stallSec, or after the move's timeout.
            obj.checkChannel(ch);
            tf = false;
            target = obj.pendTarget(ch);
            if isnan(target), return; end
            pos = obj.getPosition(ch);
            if pos == target
                obj.pendTarget(ch) = NaN;
                return
            end
            if pos ~= obj.pendLastPos(ch)
                obj.pendLastPos(ch) = pos;
                obj.pendLastChg(ch) = tic;
            end
            stalled = toc(obj.pendLastChg(ch)) > obj.stallSec;
            timedOut = toc(obj.pendStart(ch)) * 1000 > obj.timeoutFor(ch, abs(target - obj.pendFrom(ch)));
            if stalled || timedOut
                obj.pendTarget(ch) = NaN;
                warning('Kim101Controller:notReached', ...
                    'KIM101 %s ch%d: asked %d, counter reads %d.', obj.serial, ch, target, pos);
                return
            end
            tf = true;
        end

        function tf = anyMoving(obj)
            tf = false;
            for ch = 1:obj.N_CHANNELS
                if obj.isMoving(ch), tf = true; end
            end
        end

        function stop(obj, ch)
            if nargin < 2, ch = 1:obj.N_CHANNELS; end
            for k = ch(:)'
                if obj.isDummy, obj.advanceDummy(k); end
                obj.pendTarget(k) = NaN;
            end
            if obj.isDummy, return; end
            for k = ch(:)'
                try
                    obj.device.Stop(obj.chEnum(k));
                catch err
                    warning('Kim101Controller:stop', 'Stop ch%d failed: %s', k, err.message);
                end
            end
        end

        function setPositionAs(obj, ch, value)
            % Redefine the counter of channel ch as `value`. DOES NOT MOVE.
            obj.checkChannel(ch);
            obj.pendTarget(ch) = NaN;
            if obj.isDummy
                obj.dummyPos(ch) = round(value);
            else
                obj.device.SetPositionAs(obj.chEnum(ch), int32(round(value)));
            end
            obj.lastPos(ch) = NaN;                 % a jump on purpose
        end

        % ---------------- drive parameters ----------------
        function setDriveParameters(obj, stepRate, stepAcceleration)
            % stepRate [steps/s], stepAcceleration [steps/s^2]; scalar or
            % 1x4; [] leaves that parameter unchanged.
            if ~isempty(stepRate),         stepRate = obj.expand(stepRate); end
            if ~isempty(stepAcceleration), stepAcceleration = obj.expand(stepAcceleration); end
            if obj.isDummy
                if ~isempty(stepRate), obj.stepRate = stepRate; end
                return
            end
            try
                import Thorlabs.MotionControl.KCube.InertialMotorCLI.*
                config   = obj.device.GetInertialMotorConfiguration(obj.serial);
                settings = ThorlabsInertialMotorSettings.GetSettings(config);
                for ch = 1:obj.N_CHANNELS
                    drv = settings.Drive.Channel(obj.chEnum(ch));
                    if ~isempty(stepRate),         drv.StepRate = int32(stepRate(ch)); end
                    if ~isempty(stepAcceleration), drv.StepAcceleration = int32(stepAcceleration(ch)); end
                end
                obj.device.SetSettings(settings, true, true);
            catch err
                warning('Kim101Controller:drive', ...
                    'KIM101 %s: could not set drive parameters (%s). Using the cube''s own settings.', ...
                    obj.serial, err.message);
            end
            obj.readStepRate();
        end

        function rate = getStepRate(obj)
            rate = obj.stepRate;
        end
    end

    methods (Access = private)
        function connect(obj, pollingMs)
            dlls = {'Thorlabs.MotionControl.DeviceManagerCLI.dll', ...
                    'Thorlabs.MotionControl.GenericMotorCLI.dll', ...
                    'Thorlabs.MotionControl.KCube.InertialMotorCLI.dll'};
            for k = 1:numel(dlls)
                p = [obj.KINESIS_DIR dlls{k}];
                if ~isfile(p)
                    error('Kim101Controller:kinesis', ...
                        'Kinesis DLL not found: %s\nInstall Kinesis (64-bit) or fix KINESIS_DIR.', p);
                end
                NET.addAssembly(p);
            end
            import Thorlabs.MotionControl.DeviceManagerCLI.*
            import Thorlabs.MotionControl.KCube.InertialMotorCLI.*

            DeviceManagerCLI.BuildDeviceList();
            list = DeviceManagerCLI.GetDeviceList(int32(97));   % 97 = KIM101 prefix
            found = {};
            for k = 0:list.Count-1, found{end+1} = char(list.Item(k)); end %#ok<AGROW>
            if ~any(strcmp(found, obj.serial))
                error('Kim101Controller:notFound', ...
                    'KIM101 %s not found. Connected KIM101s: %s\n(Close the Kinesis GUI if it is open: it holds the USB connection.)', ...
                    obj.serial, strjoin([found {''}], ' '));
            end

            hint = ['Power-cycle this cube (unplug its power supply for ~5 s, plug it back, wait ~10 s), ' ...
                'check that the Kinesis GUI is closed, then connect again.'];
            dev = KCubeInertialMotor.CreateKCubeInertialMotor(obj.serial);
            try
                dev.Connect(obj.serial);
            catch err
                error('Kim101Controller:connect', 'KIM101 %s (%s) is on USB but did not connect: %s\n%s', ...
                    obj.nickname, obj.serial, Kim101Controller.firstLine(err.message), hint);
            end
            obj.device = dev;
            try
                dev.WaitForSettingsInitialized(10000);
                dev.StartPolling(pollingMs);
                pause(0.5);
                dev.EnableDevice();
                pause(0.5);
                asm = dev.GetType().Assembly;
                obj.channelEnums = asm.GetType( ...
                    'Thorlabs.MotionControl.KCube.InertialMotorCLI.InertialMotorStatus+MotorChannels').GetEnumValues();
            catch err
                obj.disconnect();
                error('Kim101Controller:connect', 'KIM101 %s (%s) connected but did not start: %s\n%s', ...
                    obj.nickname, obj.serial, Kim101Controller.firstLine(err.message), hint);
            end
            fprintf('KIM101 %s (%s) connected.\n', obj.nickname, obj.serial);
        end

        function readStepRate(obj)
            if obj.isDummy, return; end
            try
                import Thorlabs.MotionControl.KCube.InertialMotorCLI.*
                config   = obj.device.GetInertialMotorConfiguration(obj.serial);
                settings = ThorlabsInertialMotorSettings.GetSettings(config);
                for ch = 1:obj.N_CHANNELS
                    obj.stepRate(ch) = double(settings.Drive.Channel(obj.chEnum(ch)).StepRate);
                end
            catch
                % keep the default (500 steps/s) for timeouts
            end
        end

        function v = readRaw(obj, ch)
            if obj.isDummy
                obj.advanceDummy(ch);
                v = obj.dummyPos(ch);
                if obj.dummyZeroReads(ch) > 0
                    obj.dummyZeroReads(ch) = obj.dummyZeroReads(ch) - 1;
                    v = 0;
                end
            else
                v = double(obj.device.GetPosition(obj.chEnum(ch)));
            end
        end

        function advanceDummy(obj, ch)
            % Dummy mode: move the simulated counter toward the pending
            % target at stepRate, so non-blocking moves take real time.
            target = obj.pendTarget(ch);
            if isnan(target), return; end
            from = obj.pendFrom(ch);
            done = toc(obj.pendStart(ch)) * max(obj.stepRate(ch), 1);
            d = target - from;
            if done >= abs(d)
                obj.dummyPos(ch) = target;
            else
                obj.dummyPos(ch) = from + sign(d) * floor(done);
            end
        end

        function e = chEnum(obj, ch)
            e = obj.channelEnums.GetValue(ch - 1);
        end

        function ms = timeoutFor(obj, ch, dist)
            rate = max(obj.stepRate(ch), 1);
            ms = round(1000 * dist / rate * 1.5) + obj.timeoutMarginMs;
        end

        function checkChannel(obj, ch)
            if any(ch ~= round(ch)) || any(ch < 1) || any(ch > obj.N_CHANNELS)
                error('Kim101Controller:channel', 'Channel must be 1..4 (got %s).', mat2str(ch));
            end
        end

        function v = expand(obj, v)
            if isscalar(v), v = repmat(v, 1, obj.N_CHANNELS); end
            v = double(v(:)');
            if numel(v) ~= obj.N_CHANNELS
                error('Kim101Controller:config', 'Expected a scalar or 4 values.');
            end
        end
    end

    methods (Static, Access = private)
        function v = field(s, name, default)
            if isfield(s, name) && ~isempty(s.(name)), v = s.(name); else, v = default; end
        end
        function c = toChar(v)
            if isnumeric(v), c = sprintf('%d', v); else, c = char(v); end
        end
        function s = firstLine(msg)
            % A Kinesis error reads "Message: ...\nSource: ...\nHelpLink: ...": keep the message.
            s = strtrim(regexprep(strtok(char(msg), sprintf('\n')), '^Message:\s*', ''));
        end
    end
end
