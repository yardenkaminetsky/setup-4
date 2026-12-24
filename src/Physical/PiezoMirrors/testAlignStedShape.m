function ok = testAlignStedShape(seed)
%TESTALIGNSTEDSHAPE  alignStedShape offline: dummy STED mirrors (no hardware),
% a simulated bead whose TILT follows sted2 and whose darker side (LEAN)
% follows sted1 (each mirror also spoils the other a little), a fake red
% power. Also checks stedShapeMeasure on the simulated pictures.
%
%   ok = testAlignStedShape();     % seed 7
% Run with figures hidden: set(groot, 'DefaultFigureVisible', 'off').

if nargin < 1 || isempty(seed), seed = 7; end
rng(seed);
nPass = 0; nFail = 0;
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 5000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 2000)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;

bead = [3322.0 732.0 4918.0];
% tilt = T0 + gT * sted2 + xT * sted1 ;  lean (right haze weaker) = L0 + gL * sted1 + xL * sted2  (per axis x, y)
P = struct('T0', [0.20 0.25], 'gT', [-1.0e-4 -1.2e-4], 'xT', [1e-5 1.5e-5], ...
    'L0', [-0.4 0.5], 'gL', [2.5e-4 -3e-4], 'xL', [-2e-5 3e-5], 'amp', 3000);
power = 0.14; nScans = 0; nPowerSet = 0;
common = struct('centre', bead(1:2) + [0.2 -0.2], 'z', bead(3) + 0.3, 'scanFcn', @fakeScan, 'powerFcn', @pw, ...
    'settle_s', 0, 'outDir', '', 'dirFile', '', 'live', false, 'ask', false, 'setLasers', false);

% ---- 1. the measure reads the simulated tilt and the darker side ----
for tt = [-0.3 0 0.3]
    for ll = [-0.6 0.6]
        S = makeScan('yz', [bead(1) bead(2) bead(3) - 1], [5 5], [25 25], tt, ll, 3000);
        M = stedShapeMeasure(S.img, S.a, S.b);
        good = M.ok && abs(M.tilt - tt) < 0.08 && sign(M.lean) == sign(ll);
        check(good, sprintf('measure: tilt %+.2f -> %+.3f, darker %s -> lean %+.2f (R %d L %d)', tt, M.tilt, ...
            ifelse(ll > 0, 'R', 'L'), M.lean, M.nR, M.nL));
    end
end

% ---- 2. a full run aligns both axes; directions learned and explained ----
ctrl.setPositionAs(1:4, [0 0 0 0]);
o = common; o.maxRounds = 6;
r = alignStedShape(o);
[t, l] = truth();
check(all(abs(t) <= 0.05) && all(abs(l) <= 0.3), sprintf('aligned: tilt now %s, lean now %s (%s)', mat2str(t, 2), mat2str(l, 2), r.stopReason));
learned = any(contains({r.moves.result}, 'LEARNED'));
check(learned, 'the first moves were tests and their direction was LEARNED');
check(all(abs([r.moves.steps]) <= 500), 'no move bigger than 500');
check(~isempty(strfind(r.stopReason, 'ALIGNED')) || r.rounds <= 6, ['stop: ' r.stopReason]); %#ok<STREMP>

% ---- 3. close to 0 already: no move, on to the next step ----
setTruth([0 0], [0 0]);
o = common; o.maxRounds = 2;
r = alignStedShape(o);
check(isempty(r.moves) && contains(r.stopReason, 'ALIGNED'), sprintf('already aligned: %d moves, %s', numel(r.moves), r.stopReason));

% ---- 4. a known direction that is wrong: reversed after 2 worse, with a reason ----
ctrl.setPositionAs(1:4, [0 0 0 0]);
o = common; o.axes = 'y'; o.maxRounds = 2; o.worseToReverse = 2; o.dirFile = fullfile(tempdir, 'stedShape_testDirs.mat');
E = struct('sted2_y_tilt', -sign(P.gT(2))); save(o.dirFile, 'E');            % the wrong way round
r = alignStedShape(o);
rev = contains({r.moves.result}, 'REVERSING');
check(any(rev), 'a wrong saved direction is REVERSED after 2 worse moves, and says why');
delete(o.dirFile);

% ---- 5. red power: too bright -> down, never below 0.01 / above 0.3 ----
ctrl.setPositionAs(1:4, [0 0 0 0]); power = 0.3; nPowerSet = 0; P.amp = 9000;
o = common; o.axes = 'y'; o.maxRounds = 1; o.movesPerAxis = 1;
alignStedShape(o);
check(power < 0.3 && power >= 0.01 && nPowerSet > 0, sprintf('too bright: red power 0.3 -> %.3f', power));
P.amp = 3000;

% ---- 6. STOP from the box ----
ctrl.setPositionAs(1:4, [0 0 0 0]);
o = common; o.ask = true; o.askFcn = @(info) deal('stop', NaN);
r = alignStedShape(o);
check(contains(r.stopReason, 'STOPPED by you') && isempty(r.moves), 'STOP in the move box stops before any move');

fprintf('testAlignStedShape: %d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;

% ================= the simulated setup =================
    function v = pw(v)
        if nargin == 0, v = power; return; end
        power = v; nPowerSet = nPowerSet + 1;
    end

    function [t, l] = truth()
        p = ctrl.getPosition(1:4);           % sted1 = channels 1, 2 (x, y); sted2 = 3, 4
        s1 = p(1:2); s2 = p(3:4);
        t = P.T0 + P.gT .* s2 + P.xT .* s1;
        l = P.L0 + P.gL .* s1 + P.xL .* s2;
    end

    function setTruth(t, l)
        % put the mirrors where tilt = t and lean = l (both axes)
        A = zeros(4); rhs = zeros(4, 1);
        for k = 1:2
            % unknowns [s1x s1y s2x s2y]
            A(k, [k k + 2]) = [P.xT(k) P.gT(k)]; rhs(k) = t(k) - P.T0(k);
            A(k + 2, [k k + 2]) = [P.gL(k) P.xL(k)]; rhs(k + 2) = l(k) - P.L0(k);
        end
        ctrl.setPositionAs(1:4, round((A \ rhs)'));
    end

    function S = fakeScan(kind, cc, oo)
        nScans = nScans + 1;
        [t, l] = truth();
        S = makeScan(kind, cc, oo.window, oo.points, t(1 + strcmp(kind, 'yz')), l(1 + strcmp(kind, 'yz')), P.amp * power / 0.14);
    end

    function S = makeScan(kind, cc, win, pts, tilt, lean, amp)
        hw = win / 2;
        if strcmp(kind, 'xy')
            a = cc(1) + linspace(-hw(1), hw(1), pts(1)); b = cc(2) + linspace(-hw(2), hw(2), pts(2));
            [AA, BB] = meshgrid(a, b);
            img = amp * exp(-((AA - bead(1)).^2 + (BB - bead(2)).^2) / (2 * 0.25^2)) + 20;
        else
            lat = 1 + strcmp(kind, 'yz');
            a = cc(lat) + linspace(-hw(1), hw(1), pts(1)); b = cc(3) + linspace(-hw(2), hw(2), pts(2));
            [AA, BB] = meshgrid(a, b);
            dz = BB - bead(3);
            col = bead(lat) + tilt * dz;                                   % the column's middle at each z
            core = exp(-dz.^2 / (2 * 0.6^2)) + 0.35 * exp(-max(-dz, 0) / 2.5) .* (dz < 0) + 0.25 * exp(-max(dz, 0) / 1.5) .* (dz >= 0);
            img = amp * core .* exp(-(AA - col).^2 / (2 * 0.22^2));
            haze = 0.3 * amp * core .* (dz > -0.5);                          % haze beside the column, from just under the core up (dimmer than the column)
            hL = haze * (1 + lean) .* exp(-(AA - (col - 1.0)).^2 / (2 * 0.35^2));
            hR = haze * (1 - lean) .* exp(-(AA - (col + 1.0)).^2 / (2 * 0.35^2));
            img = img + hL + hR + 20;
        end
        img = max(img + 6 * randn(size(img)), 0);
        S = struct('img', img, 'a', a, 'b', b);
    end

    function check(cond, what)
        if cond, nPass = nPass + 1; fprintf('PASS  %s\n', what);
        else, nFail = nFail + 1; fprintf('FAIL  %s\n', what); end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
