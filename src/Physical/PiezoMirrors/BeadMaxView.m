classdef BeadMaxView < handle
    % BeadMaxView - live window for maximizeStedBead: the round's xy scan
    % with the bead point, the counts of every reading (one colour per
    % mirror), the counts at the start and the end of each round, and in
    % words what is happening.
    %
    %   v = BeadMaxView('STED: maximise the bead signal');
    %   v.showXY(img, xv, yv, pt, history, label)
    %   v.reading(k, kcps, ste, mirrorNo, axisNo, kept)
    %   v.round(r, mirrorNo, kStart, kEnd)
    % Buttons: STOP (stay here) -> v.stopRequested = 'now';
    %          Finish this round, then stop -> 'finish'.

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
        axXY; hImg; hPt; hHist; hCbar = []
        axK; hK = gobjects(2, 2); hKept
        axR; hR = gobjects(1, 2)
        hExplain; hStop; hFinish; hStatus
        reads = zeros(0, 6); rounds = zeros(0, 4)
    end

    methods
        function obj = BeadMaxView(name)
            if nargin < 1 || isempty(name), name = 'STED: maximise the bead signal'; end
            obj.fig = figure('Name', name, 'NumberTitle', 'off', 'Color', 'w', 'Position', [60 40 1250 820], ...
                'CloseRequestFcn', @(f, ~) obj.onClose(f), 'WindowKeyPressFcn', @(~, e) obj.onKey(e));
            holder = uipanel(obj.fig, 'Position', [0 0.28 1 0.72], 'BorderType', 'none', 'BackgroundColor', 'w');
            tl = tiledlayout(holder, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

            obj.axXY = nexttile(tl, 1, [2 1]);
            obj.hImg = imagesc(obj.axXY, [0 1], [0 1], [0 1; 1 0]);
            axis(obj.axXY, 'image'); set(obj.axXY, 'YDir', 'normal'); colormap(obj.axXY, parula(256));
            hold(obj.axXY, 'on');
            obj.hHist = plot(obj.axXY, NaN, NaN, 'w.-', 'MarkerSize', 12);
            obj.hPt = plot(obj.axXY, NaN, NaN, 'm+', 'MarkerSize', 16, 'LineWidth', 2);
            legend(obj.axXY, [obj.hPt obj.hHist], {'the bead point now', 'the point in earlier rounds'}, ...
                'Location', 'southoutside', 'Orientation', 'horizontal', 'AutoUpdate', 'off', 'Color', [0.92 0.92 0.92]);
            xlabel(obj.axXY, 'x [\mum]'); ylabel(obj.axXY, 'y [\mum]');
            title(obj.axXY, 'waiting for the xy scan', 'FontWeight', 'normal', 'Interpreter', 'none');

            cM = {[0.2 0.45 0.8], [0.9 0.45 0.15]};
            obj.axK = nexttile(tl, 2); hold(obj.axK, 'on'); grid(obj.axK, 'on');
            obj.hKept = plot(obj.axK, NaN, NaN, '-', 'Color', [0.6 0.6 0.6], 'LineWidth', 1);
            for mm = 1:2
                obj.hK(mm, 1) = plot(obj.axK, NaN, NaN, 'o', 'Color', cM{mm}, 'MarkerFaceColor', cM{mm}, 'MarkerSize', 5);
                obj.hK(mm, 2) = plot(obj.axK, NaN, NaN, 's', 'Color', cM{mm}, 'MarkerFaceColor', cM{mm}, 'MarkerSize', 5);
            end
            xlabel(obj.axK, 'reading'); ylabel(obj.axK, 'counts at the bead point [kcps]');
            title(obj.axK, 'every reading (grey line: where the mirrors stayed)', 'FontWeight', 'normal');
            legend(obj.axK, [obj.hK(1, 1) obj.hK(1, 2) obj.hK(2, 1) obj.hK(2, 2)], ...
                {'mirror 1 x', 'mirror 1 y', 'mirror 2 x', 'mirror 2 y'}, 'Location', 'southeast', ...
                'Orientation', 'horizontal', 'AutoUpdate', 'off');

            obj.axR = nexttile(tl, 4); hold(obj.axR, 'on'); grid(obj.axR, 'on');
            obj.hR(1) = plot(obj.axR, NaN, NaN, 'o-', 'Color', [0.5 0.5 0.5], 'MarkerFaceColor', 'w');
            obj.hR(2) = plot(obj.axR, NaN, NaN, 'o-', 'Color', [0 0.6 0.3], 'MarkerFaceColor', [0 0.6 0.3]);
            xlabel(obj.axR, 'round'); ylabel(obj.axR, 'counts [kcps]');
            title(obj.axR, 'each round: at its start and at its end', 'FontWeight', 'normal');
            legend(obj.axR, obj.hR, {'start of the round', 'end of the round'}, 'Location', 'southeast', 'AutoUpdate', 'off');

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

        function showXY(obj, img, xv, yv, pt, hist, label)
            if ~obj.isOpen(), return; end
            set(obj.hImg, 'CData', img, 'XData', xv, 'YData', yv);
            set(obj.axXY, 'XLim', [min(xv) max(xv)], 'YLim', [min(yv) max(yv)]);
            if isempty(obj.hCbar), obj.hCbar = colorbar(obj.axXY); ylabel(obj.hCbar, 'kcps'); end
            set(obj.hPt, 'XData', pt(1), 'YData', pt(2));
            if ~isempty(hist), set(obj.hHist, 'XData', hist(:, 1), 'YData', hist(:, 2)); end
            title(obj.axXY, label, 'FontWeight', 'normal', 'Interpreter', 'none');
            drawnow limitrate;
        end

        function reading(obj, k, kcps, ste, mirrorNo, axisNo, kept) %#ok<INUSL>
            % one reading: number k, counts, mirror 1/2, axis 1 (x) / 2 (y),
            % kept = the mirrors stay there (it was better)
            if ~obj.isOpen(), return; end
            obj.reads(end + 1, :) = [k kcps ste mirrorNo axisNo kept];
            R = obj.reads;
            for mm = 1:2
                for aa = 1:2
                    s = R(:, 4) == mm & R(:, 5) == aa;
                    set(obj.hK(mm, aa), 'XData', R(s, 1), 'YData', R(s, 2));
                end
            end
            s = R(:, 6) == 1;
            set(obj.hKept, 'XData', R(s, 1), 'YData', R(s, 2));
            drawnow limitrate;
        end

        function round(obj, r, mirrorNo, kStart, kEnd) %#ok<INUSL>
            if ~obj.isOpen(), return; end
            j = find(obj.rounds(:, 1) == r, 1);
            if isempty(j), obj.rounds(end + 1, :) = [r mirrorNo kStart kEnd]; else, obj.rounds(j, :) = [r mirrorNo kStart kEnd]; end
            Rr = obj.rounds;
            set(obj.hR(1), 'XData', Rr(:, 1), 'YData', Rr(:, 3));
            set(obj.hR(2), 'XData', Rr(:, 1), 'YData', Rr(:, 4));
            set(obj.axR, 'XLim', [0.5 max(Rr(:, 1)) + 0.5]);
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
                obj.setStatus('STOPPING: mirrors stay where they are');
                if ~isempty(obj.onStop), try, obj.onStop(); catch, end, end
            else
                obj.setStatus('FINISHING: this round ends, then it stops');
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
            if obj.isOpen(), print(obj.fig, file, '-dpng', '-r90'); end
        end
    end

    methods (Access = private)
        function onKey(obj, e)
            if strcmp(e.Key, 'escape'), obj.requestStop('now'); end
        end

        function onClose(obj, f)
            obj.requestStop('now');
            delete(f);
        end
    end
end
