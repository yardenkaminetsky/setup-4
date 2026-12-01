function ok = testAlignLaser()
% testAlignLaser - offline test of alignLaser: dummy KIM101 (sted1 on
% channels 1-2, sted2 on 3-4), dummy camera, and a model of the optics:
%   camera spot   = start + a1 + a2         (beam angle; a1, a2 = what each mirror adds)
%   beam at iris  = 3*a1 + 1*a2             (sted1 is further upstream)
%   brightness    = Gaussian in (beam at iris - iris centre)
% The aligned state (spot on the sensor centre AND beam through the iris
% centre) needs both mirrors; the routine must find it. No hardware.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

kUp   = [0.060 0.055 0.050 0.058];      % px per step, counter up / down, per channel
kDown = [0.050 0.060 0.045 0.050];
dirs  = [-1 0.05; 0.02 1; 0.95 0.2; -0.1 1];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
c0 = [700 560];                          % spot at the start
irisCentre = [-60 40];
sigma = 60;
irisRadius = inf;        % beyond this the iris blocks the beam completely
shapeMode = false;       % true: iris open - constant brightness, the spot's shape changes
ringMode = false;        % true: iris open - round core, the rings around it lopsided when off-centre
plateau = 0;             % > 0: flat-top brightness within this distance of the aperture centre
tilt = zeros(1, 4);
last = zeros(1, 4);
frames = 0;              % camera frames so far (to press STOP at a given frame)
stopAt = inf; stopKind = ''; liveForStop = []; cntAtStop = [];

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true)};
cfg.mirrors = { ...       % maxSingleMove 1000: the mirrors refuse any bigger move (checks the chunking)
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 1000), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 1000)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1));
centreSensor = [(cam.width + 1) / 2, (cam.height + 1) / 2];
[~, b0] = model();

% ring evenness on made-up pictures: core + ring, concentric / lopsided / a fan on one side
% (own random numbers: the alignment runs below see the same camera noise as without this)
rngKeep = rng; rng(7);
[Xs, Ys] = meshgrid(1:400, 1:400);
Rs = hypot(Xs - 200, Ys - 200); Ts = atan2(Ys - 200, Xs - 200);
core = 1000 * exp(-Rs.^2 / (2 * 6^2));
ring = 60 * exp(-(Rs - 30).^2 / (2 * 5^2));
noiseImg = 10 + 3 * randn(400);
e1 = ringOf(core + ring + noiseImg);
e2 = ringOf(core + ring .* (1 + 0.8 * cos(Ts - 1)) + noiseImg);
e3 = ringOf(core + 3 * ring .* exp(-(Ts + pi / 2).^2 / (2 * 0.5^2)) + noiseImg);   % fan of fringes above
e4 = ringOf(core + noiseImg);
rng(rngKeep);
check(e1 > 0.95 && e2 < 0.7 && e3 < 0.4 && (isnan(e4) || e4 > 0.9), ...
    sprintf('ring evenness: concentric %.2f, lopsided %.2f, fan on one side %.2f, no ring %.2f', e1, e2, e3, e4));

try
    res = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', tmp));
    check(true, 'steps up to 5000 made as moves of <= 1000 (the test mirrors refuse bigger ones)');
catch err
    check(false, sprintf('a move over 1000 steps was not split: %s', err.message));
    rethrow(err);
end
[p, b] = model();
check(norm(p - centreSensor) <= 1, sprintf('spot on the sensor centre (%.2f px off)', norm(p - centreSensor)));
check(b > 0.95, sprintf('light through the iris: %.2f -> %.3f of the maximum', b0, b));
check(res.ok && res.gain > 1.5, sprintf('reported gain x%.2f, stopped: %s', res.gain, res.stopReason));
check(all(abs(res.log(:, 4)) <= 5000) && max(abs(res.log(:, 4))) >= 3000, ...
    sprintf('steps start at 3000 and stay <= 5000 (largest %d)', max(abs(res.log(:, 4)))));
d = dir(fullfile(tmp, 'align_*'));
check(~isempty(d) && all(cellfun(@(f) isfile(fullfile(d(1).folder, d(1).name, f)), ...
    {'align.mat', 'summary.txt', 'align.png', 'camera_final.png'})), 'results saved');
close all

% already aligned: little to gain, stops after a round or two
res2 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false));
[p, b] = model();
check(b > 0.95 && norm(p - centreSensor) <= 1 && res2.gain < 1.05, ...
    sprintf('second run keeps it aligned (x%.3f, %d positions)', res2.gain, size(res2.log, 1) - 1));

r3 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false, 'maxEvals', 3));
check(contains(r3.stopReason, 'maxEvals'), 'stops at maxEvals');
check(throws(@() alignLaser(struct('camera', cam, 'bogus', 1)), 'alignLaser:opts'), 'unknown option refused');

% STOP (stay here) pressed during the run: nothing moves after it
m2 = PiezoMirrors.get('sted2');
m2.moveBy([600 -400]);                              % misalign again
v = SpotLiveView('stop test', true);
liveForStop = v; stopKind = 'now'; stopAt = frames + 40;
r4 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'liveView', v));
check(contains(r4.stopReason, 'STOP') && isequal(ctrl.getPosition(1:4), cntAtStop), ...
    sprintf('STOP: stopped (%s) and no mirror moved after the button', r4.stopReason));
close all

% Finish now: stops searching, goes to the best point, re-centres
m2.moveBy([600 -400]);
v = SpotLiveView('finish test', true);
liveForStop = v; stopKind = 'finish'; stopAt = frames + 120;
r5 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'liveView', v));
[p, ~] = model();
check(contains(r5.stopReason, 'Finish now') && norm(p - centreSensor) <= 1 && ...
    r5.finalBrightness >= 0.95 * max(r5.log(:, 11)), ...
    sprintf('Finish now: back at the brightest point seen (%.0f%% of it), spot centred (%.2f px)', ...
    100 * r5.finalBrightness / max(r5.log(:, 11)), norm(p - centreSensor)));
liveForStop = [];

% hard-edged iris: a big sted2 step blocks the beam completely -> that
% move is undone, the search turns around and still finds the centre
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor; irisCentre = [-40 0]; irisRadius = 50;
r6 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false));
[p, b] = model();
check(r6.lostMoves >= 1 && b > 0.93 && norm(p - centreSensor) <= 1, ...
    sprintf('beam blocked by a big step: %d move(s) undone, ended at %.3f of max, %.2f px from centre (%s)', ...
    r6.lostMoves, b, norm(p - centreSensor), r6.stopReason));
irisRadius = inf;

% phase 1 with the iris open: the brightness never changes, only the spot's
% shape (elongated when the beam is off-centre on some aperture) -> score 'shape'
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [15 -10]; irisCentre = [-40 30]; shapeMode = true;
[~, ~, e0] = model();
r7 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false, 'score', 'shape'));
[p, ~, e] = model();
check(strcmp(r7.score, 'shape') && e < 1.1 && norm(p - centreSensor) <= 1 && r7.finalRoundness > 0.95, ...
    sprintf('score ''shape'': elongation %.2f -> %.2f, shape %.2f -> %.2f, centred %.2f px', e0, e, ...
    r7.startShape, r7.finalShape, norm(p - centreSensor)));
shapeMode = false;

% phase 2: brightness only
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [-20 12]; irisCentre = [-60 40];
r8 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false, 'score', 'brightness'));
[p, b] = model();
check(strcmp(r8.score, 'brightness') && b > 0.93 && norm(p - centreSensor) <= 1, ...
    sprintf('score ''brightness'': ended at %.3f of the maximum, centred %.2f px', b, norm(p - centreSensor)));
check(throws(@() alignLaser(struct('camera', cam, 'score', 'round')), 'alignLaser:opts'), 'unknown score refused');

% phase 1 (iris open) with no spot on the camera at the start: sted2 finds it
% (findSpot), then the shape alignment goes on
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = [1500 560]; irisCentre = [-40 30]; shapeMode = true;
r9 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false, 'score', 'shape'));
[p, ~, e] = model();
check(r9.ok && norm(p - centreSensor) <= 1 && ~isempty(r9.findSpot) && r9.findSpot.found, ...
    sprintf('spot off the camera at the start: found by sted2, then the alignment ran and centred it (%.2f px)', ...
    norm(p - centreSensor)));
shapeMode = false;

% iris open, the core stays round: only the diffraction rings around it are
% lopsided while the beam is off-centre -> score 'shape' must even them out
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [10 -8]; irisCentre = [-40 30]; ringMode = true;
[~, ~, ~, lop0] = model();
r10 = alignLaser(struct('camera', cam, 'method', 'climb', 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false, 'score', 'shape'));
[p, ~, ~, lop] = model();
check(norm(lop) < 0.15 && norm(p - centreSensor) <= 1 && r10.finalRingEvenness > r10.startRingEvenness + 0.2, ...
    sprintf('rings lopsided, core round: lopsidedness %.2f -> %.2f, ring %.2f -> %.2f, centred %.2f px', ...
    norm(lop0), norm(lop), r10.startRingEvenness, r10.finalRingEvenness, norm(p - centreSensor)));
ringMode = false;

% ===== method 'edges' (the default): each sted2 axis walked both ways until
% the spot fades / loses its symmetry, then to the middle between the edges =====
quiet = {'camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', '', 'plot', false, 'live', false};
% E1 iris open, flat top: the same light anywhere within 40 of the aperture
% centre, falling off outside it (nothing for a hill-climb to climb)
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [10 -8]; irisCentre = [-30 20]; plateau = 40;
[~, ~, ~, ~, off0] = model();
e1 = alignLaser(struct(quiet{:}));
[p, ~, ~, ~, off] = model();
check(strcmp(e1.method, 'edges') && off < 10 && norm(p - centreSensor) <= 1 && size(e1.edges, 1) == 4, ...
    sprintf('edges, flat top (radius 40): beam %.0f -> %.1f from the aperture centre, centred %.2f px (%s, %d positions)', ...
    off0, off, norm(p - centreSensor), e1.stopReason, size(e1.log, 1) - 1));
% E2 iris partly closed, a peak, score 'brightness'
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [-20 12]; irisCentre = [-60 40]; plateau = 0;
[~, b0] = model();
e2 = alignLaser(struct(quiet{:}, 'score', 'brightness'));
[p, b] = model();
check(b > 0.95 && norm(p - centreSensor) <= 1, ...
    sprintf('edges, peak, score ''brightness'': %.2f -> %.3f of the maximum, centred %.2f px (%d positions)', ...
    b0, b, norm(p - centreSensor), size(e2.log, 1) - 1));
% E3 flat top with a hard edge: past radius 50 the beam is blocked (spot lost)
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor; irisCentre = [-25 15]; plateau = 50; irisRadius = 50;
[~, ~, ~, ~, off0] = model();
e3 = alignLaser(struct(quiet{:}));
[p, ~, ~, ~, off] = model();
check(e3.lostMoves >= 2 && off < 12 && norm(p - centreSensor) <= 1, ...
    sprintf('edges, beam blocked past the edge: %d lost moves undone, beam %.0f -> %.1f from the centre, centred %.2f px (%s)', ...
    e3.lostMoves, off0, off, norm(p - centreSensor), e3.stopReason));
irisRadius = inf; plateau = 0;
% E4 iris open, round core, lopsided rings, score 'shape'
last = ctrl.getPosition(1:4); tilt = zeros(1, 4);
c0 = centreSensor + [10 -8]; irisCentre = [-40 30]; ringMode = true;
[~, ~, ~, lop0] = model();
e4 = alignLaser(struct(quiet{:}, 'score', 'shape'));
[p, ~, ~, lop] = model();
check(norm(lop) < 0.2 && norm(p - centreSensor) <= 1, ...
    sprintf('edges, lopsided rings, score ''shape'': lopsidedness %.2f -> %.2f, ring %.2f -> %.2f, centred %.2f px', ...
    norm(lop0), norm(lop), e4.startRingEvenness, e4.finalRingEvenness, norm(p - centreSensor)));
ringMode = false;
check(throws(@() alignLaser(struct('camera', cam, 'method', 'hill')), 'alignLaser:opts'), 'unknown method refused');
c0 = centreSensor;

v.wholeCamera = true;                             % "show whole camera"
[cc, qq, img] = cam.spot(1);
v.update(img, cc, qq);
v.snapshot(fullfile(tmp, 'whole_camera.png'));
close all

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function [p, b, e, lop, off] = model()
        a1 = tilt(1) * dirs(1, :) + tilt(2) * dirs(2, :);
        a2 = tilt(3) * dirs(3, :) + tilt(4) * dirs(4, :);
        p = c0 + a1 + a2;
        iris = 3 * a1 + 1 * a2;
        r2 = sum((iris - irisCentre).^2);
        off = sqrt(r2);                                 % beam from the aperture centre
        if off > irisRadius, b = 0; else, b = exp(-r2 / (2 * sigma^2)); end
        if plateau > 0 && off <= irisRadius             % flat top: same light within `plateau`, falling outside
            b = exp(-max(off - plateau, 0)^2 / (2 * 15^2));
        end
        e = 1;
        lop = [0 0];
        if shapeMode                                    % iris open: same light, spot elongated off-centre
            b = 1;
            e = 1 + min(1, r2 / 80^2);
        end
        if ringMode                                     % iris open: same light, round core, rings brighter on one side
            b = 1;
            lop = (iris - irisCentre) / 60;
            if norm(lop) > 1, lop = lop / norm(lop); end
        end
    end

    function out = spot()
        frames = frames + 1;
        if ~isempty(liveForStop) && frames == stopAt          % "press" the button
            cntAtStop = ctrl.getPosition(1:4);
            liveForStop.requestStop(stopKind);
        end
        cnt = ctrl.getPosition(1:4);
        dlt = cnt - last;
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        [p, b, e, lop] = model();
        out = [p b e 1 / e];                            % [x y brightness widthX widthY]
        if ringMode, out = [out 0 0.06 lop]; end        % [... stray ringAmp lopX lopY]
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function e = ringOf(img)
[~, q] = ThorlabsCamera.spotCentroid(img, false, 4095);
e = q.ringEven;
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
