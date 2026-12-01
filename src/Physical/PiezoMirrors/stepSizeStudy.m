function res = stepSizeStudy(opts)
% stepSizeStudy - does a mirror's tilt per step depend on the size of the
% move, and on whether the move reverses direction?
%
%   res = stepSizeStudy();                     % sted1 + sted2, N = 50 100 200 500 1000 2000 steps
%   res = stepSizeStudy(struct('mirrors', {{'sted1'}}, 'stepList', [1000 2000]));
%
% Same camera set-up as calibratePiezoMirrors (close ThorCam, OPEN the
% iris: clipping distorts the measurement). First sted1 (centreWith)
% steers the spot to the middle of the camera: a 2000-step move shifts it
% by about a hundred pixels; a size that would push it off the camera is
% skipped (and said). At the end (also after a stop) the last mirror and
% axis studied bring the spot back to the middle of the camera.
% For each axis and each move size N: one -N move, then `cycles` x
% (+N +N -N -N) with the spot measured after every move; between cycles
% and at the end the spot is steered back (+ and - steps differ, so it
% would otherwise drift away). The report ends with the json line
% ("uradPerStepByMoveSize") for each mirror. Each move is sorted as
%   "+ first"  a + move right after a - move (direction reversed)
%   "+ again"  a + move right after a + move
%   "- first", "- again"  the same for - moves
%
% If px/step is the same for every N and both kinds, the plain +/-
% calibration (uradPerStep in the json) describes the mirror. If not, the
% shift of a move is fitted as   shift = offset + perStep * N   for each
% kind: "offset" is the extra (or missing) shift every such move gets
% regardless of its size, e.g. from a direction reversal.
%
% Options (struct, all optional):
%   mirrors {'sted1','sted2'},  stepList [50 100 200 500 1000 2000],
%   cycles [4 4 4 4 2 2] (one number, or one per stepList entry),
%   settle_s 0.3,  nAvg 3,  focal_mm 200,  pixel_um [],  telescopeMag 1,
%   exposure_ms [],  camera [],  json,  outDir 'C:\lab\piezoMirrorCalibration',
%   live true,  plot true,  returnTol_px 0.5,
%   maxBrightChange 15, maxShapeDrop 10 (%: a size whose brightness changed
%   more, or whose spot shape - roundness x evenness - got more than this
%   much worse, is left out of the json line: the beam was clipped, e.g.
%   by a partly closed iris)
%   lostShapeDrop 50 (%: a shape this much worse counts as losing the spot)
%   centreWith 'sted1' (mirror that first centres the spot; '' = start where it is),
%   centreTarget [] ([x y] px; [] = the sensor's centre),  centreTol_px 0.5
% A size that loses the spot (not found, or shape lostShapeDrop worse) is
% skipped, with the bigger ones on that axis; the study goes on with the
% next axis. Any other error (e.g. the camera stops sending frames) stops
% the study, keeping every size finished so far.
%
% res: one struct per mirror axis (see the fields), also saved with a
% summary and a plot in outDir\steps_<time>. The results so far are saved
% there after every axis, so a crash loses at most the axis in progress.

if nargin < 1 || isempty(opts), opts = struct(); end
o = defaults(opts);
if exist('ThorlabsCamera', 'class') ~= 8
    addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
end

% ---------------- camera ----------------
if isa(o.camera, 'ThorlabsCamera')
    cam = o.camera;
else
    cam = ThorlabsCamera(o.camera);
    camCleanup = onCleanup(@() delete(cam)); %#ok<NASGU>
end
if isempty(o.pixel_um), o.pixel_um = cam.pixelSize_um; end
live = [];
if o.live
    live = SpotLiveView('step-size study: camera');
    live.section('first look');
    oldHook = cam.onSpot;
    cam.onSpot = @(img, c, q) live.update(img, c, q);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
end

% ---------------- mirrors ----------------
names = cellstr(o.mirrors);
need = names;
if ~isempty(o.centreWith) && ~any(strcmpi(names, o.centreWith)), need = [names, {o.centreWith}]; end
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, need);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = need(~ismember(lower(need), lower(have)));
    if ~isempty(missing)
        error('stepSizeStudy:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end

% ---------------- exposure ----------------
if isempty(o.exposure_ms), cam.autoExpose(0.6); else, cam.setExposure(o.exposure_ms); end
centreLine = '';
if ~isempty(o.centreWith)
    cen = centreSpotOnCamera(o.centreWith, cam, struct('target', o.centreTarget, 'tol_px', o.centreTol_px, ...
        'settle_s', o.settle_s, 'nAvg', o.nAvg, 'live', live));
    if ~cen.ok
        error('stepSizeStudy:centre', ['Could not centre the spot with %s: %s. ' ...
            '(To start from where the spot is now: struct(''centreWith'', ''''))'], o.centreWith, cen.reason);
    end
    centreLine = sprintf('%s first centred the spot: (%.1f, %.1f) -> (%.1f, %.1f) px, %s counter %s -> %s', ...
        o.centreWith, cen.startSpot, cen.finalSpot, o.centreWith, mat2str(cen.startCounter), mat2str(cen.endCounter));
    if isempty(o.exposure_ms), cam.autoExpose(0.6); else, cam.setExposure(o.exposure_ms); end
end
[c, q] = cam.spot(o.nAvg);
if ~q.ok, error('stepSizeStudy:spot', 'Spot not usable: %s', q.msg); end
uradPerPx = o.pixel_um / (o.focal_mm * 1e3) * 1e6 * o.telescopeMag / 2;
fprintf('\nCamera %s: exposure %.3g ms, spot at (%.1f, %.1f) px. 1 px = %.3g urad mirror tilt.\n', ...
    cam.serial, cam.exposure_ms, c, uradPerPx);

% ---------------- run ----------------
t0 = datestr(now, 'yyyy-mm-dd HH:MM:SS');
outDir = '';
if ~isempty(o.outDir)
    outDir = fullfile(o.outDir, ['steps_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(outDir);
end
res = struct([]);
stopLine = '';
axName = 'xy';
for k = 1:numel(names)
    m = PiezoMirrors.get(names{k});
    for ax = 1:2
        lastM = m; lastAx = ax;
        try
            r = studyAxis(m, ax, cam, o, live, uradPerPx);
        catch err                              % nothing measured on this axis
            stopLine = sprintf('STOPPED at %s %s: %s', m.name, axName(ax), err.message);
            break
        end
        if isempty(res), res = r; else, res(end + 1) = r; end %#ok<AGROW>
        if ~isempty(r.stopError)               % stopped part-way: its finished sizes are kept
            stopLine = sprintf('STOPPED at %s %s (sizes finished before it are kept): %s', m.name, axName(ax), r.stopError);
            break
        end
        saveResults(outDir, res, o, report(res, o, cam, t0, uradPerPx, centreLine, '', ''));   % after every axis
    end
    if ~isempty(stopLine), break; end
end
% at the end (also after a stop): spot back to the middle of the camera with the last mirror and axis
endLine = returnToMiddle(lastM, lastAx, cam, o, live);
if ~isempty(stopLine)
    fprintf(2, '\n%s\n', stopLine);
    todo = names(k:end);
    fprintf(2, ['Check the beam on the camera, then measure the rest with\n' ...
        '   res2 = stepSizeStudy(struct(''mirrors'', {{%s}}));\n'], strjoin(strcat('''', todo, ''''), ', '));
    if isempty(res)
        if ~isempty(outDir) && isfolder(outDir), rmdir(outDir); end
        error('stepSizeStudy:stopped', '%s (nothing measured yet)', stopLine);
    end
end

% ---------------- report ----------------
txt = report(res, o, cam, t0, uradPerPx, centreLine, stopLine, endLine);
fprintf('%s', txt);
saveResults(outDir, res, o, txt);
if o.plot
    f = plotStudy(res);
    if ~isempty(outDir), exportgraphics(f, fullfile(outDir, 'stepSizeStudy.png')); end
end
if ~isempty(outDir), fprintf('Saved to %s\n', outDir); end
end

% =====================================================================
function r = studyAxis(m, ax, cam, o, live, uradPerPx)
axName = 'xy';
unit = [0 0]; unit(ax) = 1;
Ns = o.stepList(:)';
cyc = o.cycles(:)';
if isscalar(cyc), cyc = repmat(cyc, 1, numel(Ns)); end
pat = [1 1 -1 -1];
rows = zeros(0, 7);          % one per measured move: [N sign first dx dy brightness% shape%]
returned = nan(1, numel(Ns));
skipped = false(1, numel(Ns));
lost = false(1, numel(Ns));  % this size lost the spot
fprintf(['%s %s (KIM101 ch%d): N = %s; per N: -N, then (+N +N -N -N) x %s, the spot steered back ' ...
    'after every cycle\n'], m.name, axName(ax), m.channels(ax), mat2str(Ns), mat2str(cyc));
stopError = '';              % an error that ended this axis early (camera, spot not found, ...)
iN = 0; N = NaN;
try
    for iN = 1:numel(Ns)
        N = Ns(iN);
        if ~isempty(live)
            live.section(sprintf('%s %s, N = %d', m.name, axName(ax), N));
            live.label = 'start';
        end
        [c0, q] = cam.spot(o.nAvg);
        if ~q.ok, error('stepSizeStudy:spot', '%s %s: spot not usable: %s', m.name, axName(ax), q.msg); end
        % a big N moves the spot about N * px/step each way: skip it if that would leave the camera
        if ~isempty(rows)
            D = rows(:, 4:5);
            big = rows(:, 1) == max(rows(:, 1));            % per-step size of the largest moves so far
            % -N then +N +N: the spot goes up to ~2N's worth from where it started
            reach = 1.15 * 2 * N * max(sqrt(sum(D(big, :).^2, 2)) ./ rows(big, 1));
            u0 = sum(D .* rows(:, 2), 1); u0 = abs(u0 / norm(u0));
            room = min([c0 - 60; [cam.width cam.height] - 60 - c0]);
            if any(reach * u0 > room)
                skipped(iN) = true;
                fprintf(2, ['   N = %d skipped: the spot would move up to about %.0f px from its start and leave the camera. ' ...
                    'Start with the spot nearer the middle.\n'], N, reach);
                continue
            end
        end
        b0 = q.total / q.exposure_ms;
        shape0 = max(shapeOf(q), eps);
        cnt0 = m.getPosition();
        try
            if ~isempty(live), live.label = sprintf('priming move %+d', -N); end
            m.moveBy(-N * unit);
            pause(o.settle_s);
            [cNow, q] = cam.spot(o.nAvg);
            if ~q.ok, error('stepSizeStudy:spot', 'spot lost after the priming move: %s', q.msg); end
            cPrime = cNow;                    % cycles run between -N and +N around here
            lastDir = -1;
            for cc = 1:cyc(iN)
                for j = 1:4
                    s = pat(j);
                    if ~isempty(live), live.label = sprintf('cycle %d/%d: %+d steps', cc, cyc(iN), s * N); end
                    m.moveBy(s * N * unit);
                    pause(o.settle_s);
                    [cA, q] = cam.spot(o.nAvg);
                    if ~q.ok, error('stepSizeStudy:spot', 'spot lost after a %+d move: %s', s * N, q.msg); end
                    shp = 100 * shapeOf(q) / shape0;      % roundness x evenness, % of this size's start
                    rows(end + 1, :) = [N, s, s ~= lastDir, cA - cNow, 100 * (q.total / q.exposure_ms) / b0, shp]; %#ok<AGROW>
                    if shp < 100 - o.lostShapeDrop
                        error('stepSizeStudy:spot', 'spot shape %.0f%% worse after a %+d move (beam clipped)', 100 - shp, s * N);
                    end
                    lastDir = s;
                    cNow = cA;
                end
                if cc < cyc(iN)               % + and - steps differ: back to the cycle start before the next one
                    [~, d] = steerBack(m, ax, cam, o, cPrime, live);
                    if d ~= 0, lastDir = d; end
                    [cNow, q] = cam.spot(o.nAvg);
                    if ~q.ok, error('stepSizeStudy:spot', 'spot lost: %s', q.msg); end
                end
            end
        catch err
            if ~strcmp(err.identifier, 'stepSizeStudy:spot'), rethrow(err); end
            fprintf(2, ['   N = %d: %s. Steering back; this size and the bigger ones are skipped on this axis ' ...
                '(beam blocked or clipped, e.g. by the iris).\n'], N, err.message);
            rows(rows(:, 1) == N, :) = [];
            skipped(iN:end) = true;
            lost(iN) = true;
            % if the camera cannot see the spot: first back by counter (close, not
            % exact), look around a little if needed; then steer back exactly
            [~, q] = cam.spot(o.nAvg);
            if ~q.ok
                m.moveTo(cnt0);
                pause(o.settle_s);
                [~, q] = cam.spot(o.nAvg);
            end
            for t = [-0.1 -0.1 0.3 0.1]                  % -> -10%, -20%, +10%, +20% of N
                if q.ok, break; end
                m.moveBy(round(t * N) * unit);
                pause(o.settle_s);
                [~, q] = cam.spot(o.nAvg);
            end
            if ~q.ok
                error('stepSizeStudy:lost', ['%s %s: the spot was lost at N = %d and not found again near the ' ...
                    'start counters %s. Find the beam by hand, then run again.'], m.name, axName(ax), N, mat2str(cnt0));
            end
            returned(iN) = steerBack(m, ax, cam, o, c0, live);
            break
        end
        returned(iN) = steerBack(m, ax, cam, o, c0, live);
        sel = rows(:, 1) == N;
        fprintf('   N = %4d: mean |shift| %.4f px/step, brightness %.0f-%.0f%%, shape %.0f-%.0f%%, back within %.2f px\n', ...
            N, mean(sqrt(sum(rows(sel, 4:5).^2, 2))) / N, min(rows(sel, 6)), max(rows(sel, 6)), ...
            min(rows(sel, 7)), max(rows(sel, 7)), returned(iN));
    end
catch errAxis
    % keep the sizes finished so far; the one in progress is incomplete
    stopError = errAxis.message;
    rows(rows(:, 1) == N, :) = [];
    if iN >= 1, skipped(iN:end) = true; end
    fprintf(2, '   STOPPED during N = %d: %s\n', N, stopError);
    if isempty(rows), rethrow(errAxis); end
end
if isempty(rows), error('stepSizeStudy:spot', '%s %s: no move size could be measured.', m.name, axName(ax)); end

% direction of a + move on the camera, from all moves
S = rows(:, 2);
F = rows(:, 3) == 1;
u = sum(rows(:, 4:5) .* S, 1);
u = u / norm(u);
along = (rows(:, 4:5) * u') .* S;                   % px moved in the commanded direction

kinds = {'+ first', '+ again', '- first', '- again'};
sel = {S > 0 & F, S > 0 & ~F, S < 0 & F, S < 0 & ~F};
pxPerStep = nan(numel(Ns), 4);
pxStd = nan(numel(Ns), 4);
allPx = nan(numel(Ns), 2);                          % all + moves, all - moves (for the json table)
for iN = 1:numel(Ns)
    isN = rows(:, 1) == Ns(iN);
    for j = 1:4
        v = along(isN & sel{j});
        if isempty(v), continue; end
        pxPerStep(iN, j) = mean(v) / Ns(iN);
        pxStd(iN, j) = std(v) / Ns(iN);
    end
    allPx(iN, :) = [mean(along(isN & S > 0)), mean(along(isN & S < 0))] / Ns(iN);
end
fitPerStep = nan(1, 4);
fitOffset = nan(1, 4);
for j = 1:4
    x = rows(sel{j}, 1);
    if numel(unique(x)) >= 2
        p = polyfit(x, along(sel{j}), 1);
        fitPerStep(j) = p(1);
        fitOffset(j) = p(2);
    end
end

r = struct();
r.mirror = m.name;
r.axis = axName(ax);
r.channel = m.channels(ax);
r.stepList = Ns;
r.kinds = kinds;
r.pxPerStep = pxPerStep;                 % rows = N, columns = kinds
r.pxStd = pxStd;
r.uradPerStep = pxPerStep * uradPerPx;
r.fitPerStep_px = fitPerStep;            % shift = offset + perStep * N, per kind
r.fitOffset_px = fitOffset;
r.fitPerStep_urad = fitPerStep * uradPerPx;
r.fitOffset_urad = fitOffset * uradPerPx;
r.uradPerPx = uradPerPx;
r.tableUrad = allPx * uradPerPx;         % rows = N: [all + moves, all - moves] urad/step (json table)
r.skipped = skipped;
r.lost = lost;
r.brightRange = nan(1, numel(Ns));       % per N: max - min brightness (% of that N's start)
r.shapeDrop = nan(1, numel(Ns));         % per N: how much worse the shape got at worst (%)
for iN = 1:numel(Ns)
    b = rows(rows(:, 1) == Ns(iN), 6);
    if ~isempty(b), r.brightRange(iN) = max(b) - min(b); end
    sh = rows(rows(:, 1) == Ns(iN), 7);
    if ~isempty(sh), r.shapeDrop(iN) = max(0, 100 - min(sh)); end
end
r.cameraDir = u;
r.moves = rows;                          % [N sign first dx dy brightness% shape%]
r.brightness = rows(:, 6);
r.returnErr_px = returned;
r.stopError = stopError;                 % '' = the axis ran to the end
end

function [err, lastSign] = steerBack(m, ax, cam, o, c0, live)
% Steer the spot back to c0 with this axis. lastSign = direction of the
% last move it made (0 if none), so "first"/"again" stays right.
axName = 'xy';
if ~isempty(live)
    live.label = 'steering back';
    live.setTarget(c0);
end
ret = steerMirrorToSpot(m, c0, struct('axes', axName(ax), 'camera', cam, 'tol_px', o.returnTol_px, ...
    'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', 'plot', false, 'verbose', false, 'live', false));
err = ret.finalDist_px;
lastSign = 0;
if ~isempty(ret.trace), lastSign = sign(ret.trace(end, 2)); end
noteReturn(ret, o.returnTol_px, 'the start');            % a small miss is only a comment
end

% =====================================================================
function saveResults(outDir, res, o, txt)
% (over)write the results so far: a crash later loses nothing finished
if isempty(outDir), return; end
settings = rmfield(o, 'camera'); %#ok<NASGU>
save(fullfile(outDir, 'stepSizeStudy.mat'), 'res', 'settings');
fid = fopen(fullfile(outDir, 'summary.txt'), 'w');
if fid >= 0, fprintf(fid, '%s', txt); fclose(fid); end
end

function k = tableAt(N, K, n)
% urad/step at a move of n steps from one table column, as PiezoMirror
% does it: linear between the sizes with a number, the nearest one outside
ok = isfinite(K(:)');
N = N(ok); K = K(ok);
n = min(max(n, N(1)), N(end));
if isscalar(N), k = K; else, k = interp1(N, K(:)', n, 'linear'); end
end

function line = returnToMiddle(m, ax, cam, o, live)
% Steer the spot to the middle of the camera (centreTarget, or the
% sensor's centre) with one mirror axis. With one axis only the offset
% along its path can be removed; the rest is reported.
axName = 'xy';
target = double(o.centreTarget(:)');
if isempty(target), target = [(cam.width + 1) / 2, (cam.height + 1) / 2]; end
try
    if ~isempty(live)
        live.section(sprintf('back to the middle with %s %s', m.name, axName(ax)));
        live.label = 'back to the middle of the camera';
        live.setTarget(target);
    end
    ret = steerMirrorToSpot(m, target, struct('axes', axName(ax), 'camera', cam, 'tol_px', o.centreTol_px, ...
        'maxStep', 2000, 'maxNetSteps', 40000, 'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', ...
        'plot', false, 'verbose', false, 'live', false));
    line = sprintf('end: %s %s brought the spot to (%.1f, %.1f) px, %.2f px from the middle (%.1f, %.1f): %s', ...
        m.name, axName(ax), ret.finalSpot, ret.finalDist_px, target, ret.reason);
catch err
    line = sprintf('end: could not bring the spot to the middle with %s %s: %s', m.name, axName(ax), err.message);
end
fprintf('\n%s\n', line);
end

function txt = report(res, o, cam, t0, uradPerPx, centreLine, stopLine, endLine)
L = {};
L{end+1} = sprintf('\n==== step-size study  %s ====', t0);
if ~isempty(stopLine), L{end+1} = stopLine; end
L{end+1} = sprintf('camera %s, exposure %.3g ms, f = %g mm, pixel %.3g um => 1 px = %.3g urad mirror tilt', ...
    cam.serial, cam.exposure_ms, o.focal_mm, o.pixel_um, uradPerPx);
if ~isempty(centreLine), L{end+1} = centreLine; end
if ~isempty(endLine), L{end+1} = endLine; end
L{end+1} = sprintf(['per N: one -N move, then (+N +N -N -N) x %s (spot steered back between cycles).  ' ...
    '"first" = right after a direction change, "again" = same direction as before.'], mat2str(o.cycles));
for k = 1:numel(res)
    r = res(k);
    L{end+1} = ''; %#ok<AGROW>
    L{end+1} = sprintf('%s %s (ch%d): urad of mirror tilt per step (px/step on the camera)', r.mirror, r.axis, r.channel); %#ok<AGROW>
    L{end+1} = sprintf('  %6s  %18s  %18s  %18s  %18s', 'N', r.kinds{:}); %#ok<AGROW>
    for iN = 1:numel(r.stepList)
        cells = arrayfun(@(j) sprintf('%.3f (%.4f)', r.uradPerStep(iN, j), r.pxPerStep(iN, j)), 1:4, 'UniformOutput', false);
        L{end+1} = sprintf('  %6d  %18s  %18s  %18s  %18s', r.stepList(iN), cells{:}); %#ok<AGROW>
    end
    L{end+1} = '  fit  shift = offset + perStep * N:'; %#ok<AGROW>
    for j = 1:4
        L{end+1} = sprintf('    %-8s perStep %.3f urad (%.4f px), offset %+6.1f urad (%+.2f px = %+.0f steps)', ...
            r.kinds{j}, r.fitPerStep_urad(j), r.fitPerStep_px(j), r.fitOffset_urad(j), r.fitOffset_px(j), ...
            r.fitOffset_px(j) / r.fitPerStep_px(j)); %#ok<AGROW>
    end
    meas = find(any(isfinite(r.pxPerStep), 2));
    small = r.pxPerStep(meas(1), :); big = r.pxPerStep(meas(end), :);
    L{end+1} = sprintf('  N = %d vs N = %d: per-step size differs by %+.0f%% (+ again), %+.0f%% (- again), %+.0f%% (+ first), %+.0f%% (- first)', ...
        r.stepList(meas(1)), r.stepList(meas(end)), 100 * (small(2) / big(2) - 1), 100 * (small(4) / big(4) - 1), ...
        100 * (small(1) / big(1) - 1), 100 * (small(3) / big(3) - 1)); %#ok<AGROW>
    L{end+1} = sprintf('  +/- ratio by N (again moves): %s', sprintf('%.2f  ', r.pxPerStep(:, 2) ./ r.pxPerStep(:, 4))); %#ok<AGROW>
    allB = r.brightness;
    flag = '';
    if max(allB) - min(allB) > 15, flag = '  <- changed a lot: beam clipped? (open the iris for calibrations)'; end
    L{end+1} = sprintf('  brightness %.0f-%.0f%%, back to start within %.2f px%s', min(allB), max(allB), ...
        max(r.returnErr_px), flag); %#ok<AGROW>
    if any(r.lost)
        L{end+1} = sprintf('  N = %s lost the spot (beam blocked?); bigger sizes not measured on this axis', ...
            mat2str(r.stepList(r.lost))); %#ok<AGROW>
    end
    if any(r.skipped & ~r.lost)
        L{end+1} = sprintf('  not measured: N = %s', mat2str(r.stepList(r.skipped & ~r.lost))); %#ok<AGROW>
    end
    L{end+1} = sprintf('  brightness change per N [%%]: %s', sprintf('%.0f  ', r.brightRange)); %#ok<AGROW>
    L{end+1} = sprintf('  shape got worse per N [%%]:   %s', sprintf('%.0f  ', r.shapeDrop)); %#ok<AGROW>
end
% the json line per mirror (all + / all - moves of each size)
L{end+1} = '';
L{end+1} = '"uradPerStepByMoveSize" for the setup json (urad of mirror tilt per step, all moves of each size):';
mirrors = unique({res.mirror}, 'stable');
for k = 1:numel(mirrors)
    rx = res(strcmp({res.mirror}, mirrors{k}) & strcmp({res.axis}, 'x'));
    ry = res(strcmp({res.mirror}, mirrors{k}) & strcmp({res.axis}, 'y'));
    if isempty(rx) || isempty(ry)
        L{end+1} = sprintf('  %-6s only one axis measured: no json line yet', mirrors{k}); %#ok<AGROW>
        continue
    end
    % one row per step size; each axis keeps its own reliable sizes. Where an
    % axis was clipped (brightness / shape changed too much) or not measured,
    % it gets the value of its nearest reliable size.
    T = [rx.tableUrad, ry.tableUrad];                % N x [x+ x- y+ y-]
    good = false(2, numel(rx.stepList));
    rr = {rx, ry};
    for a = 1:2
        r = rr{a};
        measured = all(isfinite(r.tableUrad), 2)';
        clipped = measured & (r.brightRange > o.maxBrightChange | r.shapeDrop > o.maxShapeDrop);
        good(a, :) = measured & ~clipped;
        if any(clipped)
            L{end+1} = sprintf(['  %-6s %s: N = %s clipped (the brightness changed by more than %d%% or the shape got ' ...
                'more than %d%% worse)'], mirrors{k}, r.axis, mat2str(r.stepList(clipped)), ...
                o.maxBrightChange, o.maxShapeDrop); %#ok<AGROW>
        end
    end
    if ~all(any(good, 2))
        noAxis = 'xy';
        L{end+1} = sprintf('  %-6s no reliable size on %s: no json line', mirrors{k}, noAxis(~any(good, 2)')); %#ok<AGROW>
        continue
    end
    N = rx.stepList;
    filled = {};
    for a = 1:2
        cols = 2 * a - 1:2 * a;
        okN = find(good(a, :));
        for i = find(~good(a, :))
            [~, j] = min(abs(log(N(okN)) - log(N(i))));    % nearest reliable size (ties: the smaller)
            T(i, cols) = T(okN(j), cols);
            filled{end + 1} = sprintf('%s %d = %d', rr{a}.axis, N(i), N(okN(j))); %#ok<AGROW>
        end
    end
    note = ['stepSizeStudy ' t0];
    if ~isempty(filled)
        note = [note '; clipped or not measured, value of the nearest size: ' strjoin(filled, ', ')];
        L{end+1} = sprintf('  %-6s %s', mirrors{k}, ['nearest-size values used: ' strjoin(filled, ', ')]); %#ok<AGROW>
    end
    lst = @(v) ['[' strjoin(arrayfun(@(a) sprintf('%.4f', a), v, 'UniformOutput', false), ', ') ']'];
    L{end+1} = sprintf(['  %-6s "uradPerStepByMoveSize":{"steps":[%s], "xPlus":%s, "xMinus":%s, ' ...
        '"yPlus":%s, "yMinus":%s, "note":"%s"}'], mirrors{k}, ...
        strjoin(arrayfun(@(a) sprintf('%d', a), N, 'UniformOutput', false), ', '), ...
        lst(T(:, 1)), lst(T(:, 2)), lst(T(:, 3)), lst(T(:, 4)), note); %#ok<AGROW>
    % the plain pair (used where the table is not), = the table at 500 steps
    u = arrayfun(@(c) tableAt(N, T(:, c), 500), 1:4);
    L{end+1} = sprintf('  %-6s "uradPerStep":[[%.4f, %.4f], [%.4f, %.4f]]   (the table at 500 steps)', mirrors{k}, u); %#ok<AGROW>
end
L{end+1} = '';
txt = sprintf('%s\n', L{:});
end

function f = plotStudy(res)
n = numel(res);
f = figure('Name', 'step-size study', 'Color', 'w', 'Position', [100 100 360 * n 420]);
tl = tiledlayout(f, 1, n, 'TileSpacing', 'compact');
style = {'bo-', 'bs--', 'ro-', 'rs--'};
for k = 1:n
    r = res(k);
    a = nexttile(tl);
    for j = 1:4
        errorbar(a, r.stepList, r.uradPerStep(:, j), r.pxStd(:, j) * r.uradPerPx, ...
            style{j}, 'MarkerFaceColor', style{j}(1), 'LineWidth', 1);
        hold(a, 'on');
    end
    set(a, 'XScale', 'log', 'XTick', r.stepList);
    grid(a, 'on');
    yl = ylim(a); ylim(a, [0 max(yl(2), 0.1)]);
    xlabel(a, 'steps per move (N)');
    ylabel(a, 'urad mirror tilt per step');
    title(a, sprintf('%s %s', r.mirror, r.axis), 'Interpreter', 'none');
    if k == 1, legend(a, r.kinds, 'Location', 'best'); end
end
end

% =====================================================================
function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function v = shapeOf(q)
% roundness x evenness of a spot measurement (1 = round and even)
s = q.symmetry;
if ~isfinite(s), s = 1; end
v = max(q.roundness, 0) * max(s, 0);
end

function o = defaults(opts)
o = struct('mirrors', {{'sted1', 'sted2'}}, 'stepList', [50 100 200 500 1000 2000], 'cycles', [4 4 4 4 2 2], 'settle_s', 0.3, ...
    'nAvg', 3, 'focal_mm', 200, 'pixel_um', [], 'telescopeMag', 1, 'exposure_ms', [], 'camera', [], ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'outDir', 'C:\lab\piezoMirrorCalibration', 'live', true, ...
    'plot', true, 'returnTol_px', 0.5, 'maxBrightChange', 15, 'maxShapeDrop', 10, 'lostShapeDrop', 50, ...
    'centreWith', 'sted1', 'centreTarget', [], 'centreTol_px', 0.5);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('stepSizeStudy:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
if ~isscalar(o.cycles) && numel(o.cycles) ~= numel(o.stepList)
    if isfield(opts, 'stepList') && ~isfield(opts, 'cycles')
        o.cycles = 4 * ones(1, numel(o.stepList));
        o.cycles(o.stepList >= 1000) = 2;
    else
        error('stepSizeStudy:opts', 'cycles must be one number or one per stepList entry.');
    end
end
end
