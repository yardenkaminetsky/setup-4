classdef Window < handle
    % stedgui.Window - the STED alignment window: the camera, the sweep
    % graphs and the piezo mirrors in one window. Open it with stedGui.
    %
    %   top        what is happening now (bold), the question buttons when the
    %              run asks something, "Finish round" and STOP (Esc)
    %   run bar    what to run (routine, laser, axes, the common settings) and START
    %   left       the live camera (target = the crosshair, spot = the cyan +,
    %              during a round its path)
    %   middle     the graphs (stedgui.Graphs)
    %   right      side tabs: Mirrors (counters, moves by hand, saved positions),
    %              Settings (every other setting), Log
    %
    % Options (name, value), for tests and special cases:
    %   'camera'   a ThorlabsCamera, or a struct for ThorlabsCamera(struct) ([] = the real camera)
    %   'mirrors'  json file or struct for PiezoMirrors.init (default: the setup json)
    %   'groups'   mirror groups to connect (default {'sted', 'green'})
    %   'lasers'   a stand-in for stedLasers() ([] = the real lasers, reached when needed)
    %   'visible'  false = hidden (tests)
    %   'answers'  @(kind, text, choices) -> choice: answers questions and
    %              confirmations instead of the buttons (tests)
    %   'outDir', 'logDir'
    %   'liveFps'  live pictures per second (default: the last value set
    %              in the window, saved with setpref; first time 10)
    %   'cameraFinder', 'cameraOpener'   tests: @() serials and @(serial) cam,
    %              for "Find cameras" and the Camera list instead of the real ones
    %
    % The camera: "Find cameras" reads which cameras are connected; none open
    % (none when the window opened, or the camera was lost) and one found =
    % it is opened, several = pick one in the Camera list. A camera that stops
    % sending pictures (unplugged) is let go: the live picture stops and says
    % so, until "Find cameras" opens one again.

    properties (Constant)
        FPS_MAX = 20                    % the "Live" box goes up to this (the screen takes at most 20 /s: drawnow limitrate)
        EXPOSURE_START_MS = 1           % the exposure when the window opens ("auto when idle" starts off)
    end

    properties
        logDir = 'C:\lab'
    end

    properties (SetAccess = private)
        fig
        cam = []
        target = [NaN NaN]              % camera px: the sensor centre
        busy = false
        lastResult = []
        graphs
        mirrors                         % stedgui.MirrorPanel
        liveFps = 10                    % live pictures per second asked for
        fpsSeen = NaN                   % pictures per second reached (smoothed)
    end

    properties (Access = private)
        ui = struct()
        pairPicked = ''                 % the Laser last picked by hand (a routine keeps it, unless it needs a colour)
        tmr = []
        tShown = []                     % tic of the last picture drawn
        tFpsLabel; tMirrors; tFrame
        streaming = false               % between runs the camera records (streamStart)
        skipFrames = 0                  % frames to drop (taken before an exposure change)
        tInUse = []                     % tic since the camera has been marked in use by another part
        tm = struct('mean', [], 'mirrors', 0, 'tLog', [], 'tSlowSince', [], 'tSlowLog', [])   % live timing
        stopFlag = ''
        answer = ''
        answerFcn = []
        lasers = []
        outDir = ''
        ownCam = false
        camChoice = false               % true: the window opened the real camera itself (the Camera list offers the others)
        camFinder = []                  % tests: @() serials, instead of ThorlabsCamera.list
        camOpener = []                  % tests: @(serial) a ThorlabsCamera, instead of opening the real one
        switchingCam = false            % another camera is being opened: no live pictures meanwhile
        oldOnSpot = []
        tDraw; tDrawnow; tCounters
        tSeen = []                      % tic of the last "camera sees" colour
        chipsOn = false                 % the status bar shows step chips (the header's context is in them)
        tHold = []                      % tic of a message that stays in the detail line a few seconds
        tRun = []; tClock = []          % tic of START, of the last clock update
        img = []
        spotC = [NaN NaN]
        spotQ = []
        path = zeros(0, 2)
        crop = []
        overrides = struct()
        runTarget = []
        greenMsg = ''
        closeAfterRun = false
        lastTickErr = ''
    end

    properties (Constant, Access = private)
        ROUTINES = {'align', 'axis', 'check', 'steps', 'greenOnRed', 'centre', 'record'}
        ROUTINE_LABELS = {'Align (x and y rounds)', 'One axis', 'Check (nothing changes)', ...
            'Brightness steps', 'Green onto red', 'Centre the spot', 'Recording test'}
        RUNBAR = {'routine', 'pair', 'axes', 'scan', 'edgeDrop', 'doneFrac', 'maxRounds', 'ask', 'overshoot', 'walk', 'greenFirst', ...
            'greenAfter', 'save'}
        C_IDLE = [0.95 0.95 0.95]; C_RUN = [0.92 0.95 1.00]; C_ASK = [1.00 0.95 0.82]
        C_OK = [0.88 0.96 0.89]; C_BAD = [1.00 0.90 0.89]; C_WALK = [1.00 0.92 0.82]
        % the step chips of the status bar
        N_CHIPS = 6
        K_ROUND = [0.25 0.25 0.25]; K_FAR = [0.20 0.36 0.75]; K_NEAR = [0.00 0.50 0.45]
        K_WALK = [0.86 0.43 0.04]; K_OTHER = [0.35 0.35 0.45]
        INK = [0.10 0.10 0.10]; INK2 = [0.38 0.38 0.38]
    end

    methods
        function obj = Window(varargin)
            p = inputParser;
            p.addParameter('camera', []);
            p.addParameter('mirrors', PiezoMirrorGui.DEFAULT_JSON);
            p.addParameter('groups', {'sted', 'green'});
            p.addParameter('lasers', []);
            p.addParameter('visible', true);
            p.addParameter('answers', []);
            p.addParameter('outDir', '');
            p.addParameter('logDir', 'C:\lab');
            p.addParameter('liveFps', []);
            p.addParameter('cameraFinder', []);
            p.addParameter('cameraOpener', []);
            p.parse(varargin{:});
            a = p.Results;
            obj.camFinder = a.cameraFinder;
            obj.camOpener = a.cameraOpener;
            if isempty(a.liveFps)
                try, a.liveFps = getpref('stedGui', 'liveFps', 10); catch, a.liveFps = 10; end
            end
            obj.liveFps = min(max(round(double(a.liveFps)), 1), obj.FPS_MAX);
            obj.tFpsLabel = tic; obj.tMirrors = tic; obj.tFrame = tic;
            obj.lasers = a.lasers;
            obj.answerFcn = a.answers;
            obj.outDir = a.outDir;
            obj.logDir = a.logDir;
            obj.tDraw = tic; obj.tDrawnow = tic; obj.tCounters = tic;
            obj.build(a.mirrors, a.groups);
            obj.log('STED alignment window opened');
            obj.openCamera(a.camera);
            obj.mirrors.connect();
            obj.onRoutine();
            obj.say('READY', {'Pick what to run in the bar above and press START. STOP (or Esc) stops everything at once.'}, obj.C_IDLE);
            if a.visible, obj.fig.Visible = 'on'; end
            obj.startTimer();
        end

        function delete(obj)
            obj.killTimer();
            obj.releaseCamera();
            if ~isempty(obj.fig) && isvalid(obj.fig), delete(obj.fig); end
        end

        function tf = isHealthy(obj)
            % the window works: its figure is there and its timer (the live
            % picture, the counters) runs (stedGui opens a new window if not)
            tf = isvalid(obj) && ~isempty(obj.fig) && isvalid(obj.fig) && ~isempty(obj.tmr) && ...
                isvalid(obj.tmr) && strcmp(obj.tmr.Running, 'on');
        end

        % ---------------- what the buttons do (also for tests) ----------------
        function res = start(obj, routine, changes)
            % Runs a routine as START does. routine: one of the routine names
            % ('' = the one picked); changes: struct of settings for this run.
            if nargin >= 2 && ~isempty(routine), obj.setRoutine(routine); end
            if nargin < 3, changes = struct(); end
            res = obj.runRoutine(changes);
        end

        function pressStop(obj)
            obj.onStop();
        end

        function pressFinish(obj)
            obj.onFinish();
        end

        function setRoutine(obj, routine)
            k = find(strcmp(obj.ROUTINES, routine), 1);
            if isempty(k), error('stedgui:routine', 'Unknown routine "%s".', routine); end
            obj.ui.routine.Value = routine;
            obj.onRoutine();
        end

        function [items, enabled] = cameraChoices(obj)
            % the Camera list as shown, and whether it can be changed (tests)
            items = obj.ui.camSel.Items;
            enabled = strcmp(obj.ui.camSel.Enable, 'on');
        end

        function pressFindCameras(obj)
            obj.findCameras();
        end

        function tf = hasCamera(obj)
            % a camera is open (tests)
            tf = ~isempty(obj.cam) && isvalid(obj.cam);
        end

        function p = laserPicked(obj)
            % the Laser list's value ('sted' / 'green'; tests)
            p = obj.ui.pair.Value;
        end

        function setRunBar(obj, name, value)
            % one field of the run bar, as if typed (tests)
            switch name
                case 'pair', obj.ui.pair.Value = value; obj.pairPicked = value; obj.showPairColour();
                case 'axes', obj.ui.axes.Value = value;
                case 'scan', obj.ui.scan.Value = value;
                case 'edgeDrop', obj.ui.edge.Value = round(100 * (1 - value));
                case 'doneFrac', obj.ui.done.Value = 100 * value;
                case 'maxRounds', obj.ui.rounds.Value = value;
                case 'ask', obj.ui.ask.Value = value;
                case 'overshoot', obj.ui.overshoot.Value = value;
                case 'walk', obj.ui.walk.Value = value;
                case 'greenFirst', obj.ui.greenFirst.Value = value;
                case 'greenAfter', obj.ui.greenAfter.Value = value;
                case 'save', obj.ui.save.Value = value;
            end
        end

        function snapshot(obj, file)
            % the whole window as a picture
            drawnow;
            exportapp(obj.fig, file);
        end

        function stopMirrors(obj)
            % every mirror and every controller stops now
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            for k = 1:numel(inst.mirrors), try, inst.mirrors{k}.stop(); catch, end, end
            for k = 1:numel(inst.controllers), try, inst.controllers{k}.stop(); catch, end, end
            obj.mirrors.stopped();
        end

        % ---------------- for the side panel ----------------
        function log(obj, fmt, varargin)
            % the Log tab and C:\lab\piezoMirrorGuiLog.txt (same format as the old mirror window)
            line = sprintf(['%s  ' fmt], datestr(now, 'HH:MM:SS'), varargin{:});
            obj.addLog(line);
            fid = fopen(fullfile(obj.logDir, 'piezoMirrorGuiLog.txt'), 'a');
            if fid >= 0
                fprintf(fid, '%s  %s\n', datestr(now, 'yyyy-mm-dd'), line);
                fclose(fid);
            end
        end

        function alert(obj, msg)
            obj.log('%s', msg);
            if isempty(obj.answerFcn) && strcmp(obj.fig.Visible, 'on')
                uialert(obj.fig, msg, 'STED alignment');
            end
        end

        function ok = confirm(obj, msg, title)
            if ~isempty(obj.answerFcn)
                a = obj.answerFcn('confirm', msg, {'yes', 'no'});
                ok = strcmp(a, 'yes');
                obj.log('%s -> %s (automatic answer)', msg, a);
                return
            end
            if ~strcmp(obj.fig.Visible, 'on'), ok = true; return; end
            s = uiconfirm(obj.fig, msg, title, 'Options', {'Yes', 'Cancel'}, 'DefaultOption', 2, 'CancelOption', 2);
            ok = strcmp(s, 'Yes');
        end

        function ok = colourOk(obj, group, who)
            % Before a move by hand of mirror who (its group: 'sted' /
            % 'green'): the spot on the camera must be that beam's colour
            % (red for STED, green for green), judged on a fresh picture.
            % Unclear (beam off the camera, too dim, no colour clearly the
            % most, not a colour camera) = no check: the move goes ahead.
            ok = true;
            [want, word] = stedgui.pairColour(group);
            if isempty(want) || isempty(obj.cam) || ~isvalid(obj.cam) || ~obj.cam.isColor, return; end
            try
                img = obj.freshPicture();
            catch err
                obj.log('Colour check before moving %s skipped: no picture (%s)', who, err.message);
                return
            end
            col = stedgui.beamColour(img, obj.cam.bayer);
            obj.showSeen(col);
            if isempty(col.name)
                obj.log('Colour check before moving %s: unclear (%s), so not checked', who, col.why);
                return
            end
            if strcmp(col.name, want), return; end
            ok = false;
            other = ifelse(strcmp(want, 'red'), 'green', 'STED');
            obj.alert(sprintf(['NOT MOVED: %s is a %s mirror, but the spot on the camera is %s (%s). ' ...
                'Turn the %s beam on, or pick a %s mirror.'], who, word, upper(col.name), col.why, ...
                ifelse(strcmp(want, 'red'), 'STED', 'green'), other));
        end

        % =====================================================================
        % what the engine (stedgui.Aligner) calls
        % =====================================================================
        function say(obj, header, lines, colour)
            % header: 'CONTEXT  |  action' (with step chips shown only the
            % action: the chips say the context). lines: the explanation -
            % in the tooltip and, for a question, an error, the result or a
            % change of method, in the detail line. colour: an RGB, or
            % 'ask' / 'alert' / 'info' / 'walk' / 'run'.
            if ischar(lines), lines = {lines}; end
            lines = lines(~cellfun(@isempty, lines));
            show = false;
            if nargin >= 4
                if ischar(colour)
                    switch colour
                        case 'ask',   obj.setStatusColour(obj.C_ASK);
                        case 'alert', obj.setStatusColour(obj.C_BAD);
                        case 'walk',  obj.setStatusColour(obj.C_WALK);
                        case 'run',   obj.setStatusColour(obj.C_RUN);
                    end
                    show = true;
                else
                    obj.setStatusColour(colour);
                    show = ~isequal(colour, obj.C_RUN);
                end
            end
            txt = header;
            if obj.chipsOn && (~show || (nargin >= 4 && ischar(colour) && any(strcmp(colour, {'info', 'walk', 'run'}))))
                parts = strsplit(header, '  |  ');
                if numel(parts) > 1, txt = strjoin(parts(2:end), '  ·  '); end
            end
            obj.ui.header.Text = txt;
            obj.ui.header.Tooltip = strjoin([{header}, lines], newline);
            if show
                obj.ui.detail.Text = strjoin(lines(1:min(end, 3)), newline);
                obj.ui.detail.FontColor = obj.INK;
                obj.ui.detail.Tooltip = strjoin(lines, newline);
                obj.tHold = tic;
            elseif isempty(obj.tHold) || toc(obj.tHold) > 4
                obj.ui.detail.Text = '';
                obj.ui.detail.FontColor = obj.INK2;
            end
            drawnow limitrate;
        end

        function stage(obj, txt, force)
            % the live detail (small, grey) - not over a message that has to
            % stay (unless force: STOP, Finish round)
            if nargin < 3, force = false; end
            if ~force && ~isempty(obj.tHold) && toc(obj.tHold) <= 4, return; end
            if force, obj.tHold = tic; end
            obj.ui.detail.Text = txt;
            obj.ui.detail.FontColor = obj.INK2;
            obj.ui.detail.Tooltip = txt;
        end

        function showSteps(obj, S)
            % The step chips. S: round, maxRounds (round chip; NaN = none),
            % labels, kinds ('far' / 'near' / 'walk' / 'other'), current
            % (index, 0 = none), done (logical). [] = no chips.
            ch = obj.ui.chip;
            cw = [repmat({0}, 1, obj.N_CHIPS), {'1x', 70}];
            set(ch, 'Visible', 'off');
            if isempty(S)
                obj.chipsOn = false;
                obj.ui.chipGrid.ColumnWidth = cw;
                return
            end
            items = {}; kinds = {}; state = {};
            if isfinite(S.round)
                items{end + 1} = sprintf('ROUND %d / %d', S.round, S.maxRounds); kinds{end + 1} = 'round'; state{end + 1} = 'now';
            end
            for k = 1:numel(S.labels)
                items{end + 1} = S.labels{k}; kinds{end + 1} = S.kinds{k}; %#ok<AGROW>
                if k == S.current, state{end + 1} = 'now'; %#ok<AGROW>
                elseif S.done(k), state{end + 1} = 'done'; %#ok<AGROW>
                else, state{end + 1} = 'todo'; %#ok<AGROW>
                end
            end
            n = min(numel(items), obj.N_CHIPS);
            for k = 1:n
                col = obj.kindColour(kinds{k});
                switch state{k}
                    case 'now'
                        t = items{k}; if ~strcmp(kinds{k}, 'round'), t = [char(9654) '  ' t]; end
                        set(ch(k), 'Text', t, 'BackgroundColor', col, 'FontColor', [1 1 1], 'FontWeight', 'bold');
                    case 'done'
                        set(ch(k), 'Text', [char(10003) '  ' items{k}], 'BackgroundColor', col + (1 - col) * 0.78, ...
                            'FontColor', col * 0.85, 'FontWeight', 'normal');
                    otherwise
                        set(ch(k), 'Text', items{k}, 'BackgroundColor', [0.97 0.97 0.97], 'FontColor', [0.55 0.55 0.55], ...
                            'FontWeight', 'normal');
                end
                ch(k).Visible = 'on';
                cw{k} = max(96, round(7.3 * numel(ch(k).Text)) + 26);
            end
            obj.ui.chipGrid.ColumnWidth = cw;
            obj.chipsOn = true;
            cur = find(strcmp(state, 'now') & ~strcmp(kinds, 'round'), 1);
            if isempty(cur), obj.ui.header.FontColor = obj.INK;
            else, obj.ui.header.FontColor = 0.8 * obj.kindColour(kinds{cur});
            end
            drawnow limitrate;
        end

        function walkStart(obj, info)
            obj.graphs.walkStart(info);
            drawnow limitrate;
        end

        function walkPoints(obj, W)
            obj.graphs.walkPoints(W);
            drawnow limitrate;
        end

        function walkEnd(obj, W)
            obj.graphs.walkEnd(W);
            drawnow limitrate;
        end

        function logLine(obj, line)
            obj.addLog(sprintf('%s     %s', datestr(now, 'HH:MM:SS'), line));
        end

        function roundStart(obj, info)
            obj.path = zeros(0, 2);
            obj.graphs.roundStart(info);
        end

        function sweepPoints(obj, P)
            obj.graphs.points(P);
            drawnow limitrate;
        end

        function sweepFit(obj, F)
            obj.graphs.fit(F);
            drawnow limitrate;
        end

        function landed(obj, L)
            obj.graphs.landed(L);
        end

        function roundEnd(obj, R)
            obj.graphs.roundEnd(R);
            drawnow limitrate;
        end

        function stepDone(obj, S)
            obj.graphs.stepDone(S);
            drawnow limitrate;
        end

        function recorded(obj, S)
            obj.graphs.recorded(S);
            drawnow limitrate;
        end

        function setTarget(obj, c)
            obj.runTarget = c;
        end

        function k = stopKind(obj, quick)
            % '' / 'finish' / 'now'; quick = true: without letting the window
            % catch up first (the caller draws pictures meanwhile)
            if nargin < 2, quick = false; end
            if ~quick && toc(obj.tDrawnow) > 0.1
                drawnow;
                obj.tDrawnow = tic;
            end
            k = obj.stopFlag;
        end

        function a = ask(obj, question, keys, labels)
            % a question in the status bar, answered with its buttons; the
            % camera stays live meanwhile. STOP = the last choice.
            obj.log('Question: %s', question);
            if ~isempty(obj.answerFcn)
                a = obj.answerFcn('ask', question, keys);
                obj.log('Answer: %s (automatic)', a);
                return
            end
            hdr = obj.ui.header.Text;
            obj.say('QUESTION', {question}, obj.C_ASK);
            obj.showButtons(labels, keys);
            a = '';
            while isempty(a)
                if strcmp(obj.stopFlag, 'now'), a = keys{end}; break; end
                obj.liveFrame();
                drawnow; pause(0.03);
                a = obj.answer;
            end
            obj.answer = '';
            obj.showButtons({}, {});
            obj.say(hdr, {sprintf('Answer: %s', a)}, obj.C_RUN);
            obj.log('Answer: %s', a);
        end

        function greenFix(obj, on, msg)
            obj.greenMsg = msg;
            if on
                obj.showButtons({'Check green again'}, {'again'});
                obj.setStatusColour(obj.C_ASK);
            else
                obj.showButtons({}, {});
                obj.setStatusColour(obj.C_RUN);
            end
        end

        function a = greenFixPoll(obj)
            % '' = not yet, 'again' = check now, 'stop'
            if ~isempty(obj.answerFcn)
                a = obj.answerFcn('greenFix', obj.greenMsg, {'again', 'stop'});
                return
            end
            drawnow; pause(0.05);
            a = obj.answer; obj.answer = '';
            if strcmp(obj.stopFlag, 'now'), a = 'stop'; end
        end

        function finished(obj, ok, lines)
            if strcmp(obj.stopFlag, 'now')
                hdr = 'STOPPED  |  the mirrors stay where they are'; col = obj.C_BAD;
            elseif ok
                hdr = 'DONE'; col = obj.C_OK;
            else
                hdr = 'ENDED'; col = obj.C_BAD;
            end
            obj.say(sprintf('%s  |  %s', hdr, obj.routineLabel()), lines, col);
            obj.stage('');
            for k = 1:numel(lines), obj.log('%s', lines{k}); end
        end
    end

    % =====================================================================
    methods (Access = private)
        function build(obj, mirrorSrc, groups)
            obj.fig = uifigure('Name', 'STED alignment', 'Tag', 'stedGui', 'Visible', 'off', ...
                'Position', [10 40 1880 990], 'Color', [0.976 0.976 0.976], ...
                'KeyPressFcn', @(~, e) obj.onKey(e), 'CloseRequestFcn', @(~, ~) obj.onClose());
            obj.fig.UserData = obj;
            g = uigridlayout(obj.fig, [3 1], 'RowHeight', {100, 40, '1x'}, 'Padding', [8 8 8 8], 'RowSpacing', 6, ...
                'BackgroundColor', obj.fig.Color);

            % ---- status bar ----
            % row 1: the steps of the round (chips: far = blue, near = teal,
            %        walk = orange; the one running is filled) and the run clock
            % row 2: what is happening now (short, bold)
            % row 3: the live detail (small, grey); for a question, an error or
            %        the result: the message itself (the full text is in the
            %        tooltip and the Log tab)
            sb = uigridlayout(g, [1 4], 'ColumnWidth', {'1x', 0, 140, 170}, 'Padding', [12 6 8 6], 'ColumnSpacing', 10);
            obj.ui.sb = sb;
            st = uigridlayout(sb, [3 1], 'RowHeight', {26, 26, '1x'}, 'Padding', 0, 'RowSpacing', 3, ...
                'BackgroundColor', sb.BackgroundColor);
            obj.ui.stGrid = st;
            cw = [repmat({0}, 1, obj.N_CHIPS), {'1x', 70}];
            ch = uigridlayout(st, [1 obj.N_CHIPS + 2], 'ColumnWidth', cw, 'Padding', 0, 'ColumnSpacing', 6, ...
                'BackgroundColor', sb.BackgroundColor);
            obj.ui.chipGrid = ch;
            obj.ui.chip = gobjects(1, obj.N_CHIPS);
            for k = 1:obj.N_CHIPS
                obj.ui.chip(k) = uilabel(ch, 'Text', '', 'FontSize', 12, 'FontWeight', 'bold', ...
                    'HorizontalAlignment', 'center', 'Visible', 'off');
            end
            uilabel(ch, 'Text', '');
            obj.ui.clock = uilabel(ch, 'Text', '', 'FontSize', 12, 'FontColor', [0.45 0.45 0.45], ...
                'HorizontalAlignment', 'right', 'Tooltip', 'Time since START');
            obj.ui.header = uilabel(st, 'Text', '', 'FontSize', 16, 'FontWeight', 'bold', 'FontColor', obj.INK);
            obj.ui.detail = uilabel(st, 'Text', '', 'FontSize', 12, 'WordWrap', 'on', 'VerticalAlignment', 'top', ...
                'FontColor', obj.INK2);
            qb = uigridlayout(sb, [2 1], 'Padding', 0, 'RowSpacing', 6, 'BackgroundColor', sb.BackgroundColor);
            obj.ui.qGrid = qb;
            obj.ui.q = gobjects(1, 2);
            for k = 1:2
                obj.ui.q(k) = uibutton(qb, 'Text', '', 'FontSize', 13, 'FontWeight', 'bold', 'Visible', 'off', ...
                    'ButtonPushedFcn', @(b, ~) obj.onAnswer(b));
            end
            obj.ui.finish = uibutton(sb, 'Text', 'Finish round', 'FontSize', 13, 'Enable', 'off', ...
                'Tooltip', 'Ends the scan now, finishes this round (middle, re-centre), then stops', ...
                'ButtonPushedFcn', @(~, ~) obj.onFinish());
            obj.ui.stop = uibutton(sb, 'Text', 'STOP   (Esc)', 'FontSize', 20, 'FontWeight', 'bold', ...
                'BackgroundColor', [0.863 0.235 0.239], 'FontColor', [1 1 1], ...
                'Tooltip', 'Stops every mirror at once; a run ends where it is', 'ButtonPushedFcn', @(~, ~) obj.onStop());

            % ---- run bar ----
            w = {54, 160, 44, 150, 36, 72, 36, 96, 50, 56, 58, 80, 54, 64, 48, 52, 76, 84, 58, 90, 106, 52, '1x', 100, 90};
            rb = uigridlayout(g, [1 numel(w)], 'ColumnWidth', w, 'Padding', [8 4 8 4], 'ColumnSpacing', 4, ...
                'BackgroundColor', [1 1 1]);
            obj.ui.rb = rb;
            uilabel(rb, 'Text', 'Routine', 'FontWeight', 'bold');
            obj.ui.routine = uidropdown(rb, 'Items', obj.ROUTINE_LABELS, 'ItemsData', obj.ROUTINES, ...
                'ValueChangedFcn', @(~, ~) obj.onRoutine());
            uilabel(rb, 'Text', 'Laser', 'HorizontalAlignment', 'right');
            obj.ui.pair = uidropdown(rb, 'Items', {'STED (sted2, sted1)', 'Green (green1, green2)'}, ...
                'ItemsData', {'sted', 'green'}, 'ValueChangedFcn', @(~, ~) obj.onPair(), ...
                'Tooltip', 'The first mirror walks the beam through the iris, the second keeps the spot on the target');
            uilabel(rb, 'Text', 'Axes', 'HorizontalAlignment', 'right');
            obj.ui.axes = uidropdown(rb, 'Items', {'x and y', 'x', 'y'}, 'ItemsData', {'xy', 'x', 'y'});
            scanTip = ['In steps: a move, a picture, the next move. Continuous: one move per pass, every camera ' ...
                'picture recorded, the mirror stopped at the edge (try the Recording test first); the near mirror ' ...
                'centres the same way: one move past the centre, then back. Kept until changed.'];
            uilabel(rb, 'Text', 'Scan', 'HorizontalAlignment', 'right', 'Tooltip', scanTip);
            obj.ui.scan = uidropdown(rb, 'Items', {'in steps', 'continuous'}, 'ItemsData', {'steps', 'continuous'}, ...
                'Tooltip', scanTip);
            uilabel(rb, 'Text', 'Edge at', 'HorizontalAlignment', 'right');
            obj.ui.edge = uispinner(rb, 'Value', 85, 'Limits', [50 98], 'Step', 5, ...
                'Tooltip', 'An edge = where the spot has this much of the round''s best brightness');
            uilabel(rb, 'Text', '% of best');
            uilabel(rb, 'Text', 'Aligned below', 'HorizontalAlignment', 'right');
            obj.ui.done = uispinner(rb, 'Value', 5, 'Limits', [0.5 50], 'Step', 1, ...
                'Tooltip', 'Aligned on an axis when the middle is this close to where the round started');
            uilabel(rb, 'Text', '% of width');
            uilabel(rb, 'Text', 'Rounds', 'HorizontalAlignment', 'right');
            obj.ui.rounds = uispinner(rb, 'Value', 20, 'Limits', [1 100], 'Step', 1, 'RoundFractionalValues', 'on', ...
                'Tooltip', 'At most this many rounds');
            obj.ui.ask = uicheckbox(rb, 'Text', 'Ask first', 'Tooltip', 'Ask before the far mirror goes to the middle');
            obj.ui.overshoot = uicheckbox(rb, 'Text', 'Overshoot', 'Value', true, 'Tooltip', ['When the brightest point ' ...
                'drifts the same way round after round (the near mirror pulls it back each time), the far mirror goes ' ...
                'past it by what that drift says is still to come (never past where the sweep saw the spot). Kept until ' ...
                'changed.'], 'ValueChangedFcn', @(~, ~) obj.onOvershootPick());
            try, obj.ui.overshoot.Value = logical(getpref('stedGui', 'overshoot', true)); catch, end
            obj.ui.walk = uicheckbox(rb, 'Text', 'Walk', 'Value', false, 'Tooltip', ['When the rounds close in too slowly ' ...
                'on an axis (far one way, near back, round after round), the far and near mirror of that axis move ' ...
                'together towards more light (in turns), until it stops getting brighter; then the rounds go on. ' ...
                'Kept until changed.'], 'ValueChangedFcn', @(~, ~) obj.onWalkPick());
            try, obj.ui.walk.Value = logical(getpref('stedGui', 'walk', false)); catch, end
            try, obj.ui.scan.Value = getpref('stedGui', 'scan', 'steps'); catch, end
            obj.ui.scan.ValueChangedFcn = @(~, ~) obj.onScanPick();
            obj.ui.greenFirst = uicheckbox(rb, 'Text', 'Green check', 'Value', true, ...
                'Tooltip', 'STED: before the rounds, check that the green spot is on the target');
            obj.ui.greenAfter = uicheckbox(rb, 'Text', 'Green vs STED', 'Value', true, ...
                'Tooltip', 'STED: after the rounds, measure how far apart the green and STED spots are');
            obj.ui.save = uicheckbox(rb, 'Text', 'Save', 'Value', true, ...
                'Tooltip', 'Save every round (pictures and data) in C:\lab\piezoMirrorCalibration');
            uilabel(rb, 'Text', '');
            obj.ui.start = uibutton(rb, 'Text', 'START', 'FontSize', 15, 'FontWeight', 'bold', ...
                'BackgroundColor', [0.039 0.675 0.137], 'FontColor', [1 1 1], 'ButtonPushedFcn', @(~, ~) obj.runRoutine(struct()));
            obj.ui.side = uibutton(rb, 'state', 'Text', 'Side panel', 'Value', true, ...
                'ValueChangedFcn', @(~, ~) obj.onSide(), 'Tooltip', 'Show / hide the mirrors, settings and log');

            % ---- camera | graphs | side tabs ----
            cg = uigridlayout(g, [1 3], 'ColumnWidth', {'1x', '1.05x', 360}, 'Padding', 0, 'ColumnSpacing', 8, ...
                'BackgroundColor', obj.fig.Color);
            obj.ui.cg = cg;
            obj.buildCamera(cg);
            obj.graphs = stedgui.Graphs(cg);
            tg = uitabgroup(cg);
            tM = uitab(tg, 'Title', 'Mirrors');
            tS = uitab(tg, 'Title', 'Settings');
            tL = uitab(tg, 'Title', 'Log');
            obj.mirrors = stedgui.MirrorPanel(tM, obj, mirrorSrc, groups);
            obj.buildSettings(tS);
            lg = uigridlayout(tL, [1 1], 'Padding', [6 6 6 6]);
            obj.ui.log = uitextarea(lg, 'Editable', 'off', 'FontSize', 11, 'Value', {''});
        end

        function buildCamera(obj, parent)
            % buttons and the spot line on top, the picture below (no panel: the
            % window picture (exportapp) then matches the window)
            cgr = uigridlayout(parent, [3 1], 'RowHeight', {28, 28, '1x'}, 'Padding', [6 4 6 4], 'RowSpacing', 4, ...
                'BackgroundColor', [1 1 1]);
            ax = uiaxes(cgr);
            ax.Layout.Row = 3;
            ax.Toolbar.Visible = 'off';
            disableDefaultInteractivity(ax);
            set(ax, 'XTick', [], 'YTick', [], 'YDir', 'reverse', 'DataAspectRatio', [1 1 1], 'Color', [0 0 0], ...
                'XColor', 'none', 'YColor', 'none', 'NextPlot', 'add');
            obj.ui.ax = ax;
            obj.ui.img = image(ax, 'CData', zeros(2, 2, 3), 'XData', [1 2], 'YData', [1 2]);
            obj.ui.tgtH = line(ax, NaN, NaN, 'Color', [1 1 1], 'LineStyle', ':', 'LineWidth', 1);
            obj.ui.tgtV = line(ax, NaN, NaN, 'Color', [1 1 1], 'LineStyle', ':', 'LineWidth', 1);
            obj.ui.tgtC = line(ax, NaN, NaN, 'Color', [1 1 1], 'Marker', 'o', 'MarkerSize', 16, 'LineStyle', 'none', 'LineWidth', 1);
            obj.ui.path = line(ax, NaN, NaN, 'Color', [0.2 0.85 1], 'LineWidth', 1);
            obj.ui.spot = line(ax, NaN, NaN, 'Color', [0.2 0.85 1], 'Marker', '+', 'MarkerSize', 18, 'LineStyle', 'none', 'LineWidth', 1.6);
            % the spot line: text in the picture's top-left corner (drawn with the picture)
            obj.ui.camInfo = text(ax, 0.012, 0.988, 'No camera', 'Units', 'normalized', 'VerticalAlignment', 'top', ...
                'FontSize', 12, 'Color', [1 1 1], 'BackgroundColor', [0 0 0], 'Margin', 3, 'Interpreter', 'none');
            % row 1: which camera, zoom, live rate, pause; row 2: exposure
            r = uigridlayout(cgr, [1 10], 'ColumnWidth', {50, 110, 96, 38, 96, '1x', 28, 52, 64, 56}, ...
                'Padding', 0, 'ColumnSpacing', 5, 'BackgroundColor', [1 1 1]);
            r.Layout.Row = 1;
            r2 = uigridlayout(cgr, [1 6], 'ColumnWidth', {56, 56, 18, 66, 106, '1x'}, ...
                'Padding', 0, 'ColumnSpacing', 5, 'BackgroundColor', [1 1 1]);
            r2.Layout.Row = 2;
            camTip = ['The camera shown and used (serial number). The list is read again each time it opens; ' ...
                'the one picked is opened at once and next time the window opens.'];
            uilabel(r, 'Text', 'Camera', 'Tooltip', camTip);
            obj.ui.camSel = uidropdown(r, 'Items', {'none'}, 'ItemsData', {''}, 'Tooltip', camTip, ...
                'DropDownOpeningFcn', @(~, ~) obj.fillCameraList(), 'ValueChangedFcn', @(~, ~) obj.onCameraPick());
            obj.ui.find = uibutton(r, 'Text', 'Find cameras', 'ButtonPushedFcn', @(~, ~) obj.findCameras(), ...
                'Tooltip', ['Reads which cameras are connected (a camera plugged in later, a second one). No camera ' ...
                'open: one found is opened at once; several: pick one in the Camera list.']);
            uilabel(r, 'Text', 'Zoom');
            pm = char(177);
            obj.ui.zoom = uidropdown(r, 'Items', {[pm '40 px'], [pm '80 px'], [pm '160 px'], [pm '320 px'], ...
                'whole camera'}, 'ItemsData', {40, 80, 160, 320, Inf}, 'Value', 160, ...
                'ValueChangedFcn', @(~, ~) obj.redraw());
            uilabel(r, 'Text', '');
            uilabel(r2, 'Text', 'Exposure');
            obj.ui.expo = uieditfield(r2, 'numeric', 'Value', 1, 'Limits', [0.01 5000], 'ValueDisplayFormat', '%.3g', ...
                'ValueChangedFcn', @(~, ~) obj.onExposure());
            uilabel(r2, 'Text', 'ms');
            obj.ui.autoNow = uibutton(r2, 'Text', 'Auto now', 'ButtonPushedFcn', @(~, ~) obj.onAutoExpose());
            obj.ui.autoIdle = uicheckbox(r2, 'Text', 'auto when idle', 'Value', false, ...
                'Tooltip', ['Between runs the exposure follows the spot (shorter when saturated, longer when dim). ' ...
                'Off when the window opens.']);
            obj.ui.seen = uilabel(r2, 'Text', '', 'HorizontalAlignment', 'right', 'FontWeight', 'bold', ...
                'Tooltip', ['The colour of the light on the camera, as the beam-colour check sees it (once a second). ' ...
                'A mirror moves only while it is its own beam''s colour: red = STED, green = green; unclear = no check.']);
            liveTip = ['Live pictures per second (between runs: pictures taken; during a run: pictures drawn). ' ...
                'The number after /s is the rate reached: finding the spot and drawing take time, so a higher ' ...
                'setting may not be reached. Kept for the next time the window opens.'];
            uilabel(r, 'Text', 'Live', 'HorizontalAlignment', 'right', 'Tooltip', liveTip);
            obj.ui.fps = uispinner(r, 'Value', obj.liveFps, 'Limits', [1 obj.FPS_MAX], 'Step', 1, ...
                'RoundFractionalValues', 'on', 'Tooltip', liveTip, 'ValueChangedFcn', @(~, ~) obj.onLiveFps());
            obj.ui.fpsSeen = uilabel(r, 'Text', '/s', 'FontColor', [0.4 0.4 0.4], 'Tooltip', liveTip);
            obj.ui.pause = uibutton(r, 'state', 'Text', 'Pause', 'Tooltip', 'Between runs: no new pictures', ...
                'ValueChangedFcn', @(~, ~) obj.onPause());
        end

        function onPause(obj)
            if obj.ui.pause.Value, obj.stopStream(); end   % paused: the camera stops recording
        end

        function onLiveFps(obj)
            % new live rate (the timer ticks fast; onTick takes a picture when one is due)
            obj.liveFps = obj.ui.fps.Value;
            obj.fpsSeen = NaN; obj.tShown = [];
            try, setpref('stedGui', 'liveFps', obj.liveFps); catch, end
        end

        function countShown(obj)
            % the rate pictures are drawn at (smoothed), shown after "/s"
            if ~isempty(obj.tShown)
                dt = toc(obj.tShown);
                if dt < 3
                    if isnan(obj.fpsSeen), obj.fpsSeen = 1 / dt;
                    else, obj.fpsSeen = 0.8 * obj.fpsSeen + 0.2 / dt; end
                end
            end
            obj.tShown = tic;
            if toc(obj.tFpsLabel) > 1 && ~isnan(obj.fpsSeen)
                obj.tFpsLabel = tic;
                obj.ui.fpsSeen.Text = sprintf('/s (%.1f)', obj.fpsSeen);
                slow = obj.fpsSeen < 0.7 * obj.liveFps;
                obj.ui.fpsSeen.FontColor = ifelse(slow, [0.85 0.35 0], [0.4 0.4 0.4]);
                why = obj.timingText();
                obj.ui.fpsSeen.Tooltip = why;
                % slower than asked for 5 s between runs: say why in the Log (once a minute at most)
                if slow && ~obj.busy && ~isempty(why)
                    if isempty(obj.tm.tSlowSince), obj.tm.tSlowSince = tic; end
                    if toc(obj.tm.tSlowSince) > 5 && (isempty(obj.tm.tSlowLog) || toc(obj.tm.tSlowLog) > 60)
                        obj.tm.tSlowLog = tic;
                        obj.log('Live view: %.1f of %d pictures/s. %s', obj.fpsSeen, obj.liveFps, why);
                    end
                else
                    obj.tm.tSlowSince = [];
                end
            end
        end

        function noteTiming(obj, v, expoWhy)
            % one live picture between runs: v = [camera spot drawing
            % exposure-change mirrors] in s; a picture much slower than
            % the rate asked for is written to the Log (once in 10 s at most)
            v(5) = obj.tm.mirrors; obj.tm.mirrors = 0;
            if isempty(obj.tm.mean), obj.tm.mean = v; else, obj.tm.mean = 0.9 * obj.tm.mean + 0.1 * v; end
            tot = sum(v);
            if tot > max(0.3, 3 / obj.liveFps) && (isempty(obj.tm.tLog) || toc(obj.tm.tLog) > 10)
                obj.tm.tLog = tic;
                names = {'waiting for the camera', 'finding the spot', 'drawing', 'changing the exposure', ...
                    'reading the mirror counters'};
                [~, k] = max(v);
                extra = '';
                if k == 4 && ~isempty(expoWhy), extra = [': ' expoWhy]; end
                obj.log('Live view: one picture took %.2f s, mostly %s (%.2f s)%s', tot, names{k}, v(k), extra);
            end
        end

        function t = timingText(obj)
            % the average time per live picture, by part (the tooltip after "/s")
            t = '';
            if isempty(obj.tm.mean) || isempty(obj.cam), return; end
            m = 1000 * obj.tm.mean;
            t = sprintf(['Per picture (average): waiting for the camera %.0f ms, finding the spot %.0f ms, ' ...
                'drawing %.0f ms, exposure changes %.0f ms, mirror counters %.0f ms.'], m);
            ex = obj.cam.exposure_ms;
            if ex > 500 / obj.liveFps        % the exposure alone allows fewer pictures than asked for
                t = sprintf('%s Exposure %.3g ms: the camera can take at most about %.0f pictures/s.', t, ex, 1000 / ex);
            end
        end

        function buildSettings(obj, parent)
            sg = uigridlayout(parent, [4 1], 'RowHeight', {36, '1x', 58, 30}, 'Padding', [6 6 6 6], 'RowSpacing', 6);
            uilabel(sg, 'WordWrap', 'on', 'FontColor', [0.4 0.4 0.4], 'Text', ...
                'Every other setting of the routine picked. Changed values (bold) are used in every run until reset.');
            obj.ui.set = uitable(sg, 'ColumnName', {'setting', 'value'}, 'RowName', {}, 'ColumnWidth', {150, 'auto'}, ...
                'ColumnEditable', [false true], 'CellEditCallback', @(~, e) obj.onSettingEdit(e), ...
                'CellSelectionCallback', @(~, e) obj.onSettingPick(e));
            obj.ui.setHelp = uilabel(sg, 'Text', 'Click a setting to see what it does.', 'WordWrap', 'on', ...
                'VerticalAlignment', 'top');
            uibutton(sg, 'Text', 'Back to the defaults', 'ButtonPushedFcn', @(~, ~) obj.onSettingsReset());
        end

        % ---------------- camera ----------------
        function openCamera(obj, c)
            % c: a ThorlabsCamera, a struct for ThorlabsCamera(struct), or []:
            % the real camera picked last time if it is connected, else the
            % first one found (then the Camera list offers the others)
            if exist('ThorlabsCamera', 'class') ~= 8
                addpath(fullfile(fileparts(fileparts(fileparts(mfilename('fullpath')))), 'Camera'));
            end
            obj.camChoice = isempty(c) || ~isempty(obj.camFinder);
            try
                if isa(c, 'ThorlabsCamera')
                    obj.cam = c;
                elseif isempty(c)
                    obj.cam = obj.openPreferred();
                    obj.ownCam = true;
                else
                    obj.cam = ThorlabsCamera(c);
                    obj.ownCam = true;
                end
                obj.attachCamera();
            catch err
                obj.cam = [];
                obj.noCameraText(['No camera: ' err.message]);
                obj.log('Camera not opened: %s', err.message);
            end
            obj.fillCameraList();
        end

        function noCameraText(obj, msg)
            % the camera picture says why there is none and what to do
            if obj.camChoice
                msg = sprintf('%s\nPlug the camera in (close ThorCam), then press "Find cameras".', msg);
            end
            obj.ui.camInfo.String = msg;
            set(obj.ui.img, 'CData', zeros(2, 2, 3, 'uint8'));
            set([obj.ui.spot obj.ui.path], 'XData', NaN, 'YData', NaN);
        end

        function L = listCameras(obj)
            % the serial numbers of the cameras connected now
            L = {};
            try
                if ~isempty(obj.camFinder), L = obj.camFinder(); else, L = ThorlabsCamera.list(); end
            catch err
                obj.log('Cameras could not be listed: %s', err.message);
            end
            L = cellstr(L);
            L = L(~cellfun(@isempty, L));
            L = L(:)';
        end

        function findCameras(obj)
            % "Find cameras": reads the cameras connected into the Camera
            % list; with none open, one found is opened at once
            if obj.busy || ~obj.camChoice, return; end
            obj.ui.find.Enable = 'off';                   % (on again in fillCameraList)
            drawnow limitrate;
            L = obj.listCameras();
            haveCam = ~isempty(obj.cam) && isvalid(obj.cam);
            obj.fillCameraList(L);
            if isempty(L)
                obj.log('Find cameras: none found');
                if ~haveCam, obj.noCameraText('No camera found (is its USB cable in? Is ThorCam closed?)'); end
            elseif ~haveCam && isscalar(L)
                obj.log('Find cameras: %s found, opening it', L{1});
                obj.openSerial(L{1});
            elseif ~haveCam
                obj.log('Find cameras: %d found (%s): pick one in the Camera list', numel(L), strjoin(L, ', '));
                obj.noCameraText(sprintf('%d cameras found (%s): pick one in the Camera list.', numel(L), strjoin(L, ', ')));
            else
                obj.log('Find cameras: %s (using %s; pick another in the Camera list to change)', strjoin(L, ', '), obj.cam.serial);
            end
        end

        function loseCamera(obj, msg)
            % the camera stopped sending pictures (unplugged, ...): let it go,
            % the live picture stops and says so, until "Find cameras"
            if isempty(obj.cam), return; end
            serial = obj.cam.serial;
            obj.log('Camera %s lost: %s. The live picture stops (Find cameras to open one again)', serial, msg);
            try, obj.releaseCamera(); catch, end
            obj.cam = []; obj.img = []; obj.spotC = [NaN NaN]; obj.spotQ = [];
            obj.noCameraText(sprintf('Camera %s lost: %s', serial, msg));
            obj.fillCameraList({});
        end

        function openSerial(obj, s)
            % the camera s opened (first, the camera library stays open
            % meanwhile), then the old one let go
            obj.switchingCam = true;
            back = onCleanup(@() obj.endSwitch()); %#ok<NASGU>
            obj.ui.camInfo.String = sprintf('Opening camera %s ...', s);
            drawnow limitrate;
            try
                if ~isempty(obj.camOpener)
                    newCam = obj.camOpener(s);
                else
                    newCam = ThorlabsCamera(struct('serial', s, 'exposure_ms', obj.EXPOSURE_START_MS));
                end
            catch err
                obj.alert(sprintf('Camera %s could not be opened: %s', s, err.message));
                obj.log('Camera %s not opened: %s', s, err.message);
                if isempty(obj.cam), obj.noCameraText(sprintf('Camera %s could not be opened: %s', s, err.message)); end
                obj.fillCameraList();
                return
            end
            obj.releaseCamera();
            obj.cam = newCam;
            obj.ownCam = isempty(obj.camOpener);            % (a test's camera stays the test's)
            obj.attachCamera();
            obj.fillCameraList();
        end

        function c = openPreferred(obj)
            pref = '';
            try, pref = getpref('stedGui', 'camera', ''); catch, end
            if ~isempty(pref)
                try
                    c = ThorlabsCamera(struct('serial', pref, 'exposure_ms', obj.EXPOSURE_START_MS));
                    return
                catch err
                    if ~strcmp(err.identifier, 'ThorlabsCamera:notFound'), rethrow(err); end
                    obj.log('Camera %s (picked last time) is not connected: opening the first camera found', pref);
                end
            end
            c = ThorlabsCamera(struct('exposure_ms', obj.EXPOSURE_START_MS));
        end

        function attachCamera(obj)
            % the window shows and uses obj.cam from now on
            obj.oldOnSpot = obj.cam.onSpot;
            obj.cam.onSpot = @(img, cc, q) obj.onFrame(img, cc, q);
            obj.target = [(obj.cam.width + 1) / 2, (obj.cam.height + 1) / 2];
            obj.cam.setExposure(obj.EXPOSURE_START_MS);   % not what the camera had last
            obj.ui.expo.Value = obj.cam.exposure_ms;
            obj.spotC = [NaN NaN]; obj.spotQ = []; obj.img = [];
            obj.streaming = false;
            obj.log('Camera %s (%d x %d px), target = the sensor centre (%.1f, %.1f)', obj.cam.serial, ...
                obj.cam.width, obj.cam.height, obj.target);
            if obj.camChoice && ~obj.cam.isDummy, try, setpref('stedGui', 'camera', obj.cam.serial); catch, end, end
        end

        function fillCameraList(obj, L)
            % the Camera list: the cameras connected (L, or read now: also
            % each time the list opens), the one in use picked
            dd = obj.ui.camSel;
            cur = '';
            if ~isempty(obj.cam) && isvalid(obj.cam), cur = obj.cam.serial; end
            if nargin < 2
                L = {};
                if obj.camChoice, L = obj.listCameras(); end
            end
            if ~isempty(cur) && ~any(strcmp(L, cur)), L = [{cur} L]; end
            if isempty(cur)
                if isempty(L), first = 'none: Find cameras'; else, first = 'none: pick one'; end
                dd.Items = [{first} L]; dd.ItemsData = [{''} L]; dd.Value = '';
            else
                dd.Items = L; dd.ItemsData = L; dd.Value = cur;
            end
            on = ifelse(obj.camChoice && ~obj.busy, 'on', 'off');      % on with one camera too: opening it reads the list again
            dd.Enable = on; obj.ui.find.Enable = on;
            if ~obj.camChoice
                dd.Tooltip = 'The camera given when the window was opened';
                obj.ui.find.Tooltip = 'The camera was given when the window was opened';
            end
        end

        function onCameraPick(obj)
            % another camera picked: the new one is opened first (the camera
            % library stays open meanwhile), then the old one is let go
            s = obj.ui.camSel.Value;
            if obj.busy || isempty(s) || (~isempty(obj.cam) && isvalid(obj.cam) && strcmp(s, obj.cam.serial)), return; end
            obj.openSerial(s);
        end

        function endSwitch(obj)
            if isvalid(obj), obj.switchingCam = false; end
        end

        function releaseCamera(obj)
            if isempty(obj.cam) || ~isvalid(obj.cam), return; end
            obj.stopStream();
            try, obj.cam.onSpot = obj.oldOnSpot; catch, end
            if obj.ownCam, try, delete(obj.cam); catch, end, end
            obj.cam = [];
        end

        function onFrame(obj, img, c, q)
            obj.img = img; obj.spotC = c; obj.spotQ = q;
            if obj.busy && obj.located(q, c), obj.path(end + 1, :) = c; end
            if ~obj.busy || toc(obj.tDraw) >= 0.9 / obj.liveFps     % between runs onTick paces the pictures
                obj.tDraw = tic;
                obj.redraw();
                if obj.busy
                    drawnow limitrate;                % during a run: also lets STOP through
                else
                    % never a full drawnow here: it waits for the screen
                    % (70-100 ms a picture on the lab PC, once 3 s)
                    drawnow limitrate nocallbacks;
                end
                obj.countShown();
            end
            if obj.busy && toc(obj.tCounters) > 0.7
                obj.tCounters = tic;
                obj.mirrors.counters();
            end
            if obj.busy, obj.showClock(); end
        end

        function redraw(obj)
            % the camera picture: a cut-out around the spot (re-centred when
            % the spot nears its edge) or the whole sensor; 2x2 pixels -> one
            % colour pixel, square-root scale
            im = obj.img;
            if isempty(im) || isempty(obj.cam), return; end
            [h, w] = size(im);
            c = obj.spotC;
            good = obj.located(obj.spotQ, c);
            tgt = obj.target;
            if ~isempty(obj.runTarget) && obj.busy, tgt = obj.runTarget; end
            hw = obj.ui.zoom.Value;
            if isinf(hw)
                cr = [1, 2 * floor(w / 2), 1, 2 * floor(h / 2)];
            else
                hw = 2 * round(hw / 2);
                want = 2 * hw;
                cur = obj.crop;
                resize = isempty(cur) || cur(2) - cur(1) + 1 ~= min(want, 2 * floor(w / 2));
                if ~good, cc = tgt; else, cc = c; end
                if resize || (good && (c(1) < cur(1) + 40 || c(1) > cur(2) - 40 || c(2) < cur(3) + 40 || c(2) > cur(4) - 40))
                    x1 = 2 * floor((cc(1) - hw) / 2) + 1;
                    y1 = 2 * floor((cc(2) - hw) / 2) + 1;
                    x1 = min(max(x1, 1), max(1, w - want + 1));
                    y1 = min(max(y1, 1), max(1, h - want + 1));
                    obj.crop = [x1, min(w, x1 + want - 1), y1, min(h, y1 + want - 1)];
                end
                cr = obj.crop;
            end
            sub = double(im(cr(3):cr(4), cr(1):cr(2)));
            sub = sub(1:2 * floor(end / 2), 1:2 * floor(end / 2));
            if obj.cam.isColor && numel(obj.cam.bayer) == 4
                P = {sub(1:2:end, 1:2:end), sub(1:2:end, 2:2:end), sub(2:2:end, 1:2:end), sub(2:2:end, 2:2:end)};
                pat = lower(obj.cam.bayer);
                rgb = cat(3, P{pat == 'r'}, (P{find(pat == 'g', 1)} + P{find(pat == 'g', 1, 'last')}) / 2, P{pat == 'b'});
                for k = 1:3
                    ch = rgb(:, :, k);
                    rgb(:, :, k) = max(ch - median(ch(:)), 0);
                end
                rgb = sqrt(min(rgb / max(max(rgb(:)), eps), 1));
            else
                s = sub(1:2:end, 1:2:end) + sub(2:2:end, 1:2:end) + sub(1:2:end, 2:2:end) + sub(2:2:end, 2:2:end);
                s = max(s - median(s(:)), 0);
                rgb = repmat(sqrt(s / max(max(s(:)), eps)), [1 1 3]);
            end
            xs = cr(1) + 0.5 + [0, 2 * (size(rgb, 2) - 1)];
            ys = cr(3) + 0.5 + [0, 2 * (size(rgb, 1) - 1)];
            set(obj.ui.img, 'CData', uint8(255 * rgb), 'XData', xs, 'YData', ys);   % uint8: 8x less to send to the screen
            set(obj.ui.ax, 'XLim', [cr(1) - 0.5, cr(2) + 0.5], 'YLim', [cr(3) - 0.5, cr(4) + 0.5]);
            set(obj.ui.tgtH, 'XData', cr(1:2), 'YData', tgt([2 2]));
            set(obj.ui.tgtV, 'XData', tgt([1 1]), 'YData', cr(3:4));
            set(obj.ui.tgtC, 'XData', tgt(1), 'YData', tgt(2));
            if good, set(obj.ui.spot, 'XData', c(1), 'YData', c(2)); else, set(obj.ui.spot, 'XData', NaN, 'YData', NaN); end
            if obj.busy && ~isempty(obj.path)
                P = obj.path(max(1, end - 600):end, :);
                set(obj.ui.path, 'XData', P(:, 1), 'YData', P(:, 2));
            else
                set(obj.ui.path, 'XData', NaN, 'YData', NaN);
            end
            ex = obj.cam.exposure_ms;
            if abs(obj.ui.expo.Value - ex) > 1e-9, obj.ui.expo.Value = ex; end
            if good
                d = c - tgt;
                obj.ui.camInfo.String = sprintf(['spot  x %.1f   y %.1f px     from the target  x %+.1f   y %+.1f  (%.1f px)\n' ...
                    'brightness %.4g /ms     exposure %.3g ms'], c, d, norm(d), obj.spotQ.total / ex, ex);
            else
                obj.ui.camInfo.String = sprintf('no usable spot: %s\nexposure %.3g ms', obj.spotQ.msg, ex);
            end
        end

        function onExposure(obj)
            if isempty(obj.cam) || obj.busy, return; end
            obj.cam.setExposure(obj.ui.expo.Value);   % frames from before it come marked stale
            obj.ui.autoIdle.Value = false;
        end

        function onAutoExpose(obj)
            if isempty(obj.cam) || obj.busy, return; end
            obj.stopStream();                         % autoExpose takes its own frames
            obj.cam.autoExpose(0.5);
            obj.ui.expo.Value = obj.cam.exposure_ms;
        end

        function liveFrame(obj)
            % between runs: the camera records, and each tick takes its
            % newest frame (no frame waited for twice or thrown away), finds
            % the spot near where it was, corrects the exposure (auto when
            % idle: the same rule as ThorlabsCamera.spotAuto, one step per
            % picture) and draws it
            if isempty(obj.cam) || obj.switchingCam, return; end
            if ~obj.streaming
                if obj.cam.inUse()
                    % another part is taking a frame: wait. Marked in use for
                    % 2 s with no frame taken by anyone for 2 s: the mark was
                    % left by something that is gone (a window that broke
                    % off while recording): take the camera over
                    if isempty(obj.tInUse), obj.tInUse = tic; end
                    [~, age] = obj.cam.lastFrame();
                    if toc(obj.tInUse) < 2 || age < 2, return; end
                    obj.log('Camera: marked in use for %.0f s with no frames taken: left by something that is gone; taking it over', ...
                        toc(obj.tInUse));
                    obj.cam.freeStale();
                end
                obj.tInUse = [];
                try
                    obj.cam.streamStart(4);
                catch err
                    obj.cameraFailed(err);
                    return
                end
                obj.streaming = true;
                obj.skipFrames = 1;
            end
            t0 = tic;
            try
                [img, info] = obj.cam.streamNext(true);   % the newest frame (older ones waiting: dropped unread)
            catch err
                obj.cameraFailed(err);
                return
            end
            tGrab = toc(t0);
            if obj.skipFrames > 0 || info.stale       % from before the stream start or the last exposure change
                obj.skipFrames = max(obj.skipFrames - 1, 0);
                return
            end
            t0 = tic;
            img = double(img);
            [c, q] = obj.findSpot(img);
            q.exposure_ms = obj.cam.exposure_ms;
            q.bayer = obj.cam.bayer;
            tSpot = toc(t0);
            tExpo = 0; expoWhy = '';
            if obj.ui.autoIdle.Value
                was = obj.cam.exposure_ms; want = was;
                if q.peakFrac >= 0.9
                    want = was * 0.5;
                elseif q.peakFrac < 0.15 || q.snr < 10
                    want = min(was * 3, obj.cam.maxAutoExposure_ms);
                end
                if want ~= was
                    t0 = tic;
                    obj.cam.setExposure(want);
                    tExpo = toc(t0);
                    if obj.cam.exposure_ms ~= was    % (frames from before it come marked stale)
                        expoWhy = sprintf('exposure %.3g -> %.3g ms', was, obj.cam.exposure_ms);
                    end
                end
            end
            t0 = tic;
            obj.onFrame(img, c, q);
            obj.noteTiming([tGrab, tSpot, toc(t0), tExpo, 0], expoWhy);
            if isempty(obj.tSeen) || toc(obj.tSeen) >= 1      % the colour seen: once a second, every 2nd block
                obj.tSeen = tic;
                obj.showSeen(stedgui.beamColour(img, obj.cam.bayer, 2));
            end
        end

        function cameraFailed(obj, err)
            % a live picture failed: busy (another part uses the camera) =
            % try again next time; else the camera is gone (ThorlabsCamera
            % already restarted it twice before giving up): let it go
            if strcmp(err.identifier, 'ThorlabsCamera:busy'), return; end
            if stedgui.Window.isCameraError(err)
                obj.loseCamera(firstLine(err.message));
            else                                      % something else went wrong: say it, try again next time
                obj.stopStream();
                obj.ui.camInfo.String = ['Camera: ' firstLine(err.message)];
            end
        end

        function img = freshPicture(obj)
            % a picture taken now (for the colour check before a move; not
            % an older live one: the laser may just have been switched). Two
            % readers restarting the camera at once crashed MATLAB on 29 Dec:
            % ThorlabsCamera now lets no button or timer in while it waits,
            % and a second reader gets an error (the check is then skipped).
            if obj.streaming
                for k = 1:4                           % (not one from before an exposure change)
                    [img, info] = obj.cam.streamNext(true);
                    if ~info.stale, return; end
                end
            else
                img = obj.cam.snap(1);
            end
        end

        function showSeen(obj, col)
            % "camera sees: RED / GREEN / unclear" under the camera picture
            if ~isfield(obj.ui, 'seen') || ~isvalid(obj.ui.seen), return; end
            if isempty(obj.cam) || ~obj.cam.isColor
                obj.ui.seen.Text = ''; return
            end
            switch col.name
                case 'red',   txt = 'camera sees: RED';   fc = [0.78 0.16 0.16];
                case 'green', txt = 'camera sees: GREEN'; fc = [0.13 0.55 0.22];
                case 'blue',  txt = 'camera sees: BLUE';  fc = [0.15 0.30 0.80];
                otherwise,    txt = 'camera sees: unclear colour'; fc = [0.45 0.45 0.45];
            end
            obj.ui.seen.Text = txt; obj.ui.seen.FontColor = fc;
        end

        function showPairColour(obj)
            % the Laser list (the pair a run moves) in its beam's colour
            [name, word, strong] = stedgui.pairColour(obj.ui.pair.Value);
            dd = obj.ui.pair;
            if isempty(name)
                dd.BackgroundColor = [1 1 1]; dd.FontColor = [0 0 0]; dd.FontWeight = 'normal'; return
            end
            dd.BackgroundColor = strong; dd.FontColor = [1 1 1]; dd.FontWeight = 'bold';
            dd.Tooltip = sprintf(['%s mirrors: a run starts only if the spot on the camera is %s (no check when ' ...
                'the colour is unclear). The first mirror walks the beam through the iris, the second keeps ' ...
                'the spot on the target.'], word, name);
        end

        function [c, q] = findSpot(obj, img)
            % the spot: first in a 480 x 480 px cut-out around where it was
            % (about 20x faster than the whole sensor); the whole sensor
            % when it was not found there or lies near the cut-out's edge
            full = 2^obj.cam.bitDepth - 1;
            [h, w] = size(img);
            hw = 240;
            if obj.located(obj.spotQ, obj.spotC) && w > 4 * hw && h > 4 * hw
                cc = obj.spotC;
                x1 = min(max(1, 2 * floor((cc(1) - hw) / 2) + 1), 2 * floor((w - 2 * hw) / 2) + 1);   % odd: the
                y1 = min(max(1, 2 * floor((cc(2) - hw) / 2) + 1), 2 * floor((h - 2 * hw) / 2) + 1);   % colour pattern stays
                x2 = x1 + 2 * hw - 1; y2 = y1 + 2 * hw - 1;
                [c, q] = ThorlabsCamera.spotCentroid(img(y1:y2, x1:x2), obj.cam.isColor, full);
                c = c + [x1 - 1, y1 - 1];
                inner = [ifelse(x1 > 1, c(1) - x1, Inf), ifelse(x2 < w, x2 - c(1), Inf), ...
                    ifelse(y1 > 1, c(2) - y1, Inf), ifelse(y2 < h, y2 - c(2), Inf)];
                if q.ok && min(inner) >= 100, return; end
            end
            [c, q] = ThorlabsCamera.spotCentroid(img, obj.cam.isColor, full);
        end

        function stopStream(obj)
            % back to single frames (before a run, Auto now, Pause, closing)
            if ~obj.streaming, return; end
            obj.streaming = false;
            try, obj.cam.streamStop(); catch, end
        end

        % ---------------- timer ----------------
        function startTimer(obj)
            % A short tick; onTick takes a picture when one is due (Windows
            % rounds timer periods up to 15.6 ms steps, so a period of
            % 1/liveFps gave 16 /s for 20).
            % fixedSpacing, NOT fixedRate: the next tick is queued only a
            % period after this one has ended, so MATLAB always gets moments
            % with no timer event waiting. With fixedRate a tick was always
            % waiting (a picture takes longer than 10 ms), and a click on a
            % state button (Pause, Side panel), which runs every waiting
            % event before it finishes, never finished: the window froze
            % with MATLAB at 100% (28 Dec).
            obj.tmr = timer('Name', 'stedGuiTimer', 'Period', 0.01, 'ExecutionMode', 'fixedSpacing', ...
                'BusyMode', 'drop', 'TimerFcn', @(~, ~) obj.onTick(), 'ErrorFcn', @(~, ~) obj.restartTimer());
            start(obj.tmr);
        end

        function killTimer(obj)
            if ~isempty(obj.tmr) && isvalid(obj.tmr)
                stop(obj.tmr); delete(obj.tmr);
            end
            obj.tmr = [];
        end

        function restartTimer(obj)
            % the tick stopped on an error (or Ctrl+C): start it again a
            % second later (inside this ErrorFcn it still counts as running)
            obj.log('Live view: the timer stopped; restarting it');
            try
                t = timer('Name', 'stedGuiTimerRestart', 'StartDelay', 1, 'ExecutionMode', 'singleShot', ...
                    'TimerFcn', @(~, ~) restart(), 'StopFcn', @(t, ~) delete(t));   % deleted once it has stopped
                start(t);
            catch
            end
            function restart()
                try
                    if isvalid(obj) && ~isempty(obj.tmr) && isvalid(obj.tmr) && strcmp(obj.tmr.Running, 'off') ...
                            && ~isempty(obj.fig) && isvalid(obj.fig)
                        start(obj.tmr);
                    end
                catch
                end
            end
        end

        function onTick(obj)
            % between runs: camera pictures and the mirror counters (during a
            % run the run itself takes the pictures and shows the counters)
            try
                if isempty(obj.fig) || ~isvalid(obj.fig), obj.killTimer(); return; end
                if obj.busy, return; end
                % the mirrors: every 0.2 s while one moves, else every second
                % (not every picture: each look asks the controller)
                if toc(obj.tMirrors) >= ifelse(isempty(obj.mirrors.moving), 1, 0.2)
                    obj.tMirrors = tic;
                    obj.mirrors.tick();
                    obj.tm.mirrors = toc(obj.tMirrors);
                end
                if ~obj.ui.pause.Value && toc(obj.tFrame) >= 0.9 / obj.liveFps
                    obj.tFrame = tic;
                    obj.liveFrame();
                end
            catch err
                if ~strcmp(err.message, obj.lastTickErr)
                    obj.lastTickErr = err.message;
                    where = '';
                    if ~isempty(err.stack), where = sprintf(' (%s, line %d)', err.stack(1).name, err.stack(1).line); end
                    obj.log('Timer: %s%s', err.message, where);
                end
            end
        end

        % ---------------- run ----------------
        function res = runRoutine(obj, changes)
            res = [];
            if obj.busy, return; end
            if isempty(obj.cam)
                obj.alert('No camera: nothing can run. Plug the camera in and press "Find cameras" (above the camera picture).');
                return
            end
            if ~obj.mirrors.ready(), obj.alert('The mirrors are not connected (Mirrors tab: Connect).'); return; end
            o = obj.collectSettings();
            fn = fieldnames(changes);
            for k = 1:numel(fn), o.(fn{k}) = changes.(fn{k}); end
            routine = o.routine;
            [farName, nearName] = stedgui.Aligner.pairNames(o.pair);
            obj.stopFlag = ''; obj.answer = '';
            obj.runTarget = [];
            obj.stopStream();                         % the run takes single frames (cam.spot)
            obj.busy = true;
            obj.setRunning(true);
            obj.graphs.reset(routine, o);
            obj.path = zeros(0, 2);
            obj.tRun = tic; obj.tClock = []; obj.tHold = [];
            obj.ui.clock.Text = '0:00';
            obj.showSteps(struct('round', NaN, 'maxRounds', NaN, 'labels', {{obj.routineLabel()}}, ...
                'kinds', {{'other'}}, 'current', 1, 'done', false));
            obj.say(sprintf('STARTING  |  %s', obj.routineLabel()), {sprintf('%s walks, %s re-centres.', farName, nearName)}, obj.C_RUN);
            obj.log('%s started (%s): %s at %s, %s at %s', obj.routineLabel(), o.pair, farName, ...
                mat2str(PiezoMirrors.get(farName).getPosition()), nearName, mat2str(PiezoMirrors.get(nearName).getPosition()));
            camErr = [];
            try
                A = stedgui.Aligner(obj.cam, obj, o, obj.target, obj.lasers);
                res = A.run(routine);
                obj.lastResult = res;
                if ~isempty(res.runDir), obj.log('Saved in %s', res.runDir); end
            catch err
                if stedgui.Window.isCameraError(err), camErr = err; end   % the camera failed: let go of it after the run
                obj.stopMirrors();
                where = '';
                if ~isempty(err.stack), where = sprintf(' (%s, line %d)', err.stack(1).name, err.stack(1).line); end
                obj.say('ERROR  |  the run stopped', {[err.message where], 'The mirrors were stopped where they were.'}, obj.C_BAD);
                obj.log('ERROR: %s%s', err.message, where);
                res = struct('ok', false, 'error', err.message);
                obj.lastResult = res;
            end
            for nm = {farName, nearName}
                try, obj.log('%s: done, at %s', nm{1}, mat2str(PiezoMirrors.get(nm{1}).getPosition())); catch, end
            end
            obj.busy = false;
            obj.tClock = []; obj.showClock(); obj.tRun = [];
            obj.runTarget = [];
            obj.setRunning(false);
            obj.mirrors.counters();
            if ~isempty(camErr), obj.loseCamera(firstLine(camErr.message)); end
            if obj.closeAfterRun, obj.onClose(); end
        end

        function o = collectSettings(obj)
            routine = obj.ui.routine.Value;
            o = stedgui.defaults(routine);
            fn = fieldnames(obj.overrides);
            for k = 1:numel(fn), o.(fn{k}) = obj.overrides.(fn{k}); end
            o.pair = obj.ui.pair.Value;
            o.axes = obj.ui.axes.Value;
            if ~strcmp(routine, 'record'), o.scan = obj.ui.scan.Value; end   % the recording test is always continuous
            o.edgeDrop = 1 - obj.ui.edge.Value / 100;
            o.doneFrac = obj.ui.done.Value / 100;
            o.maxRounds = obj.ui.rounds.Value;
            o.ask = obj.ui.ask.Value;
            o.overshoot = obj.ui.overshoot.Value;
            o.walk = obj.ui.walk.Value;
            o.greenFirst = obj.ui.greenFirst.Value && strcmp(o.pair, 'sted');
            o.greenAfter = obj.ui.greenAfter.Value && strcmp(o.pair, 'sted');
            o.save = obj.ui.save.Value;
            if ~isempty(obj.outDir) && ~isfield(obj.overrides, 'outDir'), o.outDir = obj.outDir; end
        end

        function setRunning(obj, tf)
            on = ifelse(tf, 'off', 'on');
            set([obj.ui.routine obj.ui.pair obj.ui.axes obj.ui.scan obj.ui.edge obj.ui.done obj.ui.rounds obj.ui.ask ...
                obj.ui.overshoot obj.ui.walk obj.ui.greenFirst obj.ui.greenAfter obj.ui.save obj.ui.start obj.ui.autoNow obj.ui.expo obj.ui.set], 'Enable', on);
            set([obj.ui.camSel obj.ui.find], 'Enable', ifelse(~tf && obj.camChoice, 'on', 'off'));
            obj.ui.finish.Enable = ifelse(tf, 'on', 'off');
            obj.mirrors.setBusy(tf);
            if ~tf, obj.onRoutine(true); end
        end

        function onStop(obj)
            if obj.busy
                obj.stopFlag = 'now';
                obj.stage('STOP pressed: stopping ...', true);
            end
            obj.stopMirrors();
            obj.log('STOP pressed');
        end

        function onFinish(obj)
            if obj.busy && isempty(obj.stopFlag)
                obj.stopFlag = 'finish';
                obj.ui.finish.Enable = 'off';
                obj.stage('Finish round pressed: the run ends after this round', true);
                obj.log('Finish round pressed');
            end
        end

        function onKey(obj, e)
            if strcmp(e.Key, 'escape'), obj.onStop(); end
        end

        function onAnswer(obj, b)
            obj.answer = b.UserData;
        end

        function showButtons(obj, labels, keys)
            n = numel(labels);
            obj.ui.sb.ColumnWidth{2} = ifelse(n == 0, 0, 260);
            for k = 1:2
                if k <= n
                    set(obj.ui.q(k), 'Text', labels{k}, 'UserData', keys{k}, 'Visible', 'on');
                else
                    set(obj.ui.q(k), 'Visible', 'off');
                end
            end
            obj.answer = '';
        end

        function setStatusColour(obj, c)
            set([obj.ui.sb obj.ui.stGrid obj.ui.qGrid obj.ui.chipGrid], 'BackgroundColor', c);
        end

        function c = kindColour(obj, kind)
            switch kind
                case 'round', c = obj.K_ROUND;
                case 'far',   c = obj.K_FAR;
                case 'near',  c = obj.K_NEAR;
                case 'walk',  c = obj.K_WALK;
                otherwise,    c = obj.K_OTHER;
            end
        end

        function showClock(obj)
            % the time since START (right of the chips), once a second
            if isempty(obj.tRun) || (~isempty(obj.tClock) && toc(obj.tClock) < 1), return; end
            obj.tClock = tic;
            s = round(toc(obj.tRun));
            obj.ui.clock.Text = sprintf('%d:%02d', floor(s / 60), mod(s, 60));
        end

        function onOvershootPick(obj)
            try, setpref('stedGui', 'overshoot', obj.ui.overshoot.Value); catch, end
        end

        function onWalkPick(obj)
            try, setpref('stedGui', 'walk', obj.ui.walk.Value); catch, end
        end

        function onClose(obj)
            if obj.busy
                if ~obj.confirm('A run is going. Stop it and close the window?', 'Close'), return; end
                obj.closeAfterRun = true;
                obj.onStop();
                return
            end
            if ~isempty(obj.mirrors.moving)
                if ~obj.confirm('A mirror is moving. Stop it and close?', 'Close'), return; end
                obj.stopMirrors();
            end
            obj.log('STED alignment window closed');
            delete(obj);
        end

        function onSide(obj)
            obj.ui.cg.ColumnWidth{3} = ifelse(obj.ui.side.Value, 360, 0);
        end

        % ---------------- run bar ----------------
        function onRoutine(obj, keepValues)
            % the run bar follows the routine picked: its defaults, and only the
            % fields that mean something for it are on
            if nargin < 2, keepValues = false; end
            r = obj.ui.routine.Value;
            o = stedgui.defaults(r);
            if ~keepValues
                if strcmp(r, 'greenOnRed')                   % (this routine is the green one)
                    obj.ui.pair.Value = o.pair;
                elseif ~isempty(obj.pairPicked)              % otherwise the Laser stays as picked
                    obj.ui.pair.Value = obj.pairPicked;
                else
                    obj.ui.pair.Value = o.pair;
                end
                if strcmp(r, 'axis'), obj.ui.axes.Items = {'x', 'y'}; obj.ui.axes.ItemsData = {'x', 'y'};
                else, obj.ui.axes.Items = {'x and y', 'x', 'y'}; obj.ui.axes.ItemsData = {'xy', 'x', 'y'};
                end
                obj.ui.axes.Value = o.axes;
                obj.ui.edge.Value = round(100 * (1 - o.edgeDrop));
                obj.ui.done.Value = 100 * o.doneFrac;
                obj.ui.rounds.Value = o.maxRounds;
                obj.ui.ask.Value = o.ask;
                obj.ui.greenFirst.Value = o.greenFirst || strcmp(r, 'align');
                obj.ui.greenAfter.Value = o.greenAfter || strcmp(r, 'align');
                obj.ui.save.Value = o.save;
            end
            if obj.busy, return; end
            en = @(h, tf) set(h, 'Enable', ifelse(tf, 'on', 'off'));
            en(obj.ui.pair, ~strcmp(r, 'greenOnRed'));
            en(obj.ui.axes, ~any(strcmp(r, {'centre', 'greenOnRed'})));
            en(obj.ui.scan, ~strcmp(r, 'record'));       % (the scan choice stays as picked; centre: how the near mirror moves)
            en(obj.ui.walk, any(strcmp(r, {'align', 'axis', 'greenOnRed'})));   % (stays as picked)
            en(obj.ui.overshoot, any(strcmp(r, {'align', 'axis', 'greenOnRed'})));
            en(obj.ui.edge, ~any(strcmp(r, {'centre', 'record'})));
            en(obj.ui.done, any(strcmp(r, {'align', 'check'})));
            en(obj.ui.rounds, any(strcmp(r, {'align', 'axis', 'greenOnRed'})));
            en(obj.ui.ask, any(strcmp(r, {'align', 'axis', 'greenOnRed'})));
            sted = strcmp(obj.ui.pair.Value, 'sted') && strcmp(r, 'align');
            en(obj.ui.greenFirst, sted);
            en(obj.ui.greenAfter, sted);
            obj.showPairColour();
            obj.fillSettings();
        end

        function onPair(obj)
            obj.pairPicked = obj.ui.pair.Value;
            obj.onRoutine(true);
        end

        function onScanPick(obj)
            try, setpref('stedGui', 'scan', obj.ui.scan.Value); catch, end
        end

        function t = routineLabel(obj)
            t = obj.ROUTINE_LABELS{strcmp(obj.ROUTINES, obj.ui.routine.Value)};
        end

        % ---------------- settings tab ----------------
        function fillSettings(obj)
            [o, ~] = stedgui.defaults(obj.ui.routine.Value);
            fn = setdiff(fieldnames(o), obj.RUNBAR, 'stable');
            d = cell(numel(fn), 2);
            changed = false(numel(fn), 1);
            for k = 1:numel(fn)
                v = o.(fn{k});
                if isfield(obj.overrides, fn{k}), v = obj.overrides.(fn{k}); changed(k) = true; end
                d(k, :) = {fn{k}, stedgui.Window.valueText(v)};
            end
            t = obj.ui.set;
            t.Data = d;
            removeStyle(t);
            if any(changed), addStyle(t, uistyle('FontWeight', 'bold'), 'row', find(changed)); end
        end

        function onSettingPick(obj, e)
            if isempty(e.Indices), return; end
            [~, help] = stedgui.defaults(obj.ui.routine.Value);
            nm = obj.ui.set.Data{e.Indices(1), 1};
            obj.ui.setHelp.Text = sprintf('%s: %s', nm, help.(nm));
        end

        function onSettingEdit(obj, e)
            nm = obj.ui.set.Data{e.Indices(1), 1};
            o = stedgui.defaults(obj.ui.routine.Value);
            [v, ok] = stedgui.Window.parseValue(e.NewData, o.(nm));
            if ~ok
                obj.alert(sprintf('%s: "%s" is not a valid value.', nm, e.NewData));
            elseif isequal(v, o.(nm))
                if isfield(obj.overrides, nm), obj.overrides = rmfield(obj.overrides, nm); end
            else
                obj.overrides.(nm) = v;
                obj.log('Setting %s = %s (for every run until reset)', nm, stedgui.Window.valueText(v));
            end
            obj.fillSettings();
        end

        function onSettingsReset(obj)
            obj.overrides = struct();
            obj.fillSettings();
            obj.log('Settings back to the defaults');
        end

        function addLog(obj, line)
            if ~isfield(obj.ui, 'log') || ~isvalid(obj.ui.log), return; end
            v = obj.ui.log.Value;
            if isequal(v, {''}), v = {}; end
            v = [{line}; v(:)];
            if numel(v) > 1000, v = v(1:1000); end
            obj.ui.log.Value = v;
        end
    end

    methods (Static, Access = private)
        function tf = isCameraError(err)
            % the camera itself failed (no frames after two restarts, the
            % camera library's own errors), not "busy" or a bug elsewhere
            tf = (startsWith(err.identifier, 'ThorlabsCamera:') && ~any(strcmp(err.identifier, {'ThorlabsCamera:busy', 'ThorlabsCamera:stream'}))) || ...
                contains(err.message, 'TLCamera') || isa(err, 'NET.NetException');
        end

        function tf = located(q, c)
            tf = ~isempty(q) && (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
        end

        function t = valueText(v)
            if islogical(v), t = ifelse(v, 'true', 'false');
            elseif isempty(v), t = '';
            elseif isnumeric(v), t = num2str(v);
            else, t = char(v);
            end
        end

        function [v, ok] = parseValue(txt, like)
            txt = strtrim(char(txt));
            ok = true;
            if islogical(like)
                switch lower(txt)
                    case {'true', '1', 'yes', 'on'}, v = true;
                    case {'false', '0', 'no', 'off'}, v = false;
                    otherwise, v = like; ok = false;
                end
            elseif isnumeric(like)
                if isempty(txt), v = []; return; end
                v = str2double(txt);
                ok = isfinite(v);
            else
                v = txt;
            end
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function s = firstLine(msg)
s = strtrim(strtok(char(msg), newline));
end
