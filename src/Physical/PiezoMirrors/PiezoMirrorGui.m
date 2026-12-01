classdef PiezoMirrorGui < handle
    % PiezoMirrorGui - window to drive the PIM1 piezo mirrors (KIM101 cubes).
    %
    %   PiezoMirrorGui                    % setup json below, all mirrors
    %   PiezoMirrorGui(jsonFile)          % another json (or a struct, see PiezoMirrors.init)
    %   PiezoMirrorGui(jsonFile, 'sted')  % only some groups / mirrors
    %   PiezoMirrorGui([], [], [], false) % without the camera window
    %
    % 4th argument camera: [] (default) = open the camera (first found) in a
    % live window (CameraFeed) that keeps showing it all the time; false =
    % no camera; a ThorlabsCamera, or a ThorlabsCamera config struct = that
    % one. If the camera cannot be opened (e.g. ThorCam holds it) the GUI
    % still opens; "Camera feed" tries again. Scripts (alignLaser, findSpot,
    % ...) opened while the feed runs share the camera with it. Closing the
    % GUI closes the camera window too.
    %
    % If PiezoMirrors is already connected in this MATLAB session, the GUI
    % uses that connection (scripts and GUI share it). Closing the window
    % leaves the cubes connected; use "Disconnect" or PiezoMirrors.close
    % to release them (e.g. for the Kinesis GUI).
    %
    % Moves are non-blocking (STOP works during a move). Positions are the
    % KIM101 open-loop step counters, not measured angles. The window shows
    % the step -> mirror tilt conversion: the json "uradPerStep" calibration
    % if the mirror has one, else the nominal PIM1 figure (~0.5 urad/step,
    % real steps vary >20% and differ between + and -).
    %
    % Keys: Esc = STOP ALL (always). With "Keyboard nudge" ticked:
    %       arrows = move by the step size, Shift+arrow = 10x.

    properties (Constant)
        DEFAULT_JSON = 'G:\My Drive\NV Lab\Control code\Lab json\Setup 4\setupInfoNiDaq_noPDL_mirrors.json';
        TICK_S = 0.25            % position polling period
    end

    properties
        confirmAbove = 2000      % ask before a single move larger than this (steps)
        logDir = 'C:\lab'        % position log CSV, GUI log, saved positions (if no counters file)
    end

    properties (SetAccess = private)
        fig                      % uifigure
        src                      % json path or struct
        only                     % group / mirror filter ([] = all)
        moving = []              % PiezoMirror currently moving, [] = none
        feed = []                % CameraFeed (live camera window), [] = none
        tmr = []                 % this window's position timer
    end

    properties (Access = private)
        ui = struct()
        undo                    % containers.Map mirror name -> Nx2 positions
        tickCount = 0
        lastErr = ''
        cameraArg = []           % 4th constructor argument (see above)
    end

    methods
        function obj = PiezoMirrorGui(src, only, logDir, camera)
            if nargin < 1 || isempty(src), src = PiezoMirrorGui.DEFAULT_JSON; end
            if nargin < 2, only = []; end
            if nargin >= 3 && ~isempty(logDir), obj.logDir = logDir; end
            old = findall(groot, 'Type', 'figure', 'Tag', 'PiezoMirrorGui');
            if ~isempty(old)
                figure(old(1));
                error('PiezoMirrorGui:open', 'The piezo mirror GUI is already open.');
            end
            obj.src = src;
            obj.only = only;
            if nargin >= 4, obj.cameraArg = camera; end
            obj.undo = containers.Map('KeyType', 'char', 'ValueType', 'any');
            obj.build();
            obj.connect();
            obj.startTimer();
            obj.openFeed(true);
        end

        function delete(obj)
            obj.killTimer();
            obj.closeFeed();
            if ~isempty(obj.fig) && isvalid(obj.fig), delete(obj.fig); end
        end

        function openFeed(obj, quiet)
            % Open (or bring to the front) the live camera window.
            if nargin < 2, quiet = false; end
            obj.ensureTimer();
            if ~isempty(obj.feed) && isvalid(obj.feed) && obj.feed.isOpen()
                figure(obj.feed.fig);
                return
            end
            c = obj.cameraArg;
            if isequal(c, false)
                if ~quiet, obj.alert('This window was opened without a camera (4th argument false).'); end
                return
            end
            if exist('CameraFeed', 'class') ~= 8
                addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
            end
            try
                obj.feed = CameraFeed(c);
                obj.log('Camera feed: camera %s', obj.feed.cam.serial);
            catch err
                obj.feed = [];
                obj.log('Camera feed not opened: %s', err.message);
                if ~quiet, obj.alert(sprintf('Camera feed not opened:\n%s', err.message), 'Camera'); end
            end
        end

        % ---------------- actions (also callable from scripts/tests) ----------------
        function moveBy(obj, delta)
            m = obj.current();
            if isempty(m), return; end
            obj.moveTo(m.getPosition() + round(delta(:)'));
        end

        function moveTo(obj, target, pushUndo)
            % target [x y] steps; NaN keeps that axis.
            if nargin < 3, pushUndo = true; end
            obj.ensureTimer();
            m = obj.current();
            if isempty(m), return; end
            obj.checkMoveDone();          % look now: do not rely on the timer having seen the end
            if ~isempty(obj.moving)
                obj.alert('Wait for the current move to finish (or press STOP).'); return
            end
            cur = m.getPosition();
            t = double(target(:)');
            t(isnan(t)) = cur(isnan(t));
            t = round(t);
            if isequal(t, cur), return; end
            if max(abs(t - cur)) > obj.confirmAbove
                if ~obj.confirm(sprintf('Move %s by %s steps?', m.name, mat2str(t - cur)), 'Large move'), return; end
            end
            try
                m.startMoveTo(t);
            catch err
                obj.alert(err.message); return
            end
            if pushUndo
                obj.pushUndo(m.name, cur);
            end
            obj.moving = m;
            obj.log('%s: move %s -> %s', m.name, mat2str(cur), mat2str(t));
            obj.refreshEnable();
        end

        function stopAll(obj)
            obj.ensureTimer();
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            for k = 1:numel(inst.mirrors)
                try, inst.mirrors{k}.stop(); catch, end
            end
            for k = 1:numel(inst.controllers)
                try, inst.controllers{k}.stop(); catch, end
            end
            if ~isempty(obj.moving)
                obj.log('STOP: %s stopped at %s', obj.moving.name, mat2str(obj.moving.getPosition()));
            else
                obj.log('STOP (nothing was moving)');
            end
            obj.moving = [];
            obj.refreshEnable();
        end

        function close(obj)
            obj.onClose();
        end

        function checkMoveDone(obj)
            % Clears "moving" if the move has ended. The timer does this
            % every tick; moveTo and the keys also do it right away, so a
            % late or stopped timer never blocks the next move.
            if isempty(obj.moving), return; end
            try
                if ~isvalid(obj.moving)
                    obj.moving = [];
                elseif ~obj.moving.isMoving()
                    obj.log('%s: done, at %s', obj.moving.name, mat2str(obj.moving.getPosition()));
                    obj.moving = [];
                else
                    return
                end
            catch err
                obj.log('%s: cannot read its state (%s): treated as stopped', obj.moving.name, err.message);
                obj.moving = [];
            end
            obj.refreshEnable();
        end

        function ensureTimer(obj)
            % The timer polls moves and positions. MATLAB stops a timer for
            % good when its callback errors, and other code may stop or
            % delete timers: start it again if so.
            try
                if isempty(obj.tmr) || ~isvalid(obj.tmr)
                    obj.startTimer();
                    obj.log('position timer was gone: started again');
                elseif ~strcmp(obj.tmr.Running, 'on')
                    start(obj.tmr);
                    obj.log('position timer had stopped: started again');
                end
            catch err
                try, obj.log('cannot start the position timer: %s', err.message); catch, end
            end
        end
    end

    methods (Access = private)
        % ================= UI =================
        function build(obj)
            f = uifigure('Name', 'Piezo mirrors', 'Tag', 'PiezoMirrorGui', ...
                'Position', [100 100 1200 660], 'CloseRequestFcn', @(~, ~) obj.onClose(), ...
                'WindowKeyPressFcn', @(~, e) obj.onKey(e));
            obj.fig = f;
            g = uigridlayout(f, [1 3], 'ColumnWidth', {260, '1x', 320});

            % ---- left: connection + overview
            pl = uipanel(g, 'Title', 'Connection');
            gl = uigridlayout(pl, [7 2], 'RowHeight', {22, 60, 22, '1x', 30, 30, 40}, 'ColumnWidth', {'1x', '1x'});
            uilabel(gl, 'Text', 'Mirror:', 'FontWeight', 'bold');
            obj.ui.mirror = uidropdown(gl, 'Items', {}, 'ValueChangedFcn', @(~, ~) obj.onMirrorChanged());
            obj.ui.status = uitextarea(gl, 'Editable', 'off', 'FontSize', 11);
            obj.ui.status.Layout.Column = [1 2];
            l = uilabel(gl, 'Text', 'All mirrors [x y] steps:');
            l.Layout.Column = [1 2];
            obj.ui.table = uitable(gl, 'ColumnName', {'mirror', 'x (steps)', 'y (steps)'}, 'RowName', {}, ...
                'ColumnWidth', {80, 'auto', 'auto'});
            obj.ui.table.Layout.Column = [1 2];
            obj.ui.connect = uibutton(gl, 'Text', 'Connect', 'ButtonPushedFcn', @(~, ~) obj.connect());
            obj.ui.disconnect = uibutton(gl, 'Text', 'Disconnect', 'ButtonPushedFcn', @(~, ~) obj.disconnect());
            obj.ui.save = uibutton(gl, 'Text', 'Save positions to log', ...
                'ButtonPushedFcn', @(~, ~) obj.saveAllToLog(), 'Tooltip', 'Write all mirror positions to the position log');
            obj.ui.camera = uibutton(gl, 'Text', 'Camera feed', 'ButtonPushedFcn', @(~, ~) obj.openFeed(false), ...
                'Tooltip', 'Open (or bring to the front) the live camera window');
            obj.ui.source = uilabel(gl, 'Text', '', 'FontSize', 10, 'WordWrap', 'on');
            obj.ui.source.Layout.Column = [1 2];

            % ---- centre: move
            pc = uipanel(g, 'Title', 'Move');
            % the arrow pad ('1x') takes whatever height is left, so nothing
            % is cut on small or scaled screens; scrolls if really too small
            gc = uigridlayout(pc, [8 1], 'RowHeight', {44, 'fit', 'fit', '1x', 30, 30, 30, 50}, 'Scrollable', 'on');
            gp = uigridlayout(gc, [1 2], 'ColumnWidth', {'1x', 90}, 'Padding', 0);
            obj.ui.pos = uilabel(gp, 'Text', 'x = -   y = -', 'FontSize', 22, 'FontWeight', 'bold', ...
                'HorizontalAlignment', 'center');
            gm = uigridlayout(gp, [1 2], 'ColumnWidth', {20, '1x'}, 'Padding', 0);
            obj.ui.lamp = uilamp(gm, 'Color', [0.6 0.6 0.6]);
            obj.ui.lampText = uilabel(gm, 'Text', 'idle');
            obj.ui.limits = uilabel(gc, 'Text', '', 'FontSize', 11, 'WordWrap', 'on');
            obj.ui.units = uilabel(gc, 'Text', '', 'FontSize', 11, 'WordWrap', 'on', ...
                'FontColor', [0.15 0.3 0.6]);

            % 3x3 arrow pad, centred by flexible side columns; rows share the height
            ga = uigridlayout(gc, [3 5], 'ColumnWidth', {'1x', 80, 80, 80, '1x'}, ...
                'RowHeight', {'1x', '1x', '1x'}, 'Padding', [5 5 5 5], 'RowSpacing', 6);
            obj.ui.up = uibutton(ga, 'Text', [char(9650) ' Y+'], 'FontSize', 14, 'ButtonPushedFcn', @(~, ~) obj.nudge([0 1]));
            obj.ui.left = uibutton(ga, 'Text', [char(9664) ' X-'], 'FontSize', 14, 'ButtonPushedFcn', @(~, ~) obj.nudge([-1 0]));
            obj.ui.stopSmall = uibutton(ga, 'Text', 'STOP', 'FontWeight', 'bold', ...
                'BackgroundColor', [0.95 0.6 0.6], 'ButtonPushedFcn', @(~, ~) obj.stopAll());
            obj.ui.right = uibutton(ga, 'Text', ['X+ ' char(9654)], 'FontSize', 14, 'ButtonPushedFcn', @(~, ~) obj.nudge([1 0]));
            obj.ui.down = uibutton(ga, 'Text', [char(9660) ' Y-'], 'FontSize', 14, 'ButtonPushedFcn', @(~, ~) obj.nudge([0 -1]));
            place = {obj.ui.up, [1 3]; obj.ui.left, [2 2]; obj.ui.stopSmall, [2 3]; obj.ui.right, [2 4]; obj.ui.down, [3 3]};
            for k = 1:size(place, 1)
                place{k, 1}.Layout.Row = place{k, 2}(1);
                place{k, 1}.Layout.Column = place{k, 2}(2);
            end

            gs = uigridlayout(gc, [1 7], 'ColumnWidth', {85, 70, 40, 40, 44, 50, '1x'}, 'Padding', 0);
            uilabel(gs, 'Text', 'Step (steps):');
            obj.ui.step = uieditfield(gs, 'numeric', 'Value', 10, 'Limits', [1 Inf], 'RoundFractionalValues', 'on', ...
                'ValueChangedFcn', @(~, ~) obj.refreshUnits());
            for v = [1 10 100 1000]
                uibutton(gs, 'Text', num2str(v), 'ButtonPushedFcn', @(~, ~) obj.setStep(v));
            end
            obj.ui.stepUnits = uilabel(gs, 'Text', '', 'WordWrap', 'on', 'FontSize', 10);

            gt = uigridlayout(gc, [1 6], 'ColumnWidth', {70, '1x', 20, '1x', 20, 90}, 'Padding', 0);
            uilabel(gt, 'Text', 'Go to:');
            obj.ui.absX = uieditfield(gt, 'text', 'Placeholder', 'x (empty = keep)');
            uilabel(gt, 'Text', '');
            obj.ui.absY = uieditfield(gt, 'text', 'Placeholder', 'y (empty = keep)');
            uilabel(gt, 'Text', '');
            obj.ui.go = uibutton(gt, 'Text', 'Go', 'ButtonPushedFcn', @(~, ~) obj.onGoAbs());

            gh = uigridlayout(gc, [1 4], 'Padding', 0);
            obj.ui.home = uibutton(gh, 'Text', 'Home [0 0]', 'ButtonPushedFcn', @(~, ~) obj.onHome());
            obj.ui.zero = uibutton(gh, 'Text', 'Set zero here', 'ButtonPushedFcn', @(~, ~) obj.onSetZero());
            obj.ui.undoBtn = uibutton(gh, 'Text', 'Undo last move', 'ButtonPushedFcn', @(~, ~) obj.onUndo());
            obj.ui.keys = uicheckbox(gh, 'Text', 'Keyboard nudge', 'Value', false);

            obj.ui.stop = uibutton(gc, 'Text', 'STOP ALL  (Esc)', 'FontSize', 20, 'FontWeight', 'bold', ...
                'FontColor', [1 1 1], 'BackgroundColor', [0.8 0.1 0.1], 'ButtonPushedFcn', @(~, ~) obj.stopAll());

            % ---- right: saved positions + log
            pr = uipanel(g, 'Title', 'Saved positions (selected mirror)');
            gr = uigridlayout(pr, [5 3], 'RowHeight', {'1x', 30, 30, 22, '1x'});
            obj.ui.saved = uilistbox(gr, 'Items', {}, 'ItemsData', {});
            obj.ui.saved.Layout.Column = [1 3];
            obj.ui.savedName = uieditfield(gr, 'text', 'Placeholder', 'name (empty = time)');
            obj.ui.savedName.Layout.Column = [1 3];
            obj.ui.store = uibutton(gr, 'Text', 'Store current', 'ButtonPushedFcn', @(~, ~) obj.onStore());
            obj.ui.goSaved = uibutton(gr, 'Text', 'Go to', 'ButtonPushedFcn', @(~, ~) obj.onGoSaved());
            obj.ui.delSaved = uibutton(gr, 'Text', 'Delete', 'ButtonPushedFcn', @(~, ~) obj.onDeleteSaved());
            l = uilabel(gr, 'Text', 'Log:', 'FontWeight', 'bold');
            l.Layout.Column = [1 3];
            obj.ui.log = uitextarea(gr, 'Editable', 'off', 'FontName', 'Consolas', 'FontSize', 10, 'Value', {''});
            obj.ui.log.Layout.Column = [1 3];

            obj.ui.moveButtons = {obj.ui.up obj.ui.down obj.ui.left obj.ui.right obj.ui.go ...
                obj.ui.home obj.ui.zero obj.ui.undoBtn obj.ui.goSaved obj.ui.mirror};
        end

        % ================= connection =================
        function connect(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst)
                try
                    obj.ui.status.Value = {'Connecting...'}; drawnow;
                    inst = PiezoMirrors.init(obj.src, obj.only);
                    obj.log('Connected (%s)', inst.source);
                catch err
                    obj.ui.status.Value = {'NOT CONNECTED', err.message};
                    obj.alert(err.message, 'Connection failed');
                    obj.refreshMirrorList();
                    return
                end
            else
                obj.log('Using the existing connection (%s)', inst.source);
            end
            obj.refreshMirrorList();
        end

        function disconnect(obj)
            if ~isempty(obj.moving), obj.stopAll(); end
            PiezoMirrors.close();
            obj.moving = [];
            obj.log('Disconnected');
            obj.refreshMirrorList();
        end

        function refreshMirrorList(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst)
                obj.ui.mirror.Items = {};
                obj.ui.status.Value = {'NOT CONNECTED'};
                obj.ui.table.Data = {};
                obj.ui.source.Text = '';
            else
                names = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
                prev = obj.ui.mirror.Value;
                obj.ui.mirror.Items = names;
                if ischar(prev) && any(strcmp(names, prev)), obj.ui.mirror.Value = prev; end
                lines = cell(1, numel(inst.controllers));
                for k = 1:numel(inst.controllers)
                    c = inst.controllers{k};
                    if c.isDummy, st = 'DUMMY'; else, st = 'connected'; end
                    lines{k} = sprintf('%s (%s): %s', c.nickname, c.serial, st);
                end
                obj.ui.status.Value = lines;
                if isempty(inst.positionFile), pf = '(none)'; else, pf = inst.positionFile; end
                obj.ui.source.Text = sprintf('Config: %s\nCounters file: %s', inst.source, pf);
            end
            obj.onMirrorChanged();
        end

        function m = current(obj)
            m = [];
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst) || isempty(obj.ui.mirror.Items) || ~ischar(obj.ui.mirror.Value), return; end
            k = find(cellfun(@(x) strcmp(x.name, obj.ui.mirror.Value), inst.mirrors), 1);
            if ~isempty(k), m = inst.mirrors{k}; end
        end

        % ================= periodic update =================
        function onTick(obj)
            % Nothing may escape from here: an error in a timer callback
            % stops the timer for good (moves would never be seen to end).
            try
                if isempty(obj.fig) || ~isvalid(obj.fig), return; end
                obj.checkMoveDone();
                m = obj.current();
                if isempty(m)
                    obj.ui.pos.Text = 'not connected';
                else
                    p = m.getPosition();
                    obj.ui.pos.Text = sprintf('x = %d    y = %d   steps', p(1), p(2));
                end
                if isempty(obj.moving)
                    obj.ui.lamp.Color = [0.2 0.7 0.2]; obj.ui.lampText.Text = 'idle';
                else
                    obj.ui.lamp.Color = [1 0.6 0]; obj.ui.lampText.Text = 'MOVING';
                end
                obj.tickCount = obj.tickCount + 1;
                if mod(obj.tickCount, 4) == 1, obj.refreshTable(); end
                obj.lastErr = '';
            catch err
                try
                    if ~strcmp(err.message, obj.lastErr)
                        obj.lastErr = err.message;
                        obj.log('ERROR reading position: %s', err.message);
                    end
                catch
                end
            end
        end

        function startTimer(obj)
            obj.tmr = timer('Name', 'PiezoMirrorGuiTimer', 'ExecutionMode', 'fixedSpacing', ...
                'Period', obj.TICK_S, 'BusyMode', 'drop', 'TimerFcn', @(~, ~) obj.onTick(), ...
                'ErrorFcn', @(~, ~) obj.onTimerError());
            start(obj.tmr);
        end

        function onTimerError(obj)
            % The timer has stopped after an error: start it again shortly
            % (from a one-off timer, since it cannot restart itself here).
            try
                obj.log('position timer stopped after an error: restarting it');
                t = timer('Name', 'PiezoMirrorGuiTimerRestart', 'StartDelay', 0.5, ...
                    'TimerFcn', @(t, ~) obj.restartFrom(t));
                start(t);
            catch
            end
        end

        function restartFrom(obj, t)
            try, obj.ensureTimer(); catch, end
            try, delete(t); catch, end
        end

        function refreshTable(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), obj.ui.table.Data = {}; return; end
            d = cell(numel(inst.mirrors), 3);
            for k = 1:numel(inst.mirrors)
                p = inst.mirrors{k}.getPosition();
                d(k, :) = {inst.mirrors{k}.name, p(1), p(2)};
            end
            obj.ui.table.Data = d;
        end

        function refreshEnable(obj)
            % The move buttons stay enabled during a move: pressing one then
            % checks whether the move has really ended (moveTo) and says
            % "wait" only if it has not - so no STOP is ever needed first.
            conn = ~isempty(obj.current());
            st = 'on'; if ~conn, st = 'off'; end
            for k = 1:numel(obj.ui.moveButtons), obj.ui.moveButtons{k}.Enable = st; end
            if ~isempty(PiezoMirrors.getInstanceIfExists()), obj.ui.mirror.Enable = 'on'; end
            obj.ui.connect.Enable = 'on'; obj.ui.disconnect.Enable = 'on';
        end

        function onMirrorChanged(obj)
            m = obj.current();
            if isempty(m)
                obj.ui.limits.Text = '';
            else
                if isempty(m.limits), lim = 'none';
                else, lim = sprintf('x [%d %d], y [%d %d]', m.limits(1, :), m.limits(2, :)); end
                inv = {'', ''}; inv(m.invert) = {' (inverted)'};
                obj.ui.limits.Text = sprintf('%s  |  KIM101 %s ch X=%d%s Y=%d%s  |  soft limits: %s  |  max single move: %d steps', ...
                    m.group, m.controller.serial, m.channels(1), inv{1}, m.channels(2), inv{2}, lim, m.maxSingleMove);
            end
            obj.refreshUnits();
            obj.refreshSaved();
            obj.refreshEnable();
        end

        function refreshUnits(obj)
            % Units line + "step size = ? urad" next to the step field.
            m = obj.current();
            if isempty(m)
                obj.ui.units.Text = '';
                obj.ui.stepUnits.Text = '';
                return
            end
            u = [char(181) 'rad'];       % microradian
            approx = char(8776);         % "approximately equal"
            n = obj.ui.step.Value;
            [k, cal] = m.stepScale(n);
            if cal
                if strcmp(m.calibrationSource(), 'table')
                    how = sprintf('for %d-step moves (calibrated by move size)', n);
                else
                    how = '(calibrated)';
                end
                obj.ui.units.Text = sprintf(['Units: KIM101 steps = open-loop count of piezo pulses, not a measurement. ' ...
                    'Mirror tilt per step %s [%s]: x+ %.3g, x- %.3g, y+ %.3g, y- %.3g. Beam deflection = 2 x tilt.'], ...
                    how, u, k(1, 1), k(1, 2), k(2, 1), k(2, 2));
                lo = n * min(k(:)); hi = n * max(k(:));
                if hi - lo <= 1e-9 * hi, rng = sprintf('%.3g', lo); else, rng = sprintf('%.3g-%.3g', lo, hi); end
                obj.ui.stepUnits.Text = sprintf('%s %s %s tilt', approx, rng, u);
            else
                obj.ui.units.Text = sprintf(['Units: KIM101 steps = open-loop count of piezo pulses, not a measurement. ' ...
                    'NOT calibrated; nominal 1 step %s %.2g %s mirror tilt (%.2g %s beam). Real steps vary >20%% ' ...
                    'and + steps differ from - steps, so +N then -N does not return exactly.'], ...
                    approx, k(1), u, 2 * k(1), u);
                obj.ui.stepUnits.Text = sprintf('%s %.3g %s tilt (nominal)', approx, n * k(1), u);
            end
        end

        function setStep(obj, v)
            obj.ui.step.Value = v;
            obj.refreshUnits();
        end

        % ================= buttons =================
        function nudge(obj, dir)
            obj.moveBy(dir * obj.ui.step.Value);
        end

        function onGoAbs(obj)
            x = obj.parseField(obj.ui.absX.Value);
            y = obj.parseField(obj.ui.absY.Value);
            if isempty(x) || isempty(y)
                obj.alert('Go to: enter whole numbers (or leave a field empty to keep that axis).'); return
            end
            obj.moveTo([x y]);
        end

        function onHome(obj)
            m = obj.current(); if isempty(m), return; end
            if obj.confirm(sprintf(['Move %s to the counter zero [0 0]?\n' ...
                    '(Zero is wherever it was last set, not a physical home.)'], m.name), 'Home')
                obj.moveTo([0 0]);
            end
        end

        function onSetZero(obj)
            m = obj.current(); if isempty(m), return; end
            p = m.getPosition();
            if ~obj.confirm(sprintf(['Define the current position %s of %s as [0 0]?\n' ...
                    'Nothing moves. Soft limits, saved positions and undo of this mirror ' ...
                    'refer to the old zero and become shifted.'], mat2str(p), m.name), 'Set zero'), return; end
            w = warning('off', 'PiezoMirror:zero');
            m.setZeroHere();
            warning(w);
            if isKey(obj.undo, m.name), remove(obj.undo, m.name); end
            obj.log('%s: zero set here (was %s)', m.name, mat2str(p));
        end

        function onUndo(obj)
            m = obj.current(); if isempty(m), return; end
            if ~isKey(obj.undo, m.name) || isempty(obj.undo(m.name))
                obj.alert('Nothing to undo for this mirror.'); return
            end
            st = obj.undo(m.name);
            target = st(end, :);
            obj.log('%s: undo -> %s', m.name, mat2str(target));
            obj.moveTo(target, false);
            if ~isempty(obj.moving) || isequal(m.getPosition(), target)
                obj.undo(m.name) = st(1:end-1, :);   % drop it only if the move started
            end
        end

        function pushUndo(obj, name, pos)
            if isKey(obj.undo, name), st = obj.undo(name); else, st = zeros(0, 2); end
            st(end+1, :) = pos;
            if size(st, 1) > 50, st = st(end-49:end, :); end
            obj.undo(name) = st;
        end

        function onKey(obj, e)
            if strcmp(e.Key, 'escape'), obj.stopAll(); return; end
            obj.ensureTimer();
            obj.checkMoveDone();
            if ~obj.ui.keys.Value, return; end
            switch e.Key
                case 'leftarrow',  d = [-1 0];
                case 'rightarrow', d = [1 0];
                case 'uparrow',    d = [0 1];
                case 'downarrow',  d = [0 -1];
                otherwise, return
            end
            n = obj.ui.step.Value;
            if any(strcmp(e.Modifier, 'shift')), n = 10 * n; end
            if isempty(obj.moving), obj.moveBy(d * n); end
        end

        % ================= saved positions =================
        function f = savedFile(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            d = obj.logDir;
            if ~isempty(inst) && ~isempty(inst.positionFile), d = fileparts(inst.positionFile); end
            f = fullfile(d, 'piezoMirrorSavedPositions.json');
        end

        function [s, e, key] = readSaved(obj, name)
            s = struct();
            f = obj.savedFile();
            if isfile(f)
                try
                    s = jsondecode(fileread(f));
                catch err
                    obj.log('Cannot read %s: %s', f, err.message);
                end
            end
            key = matlab.lang.makeValidName(name);
            e = struct('name', {}, 'x', {}, 'y', {}, 'time', {});
            if isfield(s, key) && ~isempty(s.(key))
                v = s.(key);
                if iscell(v), v = [v{:}]; end
                e = v(:)';
            end
        end

        function writeSaved(obj, s)
            f = obj.savedFile();
            fid = fopen(f, 'w');
            if fid < 0, obj.alert(sprintf('Cannot write %s', f)); return; end
            fprintf(fid, '%s', jsonencode(s, 'PrettyPrint', true));
            fclose(fid);
        end

        function refreshSaved(obj)
            m = obj.current();
            if isempty(m), obj.ui.saved.Items = {}; obj.ui.saved.ItemsData = {}; return; end
            [~, e] = obj.readSaved(m.name);
            items = arrayfun(@(r) sprintf('%s   [%d %d]', r.name, r.x, r.y), e, 'UniformOutput', false);
            obj.ui.saved.Items = items;
            obj.ui.saved.ItemsData = num2cell(1:numel(e));
        end

        function onStore(obj)
            m = obj.current(); if isempty(m), return; end
            p = m.getPosition();
            t = datestr(now, 'yyyy-mm-dd HH:MM:SS');
            nm = strtrim(obj.ui.savedName.Value);
            if isempty(nm), nm = t; end
            [s, e, key] = obj.readSaved(m.name);
            e(end+1) = struct('name', nm, 'x', p(1), 'y', p(2), 'time', t);
            s.(key) = e;
            obj.writeSaved(s);
            obj.appendCsv(t, nm, {m.name}, p);
            obj.ui.savedName.Value = '';
            obj.log('%s: stored "%s" = %s', m.name, nm, mat2str(p));
            obj.refreshSaved();
        end

        function onGoSaved(obj)
            m = obj.current(); if isempty(m), return; end
            k = obj.ui.saved.Value;
            if isempty(k), obj.alert('Select a saved position.'); return; end
            [~, e] = obj.readSaved(m.name);
            r = e(k);
            obj.log('%s: go to saved "%s"', m.name, r.name);
            obj.moveTo([r.x r.y]);
        end

        function onDeleteSaved(obj)
            m = obj.current(); if isempty(m), return; end
            k = obj.ui.saved.Value;
            if isempty(k), return; end
            [s, e, key] = obj.readSaved(m.name);
            if ~obj.confirm(sprintf('Delete saved position "%s" of %s?', e(k).name, m.name), 'Delete'), return; end
            obj.log('%s: deleted saved "%s"', m.name, e(k).name);
            e(k) = [];
            s.(key) = e;
            obj.writeSaved(s);
            obj.refreshSaved();
        end

        function saveAllToLog(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            t = datestr(now, 'yyyy-mm-dd HH:MM:SS');
            for k = 1:numel(inst.mirrors)
                obj.appendCsv(t, 'GUI', {inst.mirrors{k}.name}, inst.mirrors{k}.getPosition());
            end
            obj.log('All positions written to %s', fullfile(obj.logDir, 'piezoMirrorPositionLog.csv'));
        end

        function appendCsv(obj, t, label, names, p)
            % Same file and format as saveMirrorPositions.
            f = fullfile(obj.logDir, 'piezoMirrorPositionLog.csv');
            newFile = ~isfile(f);
            fid = fopen(f, 'a');
            if fid < 0, obj.log('Cannot write %s', f); return; end
            if newFile, fprintf(fid, 'time,label,mirror,x_steps,y_steps\n'); end
            fprintf(fid, '%s,%s,%s,%d,%d\n', t, strrep(label, ',', ';'), names{1}, p);
            fclose(fid);
        end

        % ================= misc =================
        function log(obj, fmt, varargin)
            line = sprintf(['%s  ' fmt], datestr(now, 'HH:MM:SS'), varargin{:});
            if isfield(obj.ui, 'log') && isvalid(obj.ui.log)
                v = obj.ui.log.Value;
                if isequal(v, {''}), v = {}; end
                v = [{line}; v(:)];
                if numel(v) > 500, v = v(1:500); end
                obj.ui.log.Value = v;
            end
            fid = fopen(fullfile(obj.logDir, 'piezoMirrorGuiLog.txt'), 'a');
            if fid >= 0
                fprintf(fid, '%s  %s\n', datestr(now, 'yyyy-mm-dd'), line);
                fclose(fid);
            end
        end

        function alert(obj, msg, title)
            if nargin < 3, title = 'Piezo mirrors'; end
            obj.log('%s', msg);
            if ~isempty(obj.fig) && isvalid(obj.fig), uialert(obj.fig, msg, title); end
        end

        function ok = confirm(obj, msg, title)
            sel = uiconfirm(obj.fig, msg, title, 'Options', {'Yes', 'Cancel'}, ...
                'DefaultOption', 2, 'CancelOption', 2);
            ok = strcmp(sel, 'Yes');
        end

        function onClose(obj)
            obj.checkMoveDone();
            if ~isempty(obj.moving)
                if ~obj.confirm('A mirror is moving. Stop it and close?', 'Close'), return; end
                obj.stopAll();
            end
            obj.killTimer();
            obj.closeFeed();
            if ~isempty(PiezoMirrors.getInstanceIfExists())
                fprintf(['PiezoMirrorGui closed. The KIM101s are still connected ' ...
                    '(PiezoMirrors.get(...) works); PiezoMirrors.close releases them.\n']);
            end
            delete(obj.fig);
        end

        function killTimer(obj)
            if ~isempty(obj.tmr) && isvalid(obj.tmr)
                stop(obj.tmr); delete(obj.tmr);
            end
            obj.tmr = [];
        end

        function closeFeed(obj)
            % the camera window this GUI opened (releases the camera if the feed opened it)
            if ~isempty(obj.feed) && isvalid(obj.feed), delete(obj.feed); end
            obj.feed = [];
        end
    end

    methods (Static, Access = private)
        function v = parseField(s)
            % '' -> NaN (keep axis); integer text -> value; otherwise [].
            s = strtrim(s);
            if isempty(s), v = NaN; return; end
            v = str2double(s);
            if isnan(v) || v ~= round(v), v = []; end
        end
    end
end
