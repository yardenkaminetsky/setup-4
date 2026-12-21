function res = climbBrightness(walkName, centreName, target, opts)
% climbBrightness - the FAST, less accurate camera alignment (21 Dec 2026,
% the user: "less accurate, go in the direction that improves the
% brightness, and if you think you reached the point just go there
% immediately"). No edge search: a hill climb on the spot's brightness.
%
%   res = climbBrightness('green1', 'green2', [724 535], struct('camera', cam));
%
% For each axis of the walked mirror (x, then y, then x, y with half the step ...):
%   1. brightness here; a step the way that helped LAST time on this axis
%      (remembered between rounds and runs, memFile; + the first time):
%      brighter? -> keep going that way. If not, a step the other way. Neither -> a parabola through the three points,
%      go to its top at once (at most one step away), next axis.
%   2. keep stepping that way while it gets brighter (by more than minGain).
%   3. the first step that is NOT brighter: a parabola through the last three
%      points (best in the middle) -> go STRAIGHT to its top. Next axis.
% After EVERY move the centre mirror brings the spot back to target
% (steerMirrorToSpot, closed loop on the camera), and the brightness is
% read there. Positions are the walked mirror's step counter (+ and - steps
% are not equal: that is the "less accurate" part).
% Stops when a whole round (x and y) gains less than roundGain, or after
% maxRounds. The walked mirror never goes more than maxTravel steps from its
% start on an axis.
%
% Options: step 400 (first round; halves every round, down to minStep 50),
%   maxRounds 4, minGain 0.01 (1% brighter = better), roundGain 0.01,
%   maxStepsAxis 12 (steps along one axis in one round), maxTravel 6000,
%   centreTol_px 0.5, nAvg 3, exposure_ms [] (= set once, automatically,
%   at the start; then fixed so the brightness readings compare), settle_s 0.3,
%   camera (ThorlabsCamera), live [] (a SpotLiveView: the steps are written there),
%   memFile 'C:\lab\piezoMirrorCalibration\climbBrightness_dirs.mat' (the remembered
%   directions; '' = remember only within this run),
%   lightFcn / centreFcn (tests: b = lightFcn(); centreFcn()).
% res: ok, why, startLight, endLight, gain, rounds (per axis: step, path
%   [counter light], jump), counterStart/End of both mirrors.

if nargin < 4, opts = struct(); end
o = struct('step', 400, 'minStep', 50, 'maxRounds', 4, 'minGain', 0.01, 'roundGain', 0.01, ...
    'maxStepsAxis', 12, 'maxTravel', 6000, 'centreTol_px', 0.5, 'nAvg', 3, 'exposure_ms', [], ...
    'exposurePeak', 0.5, 'settle_s', 0.3, 'camera', [], 'live', [], 'lightFcn', [], 'centreFcn', [], ...
    'memFile', fullfile('C:\lab\piezoMirrorCalibration', 'climbBrightness_dirs.mat'));
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('climbBrightness:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
mW = PiezoMirrors.get(walkName); mC = PiezoMirrors.get(centreName);
cam = o.camera;
res = struct('ok', false, 'why', '', 'startLight', NaN, 'endLight', NaN, 'gain', NaN, 'rounds', [], ...
    'counterStart', {{mW.getPosition(), mC.getPosition()}}, 'counterEnd', {{}});
if isempty(o.lightFcn) && ~isempty(cam)
    if isempty(o.exposure_ms), cam.autoExpose(o.exposurePeak); else, cam.setExposure(o.exposure_ms); end
end
start0 = mW.getPosition();
P = []; plotWarned = false;               % the axis being plotted
% the direction that improved last time, per axis ([x y], +1 / -1 / 0 = unknown),
% kept between rounds and between runs (memFile, per walked mirror)
lastDir = [0 0];
if ~isempty(o.memFile) && exist(o.memFile, 'file')
    try
        Mm = load(o.memFile);
        if isfield(Mm, 'dirs') && isfield(Mm.dirs, walkName), lastDir = Mm.dirs.(walkName); end
    catch
    end
end
if any(lastDir), fprintf('   remembered directions for %s: x %s, y %s\n', walkName, dword(lastDir(1)), dword(lastDir(2))); end
recentre();
b = light();
res.startLight = b;
if isempty(o.live) && isempty(o.lightFcn), fprintf('   (no live window given: no graphs)\n'); end
say(sprintf('FAST: start brightness %.4g; %s walks, %s keeps the spot on (%.1f, %.1f) px', b, walkName, centreName, target));
step = o.step;
rounds = struct('axis', {}, 'step', {}, 'path', {}, 'jump', {});
why = sprintf('%d rounds done', o.maxRounds);
for r = 1:o.maxRounds
    bRound = b;
    for ax = 1:2
        [b, R] = climbAxis(ax, step, b);
        rounds(end + 1) = R; %#ok<AGROW>
    end
    g = b / bRound - 1;
    say(sprintf('round %d (step %d): brightness %+.1f%% this round', r, step, 100 * g));
    if g < o.roundGain
        why = sprintf('round %d gained only %+.1f%% (< %.0f%%): at the top', r, 100 * g, 100 * o.roundGain);
        break
    end
    step = max(o.minStep, round(step / 2));
end
res.rounds = rounds;
res.endLight = b; res.gain = b / res.startLight - 1;
res.counterEnd = {mW.getPosition(), mC.getPosition()};
res.ok = true;
res.why = sprintf('%s; brightness %.4g -> %.4g (%+.1f%%)', why, res.startLight, b, 100 * res.gain);
say(['FAST done: ' res.why]);

    % ------------------------------------------------------------
    function [bBest, R] = climbAxis(ax, s, b0)
        nm = 'xy';
        c0 = cnt(ax);
        path = [c0 b0];
        plotStart(sprintf('FAST %s %s (step %d)', walkName, nm(ax), s), ax, c0, b0);
        R = struct('axis', nm(ax), 'step', s, 'path', [], 'jump', NaN);
        % which way? first the way that helped last time on this axis
        f = lastDir(ax); if f == 0, f = +1; end
        bp = moveAndRead(ax, f * s);  path(end + 1, :) = [cnt(ax) bp];
        if bp > b0 * (1 + o.minGain)
            dirn = f; bBest = bp;
            if lastDir(ax) ~= 0, say(sprintf('  %s %s: the remembered way (%s) is brighter again', walkName, nm(ax), sgn(f))); end
        else
            bm = moveAndRead(ax, -2 * f * s);  path(end + 1, :) = [cnt(ax) bm];
            if bm > b0 * (1 + o.minGain)
                dirn = -f; bBest = bm;
            else
                % neither way is better: the top is near here - parabola, go there
                x = sort([c0 - s, c0, c0 + s]); y = interp1(path(:, 1), path(:, 2), x, 'nearest');
                bBest = jumpToTop(ax, x, y, c0, path);
                R.path = path; R.jump = cnt(ax);
                say(sprintf('  %s %s: no better either way (%+.1f%% / %+.1f%%): to the top %+d steps from the start', ...
                    walkName, nm(ax), 100 * (bp / b0 - 1), 100 * (bm / b0 - 1), cnt(ax) - c0));
                return
            end
        end
        lastDir(ax) = dirn; saveDirs();
        say(sprintf('  %s %s: brighter going %s (%+.1f%%), keep going (remembered for next time)', walkName, nm(ax), sgn(dirn), 100 * (bBest / b0 - 1)));
        for n = 1:o.maxStepsAxis
            if abs(cnt(ax) + dirn * s - start0(ax)) > o.maxTravel
                say(sprintf('  %s %s: at maxTravel (%d steps): stays at the best', walkName, nm(ax), o.maxTravel));
                break
            end
            bn = moveAndRead(ax, dirn * s);  path(end + 1, :) = [cnt(ax) bn]; %#ok<AGROW>
            if bn > bBest * (1 + o.minGain)
                bBest = bn;
                say(sprintf('  %s %s %+d: %+.1f%%, still brighter', walkName, nm(ax), dirn * s, 100 * (bn / b0 - 1)));
                continue
            end
            % got dimmer (or no better): the top is between the last three -> go there now
            k = size(path, 1);
            x = path(k - 2:k, 1)'; y = path(k - 2:k, 2)';
            bBest = jumpToTop(ax, x, y, path(k - 1, 1), path);
            R.path = path; R.jump = cnt(ax);
            say(sprintf('  %s %s: dimmer -> straight to the top: %+d steps from this axis'' start, %+.1f%%', ...
                walkName, nm(ax), cnt(ax) - c0, 100 * (bBest / b0 - 1)));
            return
        end
        % stopped while still climbing (maxStepsAxis / maxTravel): stay at the best seen
        [~, i] = max(path(:, 2));
        if i ~= size(path, 1), bBest = moveAndRead(ax, path(i, 1) - cnt(ax)); end
        R.path = path; R.jump = cnt(ax);
    end

    function bTop = jumpToTop(ax, x, y, fallback, path)
        % the top of the parabola through (x, y); kept within the three points
        p = polyfit(x - x(2), y, 2);
        if p(1) < 0
            top = x(2) - p(2) / (2 * p(1));
        else
            [~, i] = max(y); top = x(i);
        end
        top = round(min(max(top, min(x)), max(x)));
        if ~isfinite(top), top = fallback; end
        plotFit(x, p, top);
        bTop = moveAndRead(ax, top - cnt(ax));
        % the jump was worse than the best point read: go to that point instead
        [bMax, i] = max(path(:, 2));
        if bTop < bMax * (1 - o.minGain)
            bTop = moveAndRead(ax, path(i, 1) - cnt(ax));
        end
    end

    function bb = moveAndRead(ax, d)
        if d ~= 0
            v = [0 0]; v(ax) = d;
            mW.moveBy(v);
            if isempty(o.lightFcn), pause(o.settle_s); end
            recentre();
        end
        bb = light();
        plotPoint(ax, bb, d);
    end

    % ---- the graphs of the live window (as the edge method: brightness vs steps) ----
    function plotStart(name, ax, c0, b0)
        P = struct('ax', ax, 'c0', c0, 'b0', b0, 's', [], 'b', [], 'plus', []);
        if isempty(o.live), return; end
        try
            o.live.sweepStart(name, NaN);
            o.live.sweepStartPoint(100, NaN);
        catch e
            plotErr(e);
        end
    end

    function plotPoint(ax, bb, d)
        if isempty(P) || P.ax ~= ax, return; end
        P.s(end + 1) = cnt(ax) - P.c0; P.b(end + 1) = 100 * bb / P.b0; P.plus(end + 1) = d >= 0;
        if isempty(o.live), return; end
        try, o.live.sweepPoints(P.s, P.b, NaN(size(P.s)), P.plus); catch e, plotErr(e); end
    end

    function plotErr(e)
        % say once why the graphs are not drawn (instead of hiding it)
        if ~plotWarned, fprintf(2, '   (graphs not drawn: %s)\n', e.message); plotWarned = true; end
    end

    function plotFit(x, p, top)
        if isempty(P) || isempty(o.live), return; end
        xs = linspace(min(x), max(x), 40);
        curve = [xs' - P.c0, 100 * polyval(p, xs' - x(2)) / P.b0];
        try, o.live.sweepFit(curve, [], top - P.c0, [min(x) max(x)] - P.c0); catch e, plotErr(e); end
    end

    function saveDirs()
        if isempty(o.memFile), return; end
        try
            dirs = struct();
            if exist(o.memFile, 'file'), Mm = load(o.memFile); if isfield(Mm, 'dirs'), dirs = Mm.dirs; end, end
            dirs.(walkName) = lastDir; %#ok<STRNU>
            save(o.memFile, 'dirs');
        catch
        end
    end

    function c = cnt(ax)
        p = mW.getPosition(); c = p(ax);
    end

    function recentre()
        if ~isempty(o.centreFcn), o.centreFcn(); return; end
        steerMirrorToSpot(mC, target, struct('axes', 'xy', 'camera', cam, 'tol_px', o.centreTol_px, ...
            'settle_s', o.settle_s, 'nAvg', o.nAvg, 'live', false, 'plot', false, 'verbose', false, 'outDir', ''));
    end

    function bb = light()
        if ~isempty(o.lightFcn), bb = o.lightFcn(); return; end
        [~, q] = cam.spot(o.nAvg);
        bb = q.total / cam.exposure_ms;
    end

    function say(s)
        fprintf('   %s\n', s);
        if ~isempty(o.live), try, o.live.explain({s}); catch, end, end
    end
end

function s = dword(d)
if d > 0, s = '+'; elseif d < 0, s = '-'; else, s = '?'; end
end

function s = sgn(d)
if d > 0, s = '+'; else, s = '-'; end
end
