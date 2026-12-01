function ok = testOptimizeWithScans()
% testOptimizeWithScans - offline test of optimizeWithScans: dummy KIM101
% (sted1 = ch 1-2, sted2 = ch 3-4, with + and - steps of different size,
% calibrated in the config), and a fake "scan" whose bead brightness is a
% Gaussian in the four mirror angles. No hardware, no main GUI.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());

kUp   = [0.60 0.55 0.50 0.58];      % urad per step, counter up / down, per channel
kDown = [0.50 0.60 0.45 0.50];
tstar = [15 -10 8 -12];             % mirror angles (urad from the start) of the brightest beam
sigma = 25;
tilt = zeros(1, 4);
last = zeros(1, 4);
nScan = 0; stopScanAt = inf; cntAtStop = [];

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], ...
           'uradPerStep', [kUp(1) kDown(1); kUp(2) kDown(2)]), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], ...
           'uradPerStep', [kUp(3) kDown(3); kUp(4) kDown(4)])};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
b0 = model();

res = optimizeWithScans(struct('scanFcn', @scanImg, 'settle_s', 0, 'outDir', tmp));
b = model();
check(b > 0.97, sprintf('bead brightness %.2f -> %.3f of the maximum (%d scans, %s)', b0, b, res.nScans, res.stopReason));
check(abs(res.gain - b / b0) < 0.08, sprintf('reported gain x%.2f matches the model x%.2f', res.gain, b / b0));
check(res.nScans <= 80, 'within maxScans');
d = dir(fullfile(tmp, 'scanopt_*'));
check(~isempty(d) && all(cellfun(@(f) isfile(fullfile(d(1).folder, d(1).name, f)), ...
    {'scanopt.mat', 'summary.txt', 'scanopt.png'})), 'results saved');
close all

% STOP: nothing moves after it
moveTo([40 -30 20 -35]);                      % dim (~25%) but still visible bead
stopScanAt = nScan + 7;
r2 = optimizeWithScans(struct('scanFcn', @scanImg, 'settle_s', 0, 'outDir', '', 'live', false, ...
    'testStopAt', struct('scan', 7, 'kind', 'now')));
check(contains(r2.stopReason, 'STOP') && isequal(ctrl.getPosition(1:4), cntAtStop), ...
    'STOP: stopped, and no mirror moved after it');

% Finish now: ends at the best point seen
r3 = optimizeWithScans(struct('scanFcn', @scanImg, 'settle_s', 0, 'outDir', '', 'live', false, ...
    'testStopAt', struct('scan', 12, 'kind', 'finish')));
check(contains(r3.stopReason, 'Finish now') && r3.finalBrightness >= 0.95 * max(r3.log(:, 4)), ...
    sprintf('Finish now: at the best point (%.0f%% of the best scan)', 100 * r3.finalBrightness / max(r3.log(:, 4))));

check(throws(@() optimizeWithScans(struct('scanFcn', @scanImg, 'bogus', 1)), 'optimizeWithScans:opts'), 'unknown option refused');
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function b = model()
        cnt = ctrl.getPosition(1:4);
        dlt = cnt - last;
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        b = exp(-sum((tilt - tstar).^2) / (2 * sigma^2));
    end

    function img = scanImg()
        nScan = nScan + 1;
        if nScan == stopScanAt, cntAtStop = ctrl.getPosition(1:4); end
        b = model();
        [X, Y] = meshgrid(1:30, 1:30);
        img = 5 + 100 * b * exp(-((X - 15).^2 + (Y - 15).^2) / (2 * 3^2)) + randn(30);
    end

    function moveTo(t)
        % put the model mirrors at angles t (urad) with a few plain moves
        model();
        for ch = 1:4
            m = PiezoMirrors.get(sprintf('sted%d', ceil(ch / 2)));
            ax = 2 - mod(ch, 2);
            unit = [0 0]; unit(ax) = 1;
            dlt = t(ch) - tilt(ch);
            if dlt > 0, n = round(dlt / kUp(ch)); else, n = round(dlt / kDown(ch)); end
            m.moveBy(n * unit);
            model();
        end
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
