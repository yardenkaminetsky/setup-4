classdef BeadAlignView < handle
    % BeadAlignView - live window for alignStedBead: the latest xy scan of
    % the bead (with its centre and the mirror line), the round's
    % asymmetry against the pattern's position (edges, middle, start), the
    % history per z plane, and in words what is happening.
    %
    %   v = BeadAlignView('STED alignment on a bead');
    %   v.showScan(img, xv, yv, q, 'plane A, z = 4959.0 um')
    %   v.roundStart('round 1: plane A, sted2 x', edgeLevel)
    %   v.points(s, A, isPlus);  v.fit(edges, middle, level);
    %   v.history(round, plane, A);  v.explain({'line 1', 'line 2'});
    % Buttons: STOP (stay here) -> v.stopRequested = 'now';
    %          Finish this round, then stop -> 'finish'.

    properties (SetAccess = private)
        fig = []
        stopRequested = ''
        explainLog = {}
        explanation = {}
        nPoints = 0
    end

    properties
        onStop = []      % called on STOP (e.g. stop the lab scan that is running)
    end

    properties (Access = private)
        axImg; hImg; hCentre; hLine; hCirc; hStartBead; hCbar = []
        axS; hPlus; hMinus; hStart; hFit; hLevel; hMarks = gobjects(0)
        axH; hHA; hHB
        hExplain; hStop; hFinish; hStatus
        histA = zeros(0, 2); histB = zeros(0, 2)
    end

    methods
        function obj = BeadAlignView(name)
            if nargin < 1, name = 'STED alignment on a bead'; end
            obj.fig = figure('Name', name, 'NumberTitle', 'off', 'Color', 'w', 'Position', [60 40 1250 820], ...
                'CloseRequestFcn', @(f, ~) obj.onClose(f), 'WindowKeyPressFcn', @(~, e) obj.onKey(e));
            holder = uipanel(obj.fig, 'Position', [0 0.28 1 0.72], 'BorderType', 'none', 'BackgroundColor', 'w');
            tl = tiledlayout(holder, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');
            obj.axImg = nexttile(tl, 1, [2 1]);
            obj.hImg = imagesc(obj.axImg, [0 1], [0 1], [0 1; 1 0]);
            axis(obj.axImg, 'image'); set(obj.axImg, 'YDir', 'normal'); colormap(obj.axImg, parula(256));
            hold(obj.axImg, 'on');
            obj.hLine = plot(obj.axImg, NaN, NaN, 'w--', 'LineWidth', 1.2);
            obj.hCirc = plot(obj.axImg, NaN, NaN, 'w:', 'LineWidth', 1);
            obj.hCentre = plot(obj.axImg, NaN, NaN, 'm+', 'MarkerSize', 14, 'LineWidth', 1.5);
            obj.hStartBead = plot(obj.axImg, NaN, NaN, 'wx', 'MarkerSize', 12, 'LineWidth', 2);
            legend(obj.axImg, [obj.hCentre obj.hStartBead], {'pattern centre now', 'bead at the start of the run'}, ...
                'Location', 'southoutside', 'Orientation', 'horizontal', 'AutoUpdate', 'off', 'Color', [0.92 0.92 0.92]);
            xlabel(obj.axImg, 'x [\mum]'); ylabel(obj.axImg, 'y [\mum]');
            title(obj.axImg, 'waiting for the first scan', 'FontWeight', 'normal', 'Interpreter', 'none');

            cP = [0.15 0.15 0.15]; cM = [0.35 0.45 0.95]; c0 = [0 0.7 0.3];
            obj.axS = nexttile(tl, 2); hold(obj.axS, 'on'); grid(obj.axS, 'on');
            obj.hPlus = plot(obj.axS, NaN, NaN, '.', 'Color', cP, 'MarkerSize', 14);
            obj.hMinus = plot(obj.axS, NaN, NaN, '.', 'Color', cM, 'MarkerSize', 14);
            obj.hStart = plot(obj.axS, NaN, NaN, 'd', 'MarkerSize', 9, 'MarkerFaceColor', c0, 'MarkerEdgeColor', 'k', 'LineStyle', 'none');
            obj.hFit = plot(obj.axS, NaN, NaN, '-', 'Color', [0.85 0.33 0.1], 'LineWidth', 1.2);
            obj.hLevel = yline(obj.axS, 0, '--', 'edge', 'Color', [0.5 0.5 0.5], 'LabelHorizontalAlignment', 'left', ...
                'Visible', 'off');
            ylabel(obj.axS, 'asymmetry (0 = symmetric)');
            xlabel(obj.axS, 'pattern position along its motion [\mum from the round''s start]');
            title(obj.axS, 'this round', 'FontWeight', 'normal', 'Interpreter', 'none');
            legend(obj.axS, [obj.hStart obj.hPlus obj.hMinus], {'round start', 'steps +', 'steps -'}, ...
                'Location', 'northeast', 'Orientation', 'horizontal', 'AutoUpdate', 'off');

            obj.axH = nexttile(tl, 4); hold(obj.axH, 'on'); grid(obj.axH, 'on');
            obj.hHA = plot(obj.axH, NaN, NaN, 's-', 'Color', [0.2 0.45 0.8], 'MarkerFaceColor', [0.2 0.45 0.8], 'LineWidth', 1.2);
            obj.hHB = plot(obj.axH, NaN, NaN, 'o-', 'Color', [0.9 0.45 0.15], 'MarkerFaceColor', [0.9 0.45 0.15], 'LineWidth', 1.2);
            xlabel(obj.axH, 'round'); ylabel(obj.axH, 'asymmetry at the start of the round');
            title(obj.axH, 'history per z plane', 'FontWeight', 'normal');
            legend(obj.axH, [obj.hHA obj.hHB], {'plane A', 'plane B'}, 'Location', 'northeast', 'AutoUpdate', 'off');

            obj.hExplain = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                'Position', [0.01 0.075 0.98 0.2], 'String', '', 'FontSize', 12, ...
                'HorizontalAlignment', 'left', 'BackgroundColor', [1 0.98 0.88]);
            obj.hStop = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.01 0.012 0.2 0.056], 'String', 'STOP (stay here)   [Esc]', ...
                'FontWeight', 'bold', 'FontSize', 11, 'BackgroundColor', [0.85 0.15 0.15], 'ForegroundColor', 'w', ...
                'Callback', @(~, ~) obj.requestStop('now'));
            obj.hFinish = uicontrol(obj.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.22 0.012 0.22 0.056], 'String', 'Finish this round, then stop', ...
                'FontSize', 11, 'Callback', @(~, ~) obj.requestStop('finish'));
            obj.hStatus = uicontrol(obj.fig, 'Style', 'text', 'Units', 'normalized', ...
                'Position', [0.45 0.012 0.54 0.045], 'String', 'running', 'FontSize', 10, ...
                'HorizontalAlignment', 'left', 'BackgroundColor', 'w');
            drawnow;
        end

        function tf = isOpen(obj)
            tf = ~isempty(obj.fig) && isvalid(obj.fig);
        end

        function showScan(obj, img, xv, yv, q, label)
            % the latest scan, its pattern centre, the mirror line and the disc used
            if ~obj.isOpen(), return; end
            set(obj.hImg, 'CData', img, 'XData', xv, 'YData', yv);
            set(obj.axImg, 'XLim', [min(xv) max(xv)], 'YLim', [min(yv) max(yv)]);
            if isempty(obj.hCbar), obj.hCbar = colorbar(obj.axImg); ylabel(obj.hCbar, 'kcps'); end
            if ~isempty(q) && isfinite(q.xc)
                set(obj.hCentre, 'XData', q.xc, 'YData', q.yc);
                set(obj.hLine, 'XData', [q.xc q.xc], 'YData', [min(yv) max(yv)]);
                t = linspace(0, 2 * pi, 60);
                set(obj.hCirc, 'XData', q.xc + q.rSym * cos(t), 'YData', q.yc + q.rSym * sin(t));
            end
            if nargin >= 6, title(obj.axImg, label, 'FontWeight', 'normal', 'Interpreter', 'none'); end
            drawnow limitrate;
        end

        function roundStart(obj, name)
            if ~obj.isOpen(), return; end
            set([obj.hPlus obj.hMinus obj.hStart obj.hFit], 'XData', NaN, 'YData', NaN);
            obj.hLevel.Visible = 'off';
            delete(obj.hMarks(isvalid(obj.hMarks)));
            obj.hMarks = gobjects(0);
            obj.nPoints = 0;
            title(obj.axS, name, 'FontWeight', 'normal', 'Interpreter', 'none');
            drawnow limitrate;
        end

        function points(obj, s, A, isPlus, isStart)
            % the round's scans: position s, asymmetry A, true = stepping +
            if ~obj.isOpen(), return; end
            s = s(:); A = A(:); isPlus = logical(isPlus(:)); isStart = logical(isStart(:));
            obj.nPoints = numel(s);
            set(obj.hPlus, 'XData', s(isPlus & ~isStart), 'YData', A(isPlus & ~isStart));
            set(obj.hMinus, 'XData', s(~isPlus & ~isStart), 'YData', A(~isPlus & ~isStart));
            set(obj.hStart, 'XData', s(isStart), 'YData', A(isStart));
            if any(isfinite(s))
                lim = [min(s) max(s)] + [-1 1] * max(0.05, 0.08 * (max(s) - min(s)));
                set(obj.axS, 'XLim', lim);
            end
            drawnow limitrate;
        end

        function fit(obj, edges, middle, level, curve)
            % edges and middle (positions), the edge level, optional curve [s A]
            if ~obj.isOpen(), return; end
            cA = [0.85 0.33 0.1];
            if nargin >= 5 && ~isempty(curve), set(obj.hFit, 'XData', curve(:, 1), 'YData', curve(:, 2)); end
            if isfinite(level), obj.hLevel.Value = level; obj.hLevel.Visible = 'on'; end
            ee = edges(:)';
            for e = ee(isfinite(ee))
                obj.hMarks(end + 1) = xline(obj.axS, e, ':', 'Color', cA, 'LineWidth', 1.2);
            end
            if isfinite(middle)
                obj.hMarks(end + 1) = xline(obj.axS, middle, '-', 'middle', 'Color', cA, 'LineWidth', 1.5, ...
                    'LabelVerticalAlignment', 'middle');
            end
            drawnow;
        end

        function history(obj, round, plane, A)
            if ~obj.isOpen(), return; end
            if plane == 1
                obj.histA(end + 1, :) = [round A];
                set(obj.hHA, 'XData', obj.histA(:, 1), 'YData', obj.histA(:, 2));
            else
                obj.histB(end + 1, :) = [round A];
                set(obj.hHB, 'XData', obj.histB(:, 1), 'YData', obj.histB(:, 2));
            end
            drawnow limitrate;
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
            % 'now' (stop, stay) or 'finish' (finish this round). 'now' wins.
            if strcmp(obj.stopRequested, 'now'), return; end
            obj.stopRequested = kind;
            if strcmp(kind, 'now')
                obj.setStatus('STOPPING: the scan stops, mirrors stay where they are');
                if ~isempty(obj.onStop), try, obj.onStop(); catch, end, end
            else
                obj.setStatus('FINISHING: this round goes to its middle, then it stops');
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

        function markStart(obj, x, y)
            % where the bead pattern was at the start of the run (stays on
            % every scan, so a drift or a jump to another bead shows)
            if ~obj.isOpen(), return; end
            set(obj.hStartBead, 'XData', x, 'YData', y);
            drawnow limitrate;
        end

        function snapshot(obj, file)
            % print keeps the axes inside the panel and the text box
            % (exportgraphics left them out: blank pictures)
            if obj.isOpen(), print(obj.fig, file, '-dpng', '-r90'); end
        end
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
