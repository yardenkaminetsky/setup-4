classdef CameraFeed < handle
    % CameraFeed - the camera picture, live, all the time, in its own window.
    %
    %   f = CameraFeed();                          % opens the camera (first found), or
    %                                              % shares it if it is already open here
    %   f = CameraFeed(cam);                       % a ThorlabsCamera you already have
    %   f = CameraFeed(struct('serial', '26823')); % a ThorlabsCamera config
    %   delete(f)   or close the window            % stops; closes the camera if the feed opened it
    %
    % It takes a frame every period_s. While a script (alignLaser, findSpot,
    % steerMirrorToSpot, ...) uses the same camera, it shows the script's
    % frames instead of taking its own, so it hardly slows the script down.
    % A script that opens the camera itself (ThorlabsCamera()) shares it
    % with the feed (see ThorlabsCamera).
    %
    % Shown: the picture (sqrt scale) cut out around the spot, or the whole
    % sensor; the spot (magenta +) and the sensor centre (green +); a status
    % line (spot position, offset from the centre, brightness per ms of
    % exposure, rms radius, exposure); brightness over the last nHistory
    % frames. Buttons: auto exposure (not while a script uses the camera),
    % pause.
    %
    % PiezoMirrorGui opens one when it starts ("Camera feed" reopens it).

    properties
        nHistory = 300           % frames in the brightness plot
        wholeCamera = false      % true: the whole sensor, false: a cut-out around the spot
    end

    properties (SetAccess = private)
        cam = []                 % ThorlabsCamera
        fig = []
        period_s = 0.25          % between frames (s)
        ownsCam = false          % the feed opened the camera (and closes it at the end)
        nShown = 0               % frames shown so far
        nFromScripts = 0         % of these, frames a script took
        lastSpot = [NaN NaN]     % spot in the last frame shown (NaN: no usable spot)
        lastStatus = ''
    end

    properties (Access = private)
        tmr = []
        axImg; hImg; hNow; hCentre
        axB; hB
        hWhole; hPause; hAuto
        bright = []; frames = []
        lastT = []; ownT = []
        crop = []; halfWidth = 200
        lastImg = []; lastC = [NaN NaN]; lastGood = false
    end

    methods
        function obj = CameraFeed(src, period_s)
            if nargin < 1, src = []; end
            if nargin >= 2 && ~isempty(period_s), obj.period_s = period_s; end
            if isa(src, 'ThorlabsCamera')
                obj.cam = src;
            else
                obj.cam = ThorlabsCamera(src);
                obj.ownsCam = true;
            end
            try
                obj.build();
                obj.tmr = timer('Name', 'CameraFeedTimer', 'ExecutionMode', 'fixedSpacing', ...
                    'Period', obj.period_s, 'BusyMode', 'drop', 'TimerFcn', @(~, ~) obj.tick(), ...
                    'ErrorFcn', @(~, ~) obj.onTimerError());
                start(obj.tmr);
            catch err
                delete(obj);
                rethrow(err);
            end
        end

        function delete(obj)
            obj.stopTimer();
            if obj.isOpen(), delete(obj.fig); end
            if obj.ownsCam && ~isempty(obj.cam) && isvalid(obj.cam), delete(obj.cam); end
        end

        function tf = isOpen(obj)
            tf = ~isempty(obj.fig) && isvalid(obj.fig);
        end

        function tick(obj)
            % One update (the timer calls this): show the newest frame - a
            % script's if it took one in the last second, else one taken now.
            try
                if ~obj.isOpen() || obj.hPause.Value || isempty(obj.cam) || ~isvalid(obj.cam), return; end
                [img, age, t] = obj.cam.lastFrame();
                fromScript = ~isempty(t) && ~isequal(t, obj.ownT) && age < 1;
                if obj.cam.inUse() && ~fromScript, return; end   % a script is taking a frame right now
                if fromScript
                    if isequal(t, obj.lastT), return; end    % already shown
                else
                    img = obj.cam.snap(1);
                    [~, ~, t] = obj.cam.lastFrame();
                    obj.ownT = t;
                end
                obj.lastT = t;
                obj.show(img, fromScript);
            catch err
                obj.setStatus({['camera: ' err.message], ''});
            end
        end
    end

    methods (Access = private)
        function build(obj)
            obj.fig = figure('Name', sprintf('Camera %s - live', obj.cam.serial), 'NumberTitle', 'off', ...
                'Color', 'w', 'Position', [120 120 1050 580], 'Tag', 'CameraFeed', ...
                'CloseRequestFcn', @(~, ~) delete(obj));
            obj.axImg = axes(obj.fig, 'Position', [0.06 0.17 0.55 0.72]);
            obj.hImg = imagesc(obj.axImg, [0 1], [0 1], zeros(2), [0 1]);
            colormap(obj.axImg, gray(256));
            axis(obj.axImg, 'image');
            hold(obj.axImg, 'on');
            w = obj.cam.width; h = obj.cam.height;
            obj.hCentre = plot(obj.axImg, (w + 1) / 2, (h + 1) / 2, '+', 'Color', [0 1 0], ...
                'MarkerSize', 20, 'LineWidth', 1.5);
            obj.hNow = plot(obj.axImg, NaN, NaN, '+', 'Color', [1 0 1], 'MarkerSize', 14, 'LineWidth', 1.5);
            xlabel(obj.axImg, 'camera x [px]');
            ylabel(obj.axImg, 'camera y [px]');
            obj.axB = axes(obj.fig, 'Position', [0.69 0.17 0.29 0.72]);
            obj.hB = plot(obj.axB, NaN, NaN, 'k.-');
            grid(obj.axB, 'on');
            xlabel(obj.axB, 'frame');
            ylabel(obj.axB, 'brightness [counts / ms of exposure]');
            title(obj.axB, 'brightness (falls if the beam is clipped)', 'FontWeight', 'normal');
            obj.hWhole = uicontrol(obj.fig, 'Style', 'checkbox', 'Units', 'normalized', ...
                'Position', [0.01 0.015 0.15 0.05], 'String', 'show whole camera', 'FontSize', 10, ...
                'BackgroundColor', 'w', 'Value', obj.wholeCamera, 'Callback', @(s, ~) obj.onWhole(s));
            obj.hAuto = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.17 0.012 0.13 0.056], 'String', 'auto exposure', 'FontSize', 10, ...
                'Callback', @(~, ~) obj.onAuto());
            obj.hPause = uicontrol(obj.fig, 'Style', 'togglebutton', 'Units', 'normalized', ...
                'Position', [0.31 0.012 0.09 0.056], 'String', 'pause', 'FontSize', 10);
            uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.42 0.015 0.56 0.045], ...
                'String', 'magenta + = spot,  green + = sensor centre', 'FontSize', 10, ...
                'HorizontalAlignment', 'left', 'BackgroundColor', 'w');
            obj.setStatus({'waiting for the first frame', ''});
        end

        function show(obj, img, fromScript)
            [c, q] = ThorlabsCamera.spotCentroid(img, obj.cam.isColor, 2^obj.cam.bitDepth - 1);
            ex = obj.cam.readExposure();
            good = q.ok && all(isfinite(c));
            b = NaN;
            if good, b = q.total / ex; end
            obj.nShown = obj.nShown + 1;
            if fromScript, obj.nFromScripts = obj.nFromScripts + 1; end
            obj.bright(end + 1) = b;
            obj.frames(end + 1) = obj.nShown;
            if numel(obj.bright) > obj.nHistory
                obj.bright = obj.bright(end - obj.nHistory + 1:end);
                obj.frames = obj.frames(end - obj.nHistory + 1:end);
            end
            obj.lastImg = img;
            obj.lastC = c;
            obj.lastGood = good;
            obj.drawImage();
            centre = [(obj.cam.width + 1) / 2, (obj.cam.height + 1) / 2];
            who = '';
            if fromScript, who = '   (frame taken by a script)'; end
            if good
                obj.lastSpot = c;
                set(obj.hNow, 'XData', c(1), 'YData', c(2));
                s = {sprintf('spot (%.1f, %.1f) px,  %+.1f / %+.1f px from the centre', c, c - centre), ...
                    sprintf('brightness %.4g /ms   radius %.1f px   exposure %.3g ms%s', b, q.radius, ex, who)};
            else
                obj.lastSpot = [NaN NaN];
                set(obj.hNow, 'XData', NaN, 'YData', NaN);
                s = {['NO USABLE SPOT: ' q.msg], sprintf('exposure %.3g ms%s', ex, who)};
            end
            obj.setStatus(s);
            set(obj.hB, 'XData', obj.frames, 'YData', obj.bright);
            fin = obj.bright(isfinite(obj.bright));
            if ~isempty(fin), set(obj.axB, 'YLim', [0, 1.1 * max(fin) + eps]); end
            set(obj.axB, 'XLim', [max(0, obj.nShown - obj.nHistory), max(obj.nShown, 10) + 1]);
            drawnow limitrate;
        end

        function drawImage(obj)
            % 2x2 pixels summed (Bayer), background removed, sqrt scale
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
            sub = sub(1:2:end, 1:2:end) + sub(2:2:end, 1:2:end) + sub(1:2:end, 2:2:end) + sub(2:2:end, 2:2:end);
            sub = max(sub - median(sub(:)), 0);
            sub = sqrt(sub / max(max(sub(:)), eps));
            xs = cr(1) + 0.5 + [0, 2 * (size(sub, 2) - 1)];
            ys = cr(3) + 0.5 + [0, 2 * (size(sub, 1) - 1)];
            set(obj.hImg, 'CData', sub, 'XData', xs, 'YData', ys);
            set(obj.axImg, 'XLim', [cr(1) - 0.5, cr(2) + 0.5], 'YLim', [cr(3) - 0.5, cr(4) + 0.5]);
        end

        function setStatus(obj, s)
            s = cellstr(s);
            obj.lastStatus = strjoin(s, '  |  ');
            if obj.isOpen()
                title(obj.axImg, s, 'Interpreter', 'none', 'FontWeight', 'normal', 'FontSize', 10);
            end
        end

        function onWhole(obj, src)
            obj.wholeCamera = logical(src.Value);
            obj.crop = [];
            obj.drawImage();
        end

        function onAuto(obj)
            try
                [~, age, t] = obj.cam.lastFrame();
                if ~isempty(t) && ~isequal(t, obj.ownT) && age < 2
                    obj.setStatus({'auto exposure: not now - a script is using the camera', ''});
                    return
                end
                ms = obj.cam.autoExpose(0.6);
                [~, ~, obj.ownT] = obj.cam.lastFrame();
                obj.setStatus({sprintf('exposure set to %.3g ms', ms), ''});
            catch err
                obj.setStatus({['auto exposure: ' err.message], ''});
            end
        end

        function stopTimer(obj)
            if ~isempty(obj.tmr) && isvalid(obj.tmr)
                try, stop(obj.tmr); catch, end
                try, delete(obj.tmr); catch, end
            end
            obj.tmr = [];
        end

        function onTimerError(obj)
            % the timer stopped after an error: start it again shortly
            try
                t = timer('Name', 'CameraFeedTimerRestart', 'StartDelay', 1, 'TimerFcn', @(t, ~) obj.restartFrom(t));
                start(t);
            catch
            end
        end

        function restartFrom(obj, t)
            try
                if isvalid(obj) && obj.isOpen() && ~isempty(obj.tmr) && isvalid(obj.tmr) && ~strcmp(obj.tmr.Running, 'on')
                    start(obj.tmr);
                end
            catch
            end
            try, delete(t); catch, end
        end
    end
end
