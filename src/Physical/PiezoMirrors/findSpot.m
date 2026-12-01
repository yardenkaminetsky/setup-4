function res = findSpot(mirror, axisName, opts)
% findSpot - look for the beam when the camera does not see a real spot
% (beam off the camera, or blocked by an iris), by moving one mirror axis
% back and forth in growing steps around where it is now.
%
%   res = findSpot('sted2', 'x');
%   res = findSpot('sted2', 'x', struct('step', 300, 'range', 12000));
%
% Positions tried (step counter of that axis, relative to now):
%   0, +step, -step, +2*step, -2*step, ... up to +/- range,
% one camera frame each at a fixed exposure. Found = a compact spot; stray
% light or a diffraction pattern filling the picture does not count. A
% spot found at the sensor edge is nudged further the same way until it
% is well inside. Then the exposure is set automatically and (toMiddle)
% the same axis brings the spot as close to the middle of the camera as
% it can - one axis cannot remove an offset across its own path; the
% rest is reported. Not found: the axis goes back to its start counter.
% Close ThorCam first. Ctrl+C stops it (the mirror stays where it is).
%
% Options (struct, all optional):
%   step 500,  range 10000,  exposure_ms 5,  nAvg 1,  settle_s 0.3,
%   toMiddle true,  camera [],  json,  live true,
%   chunk 1000 (a move bigger than this is made as several moves of this size)
%
% res: found, spot, counterStart, counterEnd, tried {offset, found, message}
% per position, steer (steerMirrorToSpot's result when toMiddle).

if nargin < 2 || isempty(axisName), axisName = 'x'; end
if nargin < 3 || isempty(opts), opts = struct(); end
o = defaults(opts);
ax = find('xy' == lower(axisName(1)), 1);
if isempty(ax) || numel(axisName) ~= 1, error('findSpot:axis', 'axis must be ''x'' or ''y''.'); end
axisName = 'xy';
axisName = axisName(ax);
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

% ---------------- mirror ----------------
if isa(mirror, 'PiezoMirror')
    m = mirror;
else
    if isempty(PiezoMirrors.getInstanceIfExists()), PiezoMirrors.init(o.json, {mirror}); end
    m = PiezoMirrors.get(mirror);
end
live = [];
if o.live
    live = SpotLiveView(sprintf('find spot: %s %s', m.name, axisName));
    live.section('searching');
    live.wholeCamera = true;
    oldHook = cam.onSpot;
    cam.onSpot = @(img, c, q) live.update(img, c, q);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
end
unit = [0 0]; unit(ax) = 1;
cnt0 = m.getPosition();
offsets = [0, reshape([1; -1] * (o.step:o.step:o.range), 1, [])];
fprintf('\nfindSpot: %s %s from counter %s, steps of %d out to +/-%d, exposure %.3g ms\n', ...
    m.name, axisName, mat2str(cnt0), o.step, o.range, o.exposure_ms);

res = struct('found', false, 'spot', [NaN NaN], 'counterStart', cnt0, 'counterEnd', cnt0, ...
    'tried', {cell(0, 3)}, 'steer', []);
prev = 0;
for k = 1:numel(offsets)
    if k > 1
        if ~isempty(live), live.label = sprintf('%s %s at %+d steps', m.name, axisName, offsets(k)); end
        goTo(cnt0 + offsets(k) * unit);
        pause(o.settle_s);
    end
    [ok, c, msg] = look();
    if ~ok && startsWith(msg, 'spot within')          % at the sensor edge: nudge it further in
        % first the way the search was going; if the spot gets nearer the
        % edge (or disappears), turn around once
        dirn = sign(offsets(k) - prev);
        if dirn == 0, dirn = 1; end
        dPrev = edgeDist(c);
        turned = false;
        for t = 1:16
            m.moveBy(dirn * round(o.step / 2) * unit);
            pause(o.settle_s);
            [ok, c, msg] = look();
            if ok, break; end
            dNow = -inf;
            if startsWith(msg, 'spot within'), dNow = edgeDist(c); end
            if dNow < dPrev
                if turned, break; end
                dirn = -dirn; turned = true;
            else
                dPrev = dNow;
            end
        end
    end
    res.tried(end + 1, :) = {offsets(k), ok, msg};
    if ok
        fprintf('   %+6d steps: spot at (%.0f, %.0f) px\n', offsets(k), c);
        res.found = true;
        res.spot = c;
        break
    end
    fprintf('   %+6d steps: %s\n', offsets(k), msg);
    prev = offsets(k);
end

if ~res.found
    fprintf(2, 'No spot found within +/-%d steps. %s %s goes back to counter %s.\n', o.range, m.name, axisName, mat2str(cnt0));
    goTo(cnt0);
elseif o.toMiddle
    target = [(cam.width + 1) / 2, (cam.height + 1) / 2];
    if ~isempty(live)
        live.label = 'to the middle of the camera';
        live.setTarget(target);
    end
    ret = steerMirrorToSpot(m, target, struct('axes', axisName, 'camera', cam, 'tol_px', 0.5, ...
        'maxStep', 2000, 'maxNetSteps', 2 * o.range, 'settle_s', o.settle_s, 'nAvg', 3, 'outDir', '', ...
        'plot', false, 'verbose', false, 'live', false, 'chunk', o.chunk));
    res.steer = ret;
    res.spot = ret.finalSpot;
    fprintf('%s %s brought the spot to (%.1f, %.1f) px, %.1f px from the middle: %s\n', ...
        m.name, axisName, ret.finalSpot, ret.finalDist_px, ret.reason);
end
res.counterEnd = m.getPosition();
fprintf('%s counter %s -> %s\n', m.name, mat2str(cnt0), mat2str(res.counterEnd));
if ~isempty(live)
    live.done(ifelse(res.found, sprintf('found: spot at (%.0f, %.0f) px', res.spot), 'no spot found'));
end

    function d = edgeDist(c)
        d = min([c(1) - 1, c(2) - 1, cam.width - c(1), cam.height - c(2)]);
    end

    function goTo(target)
        % to a counter, in moves of at most `chunk` steps
        d = target - m.getPosition();
        while any(d ~= 0)
            p = sign(d) .* min(abs(d), o.chunk);
            m.moveBy(p);
            d = d - p;
        end
    end

    function [ok, c, msg] = look()
        % one frame at the search exposure; a candidate gets a proper exposure and a second look
        cam.setExposure(o.exposure_ms);
        [c, q] = cam.spot(o.nAvg);
        % candidates: a spot, a saturated one, one at the edge, or a faint hint
        % of light (SNR >= 2.5; background alone gives ~1): a longer exposure decides
        cand = q.ok || startsWith(q.msg, 'saturated') || startsWith(q.msg, 'spot within') || q.snr >= 2.5;
        if cand
            cam.autoExpose(0.6);
            [c, q] = cam.spot(3);
        end
        ok = q.ok;
        msg = q.msg;
        if ok, msg = 'spot'; end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function o = defaults(opts)
o = struct('step', 500, 'range', 10000, 'exposure_ms', 5, 'nAvg', 1, 'settle_s', 0.3, ...
    'toMiddle', true, 'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, 'live', true, 'chunk', 1000);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('findSpot:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
end
