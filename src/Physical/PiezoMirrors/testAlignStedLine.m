function ok = testAlignStedLine(seed)
% testAlignStedLine - offline test of alignStedLine (one xy scan per plane,
% then line scans; y axis by default) with dummy mirrors and a dummy bead.
%
%   ok = testAlignStedLine();
%
% Model (per axis, like testAlignStedBead): the beam crosses the objective's
% back aperture at p (mm) and its focus sits f (um) from the pinhole; sted2
% (600 mm away, + steps 1.42x its - steps) and sted1 (200 mm, 15% stronger)
% tilt it. On the surface reflection the bead is a dark shadow (half depth
% at r = 0.6 um) with a faint bright rim (r = 1.1 um); the rim and the
% shadow's wall are brighter on one side by a = cp*(p - p*) - sign(dz)*kap*(f - f*)
% (x: cos, y: sin of the angle); the shadow sits at bead + f + lean*(p - p*)*dz;
% everything gets fainter as the focus leaves the pinhole.
% Aligned = a = 0 at both planes.

if nargin < 1 || isempty(seed), seed = 400; end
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

% (shift: the shadow moves 0.2 x the focus change - about 0.0004 um per
% sted2 step, as in the bead scans of 2 Dec 2026)
M = struct('p0', [0.1 0.25], 'f0', [0.1 0.3], 'g', 1.15, 'cp', 2.0, 'kap', 0.8, 'lean', 0.5, 'shift', 0.2, ...
    'bead', [-1.21 12.47], 'z0', 4959.2, 'd', 0.4, 'noise', 15, 'bg', 1500, 'depth', 0.93, 'rim', 0.15);
th1 = [0 0]; th2 = [0 0]; last = ctrl.getPosition(1:4);
zPlanes = M.z0 + [-M.d M.d];
nScan = 0; stopAt = inf; stopKind = 'now'; vStop = [];
zeroCalls = []; zeroAll = false;     % line scans whose counting went wrong (zeros)
brightPt = false;                    % one point 50 x the background in every scan (a hot pixel)
brightBead = false;                  % the bead a bright spot on a dark background (the red bead, 17 Dec)
beadShift = @(n) [0 0];              % the bead moving in the sample, by scan number
% (most cases: y only, one cycle of plane A then plane B)
common = struct('zPlanes', zPlanes, 'centre', M.bead + [0.15 -0.1], 'scanFcn', @fakeScan, 'settle_s', 0, ...
    'outDir', '', 'live', false, 'answerFcn', @(P, rec) 'go', 'axes', 'y', 'maxCycles', 1, 'maxPasses', 1);

% ---------------- 1. misaligned: plane A with sted2 y, then plane B with sted1 y ----------------
[aA0, aB0] = truthA(2);
c0 = ctrl.getPosition(1:4);
v = LineAlignView('alignStedLine test', 'y');
o1 = common; o1.liveView = v; o1.outDir = tmp; o1.xyAfter = true;
res = alignStedLine(o1);
c1 = ctrl.getPosition(1:4);
pl = res.planes;
check(numel(pl) == 2 && pl(1).plane == 1 && pl(2).plane == 2 && strcmp(pl(1).mirror, 'sted2') && strcmp(pl(2).mirror, 'sted1'), ...
    sprintf('plane A with sted2, then plane B with sted1 (%s)', res.stopReason));
check(c1(1) == c0(1) && c1(3) == c0(3) && c1(2) ~= c0(2) && c1(4) ~= c0(4), ...
    sprintf('only the y axes moved: counters %s -> %s', mat2str(c0), mat2str(c1)));
if numel(pl) < 2, fprintf('(only %d plane: %s)\n', numel(pl), res.stopReason); pl(2) = pl(1); end
% (sted1 is weak at plane B in this model: its second edge may lie beyond
% maxTravel - then the balance crossed 0 and it is steered to 0)
okEdge = arrayfun(@(P) (all(P.edgesOk) || (P.target == 0 && contains(P.targetWhy, 'crossed 0'))) && ...
    abs(P.bEnd - P.target) <= 0.01 && P.done, pl);
check(all(okEdge) && all(pl(1).edgesOk), sprintf(['each plane: edges, then to the middle: A %+.3f -> %+.3f (target %+.3f, ' ...
    'edges %s), B %+.3f -> %+.3f (target %+.3f, edges %s: %s)'], pl(1).bStart, pl(1).bEnd, pl(1).target, ...
    mat2str(round(pl(1).edges)), pl(2).bStart, pl(2).bEnd, pl(2).target, mat2str(round(pl(2).edges)), pl(2).targetWhy));
[aA1, aB1] = truthA(2);
check(abs(aB1) < 0.08, sprintf('true one-sidedness at plane B after its mirror: %+.2f -> %+.2f (plane A %+.2f -> %+.2f; one cycle)', ...
    aB0, aB1, aA0, aA1));
lg = v.explainLog;
need = {'step 1/7', 'step 2/7', 'step 3/7', 'step 4/7', 'step 5/7', 'step 6/7', 'step 7/7', 'PLANE A', 'PLANE B', ...
    'sted2 y', 'sted1 y', 'DONE'};
have = cellfun(@(t) any(contains(lg, t)), need);
check(all(have), sprintf('the window explains every step (%d messages; missing: %s)', numel(lg), strjoin(need(~have), ', ')));
d = dir(fullfile(tmp, 'stedLine_*'));
want = {'plane1.png', 'plane1_xy.png', 'plane1_xyAfter.png', 'plane1_lines.png', 'plane1.mat', 'plane2.png', ...
    'plane2_lines.png', 'plane2.mat', 'summary.txt', 'scans.csv'};
okFiles = ~isempty(d) && all(cellfun(@(f) isfile(fullfile(d(1).folder, d(1).name, f)), want));
check(okFiles, ['saved: ' strjoin(want, ', ')]);
if okFiles
    rd = fullfile(d(1).folder, d(1).name);
    T = readtable(fullfile(rd, 'scans.csv'), 'Delimiter', ',');
    isL = strcmp(T.kind, 'line'); isX = ~isL;
    span = T.yTo_um(isL) - T.yFrom_um(isL);
    okCsv = height(T) == res.nScans && all(T.nx(isL) == 1 & T.ny(isL) > 70 & abs((T.ny(isL) - 1) * 0.05 - span) < 0.03 ...
        & span >= 3.6 & span <= 5) && all(T.nx(isX) == 23 & T.ny(isX) == 23) && all(T.pixelTime_ms == 5 & T.fastScan == 0) ...
        && nnz(isX) == 4;
    check(okCsv, sprintf('scans.csv: %d scans (%d xy, %d lines along y: %d points over %.2f um)', height(T), nnz(isX), ...
        nnz(isL), T.ny(find(isL, 1)), span(1)));
    L = load(fullfile(rd, 'plane1.mat'));
    check(numel(L.rec.p) == L.P.nLines && ~isempty(L.xyStart) && abs(L.xyStart.r - 0.6) < 0.15 && ...
        norm(L.xyStart.c - M.bead) < 0.5, sprintf('plane 1: middle (%.2f, %.2f), circle r %.2f um (true 0.6), %d lines kept', ...
        L.xyStart.c(1), L.xyStart.c(2), L.xyStart.r, L.P.nLines));
    nw = @(I) mean(any(I < 250, 3), 'all');
    w1 = imread(fullfile(rd, 'plane1.png')); w2 = imread(fullfile(rd, 'plane1_lines.png'));
    check(nw(w1) > 0.2 && nw(w2) > 0.03, sprintf('the pictures are not blank (window %.0f%%, lines %.0f%% non-white)', ...
        100 * nw(w1), 100 * nw(w2)));
end
try, print(v.fig, fullfile(tmp, 'window.png'), '-dpng', '-r72'); fprintf('        (window: %s)\n', fullfile(tmp, 'window.png')); catch, end
close(v.fig);

% ---------------- 2. the full order: y cycles until settled, then x, then again ----------------
resetOptics([0.25 0.25], [0.3 0.3]);
[aAy0, aBy0] = truthA(2); [aAx0, aBx0] = truthA(1);
o2 = common; o2.axes = 'yx'; o2.maxCycles = 5; o2.maxPasses = 3;
res2 = alignStedLine(o2);
[aAy, aBy] = truthA(2); [aAx, aBx] = truthA(1);
axSeq = [res2.planes.axis];
blocks = regexp(axSeq, '(y+|x+)', 'match');
firstY = numel(blocks{1}) / 2;
check(startsWith(res2.stopReason, 'aligned') && numel(blocks) >= 3 && blocks{1}(1) == 'y' && blocks{2}(1) == 'x' ...
    && firstY >= 2, sprintf('order: %s (y %d cycles first, then x, then again) - "%s"', strjoin(blocks, ' '), firstY, ...
    res2.stopReason));
lastPass = res2.planes([res2.planes.pass] == res2.planes(end).pass);
check(numel(lastPass) == 4 && all([lastPass.settled]), sprintf(['last pass: one cycle per axis, every plane started ' ...
    'within 5%% (%s %%)'], mat2str(round(100 * [lastPass.offFrac]))));
% (resolution: the balance is ~0.17 x the one-sidedness here, so 5% = 0.01
% of balance leaves up to ~0.06 per plane, and plane B's moves shift plane A)
check(all(abs([aAy aBy aAx aBx]) < 0.1), sprintf(['true one-sidedness: y A %+.2f -> %+.2f, B %+.2f -> %+.2f; ' ...
    'x A %+.2f -> %+.2f, B %+.2f -> %+.2f (%d planes, %d scans)'], aAy0, aAy, aBy0, aBy, aAx0, aAx, aBx0, aBx, ...
    numel(res2.planes), res2.nScans));
% (the first y block may end at maxCycles here: plane B's mirror shifts plane A)
check(numel(res2.axisLog) >= 3 && all(contains(res2.axisLog(end-1:end), 'within 5%')), ...
    sprintf('axis log: %s', strjoin(res2.axisLog, ' | ')));

% ---------------- 3. STOP during pass 1: stops at once, mirrors stay ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
v3 = LineAlignView('stop test', 'y');
o3 = common; o3.liveView = v3;
nScan = 0; stopAt = 4; stopKind = 'now'; vStop = v3;
res3 = alignStedLine(o3);
stopAt = inf;
cA = ctrl.getPosition(1:4);
check(contains(res3.stopReason, 'STOP') && numel(res3.planes) == 1 && nScan <= 5, ...
    sprintf('STOP after %d scans: "%s", %d plane(s)', nScan, res3.stopReason, numel(res3.planes)));
check(isequal(ctrl.getPosition(1:4), cA), 'mirrors stay where they were');
close(v3.fig);

% ---------------- 4. Finish during pass 2: this plane goes to its target, then stops ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
v4 = LineAlignView('finish test', 'y');
o4 = common; o4.liveView = v4;
nScan = 0; stopAt = 9; stopKind = 'finish'; vStop = v4;
res4 = alignStedLine(o4);
stopAt = inf;
P4 = res4.planes;
check(contains(res4.stopReason, 'Finish') && numel(P4) == 1 && isfinite(P4(1).target), ...
    sprintf('Finish: "%s", %d plane, target %+.3f, end %+.3f', res4.stopReason, numel(P4), P4(1).target, P4(1).bEnd));
close(v4.fig);

% ---------------- 5. no bead in the xy scan: stops, nothing moves ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
c0 = ctrl.getPosition(1:4);
nScan = 0; beadShift = @(n) [4 4];
res5 = alignStedLine(common);
beadShift = @(n) [0 0];
check(contains(res5.stopReason, 'no bead shadow') && isequal(ctrl.getPosition(1:4), c0) && ~res5.ok, ...
    sprintf('no bead: "%s", counters unchanged', res5.stopReason));

% ---------------- 6. some lines lose count (zeros): scanned again, not used ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
nScan = 0; zeroCalls = [3 7 8];
o6 = common; o6.outDir = fullfile(tmp, 's6'); mkdir(o6.outDir);
res6 = alignStedLine(o6);
zeroCalls = [];
d6 = dir(fullfile(o6.outDir, 'stedLine_*'));
T6 = readtable(fullfile(d6(1).folder, d6(1).name, 'scans.csv'), 'Delimiter', ',');
nNot = nnz(strcmp(T6.status, 'not used'));
check(nNot == 3 && isempty(strfind(res6.stopReason, 'incomplete')) && numel(res6.planes) == 2, ...
    sprintf('3 lines with zeros scanned again (%d "not used" in scans.csv), run finished: %s', nNot, res6.stopReason));

% ---------------- 7. lines always lose count: stops, nothing moved ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
nScan = 0; zeroAll = true;
c0 = ctrl.getPosition(1:4);
res7 = alignStedLine(common);
zeroAll = false;
check(contains(res7.stopReason, 'line scan incomplete') && isequal(ctrl.getPosition(1:4), c0) && ~res7.ok, ...
    sprintf('always zeros: "%s", counters unchanged', res7.stopReason));

% ---------------- 8. the shadow jumps along the line (another bead): stops ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
nScan = 0; beadShift = @(n) [0 0.9] * (n >= 6);
res8 = alignStedLine(common);
beadShift = @(n) [0 0];
check(contains(res8.stopReason, 'jumped') && ~res8.ok, sprintf('shadow jumped 0.9 um: "%s"', res8.stopReason));

% ---------------- 8b. the shadow drifts slowly along the line: the line follows, then stops at maxShift ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
nScan = 0; beadShift = @(n) [0 0.12] * max(0, n - 2);
o8 = common; o8.outDir = fullfile(tmp, 's8'); mkdir(o8.outDir);
res8b = alignStedLine(o8);
beadShift = @(n) [0 0];
nFollow = nnz(contains(res8b.scanLog, 'the line follows the shadow'));
check(contains(res8b.stopReason, 'from the xy scan''s middle') && nFollow >= 2 && ~res8b.ok, ...
    sprintf('slow drift: the line followed %d times, then "%s"', nFollow, res8b.stopReason));

% ---------------- 9. axis x: lines along x, only the x axes move ----------------
resetOptics([0.25 0.1], [0.3 0.1]);
c0 = ctrl.getPosition(1:4);
o9 = common; o9.axis = 'x';
res9 = alignStedLine(o9);
c9 = ctrl.getPosition(1:4);
[aAx, aBx] = truthA(1);
check(numel(res9.planes) == 2 && c9(2) == c0(2) && c9(4) == c0(4) && all([res9.planes.done]) && abs(aBx) < 0.08, ...
    sprintf('axis x: only x moved (%s -> %s), planes done, plane B one-sidedness %+.2f (A %+.2f)', mat2str(c0), ...
    mat2str(c9), aBx, aAx));

% ---------------- 10. the question before the move: back / stay ----------------
resetOptics([0.1 0.25], [0.1 0.3]);
o10 = common; o10.answerFcn = @(P, rec) 'back';
res10 = alignStedLine(o10);
P10 = res10.planes;
check(numel(P10) == 2 && all(strcmp({P10.choice}, 'back')) && all(abs([P10.bEnd] - [P10.bStart]) <= 0.012), ...
    sprintf('answer "back": balance back to the start: A %+.3f -> %+.3f, B %+.3f -> %+.3f', P10(1).bStart, P10(1).bEnd, ...
    P10(min(2, end)).bStart, P10(min(2, end)).bEnd));
resetOptics([0.1 0.25], [0.1 0.3]);
o11 = common; o11.answerFcn = @(P, rec) 'stay';
res11 = alignStedLine(o11);
nMid = nnz(contains(res11.scanLog, 'to-mid'));
check(numel(res11.planes) == 2 && all(strcmp({res11.planes.choice}, 'stay')) && nMid == 0, ...
    sprintf('answer "stay": no move to the middle (%d lines "to-mid")', nMid));

% ---------------- 11. the question in the window: the "Go" button (clicked by a timer) ----------------
resetOptics([0.1 0.25], [0.1 0.3]);
v12 = LineAlignView('ask test', 'y');
o12 = common; o12.liveView = v12; o12.answerFcn = [];
tm = timer('StartDelay', 0.5, 'Period', 0.3, 'ExecutionMode', 'fixedSpacing', 'TimerFcn', @(~, ~) v12.setAnswer(1));
start(tm);
res12 = alignStedLine(o12);
stop(tm); delete(tm);
asked = nnz(contains(v12.explainLog, 'to the middle?'));
check(numel(res12.planes) == 2 && all(strcmp({res12.planes.choice}, 'go')) && all([res12.planes.done]) && asked >= 2, ...
    sprintf('window question answered with the Go button: %d questions, both planes went to the middle', asked));
close(v12.fig);

% ---------------- 12. "Go, and don't ask again": asked once, then it goes on its own ----------------
resetOptics([0.1 0.25], [0.1 0.3]);
nAsked = 0;
o13 = common; o13.maxCycles = 2; o13.answerFcn = @answerGoAll;
res13 = alignStedLine(o13);
check(nAsked == 1 && numel(res13.planes) >= 3 && all(strcmp({res13.planes.choice}, 'go')), ...
    sprintf('"Go, don''t ask again": asked %d time(s) in %d planes, all went to the middle', nAsked, numel(res13.planes)));

% ---------------- 13. a very bright point in every scan (17 Dec): no line or scan thrown out ----------------
% (last, so the cases above get the same random noise as before)
resetOptics([0.1 0.2], [0.1 0.2]);
nScan = 0; brightPt = true;
o14 = common; o14.outDir = fullfile(tmp, 's14'); mkdir(o14.outDir);
res14 = alignStedLine(o14);
brightPt = false;
d14 = dir(fullfile(o14.outDir, 'stedLine_*'));
T14 = readtable(fullfile(d14(1).folder, d14(1).name, 'scans.csv'), 'Delimiter', ',');
nNot14 = nnz(strcmp(T14.status, 'not used'));
check(nNot14 == 0 && isempty(strfind(res14.stopReason, 'incomplete')) && numel(res14.planes) == 2, ...
    sprintf('a point 50 x the background: %d scans "not used", run finished: %s', nNot14, res14.stopReason));
check(strcmp(res14.beadKind, 'shadow'), sprintf('the hot pixel does not make the shadow a bright bead (beadKind %s)', res14.beadKind));

% ---------------- 14. a BRIGHT bead on a dark background (the red bead, 17 Dec) ----------------
resetOptics([0.1 0.25], [0.1 0.3]);
nScan = 0; brightBead = true;
[aA0, aB0] = truthA(2);
c0 = ctrl.getPosition(1:4);
res15 = alignStedLine(common);
[aA1, aB1] = truthA(2);
pl = res15.planes;
check(strcmp(res15.beadKind, 'bright') && numel(pl) == 2 && ~contains(res15.stopReason, {'no bead', 'no clear', 'lost'}), ...
    sprintf('bright bead seen as bright, both planes done: %s', res15.stopReason));
% (the balance of a bright spot jitters about 0.01-0.02 from line to line
% with counting noise: within 0.02 of the target)
check(numel(pl) == 2 && all([pl.done]) && all(abs([pl.bEnd] - [pl.target]) <= 0.02) && all(pl(1).edgesOk), sprintf(['bright bead: each plane ' ...
    'to its target: A %+.3f -> %+.3f (target %+.3f), B %+.3f -> %+.3f (target %+.3f)'], pl(1).bStart, pl(1).bEnd, ...
    pl(1).target, pl(end).bStart, pl(end).bEnd, pl(end).target));
check(abs(aB1) < 0.5 * abs(aB0), sprintf('bright bead: true one-sidedness at plane B %+.2f -> %+.2f (plane A %+.2f -> %+.2f)', ...
    aB0, aB1, aA0, aA1));
% the same bright bead, forced 'shadow': stops at the xy scan, nothing moves
resetOptics([0.1 0.25], [0.1 0.3]);
nScan = 0; c0 = ctrl.getPosition(1:4);
o16 = common; o16.beadKind = 'shadow';
res16 = alignStedLine(o16);
brightBead = false;
check(contains(res16.stopReason, 'no bead shadow') && isequal(ctrl.getPosition(1:4), c0), ...
    sprintf('bright bead with beadKind ''shadow'': "%s", counters unchanged', res16.stopReason));

% ---------------- 20. ONE plane (z0) with sted2 only ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
c20 = ctrl.getPosition(1:4);
o20 = common; o20.zPlanes = M.z0 + M.d; o20.maxCycles = 2;
res20 = alignStedLine(o20);
c20b = ctrl.getPosition(1:4);
check(~isempty(res20.planes) && all([res20.planes.plane] == 1) && all(strcmp({res20.planes.mirror}, 'sted2')) ...
    && isequal(c20b(1:3), c20(1:3)) && sum([res20.planes.nLines]) >= 6, ...
    sprintf('one plane: %d plane run(s), all with sted2 y (%d lines); sted1 and sted2 x untouched (%s -> %s); %s', ...
    numel(res20.planes), sum([res20.planes.nLines]), ...
    mat2str(c20), mat2str(c20b), res20.stopReason));
try
    alignStedLine(struct('zPlanes', 1, 'planeMirrors', {{'sted2', 'sted1'}}, 'scanFcn', @fakeScan, 'live', false, 'outDir', ''));
    check(false, 'one plane with two mirrors is refused');
catch e20
    check(contains(e20.message, 'one STED mirror per plane'), ['one plane with two mirrors is refused: ' e20.message]);
end

% ---------------- 21. pass 1 ends too dim: pass 2 still crosses back past the start (20 Dec 2026) ----------------
resetOptics([0.1 0.2], [0.1 0.2]);
o21 = common; o21.zPlanes = M.z0 - M.d; o21.dimFrac = 0.9;     % pass 1 ends dim after a step or two
res21 = alignStedLine(o21);
lg21 = res21.scanLog(contains(res21.scanLog, 'pass-'));
neg21 = ~isempty(regexp(strjoin(lg21, ' '), 'pass-.*?\(-\d+\)', 'once'));
check(~isempty(res21.planes) && neg21 && numel(lg21) >= 3, ...
    sprintf('pass 1 too dim, pass 2 still went to the - side (%d pass- lines): %s', numel(lg21), res21.planes(1).why));

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    % ----------------------------------------------------------------
    function c = answerGoAll(~, ~)
        nAsked = nAsked + 1;
        c = 'goall';
    end

    function S = fakeScan(c, z, oo)
        nScan = nScan + 1;
        if nScan >= stopAt && ~isempty(vStop), vStop.requestStop(stopKind); end
        track();
        dz = z - M.z0;
        a = zeros(1, 2); cxy = zeros(1, 2); vis = 1;
        for ax = 1:2
            p = pNow(ax); f = fNow(ax);
            a(ax) = max(-0.95, min(0.95, M.cp * p - sign(dz) * M.kap * f));
            cxy(ax) = M.bead(ax) + M.shift * f + M.lean * p * dz;
            vis = vis * exp(-f^2 / (2 * 0.9^2));
        end
        cxy = cxy + beadShift(nScan);
        hw = oo.window / 2;
        xv = c(1) + linspace(-hw(1), hw(1), oo.points(1));
        yv = c(2) + linspace(-hw(2), hw(2), oo.points(2));
        [X, Y] = meshgrid(xv, yv);
        R = hypot(X - cxy(1), Y - cxy(2));
        cphi = (X - cxy(1)) ./ max(R, 1e-9); sphi = (Y - cxy(2)) ./ max(R, 1e-9);
        side = 1 + a(1) * cphi + a(2) * sphi;
        if brightBead
            % a bright spot (core FWHM 0.6 um, 970 kcps on 30) and a faint
            % ring, brighter on its one-sided side (coma); counting noise
            spot = exp(-log(2) * (R / 0.3).^2) + 0.3 * exp(-(R - 0.55).^2 / (2 * 0.18^2)) .* max(side, 0);
            img0 = 30 + vis * 970 * spot;
            img = max(img0 + sqrt(img0 / 5) .* randn(size(X)), 1);   % kcps; 5 ms: counts = 5 x kcps
        else
            shadow = M.depth * exp(-log(2) * (R / 0.6).^4) .* (1 - 0.3 * (side - 1));
            rim = M.rim * exp(-(R - 1.1).^2 / (2 * 0.25^2)) .* side;
            img = vis * M.bg * (1 - shadow + rim) + M.noise * randn(size(X));
            img = max(img, 1);
        end
        isLine = any(oo.points == 1);
        if isLine && (zeroAll || ismember(nScan, zeroCalls))
            img(2:2:end) = 0;               % counting out of step: every other point 0
        end
        if brightPt
            img(ceil(numel(img) / 2) + 1) = 50 * M.bg;   % a bright point near the middle
        end
        S = struct('img', img, 'xv', xv, 'yv', yv, 'z', z);
    end

    function p = pNow(ax)
        p = M.p0(ax) + (600 * th2(ax) - 200 * M.g * th1(ax)) * 1e-6;
    end

    function f = fNow(ax)
        f = M.f0(ax) + 1.8e-3 * (th2(ax) - M.g * th1(ax));
    end

    function track()
        % the beam follows the counters (sted2 + steps 1.42x its - steps)
        cnt = ctrl.getPosition(1:4);
        dl = cnt - last; last = cnt;
        for ax = 1:2
            d2 = dl(2 + ax); d1 = dl(ax);
            th2(ax) = th2(ax) + ifelseT(d2 > 0, 1.42, 1.0) * d2;
            th1(ax) = th1(ax) + d1;
        end
    end

    function [aA, aB] = truthA(ax)
        track();
        aA = M.cp * pNow(ax) + M.kap * fNow(ax);
        aB = M.cp * pNow(ax) - M.kap * fNow(ax);
    end

    function resetOptics(p0, f0)
        th1 = [0 0]; th2 = [0 0]; last = ctrl.getPosition(1:4);
        M.p0 = p0; M.f0 = f0;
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
