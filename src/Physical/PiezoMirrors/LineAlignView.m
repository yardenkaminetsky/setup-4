classdef LineAlignView < handle
    % LineAlignView - live window for alignStedLine: the plane's xy scan
    % (middle, circle and the scan line), the latest line scan folded at the
    % shadow's centre, the balance against the mirror steps (edges, middle,
    % target), the shadow depth (brightness guard), and in words what is
    % happening.
    %
    %   v = LineAlignView('STED alignment on a bead (line scans)');
    %   v.showXY(img, xv, yv, c, r, lineX, lineY, label)
    %   v.planeStart(name, edge, dimLevel)
    %   v.showLine(pos, p, q, label)
    %   v.points(n, b, depth, kind)       % kind: 0 start, 1 steps +, 2 steps -, 3 to the middle
    %   v.marks(edges, middle, target)
    % Buttons: STOP (stay here) -> v.stopRequested = 'now';
    %          Finish this plane, then stop -> 'finish'.

    properties (SetAccess = private)
        fig = []
        stopRequested = ''
        explainLog = {}
        explanation = {}
    end

    properties
        onStop = []      % called on STOP (e.g. stop the lab scan that is running)
    end

    properties (Access = private)
        axXY; hImg; hMid; hCirc; hLine; hCbar = []
        axP; hProf; hMirr; hXc
        axB; hBs; hBp; hBm; hBg; hEdge = gobjects(0); hMarks = gobjects(0)
        axD; hDs; hDp; hDm; hDg; hDim
    end

    methods
        function obj = LineAlignView(name, axName)
            if nargin < 1 || isempty(name), name = 'STED alignment on a bead (line scans)'; end
            if nargin < 2 || isempty(axName), axName = 'y'; end
            if strcmp(axName, 'x'), sideTxt = 'left'; else, sideTxt = 'lower'; end
            obj.fig = figure('Name', name, 'NumberTitle', 'off', 'Color', 'w', 'Position', [60 40 1250 820], ...
                'CloseRequestFcn', @(f, ~) obj.onClose(f), 'WindowKeyPressFcn', @(~, e) obj.onKey(e));
            holder = uipanel(obj.fig, 'Position', [0 0.28 1 0.72], 'BorderType', 'none', 'BackgroundColor', 'w');
            tl = tiledlayout(holder, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

            obj.axXY = nexttile(tl, 1);
            obj.hImg = imagesc(obj.axXY, [0 1], [0 1], [0 1; 1 0]);
            axis(obj.axXY, 'image'); set(obj.axXY, 'YDir', 'normal'); colormap(obj.axXY, parula(256));
            hold(obj.axXY, 'on');
            obj.hCirc = plot(obj.axXY, NaN, NaN, 'w:', 'LineWidth', 1.2);
            obj.hLine = plot(obj.axXY, NaN, NaN, 'm-', 'LineWidth', 1.5);
            obj.hMid = plot(obj.axXY, NaN, NaN, 'm+', 'MarkerSize', 14, 'LineWidth', 1.5);
            xlabel(obj.axXY, 'x [\mum]'); ylabel(obj.axXY, 'y [\mum]');
            title(obj.axXY, 'waiting for the xy scan', 'FontWeight', 'normal', 'Interpreter', 'none');

            obj.axP = nexttile(tl, 3); hold(obj.axP, 'on'); grid(obj.axP, 'on');
            obj.hProf = plot(obj.axP, NaN, NaN, '-', 'Color', [0.2 0.45 0.8], 'LineWidth', 1.5);
            obj.hMirr = plot(obj.axP, NaN, NaN, '--', 'Color', [0.85 0.33 0.1], 'LineWidth', 1.2);
            obj.hXc = xline(obj.axP, 0, ':', 'Color', [0.4 0.4 0.4], 'Visible', 'off');
            xlabel(obj.axP, sprintf('%s along the line [\\mum]', axName)); ylabel(obj.axP, 'kcps');
            legend(obj.axP, [obj.hProf obj.hMirr], {'line scan', 'the same line mirrored at the shadow''s centre'}, ...
                'Location', 'southoutside', 'Orientation', 'horizontal', 'AutoUpdate', 'off');
            title(obj.axP, 'line scan', 'FontWeight', 'normal', 'Interpreter', 'none');

            cS = [0 0.7 0.3]; cP = [0.15 0.15 0.15]; cM = [0.35 0.45 0.95]; cG = [0.9 0.45 0.15];
            obj.axB = nexttile(tl, 2); hold(obj.axB, 'on'); grid(obj.axB, 'on');
            obj.hBp = plot(obj.axB, NaN, NaN, '.-', 'Color', cP, 'MarkerSize', 14);
            obj.hBm = plot(obj.axB, NaN, NaN, '.-', 'Color', cM, 'MarkerSize', 14);
            obj.hBg = plot(obj.axB, NaN, NaN, 's', 'Color', cG, 'MarkerFaceColor', cG, 'MarkerSize', 7);
            obj.hBs = plot(obj.axB, NaN, NaN, 'd', 'MarkerSize', 9, 'MarkerFaceColor', cS, 'MarkerEdgeColor', 'k');
            yline(obj.axB, 0, '-', 'Color', [0.6 0.6 0.6]);
            ylabel(obj.axB, sprintf('balance  (+ = %s half brighter)', sideTxt));
            xlabel(obj.axB, 'mirror steps from the plane''s start');
            title(obj.axB, 'this plane', 'FontWeight', 'normal', 'Interpreter', 'none');
            legend(obj.axB, [obj.hBs obj.hBp obj.hBm obj.hBg], {'start', 'steps +', 'steps -', 'to the middle'}, ...
                'Location', 'northeast', 'Orientation', 'horizontal', 'AutoUpdate', 'off');

            obj.axD = nexttile(tl, 4); hold(obj.axD, 'on'); grid(obj.axD, 'on');
            obj.hDp = plot(obj.axD, NaN, NaN, '.-', 'Color', cP, 'MarkerSize', 14);
            obj.hDm = plot(obj.axD, NaN, NaN, '.-', 'Color', cM, 'MarkerSize', 14);
            obj.hDg = plot(obj.axD, NaN, NaN, 's', 'Color', cG, 'MarkerFaceColor', cG, 'MarkerSize', 7);
            obj.hDs = plot(obj.axD, NaN, NaN, 'd', 'MarkerSize', 9, 'MarkerFaceColor', cS, 'MarkerEdgeColor', 'k');
            obj.hDim = yline(obj.axD, 0, '--', 'too dim', 'Color', [0.6 0.1 0.1], 'Visible', 'off', ...
                'LabelHorizontalAlignment', 'left');
            ylabel(obj.axD, 'shadow depth [kcps]');
            xlabel(obj.axD, 'mirror steps from the plane''s start');
            title(obj.axD, 'brightness (only a guard)', 'FontWeight', 'normal');

            obj.hExplain = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                'Position', [0.01 0.075 0.77 0.2], 'String', '', 'FontSize', 12, ...
                'HorizontalAlignment', 'left', 'BackgroundColor', [1 0.98 0.88]);
            obj.hStop = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.01 0.012 0.2 0.056], 'String', 'STOP (stay here)   [Esc]', ...
                'FontWeight', 'bold', 'FontSize', 11, 'BackgroundColor', [0.85 0.15 0.15], 'ForegroundColor', 'w', ...
                'Callback', @(~, ~) obj.requestStop('now'));
            obj.hFinish = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.22 0.012 0.22 0.056], 'String', 'Finish this plane, then stop', ...
                'FontSize', 11, 'Callback', @(~, ~) obj.requestStop('finish'));
            obj.hStatus = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                'Position', [0.45 0.012 0.54 0.045], 'String', 'running', 'FontSize', 10, ...
                'HorizontalAlignment', 'left', 'BackgroundColor', 'w');
            % the question's answers (shown only while asking)
            cAsk = {[0.2 0.65 0.3], [0.75 0.9 0.75], [0.95 0.95 0.95], [0.95 0.95 0.95]};
            for k = 1:4
                obj.hAsk(k) = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                    'Position', [0.79 0.228 - 0.051 * (k - 1) 0.19 0.045], 'String', '', 'FontSize', 11, ...
                    'BackgroundColor', cAsk{k}, 'Visible', 'off', 'Callback', @(~, ~) obj.setAnswer(k));
            end
            set(obj.hAsk(1), 'ForegroundColor', 'w', 'FontWeight', 'bold');
            drawnow;
        end

        function k = ask(obj, question, choices)
            % show the question in the status line and up to 3 answer
            % buttons; wait for a click. k = the answer's number, 0 = the
            % window was closed or STOP was pressed.
            obj.answer = 0;
            if ~obj.isOpen(), k = 0; return; end
            for j = 1:numel(obj.hAsk)
                if j <= numel(choices)
                    set(obj.hAsk(j), 'String', choices{j}, 'Visible', 'on', 'Enable', 'on');
                else
                    set(obj.hAsk(j), 'Visible', 'off');
                end
            end
            obj.setStatus(question);
            figure(obj.fig);
            beep;
            while obj.isOpen() && obj.answer == 0 && ~strcmp(obj.stopRequested, 'now')
                pause(0.1);
            end
            if obj.isOpen(), set(obj.hAsk, 'Visible', 'off'); obj.setStatus('running'); end
            k = obj.answer;
        end

        function setAnswer(obj, k)
            obj.answer = k;
        end

        function setAxis(obj, axName)
            % the labels for lines along x or along y
            if ~obj.isOpen(), return; end
            if strcmp(axName, 'x'), sideTxt = 'left'; else, sideTxt = 'lower'; end
            xlabel(obj.axP, sprintf('%s along the line [\\mum]', axName));
            ylabel(obj.axB, sprintf('balance  (+ = %s half brighter)', sideTxt));
        end

        function tf = isOpen(obj)
            tf = ~isempty(obj.fig) && isvalid(obj.fig);
        end

        function showXY(obj, img, xv, yv, c, r, lineX, lineY, label)
            % the plane's xy scan, the middle c = [x y], the circle (radius
            % r) and the line that will be scanned
            if ~obj.isOpen(), return; end
            set(obj.hImg, 'CData', img, 'XData', xv, 'YData', yv);
            set(obj.axXY, 'XLim', [min(xv) max(xv)], 'YLim', [min(yv) max(yv)]);
            if isempty(obj.hCbar), obj.hCbar = colorbar(obj.axXY); ylabel(obj.hCbar, 'kcps'); end
            if all(isfinite(c))
                set(obj.hMid, 'XData', c(1), 'YData', c(2));
                t = linspace(0, 2 * pi, 80);
                if isfinite(r), set(obj.hCirc, 'XData', c(1) + r * cos(t), 'YData', c(2) + r * sin(t)); end
            else
                set([obj.hMid obj.hCirc], 'XData', NaN, 'YData', NaN);
            end
            set(obj.hLine, 'XData', lineX, 'YData', lineY);
            title(obj.axXY, label, 'FontWeight', 'normal', 'Interpreter', 'none');
            drawnow limitrate;
        end

        function planeStart(obj, name, edge, dimLevel)
            if ~obj.isOpen(), return; end
            set([obj.hBs obj.hBp obj.hBm obj.hBg obj.hDs obj.hDp obj.hDm obj.hDg], 'XData', NaN, 'YData', NaN);
            delete(obj.hEdge(isvalid(obj.hEdge))); delete(obj.hMarks(isvalid(obj.hMarks)));
            obj.hEdge = gobjects(0); obj.hMarks = gobjects(0);
            if isfinite(edge)
                obj.hEdge(1) = yline(obj.axB, edge, '--', 'edge', 'Color', [0.5 0.5 0.5], 'LabelHorizontalAlignment', 'left');
                obj.hEdge(2) = yline(obj.axB, -edge, '--', 'edge', 'Color', [0.5 0.5 0.5], 'LabelHorizontalAlignment', 'left');
            end
            if isfinite(dimLevel), obj.hDim.Value = dimLevel; obj.hDim.Visible = 'on'; else, obj.hDim.Visible = 'off'; end
            title(obj.axB, name, 'FontWeight', 'normal', 'Interpreter', 'none');
            set([obj.hProf obj.hMirr], 'XData', NaN, 'YData', NaN);
            drawnow limitrate;
        end

        function showLine(obj, pos, p, q, label)
            % the latest line and the same line mirrored at the shadow's centre
            if ~obj.isOpen(), return; end
            set(obj.hProf, 'XData', pos, 'YData', p);
            if ~isempty(q) && isfinite(q.xc)
                set(obj.hMirr, 'XData', 2 * q.xc - pos, 'YData', p);
                obj.hXc.Value = q.xc; obj.hXc.Visible = 'on';
            else
                set(obj.hMirr, 'XData', NaN, 'YData', NaN); obj.hXc.Visible = 'off';
            end
            set(obj.axP, 'XLim', [min(pos) max(pos)]);
            title(obj.axP, label, 'FontWeight', 'normal', 'Interpreter', 'none');
            drawnow limitrate;
        end

        function points(obj, n, b, depth, kind)
            % the plane's lines: steps from the plane's start n, balance b,
            % shadow depth, kind 0 start / 1 steps + / 2 steps - / 3 to the middle
            if ~obj.isOpen(), return; end
            n = n(:); b = b(:); depth = depth(:); kind = kind(:);
            hb = {obj.hBs, obj.hBp, obj.hBm, obj.hBg}; hd = {obj.hDs, obj.hDp, obj.hDm, obj.hDg};
            for k = 0:3
                ss = kind == k;
                if k == 2                   % pass 2 starts where pass 1 ended: draw them joined
                    j = find(kind == 2, 1);
                    if ~isempty(j) && j > 1, ss(j - 1) = true; end
                end
                set(hb{k + 1}, 'XData', n(ss), 'YData', b(ss));
                set(hd{k + 1}, 'XData', n(ss), 'YData', depth(ss));
            end
            if any(isfinite(n))
                lim = [min(n) max(n)] + [-1 1] * max(5, 0.06 * (max(n) - min(n)));
                set([obj.axB obj.axD], 'XLim', lim);
            end
            drawnow limitrate;
        end

        function marks(obj, edges, middle, target)
            % edges and middle (steps from the plane's start, on the - pass),
            % the balance the mirror is steered to
            if ~obj.isOpen(), return; end
            cA = [0.85 0.33 0.1];
            ee = edges(:)';
            for e = ee(isfinite(ee))
                obj.hMarks(end + 1) = xline(obj.axB, e, ':', 'Color', cA, 'LineWidth', 1.2);
            end
            if isfinite(middle)
                obj.hMarks(end + 1) = xline(obj.axB, middle, '-', 'middle', 'Color', cA, 'LineWidth', 1.5, ...
                    'LabelVerticalAlignment', 'bottom');
            end
            if isfinite(target)
                obj.hMarks(end + 1) = yline(obj.axB, target, '-', 'target', 'Color', cA, 'LineWidth', 1, ...
                    'LabelHorizontalAlignment', 'right');
            end
            drawnow;
        end

        function explain(obj, lines)
            if ischar(lines), lines = {lines}; end
            obj.explanation = lines;
            if ~isempty(lines)
                obj.explainLog{end + 1} = strjoin(lines, ' / ');
                if numel(obj.explainLog) > 5000, obj.explainLog(1:1000) = []; end
            end
            if obj.isOpen(), set(obj.hExplain, 'String', lines); drawnow limitrate; end
        end

        function setStatus(obj, s)
            if obj.isOpen(), set(obj.hStatus, 'String', s); end
        end

        function requestStop(obj, kind)
            % 'now' (stop, stay) or 'finish' (finish this plane). 'now' wins.
            if strcmp(obj.stopRequested, 'now'), return; end
            obj.stopRequested = kind;
            if strcmp(kind, 'now')
                obj.setStatus('STOPPING: the scan stops, mirrors stay where they are');
                if ~isempty(obj.onStop), try, obj.onStop(); catch, end, end
            else
                obj.setStatus('FINISHING: this plane goes to its middle, then it stops');
            end
            if obj.isOpen()
                set(obj.hFinish, 'Enable', 'off');
                if strcmp(kind, 'now'), set(obj.hStop, 'Enable', 'off'); end
            end
            drawnow;
        end

        function done(obj, s)
            obj.setStatus(s);
            if obj.isOpen()
                set([obj.hStop obj.hFinish], 'Enable', 'off');
                set(obj.fig, 'CloseRequestFcn', 'closereq', 'WindowKeyPressFcn', '');
            end
        end

        function snapshot(obj, file)
            % print keeps the axes inside the panel (exportgraphics drops them)
            if obj.isOpen(), print(obj.fig, file, '-dpng', '-r90'); end
        end
    end

    properties (Access = private)
        hExplain; hStop; hFinish; hStatus; hAsk = gobjects(1, 4)
    end

    properties (SetAccess = private)
        answer = 0      % the last answer (button number), 0 = none yet
    end

    methods (Access = private)
        function onKey(obj, e)
            if strcmp(e.Key, 'escape'), obj.requestStop('now'); end
        end

        function onClose(obj, f)
            obj.requestStop('now');      % closing the window = stop
            delete(f);
        end
    end
end
