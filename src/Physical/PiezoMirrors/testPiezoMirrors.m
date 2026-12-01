function ok = testPiezoMirrors(setupJson)
% testPiezoMirrors - offline checks of Kim101Controller / PiezoMirror /
% PiezoMirrors with simulated (dummy) KIM101s. No hardware is touched.
%
%   testPiezoMirrors                                   % built-in config
%   testPiezoMirrors('...\setupInfoNiDaq_noPDL_mirrors.json')  % also checks that file
%
% Runs in MATLAB and Octave.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
posFile = fullfile(tmp, 'pos.json');
cleanup = onCleanup(@() PiezoMirrors.close());

cfg = baseCfg(posFile);

% ---- 1. init, list, get, group
PiezoMirrors.init(cfg);
check(numel(PiezoMirrors.group('green')) == 2 && numel(PiezoMirrors.group('sted')) == 2, '4 mirrors in 2 groups');
m = PiezoMirrors.get('green1');
check(isequal(m.getPosition(), [0 0]), 'starts at [0 0]');
PiezoMirrors.list();

% ---- 2. exact relative / absolute moves (old jog code overshot 7 -> 10)
m.moveBy([7 -3]);   check(isequal(m.getPosition(), [7 -3]), 'moveBy [7 -3] is exact');
m.moveTo([1234 -987]); check(isequal(m.getPosition(), [1234 -987]), 'moveTo exact');
m.moveTo([NaN 5]);  check(isequal(m.getPosition(), [1234 5]), 'NaN keeps x');
m.stepX(-34); m.stepY(10); check(isequal(m.getPosition(), [1200 15]), 'stepX/stepY');

% ---- 3. channels: green1 and green2 share a cube but not channels
g2 = PiezoMirrors.get('green2');
check(isequal(g2.getPosition(), [0 0]), 'green2 untouched by green1 moves');
check(isequal(m.controller.getPosition(1:4), [1200 15 0 0]), 'raw counters ch1..4');

% ---- 4. invert: sted1 has x inverted
s1 = PiezoMirrors.get('sted1');
s1.moveBy([100 50]);
check(isequal(s1.getPosition(), [100 50]) && isequal(s1.controller.getPosition(1:2), [-100 50]), 'invert flips x on the cube');

% ---- 5. limits and move cap
check(throws(@() s1.moveTo([600 0]), 'PiezoMirror:limit'), 'soft limit refuses x = 600');
check(isequal(s1.getPosition(), [100 50]), 'refused move did not move');
check(throws(@() m.moveBy([30000 0]), 'PiezoMirror:bigMove'), 'maxSingleMove refuses 30000');

% ---- 6. angle moves need calibration; per-direction factors
check(throws(@() m.moveByAngle([1 1]), 'PiezoMirror:uncalibrated'), 'uncalibrated mirror refuses angle move');
s2 = PiezoMirrors.get('sted2');
s2.moveByAngle([10 -10]);   % x+: 0.5 urad/step -> 20 steps; y-: 0.25 -> -40
check(isequal(s2.getPosition(), [20 -40]), 'moveByAngle uses per-direction calibration');
[k, cal] = s2.stepScale();
check(cal && isequal(k, [0.5 0.4; 0.3 0.25]), 'stepScale returns the calibration');
[k, cal] = m.stepScale();
check(~cal && isequal(k, repmat(PiezoMirror.NOMINAL_URAD_PER_STEP, 2, 2)), 'stepScale falls back to nominal');

% ---- 7. position file + restore after a "power cycle"
check(isfile(posFile), 'position file written');
saved = jsondecode(fileread(posFile));
check(isequal(saved.controllers.SNsimGreen(:)', [1200 15 0 0]), 'file holds green counters');
PiezoMirrors.close();
PiezoMirrors.init(cfg);   % dummy cubes start at 0 = like after a power cycle
check(isequal(PiezoMirrors.get('green1').getPosition(), [1200 15]), 'counters restored after power cycle');
check(isequal(PiezoMirrors.get('sted2').getPosition(), [20 -40]), 'sted counters restored');

% ---- 8. setZeroHere
m = PiezoMirrors.get('green1');
w = warning('off', 'PiezoMirror:zero');
m.setZeroHere();
warning(w);
check(isequal(m.getPosition(), [0 0]), 'setZeroHere');
saved = jsondecode(fileread(posFile));
check(isequal(saved.controllers.SNsimGreen(:)', [0 0 0 0]), 'zero saved to file');

% ---- 9. config errors
bad = cfg; bad.mirrors{2}.channels = [2 3];
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirrors:config'), 'channel used twice is refused');
bad = cfg; bad.mirrors{1}.controller = 'nope';
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirrors:config'), 'unknown controller refused');
bad = cfg; bad.mirrors{1}.channels = [1 5];
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirror:config'), 'channel 5 refused at load');
bad = cfg; bad.mirrors{1}.limits = [10 -10; -5 5];
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirror:config'), 'reversed limits refused');

% ---- 9b. load a subset: only the sted group -> only the sted cube connects
PiezoMirrors.init(cfg, 'sted');
inst = PiezoMirrors.getInstance();
check(numel(inst.mirrors) == 2 && numel(inst.controllers) == 1 && strcmp(inst.controllers{1}.serial, 'simSted'), ...
    'init(cfg,''sted'') loads 2 mirrors on 1 cube');
check(throws(@() PiezoMirrors.get('green1'), 'PiezoMirrors:name'), 'green1 not loaded');
check(throws(@() PiezoMirrors.init(cfg, 'blue'), 'PiezoMirrors:select'), 'unknown group refused');
PiezoMirrors.init(cfg, {'green2'});
check(numel(PiezoMirrors.getInstance().mirrors) == 1, 'select by mirror name');

% ---- 9c. saveMirrorPositions: reads, logs, does not move
PiezoMirrors.close();
logF = fullfile(tmp, 'log.csv');
src = struct('piezoMirrors', cfg, 'logFile__', logF);
r = saveMirrorPositions('first', 'sted', src);
inst = PiezoMirrors.getInstance();
check(numel(r) == 2 && numel(inst.controllers) == 1, 'saveMirrorPositions connects only sted');
PiezoMirrors.get('sted1').moveBy([5 6]);
before = PiezoMirrors.get('sted1').getPosition();
r = saveMirrorPositions('second', 'sted', src);
check(isequal(PiezoMirrors.get('sted1').getPosition(), before), 'saveMirrorPositions does not move');
check(isequal(r(1).position, before) && strcmp(r(1).mirror, 'sted1'), 'returns current position');
txt = strsplit(strtrim(fileread(logF)), sprintf('\n'));
check(numel(txt) == 5 && strcmp(txt{1}, 'time,label,mirror,x_steps,y_steps') && ~isempty(strfind(txt{4}, 'second,sted1')), 'log has header + 4 lines');

% ---- 10. the real setup json (if given): parse, wire, and run with dummy cubes
if nargin >= 1 && ~isempty(setupJson)
    j = jsondecode(fileread(setupJson));
    check(isfield(j, 'piezoMirrors'), 'setup json has piezoMirrors');
    check(isfield(j, 'pulseGenerator') && isfield(j, 'stages'), 'setup json kept the rest of the setup');
    pm = j.piezoMirrors;
    pm.positionFile = fullfile(tmp, 'pos2.json');
    if iscell(pm.controllers), cc = pm.controllers; else, cc = num2cell(pm.controllers); end
    for k = 1:numel(cc), cc{k}.dummy = true; end
    pm.controllers = cc;
    PiezoMirrors.init(struct('piezoMirrors', pm));
    names = {'green1', 'green2', 'sted1', 'sted2'};
    allOk = true;
    for k = 1:4
        mm = PiezoMirrors.get(names{k});
        mm.moveBy([k -k]);
        allOk = allOk && isequal(mm.getPosition(), [k -k]);
    end
    check(allOk, 'setup json: 4 mirrors move independently (dummy)');
end

% ---- 11. non-blocking moves (used by PiezoMirrorGui); dummy moves at stepRate
PiezoMirrors.close();
delete(posFile);
PiezoMirrors.init(cfg);
s2 = PiezoMirrors.get('sted2');          % sted cube: stepRate 1000 steps/s
s2.startMoveBy([300 -200]);               % x then y: ~0.5 s in total
check(s2.isMoving(), 'startMoveBy returns while moving');
t0 = tic;
while s2.isMoving() && toc(t0) < 5, pause(0.05); end
check(~s2.isMoving() && isequal(s2.getPosition(), [300 -200]), 'non-blocking move reaches target');
saved = jsondecode(fileread(posFile));
check(isequal(saved.controllers.SNsimSted(3:4)', [300 -200]), 'non-blocking move saved to file');
s2.startMoveBy([2000 0]);                 % 2 s at 1000 steps/s
pause(0.3);
s2.stop();
p = s2.getPosition();
pause(0.3);
check(~s2.isMoving() && p(1) > 300 && p(1) < 2300 && isequal(s2.getPosition(), p), 'stop halts a move midway');
s1 = PiezoMirrors.get('sted1');
check(throws(@() s1.startMoveTo([600 0]), 'PiezoMirror:limit') && ~s1.isMoving(), 'startMoveTo refuses soft limit');
s2.startMoveBy([10 0]);
check(throws(@() s2.startMoveBy([10 0]), 'PiezoMirror:busy'), 'second start while moving refused');
s2.stop();

% ---- 12. calibration by move size ("uradPerStepByMoveSize")
PiezoMirrors.close();
tc = baseCfg('');
tc.mirrors{1}.uradPerStep = [0.9 0.9; 0.9 0.9];      % the table must win over this
tc.mirrors{1}.uradPerStepByMoveSize = struct('steps', [50 100 200 500], ...
    'xPlus', [0.40 0.44 0.50 0.57], 'xMinus', [0.29 0.31 0.34 0.36], ...
    'yPlus', [0.49 0.51 0.52 0.53], 'yMinus', [0.36 0.39 0.40 0.42], 'note', 'test');
PiezoMirrors.init(tc);
t = PiezoMirrors.get('green1');
check(strcmp(t.calibrationSource(), 'table') && t.isCalibrated(), 'table loaded and preferred');
check(abs(t.uradPerStepAt(1, 1, 100) - 0.44) < 1e-12 && abs(t.uradPerStepAt(1, -1, 500) - 0.36) < 1e-12, 'table values at listed sizes');
check(abs(t.uradPerStepAt(1, 1, 150) - 0.47) < 1e-12, 'interpolated between 100 and 200');
check(t.uradPerStepAt(1, 1, 10) == 0.40 && t.uradPerStepAt(1, -1, 3000) == 0.36, 'below 50: the 50 value; above 500: the 500 value');
check(abs(t.angleForSteps(2, -200) + 200 * 0.40) < 1e-9, 'angleForSteps uses size and direction');
ok12 = true;
for a = [-300 -77.7 -12 -1 2 15 33 120 260]
    for axx = 1:2
        n = t.stepsForAngle(axx, a);
        ok12 = ok12 && sign(n) == sign(a) && abs(t.angleForSteps(axx, n) - a) <= 0.5;
    end
end
check(ok12, 'stepsForAngle inverts angleForSteps (within half a step)');
back = abs(t.stepsForAngle(1, -t.angleForSteps(1, 100)));
check(abs(t.angleForSteps(1, -back) + 44) <= 0.2 && back > 130 && back < 145, sprintf('+100 x is undone by -%d (table)', back));
p0 = t.getPosition();
sent = t.moveByAngle([44 -39]);
check(isequal(sent, [100 -100]) && isequal(t.getPosition() - p0, [100 -100]), 'moveByAngle follows the table');
[kk, cal] = t.stepScale(100);
check(cal && isequal(kk, [0.44 0.31; 0.51 0.39]), 'stepScale(n) for the GUI');
PiezoMirrors.close();
% a json null (not measured on that axis) uses that column's other sizes
tn = baseCfg('');
tn.mirrors{1}.uradPerStepByMoveSize = jsondecode(['{"steps":[50,100,200,500], "xPlus":[0.40,0.44,0.50,null], ' ...
    '"xMinus":[0.29,0.31,0.34,null], "yPlus":[0.49,0.51,0.52,0.53], "yMinus":[0.36,0.39,0.40,0.42]}']);
PiezoMirrors.init(tn);
t = PiezoMirrors.get('green1');
check(t.uradPerStepAt(1, 1, 500) == 0.50 && t.uradPerStepAt(1, -1, 2000) == 0.34 && t.uradPerStepAt(2, 1, 500) == 0.53, ...
    'json null in the table: that axis uses its nearest measured size');
PiezoMirrors.close();
bad = baseCfg(''); bad.mirrors{1}.uradPerStepByMoveSize = struct('steps', [100 50], 'xPlus', [1 1], 'xMinus', [1 1], 'yPlus', [1 1], 'yMinus', [1 1]);
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirror:config'), 'table with decreasing steps refused');
bad.mirrors{1}.uradPerStepByMoveSize = struct('steps', [50 100], 'xPlus', [1 1], 'xMinus', [1 1], 'yPlus', [1 1]);
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirror:config'), 'table missing a direction refused');
bad.mirrors{1}.uradPerStepByMoveSize = struct('steps', [50 500], 'xPlus', [1 0.05], 'xMinus', [1 1], 'yPlus', [1 1], 'yMinus', [1 1]);
check(throws(@() PiezoMirrors.init(bad), 'PiezoMirror:config'), 'table where a bigger move tilts less refused');

PiezoMirrors.close();
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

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

function cfg = baseCfg(posFile)
cfg.positionFile = posFile;
cfg.controllers = { ...
    struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true), ...
    struct('nickname', 'sted',  'serial', 'simSted',  'dummy', true, 'stepRate', 1000)};
cfg.mirrors = { ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2]), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'green', 'channels', [3 4]), ...
    struct('name', 'sted1',  'group', 'sted',  'controller', 'sted',  'channels', [1 2], ...
           'invert', [true false], 'limits', [-500 500; -500 500]), ...
    struct('name', 'sted2',  'group', 'sted',  'controller', 'simSted', 'channels', [3 4], ...
           'uradPerStep', [0.5 0.4; 0.3 0.25])};
end
