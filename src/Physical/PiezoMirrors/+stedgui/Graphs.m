classdef Graphs < handle
    % stedgui.Graphs - the graphs of the STED alignment window.
    %
    %   top     the brightness along the current sweep (big), with the fit,
    %           the two edges, the middle ("go here") and faded curves of the
    %           earlier rounds on the same axis
    %   below   ring evenness along the same sweep (small, same x)
    %   bottom  progress: where the spot landed (camera px from the target)
    %           each time the far mirror went to a middle, and how far the
    %           middle was in each round (brightness steps: the brightness
    %           after each move)
    %
    % Colour = the axis of the round, the same in every graph: x blue, y
    % orange. Hollow = the pass to the first edge / went back / undone;
    % filled = the pass across / kept.

    properties (Constant)
        COL_X = [0.145 0.490 0.878]     % #257de0
        COL_Y = [0.957 0.447 0.188]     % #f47230
        INK = [0.098 0.098 0.098]       % #191919
        INK2 = [0.400 0.400 0.400]      % #666666
        GRID = [0.906 0.906 0.906]      % #e7e7e7
        GO = [0.000 0.541 0.090]        % #008a17
        BAND = [0.890 0.949 0.898]
        WALK = [0.86 0.43 0.04]         % a walk (far and near together), as its chip in the status bar
    end

    properties (SetAccess = private)
        axSweep; axRing; axSym; axLand; axProg
    end

    properties (Access = private)
        h = struct()
        stat                            % uilabel above the graphs
        routine = 'align'
        o
        ghosts = struct('x', {{}}, 'y', {{}})
        curAxis = 'x'
        landings = zeros(0, 5)          % n, axis (1 x / 2 y), dx, dy, kept
        rounds = zeros(0, 4)            % round, axis, value, done
        steps = zeros(0, 4)             % n, axis, % of start, kept
        light0 = NaN
        lastFit = []
        walkRounds = zeros(1, 0)        % where the walks are marked in the progress graph (round + 0.5)
        sym = zeros(0, 3)               % ring evenness after each sweep: round, axis (1 x / 2 y; 0 = the start), evenness
    end

    methods
        function obj = Graphs(parent)
            g = uigridlayout(parent, [4 2], 'RowHeight', {24, '1.45x', '0.8x', '1.15x'}, ...
                'ColumnWidth', {'1x', '1x'}, 'Padding', [4 2 4 2], 'RowSpacing', 4, 'ColumnSpacing', 8, ...
                'BackgroundColor', [1 1 1]);
            obj.stat = uilabel(g, 'Text', '', 'FontSize', 13, 'FontColor', obj.INK);
            obj.stat.Layout.Row = 1; obj.stat.Layout.Column = [1 2];
            obj.axSweep = obj.newAxes(g, 2, [1 2]);
            obj.axRing = obj.newAxes(g, 3, 1);
            obj.axSym = obj.newAxes(g, 3, 2);
            obj.axLand = obj.newAxes(g, 4, 1);
            obj.axProg = obj.newAxes(g, 4, 2);
            obj.buildSweep();
            obj.buildLand();
            obj.buildProg();
            obj.buildSym();
            obj.reset('align', stedgui.defaults('align'));
        end

        function reset(obj, routine, o)
            % a new run: everything empty
            obj.routine = routine; obj.o = o;
            obj.ghosts = struct('x', {{}}, 'y', {{}});
            obj.landings = zeros(0, 5); obj.rounds = zeros(0, 4); obj.steps = zeros(0, 4);
            obj.light0 = NaN; obj.lastFit = [];
            delete(obj.h.walkMarks(isgraphics(obj.h.walkMarks)));
            obj.h.walkMarks = gobjects(0); obj.walkRounds = zeros(1, 0);
            obj.sym = zeros(0, 3);
            obj.drawSym();
            obj.clearSweep();
            obj.sweepLabels();
            title(obj.axSweep, 'Brightness along the sweep', 'FontWeight', 'normal', 'Color', obj.INK);
            obj.drawLand();
            obj.drawProg();
            obj.stat.Text = '';
        end

        function roundStart(obj, info)
            % info: kind, round, axis, far, edgePct
            if ~isempty(obj.lastFit)                    % the last round's fit becomes a ghost
                a = obj.lastFit.axis;
                obj.ghosts.(a){end + 1} = obj.lastFit.curve;
                if numel(obj.ghosts.(a)) > 3, obj.ghosts.(a) = obj.ghosts.(a)(end - 2:end); end
                obj.lastFit = [];
            end
            obj.curAxis = info.axis;
            obj.clearSweep();
            obj.sweepLabels();
            word = struct('align', 'Round', 'check', 'Check', 'curve', 'Which side is brighter', 'record', 'Recording test');
            title(obj.axSweep, sprintf('%s %d  ·  %s %s  ·  brightness along the %s', word.(info.kind), ...
                info.round, info.far, info.axis, ifelse(strcmp(info.kind, 'record'), 'move', 'sweep')), ...
                'FontWeight', 'normal', 'Color', obj.INK);
            col = obj.axisColour(info.axis);
            set(obj.h.p1, 'MarkerEdgeColor', col);
            set(obj.h.p2, 'MarkerFaceColor', col);
            set([obj.h.l1 obj.h.l2], 'Color', obj.tint(col, 0.55));
            set([obj.h.r1], 'MarkerEdgeColor', col);
            set([obj.h.r2], 'MarkerFaceColor', col);
            set([obj.h.rl1 obj.h.rl2], 'Color', obj.tint(col, 0.55));
            if isfinite(info.edgePct)
                obj.h.level.Value = info.edgePct;
                obj.h.level.Label = sprintf('edge: %.0f%% of the best', info.edgePct);
                obj.h.level.Visible = 'on';
            else
                obj.h.level.Visible = 'off';                % the recording test looks for no edge
            end
            G = obj.ghosts.(info.axis);
            for k = 1:numel(obj.h.ghost)
                if k <= numel(G)
                    set(obj.h.ghost(k), 'XData', G{k}(:, 1), 'YData', G{k}(:, 2), 'Color', obj.tint(col, 0.72 - 0.12 * (k - 1 + 3 - numel(G))), 'Visible', 'on');
                else
                    set(obj.h.ghost(k), 'XData', NaN, 'YData', NaN, 'Visible', 'off');
                end
            end
            obj.h.ghostLeg.Visible = ifelse(isempty(G), 'off', 'on');
            set(obj.h.ghostLeg, 'Color', obj.tint(col, 0.6));
        end

        function points(obj, P)
            % P: s, bPct, ring, pass, startPct, startRing
            for p = 1:2
                k = P.pass == p;
                [~, ord] = sort(find(k));
                s = P.s(k); b = P.bPct(k); r = P.ring(k);
                s = s(ord); b = b(ord); r = r(ord);
                set(obj.h.(sprintf('p%d', p)), 'XData', s, 'YData', b);
                set(obj.h.(sprintf('l%d', p)), 'XData', s, 'YData', b);
                set(obj.h.(sprintf('r%d', p)), 'XData', s, 'YData', r);
                set(obj.h.(sprintf('rl%d', p)), 'XData', s, 'YData', r);
            end
            if ~isempty(P.s)
                set(obj.h.now, 'XData', P.s(end), 'YData', P.bPct(end));
                set(obj.h.nowR, 'XData', P.s(end), 'YData', P.ring(end));
            end
            set(obj.h.start, 'XData', 0, 'YData', P.startPct);
            set(obj.h.startR, 'XData', 0, 'YData', P.startRing);
            obj.h.zero.Visible = 'on';
            obj.fitLimits();
        end

        function fit(obj, F)
            % F: curve [s %], edges, middle, sigma, offFrac, offsetSteps, levelPct, msg, axis
            set(obj.h.now, 'XData', NaN, 'YData', NaN);
            set(obj.h.nowR, 'XData', NaN, 'YData', NaN);
            if ~isempty(F.curve)
                set(obj.h.fit, 'XData', F.curve(:, 1), 'YData', F.curve(:, 2), 'Visible', 'on');
                obj.lastFit = struct('axis', F.axis, 'curve', F.curve);
            end
            if all(isfinite(F.edges))
                yl = [-1000 1000];
                set(obj.h.band, 'XData', F.edges([1 2 2 1]), 'YData', yl([1 1 2 2]), 'Visible', 'on');
                obj.h.level.Value = F.levelPct;
                obj.h.level.Label = sprintf('edges: %.0f%% of the top of the fit', F.levelPct);
            end
            if isfinite(F.middle)
                obj.h.mid.Value = F.middle;
                if isfinite(F.offsetSteps)
                    stepTxt = sprintf(' ≈ %+d steps', F.offsetSteps);
                else
                    stepTxt = '';
                end
                if strcmp(F.kind, 'align'), what = 'go here'; else, what = 'middle'; end
                obj.h.mid.Label = sprintf('%s: %+.1f px%s (%.0f%% of the width)', what, F.middle, stepTxt, 100 * F.offFrac);
                obj.h.mid.Visible = 'on';
            else
                obj.h.mid.Visible = 'off';
                title(obj.axSweep, sprintf('%s  ·  no middle: %s', obj.axSweep.Title.String, F.msg), 'FontWeight', 'normal');
            end
            obj.fitLimits();
        end

        function landed(obj, L)
            % L: kind ('middle' / 'step'), n, axis, spot, target, kept, b
            if ~L.ok || ~all(isfinite(L.spot)), return; end
            d = L.spot - L.target;
            obj.landings(end + 1, :) = [L.n, 1 + strcmp(L.axis, 'y'), d, L.kept];
            obj.drawLand();
        end

        function roundEnd(obj, R)
            if ~isfinite(obj.light0) && isfinite(R.lightBefore.b), obj.light0 = R.lightBefore.b; end
            if ismember(R.mode, {'align', 'check'}) && R.round > 0
                if ~isempty(obj.o.donePx)
                    v = R.offFrac * R.width;
                else
                    v = 100 * R.offFrac;
                end
                obj.rounds(end + 1, :) = [R.round, 1 + strcmp(R.axis, 'y'), v, R.done];   % (x and y of one round above the same number)
                obj.drawProg();
                if isempty(obj.sym) && isfinite(R.lightBefore.ring)
                    obj.sym(end + 1, :) = [0, 0, R.lightBefore.ring];      % (before the first sweep)
                end
                if isfinite(R.lightAfter.ring)
                    obj.sym(end + 1, :) = [R.round, 1 + strcmp(R.axis, 'y'), R.lightAfter.ring];
                end
                obj.drawSym();
            end
            if strcmp(R.mode, 'record')
                obj.statLine(R.lightAfter.b, sprintf('recording test: %s done', R.axis), R.mode);
            else
                obj.statLine(R.lightAfter.b, sprintf('round %d of at most %d', R.round, obj.o.maxRounds), R.mode);
            end
        end

        function recorded(obj, S)
            % recording test: bottom left the spot's path (camera px from
            % where it started), bottom right the far mirror's counter at each
            % picture against the time in the move (dots = pictures; hollow =
            % out, filled = back)
            ax = obj.axLand;
            delete(obj.h.landTxt(isgraphics(obj.h.landTxt)));
            obj.h.landTxt = gobjects(0);
            title(ax, sprintf('The spot''s path during the test (%s %s)', S.far, S.axis), 'FontWeight', 'normal');
            set([obj.h.landXk obj.h.landYk obj.h.landXb obj.h.landYb], 'XData', NaN, 'YData', NaN);
            P = S.dxy(S.ok, :);
            if isempty(P), P = [0 0]; end
            set(obj.h.landPath, 'XData', P(:, 1), 'YData', P(:, 2));
            set(obj.h.landLast, 'XData', P(end, 1), 'YData', P(end, 2));
            m = max([4; abs(P(:))]) * 1.15;
            set(ax, 'XLim', [-m m], 'YLim', [-m m]);
            ax = obj.axProg;
            title(ax, 'The far mirror''s counter at each picture', 'FontWeight', 'normal');
            xlabel(ax, 's since the move started'); ylabel(ax, 'steps from the start');
            ax.XTickMode = 'auto';
            obj.h.progRef.Value = 0; obj.h.progRef.Label = 'start'; obj.h.progRef.Color = obj.INK2;
            set(obj.h.progLine, 'XData', NaN, 'YData', NaN);
            isY = strcmp(S.axis, 'y');
            hOut = ifelse(isY, obj.h.progYb, obj.h.progXb); hBack = ifelse(isY, obj.h.progY, obj.h.progX);
            for p = 1:2
                k = S.passOf == p;
                hh = ifelse(p == 1, hOut, hBack);
                if ~any(k), set(hh, 'XData', NaN, 'YData', NaN); continue; end
                t = S.t(k) - min(S.t(k));
                set(hh, 'XData', t, 'YData', S.cnt(k), 'LineStyle', 'none');
            end
            allT = []; allC = [];
            for hh = [obj.h.progX obj.h.progY obj.h.progXb obj.h.progYb]
                allT = [allT, hh.XData(:)']; allC = [allC, hh.YData(:)']; %#ok<AGROW>
            end
            if any(isfinite(allT))
                xlim(ax, [0, max(allT(isfinite(allT))) * 1.05 + 0.05]);
                c = allC(isfinite(allC));
                pad = max(10, 0.08 * (max(c) - min(c)));
                ylim(ax, [min([c 0]) - pad, max([c 0]) + pad]);
            end
            obj.statLine(obj.light0, sprintf('recording test: %.0f steps between pictures', S.stepsPerPicture), 'record');
        end

        function stepDone(obj, S)
            % brightness steps: one move done
            obj.light0 = S.lightStart;
            obj.steps(end + 1, :) = [S.n, 1 + strcmp(S.axis, 'y'), 100 * S.light / S.lightStart, S.kept];
            obj.drawProg();
            obj.statLine(S.light, sprintf('pass %d, move %d', S.pass, S.n), 'steps');
        end

        function walkStart(obj, info)
            % a walk (far and near of one axis together): the big graph shows
            % the brightness after each move against the far steps walked
            % info: axis, far, near, round
            obj.clearSweep();
            title(obj.axSweep, sprintf('WALK %s  ·  %s and %s together  ·  brightness after each move', ...
                info.axis, info.far, info.near), 'FontWeight', 'bold', 'Color', obj.WALK);
            xlabel(obj.axSweep, sprintf('%s %s steps walked', info.far, info.axis));
            ylabel(obj.axSweep, 'brightness (% of the walk''s start)');
            set(obj.h.p2, 'MarkerFaceColor', obj.WALK);
            set(obj.h.l2, 'Color', obj.tint(obj.WALK, 0.4));
            obj.h.level.Value = 100; obj.h.level.Label = 'start of the walk'; obj.h.level.Visible = 'on';
            set(obj.h.start, 'XData', 0, 'YData', 100);
            obj.fitLimits();
        end

        function walkPoints(obj, W)
            % W: steps, bPct (after each move), best (index, 0 = the start), n, axis, b
            set(obj.h.p2, 'XData', W.steps, 'YData', W.bPct);
            set(obj.h.l2, 'XData', [0; W.steps(:)], 'YData', [100; W.bPct(:)]);
            if ~isempty(W.steps), set(obj.h.now, 'XData', W.steps(end), 'YData', W.bPct(end)); end
            if W.best > 0
                obj.h.mid.Value = W.steps(W.best);
                obj.h.mid.Label = sprintf('brightest: %+.1f%%', W.bPct(W.best) - 100);
                obj.h.mid.Visible = 'on';
            end
            obj.fitLimits();
            obj.statLine(W.b, sprintf('walk %s, move %d', W.axis, W.n), 'walk');
        end

        function walkEnd(obj, W)
            % W: round, axis, gainPct: an orange mark in the progress graph
            % between this round and the next
            col = obj.WALK;
            for ax = [obj.axProg obj.axSym]
                obj.h.walkMarks(end + 1) = xline(ax, W.round + 0.5, '-', sprintf('walk %s %+.1f%%', W.axis, W.gainPct), ...
                    'Color', col, 'LineWidth', 2, 'FontSize', 10, 'LabelVerticalAlignment', 'top', ...
                    'LabelOrientation', 'aligned', 'HandleVisibility', 'off');
            end
            obj.walkRounds(end + 1) = W.round + 0.5;
            set(obj.h.now, 'XData', NaN, 'YData', NaN);
            obj.drawProg();
            obj.drawSym();
        end
    end

    % =====================================================================
    methods (Access = private)
        function ax = newAxes(obj, g, row, col)
            % a graph you can zoom (scroll / the + - buttons), pan (drag)
            % and click for a point's values; each new point brings it back
            % to showing everything (its limits are set again)
            ax = uiaxes(g);
            ax.Layout.Row = row; ax.Layout.Column = col;
            axtoolbar(ax, {'datacursor', 'pan', 'zoomin', 'zoomout', 'restoreview'});
            enableDefaultInteractivity(ax);
            set(ax, 'FontSize', 11, 'XColor', obj.INK2, 'YColor', obj.INK2, 'GridColor', obj.GRID, ...
                'GridAlpha', 1, 'XGrid', 'on', 'YGrid', 'on', 'Box', 'off', 'TickDir', 'out', 'NextPlot', 'add');
            ax.Title.Color = obj.INK; ax.Title.FontSize = 12;
        end

        function buildSweep(obj)
            ax = obj.axSweep;
            obj.h.band = patch(ax, NaN(1, 4), NaN(1, 4), obj.BAND, 'EdgeColor', 'none', 'Visible', 'off', ...
                'HandleVisibility', 'off');
            obj.h.ghost = gobjects(1, 3);
            for k = 1:3
                obj.h.ghost(k) = line(ax, NaN, NaN, 'LineWidth', 1.2, 'HandleVisibility', 'off');
            end
            obj.h.zero = xline(ax, 0, ':', 'start', 'Color', obj.INK2, 'LabelVerticalAlignment', 'top', ...
                'FontSize', 10, 'Visible', 'off', 'HandleVisibility', 'off');
            obj.h.level = yline(ax, 85, '--', '', 'Color', obj.INK2, 'FontSize', 10, 'LabelHorizontalAlignment', 'left', ...
                'Visible', 'off', 'HandleVisibility', 'off');
            obj.h.l1 = line(ax, NaN, NaN, 'LineWidth', 1, 'HandleVisibility', 'off');
            obj.h.l2 = line(ax, NaN, NaN, 'LineWidth', 1, 'HandleVisibility', 'off');
            obj.h.p1 = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 6, 'LineWidth', 1.2, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_X, 'DisplayName', 'to the first edge');
            obj.h.p2 = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 6, 'LineWidth', 0.8, ...
                'MarkerFaceColor', obj.COL_X, 'MarkerEdgeColor', 'w', 'DisplayName', 'across');
            obj.h.fit = line(ax, NaN, NaN, 'Color', obj.INK, 'LineWidth', 2.2, 'DisplayName', 'fit');
            obj.h.ghostLeg = line(ax, NaN, NaN, 'LineWidth', 1.2, 'DisplayName', 'earlier rounds, same axis', 'Visible', 'off');
            obj.h.mid = xline(ax, 0, '-', '', 'Color', obj.GO, 'LineWidth', 2.2, 'FontSize', 11, ...
                'LabelVerticalAlignment', 'bottom', 'LabelOrientation', 'horizontal', 'Visible', 'off', 'HandleVisibility', 'off');
            obj.h.start = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'd', 'MarkerSize', 8, ...
                'MarkerFaceColor', obj.INK, 'MarkerEdgeColor', 'w', 'DisplayName', 'start of the round');
            obj.h.now = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 13, 'LineWidth', 1.5, ...
                'MarkerEdgeColor', obj.INK, 'HandleVisibility', 'off');
            obj.h.walkMarks = gobjects(0);
            obj.sweepLabels();
            lg = legend(ax, [obj.h.p1 obj.h.p2 obj.h.fit obj.h.start obj.h.ghostLeg], 'Location', 'northoutside', ...
                'Orientation', 'horizontal', 'Box', 'off', 'FontSize', 10, 'TextColor', obj.INK2);
            lg.ItemTokenSize = [18 10];

            ax = obj.axRing;
            obj.h.rl1 = line(ax, NaN, NaN, 'LineWidth', 1);
            obj.h.rl2 = line(ax, NaN, NaN, 'LineWidth', 1);
            obj.h.r1 = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 5, 'LineWidth', 1.1, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_X);
            obj.h.r2 = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 5, 'LineWidth', 0.8, ...
                'MarkerFaceColor', obj.COL_X, 'MarkerEdgeColor', 'w');
            obj.h.startR = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'd', 'MarkerSize', 7, ...
                'MarkerFaceColor', obj.INK, 'MarkerEdgeColor', 'w');
            obj.h.nowR = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 11, 'LineWidth', 1.3, ...
                'MarkerEdgeColor', obj.INK);
            ylabel(ax, 'rings even');
            title(ax, 'How even the rings are (1 = even all round)', 'FontWeight', 'normal', 'FontSize', 11);
            linkaxes([obj.axSweep obj.axRing], 'x');
        end

        function buildLand(obj)
            ax = obj.axLand;
            xline(ax, 0, '-', 'Color', obj.INK2, 'HandleVisibility', 'off');
            yline(ax, 0, '-', 'Color', obj.INK2, 'HandleVisibility', 'off');
            obj.h.landPath = line(ax, NaN, NaN, 'Color', [0.75 0.75 0.75], 'LineWidth', 1, 'HandleVisibility', 'off');
            obj.h.landXk = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'MarkerFaceColor', obj.COL_X, ...
                'MarkerEdgeColor', 'w', 'DisplayName', 'x axis');
            obj.h.landYk = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'MarkerFaceColor', obj.COL_Y, ...
                'MarkerEdgeColor', 'w', 'DisplayName', 'y axis');
            obj.h.landXb = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'LineWidth', 1.3, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_X, 'HandleVisibility', 'off');
            obj.h.landYb = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'LineWidth', 1.3, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_Y, 'HandleVisibility', 'off');
            obj.h.landBackLeg = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'LineWidth', 1.3, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.INK2, 'DisplayName', 'went back / undone');
            obj.h.landLast = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 15, 'LineWidth', 1.4, ...
                'MarkerEdgeColor', obj.INK, 'HandleVisibility', 'off');
            obj.h.landTxt = gobjects(0);
            set(ax, 'YDir', 'reverse', 'DataAspectRatio', [1 1 1]);
            xlabel(ax, 'x from the target (camera px)');
            ylabel(ax, 'y from the target (camera px)');
            legend(ax, [obj.h.landXk obj.h.landYk obj.h.landBackLeg], 'Location', 'eastoutside', 'Orientation', 'vertical', ...
                'Box', 'off', 'FontSize', 10, 'TextColor', obj.INK2);
        end

        function buildProg(obj)
            ax = obj.axProg;
            obj.h.progLine = line(ax, NaN, NaN, 'Color', [0.75 0.75 0.75], 'LineWidth', 1, 'HandleVisibility', 'off');
            obj.h.progX = line(ax, NaN, NaN, 'Color', obj.tint(obj.COL_X, 0.4), 'LineWidth', 1.5, 'Marker', 'o', 'MarkerSize', 8, ...
                'MarkerFaceColor', obj.COL_X, 'MarkerEdgeColor', 'w', 'DisplayName', 'x');
            obj.h.progY = line(ax, NaN, NaN, 'Color', obj.tint(obj.COL_Y, 0.4), 'LineWidth', 1.5, 'Marker', 'o', 'MarkerSize', 8, ...
                'MarkerFaceColor', obj.COL_Y, 'MarkerEdgeColor', 'w', 'DisplayName', 'y');
            obj.h.progXb = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'LineWidth', 1.3, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_X, 'HandleVisibility', 'off');
            obj.h.progYb = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 8, 'LineWidth', 1.3, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', obj.COL_Y, 'HandleVisibility', 'off');
            obj.h.progRef = yline(ax, 5, '--', '', 'Color', obj.GO, 'LineWidth', 1.2, 'FontSize', 10, ...
                'LabelHorizontalAlignment', 'left', 'HandleVisibility', 'off');
            obj.h.progLeg = legend(ax, [obj.h.progX obj.h.progY], 'Location', 'northoutside', 'Orientation', 'horizontal', ...
                'Box', 'off', 'FontSize', 10, 'TextColor', obj.INK2);
        end

        function buildSym(obj)
            % how even the rings were after each sweep, round by round
            ax = obj.axSym;
            obj.h.symX = line(ax, NaN, NaN, 'Color', obj.tint(obj.COL_X, 0.4), 'LineWidth', 1.5, 'Marker', 'o', ...
                'MarkerSize', 7, 'MarkerFaceColor', obj.COL_X, 'MarkerEdgeColor', 'w', 'DisplayName', 'after x');
            obj.h.symY = line(ax, NaN, NaN, 'Color', obj.tint(obj.COL_Y, 0.4), 'LineWidth', 1.5, 'Marker', 'o', ...
                'MarkerSize', 7, 'MarkerFaceColor', obj.COL_Y, 'MarkerEdgeColor', 'w', 'DisplayName', 'after y');
            obj.h.symStart = line(ax, NaN, NaN, 'LineStyle', 'none', 'Marker', 'd', 'MarkerSize', 8, ...
                'MarkerFaceColor', obj.INK, 'MarkerEdgeColor', 'w', 'DisplayName', 'start');
            yline(ax, 1, ':', 'Color', obj.INK2, 'HandleVisibility', 'off');
            title(ax, 'How even the rings were, each round (1 = even all round)', 'FontWeight', 'normal', 'FontSize', 11);
            xlabel(ax, 'round'); ylabel(ax, 'rings even');
            legend(ax, [obj.h.symX obj.h.symY obj.h.symStart], 'Location', 'southeast', 'Orientation', 'horizontal', ...
                'Box', 'off', 'FontSize', 9, 'TextColor', obj.INK2);
        end

        function drawSym(obj)
            ax = obj.axSym;
            S = obj.sym;
            pick = @(a) S(S(:, 2) == a, :);
            P = pick(1); if isempty(P), set(obj.h.symX, 'XData', NaN, 'YData', NaN); else, set(obj.h.symX, 'XData', P(:, 1), 'YData', P(:, 3)); end
            P = pick(2); if isempty(P), set(obj.h.symY, 'XData', NaN, 'YData', NaN); else, set(obj.h.symY, 'XData', P(:, 1), 'YData', P(:, 3)); end
            P = pick(0); if isempty(P), set(obj.h.symStart, 'XData', NaN, 'YData', NaN); else, set(obj.h.symStart, 'XData', P(:, 1), 'YData', P(:, 3)); end
            nR = max([4; S(:, 1)]);
            xlim(ax, [-0.5, nR + 0.5]);
            ax.XTick = 0:nR;
            if isempty(S)
                ylim(ax, [0.8 1.02]);
            else
                lo = min(S(:, 3)); hi = max(S(:, 3)); pad = max(0.02, 0.1 * (hi - lo));
                ylim(ax, [max(0, lo - pad), max(1.02, hi + pad)]);
            end
        end

        function sweepLabels(obj)
            % the big graph's axis labels for a sweep (a walk changes them)
            xlabel(obj.axSweep, 'spot position along the sweep (camera px from where the round started)');
            ylabel(obj.axSweep, 'brightness (% of the round''s best)');
        end

        function clearSweep(obj)
            set([obj.h.p1 obj.h.p2 obj.h.l1 obj.h.l2 obj.h.r1 obj.h.r2 obj.h.rl1 obj.h.rl2 obj.h.now obj.h.nowR ...
                obj.h.start obj.h.startR obj.h.fit], 'XData', NaN, 'YData', NaN);
            set([obj.h.band obj.h.mid obj.h.zero obj.h.level], 'Visible', 'off');
            set(obj.h.ghost, 'Visible', 'off');
            obj.h.ghostLeg.Visible = 'off';
            xlim(obj.axSweep, [-10 10]); ylim(obj.axSweep, [0 110]); ylim(obj.axRing, [0 1]);
        end

        function fitLimits(obj)
            xs = [obj.h.p1.XData obj.h.p2.XData 0];
            if strcmp(obj.h.mid.Visible, 'on'), xs = [xs obj.h.mid.Value]; end
            xs = xs(isfinite(xs));
            r = max(max(xs) - min(xs), 4);
            xlim(obj.axSweep, [min(xs) - 0.06 * r, max(xs) + 0.06 * r]);
            ys = [obj.h.p1.YData obj.h.p2.YData obj.h.start.YData];
            ys = ys(isfinite(ys));
            if ~isempty(ys), ylim(obj.axSweep, [max(0, min([ys 60]) - 8), max(105, max(ys) + 4)]); end
            rs = [obj.h.r1.YData obj.h.r2.YData obj.h.startR.YData];
            rs = rs(isfinite(rs));
            if ~isempty(rs)
                lo = min(rs); hi = max(rs); pad = max(0.05, 0.1 * (hi - lo));
                ylim(obj.axRing, [max(0, lo - pad), min(1.05, hi + pad) + eps]);
            end
        end

        function drawLand(obj)
            ax = obj.axLand;
            delete(obj.h.landTxt(isgraphics(obj.h.landTxt)));
            obj.h.landTxt = gobjects(0);
            L = obj.landings;
            if strcmp(obj.routine, 'steps')
                title(ax, 'Where the spot was after each far-mirror move', 'FontWeight', 'normal');
            else
                title(ax, 'Where the spot landed at each middle', 'FontWeight', 'normal');
            end
            if isempty(L)
                set([obj.h.landPath obj.h.landXk obj.h.landYk obj.h.landXb obj.h.landYb obj.h.landLast], 'XData', NaN, 'YData', NaN);
                set(ax, 'XLim', [-4 4], 'YLim', [-4 4]);
                return
            end
            set(obj.h.landPath, 'XData', L(:, 3), 'YData', L(:, 4));
            pick = @(a, k) L(L(:, 2) == a & L(:, 5) == k, 3:4);
            P = pick(1, 1); set(obj.h.landXk, 'XData', P(:, 1), 'YData', P(:, 2));
            P = pick(2, 1); set(obj.h.landYk, 'XData', P(:, 1), 'YData', P(:, 2));
            P = pick(1, 0); set(obj.h.landXb, 'XData', P(:, 1), 'YData', P(:, 2));
            P = pick(2, 0); set(obj.h.landYb, 'XData', P(:, 1), 'YData', P(:, 2));
            set(obj.h.landLast, 'XData', L(end, 3), 'YData', L(end, 4));
            lab = unique([1 size(L, 1)]);
            for k = lab
                obj.h.landTxt(end + 1) = text(ax, L(k, 3), L(k, 4), sprintf('  %d', L(k, 1)), 'FontSize', 10, ...
                    'Color', obj.INK2, 'VerticalAlignment', 'bottom');
            end
            m = max([4; abs(L(:, 3)); abs(L(:, 4))]) * 1.15;
            set(ax, 'XLim', [-m m], 'YLim', [-m m]);
        end

        function drawProg(obj)
            ax = obj.axProg;
            if strcmp(obj.routine, 'steps')
                S = obj.steps;
                title(ax, 'Brightness after each move', 'FontWeight', 'normal');
                ylabel(ax, '% of the brightness at the start'); xlabel(ax, 'move');
                ax.XTickMode = 'auto';
                obj.h.progRef.Value = 100; obj.h.progRef.Label = 'start'; obj.h.progRef.Color = obj.INK2;
                set(obj.h.progLine, 'XData', [S(:, 1); NaN], 'YData', [S(:, 3); NaN]);
                setPts(S(S(:, 2) == 1 & S(:, 4) == 1, :), obj.h.progX, 'none');
                setPts(S(S(:, 2) == 2 & S(:, 4) == 1, :), obj.h.progY, 'none');
                setPts(S(S(:, 2) == 1 & S(:, 4) == 0, :), obj.h.progXb, 'none');
                setPts(S(S(:, 2) == 2 & S(:, 4) == 0, :), obj.h.progYb, 'none');
                if isempty(S), xlim(ax, [0 10]); ylim(ax, [99 101]);
                else
                    xlim(ax, [0, max(10, S(end, 1) + 1)]);
                    ys = [S(:, 3); 100];
                    pad = max(0.2, 0.1 * (max(ys) - min(ys)));
                    ylim(ax, [min(ys) - pad, max(ys) + pad]);
                end
                return
            end
            R = obj.rounds;
            title(ax, 'How far the middle was, each round', 'FontWeight', 'normal');
            xlabel(ax, 'round');
            if ~isempty(obj.o.donePx)
                ylabel(ax, 'middle from the start (camera px)');
                ref = obj.o.donePx; obj.h.progRef.Label = sprintf('aligned below %.2g px', ref);
            else
                ylabel(ax, 'middle from the start (% of the scan width)');
                ref = 100 * obj.o.doneFrac; obj.h.progRef.Label = sprintf('aligned below %.0f%%', ref);
            end
            obj.h.progRef.Value = ref; obj.h.progRef.Color = obj.GO;
            set(obj.h.progLine, 'XData', NaN, 'YData', NaN);
            set([obj.h.progXb obj.h.progYb], 'XData', NaN, 'YData', NaN);
            setPts(R(R(:, 2) == 1, :), obj.h.progX, '-');
            setPts(R(R(:, 2) == 2, :), obj.h.progY, '-');
            if isempty(R), xlim(ax, [0.5 4.5]); ylim(ax, [0 3 * ref]);
            else
                xlim(ax, [0.5, max(4, max(R(:, 1))) + 0.5]);
                ylim(ax, [0, max([R(:, 3); 2 * ref]) * 1.12]);
            end
            if isempty(R), ax.XTick = 1:4; else, ax.XTick = 1:max(4, max(R(:, 1))); end

            function setPts(M, hh, ls)
                if isempty(M), set(hh, 'XData', NaN, 'YData', NaN); return; end
                set(hh, 'XData', M(:, 1), 'YData', M(:, 3));
                if ~strcmp(ls, 'none'), hh.LineStyle = ls; end
            end
        end

        function statLine(obj, bNow, where, mode)
            if ~isfinite(obj.light0) || ~isfinite(bNow), return; end
            if any(strcmp(mode, {'check', 'curve', 'record'}))
                obj.stat.Text = sprintf('Brightness at the start %s /ms   ·   %s', obj.num(obj.light0), where);
            else
                obj.stat.Text = sprintf('Brightness   at the start %s /ms   now %s /ms   (%+.1f%%)      ·      %s', ...
                    obj.num(obj.light0), obj.num(bNow), 100 * (bNow / obj.light0 - 1), where);
            end
        end
    end

    methods (Static)
        function c = axisColour(a)
            if strcmp(a, 'y'), c = stedgui.Graphs.COL_Y; else, c = stedgui.Graphs.COL_X; end
        end

        function c = tint(c, f)
            % mixed with white: f = 0 the colour, 1 white
            c = c + (1 - c) * f;
        end

        function t = num(v)
            t = sprintf('%.4g', v);
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
