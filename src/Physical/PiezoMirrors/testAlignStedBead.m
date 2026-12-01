function ok = testAlignStedBead(seed)
% testAlignStedBead - offline test of alignStedBead (two z planes, one mirror
% per plane, x axis) with dummy mirrors and a dummy bead scan.
%
%   ok = testAlignStedBead();
%
% Model: the beam crosses the objective's back aperture at p (mm) and its
% focus sits xf (um) from the pinhole: sted2 (600 mm away) and sted1 (200 mm)
% both tilt the beam (+ steps of sted2 1.42x its - steps, sted1 15% stronger
% than nominal). The bead's xy pattern at a plane d um from focus: a dark
% core and a bright ring on the surface background, the ring brighter on one
% side by a = cp*(p - p*) - sign(d)*kap*(xf - xf*), the centre at
% bead + xf + lean*(p - p*)*d; fainter as the focus leaves the pinhole.
% Aligned = a = 0 at both planes (p = p*, xf = xf*).

if nargin < 1 || isempty(seed), seed = 300; end
rng(seed);
nPass = 0; nFail = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 2000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 400), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 400, ...
        'uradPerStep', [1.42 1.0; 1.42 1.0])};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;

M = struct('p0', 0.25, 'xf0', 0.3, 'pStar', 0, 'xfStar', 0, 'g', 1.15, 'cp', 2.0, 'kap', 0.8, 'lean', 0.5, ...
    'bead', [-1.45 12.2], 'z0', 4959.7, 'd', 0.7, 'noise', 12, 'bg', 1000, 'amp', 400);
th1 = 0; th2 = 0; last = ctrl.getPosition(1:4);
zPlanes = M.z0 + [-M.d M.d];
nScan = 0; stopAt = inf; vStop = [];
failScans = []; failAll = false;      % scans that stop after their first line (the lab scanner's timeout)
corruptScans = [];                    % scans whose counting goes out of step part way
beadShift = @(n) [0 0];               % the bead (pattern) moving in the sample, by scan number
common = struct('zPlanes', zPlanes, 'centre', M.bead, 'scanFcn', @fakeScan, 'step', 25, 'minStep', 5, ...
    'settle_s', 0, 'outDir', '', 'live', false);

% ---------------- 1. misaligned in both: rounds A, B, A, B ... until both symmetric ----------------
[aA0, aB0] = truthA();
v = BeadAlignView('alignStedBead test');
o1 = common; o1.liveView = v; o1.outDir = tmp;
res = alignStedBead(o1);
[aA1, aB1] = truthA();
pl = [res.rounds.plane];
alt = repmat([1 2], 1, ceil(numel(pl) / 2));
check(isequal(pl, alt(1:numel(pl))) && numel(pl) >= 2, sprintf('planes alternate: %s', mat2str(pl)));
check(res.ok && contains(res.stopReason, 'both done'), sprintf('stops when both planes are done: %s', res.stopReason));
check(abs(aA1) < 0.12 && abs(aB1) < 0.12, sprintf(['true one-sidedness: plane A %+.2f -> %+.2f, plane B %+.2f -> %+.2f ' ...
    '(beam %.3f mm off, focus %+.2f um off the target) in %d rounds, %d scans'], aA0, aA1, aB0, aB1, pNow() - M.pStar, ...
    xfNow() - M.xfStar, numel(pl), res.nScans));
A1 = [res.rounds.Astart]; A2 = [res.rounds.Aend];
check(A2(1) < A1(1) && A2(end) <= A1(1), sprintf('measured asymmetry per round: start %s, end %s', mat2str(round(A1, 3)), mat2str(round(A2, 3))));
lg = v.explainLog;
need = {'step 1/5', 'step 2/5', 'step 3/5', 'step 4/5', 'step 5/5', 'plane A', 'plane B', 'sted2 x', 'sted1 x', 'DONE'};
have = cellfun(@(t) any(contains(lg, t)), need);
check(all(have), sprintf('window explains every step (%d messages; missing: %s)', numel(lg), strjoin(need(~have), ', ')));
d = dir(fullfile(tmp, 'stedBead_*'));
okFiles = ~isempty(d) && all(cellfun(@(f) isfile(fullfile(d(1).folder, d(1).name, f)), ...
    {'round1.mat', 'round1.png', 'round1_scans.png', 'round2.mat', 'summary.txt', 'scans.csv'}));
check(okFiles, 'saved: round<k>.mat (with every scan), round<k>.png, round<k>_scans.png, summary.txt, scans.csv');
if okFiles
    rd = fullfile(d(1).folder, d(1).name);
    L = load(fullfile(rd, 'round1.mat'));
    check(numel(L.rec.img) == L.R.nScans && all(isfinite(L.rec.A)), sprintf('round 1 kept its %d scans', L.R.nScans));
    T = readtable(fullfile(rd, 'scans.csv'), 'Delimiter', ',');
    okCsv = height(T) == res.nTries && all(T.nx == 19 & T.ny == 19 & T.pixelTime_ms == 5 & T.fastScan == 0) && ...
        all(abs(T.xTo_um - T.xFrom_um - 3.6) < 1e-3) && all(isfinite(T.counter)) && all(T.linesDone == T.linesTotal);
    check(okCsv, sprintf('scans.csv: %d lines (one per scan) with the x / y range, points, pixel time, counter, lines done', height(T)));
    w1 = imread(fullfile(rd, 'round1.png')); w2 = imread(fullfile(rd, 'round1_scans.png'));
    nw = @(I) mean(any(I < 250, 3), 'all');
    check(nw(w1) > 0.2 && nw(w2) > 0.2, sprintf('the saved pictures are not blank (window %.0f%%, scans %.0f%% non-white)', ...
        100 * nw(w1), 100 * nw(w2)));
    check(numel(res.scanLog) == res.nTries && contains(res.scanLog{1}, 'x ') && contains(res.scanLog{1}, 'lines 19/19'), ...
        sprintf('every scan printed: %s', res.scanLog{1}));
end
try, print(v.fig, fullfile(tmp, 'window.png'), '-dpng', '-r72'); fprintf('        (window: %s)\n', fullfile(tmp, 'window.png')); catch, end
close(v.fig);

% ---------------- 2. already aligned: two rounds, nothing much moves ----------------
resetOptics(M.pStar, M.xfStar);
c0 = ctrl.getPosition(1:4);
res2 = alignStedBead(common);
c1 = ctrl.getPosition(1:4);
[aA2, aB2] = truthA();
% (2 rounds usually; with 0.2 um pixels the asymmetry is noisier and the
% done rule sometimes needs one more pair)
check(numel(res2.rounds) <= 4 && res2.ok && abs(aA2) < 0.12 && abs(aB2) < 0.12, sprintf(['aligned at the start: %d rounds, ' ...
    'counters moved %s, one-sidedness A %+.2f, B %+.2f'], numel(res2.rounds), mat2str(c1 - c0), aA2, aB2));

% ---------------- 3. STOP during a round: stops at once, mirrors stay ----------------
resetOptics(0.2, 0.2);
v3 = BeadAlignView('stop test');
o3 = common; o3.liveView = v3;
nScan = 0; stopAt = 5; vStop = v3;
res3 = alignStedBead(o3);
stopAt = inf;
cA = ctrl.getPosition(1:4);
check(contains(res3.stopReason, 'STOP') && numel(res3.rounds) == 1 && nScan <= 6, ...
    sprintf('STOP after %d scans: "%s", %d round(s)', nScan, res3.stopReason, numel(res3.rounds)));
check(isequal(ctrl.getPosition(1:4), cA), 'mirrors stay where they were');
close(v3.fig);

% ---------------- 4. bead too faint (focus far off the pinhole): stops, nothing moves ----------------
resetOptics(0.1, 3.5);
c0 = ctrl.getPosition(1:4);
res4 = alignStedBead(common);
check(contains(res4.stopReason, 'bead lost') && isequal(ctrl.getPosition(1:4), c0), ...
    sprintf('bead too faint: "%s", counters unchanged', res4.stopReason));

% ---------------- 5. scans that stop or go out of step part way: the bad lines are scanned again ----------------
% scanner calls 1 and 2 stop after their first line (the first scan is
% finished in 3 parts), call 6 too (2 parts); in call 10 the counting goes
% out of step from line 8 (every other pixel 0, the rest wrong) and the
% scanner gives up after line 12 - like the real scan of 2026-12-01 15:24
resetOptics(0.2, 0.2);
nScan = 0; failScans = [1 2 6]; corruptScans = 10; failAll = false;
o5 = common; o5.maxRounds = 1; o5.outDir = fullfile(tmp, 's5'); mkdir(o5.outDir);
res5 = alignStedBead(o5);
failScans = []; corruptScans = [];
R5 = res5.rounds(1);
nParts = cellfun(@(s) ~isempty(regexp(s, 'done in \d parts', 'once')), res5.scanLog);
iC = find(contains(res5.scanLog, 'lines 8-19 were bad'), 1);
check(res5.nTries == res5.nScans && R5.nNotUsed == 0 && nnz(nParts) == 3 && contains(res5.scanLog{1}, 'done in 3 parts') ...
    && ~isempty(iC) && isfinite(R5.Astart) && R5.Astart < 0.9, sprintf(['scans that stopped or went out of step part way ' ...
    'were finished from the bad line: %d scans, all used; "%s"'], res5.nScans, ...
    regexprep(res5.scanLog{max([iC 1])}, '.*\| used: ', '')));
d5 = dir(fullfile(o5.outDir, 'stedBead_*'));
Lr = load(fullfile(d5(1).folder, d5(1).name, 'round1.mat'));
check(all(cellfun(@(im) all(im(:) > 0), Lr.rec.img)) && isempty(Lr.tries), ...
    sprintf('the %d scans kept have no zero pixel (no empty or out-of-step line)', numel(Lr.rec.img)));

% ---------------- 6. the scanner keeps stopping after one line: run stops, nothing moved ----------------
resetOptics(0.2, 0.2);
c0 = ctrl.getPosition(1:4);
nScan = 0; failAll = true;
res6 = alignStedBead(common);
failAll = false;
check(contains(res6.stopReason, 'incomplete') && res6.nTries == 3 && res6.nScans == 0 && isequal(ctrl.getPosition(1:4), c0) ...
    && ~res6.ok, sprintf('always incomplete: "%s" after %d scans, counters unchanged', res6.stopReason, res6.nTries));

% ---------------- 7. the pattern jumps (another bead): stops ----------------
resetOptics(0.2, 0.2);
nScan = 0; beadShift = @(n) [1.2 0] * (n >= 4);
res7 = alignStedBead(common);
check(contains(res7.stopReason, 'jumped') && res7.nScans == 3 && ~res7.ok, ...
    sprintf('jump of 1.2 um: "%s" (%d used, %d scanned)', res7.stopReason, res7.nScans, res7.nTries));

% ---------------- 8. the pattern drifts away slowly: stops at maxDrift ----------------
resetOptics(0.2, 0.2);
nScan = 0; beadShift = @(n) [0.3 0] * max(0, n - 3);
res8 = alignStedBead(common);
beadShift = @(n) [0 0];
check(contains(res8.stopReason, 'from where the bead was') && ~res8.ok, sprintf('slow drift: "%s" after %d scans', ...
    res8.stopReason, res8.nTries));

% ---------------- 9. the stage is 0.9 um off the bead: first scan centres on it ----------------
resetOptics(0.2, 0.2);
nScan = 0;
o9 = common; o9.centre = M.bead + [0.9 -0.3]; o9.maxRounds = 1;
res9 = alignStedBead(o9);
% (the centre of a lopsided pattern sits ~0.2 um towards its bright side)
check(res9.nTries == res9.nScans + 1 && norm(res9.beadStart - M.bead) < 0.5, sprintf(['window started %.2f um off ' ...
    'the bead: re-centred, bead found at (%.2f, %.2f)'], norm(o9.centre - M.bead), res9.beadStart(1), res9.beadStart(2)));

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    % ----------------------------------------------------------------
    function S = fakeScan(c, z, o)
        nScan = nScan + 1;
        if nScan >= stopAt && ~isempty(vStop), vStop.requestStop('now'); end
        track();
        p = pNow(); xf = xfNow();
        dz = z - M.z0;
        a = M.cp * (p - M.pStar) - sign(dz) * M.kap * (xf - M.xfStar);
        a = max(-0.95, min(0.95, a));
        sh = beadShift(nScan);
        cx = M.bead(1) + sh(1) + xf + M.lean * (p - M.pStar) * dz; cy = M.bead(2) + sh(2);
        vis = exp(-xf^2 / (2 * 0.9^2));
        r0 = 0.45 + 0.5 * abs(dz);
        hw = o.window / 2;
        xv = c(1) + linspace(-hw(1), hw(1), o.points(1));
        yv = c(2) + linspace(-hw(2), hw(2), o.points(2));
        [X, Y] = meshgrid(xv, yv);
        Rr = hypot(X - cx, Y - cy);
        cphi = (X - cx) ./ max(Rr, 1e-9);
        img = M.bg - vis * M.amp * exp(-Rr.^2 / (2 * 0.25^2)) ...
            + vis * 0.8 * M.amp * exp(-(Rr - r0).^2 / (2 * 0.15^2)) .* (1 + a * cphi) + M.noise * randn(size(X));
        if failAll || ismember(nScan, failScans)
            img(2:end, :) = 0;          % the scanner gave up after the first line
        end
        if ismember(nScan, corruptScans) && size(img, 1) >= 12
            img(8:12, 2:2:end) = 0;     % counting out of step with the pixels ...
            img(8:12, 1:2:end) = 0.5 * img(8:12, end:-2:1);
            img(13:end, :) = 0;         % ... then the scanner gives up
        end
        S = struct('img', img, 'xv', xv, 'yv', yv, 'z', z);
    end

    function p = pNow()
        p = M.p0 + (600 * th2 - 200 * M.g * th1) * 1e-6;
    end

    function xf = xfNow()
        xf = M.xf0 + 1.8e-3 * (th2 - M.g * th1);
    end

    function track()
        % the beam follows the counters (sted2 + steps 1.42x its - steps)
        cnt = ctrl.getPosition(1:4);
        dl = cnt - last; last = cnt;
        th2 = th2 + ifelseT(dl(3) > 0, 1.42, 1.0) * dl(3);
        th1 = th1 + dl(1);
    end

    function [aA, aB] = truthA()
        track();
        aA = M.cp * (pNow() - M.pStar) + M.kap * (xfNow() - M.xfStar);
        aB = M.cp * (pNow() - M.pStar) - M.kap * (xfNow() - M.xfStar);
    end

    function resetOptics(p0, xf0)
        th1 = 0; th2 = 0; last = ctrl.getPosition(1:4);
        M.p0 = p0; M.xf0 = xf0;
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
