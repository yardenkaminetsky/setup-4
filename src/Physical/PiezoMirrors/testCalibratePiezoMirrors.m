function ok = testCalibratePiezoMirrors()
% testCalibratePiezoMirrors - offline test of calibratePiezoMirrors with
% dummy KIM101s and a dummy camera. A small model makes + and - steps
% different per channel and maps each channel to a direction on the
% camera; the calibration must recover those numbers and bring the spot
% back. No hardware is touched.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

% ---- model: px per step, counter going up (kUp) / down (kDown), per channel
kUp   = [0.060 0.055 0.050 0.058];
kDown = [0.050 0.060 0.045 0.050];
dirs  = [-1 0.05; 0.02 1; 0.95 0.2; -0.1 1];          % camera direction per channel
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
centre = [720 541];
tilt = zeros(1, 4);
last = zeros(1, 4);
endStop = inf(1, 4);      % counter beyond which a channel stops moving the mirror
lostAbove = inf(1, 4);    % counter beyond which the beam is lost (clipped)
boost = false;            % true: the first 10 steps after a direction change move 2.5x
lastDir = zeros(1, 4);
ctrl = [];

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true), ...
                   struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'invert', [true false]), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4]), ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2])};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;

cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1));
base = struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', tmp, 'plot', true, 'json', [], ...
    'centreWith', '');                                % centring first: tested in section 5

% ---- 1. both STED mirrors
o = base; o.mirrors = {'sted1', 'sted2'};
cal = calibratePiezoMirrors(o);
s1 = cal(1); s2 = cal(2);
% sted1 x is inverted: mirror +x = ch1 counter DOWN
check(near(s1.pxPerStep(1, :), [kDown(1) kUp(1)], 0.01), 'sted1 x (inverted): + and - px/step recovered');
check(near(s1.pxPerStep(2, :), [kUp(2) kDown(2)], 0.01), 'sted1 y: + and - px/step recovered');
check(near(s2.pxPerStep, [kUp(3) kDown(3); kUp(4) kDown(4)], 0.01), 'sted2 x, y: px/step recovered');
uradPerPx = 3.45 / 200e3 * 1e6 / 2;
check(near(s2.uradPerStep, s2.pxPerStep * uradPerPx, 1e-9), 'urad/step = px/step * pixel / f / 2');
check(abs(dot(s1.axis(1).cameraDir, dirs(1, :)) + 1) < 0.01, 'sted1 +x moves the spot opposite to ch1');
check(abs(dot(s2.axis(1).cameraDir, dirs(3, :)) - 1) < 0.01, 'sted2 +x moves the spot along ch3');
expDrift = 5 * 500 * (kUp(3) - kDown(3)) / mean([kUp(3) kDown(3)]);
check(abs(s2.axis(1).drift_steps - expDrift) < 0.03 * expDrift, ...
    sprintf('sted2 x drift after cycles = %.0f steps (model %.0f)', s2.axis(1).drift_steps, expDrift));
retErr = [s1.axis.returnErr_px s2.axis.returnErr_px];
check(all([s1.axis.returnOk s2.axis.returnOk]) && all(retErr <= 0.5), ...
    sprintf('each axis steered back to its start (worst %.2f px)', max(retErr)));
check(norm(spot() - centre) < 1.2, 'model spot back near the very start (4 axes x 0.3 px)');
check(all([s1.axis.sideways s2.axis.sideways] < 0.01), 'sideways wobble ~0 for straight moves');
check(abs(s1.xyAngle_deg - acosd(abs(dot(dirs(1, :), dirs(2, :))))) < 1, ...
    sprintf('sted1 x-y angle on the camera %.1f deg', s1.xyAngle_deg));
d = dir(fullfile(tmp, '*', 'calibration.mat'));
check(~isempty(d) && isfile(fullfile(d(1).folder, 'summary.txt')) && isfile(fullfile(d(1).folder, 'calibration.png')), ...
    'results saved (.mat, .txt, .png)');
lf = findall(groot, 'Type', 'figure', 'Name', 'PIM1 calibration: camera');
check(~isempty(lf) && isempty(cam.onSpot), 'live camera window shown, camera hook removed afterwards');
br = [s1.axis.brightness s2.axis.brightness];
check(all(abs(br(:) - 100) < 5) && all([s2.axis.radius_px] > 4, 'all'), ...
    sprintf('brightness recorded and steady in the model (%.0f-%.0f%%)', min(br(:)), max(br(:))));
if ~isempty(lf), exportgraphics(lf(1), fullfile(tmp, 'live.png')); end
close all

% ---- 2. a mirror the camera does not see -> clear error, counter restored
o = base; o.mirrors = {'green1'}; o.cycles = 2; o.plot = false; o.outDir = '';
g = PiezoMirrors.get('green1');
p0 = g.getPosition();
check(throws(@() calibratePiezoMirrors(o), 'calibratePiezoMirrors:noMotion'), 'mirror not seen by the camera: noMotion error');
check(isequal(g.getPosition(), p0), 'its counter is put back');

% ---- 3. unknown option
check(throws(@() calibratePiezoMirrors(struct('stepz', 5, 'camera', cam)), 'calibratePiezoMirrors:opts'), 'unknown option refused');

% ---- 4. steerMirrorToSpot
m2 = PiezoMirrors.get('sted2');
tgt = spot();
m2.moveBy([3000 0]);                                   % ~150 px away
so = struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', tmp, 'plot', true, 'verbose', false);
r = steerMirrorToSpot(m2, tgt, so);
check(r.ok && norm(spot() - tgt) <= 0.35, sprintf('x steered back from %.0f px (%d moves, %.2f px left)', ...
    norm(r.startSpot - tgt), size(r.trace, 1), r.finalDist_px));
ds = dir(fullfile(tmp, 'steer_sted2_*'));
check(~isempty(ds) && all(cellfun(@(f) isfile(fullfile(ds(1).folder, ds(1).name, f)), ...
    {'steer.mat', 'spot_before.png', 'spot_after.png', 'steer.png'})), 'steer results saved');
check(~isempty(findall(groot, 'Type', 'figure', 'Name', 'steer sted2: camera')), 'steering shows its own live window');
close all

so.outDir = ''; so.plot = false; so.live = false;
m2.moveBy([800 -600]);
sxy = so; sxy.axes = 'xy';
r = steerMirrorToSpot('sted2', tgt, sxy);
check(r.ok && norm(spot() - tgt) <= 0.35, sprintf('x and y steered back (%d moves)', size(r.trace, 1)));

m2.moveBy([0 400]);
r = steerMirrorToSpot(m2, tgt, so);                     % x only: cannot remove a y offset
check(~r.ok && startsWith(r.reason, 'closest'), 'x alone cannot remove a y offset, and says so');
r = steerMirrorToSpot(m2, tgt, sxy);
check(r.ok, 'xy then reaches it');

% like the real sted2 on 25-Nov: small moves right after a reversal move 2.5x more
boost = true;
m2.moveBy([700 -600]);
r = steerMirrorToSpot(m2, tgt, sxy);
check(r.ok && size(r.trace, 1) <= 40, sprintf('reversal-boosted mirror: xy converges in %d moves (%.2f px)', ...
    size(r.trace, 1), r.finalDist_px));
m2.moveBy([0 900]);
r = steerMirrorToSpot(m2, tgt, so);
r2 = steerMirrorToSpot(m2, tgt, sxy);
check(r2.ok, sprintf('boosted: x alone stops cleanly (%s), xy finishes (%d moves)', r.reason, size(r2.trace, 1)));
boost = false;

r = steerMirrorToSpot(PiezoMirrors.get('green1'), tgt + [10 0], so);
check(~r.ok && contains(r.reason, 'does not move the spot'), 'axis that does not move the spot: stops');

sb = so; sb.maxNetSteps = 500;
m2.moveBy([3000 0]);
r = steerMirrorToSpot(m2, tgt, sb);
check(~r.ok && contains(r.reason, 'maxNetSteps') && abs(r.endCounter(1) - r.startCounter(1)) <= 500, ...
    'stops at the maxNetSteps budget');
r = steerMirrorToSpot(m2, tgt, so);
check(r.ok, 'and reaches it with the default budget');

% an actuator that hits an end stop on the way: stops instead of pushing on
p3 = ctrl.getPosition(3);
endStop(3) = p3 + 300;
far = spot() + 2000 * kUp(3) * dirs(3, :);
r = steerMirrorToSpot(m2, far, so);
check(~r.ok && contains(r.reason, 'as expected'), sprintf('end stop detected: %s', r.reason));
check(ctrl.getPosition(3) - p3 < 6000, 'and it did not keep pushing');
endStop(3) = inf;
last(3) = min(last(3), p3 + 300);
spot();
r = steerMirrorToSpot(m2, tgt, sxy);
check(r.ok, 'back to the target after the end-stop test');

% the beam is lost just past the + side (clipped): the + probe is undone, - is used
p3 = ctrl.getPosition(3);
m2.moveBy([60 0]);
lostAbove(3) = p3 + 100;
r = steerMirrorToSpot(m2, tgt, so);
lostAbove(3) = inf;
check(r.ok, sprintf('probe that loses the spot is undone, the other way works (%d moves)', size(r.trace, 1)));

r = steerMirrorToSpot('sted2', [], struct('axes', 'xy', 'camera', cam, 'calDir', tmp, 'outDir', '', 'live', false, ...
    'settle_s', 0, 'nAvg', 1, 'verbose', false));
check(isequal(r.target, s2.axis(1).centroids(1, :)) && r.ok, 'default target = spot before the latest calibration');
check(throws(@() steerMirrorToSpot('sted2', [], struct('camera', cam, 'calDir', fullfile(tmp, 'none'))), ...
    'steerMirrorToSpot:target'), 'no calibration found: clear error');

% ---- 5. centre first: sted1 brings the spot to the camera centre, then sted2 is calibrated there
mid = [(cam.width + 1) / 2, (cam.height + 1) / 2];
PiezoMirrors.get('sted1').moveBy([-1500 1200]);       % spot ~100 px off the centre
spot();
o = base; o.mirrors = {'sted2'}; o.cycles = 2; o.plot = false; o.outDir = tmp; o.centreWith = 'sted1';
c5 = calibratePiezoMirrors(o);
d = dir(fullfile(tmp, '*', 'calibration.mat'));
[~, iNew] = max([d.datenum]);
txt = fileread(fullfile(d(iNew).folder, 'summary.txt'));
check(norm(c5.axis(1).centroids(1, :) - mid) <= 1 && contains(txt, 'sted1 first centred the spot') && ...
    near(c5.pxPerStep, [kUp(3) kDown(3); kUp(4) kDown(4)], 0.01), ...
    sprintf('sted1 centred the spot first (%.2f px from the centre), sted2 then calibrated', ...
    norm(c5.axis(1).centroids(1, :) - mid)));
PiezoMirrors.get('sted1').moveBy([800 0]);            % spot off the centre again
check(throws(@() calibratePiezoMirrors(setfield(o, 'centreWith', 'green1')), 'calibratePiezoMirrors:centre'), ...
    'a centring mirror that cannot move the spot: clear error before any test move');
close all

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function p = spot()
        raw = ctrl.getPosition(1:4);
        cnt = min(raw, endStop);
        dlt = cnt - last;
        stp = max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        for ch = find(dlt ~= 0)
            sg = sign(dlt(ch));
            if boost && sg ~= lastDir(ch)
                extra = 1.5 * min(abs(dlt(ch)), 10);
                if sg > 0, stp(ch) = stp(ch) + extra * kUp(ch); else, stp(ch) = stp(ch) - extra * kDown(ch); end
            end
            lastDir(ch) = sg;
        end
        tilt = tilt + stp;
        last = cnt;
        p = centre + tilt * dirs;
        if any(raw > lostAbove), p = [5 5]; end     % beam gone: only an edge glint
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function tf = near(a, b, relTol)
tf = all(abs(a(:) - b(:)) <= relTol * abs(b(:)) + 1e-12);
end

function tf = throws(f, id)
tf = false;
try
    f();
catch err
    tf = strcmp(err.identifier, id);
    if ~tf, fprintf('        (got %s: %s)\n', err.identifier, err.message); end
end
end
