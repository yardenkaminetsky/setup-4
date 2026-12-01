function ok = testStepSizeStudy()
% testStepSizeStudy - offline test of stepSizeStudy with a dummy KIM101,
% a dummy camera and a model mirror: + and - steps of different size, and
% optionally a "reversal boost" (the first 10 steps after a direction
% change move 2.5x, i.e. 15 extra steps' worth). No hardware is touched.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

kUp   = [0.060 0.055];
kDown = [0.050 0.060];
dirs  = [-1 0.05; 0.02 1];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
centre = [720 541];
tilt = zeros(1, 2);
last = zeros(1, 2);
lastDir = zeros(1, 2);
boost = false;
clipOn = false; clipRef = 0;     % iris model: dims beyond 60 px of x tilt, blocks beyond 250 px
clipShape = false;               % iris model 2: only the spot's shape changes beyond 60 px
cntY0 = 0; failY = inf;          % camera timeout once y has moved this far from cntY0

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true)};
cfg.mirrors = {struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2])};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1));
base = struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', tmp, 'plot', true, 'live', true, 'cycles', 3, ...
    'mirrors', {{'sted1'}}, 'centreWith', '');      % centring first: tested in section 6

% ---- 1. no reversal effect: px/step the same for every N and kind
res = stepSizeStudy(base);
x = res(1); y = res(2);
check(all(abs(x.pxPerStep(:, [1 2]) / kUp(1) - 1) < 0.02, 'all') && all(abs(x.pxPerStep(:, [3 4]) / kDown(1) - 1) < 0.02, 'all'), ...
    'plain mirror: x px/step = model for every N and kind');
check(all(abs(x.fitOffset_px) < 0.1) && all(abs(y.fitOffset_px) < 0.1), 'plain mirror: fitted offsets ~0');
check(all(x.returnErr_px <= 0.5) && all(y.returnErr_px <= 0.5), 'spot steered back after every N');
d = dir(fullfile(tmp, 'steps_*'));
check(~isempty(d) && isfile(fullfile(d(1).folder, d(1).name, 'summary.txt')) && ...
    isfile(fullfile(d(1).folder, d(1).name, 'stepSizeStudy.png')), 'results saved');
check(isequal(x.stepList, [50 100 200 500 1000 2000]) && ~any(x.skipped), 'default sizes are 50 ... 2000');
txt = fileread(fullfile(d(1).folder, d(1).name, 'summary.txt'));
check(contains(txt, '"uradPerStepByMoveSize":{"steps":[50, 100, 200, 500, 1000, 2000]'), 'json line printed');
tbl = x.tableUrad(end, :) / x.uradPerPx;
check(all(abs(tbl ./ [kUp(1) kDown(1)] - 1) < 0.02), 'json values at 2000 steps = model');
close all

% ---- 2. reversal boost: first moves get 15 extra steps' worth
boost = true;
o = base; o.outDir = ''; o.plot = false; o.live = false;
res = stepSizeStudy(o);
x = res(1);
check(abs(x.fitOffset_px(1) - 15 * kUp(1)) < 0.15 && abs(x.fitOffset_px(3) - 15 * kDown(1)) < 0.15, ...
    sprintf('boost: "first" offsets %.2f / %.2f px (model %.2f / %.2f)', x.fitOffset_px([1 3]), 15 * [kUp(1) kDown(1)]));
check(abs(x.fitPerStep_px(1) / kUp(1) - 1) < 0.02 && abs(x.fitPerStep_px(3) / kDown(1) - 1) < 0.02, ...
    'boost: per-step slope still = model');
check(abs(x.fitOffset_px(2)) < 0.1 && abs(x.fitOffset_px(4)) < 0.1, 'boost: "again" moves have no offset');
check(x.pxPerStep(1, 1) > 1.2 * x.pxPerStep(end, 1), 'boost: N = 50 "first" moves give more per step than N = 500');
boost = false;

% ---- 3. spot near the edge: a size that would push it off the camera is skipped
centre = [250 541];
o = base; o.outDir = ''; o.plot = false; o.live = false; o.stepList = [100 1000 5000]; o.cycles = 2;
res = stepSizeStudy(o);
check(isequal(res(1).skipped, [false false true]), 'N = 5000 skipped when the spot is near the edge');
centre = [720 541];

% ---- 4. partly closed iris: 2000 clipped (left out of the json), 4000 blocks the beam (skipped), study goes on
spot(); clipRef = tilt(1); clipOn = true;
o = base; o.plot = false; o.live = false; o.stepList = [100 500 1000 2000 4000]; o.cycles = 2;
before = dir(fullfile(tmp, 'steps_*'));
res = stepSizeStudy(o);
clipOn = false;
d = setdiff({dir(fullfile(tmp, 'steps_*')).name}, {before.name});
txt = fileread(fullfile(tmp, d{1}, 'summary.txt'));
check(res(1).lost(end) && numel(res) == 2 && all(isfinite(res(2).tableUrad(1:4, 1))) && res(2).skipped(5) && ~res(2).lost(5), ...
    'iris: 4000 lost the spot on x; y still measured to 2000 (4000 skipped: would leave the camera in y)');
v = jsonTable(txt);
check(res(1).brightRange(4) > 15 && contains(txt, 'x: N = 2000 clipped') && isequal(v.steps(:)', [100 500 1000 2000 4000]) && ...
    all(v.xPlus(4:5) == v.xPlus(3)) && all(v.xMinus(4:5) == v.xMinus(3)) && v.yPlus(5) == v.yPlus(4) && ...
    v.yPlus(4) ~= v.yPlus(3) && ~contains(txt, 'null'), ...
    sprintf('iris: x 2000 clipped (brightness %.0f%%): x 2000, 4000 get the 1000 value, y 4000 the 2000 value', ...
    res(1).brightRange(4)));

% ---- 5. clipping that shows only in the spot's shape (brightness unchanged)
spot(); clipRef = tilt(1); clipShape = true;
o = base; o.plot = false; o.live = false; o.stepList = [100 500 1000 2000 3000 5000]; o.cycles = 2;
o.exposure_ms = 0.5;             % the narrowed spot gets brighter per pixel: stay far from saturation
before = dir(fullfile(tmp, 'steps_*'));
res = stepSizeStudy(o);
clipShape = false;
d = setdiff({dir(fullfile(tmp, 'steps_*')).name}, {before.name});
txt = fileread(fullfile(tmp, d{1}, 'summary.txt'));
v = jsonTable(txt);
check(res(1).shapeDrop(4) > 10 && res(1).brightRange(4) < 15 && contains(txt, 'x: N = 2000 clipped') && ...
    numel(v.steps) == 6 && all(v.xPlus(4:6) == v.xPlus(3)), ...
    sprintf('shape: x 2000 got %.0f%% less round (brightness only %.0f%%) -> x 2000-5000 get the 1000 value', ...
    res(1).shapeDrop(4), res(1).brightRange(4)));
check(res(1).lost(5) && res(1).skipped(6) && numel(res) == 2, ...
    sprintf('3000: shape more than 50%% worse -> treated as lost, 5000 skipped, y still measured (%s)', ...
    mat2str(round(res(1).shapeDrop))));

% ---- 6. spot far from the middle: sted1 centres it first, the study starts (and ends) there
centre = [400 300]; tilt = zeros(1, 2); last = ctrl.getPosition(1:2);
mid = [(cam.width + 1) / 2, (cam.height + 1) / 2];
o = base; o.plot = false; o.live = true; o.stepList = [100 500]; o.cycles = 2; o.centreWith = 'sted1';
before = dir(fullfile(tmp, 'steps_*'));
res = stepSizeStudy(o);
d = setdiff({dir(fullfile(tmp, 'steps_*')).name}, {before.name});
txt = fileread(fullfile(tmp, d{1}, 'summary.txt'));
pEnd = spot();
tk = regexp(txt, 'sted1 first centred the spot: \(([\d.]+), ([\d.]+)\) -> \(([\d.]+), ([\d.]+)\)', 'tokens', 'once');
fromTo = str2double(tk);
check(norm(pEnd(1:2) - mid) <= 1.5 && numel(fromTo) == 4 && norm(fromTo(1:2) - [400 300]) < 1 && ...
    norm(fromTo(3:4) - mid) <= 1 && numel(res) == 2, ...
    sprintf('centred first from (400, 300): study ran and ended %.2f px from the camera centre', norm(pEnd(1:2) - mid)));
close all

% ---- 7. the camera stops once during sted1 y, N = 500 (like the run on 29-Nov): x and y N = 100 are
%         kept and saved, and the last axis (y) brings the spot back to the middle of the camera
centre = mid + [0 40]; tilt = zeros(1, 2); last = ctrl.getPosition(1:2);
cntY0 = last(2); failY = 400;
o = base; o.plot = false; o.live = false; o.stepList = [100 500]; o.cycles = 2;
before = dir(fullfile(tmp, 'steps_*'));
res = stepSizeStudy(o);
failY = inf;
d = setdiff({dir(fullfile(tmp, 'steps_*')).name}, {before.name});
txt = fileread(fullfile(tmp, d{1}, 'summary.txt'));
S = load(fullfile(tmp, d{1}, 'stepSizeStudy.mat'));
pEnd = spot();
check(numel(res) == 2 && isempty(res(1).stopError) && contains(res(2).stopError, 'no frame') && ...
    isfinite(res(2).tableUrad(1, 1)) && ~isfinite(res(2).tableUrad(2, 1)) && isequal(res(2).skipped, [false true]), ...
    'camera stopped during y N = 500: x and y N = 100 kept, y N = 500 dropped');
check(contains(txt, 'STOPPED at sted1 y') && numel(S.res) == 2 && contains(txt, 'end: sted1 y brought the spot'), ...
    'saved with a STOPPED line; the end step ran');
check(norm(pEnd(1:2) - mid) <= 1, sprintf('end: last axis (y) put the spot back in the middle (%.2f px off)', norm(pEnd(1:2) - mid)));
centre = [720 541];

check(throws(@() stepSizeStudy(struct('camera', cam, 'stepz', 3)), 'stepSizeStudy:opts'), 'unknown option refused');

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function p = spot()
        cnt = ctrl.getPosition(1:2);
        if abs(cnt(2) - cntY0) >= failY                % one camera timeout
            failY = inf;
            error('ThorlabsCamera:timeout', 'Camera dummy: no frame within 3.6 s.');
        end
        dlt = cnt - last;
        stp = max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        for ch = find(dlt ~= 0)
            sg = sign(dlt(ch));
            if boost && sg ~= lastDir(ch)
                extra = 1.5 * min(abs(dlt(ch)), 10);
                if sg > 0, stp(ch) = stp(ch) + extra * kUp(ch); else, stp(ch) = stp(ch) - extra * kDown(ch); end
            end
            lastDir(ch) = sg;
        end
        tilt = tilt + stp;
        last = cnt;
        p = centre + tilt * dirs;
        if clipOn                                   % a partly closed iris on the x axis
            dd = abs(tilt(1) - clipRef);
            if dd > 250
                p = [5 5 1];                        % beam blocked: nothing usable on the camera
            else
                p = [p, max(0.5, min(1, 1 - 0.5 * (dd - 60) / 100))];
            end
        elseif clipShape                            % clipping that shows only in the shape
            dd = abs(tilt(1) - clipRef);
            if dd > 250
                p = [5 5 1];
            else
                syf = 1 - 0.6 * max(0, min(1, (dd - 60) / 100));   % spot gets narrower in y ...
                p = [p, 1 / syf, 1, syf];                          % ... with the same total light
            end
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

function v = jsonTable(txt)
% the first "uradPerStepByMoveSize" table printed in a summary
tok = regexp(txt, '"uradPerStepByMoveSize":(\{[^}]*\})', 'tokens', 'once');
v = jsondecode(tok{1});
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
