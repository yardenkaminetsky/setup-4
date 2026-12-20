function ok = testAlignGreenTail(seed)
% testAlignGreenTail - upperLean and alignGreenTail offline: dummy mirrors, a
% model bead in yz whose LEAN follows green1 y and whose faint UPPER line
% (above the bead) leans with green2 y. No hardware.
%
%   ok = testAlignGreenTail();      % seed 7

if nargin < 1, seed = 7; end
rng(seed);
nPass = 0; nFail = 0;

% ---------------- 1. upperLean on a picture ----------------
a = linspace(-1.5, 1.5, 25); b = linspace(-2.25, 2.25, 25);
[A, B] = meshgrid(a, b);
main = 2000 * exp(-4 * log(2) * (A.^2 / 0.7^2 + B.^2 / 1.7^2));
tail = 300 * exp(-4 * log(2) * ((A - 0.5 * (B - 0.8)).^2 / 0.5^2)) .* (B > 0.8);
img1 = 100 + main + tail; img1 = img1 + sqrt(img1 / 5) .* randn(size(img1));
q1 = tiltSymmetry(img1, a, b);
u1 = upperLean(img1, a, b, q1);
img0 = 100 + main; img0 = img0 + sqrt(img0 / 5) .* randn(size(img0));
q0 = tiltSymmetry(img0, a, b);
u0 = upperLean(img0, a, b, q0);
check(abs(u1.lean - 0.5) < 0.15 && u1.nRows >= 4, sprintf('upper line leaning 0.5: upperLean %+.3f (%d rows)', u1.lean, u1.nRows));
check(~isfinite(u0.lean) || abs(u0.lean) < 0.1, sprintf('no upper line: upperLean %+.3f (%d rows)', u0.lean, u0.nRows));

% ---------------- the model and dummy mirrors ----------------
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
% lean = L0 + gL * th1 (green1 y, channel 2); upper line's lean = T0 + gT * th2
% (green2 y, channel 4) + 0.3 x the bead's lean
M = struct('bead', [3323.3 733.1 4915.2], 'L0', 0.2, 'gL', 1e-3, 'T0', -0.5, 'gT', 1.2e-3, 'pk', 1500, 'bg', 60);
th = [0 0]; last = ctrl.getPosition(1:4);
nScan = 0; seen = zeros(0, 4);
common = struct('centre', M.bead(1:2) + [0.1 -0.1], 'z', M.bead(3), 'scanFcn', @fakeScan, 'settle_s', 0, ...
    'outDir', tmp, 'live', false, 'answerFcn', @(P) 'go', 'maxRounds', 3);

% ---------------- 2. both steps: green1 then green2 ----------------
[L, T] = truth();
r = alignGreenTail(common);
[L2, T2] = truth();
check(~isempty(r.lean) && ~isempty(r.upper) && strcmp(r.lean.mirror, 'green1') && strcmp(r.upper.mirror, 'green2'), ...
    sprintf('step 1 green1, step 2 green2 (%s)', r.stopReason));
check(abs(L2) <= 0.06 && abs(T2) <= 0.06, sprintf('true lean %+.3f -> %+.3f, upper lean %+.3f -> %+.3f', L, L2, T, T2));
k1 = r.lean.counterEnd; p2 = ctrl.getPosition(1:2);
check(isequal(k1, p2), sprintf('green1 not moved in step 2 (%s after step 1, %s at the end)', mat2str(k1), mat2str(p2)));
check(all(strcmp(cellfun(@(s) s, {r.lean.options.axes, r.upper.options.axes}, 'UniformOutput', false), 'y')) ...
    && r.lean.options.fastScan && r.upper.options.fastScan && strcmp(r.upper.options.leanPart, 'upper'), ...
    'yz only, fast scans, step 2 steered by the upper part');

% ---------------- 3. steps 'upper' only: green1 never moves ----------------
th = [0.7 * th(1) -300]; M.T0 = -0.3; last = ctrl.getPosition(1:4);
c3 = ctrl.getPosition(1:4);
o3 = common; o3.steps = 'upper';
r3 = alignGreenTail(o3);
c3b = ctrl.getPosition(1:4);
check(isempty(r3.lean) && isequal(c3b(1:2), c3(1:2)) && c3b(4) ~= c3(4), ...
    sprintf('steps upper: only green2 y moved (%s -> %s)', mat2str(c3), mat2str(c3b)));

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end
try, rmdir(tmp, 's'); catch, end

    function S = fakeScan(kind, c, oo)
        nScan = nScan + 1;
        [lean, tl, pos] = truth();
        hw = oo.window / 2;
        switch kind
            case 'xy', ca = c(1); cb = c(2);
            case 'xz', ca = c(1); cb = c(3);
            case 'yz', ca = c(2); cb = c(3);
        end
        av = ca + linspace(-hw(1), hw(1), oo.points(1));
        bv = cb + linspace(-hw(2), hw(2), oo.points(2));
        [AA, BB] = meshgrid(av, bv);
        switch kind
            case 'xy'
                spot = exp(-4 * log(2) * ((AA - pos(1)).^2 + (BB - pos(2)).^2) / 0.6^2);
            otherwise
                k = 1 + strcmp(kind, 'yz');
                dz = BB - pos(3);
                if k == 2, L_ = lean; T_ = tl; else, L_ = 0; T_ = 0; end
                u = (AA - pos(k)) - L_ * dz;
                spot = exp(-4 * log(2) * (u.^2 / 0.7^2 + dz.^2 / 1.7^2)) + ...
                    0.2 * exp(-4 * log(2) * ((AA - pos(k) - T_ * (dz - 0.8)).^2 / 0.5^2)) .* (dz > 0.8);
        end
        img = M.bg + M.pk * spot;
        img = max(img + sqrt(img / 5) .* randn(size(img)), 1);
        S = struct('img', img, 'a', av, 'b', bv);
    end

    function [lean, tl, pos] = truth()
        p = ctrl.getPosition(1:4);
        th = th + [p(2) - last(2), p(4) - last(4)];
        last = p;
        lean = M.L0 + M.gL * th(1);
        tl = M.T0 + M.gT * th(2) + 0.3 * lean;
        pos = M.bead + [0 0.0004 * th(1) 0];
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end
