classdef SpotLiveView < handle
    % SpotLiveView - live picture of the beam spot while a mirror routine
    % runs (calibratePiezoMirrors, steerMirrorToSpot). Left: the camera
    % image around the spot (square-root brightness, so dim wings and
    % clipping edges show), the spot's path, its start and the target.
    % Right: the spot's brightness and size after every move. Brightness
    % falling while the spot moves = the beam is being clipped somewhere.
    %
    %   v = SpotLiveView('title');
    %   cam.onSpot = @(img, c, q) v.update(img, c, q);   % every cam.spot() call updates it
    %   v.section('sted2 x');          % new part: path cleared, next spot = its start, brightness 100%
    %   v.label = 'move 3/10 (+500)';  % shown above the image
    %   v.setTarget([x y]);            % green cross
    %
    % Closing the window does not stop the routine, unless it was made with
    % stop buttons:  v = SpotLiveView('title', true)  adds
    %   "STOP (stay here)"  (also Esc, or closing the window): v.stopRequested = 'now'
    %   "Finish now (go to best)":                             v.stopRequested = 'finish'
    % The routine reads v.stopRequested between moves (alignLaser does).
    %
    % Alignment layout (alignStedBeam / checkStedAlignment):
    %   v = SpotLiveView('title', true, struct('sweep', true))
    % Right: analysis A of the current round - brightness and ring symmetry
    % against the spot's position along the scan, with A's fit, edges and
    % middle - instead of brightness / size per measurement. Below: a box
    % that says in words what is happening (v.explain({...})).
    %   v.sweepStart('round 2: sted2 y', 70)    % clear the A panels (edge level 70%)
    %   v.sweepPoints(s, bPct, ring, isPlus)    % the round's frames so far
    %   v.sweepFit(bCurve, ringCurve, middle, edges)

    properties
        label = ''
        halfWidth = 160          % px of camera shown around the spot (full-resolution pixels)
        wholeCamera = false      % true = show the whole sensor (tick box in the window)
    end

    properties (SetAccess = private)
        stopRequested = ''       % '' | 'now' | 'finish' (set by the buttons)
        fig = []
        n = 0                    % measurements shown
        bright = []              % brightness of each measurement, % of its section's first
        radius = []              % spot rms radius of each measurement, px
        explanation = {}         % what the explanation box says now
        explainLog = {}          % the first line of everything it said (newest last)
        sweepN = 0               % points in the A panels now
        sweepLog = {}            % positions drawn, one entry per update ({} = a new round), for checks
        sweepStartShown = [NaN NaN NaN]   % the round's start as drawn: [position, brightness %, ring symmetry]
    end

    properties (Access = private)
        axImg; hImg; hTrail; hNow; hStart; hTarget
        axB; hB; axS; hS
        trail = zeros(0, 2)
        crop = []                % [x1 x2 y1 y2], full-resolution px
        ref = NaN                % brightness at the start of the section
        sectionName = ''
        hStopNow; hFinish; hStatus; hWhole; layout
        hRetry = []              % "Check green again" (greenFixMode)
        retryRequested = false
        lastImg = []; lastC = [NaN NaN]; lastGood = false
        bayer = ''               % colour camera's filter pattern (from the camera): the picture in colour
        sweepMode = false        % alignment layout (A panels + explanation)
        hExplain = []
        hBp; hBm; hBf; hSp; hSm; hSf; hEdgeLvl
        hB0; hS0                 % the round's start point (position 0) in the A panels
        hMarks = gobjects(0)
    end

    methods
        function obj = SpotLiveView(name, withStop, opts)
            if nargin < 1, name = 'Camera'; end
            if nargin < 2, withStop = false; end
            if nargin < 3 || isempty(opts), opts = struct(); end
            obj.sweepMode = isfield(opts, 'sweep') && logical(opts.sweep);
            if obj.sweepMode
                obj.fig = figure('Name', name, 'NumberTitle', 'off', 'Color', 'w', ...
                    'Position', [60 40 1250 820]);
                holder = uipanel(obj.fig, 'Position', [0 0.28 1 0.72], 'BorderType', 'none', 'BackgroundColor', 'w');
                obj.hExplain = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                    'Position', [0.01 0.075 0.98 0.2], 'String', '', 'FontSize', 12, ...
                    'HorizontalAlignment', 'left', 'BackgroundColor', [1 0.98 0.88]);
            else
                obj.fig = figure('Name', name, 'NumberTitle', 'off', 'Color', 'w', ...
                    'Position', [80 80 1100 600]);
                holder = uipanel(obj.fig, 'Position', [0 0.08 1 0.92], 'BorderType', 'none', 'BackgroundColor', 'w');
            end
            obj.hWhole = uicontrol(obj.fig, 'Style', 'checkbox', 'Units', 'normalized', ...
                'Position', [0.01 0.015 0.16 0.05], 'String', 'show whole camera', 'FontSize', 11, ...
                'BackgroundColor', 'w', 'Value', obj.wholeCamera, 'Callback', @(src, ~) obj.onWhole(src));
            if withStop
                obj.hStopNow = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                    'Position', [0.18 0.012 0.2 0.056], 'String', 'STOP (stay here)   [Esc]', ...
                    'FontWeight', 'bold', 'FontSize', 11, 'BackgroundColor', [0.85 0.15 0.15], 'ForegroundColor', 'w', ...
                    'Callback', @(~, ~) obj.requestStop('now'));
                finishTxt = 'Finish now (go to best point)';
                if obj.sweepMode, finishTxt = 'Finish this round, then stop'; end
                obj.hFinish = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                    'Position', [0.39 0.012 0.22 0.056], 'String', finishTxt, ...
                    'FontSize', 11, 'Callback', @(~, ~) obj.requestStop('finish'));
                % in its place while the green laser is being fixed (greenFixMode)
                obj.hRetry = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                    'Position', [0.39 0.012 0.22 0.056], 'String', 'Check green again', ...
                    'FontWeight', 'bold', 'FontSize', 11, 'BackgroundColor', [0.2 0.65 0.3], 'ForegroundColor', 'w', ...
                    'Visible', 'off', 'Callback', @(~, ~) obj.pressRetry());
                obj.hStatus = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                    'Position', [0.62 0.012 0.37 0.045], 'String', 'running', 'FontSize', 10, ...
                    'HorizontalAlignment', 'left', 'BackgroundColor', 'w');
                set(obj.fig, 'WindowKeyPressFcn', @(~, e) obj.onKey(e), ...
                    'CloseRequestFcn', @(f, ~) obj.onClose(f));
            end
            tl = tiledlayout(holder, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');
            obj.layout = tl;
            obj.axImg = nexttile(tl, 1, [2 1]);
            obj.hImg = imagesc(obj.axImg, [0 1], [0 1], zeros(2), [0 1]);
            colormap(obj.axImg, gray(256));
            axis(obj.axImg, 'image');
            hold(obj.axImg, 'on');
            obj.hTrail = plot(obj.axImg, NaN, NaN, '.-', 'Color', [1 0.6 0], 'MarkerSize', 10);
            obj.hStart = plot(obj.axImg, NaN, NaN, 'o', 'Color', [0.2 0.6 1], 'MarkerSize', 12, 'LineWidth', 2);
            obj.hTarget = plot(obj.axImg, NaN, NaN, '+', 'Color', [0 1 0], 'MarkerSize', 20, 'LineWidth', 2);
            obj.hNow = plot(obj.axImg, NaN, NaN, '+', 'Color', [1 0 1], 'MarkerSize', 14, 'LineWidth', 1.5);
            xlabel(obj.axImg, 'camera x [px]');
            ylabel(obj.axImg, 'camera y [px]');
            title(obj.axImg, 'waiting for the first frame', 'Interpreter', 'none', 'FontWeight', 'normal');
            legend(obj.axImg, [obj.hNow obj.hStart obj.hTarget obj.hTrail], {'current spot', 'start', 'target', 'path'}, ...
                'Location', 'southoutside', 'Orientation', 'horizontal', 'TextColor', 'k');

            if obj.sweepMode
                cA = [0.85 0.33 0.1]; cP = [0.15 0.15 0.15]; cM = [0.35 0.45 0.95];
                obj.axB = nexttile(tl, 2); hold(obj.axB, 'on'); grid(obj.axB, 'on');
                obj.hBp = plot(obj.axB, NaN, NaN, '.', 'Color', cP, 'MarkerSize', 13);
                obj.hBm = plot(obj.axB, NaN, NaN, '.', 'Color', cM, 'MarkerSize', 13);
                obj.hBf = plot(obj.axB, NaN, NaN, '-', 'Color', cA, 'LineWidth', 1.5);
                c0 = [0 0.7 0.3];                                  % the round's start
                st0 = {'d', 'MarkerSize', 9, 'MarkerFaceColor', c0, 'MarkerEdgeColor', 'k', 'LineStyle', 'none'};
                obj.hB0 = plot(obj.axB, NaN, NaN, st0{:});
                obj.hEdgeLvl = yline(obj.axB, 70, '--', 'edge', 'Color', [0.5 0.5 0.5], 'LabelHorizontalAlignment', 'left');
                ylabel(obj.axB, '% of the best in this round');
                title(obj.axB, 'A: brightness', 'FontWeight', 'normal');
                legend(obj.axB, [obj.hB0 obj.hBp obj.hBm obj.hBf], {'round start', 'steps +', 'steps -', 'A fit'}, ...
                    'Location', 'southeast', 'Orientation', 'horizontal', 'AutoUpdate', 'off');
                obj.axS = nexttile(tl, 4); hold(obj.axS, 'on'); grid(obj.axS, 'on');
                obj.hSp = plot(obj.axS, NaN, NaN, '.', 'Color', cP, 'MarkerSize', 13);
                obj.hSm = plot(obj.axS, NaN, NaN, '.', 'Color', cM, 'MarkerSize', 13);
                obj.hSf = plot(obj.axS, NaN, NaN, '-', 'Color', cA, 'LineWidth', 1.5);
                obj.hS0 = plot(obj.axS, NaN, NaN, st0{:});
                ylabel(obj.axS, {'ring symmetry', '(1 = rings equally bright all round)'});
                xlabel(obj.axS, 'spot position along the scan [camera px from where the round started]');
                title(obj.axS, 'A: shape - how evenly the light around the core is spread', 'FontWeight', 'normal');
                set(obj.axB, 'YLim', [0 110]);
                set(obj.axS, 'YLim', [0 1.05]);
            else
                obj.axB = nexttile(tl, 2);
                obj.hB = plot(obj.axB, NaN, NaN, 'k.-');
                grid(obj.axB, 'on'); hold(obj.axB, 'on');
                ylabel(obj.axB, '% of section start');
                title(obj.axB, 'brightness (falls if the beam is clipped)', 'FontWeight', 'normal');
                obj.axS = nexttile(tl, 4);
                obj.hS = plot(obj.axS, NaN, NaN, 'b.-');
                grid(obj.axS, 'on'); hold(obj.axS, 'on');
                ylabel(obj.axS, 'rms radius [px]');
                xlabel(obj.axS, 'measurement');
                title(obj.axS, 'spot size', 'FontWeight', 'normal');
            end
            drawnow;
        end

        function explain(obj, lines)
            % Say in words what is happening (alignment layout: the box under
            % the pictures; otherwise the status line).
            if ~obj.isOpen(), return; end
            if ischar(lines), lines = {lines}; end
            obj.explanation = lines;
            if ~isempty(lines)
                obj.explainLog{end + 1} = strjoin(lines, ' / ');
                if numel(obj.explainLog) > 5000, obj.explainLog(1:1000) = []; end
            end
            if ~isempty(obj.hExplain) && isvalid(obj.hExplain)
                set(obj.hExplain, 'String', lines);
            elseif ~isempty(lines)
                obj.setStatus(lines{1});
            end
            drawnow limitrate;
        end

        function sweepStart(obj, name, edgePct)
            % A new round: empty A panels; edgePct = the edge level (% of the best).
            if ~obj.sweepMode || ~obj.isOpen(), return; end
            set([obj.hBp obj.hBm obj.hBf obj.hSp obj.hSm obj.hSf obj.hB0 obj.hS0], 'XData', NaN, 'YData', NaN);
            obj.sweepStartShown = [NaN NaN NaN];
            obj.logSweep({});
            delete(obj.hMarks(isvalid(obj.hMarks)));
            obj.hMarks = gobjects(0);
            if nargin >= 3 && isfinite(edgePct), obj.hEdgeLvl.Value = edgePct; end
            title(obj.axB, sprintf('A: brightness - %s', name), 'FontWeight', 'normal', 'Interpreter', 'none');
            drawnow limitrate;
        end

        function sweepPoints(obj, s, bPct, ring, isPlus)
            % The round's frames: position along the scan, brightness (% of
            % the best), ring symmetry, true = taken while stepping +.
            if ~obj.sweepMode || ~obj.isOpen(), return; end
            s = s(:); bPct = bPct(:); ring = ring(:); isPlus = logical(isPlus(:));
            obj.sweepN = numel(s);
            obj.logSweep(s);
            set(obj.hBp, 'XData', s(isPlus), 'YData', bPct(isPlus));
            set(obj.hBm, 'XData', s(~isPlus), 'YData', bPct(~isPlus));
            r = isfinite(ring);
            set(obj.hSp, 'XData', s(isPlus & r), 'YData', ring(isPlus & r));
            set(obj.hSm, 'XData', s(~isPlus & r), 'YData', ring(~isPlus & r));
            if any(isfinite(s))
                lim = [min(s) max(s)] + [-1 1] * max(1, 0.05 * (max(s) - min(s)));
                set([obj.axB obj.axS], 'XLim', lim);
            end
            set(obj.axB, 'YLim', [0, max([110; bPct(isfinite(bPct)) + 5])]);
            drawnow limitrate;
        end

        function sweepStartPoint(obj, bPct, ring)
            % The round's start (position 0): brightness (% of the best so
            % far) and ring symmetry, in their own colour (green diamond).
            if ~obj.sweepMode || ~obj.isOpen(), return; end
            set(obj.hB0, 'XData', 0, 'YData', bPct);
            if isfinite(ring), set(obj.hS0, 'XData', 0, 'YData', ring); else, set(obj.hS0, 'XData', NaN, 'YData', NaN); end
            obj.sweepStartShown = [0 bPct ring];
            drawnow limitrate;
        end

        function logSweep(obj, s)
            obj.sweepLog{end + 1} = s;
            if numel(obj.sweepLog) > 3000, obj.sweepLog(1:500) = []; end
        end

        function sweepFit(obj, bCurve, ringCurve, middle, edges)
            % A's result: fitted curves ([s y], [] = none), middle and edges (s).
            if ~obj.sweepMode || ~obj.isOpen(), return; end
            if ~isempty(bCurve), set(obj.hBf, 'XData', bCurve(:, 1), 'YData', bCurve(:, 2)); end
            if ~isempty(ringCurve), set(obj.hSf, 'XData', ringCurve(:, 1), 'YData', ringCurve(:, 2)); end
            cA = [0.85 0.33 0.1];
            for a = [obj.axB obj.axS]
                if isfinite(middle)
                    % brightness: label half way up (the legend is at the bottom)
                    vAl = 'bottom';
                    if a == obj.axB, vAl = 'middle'; end
                    obj.hMarks(end + 1) = xline(a, middle, '-', 'middle', 'Color', cA, 'LineWidth', 1.5, ...
                        'LabelVerticalAlignment', vAl);
                end
                ee = edges(:)';
                for e = ee(isfinite(ee))
                    obj.hMarks(end + 1) = xline(a, e, ':', 'Color', cA, 'LineWidth', 1.2);
                end
            end
            drawnow;
        end

        function section(obj, name)
            % Start a new part (e.g. one mirror axis).
            obj.sectionName = name;
            obj.trail = zeros(0, 2);
            obj.ref = NaN;
            obj.label = '';
            if ~obj.isOpen(), return; end
            set(obj.hTarget, 'XData', NaN, 'YData', NaN);
            if obj.n > 0 && ~obj.sweepMode
                xline(obj.axB, obj.n + 0.5, ':', name, 'Interpreter', 'none', 'LabelOrientation', 'horizontal');
                xline(obj.axS, obj.n + 0.5, ':');
            end
        end

        function setTarget(obj, t)
            if obj.isOpen(), set(obj.hTarget, 'XData', t(1), 'YData', t(2)); end
        end

        function update(obj, img, c, q)
            if ~obj.isOpen(), return; end
            obj.n = obj.n + 1;
            good = q.ok && all(isfinite(c));
            tot = q.total;
            if isfield(q, 'exposure_ms') && ~isempty(q.exposure_ms), tot = q.total / q.exposure_ms; end   % per ms: exposure changes do not count
            if isnan(obj.ref) && good, obj.ref = tot; end
            b = 100 * tot / obj.ref;
            obj.bright(end + 1) = b;
            obj.radius(end + 1) = q.radius;
            if good, obj.trail(end + 1, :) = c; end

            obj.lastImg = img;
            obj.lastC = c;
            obj.lastGood = good;
            if isfield(q, 'bayer'), obj.bayer = q.bayer; end
            obj.drawImage();

            if ~isempty(obj.trail)
                set(obj.hTrail, 'XData', obj.trail(:, 1), 'YData', obj.trail(:, 2));
                set(obj.hStart, 'XData', obj.trail(1, 1), 'YData', obj.trail(1, 2));
            else
                set(obj.hTrail, 'XData', NaN, 'YData', NaN);
                set(obj.hStart, 'XData', NaN, 'YData', NaN);
            end
            if good
                set(obj.hNow, 'XData', c(1), 'YData', c(2));
                if obj.sweepMode
                    status = sprintf('spot (%.1f, %.1f) px', c);
                else
                    status = sprintf('spot (%.1f, %.1f) px   brightness %.0f%%   radius %.1f px', c, b, q.radius);
                end
            else
                set(obj.hNow, 'XData', NaN, 'YData', NaN);
                status = ['NO USABLE SPOT: ' q.msg];
            end
            title(obj.axImg, {sprintf('%s   %s', obj.sectionName, obj.label), status}, ...
                'Interpreter', 'none', 'FontWeight', 'normal');
            if obj.sweepMode, drawnow limitrate; return; end
            set(obj.hB, 'XData', 1:obj.n, 'YData', obj.bright);
            set(obj.hS, 'XData', 1:obj.n, 'YData', obj.radius);
            % from zero, so noise looks like noise and a real drop stands out
            bMax = max([110, obj.bright(isfinite(obj.bright)) + 5]);
            rMax = max([1, 1.3 * obj.radius(isfinite(obj.radius))]);
            set(obj.axB, 'YLim', [0 bMax], 'XLim', [0 max(10, obj.n + 1)]);
            set(obj.axS, 'YLim', [0 rMax], 'XLim', [0 max(10, obj.n + 1)]);
            drawnow;
        end

        function tf = isOpen(obj)
            tf = ~isempty(obj.fig) && isvalid(obj.fig);
        end

        function snapshot(obj, file)
            % Save the window's plots (camera image + brightness/size) as an image.
            if obj.isOpen(), exportgraphics(obj.layout, file); end
        end

        function requestStop(obj, kind)
            % kind 'now' (stop, stay) or 'finish' (go to the best point).
            % 'now' wins over 'finish'. Also callable from scripts/tests.
            if strcmp(obj.stopRequested, 'now'), return; end
            obj.stopRequested = kind;
            if strcmp(kind, 'now'), msg = 'STOPPING after the current move; mirrors will stay where they are';
            elseif obj.sweepMode, msg = 'FINISHING: the scan ends here, sted2 goes to its middle, sted1 re-centres, then it stops';
            else, msg = 'FINISHING: going to the best point found so far, then re-centring'; end
            obj.setStatus(msg);
            if obj.isOpen() && ~isempty(obj.hFinish) && isvalid(obj.hFinish)
                set(obj.hFinish, 'Enable', 'off');
                if strcmp(kind, 'now'), set(obj.hStopNow, 'Enable', 'off'); end
            end
            drawnow;
        end

        function greenFixMode(obj, on)
            % While the green laser is being fixed: "Check green again" in
            % place of the Finish button (on), or back (off).
            obj.retryRequested = false;
            if ~obj.isOpen() || isempty(obj.hRetry) || ~isvalid(obj.hRetry), return; end
            if on
                set(obj.hFinish, 'Visible', 'off');
                set(obj.hRetry, 'Visible', 'on', 'Enable', 'on');
            else
                set(obj.hRetry, 'Visible', 'off');
                set(obj.hFinish, 'Visible', 'on');
            end
            drawnow;
        end

        function pressRetry(obj)
            % "Check green again" (the button; also callable from scripts/tests)
            obj.retryRequested = true;
            obj.setStatus('checking the green laser again ...');
        end

        function tf = takeRetry(obj)
            % true once after "Check green again" was pressed
            drawnow;
            tf = obj.retryRequested;
            obj.retryRequested = false;
        end

        function setStatus(obj, s)
            if obj.isOpen() && ~isempty(obj.hStatus) && isvalid(obj.hStatus)
                set(obj.hStatus, 'String', s);
            end
        end

        function done(obj, s)
            % The routine has finished: buttons off, final message.
            obj.setStatus(s);
            if obj.isOpen() && ~isempty(obj.hStopNow) && isvalid(obj.hStopNow)
                set([obj.hStopNow obj.hFinish], 'Enable', 'off');
                set(obj.fig, 'CloseRequestFcn', 'closereq', 'WindowKeyPressFcn', '');
            end
        end
    end

    methods (Access = private)
        function drawImage(obj)
            % The camera picture: a cut-out around the spot (re-centred
            % when the spot nears its edge), or the whole sensor when
            % "show whole camera" is ticked. 2x2 pixels summed, sqrt scale.
            img = obj.lastImg;
            if isempty(img), return; end
            c = obj.lastC;
            [h, w] = size(img);
            if obj.wholeCamera
                cr = [1, 2 * floor(w / 2), 1, 2 * floor(h / 2)];
            else
                hw = 2 * round(obj.halfWidth / 2);
                if obj.lastGood && (isempty(obj.crop) || c(1) < obj.crop(1) + 40 || c(1) > obj.crop(2) - 40 || ...
                        c(2) < obj.crop(3) + 40 || c(2) > obj.crop(4) - 40)
                    x1 = 2 * floor((c(1) - hw) / 2) + 1;
                    y1 = 2 * floor((c(2) - hw) / 2) + 1;
                    x1 = min(max(x1, 1), max(1, w - 2 * hw + 1));
                    y1 = min(max(y1, 1), max(1, h - 2 * hw + 1));
                    obj.crop = [x1, min(w, x1 + 2 * hw - 1), y1, min(h, y1 + 2 * hw - 1)];
                elseif isempty(obj.crop)
                    obj.crop = [1, 2 * floor(w / 2), 1, 2 * floor(h / 2)];
                end
                cr = obj.crop;
            end
            sub = img(cr(3):cr(4), cr(1):cr(2));
            sub = sub(1:2*floor(end/2), 1:2*floor(end/2));
            if numel(obj.bayer) == 4
                % colour camera: each 2x2 block -> one colour pixel (red, the
                % two greens averaged, blue), for showing only; the analysis
                % uses the summed blocks. cr starts on an odd pixel, so the
                % blocks line up with the sensor's colour filter.
                P = {sub(1:2:end, 1:2:end), sub(1:2:end, 2:2:end), sub(2:2:end, 1:2:end), sub(2:2:end, 2:2:end)};
                pat = lower(obj.bayer);
                rgb = cat(3, P{pat == 'r'}, (P{find(pat == 'g', 1)} + P{find(pat == 'g', 1, 'last')}) / 2, P{pat == 'b'});
                for k = 1:3
                    ch = rgb(:, :, k);
                    rgb(:, :, k) = max(ch - median(ch(:)), 0);
                end
                sub = sqrt(min(rgb / max(max(rgb(:)), eps), 1));    % one scale for all three: true colour ratios
            else
                sub = sub(1:2:end, 1:2:end) + sub(2:2:end, 1:2:end) + sub(1:2:end, 2:2:end) + sub(2:2:end, 2:2:end);
                sub = max(sub - median(sub(:)), 0);
                sub = sqrt(sub / max(max(sub(:)), eps));
            end
            xs = cr(1) + 0.5 + [0, 2 * (size(sub, 2) - 1)];
            ys = cr(3) + 0.5 + [0, 2 * (size(sub, 1) - 1)];
            set(obj.hImg, 'CData', sub, 'XData', xs, 'YData', ys);
            set(obj.axImg, 'XLim', [cr(1) - 0.5, cr(2) + 0.5], 'YLim', [cr(3) - 0.5, cr(4) + 0.5]);
        end

        function onWhole(obj, src)
            obj.wholeCamera = logical(get(src, 'Value'));
            if obj.isOpen(), obj.drawImage(); drawnow; end
        end

        function onKey(obj, e)
            if strcmp(e.Key, 'escape'), obj.requestStop('now'); end
        end

        function onClose(obj, f)
            obj.requestStop('now');          % closing the window = stop
            delete(f);
        end
    end
end
