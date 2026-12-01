function res = steerMirrorToSpot(mirror, target, opts)
% steerMirrorToSpot - move a PIM1 mirror until the beam spot on the camera
% is at a target position. Closed loop on the camera: neither the step
% counter nor the step size is trusted.
%
%   res = steerMirrorToSpot('sted2')                 % x axis, back to where the spot was
%                                                    % before sted2's latest calibration run
%   res = steerMirrorToSpot('sted2', [712.4 538.9])  % to a given spot position [px]
%   res = steerMirrorToSpot('sted2', [], struct('axes', 'xy'))
%
% Same set-up as calibratePiezoMirrors: camera in the focal plane of the
% f = 200 mm lens, beam on, ThorCam closed, camera not moved since the
% target was recorded. The spot position then depends only on the mirror
% tilts, so bringing it back to the target restores the tilt.
%
% How: one axis at a time. A first probe move (startStep) shows which way
% the axis moves the spot and how far per step. Then each move aims at the
% target: steps = remaining offset along that direction / px-per-step,
% using separate px-per-step for + and - moves, re-measured after every
% move. So unequal + and - steps or a changing step size are corrected as
% it goes. It aims at tol_px/2; success = within tol_px.
%
% It stops, leaving the mirror where it is and the reason in res.reason, if:
% the spot is lost, saturated or near the sensor edge (that last move is
% undone); the axis does not move the spot, or 3 moves in a row move it
% much less than expected or the wrong way; maxMoves is reached; or the
% next move would take the counter more than maxNetSteps from where it
% started. Ctrl+C also stops it.
%
% Options (struct, all optional):
%   axes         'x'      'x', 'y' or 'xy' (alternates until the target is reached)
%   tol_px       0.3      done when the spot is this close (0.3 px ~ 2.6 urad tilt)
%   startStep    200      size of the probe moves [steps]
%   maxStep      1000     largest single move
%   chunk        []       a move bigger than this is made as several moves of this
%                         size + the rest, without a camera look in between ([] = off)
%   maxMoves     150
%   maxNetSteps  10000    per axis, from the counter at the start
%   settle_s     0.3      nAvg 3      exposure_ms [] (= automatic with its own camera)
%   camera       []       ThorlabsCamera object, or a config struct for one
%   json         setup json for PiezoMirrors.init if not connected
%   calDir       'C:\lab\piezoMirrorCalibration'   where to look for the default target
%   outDir       calDir   where the trace, before/after images and plot go ('' = nowhere)
%   plot         true
%   verbose      true
%   model        []       res.model of an earlier call on the same mirror: skips the probe moves
%   stopFcn      []       @() true to stop before the next move (e.g. a STOP button)
%   live         true     live camera window while it runs (unless the camera already
%                         feeds one, e.g. inside calibratePiezoMirrors)
%   liveMoves    false    true: also show camera frames in that window while the
%                         mirror moves and settles (moves made non-blocking)
%
% res: ok (spot within tol_px), reason, target, targetSource, startSpot,
% finalSpot, finalDist_px, startCounter, endCounter, trace (one row per
% move: [axis steps counterX counterY spotX spotY distance]).

if nargin < 2, target = []; end
if nargin < 3 || isempty(opts), opts = struct(); end
o = defaults(opts);
if exist('ThorlabsCamera', 'class') ~= 8
    addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
end

% ---------------- mirror ----------------
if isa(mirror, 'PiezoMirror')
    m = mirror;
else
    name = char(mirror);
    if isempty(PiezoMirrors.getInstanceIfExists())
        PiezoMirrors.init(o.json, {name});
    end
    m = PiezoMirrors.get(name);
end

% ---------------- target ----------------
targetSource = 'given';
if isempty(target)
    [target, targetSource] = targetFromCalibration(o.calDir, m.name);
end
target = double(target(:)');

% ---------------- camera ----------------
if isa(o.camera, 'ThorlabsCamera')
    cam = o.camera;
    if ~isempty(o.exposure_ms), cam.setExposure(o.exposure_ms); end
else
    cam = ThorlabsCamera(o.camera);
    camCleanup = onCleanup(@() delete(cam)); %#ok<NASGU>
    if isempty(o.exposure_ms), cam.autoExpose(0.6); else, cam.setExposure(o.exposure_ms); end
end
live = [];
if o.live && isempty(cam.onSpot)
    live = SpotLiveView(sprintf('steer %s: camera', m.name));
    live.section(sprintf('%s -> target', m.name));
    live.setTarget(target);
    cam.onSpot = @(img, cc, qq) live.update(img, cc, qq);
    hookCleanup = onCleanup(@() restoreHook(cam)); %#ok<NASGU>
end
showCam = [];                            % liveMoves: frames shown while moving / settling
if o.liveMoves && ~isempty(cam.onSpot), showCam = cam; end

axisList = find(ismember('xy', lower(o.axes)));
if isempty(axisList), error('steerMirrorToSpot:opts', 'axes must be ''x'', ''y'' or ''xy''.'); end
axName = 'xy';
start = m.getPosition();
trace = zeros(0, 7);
moves = 0;
reason = '';

[c, q, img0] = cam.spotAuto(o.nAvg);
startSpot = c;
d = norm(c - target);
say('\n%s: spot at (%.2f, %.2f) px, target (%.2f, %.2f) px [%s]: %.2f px away. Counter %s.\n', ...
    m.name, c, target, targetSource, d, mat2str(start));
uAx = nan(2, 2);        % per axis: unit vector on the camera of a + move (learned)
kAx = nan(2, 2);        % per axis: [px per + step, px per - step] (learned)
if ~isempty(o.model)    % what an earlier call learned: no probe moves needed
    uAx = o.model.u;
    kAx = o.model.k;
end
if ~q.ok
    reason = ['spot not usable at the start: ' q.msg];
elseif isscalar(axisList)
    reason = searchAxis(axisList, inf);
else
    for pass = 1:8      % x and y in turn (at most 10 moves each per turn) until on target
        fatal = false;
        for ax = axisList
            if d <= o.tol_px / 2, break; end
            [reason, fatal] = searchAxis(ax, 10);
            if fatal, break; end
        end
        if fatal || d <= o.tol_px / 2, break; end
    end
end
[c, q, img1] = cam.spotAuto(o.nAvg);
if q.ok, d = norm(c - target); end

res = struct();
res.ok = q.ok && d <= o.tol_px;
if res.ok, reason = sprintf('spot within %.2f px of the target', d); end
if isempty(reason), reason = 'stopped'; end
res.reason = reason;
res.mirror = m.name;
res.axes = o.axes;
res.target = target;
res.targetSource = targetSource;
res.startSpot = startSpot;
res.finalSpot = c;
res.finalDist_px = d;
res.startCounter = start;
res.endCounter = m.getPosition();
res.trace = trace;
res.model = struct('u', uAx, 'k', kAx);   % pass back as opts.model to skip the probe next time

if res.ok
    say('DONE: %s after %d moves. Counter %s -> %s.\n', reason, moves, mat2str(start), mat2str(res.endCounter));
elseif q.ok && d <= 2          % a small miss is only a comment (see noteReturn)
    say('DONE (note: %.2f px from the target, aimed for %.2g px - fine) after %d moves. Counter %s -> %s.\n', ...
        d, o.tol_px, moves, mat2str(start), mat2str(res.endCounter));
else
    say('NOT REACHED: %s. Spot %.2f px from the target after %d moves. Counter %s -> %s.\n', ...
        reason, d, moves, mat2str(start), mat2str(res.endCounter));
    if numel(axisList) == 1 && startsWith(reason, 'closest')
        say('  The rest is off this axis''s path: try struct(''axes'', ''xy''), or another mirror moved.\n');
    end
end

% ---------------- save ----------------
if ~isempty(o.outDir)
    outDir = fullfile(o.outDir, sprintf('steer_%s_%s', m.name, datestr(now, 'yyyymmdd_HHMMSS')));
    mkdir(outDir);
    settings = rmfield(o, 'camera'); %#ok<NASGU>
    save(fullfile(outDir, 'steer.mat'), 'res', 'settings');
    full = 2^cam.bitDepth - 1;
    saveCrop(img0, [startSpot; target], fullfile(outDir, 'spot_before.png'), target, full);
    saveCrop(img1, [c; target], fullfile(outDir, 'spot_after.png'), target, full);
    if o.plot && ~isempty(trace)
        f = plotTrace(res, startSpot);
        exportgraphics(f, fullfile(outDir, 'steer.png'));
    end
    say('Saved to %s\n', outDir);
end

    % -----------------------------------------------------------------
    function [why, fatal] = searchAxis(ax, cap)
        % Drive the spot's offset ALONG this axis's direction to zero
        % (within tol_px/2, for margin). Learns the direction and the
        % px/step of + and - moves from its own moves, so unequal or
        % changing step sizes are corrected as it goes.
        why = '';
        fatal = false;
        if isnan(uAx(ax, 1))
            [why, fatal] = probe(ax);
            if fatal, return; end
        end
        gain = 1;
        odd = 0;
        ePrev = NaN;
        best = d;
        sinceBest = 0;
        nHere = 0;
        while true
            u = uAx(ax, :);
            e = (target - c) * u';                  % px still to go along a + move
            if abs(e) <= o.tol_px / 2
                if d > o.tol_px
                    why = sprintf('closest the %s axis gets: %.2f px', axName(ax), d);
                end
                return
            end
            if nHere >= cap, return; end            % xy: let the other axis have a turn
            if sinceBest >= 8                       % noise / step granularity: no further gain
                why = sprintf('stopped improving on the %s axis at %.2f px', axName(ax), d);
                return
            end
            % Crossed the target since the last move = overshoot: aim
            % shorter from now on. (Right after a reversal the first few
            % steps move the mirror more than later ones.)
            if ~isnan(ePrev)
                if sign(e) ~= sign(ePrev), gain = max(gain / 2, 0.2); else, gain = min(1, gain * 1.25); end
            end
            ePrev = e;
            if e > 0, k = kAx(ax, 1); else, k = kAx(ax, 2); end
            n = round(gain * e / k);
            n = max(-o.maxStep, min(o.maxStep, n));
            if n == 0, n = sign(e); end
            [ok, why, fatal, dc] = doMove(ax, n);
            if ~ok, return; end
            moved = dc * u';
            expected = n * k;
            if abs(expected) >= 1 && moved / expected < 0.2       % barely moved, or the wrong way
                odd = odd + 1;
                if odd >= 3
                    why = sprintf(['the %s axis no longer moves the spot as expected ' ...
                        '(3 moves in a row gave < 20%% of the expected shift)'], axName(ax));
                    fatal = true; return
                end
            else
                odd = 0;
            end
            nHere = nHere + 1;
            if abs(moved) >= 0.5 && sign(moved) == sign(n)        % px/step: learn from any measurable move
                j = 1 + (n < 0);
                kAx(ax, j) = min(max(moved / n, kAx(ax, j) / 4), 4 * kAx(ax, j));
            end
            if norm(dc) >= 2 && sign(moved) == sign(n)            % direction: only from clear moves
                un = sign(n) * dc / norm(dc);
                uAx(ax, :) = (u + un) / norm(u + un);
            end
            if d < best - 0.05, best = d; sinceBest = 0; else, sinceBest = sinceBest + 1; end
        end
    end

    function [why, fatal] = probe(ax)
        % First moves on an axis: find which way it moves the spot.
        % +S, -S, -S, so an axis at an end stop one way still gets
        % measured, and a probe that loses the spot (beam clipped that
        % way) is undone and the other direction is tried.
        why = '';
        fatal = false;
        for s = [1 -1 -1] * o.startStep
            [ok, why, fatal, dc] = doMove(ax, s, true);
            if fatal, return; end
            if ~ok, continue; end
            if norm(dc) >= 0.5
                uAx(ax, :) = sign(s) * dc / norm(dc);
                kAx(ax, :) = norm(dc) / abs(s);
                return
            end
        end
        why = sprintf('the %s axis does not move the spot (3 moves of %d steps, < 0.5 px each)', ...
            axName(ax), o.startStep);
        fatal = true;
    end

    function [ok, why, fatal, dc] = doMove(ax, n, soft)
        % soft: an unusable spot after the move is not fatal (the move is
        % undone and ok = false is returned).
        if nargin < 3, soft = false; end
        ok = false; why = ''; fatal = false; dc = [0 0];
        unit = [0 0]; unit(ax) = 1;
        if ~isempty(o.stopFcn) && o.stopFcn()
            why = 'stopped by the user'; fatal = true; return
        end
        if moves >= o.maxMoves
            why = sprintf('maxMoves = %d reached', o.maxMoves); fatal = true; return
        end
        cur = m.getPosition();
        if abs(cur(ax) + n - start(ax)) > o.maxNetSteps
            why = sprintf('next move (%+d) would take %s more than maxNetSteps = %d from its start counter', ...
                n, axName(ax), o.maxNetSteps);
            fatal = true; return
        end
        if ~isempty(live), live.label = sprintf('move %d: %s %+d steps', moves + 1, axName(ax), n); end
        movePieces(m, n * unit, o.chunk, showCam);
        moves = moves + 1;
        settle(o.settle_s, showCam);
        [cn, qn] = cam.spotAuto(o.nAvg);
        dn = norm(cn - target);
        p = m.getPosition();
        trace(end + 1, :) = [ax, n, p, cn, dn];
        say('   %3d  %s %+6d  counter %s  spot (%7.2f, %7.2f)  %7.2f px from target\n', ...
            moves, axName(ax), n, mat2str(p), cn, dn);
        if ~qn.ok
            movePieces(m, -n * unit, o.chunk, showCam);
            settle(o.settle_s, showCam);
            why = ['spot not usable: ' qn.msg ' (last move undone)'];
            say('        %s\n', why);
            [cb, qb] = cam.spotAuto(o.nAvg);
            if qb.ok, c = cb; d = norm(cb - target); end
            fatal = ~soft || ~qb.ok;
            return
        end
        dc = cn - c;
        c = cn;
        d = dn;
        ok = true;
    end

    function say(varargin)
        if o.verbose, fprintf(varargin{:}); end
    end
end

% =====================================================================
function movePieces(m, d, chunk, showCam)
% one move, or - bigger than chunk steps - several moves of chunk steps + the rest.
% showCam (a ThorlabsCamera with a live window hooked to it, option liveMoves):
% the moves run non-blocking and camera frames are shown meanwhile.
if nargin < 4, showCam = []; end
if isempty(chunk) || ~isfinite(chunk), chunk = inf; end
while any(d ~= 0)
    p = sign(d) .* min(abs(d), chunk);
    if isempty(showCam)
        m.moveBy(p);
    else
        m.startMoveBy(p);
        while m.isMoving()
            showCam.spot(1);                      % the camera's onSpot hook updates the live window
        end
    end
    d = d - p;
end
end

function settle(sec, showCam)
% wait sec seconds; with showCam, showing camera frames meanwhile
if isempty(showCam), pause(sec); return; end
t0 = tic;
while toc(t0) < sec
    showCam.spot(1);
end
end

function [t, src] = targetFromCalibration(calDir, name)
d = dir(fullfile(calDir, '*', 'calibration.mat'));
if isempty(d)
    error('steerMirrorToSpot:target', 'No calibration found in %s; give the target as [x y] px.', calDir);
end
[~, i] = sort({d.folder});
d = d(fliplr(i));                       % newest first (folders are yyyymmdd_HHMMSS)
for k = 1:numel(d)
    s = load(fullfile(d(k).folder, d(k).name), 'cal');
    j = find(strcmpi({s.cal.mirror}, name), 1);
    if ~isempty(j)
        t = s.cal(j).axis(1).centroids(1, :);
        [~, run] = fileparts(d(k).folder);
        src = sprintf('spot before %s''s calibration %s', name, run);
        return
    end
end
error('steerMirrorToSpot:target', 'No calibration of %s in %s; give the target as [x y] px.', name, calDir);
end

function saveCrop(img, pts, file, target, full)
% Crop around the spot and the target, brightness-scaled, target marked
% with a cross, enlarged 3x.
lo = floor(min(pts, [], 1)) - 40;
hi = ceil(max(pts, [], 1)) + 40;
xs = max(1, lo(1)):min(size(img, 2), hi(1));
ys = max(1, lo(2)):min(size(img, 1), hi(2));
sub = img(ys, xs);
sub = sub - median(img(:));
sub = min(max(sub / max(max(sub(:)), 1), 0), 1) .^ 0.5;      % sqrt: shows the dim wings too
tx = round(target(1)) - xs(1) + 1;
ty = round(target(2)) - ys(1) + 1;
rgb = repmat(sub, 1, 1, 3);
for k = -6:6
    for p = {[ty, tx + k], [ty + k, tx]}
        yy = p{1}(1); xx = p{1}(2);
        if yy >= 1 && yy <= size(rgb, 1) && xx >= 1 && xx <= size(rgb, 2) && abs(k) > 2
            rgb(yy, xx, :) = reshape([0 1 0], 1, 1, 3);
        end
    end
end
big = zeros(3 * size(rgb, 1), 3 * size(rgb, 2), 3);
for ch = 1:3, big(:, :, ch) = kron(rgb(:, :, ch), ones(3)); end
imwrite(big, file);
if nargin >= 5 && max(img(:)) >= 0.98 * full
    warning('steerMirrorToSpot:saturated', '%s: saturated pixels in this frame.', file);
end
end

function f = plotTrace(res, startSpot)
t = res.trace;
f = figure('Name', ['steer ' res.mirror], 'Color', 'w', 'Position', [100 100 900 380]);
tl = tiledlayout(f, 1, 2, 'TileSpacing', 'compact');
a1 = nexttile(tl);
semilogy(a1, 0:size(t, 1), [norm(startSpot - res.target); t(:, 7)], 'ko-', 'MarkerFaceColor', 'k');
grid(a1, 'on'); xlabel(a1, 'move'); ylabel(a1, 'distance to target [px]');
title(a1, res.reason, 'Interpreter', 'none', 'FontWeight', 'normal');
a2 = nexttile(tl);
plot(a2, [startSpot(1); t(:, 5)], [startSpot(2); t(:, 6)], '.-', 'Color', [0.5 0.5 0.5]); hold(a2, 'on');
plot(a2, startSpot(1), startSpot(2), 'ko', 'MarkerFaceColor', 'k');
plot(a2, res.target(1), res.target(2), 'g+', 'MarkerSize', 14, 'LineWidth', 2);
plot(a2, t(end, 5), t(end, 6), 'rs', 'MarkerFaceColor', 'r');
axis(a2, 'equal'); axis(a2, 'ij'); grid(a2, 'on');
xlabel(a2, 'camera x [px]'); ylabel(a2, 'camera y [px]');
title(a2, sprintf('%s: spot path (o start, + target, red end)', res.mirror), 'Interpreter', 'none', 'FontWeight', 'normal');
end

function restoreHook(cam)
if isvalid(cam), cam.onSpot = []; end
end

function o = defaults(opts)
o = struct('axes', 'x', 'tol_px', 0.3, 'startStep', 200, 'maxStep', 1000, ...
    'maxMoves', 150, 'maxNetSteps', 10000, 'settle_s', 0.3, 'nAvg', 3, 'exposure_ms', [], ...
    'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, 'calDir', 'C:\lab\piezoMirrorCalibration', ...
    'outDir', [], 'plot', true, 'verbose', true, 'live', true, 'model', [], 'stopFcn', [], 'chunk', [], ...
    'liveMoves', false);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('steerMirrorToSpot:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
if ~isfield(opts, 'outDir'), o.outDir = o.calDir; end
end
