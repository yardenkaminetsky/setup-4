function ok = testAlignGreenTwoZ(seed)
% testAlignGreenTwoZ - alignGreenTwoZ offline: dummy green mirrors (no
% hardware) and a simulated gold bead. Per axis, the line's peak moves with
% z by the lean (green1 changes it most), and the +dz line is one-sided by
% the skew (green2 changes it most); both mirrors change both a little.
%
%   ok = testAlignGreenTwoZ();     % seed 7
%
% Run with figures hidden: set(groot, 'DefaultFigureVisible', 'off').

if nargin < 1 || isempty(seed), seed = 7; end
rng(seed);
nPass = 0; nFail = 0;
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close()); %#ok<NASGU>
cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true, 'stepRate', 5000)};
cfg.mirrors = { ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'green', 'channels', [3 4], 'maxSingleMove', 2000)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('green1').controller;
G = [0 0 0 0]; lastC = ctrl.getPosition(1:4); nLost = 0; nPick = 0; nFlat = 0;

bead = [3324.9 734.3 4906.5];
M = struct('L0', [0.10 -0.08], 'k11', [1.0e-3 -0.9e-3], 'k12', [2e-4 -2e-4], ...
    'S0', [0.20 -0.15], 'k21', [1e-4 1e-4], 'k22', [-1.0e-3 0.8e-3], 'p1', 1e-3, 'p2', 5e-4, 'minus', 0.8);
c0 = ctrl.getPosition(1:4);
common = struct('centre', bead(1:2) + [0.1 -0.1], 'z0', bead(3), 'scanFcn', @fakeScan, 'settle_s', 0, ...
    'outDir', '', 'live', false, ...
    'mode', 'estimate', 'dirFile', '', 'symTol', 0.05, 'linePoints', 61, 'askMoves', false, 'dimKcps', 18, 'symProbeSteps', 3, 'probeStep', 40, 'symStep', 40, 'maxStep', 200, 'maxTravel', 1500);     % (the simulated bead changes ~10x faster per step than the real one)

% 1. both axes: aligned, the true peaks matched and +dz symmetric
res = alignGreenTwoZ(common);
[L, S] = truth();
check(res.ok && contains(res.stopReason, 'aligned'), sprintf('aligned: %s (rounds %d)', res.stopReason, res.rounds));
check(all(abs(1.5 * L) <= 0.07), sprintf('true peak difference x %+.3f, y %+.3f um', 1.5 * L));
check(all(abs(S) <= 0.07), sprintf('true skew at +dz x %+.3f, y %+.3f', S));
c1 = ctrl.getPosition(1:4);
check(all(c1 ~= c0), sprintf('both green mirrors, both axes moved: %s -> %s', mat2str(c0), mat2str(c1)));
check(any(strcmp({res.steps.step}, 'match')) && all(strcmp({res.steps(strcmp({res.steps.step}, 'match')).mirror}, 'green1')) ...
    && all(strcmp({res.steps(strcmp({res.steps.step}, 'symmetry')).mirror}, 'green2')), ...
    'match by green1, symmetry by green2');

% 1a. the xy scan found the bead (centre was 0.14 um off)
check(isfield(res, 'bead') && norm(res.bead - bead(1:2)) <= 0.05, sprintf('xy scan: bead found at %s (true %s)', ...
    mat2str(res.bead, 6), mat2str(bead(1:2), 6)));

% 1i. the xz scan: z0 0.8 um off -> the brightest z is the bead's focus
o13 = common; o13.focusFirst = true; o13.z0 = bead(3) + 0.8; o13.axes = 'x'; o13.maxRounds = 1; o13.axisPasses = 1;
res13 = alignGreenTwoZ(o13);
check(~isempty(res13.xz) && abs(res13.z(1) - bead(3)) <= 0.1 && abs(diff(res13.z) - 1.5) < 1e-9, ...
    sprintf('xz scan: brightest z %.3f (true %.3f, started at %.3f); lines at %s', ifelse(isempty(res13.xz), NaN, res13.xz.zBest), ...
    bead(3), o13.z0, mat2str(res13.z, 7)));

% 1b. round 1: all x steps come before any y step
s1 = res.steps([res.steps.round] == 1);
ix = find([s1.axis] == 'x'); iy = find([s1.axis] == 'y');
check(~isempty(ix) && ~isempty(iy) && max(ix) < min(iy), sprintf('round 1: x passes %s, then y passes %s', ...
    mat2str(unique([s1(ix).pass])), mat2str(unique([s1(iy).pass]))));

% 1d. a line with no peak: you click it (pickFcn), the run goes on
resetMirrors();
nPick = 0;
o7 = common; o7.axes = 'x'; o7.maxRounds = 1; o7.axisPasses = 1; o7.scanFcn = @oneFlat; o7.pickFcn = @pickTrue;
res7 = alignGreenTwoZ(o7);
check(nPick == 1 && ~contains(res7.stopReason, 'STOPPED'), sprintf('no peak: chosen by hand (%d), the run went on: %s', nPick, res7.stopReason));

% 1c. the bead is lost: the line is scanned again, then the run stops
resetMirrors();
nLost = 0;
o6 = common; o6.axes = 'x'; o6.scanFcn = @flatScan;
res6 = alignGreenTwoZ(o6);
check(res6.stopped && contains(res6.stopReason, 'no bead') && nLost == 2, sprintf('bead lost: %d scans, then %s', ...
    nLost, res6.stopReason));

% 1e. test steps: 3 the same way; only worse -> back to the start
resetMirrors(); G = [0 0 0 0];
M0 = M; M.k22 = -M.k22;           % (green2 + steps now make the x skew worse)
c0 = ctrl.getPosition(1:4);
o8 = common; o8.axes = 'x'; o8.maxRounds = 1; o8.axisPasses = 1; o8.maxMoves = 3;
res8 = alignGreenTwoZ(o8);
h8 = res8.history(strcmp({res8.history.mirror}, 'green2'));
nTest = nnz(strcmp({h8.step}, 'symmetry probe')); nBack = nnz(strcmp({h8.step}, 'symmetry back'));
check(nTest == 3 && nBack == 1 && h8(find(strcmp({h8.step}, 'symmetry back'), 1)).counter(1) == c0(3), ...
    sprintf('only worse: %d test steps, %d back to the start (green2 x %d -> %d)', nTest, nBack, c0(3), ...
    h8(end).counter(1)));
M = M0; resetMirrors();

% 2. x only: the y channels do not move
% 1f. you decide: skip symmetry, go match, your own +25 test step, then Cancel = STOP
resetMirrors();
c0 = ctrl.getPosition(1:4);
answers = {'skip', 'go', 25, NaN}; nAsk = 0; asked = {};
o9 = common; o9.axes = 'x'; o9.askMoves = true; o9.askFcn = @answerFcn;
res9 = alignGreenTwoZ(o9);
c9 = ctrl.getPosition(1:4);
check(res9.stopped && nAsk == 4 && c9(1) - c0(1) == 25 && isequal(c9(2:4), c0(2:4)), ...
    sprintf('you decide: asked %d times (%s), green1 x moved %+d (want +25), green2 still: %s -> %s, %s', ...
    nAsk, strjoin(asked, ', '), c9(1) - c0(1), mat2str(c0), mat2str(c9), res9.stopReason));

% 1g. the real boxes (greenMoveBox/questdlg replaced by stand-ins): Go, +25, Done - next part, Go, STOP
resetMirrors();
c0 = ctrl.getPosition(1:4);
dlgDir = fullfile(tempdir, 'alignGreenTwoZ_dialogs'); if ~exist(dlgDir, 'dir'), mkdir(dlgDir); end
fid = fopen(fullfile(dlgDir, 'questdlg.m'), 'w'); fprintf(fid, 'function a = questdlg(varargin)\na = ''Go'';\nend\n'); fclose(fid);
fid = fopen(fullfile(dlgDir, 'greenMoveBox.m'), 'w');
fprintf(fid, 'function [kind, n] = greenMoveBox(q, def)\npersistent k\nif isempty(k), k = 0; end\nk = k + 1;\nif k == 1, kind = ''move''; n = 25;\nelseif k == 2 && contains(q, ''ESTIMATE'') ~= strcmp(def, ''25''), kind = ''next''; n = 0;\nelseif k == 3 && contains(q, ''match''), kind = ''stop''; n = NaN; k = [];\nelse, kind = ''move''; n = 999; end\nend\n'); fclose(fid);
addpath(dlgDir); rehash;
o10 = common; o10.axes = 'x'; o10.askMoves = true; o10.live = true; o10.xyFirst = false;
try
    res10 = alignGreenTwoZ(o10); err10 = '';
catch e
    res10 = struct('stopped', false, 'stopReason', ''); err10 = e.message;
end
rmpath(dlgDir); clear greenMoveBox questdlg; close all;
c10 = ctrl.getPosition(1:4);
check(isempty(err10) && res10.stopped && any(strcmp({res10.steps.why}, 'you: done with this part')) && c10(3) - c0(3) == 25 && isequal(c10([1 2 4]), c0([1 2 4])), ...
    sprintf('real boxes: green2 x moved %+d (want +25), Done - next part went on to green1 match, its first box STOP: %s%s', c10(3) - c0(3), res10.stopReason, err10));

% 1h. SWEEP mode: small steps to each side until an edge, then the best point
resetMirrors();
c0 = ctrl.getPosition(1:4);
o11 = common; o11.mode = 'sweep'; o11.axes = 'x'; o11.sweepStep = 4; o11.midStep = 4; o11.sweepFine = 1; o11.sweepMax = 160; o11.sweepWorse = 10;   % (6 x 4 steps is inside the simulated noise) o11.maxRounds = 4;
res11 = alignGreenTwoZ(o11);
[L, S] = truth();
sw = res11.steps(startsWith({res11.steps.why}, 'sweep:'));
stay = sum(contains({sw.why}, 'stayed there'));
swB = sw(contains({sw.why}, 'sweep: best'));
h11 = res11.history(contains({res11.history.step}, 'sweep'));
dc = diff(arrayfun(@(hh) hh.counter(1), h11(strcmp({h11.mirror}, 'green1'))));
eg = '-'; if ~isempty(sw), eg = sw(1).why; end
check(~res11.stopped && ~isempty(sw) && stay > 0 && abs(1.5 * L(1)) <= 0.1 && abs(S(1)) <= 0.1 && all(contains({swB.why}, 'edges + ')), ...
    sprintf('sweep: %s; %d sweeps (%d stayed at a point within tol), true peak difference %+.3f, skew %+.3f; e.g. %s', ...
    res11.stopReason, numel(sw), stay, 1.5 * L(1), S(1), eg));
check(~isempty(dc) && mean(abs(dc) == 4 | abs(dc) == 1) >= 0.6 && any(abs(dc) == 1), ...
    sprintf('sweep steps of 4 (1 near tol): %d of %d (the others: back to the start between the sides) %s', sum(abs(dc) == 4 | abs(dc) == 1), numel(dc), mat2str(unique(dc))));
% crossed 0 with a big step, not within tol: back in small steps until within tol
resetMirrors();
o14 = o11; o14.sweepStep = 60; o14.midStep = 60; o14.sweepFine = 60; o14.crossStep = 3; o14.crossMax = 25; o14.symTol = 0.015; o14.tol = 0.015; o14.sweepMax = 900; o14.maxRounds = 1; o14.axisPasses = 1;
res14 = alignGreenTwoZ(o14);
hb = res14.history(contains({res14.history.step}, 'back over 0'));
s14 = res14.steps(contains({res14.steps.why}, 'stayed there'));
check(~isempty(hb) && ~isempty(s14), sprintf('crossed 0: %d small steps back, %d parts stayed within tol (%s)', numel(hb), numel(s14), res14.stopReason));

% the directions are kept between runs (dirFile)
dFile = [tempname '_dirs.mat'];
resetMirrors();
o15 = o11; o15.dirFile = dFile; o15.maxRounds = 1; o15.axisPasses = 1;
alignGreenTwoZ(o15);
Ld = struct('dirs', struct()); if exist(dFile, 'file'), Ld = load(dFile); end
check(isfield(Ld.dirs, 'sym_x') || isfield(Ld.dirs, 'match_x'), sprintf('directions saved: %s', strjoin(fieldnames(Ld.dirs)', ', ')));
if exist(dFile, 'file'), delete(dFile); end

% you: skip the - side, stay where it is
resetMirrors();
o12 = o11; o12.tol = 1e-4; o12.symTol = 1e-4; o12.askMoves = true; o12.askFcn = @sweepAnswers; o12.maxRounds = 1; o12.axisPasses = 1; nAsk = 0; asked = {};
res12 = alignGreenTwoZ(o12);
sw12 = res12.steps(contains({res12.steps.why}, 'sweep: best'));
e12 = res12.stopReason; if ~isempty(sw12), e12 = sw12(1).why; end
check(~isempty(sw12) && contains(sw12(1).why, '- skipped (you)'), sprintf('sweep: you skipped the - side: %s', e12));

resetMirrors();
c0 = ctrl.getPosition(1:4);
o2 = common; o2.axes = 'x';
res2 = alignGreenTwoZ(o2);
c2 = ctrl.getPosition(1:4);
check(isequal(c2([2 4]), c0([2 4])) && all(c2([1 3]) ~= c0([1 3])), sprintf('axes x: only the x channels moved %s -> %s (%s)', ...
    mat2str(c0), mat2str(c2), res2.stopReason));

% 3. already aligned: nothing moves
c0 = ctrl.getPosition(1:4);
o3 = common; o3.axes = 'x';
res3 = alignGreenTwoZ(o3);
check(res3.ok && res3.rounds == 1 && isequal(ctrl.getPosition(1:4), c0), sprintf('already aligned: round 1, nothing moved (%s)', res3.stopReason));

% 4. a STED mirror is refused
try
    o4 = common; o4.matchMirror = 'sted2'; alignGreenTwoZ(o4); check(false, 'sted2 refused');
catch e
    check(strcmp(e.identifier, 'alignGreenTwoZ:opts'), ['sted2 refused: ' e.message]);
end

% 5. the window and saving work
tmp = tempname; mkdir(tmp);
resetMirrors();
o5 = common; o5.live = true; o5.outDir = tmp; o5.axes = 'y';
res5 = alignGreenTwoZ(o5);
fig5 = findall(groot, 'Type', 'figure'); nLines = 0;
for f5 = fig5(:)', for a5 = findall(f5, 'Type', 'axes')', if contains(a5.Title.String, 'y lines'), nLines = max(nLines, numel(findall(a5, 'Type', 'line')) + numel(findall(a5, 'Type', 'constantline'))); end, end, end
check(nLines > 0 && nLines <= 6, sprintf('y line graph not stacked: %d curves (at most 6: 2 dots, 2 fits, 2 peak lines)', nLines));
d = dir(fullfile(tmp, 'greenTwoZAlign_*'));
have = {};
if ~isempty(d), fl = dir(fullfile(tmp, d(1).name)); have = {fl.name}; end
check(all(ismember({'summary.txt', 'result.mat', 'window.png'}, have)), sprintf('saved: %s (%s)', strjoin(have, ' '), res5.stopReason));
close all force;

fprintf('\ntestAlignGreenTwoZ: %d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;

% ====================================================================
    function S = fakeScan(c, z, oo)
        upd();
        if strcmp(oo.kind, 'xz')
            g1 = G([1 2]); g2 = G([3 4]);
            bx = bead(1) + M.p1 * g1(1) + M.p2 * g2(1);
            xv = c(1) + linspace(-oo.half(1), oo.half(1), oo.n(1)); zv = z + linspace(-oo.half(2), oo.half(2), oo.n(2));
            [XX, ZZ] = meshgrid(xv, zv);
            img = 5 + 60 * exp(-(XX - bx).^2 / (2 * 0.3^2) - (ZZ - bead(3)).^2 / (2 * 0.8^2)) + randn(size(XX)) * 0.8;
            S = struct('img', img, 'x', xv, 'z', zv); return;
        end
        if strcmp(oo.kind, 'xy')
            g1 = G([1 2]); g2 = G([3 4]);
            bp = bead(1:2) + M.p1 * g1 + M.p2 * g2;
            xv = c(1) + linspace(-oo.half, oo.half, oo.n); yv = c(2) + linspace(-oo.half, oo.half, oo.n);
            [XX, YY] = meshgrid(xv, yv);
            img = 5 + 60 * exp(-((XX - bp(1)).^2 + (YY - bp(2)).^2) / (2 * 0.3^2)) + randn(size(XX)) * 0.8;
            S = struct('img', img, 'x', xv, 'y', yv); return;
        end
        a = 1 + strcmp(oo.dir, 'y');
        g1 = G([1 2]); g2 = G([3 4]);
        lean = M.L0(a) + M.k11(a) * g1(a) + M.k12(a) * g2(a);
        skew = M.S0(a) + M.k21(a) * g1(a) + M.k22(a) * g2(a);
        pos0 = bead(a) + M.p1 * g1(a) + M.p2 * g2(a);
        dzz = z - bead(3);
        mu = pos0 + lean * dzz;
        sk = skew * (dzz > 0) + 0.2 * skew * (dzz <= 0);
        s = 0.30 + 0.08 * abs(dzz);
        pos = c(a) + linspace(-oo.half, oo.half, oo.n);
        sg = s * (1 - sk) * (pos < mu) + s * (1 + sk) * (pos >= mu);
        p = 5 + 60 * exp(-(pos - mu).^2 ./ (2 * sg.^2)) + randn(size(pos)) * 0.8;
        S = struct('p', p, 'pos', pos);
    end

    function S = oneFlat(c, z, oo)
        % the first x line at z0 comes back flat twice; the rest is the bead
        S = fakeScan(c, z, oo);
        if strcmp(oo.kind, 'line') && z < bead(3) + 0.5 && nFlat < 2
            nFlat = nFlat + 1; S.p = 5 * ones(size(S.p));          % (nothing on the line)
        end
    end

    function pk = pickTrue(kind, D) %#ok<INUSL>
        nPick = nPick + 1;
        [~, i] = max(conv(D.p, ones(1, 5) / 5, 'same')); pk = D.pos(i);
        if nPick == 1, pk = bead(1) - 0.1; end      % (near the true peak)
    end

    function S = flatScan(c, ~, oo)
        nLost = nLost + 1;
        if strcmp(oo.kind, 'xy')
            S = struct('img', 5 + randn(oo.n) * 0.8); return;
        end
        a = 1 + strcmp(oo.dir, 'y');
        pos = c(a) + linspace(-oo.half, oo.half, oo.n);
        S = struct('p', 5 + randn(size(pos)) * 0.8, 'pos', pos);
    end

    function upd()
        cur = ctrl.getPosition(1:4);
        dG = cur - lastC;
        dG(dG < 0) = dG(dG < 0) * M.minus;
        G = G + dG; lastC = cur;
    end

    function [L, S] = truth()
        upd();
        g1 = G([1 2]); g2 = G([3 4]);
        L = M.L0 + M.k11 .* g1 + M.k12 .* g2;
        S = M.S0 + M.k21 .* g1 + M.k22 .* g2;
    end

    function resetMirrors()
        % detune again: as at the start
        upd();
        G = [0 0 0 0];
    end

    function a = sweepAnswers(info)
        nAsk = nAsk + 1;
        if strcmp(info.what, 'edge'), a = 'Skip other side'; elseif strcmp(info.what, 'best'), a = 'Go to best'; else, a = 'go'; end
    end

    function a = answerFcn(info)
        nAsk = nAsk + 1; asked{end + 1} = sprintf('%s %s %s', info.step, info.what, info.mirror);
        a = answers{min(nAsk, numel(answers))};
    end

    function check(tf, msg)
        if tf, nPass = nPass + 1; fprintf('PASS  %s\n', msg);
        else, nFail = nFail + 1; fprintf('FAIL  %s\n', msg); end
    end
end

function out = ifelse(c, a, b)
if c, out = a; else, out = b; end
end
