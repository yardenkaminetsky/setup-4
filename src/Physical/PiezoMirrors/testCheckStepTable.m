function ok = testCheckStepTable()
% testCheckStepTable - offline test of checkStepTable with a dummy KIM101,
% a dummy camera and a model mirror whose step size depends on the move
% size (every move loses about its first L steps) and on the direction.
% The json-style table is built from the model, so the "table" round trips
% must come back; "plain" must not. No hardware is touched.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

kUp   = [0.060 0.055];          % px per effective step
kDown = [0.050 0.060];
L = 6;                           % steps lost at the start of every move
eff = @(n) n - L * (1 - exp(-n / L));
dirs  = [-1 0.05; 0.02 1];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
centre = [720 541];
tilt = zeros(1, 2);
last = zeros(1, 2);
uradPerPx = 3.45 / 200e3 * 1e6 / 2;

Ns = [50 100 200 500];
tbl = struct('steps', Ns, ...
    'xPlus',  kUp(1)   * eff(Ns) ./ Ns * uradPerPx, 'xMinus', kDown(1) * eff(Ns) ./ Ns * uradPerPx, ...
    'yPlus',  kUp(2)   * eff(Ns) ./ Ns * uradPerPx, 'yMinus', kDown(2) * eff(Ns) ./ Ns * uradPerPx);
ratio = [kUp(1) kDown(1); kUp(2) kDown(2)] * uradPerPx;

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true)};
cfg.mirrors = {struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], ...
    'uradPerStep', ratio, 'uradPerStepByMoveSize', tbl)};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1));
o = struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', tmp, 'plot', true, 'live', true, 'repeats', 1);

res = checkStepTable(o);
x = res(1); y = res(2);
it = find(strcmp(x.methods, 'table'));
ip = find(strcmp(x.methods, 'plain'));
in = x.stepList >= 50 & x.stepList <= 500;
check(numel(x.methods) == 3, 'plain, ratio and table all tested');
check(all(abs(x.errPct(in, it, :)) < 3, 'all') && all(abs(y.errPct(in, it, :)) < 3, 'all'), ...  % moves back below 50 steps use the 50-step value: ~2%
    sprintf('table: round trips come back for N = 50..500 (worst %.2f%%)', max(abs([x.errPct(in, it, :); y.errPct(in, it, :)]), [], 'all')));
expPlain = 100 * (kUp(1) - kDown(1)) / kUp(1);
check(abs(x.errPct(end, ip, 1) - expPlain) < 1.5, sprintf('plain: +N/-N misses by %.1f%% (model %.1f%%)', x.errPct(end, ip, 1), expPlain));
d = dir(fullfile(tmp, 'check_*'));
check(~isempty(d) && isfile(fullfile(d(1).folder, d(1).name, 'summary.txt')) && ...
    isfile(fullfile(d(1).folder, d(1).name, 'checkStepTable.png')), 'results saved');
close all

% a mirror without a table: only plain and ratio, and a warning
PiezoMirrors.close();
cfg.mirrors{1} = rmfield(cfg.mirrors{1}, 'uradPerStepByMoveSize');
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
last = ctrl.getPosition(1:2);
lastwarn('');
o.outDir = ''; o.plot = false; o.live = false; o.stepList = [100 500];
res = checkStepTable(o);
[~, wid] = lastwarn();
check(isequal(res(1).methods, {'plain', 'ratio'}) && strcmp(wid, 'checkStepTable:noTable'), 'no table loaded: says so, tests plain + ratio');

check(throws(@() checkStepTable(struct('camera', cam, 'stepz', 1)), 'checkStepTable:opts'), 'unknown option refused');
delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function p = spot()
        cnt = ctrl.getPosition(1:2);
        dlt = cnt - last;
        stp = zeros(1, 2);
        for ch = find(dlt ~= 0)
            if dlt(ch) > 0, stp(ch) = kUp(ch) * eff(dlt(ch)); else, stp(ch) = -kDown(ch) * eff(-dlt(ch)); end
        end
        tilt = tilt + stp;
        last = cnt;
        p = centre + tilt * dirs;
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
