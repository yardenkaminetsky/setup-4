function ok = testFindSpot()
% testFindSpot - offline test of findSpot and of the stray-light check in
% ThorlabsCamera.spotCentroid. Dummy KIM101 and dummy camera; the beam
% starts off the camera, with diagonal bands of stray light on the
% sensor (like the real camera on 29-Nov). No hardware.

nFail = 0; nPass = 0;
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

kUp   = [0.060 0.055];
kDown = [0.045 0.050];
dirs  = [-1 0.05; 0.02 1];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
start = [1620 541];          % 180 px beyond the right edge of the 1440 px sensor
stray = 15;                  % stray light, counts per ms (a patch top left)
tilt = zeros(1, 2);
last = zeros(1, 2);

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true)};
cfg.mirrors = {struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [1 2])};
PiezoMirrors.init(cfg);
m = PiezoMirrors.get('sted2');
ctrl = m.controller;
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 5));
mid = [(cam.width + 1) / 2, (cam.height + 1) / 2];

% ---- 1. the spot detector: stray light alone is not a spot, a spot on top of it is
cam.setExposure(20);
[~, q] = cam.spot(1);
check(~q.ok && contains(q.msg, 'no compact spot'), sprintf('stray light at 20 ms rejected (SNR %.0f: %s)', q.snr, q.msg));
start = mid; tilt = zeros(1, 2); last = ctrl.getPosition(1:2);
cam.autoExpose(0.6);
[c, q] = cam.spot(1);
check(q.ok && norm(c - mid) < 1 && q.rimFrac < 0.01, sprintf('real spot with stray light accepted (rim %.3f, %.2f px, %s)', ...
    q.rimFrac, norm(c - mid), q.msg));
start = [1620 541]; tilt = zeros(1, 2); last = ctrl.getPosition(1:2);

% ---- 2. not within range: nothing found, mirror back at its start counter
p0 = m.getPosition();
r = findSpot('sted2', 'x', struct('camera', cam, 'settle_s', 0, 'range', 1500, 'live', false));
check(~r.found && isequal(m.getPosition(), p0) && all(~[r.tried{:, 2}]), ...
    sprintf('range 1500: not found, counter back to %s (%d positions tried)', mat2str(p0), size(r.tried, 1)));

% ---- 3. default range: found at the edge, nudged in, then x brings it to the middle
r = findSpot('sted2', 'x', struct('camera', cam, 'settle_s', 0));
pNow = spot();
check(r.found, sprintf('found after %d positions (offset %+d)', size(r.tried, 1), r.tried{end, 1}));
check(abs((pNow(1:2) - mid) * dirs(1, :)') <= 1, sprintf('x brought it to the middle along its path (%.2f px off, %s)', ...
    norm(pNow(1:2) - mid), r.steer.reason));
check(throws(@() findSpot('sted2', 'z', struct('camera', cam)), 'findSpot:axis'), 'bad axis refused');
check(throws(@() findSpot('sted2', 'x', struct('camera', cam, 'stepz', 1)), 'findSpot:opts'), 'unknown option refused');
close all

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function p = spot()
        cnt = ctrl.getPosition(1:2);
        dlt = cnt - last;
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        p = [start + tilt * dirs, 1, 1, 1, stray];
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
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
