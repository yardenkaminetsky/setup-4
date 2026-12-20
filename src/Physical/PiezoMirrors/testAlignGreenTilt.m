function ok = testAlignGreenTilt(seed)
% testAlignGreenTilt - alignGreenTilt offline: dummy mirrors (no hardware)
% and a simulated BRIGHT bead whose lean in xz / yz follows the walking
% mirror's x / y. The mirror's - steps count only 0.8 of its + steps (so
% the counter alone cannot find the way back), and the bead moves with the
% mirror (so every scan must be re-centred on it).
%
%   ok = testAlignGreenTilt();      % seed 7
%
% Run with figures hidden: set(groot, 'DefaultFigureVisible', 'off').

if nargin < 1 || isempty(seed), seed = 7; end
rng(seed);
nPass = 0; nFail = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true, 'stepRate', 2000)};
cfg.mirrors = { ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'green', 'channels', [3 4], 'maxSingleMove', 2000)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('green1').controller;

% the bead: lean = L0 + gL * (effective mirror position); straight at
% -L0 ./ gL = [-250 +250] steps of the walking mirror (symmetry ~0.7 at the start, as the red bead of 16 Dec)
M = struct('bead', [3324.90 734.30 4906.50], 'L0', [0.30 -0.25], 'gL', [1.2e-3 1e-3], 'gPos', [0.0015 -0.0012], ...
    'gZ', 0.0004, 'sig', 1500, 'pk', 970, 'bg', 30, 'wa', 0.7, 'wz', 1.7, 'minus', 0.8, 'lobe', 0.06);
modelCh = [1 2];                 % the channels of the mirror that drives the bead (green1)
th = [0 0]; last = ctrl.getPosition(1:4);
nScan = 0; zeroCalls = []; zeroAll = false; jumpAt = inf; noBead = false; kinds = {}; t00 = tic; scanT = []; slipCalls = []; slipAll = false;
common = struct('centre', M.bead(1:2) + [0.2 -0.15], 'z', M.bead(3) + 0.3, 'scanFcn', @fakeScan, 'settle_s', 0, ...
    'outDir', '', 'live', false, 'answerFcn', @(P) 'go', 'maxRounds', 4, 'zeroWait_s', 0);

% ---------------- 1. both axes leaning: walk, find the best, steer there; aligned ----------------
resetBead([0.30 -0.25]);
[l0, p0] = truth();
c0 = ctrl.getPosition(1:4);
o1 = common; o1.outDir = tmp;
res = alignGreenTilt(o1);
c1 = ctrl.getPosition(1:4);
[l1, p1] = truth();
check(isequal(c1(3:4), c0(3:4)) && all(c1(1:2) ~= c0(1:2)), ...
    sprintf('only green1 moved, both its axes: counters %s -> %s', mat2str(c0), mat2str(c1)));
check(res.ok && contains(res.stopReason, 'aligned'), sprintf('aligned: %s', res.stopReason));
check(all(abs(l1) <= 0.06), sprintf('true lean xz %+.3f -> %+.3f, yz %+.3f -> %+.3f', l0(1), l1(1), l0(2), l1(2)));
A1 = res.axes;
r1 = A1([A1.round] == 1 & ~[A1.skipped]);
okEdges = ~isempty(r1) && all(arrayfun(@(P) contains(P.why1, 'the edge') && contains(P.why2, 'the edge'), r1));
check(okEdges, sprintf('round 1: an edge on both sides of each axis (%s)', strjoin(arrayfun(@(P) ...
    sprintf('%s: %s | %s', P.axis, P.why1, P.why2), r1, 'UniformOutput', false), ' || ')));
check(all(abs(res.centre - p1) <= [0.15 0.15 0.2]), sprintf(['the scans followed the bead (it moved %.2f um): ' ...
    'last centre %s, bead %s'], norm(p1 - p0), mat2str(res.centre, 6), mat2str(p1, 6)));
d1 = dir(fullfile(tmp, 'greenTilt_*'));
fl = dir(fullfile(d1(1).folder, d1(1).name));
have = {fl.name};
check(all(ismember({'scans.csv', 'summary.txt', 'result.mat'}, have)), sprintf('saved: %s', strjoin(have(3:end), ', ')));
T1 = readtable(fullfile(d1(1).folder, d1(1).name, 'scans.csv'), 'Delimiter', ',');
walked = A1(~[A1.skipped] & strcmp({A1.choice}, 'go'));
nTo = nnz(strcmp(T1.pass, 'to-best'));
check(~isempty(walked) && all([walked.reached]) && nTo >= numel(walked), sprintf(['to the best point steered by ' ...
    'scans: %d to-best scans for %d walks, reached %s'], nTo, numel(walked), mat2str([walked.reached])));
check(all(ismember(T1.kind, {'xy', 'xz', 'yz'})) && nnz(strcmp(T1.kind, 'xy')) >= 2, sprintf('scans.csv: %d scans (%d xy, %d xz, %d yz)', ...
    height(T1), nnz(strcmp(T1.kind, 'xy')), nnz(strcmp(T1.kind, 'xz')), nnz(strcmp(T1.kind, 'yz'))));
check(all(T1.na == 25 & T1.nb == 25), sprintf('the same number of points on x, y and z in every scan: %s x %s', ...
    mat2str(unique(T1.na)'), mat2str(unique(T1.nb)')));
iXz = find(strcmp(T1.kind, 'xz'), 1); iYz = find(strcmp(T1.kind, 'yz'), 1);
check(height(T1) >= 2 && strcmp(T1.kind{1}, 'xy') && strcmp(T1.kind{2}, 'yz') && ~isempty(iXz) && iXz > iYz ...
    && strcmp(T1.kind{iXz - 1}, 'xy'), sprintf('yz first, then xy + xz: scans %s ...', strjoin(T1.kind(1:min(end, iXz))', ' ')));
check(~any(contains(string(T1.note), 'picture jumped')), sprintf('no stage jump seen in %d scans without one', height(T1)));
fprintf('%s\n', strjoin(arrayfun(@(P) P.resultLine, A1, 'UniformOutput', false), newline));

% ---------------- 2. already straight: nothing moves ----------------
resetBead([0.01 -0.01]);
c0 = ctrl.getPosition(1:4); nScan = 0;
o2 = common; o2.skipStraight = true; o2.doneLean = 0.03;   % (default: walk anyway in round 1)
res2 = alignGreenTilt(o2);
check(res2.ok && isequal(ctrl.getPosition(1:4), c0) && nScan <= 6, sprintf('already straight: %s; %d scans, nothing moved', ...
    res2.stopReason, nScan));

% ---------------- 3. answer "back": back to the start lean ----------------
resetBead([0.30 -0.25]);
o3 = common; o3.axes = 'x'; o3.maxRounds = 1; o3.answerFcn = @(P) 'back';
res3 = alignGreenTilt(o3);
l3 = truth();
check(abs(l3(1) - 0.30) <= 0.05 && strcmp(res3.axes(1).choice, 'back'), sprintf('answer "back": true xz lean %+.3f (start +0.30)', l3(1)));

% ---------------- 4. answer "stay": no move to the best ----------------
resetBead([0.30 -0.25]);
o4 = common; o4.axes = 'x'; o4.maxRounds = 1; o4.answerFcn = @(P) 'stay'; o4.outDir = fullfile(tmp, 's4'); mkdir(o4.outDir);
alignGreenTilt(o4);
d4 = dir(fullfile(o4.outDir, 'greenTilt_*'));
T4 = readtable(fullfile(d4(1).folder, d4(1).name, 'scans.csv'), 'Delimiter', ',');
check(~any(strcmp(T4.pass, 'to-best')), sprintf('answer "stay": %d to-best scans', nnz(strcmp(T4.pass, 'to-best'))));

% ---------------- 5. no bead: stops at the xy scan, nothing moves ----------------
resetBead([0.30 -0.25]); noBead = true;
c0 = ctrl.getPosition(1:4);
res5 = alignGreenTilt(common);
noBead = false;
check(contains(res5.stopReason, 'no bright bead in the xy scan') && isequal(ctrl.getPosition(1:4), c0) && ~res5.ok, ...
    sprintf('no bead: "%s", nothing moved', res5.stopReason));

% ---------------- 6. two scans lose count (zeros): scanned again, run goes on ----------------
resetBead([0.30 -0.25]); nScan = 0; zeroCalls = [3 6]; scanT = [];
o6 = common; o6.axes = 'x'; o6.maxRounds = 1; o6.outDir = fullfile(tmp, 's6'); mkdir(o6.outDir); o6.zeroWait_s = 0.5;
res6 = alignGreenTilt(o6);
zeroCalls = [];
d6 = dir(fullfile(o6.outDir, 'greenTilt_*'));
T6 = readtable(fullfile(d6(1).folder, d6(1).name, 'scans.csv'), 'Delimiter', ',');
check(nnz(strcmp(T6.status, 'not used')) == 2 && ~contains(res6.stopReason, 'incomplete'), ...
    sprintf('2 scans with zeros scanned again (%d "not used"): %s', nnz(strcmp(T6.status, 'not used')), res6.stopReason));
gap6 = diff(scanT);
check(numel(gap6) >= 6 && all(gap6([3 6]) >= 0.5) && all(gap6([1 2 4 5]) < 0.5), sprintf(['it waited zeroWait_s ' ...
    '(0.5 s) before each repeat only: gaps between scans %s s'], mat2str(round(gap6(1:min(end, 7)), 2))));

% ---------------- 7. always zeros: stops, nothing moves ----------------
resetBead([0.30 -0.25]); zeroAll = true;
c0 = ctrl.getPosition(1:4);
res7 = alignGreenTilt(common);
zeroAll = false;
check(contains(res7.stopReason, 'incomplete') && isequal(ctrl.getPosition(1:4), c0), sprintf('always zeros: "%s", nothing moved', ...
    res7.stopReason));

% ---------------- 8. the bead jumps (another bead): stops ----------------
resetBead([0.30 -0.25]); nScan = 0; jumpAt = 7;
res8 = alignGreenTilt(common);
jumpAt = inf;
check(contains(res8.stopReason, 'jumped') && ~res8.ok, sprintf('the bead jumped: "%s"', res8.stopReason));

% ---------------- 9. mirror green2: only green2 moves ----------------
resetBead([0.30 -0.25]); modelCh = [3 4]; last = ctrl.getPosition(1:4);
c0 = ctrl.getPosition(1:4);
o9 = common; o9.mirror = 'green2';
res9 = alignGreenTilt(o9);
c9 = ctrl.getPosition(1:4);
l9 = truth();
modelCh = [1 2]; last = ctrl.getPosition(1:4);
check(isequal(c9(1:2), c0(1:2)) && all(c9(3:4) ~= c0(3:4)) && res9.ok && all(abs(l9) <= 0.06), ...
    sprintf('mirror green2: only green2 moved (%s -> %s), %s, lean %s', mat2str(c0), mat2str(c9), res9.stopReason, mat2str(l9, 2)));

% ---------------- 10. axes 'x': only xz, only the mirror's x ----------------
resetBead([0.30 -0.25]); kinds = {};
c0 = ctrl.getPosition(1:4);
o10 = common; o10.axes = 'x';
res10 = alignGreenTilt(o10);
c10 = ctrl.getPosition(1:4);
check(all(ismember(kinds, {'xy', 'xz'})) && c10(2) == c0(2) && c10(1) ~= c0(1) && res10.ok, ...
    sprintf('axes x: scans %s only, only green1 x moved: %s', strjoin(unique(kinds), '/'), res10.stopReason));

% ---------------- 11. two scans with a stage jump: fixed in place (no rescan), run goes on ----------------
resetBead([0.30 -0.25]); nScan = 0; slipCalls = [2 5];
o11 = common; o11.axes = 'x'; o11.maxRounds = 1; o11.outDir = fullfile(tmp, 's11'); mkdir(o11.outDir);
res11 = alignGreenTilt(o11);
slipCalls = [];
d11 = dir(fullfile(o11.outDir, 'greenTilt_*'));
T11 = readtable(fullfile(d11(1).folder, d11(1).name, 'scans.csv'), 'Delimiter', ',');
n11 = nnz(strcmp(T11.status, 'used') & contains(string(T11.note), 'IMAGE FIXED'));
check(n11 == 2 && ~any(strcmp(T11.status, 'not used')) && res11.ok, sprintf(['2 scans with a stage jump (-0.22 um) ' ...
    'fixed and used, no rescan: %d "IMAGE FIXED"; %s'], n11, res11.stopReason));

% ---------------- 12. every scan jumps: each one fixed; the measured lean is the true one ----------------
resetBead([0.30 -0.25]); nScan = 0; slipAll = true;
o12 = common; o12.axes = 'x'; o12.maxRounds = 1; o12.answerFcn = @(P) 'stay'; o12.maxScansPass = 2;
o12.outDir = fullfile(tmp, 's12'); mkdir(o12.outDir);
res12 = alignGreenTilt(o12);
slipAll = false;
d12 = dir(fullfile(o12.outDir, 'greenTilt_*'));
T12 = readtable(fullfile(d12(1).folder, d12(1).name, 'scans.csv'), 'Delimiter', ',');
u12 = strcmp(T12.status, 'used') & strcmp(T12.kind, 'xz');
st12 = find(u12 & strcmp(T12.pass, 'start'), 1);
l12 = NaN; if ~isempty(st12), l12 = T12.lean(st12); end
check(~isempty(st12) && contains(string(T12.note(st12)), 'IMAGE FIXED') && abs(l12 - 0.30) <= 0.06, ...
    sprintf('every scan jumps: the start scan fixed and used, lean %+.3f (true +0.30)', l12));

% ---------------- 13. an aligned point during a pass: "stay here" ends the axis there ----------------
resetBead([0.30 -0.25]); nScan = 0;
o13 = common; o13.axes = 'x'; o13.maxRounds = 1; o13.answerFcn = @(P) answer13(P); o13.step = 20; o13.passAdapt = true; o13.doneLean = 0.03;   % small steps, so a pass scan lands on lean ~0
res13 = alignGreenTilt(o13);
l13 = truth();
check(strcmp(res13.axes(1).choice, 'stay') && contains(res13.axes(1).why, 'aligned point') && abs(l13(1)) <= 0.06, ...
    sprintf('aligned point in pass: stayed there (%s), true xz lean %+.3f, %d scans', res13.axes(1).why, l13(1), nScan));

% ---------------- 14. a local minimum: 'Continue the search' goes past maxTravel and finds lean 0 ----------------
gL0 = M.gL; M.gL(1) = 0.5e-3;          % lean 0 at about -1050 counter steps: beyond maxTravel 600
resetBead([0.40 -0.25]); nScan = 0; nMore14 = 0;
o14 = common; o14.axes = 'x'; o14.maxRounds = 1; o14.answerFcn = @(P) answer14(P);
c14 = ctrl.getPosition(1:4);
res14 = alignGreenTilt(o14);
l14 = truth(); c14b = ctrl.getPosition(1:4);
M.gL = gL0;
check(nMore14 == 1 && contains(res14.axes(1).why2, 'search 1') && c14b(modelCh(1)) - c14(modelCh(1)) < -600 && abs(l14(1)) <= 0.03, ...
    sprintf('continue the search: past maxTravel to %+d steps, true xz lean %+.3f (%s)', c14b(modelCh(1)) - c14(modelCh(1)), ...
    l14(1), res14.axes(1).why2));

% ---------------- 15. 'Wrong way - turn around' in pass 1: the pass ends, pass 2 goes the other way ----------------
resetBead([0.30 -0.25]); nScan = 0; nTurn15 = 0;
o15 = common; o15.axes = 'x'; o15.maxRounds = 1; o15.turnFcn = @(q) turn15(q);
res15 = alignGreenTilt(o15);
P15 = res15.axes(1);
check(nTurn15 > 1 && contains(P15.why1, 'you said: the wrong way') && ~contains(P15.why2, 'you said'), ...
    sprintf('wrong way in pass 1: pass 1 "%s", pass 2 "%s"', P15.why1, P15.why2));

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    % ----------------------------------------------------------------
    function S = fakeScan(kind, c, oo)
        nScan = nScan + 1; kinds{end + 1} = kind; scanT(end + 1) = toc(t00);
        track();
        [lean, pos] = truth();
        if nScan >= jumpAt, pos = pos + [1.4 1.4 0]; end
        vis = exp(-sum(th.^2) / (2 * M.sig^2));
        hw = oo.window / 2;
        switch kind
            case 'xy', ca = c(1); cb = c(2);
            case 'xz', ca = c(1); cb = c(3);
            case 'yz', ca = c(2); cb = c(3);
        end
        a = ca + linspace(-hw(1), hw(1), oo.points(1));
        b = cb + linspace(-hw(2), hw(2), oo.points(2));
        [A, B] = meshgrid(a, b);
        switch kind
            case 'xy'
                spot = exp(-4 * log(2) * ((A - pos(1)).^2 + (B - pos(2)).^2) / 0.6^2);
            otherwise
                k = 1 + strcmp(kind, 'yz');
                dz = B - pos(3);
                u = (A - pos(k)) - lean(k) * dz;
                if slipAll || ismember(nScan, slipCalls), u = u + 0.22 * (B > pos(3) + 0.05); end   % the stage jumps -0.22 um
                spot = exp(-4 * log(2) * (u.^2 / M.wa^2 + dz.^2 / M.wz^2)) + ...
                    M.lobe * exp(-((u - 0.55).^2 + dz.^2 / 4) / (2 * 0.2^2));
        end
        img0 = M.bg + ~noBead * vis * M.pk * spot;
        img = max(img0 + sqrt(img0 / 5) .* randn(size(img0)), 1);      % kcps; 5 ms: counts = 5 x kcps
        if zeroAll || ismember(nScan, zeroCalls), img(3, 2:2:end) = 0; end
        S = struct('img', img, 'a', a, 'b', b);
    end

    function track()
        p = ctrl.getPosition(1:4);
        d = p(modelCh) - last(modelCh);
        th = th + d .* (d > 0) + M.minus * d .* (d < 0);
        last = p;
    end

    function [lean, pos] = truth()
        track();
        lean = M.L0 + M.gL .* th;
        pos = M.bead + [M.gPos .* th, M.gZ * th(1)];
    end

    function resetBead(L0)
        M.L0 = L0; th = [0 0]; last = ctrl.getPosition(1:4);
    end

    function a = answer14(P)
        % test 14: 'more' at the first best-point question, then go; continue at aligned points
        if isfield(P, 'question') && strcmp(P.question, 'aligned'), a = 'continue'; return; end
        if nMore14 == 0, nMore14 = 1; a = 'more'; else, a = 'go'; end
    end

    function tf = turn15(~)
        % test 15: 'wrong way' at the first pass scan only
        nTurn15 = nTurn15 + 1; tf = nTurn15 == 1;
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function a = answer13(P)
% test 13: stay at an aligned point found in a pass; otherwise go
if isfield(P, 'question') && strcmp(P.question, 'aligned'), a = 'here'; else, a = 'go'; end
end
