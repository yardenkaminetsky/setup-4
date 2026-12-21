function ok = testClimbBrightness()
% testClimbBrightness - climbBrightness (and alignGreenOnRed 'fast') offline:
% dummy mirrors, a model brightness peak in green1's counters. No hardware.

nPass = 0; nFail = 0;
tmp = tempname; mkdir(tmp); mem = fullfile(tmp, 'dirs.mat');
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'g', 'serial', 'simG', 'dummy', true, 'stepRate', 5000)};
cfg.mirrors = { ...
    struct('name', 'green1', 'group', 'green', 'controller', 'g', 'channels', [1 2], 'maxSingleMove', 5000), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'g', 'channels', [3 4], 'maxSingleMove', 5000)};
PiezoMirrors.init(cfg);
g1 = PiezoMirrors.get('green1');
top = [-2100 1300]; w = 2500; nRead = 0; moves = zeros(0, 2); lastP = [0 0];
light = @() lightNow();
o = struct('lightFcn', light, 'centreFcn', @() [], 'settle_s', 0, 'memFile', mem);

% 1. from 0: finds the top (less accurate: within ~1/4 of the first step), x then y
r1 = climbBrightness('green1', 'green2', [700 540], o);
p1 = g1.getPosition();
check(norm(p1 - top) < 250 && r1.gain > 0.3, sprintf('top found: %s (true %s), +%.0f%% light, %d reads', ...
    mat2str(p1), mat2str(top), 100 * r1.gain, nRead));

% 2. remembered: x went -, y went +; a new start below the top -> the first move goes the remembered way
M = load(mem);
check(isequal(M.dirs.green1, [-1 1]), sprintf('directions remembered: %s', mat2str(M.dirs.green1)));
g1.moveTo(top + [1500 -1200]); moves = zeros(0, 2); lastP = g1.getPosition();
climbBrightness('green1', 'green2', [700 540], o);
check(moves(1, 1) < 0 && moves(1, 2) == 0, sprintf('second run: first move x %+d (the remembered - way)', moves(1, 1)));
p2 = g1.getPosition();
check(norm(p2 - top) < 250, sprintf('second run also at the top: %s', mat2str(p2)));

% 3. memFile '' : nothing saved
delete(mem); o3 = o; o3.memFile = '';
g1.moveTo([0 0]); climbBrightness('green1', 'green2', [700 540], o3);
check(~exist(mem, 'file'), 'memFile '''': nothing saved');

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end
try, rmdir(tmp, 's'); catch, end

    function b = lightNow()
        nRead = nRead + 1;
        p = g1.getPosition();
        if any(p ~= lastP), moves(end + 1, :) = p - lastP; end
        lastP = p;
        b = 1e4 * (0.3 + exp(-sum((p - top).^2) / w^2));
    end

    function check(cond, msg)
        if cond, nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else, nFail = nFail + 1; fprintf('  FAIL  %s\n', msg); end
    end
end
