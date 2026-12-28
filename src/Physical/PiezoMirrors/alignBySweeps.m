function res = alignBySweeps(opts)
% alignBySweeps - aligns a mirror pair (STED or green) by 7-scan sweeps.
% The user, 24 Dec 2026: "for each axis take this sweep, then go to the best
% one, then sweep the other mirror in that axis and so on". Choices (same day):
% the code suggests the best picture and the user confirms (OK) or clicks
% another; stop when the best is the middle (0) for every mirror on every axis;
% always 300 apart (-900..+900).
%
%   res = alignBySweeps();                                  % asks STED or green
%   res = alignBySweeps(struct('pair', 'sted'));
%   res = alignBySweeps(struct('pair', 'green', 'centre', [3321.91 730.83], 'z', 4915.85));
%
% BEFORE: the lab GUI open; the lasers set by hand (STED: green off, STED on;
% green: green on); the stage on (or near) the gold bead.
%
% One round = axis x: far mirror sweep -> move to the chosen step, near mirror
% sweep -> move; then the same on axis y. Each sweep (mirrorSweepXZ) first
% finds the bead (xy, then xz / yz), then scans at -900..+900 (xz for x, yz for
% y), and brings the mirror back to its start; then this code moves it to the
% step you confirmed. Far mirror first: sted2 / green1, then sted1 / green2.
% The round's bead position is used as the start of the next sweep.
% Stop: a whole round where every chosen step was 0, or maxRounds (3), or STOP.
% Scans are not saved to AutoSave; every sweep is saved in saveDir\align_<time>_<pair>:
% r<round>_<axis>_<mirror>.mat (scans, measures, suggested + chosen step) and .png (the window).
%
% The suggestion (shown with a red frame): among clean pictures (one bead, peak
% at least halfPeak 50% of the sweep's best), the lowest
%   |edge tilt| / tiltScale (0.1) + |lean| / leanScale (0.3)
% lean = (rows with a right dip - rows with a left dip) / rows with a dip.
% 0 is kept unless another step is clearly better (score lower by keepMargin 0.25).
%
% Options: pair '' (asked: 'sted' or 'green'), axes 'xy', steps -900:300:900,
%   maxRounds 3, tiltScale 0.1, leanScale 0.3, halfPeak 0.5, keepMargin 0.25,
%   saveDir 'C:\lab\mirrorSweeps' ('' = no files), centre [], z [], window [5 4], points [25 25], pixelTime 0.015, fastScan true;
%   tests: mirrorObjs (struct of objects with getPosition/moveBy), scanFcn
%   (as mirrorSweepXZ's), pickFcn (k = pickFcn(sweep, suggestedIndex), 0 = stop).

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('pair', '', 'axes', 'xy', 'steps', -900:300:900, 'maxRounds', 3, 'tiltScale', 0.1, ...
    'leanScale', 0.3, 'halfPeak', 0.5, 'keepMargin', 0.25, 'centre', [], 'z', [], 'window', [5 4], ...
    'points', [25 25], 'pixelTime', 0.015, 'fastScan', true, 'maxOneMove', 500, ...
    'saveDir', 'C:\lab\mirrorSweeps', 'mirrorObjs', [], 'scanFcn', [], 'pickFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignBySweeps:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if isempty(o.pair)
    if ~isempty(o.pickFcn), error('alignBySweeps:pair', 'Give pair in tests.'); end
    a = questdlg('Which mirrors?', 'alignBySweeps', 'STED (sted2, sted1)', 'Green (green1, green2)', 'Cancel', 'STED (sted2, sted1)');
    if isempty(a) || strcmp(a, 'Cancel'), res = struct('stopped', 'cancelled'); return; end
    o.pair = lower(strtok(a));
end
switch lower(o.pair)
    case 'sted', mirs = {'sted2', 'sted1'};       % far (aligns) first, then near (centres)
    case 'green', mirs = {'green1', 'green2'};
    otherwise, error('alignBySweeps:pair', 'pair must be sted or green.');
end

c = o.centre; z = o.z;
log = struct('round', {}, 'axis', {}, 'mirror', {}, 'suggested', {}, 'chosen', {}, 'from', {}, 'to', {}, 'tilt', {}, 'lean', {});
userStop = false; res = struct('stopped', '', 'log', [], 'rounds', 0, 'runDir', '');
runDir = '';
if ~isempty(o.saveDir)
    runDir = fullfile(o.saveDir, ['align_' datestr(now, 'yyyymmdd_HHMMSS') '_' lower(o.pair)]);
    mkdir(runDir); res.runDir = runDir;
end
figOut = '';
fprintf('\n=== alignBySweeps: %s mirrors %s, axes %s, steps %s ===\n', o.pair, strjoin(mirs, ' then '), o.axes, mat2str(o.steps));

for rnd = 1:o.maxRounds
    allZero = true;
    for ax = o.axes
        for m = 1:2
            fprintf('\n--- round %d | axis %s | %s ---\n', rnd, ax, mirs{m});
            so = struct('mirror', mirs{m}, 'axis', ax, 'steps', o.steps, 'centre', c, 'z', z, ...
                'window', o.window, 'points', o.points, 'pixelTime', o.pixelTime, 'fastScan', o.fastScan, ...
                'maxOneMove', o.maxOneMove, 'show', false, 'saveDir', '', 'scanFcn', o.scanFcn);
            mo = [];
            if ~isempty(o.mirrorObjs), mo = o.mirrorObjs.(mirs{m}); so.mirrorObj = mo; end
            sw = mirrorSweepXZ(so);
            if ~isempty(sw.stopped), finish(sprintf('the sweep stopped (%s)', sw.stopped)); return; end
            c = sw.bead(1:2); z = sw.bead(3);
            [sug, meas] = suggest(sw);
            figOut = '';
            if ~isempty(runDir), figOut = fullfile(runDir, sprintf('r%d_%s_%s', rnd, ax, mirs{m})); end
            if isempty(o.pickFcn), k = pickWindow(sw, sug, meas, rnd); else, k = o.pickFcn(sw, sug); end
            if ~isempty(figOut)
                sweep = sw; sweep.figure = []; sweep.meas = meas; sweep.suggested = sw.steps(sug);
                sweep.chosen = NaN; if k > 0, sweep.chosen = sw.steps(k); end
                save([figOut '.mat'], 'sweep');
            end
            if k == 0 || userStop, finish('STOP pressed'); return; end
            st = sw.steps(k);
            if isempty(mo), mo = PiezoMirrors.get(mirs{m}); end
            p = mo.getPosition(); mAx = 1 + (ax == 'y');
            moveSteps(mo, mAx, st);
            q = mo.getPosition();
            fprintf('>>> %s %s: %+d (suggested %+d) -> position %d (was %d)  |  tilt %+.3f  lean %+.2f\n', ...
                mirs{m}, ax, st, sw.steps(sug), q(mAx), p(mAx), meas(k).tilt, meas(k).lean);
            log(end + 1) = struct('round', rnd, 'axis', ax, 'mirror', mirs{m}, 'suggested', sw.steps(sug), ...
                'chosen', st, 'from', p(mAx), 'to', q(mAx), 'tilt', meas(k).tilt, 'lean', meas(k).lean); %#ok<AGROW>
            if st ~= 0, allZero = false; end
        end
    end
    res.rounds = rnd;
    if allZero, finish(sprintf('round %d: the best was 0 for every mirror on every axis - aligned', rnd)); return; end
end
finish(sprintf('%d rounds done (maxRounds)', o.maxRounds));

% ================= nested =================
    function [sug, meas] = suggest(sw)
        n = numel(sw.steps);
        meas = repmat(struct('tilt', NaN, 'lean', NaN, 'peak', 0, 'clean', false, 'score', Inf), 1, n);
        for j = 1:n
            S = sw.scans{j}; meas(j).peak = max(S.img(:));
            try
                M = stedShapeMeasure(S.img, S.a, S.b);
                if ~M.ok, continue; end
                t = M.edgeTilt; if ~isfinite(t), t = M.tilt; end
                L = M.nBoth + M.nOnlyL; R = M.nBoth + M.nOnlyR;
                meas(j).tilt = t; meas(j).lean = (R - L) / max(1, L + R);
                meas(j).clean = ~M.split;
            catch
            end
        end
        top = max([meas.peak]);
        for j = 1:n
            if meas(j).clean && meas(j).peak >= o.halfPeak * top && isfinite(meas(j).tilt)
                meas(j).score = abs(meas(j).tilt) / o.tiltScale + abs(meas(j).lean) / o.leanScale;
            end
        end
        [best, sug] = min([meas.score]);
        j0 = find(sw.steps == 0, 1);
        if isfinite(meas(j0).score) && best > meas(j0).score - o.keepMargin, sug = j0; end
        if ~isfinite(best), sug = j0; end
    end

    function k = pickWindow(sw, sug, meas, rnd)
        n = numel(sw.steps); k = sug;
        f = figure('Name', sprintf('alignBySweeps - round %d - %s %s', rnd, sw.mirror, sw.axis), 'Color', 'w', ...
            'NumberTitle', 'off', 'Position', [30 150 230 * n 520], 'CloseRequestFcn', @(~, ~) choose(0));
        uicontrol(f, 'Style', 'text', 'Units', 'normalized', 'Position', [0 0.9 1 0.09], 'BackgroundColor', [1 0.95 0.6], ...
            'FontSize', 15, 'FontWeight', 'bold', 'String', sprintf('ROUND %d  |  %s  axis %s  |  SUGGESTED: %+d  (red frame)', ...
            rnd, upper(sw.mirror), upper(sw.axis), sw.steps(sug)));
        for j = 1:n
            h = axes(f, 'Position', [(j - 1) / n + 0.01, 0.3, 1 / n - 0.02, 0.5]);
            imagesc(h, sw.scans{j}.a, sw.scans{j}.b, sw.scans{j}.img); axis(h, 'image', 'xy'); set(h, 'XTick', [], 'YTick', []);
            if j == sug, set(h, 'XColor', 'r', 'YColor', 'r', 'LineWidth', 4, 'Box', 'on'); end
            title(h, sprintf('%+d', sw.steps(j)), 'FontSize', 14, 'Color', ifelse(j == sug, [0.8 0 0], [0 0 0]));
            txt = sprintf('tilt %+.2f\nlean %+.2f\npeak %.0f', meas(j).tilt, meas(j).lean, meas(j).peak);
            if ~meas(j).clean || ~isfinite(meas(j).score), txt = [txt sprintf('\n(not used)')]; end
            uicontrol(f, 'Style', 'text', 'Units', 'normalized', 'Position', [(j - 1) / n, 0.13, 1 / n, 0.15], ...
                'BackgroundColor', 'w', 'FontSize', 10, 'String', txt);
            uicontrol(f, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [(j - 1) / n + 0.01, 0.06, 1 / n - 0.02, 0.06], ...
                'String', sprintf('Go to %+d', sw.steps(j)), 'FontWeight', ifelse(j == sug, 'bold', 'normal'), ...
                'Callback', @(~, ~) choose(j));
        end
        uicontrol(f, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.35 0.005 0.2 0.05], ...
            'String', sprintf('OK: go to %+d', sw.steps(sug)), 'FontWeight', 'bold', 'FontSize', 12, ...
            'BackgroundColor', [0.75 0.95 0.75], 'Callback', @(~, ~) choose(sug));
        uicontrol(f, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.6 0.005 0.12 0.05], ...
            'String', 'STOP', 'FontWeight', 'bold', 'BackgroundColor', [1 0.7 0.7], 'Callback', @(~, ~) choose(0));
        uiwait(f);
        if isgraphics(f)
            if ~isempty(figOut), try, exportgraphics(f, [figOut '.png']); catch, end, end
            delete(f);
        end
        function choose(v)
            k = v; if v == 0, userStop = true; end
            uiresume(f);
        end
    end

    function moveSteps(mo, mAx, n)
        while n ~= 0
            piece = sign(n) * min(abs(n), o.maxOneMove);
            d = [0 0]; d(mAx) = piece; mo.moveBy(d); n = n - piece;
        end
    end

    function finish(why)
        res.stopped = why; res.log = log; res.bead = [c z];
        fprintf('\n=== alignBySweeps: %s ===\n', why);
        if ~isempty(runDir), fprintf('  every sweep saved in %s\n', runDir); r = res; save(fullfile(runDir, 'result.mat'), 'r'); end
        for i = 1:numel(log)
            fprintf('  round %d  %s %s: %+d (suggested %+d)  %d -> %d\n', log(i).round, log(i).mirror, log(i).axis, ...
                log(i).chosen, log(i).suggested, log(i).from, log(i).to);
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
