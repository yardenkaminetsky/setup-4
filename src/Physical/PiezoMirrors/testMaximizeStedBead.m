function ok = testMaximizeStedBead(seed)
% testMaximizeStedBead - offline test of maximizeStedBead with dummy
% mirrors, a dummy bright bead point and a dummy counter.
%
%   ok = testMaximizeStedBead();
%
% Model (per axis): the red focus sits F um from the detection spot (sted1
% moves it 1.5 nm per step, sted2 0.4 nm), and the beam's angle at the
% objective is p mm off (sted2 0.6 um per step, sted1 -0.23; + steps of
% sted2 are 1.42x its - steps). A point-like bright bead at r = bead - stage
% gives  bg + A * Q(p) * exp(-|r - F|^2 / 2s^2) * exp(-|r|^2 / 2s^2), s = 0.2 um,
% Q = exp(-|p|^2 / 2w^2), w = 0.15 mm: the best stage point is r = F/2 and
% the counts there are bg + A*Q*exp(-|F|^2 / 4s^2) - the most with F = 0, p = 0.

if nargin < 1 || isempty(seed), seed = 500; end
rng(seed);
nPass = 0; nFail = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 2000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 2000)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;

M = struct('F0', [0.15 -0.1], 'p0', [0.1 0.08], 'kF1', 1.5e-3, 'kF2', 0.4e-3, 'kp1', -0.23e-3, 'kp2', 0.6e-3, ...
    'A', 2000, 'bg', 200, 's', 0.2, 'w', 0.15, 'bead', [-1.21 12.47], 'z', 4970.2, 'noise', 0.003);
th1 = [0 0]; th2 = [0 0]; last = ctrl.getPosition(1:4);
nReadCalls = 0; stopAt = inf; vStop = []; beadShift = @(nScan) [0 0]; nScanCalls = 0;
common = struct('point', [M.bead + [0.08 -0.05], M.z], 'scanFcn', @fakeScan, 'readFcn', @fakeRead, ...
    'settle_s', 0, 'outDir', '', 'live', false);

% ---------------- 1. misaligned: rounds sted2, sted1, ... small steps, the counts go up ----------------
k0 = peakTrue();
v = BeadMaxView('maximizeStedBead test');
o1 = common; o1.liveView = v; o1.outDir = tmp;
res = maximizeStedBead(o1);
k1 = peakTrue();
mirrorsUsed = {res.rounds.mirror};
alt = repmat({'sted2', 'sted1'}, 1, ceil(numel(mirrorsUsed) / 2));
check(isequal(mirrorsUsed, alt(1:numel(mirrorsUsed))) && numel(mirrorsUsed) >= 2, ...
    sprintf('rounds alternate: %s (%s)', strjoin(mirrorsUsed, ', '), res.stopReason));
check(k1 > 1.3 * k0 && k1 > 0.85 * (M.A + M.bg), sprintf(['true best counts %.0f -> %.0f kcps (the most possible %.0f); ' ...
    'measured %.0f -> %.0f; focus %.3f um off, angle %.3f mm off'], k0, k1, M.A + M.bg, res.kStart, res.kEnd, ...
    norm(Fnow()), norm(pNow())));
mv = vertcat(res.rounds.moves);
check(all(abs(mv(:)) <= 60), sprintf('small moves: at most %d steps per axis per round (limit 60)', max(abs(mv(:)))));
check(nScanCalls == numel(res.rounds), sprintf('one xy scan per round (%d scans, %d rounds)', nScanCalls, numel(res.rounds)));
gains = [res.rounds.gain];
check(all(gains > -0.02), sprintf('no round made it clearly worse: gains %s %%', mat2str(round(100 * gains, 1))));
lg = v.explainLog;
need = {'step 1/4', 'step 2/4', 'step 3/4', 'step 4/4', 'sted2', 'sted1', 'stays', 'back', 'DONE'};
have = cellfun(@(t) any(contains(lg, t)), need);
check(all(have), sprintf('the window explains every step (%d messages; missing: %s)', numel(lg), strjoin(need(~have), ', ')));
d = dir(fullfile(tmp, 'stedMax_*'));
want = {'reads.csv', 'scans.csv', 'round1_xy.png', 'round1.png', 'run.mat', 'summary.txt'};
okFiles = ~isempty(d) && all(cellfun(@(f) isfile(fullfile(d(1).folder, d(1).name, f)), want));
check(okFiles, ['saved: ' strjoin(want, ', ')]);
if okFiles
    T = readtable(fullfile(d(1).folder, d(1).name, 'reads.csv'), 'Delimiter', ',');
    check(height(T) == numel(res.reads.k) && all(isfinite(T.kcps)), sprintf('reads.csv: %d readings', height(T)));
end
close(v.fig);

% ---------------- 2. already at the top: stops after one round of each, hardly moves ----------------
resetOptics([0 0], [0 0]);
c0 = ctrl.getPosition(1:4);
res2 = maximizeStedBead(common);
c2 = ctrl.getPosition(1:4);
check(contains(res2.stopReason, 'at the top') && numel(res2.rounds) <= 3 && all(abs(c2 - c0) <= 30), ...
    sprintf('at the top already: %d rounds, counters moved %s ("%s")', numel(res2.rounds), mat2str(c2 - c0), res2.stopReason));

% ---------------- 3. STOP: stops at once, mirrors stay ----------------
resetOptics([0.15 -0.1], [0.1 0.08]);
v3 = BeadMaxView('stop test');
o3 = common; o3.liveView = v3;
nReadCalls = 0; stopAt = 12; vStop = v3;
res3 = maximizeStedBead(o3);
stopAt = inf;
cA = ctrl.getPosition(1:4);
check(contains(res3.stopReason, 'STOP') && nReadCalls <= 13, sprintf('STOP after %d readings: "%s"', nReadCalls, res3.stopReason));
check(isequal(ctrl.getPosition(1:4), cA), 'mirrors stay where they were');
close(v3.fig);

% ---------------- 4. no bright point near the point: stops, nothing moves ----------------
resetOptics([0.15 -0.1], [0.1 0.08]);
c0 = ctrl.getPosition(1:4);
nScanCalls = 0; beadShift = @(n) [3 3];
res4 = maximizeStedBead(common);
beadShift = @(n) [0 0];
check(contains(res4.stopReason, 'no bright bead point') && isequal(ctrl.getPosition(1:4), c0) && ~res4.ok, ...
    sprintf('no bead: "%s", counters unchanged', res4.stopReason));

% ---------------- 5. the bright point jumps (another feature): stops ----------------
resetOptics([0.15 -0.1], [0.1 0.08]);
nScanCalls = 0; beadShift = @(n) [0.8 0] * (n >= 2);
res5 = maximizeStedBead(common);
beadShift = @(n) [0 0];
check(contains(res5.stopReason, 'brightest point is') && numel(res5.rounds) == 2 && ~res5.ok, ...
    sprintf('point moved 0.8 um: "%s" in round %d', res5.stopReason, numel(res5.rounds)));

% ---------------- 6. far off: every axis keeps to maxTravel per round ----------------
resetOptics([0.3 -0.3], [0.25 0.25]);
o6 = common; o6.maxRounds = 4;
res6 = maximizeStedBead(o6);
mv6 = vertcat(res6.rounds.moves);
check(all(abs(mv6(:)) <= 60) && any(contains({res6.rounds.why}, 'maxTravel')) && res6.kEnd > res6.kStart, ...
    sprintf('far off: moves %s steps (limit 60), maxTravel said, counts %.0f -> %.0f', mat2str(mv6), res6.kStart, res6.kEnd));

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    % ----------------------------------------------------------------
    function S = fakeScan(c, z, oo)
        nScanCalls = nScanCalls + 1;
        track();
        hw = oo.window / 2;
        xv = c(1) + linspace(-hw(1), hw(1), oo.points(1));
        yv = c(2) + linspace(-hw(2), hw(2), oo.points(2));
        [X, Y] = meshgrid(xv, yv);
        img = signalAt(X, Y, nScanCalls);
        img = img .* (1 + M.noise * randn(size(img)));
        S = struct('img', img, 'xv', xv, 'yv', yv, 'z', z);
    end

    function [k, s] = fakeRead(pt, ~)
        nReadCalls = nReadCalls + 1;
        if nReadCalls >= stopAt && ~isempty(vStop), vStop.requestStop('now'); end
        track();
        k = signalAt(pt(1), pt(2), nScanCalls) * (1 + M.noise * randn);
        s = M.noise * k;
    end

    function v = signalAt(X, Y, n)
        b = M.bead + beadShift(n);
        F = Fnow(); p = pNow();
        Q = exp(-sum(p .^ 2) / (2 * M.w ^ 2));
        rx = b(1) - X; ry = b(2) - Y;
        v = M.bg + M.A * Q * exp(-((rx - F(1)) .^ 2 + (ry - F(2)) .^ 2) / (2 * M.s ^ 2)) ...
            .* exp(-(rx .^ 2 + ry .^ 2) / (2 * M.s ^ 2));
    end

    function k = peakTrue()
        track();
        F = Fnow(); p = pNow();
        k = M.bg + M.A * exp(-sum(p .^ 2) / (2 * M.w ^ 2)) * exp(-sum(F .^ 2) / (4 * M.s ^ 2));
    end

    function F = Fnow()
        F = M.F0 + M.kF1 * th1 + M.kF2 * th2;
    end

    function p = pNow()
        p = M.p0 + M.kp1 * th1 + M.kp2 * th2;
    end

    function track()
        cnt = ctrl.getPosition(1:4);
        dl = cnt - last; last = cnt;
        for ax = 1:2
            d2 = dl(2 + ax);
            th2(ax) = th2(ax) + ifelseT(d2 > 0, 1.42, 1.0) * d2;
            th1(ax) = th1(ax) + dl(ax);
        end
    end

    function resetOptics(F0, p0)
        track();
        th1 = [0 0]; th2 = [0 0]; last = ctrl.getPosition(1:4);
        M.F0 = F0; M.p0 = p0;
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function v = ifelseT(c, a, b)
if c, v = a; else, v = b; end
end
