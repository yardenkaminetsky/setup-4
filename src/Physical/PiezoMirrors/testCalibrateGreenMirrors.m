function ok = testCalibrateGreenMirrors()
% testCalibrateGreenMirrors - calibrateGreenMirrors offline: dummy green
% mirrors, a dummy camera whose spot follows the green counters, pretend
% lasers. No hardware.

nPass = 0; nFail = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true), ...
    struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2]), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4]), ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2]), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'green', 'channels', [3 4])};
PiezoMirrors.init(cfg);
gc = PiezoMirrors.get('green1').controller;
s0 = [PiezoMirrors.get('sted1').getPosition() PiezoMirrors.get('sted2').getPosition()];
kUp = [0.060 0.050 0.040 0.045]; kDown = [0.050 0.042 0.034 0.040];   % px per step, + and -
dirs = [1 0; 0 1; 0.9 0.1; -0.1 0.9]; dirs = dirs ./ vecnorm(dirs, 2, 2);
last = zeros(1, 4); pos = [760 500];
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1));
log = {}; on = struct('green', false, 'sted', true);
Lfake = struct('set', @setL, 'isOn', @(w) on.(w), 'fresh', false);

cal = calibrateGreenMirrors(struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'outDir', tmp, 'plot', false, ...
    'live', false, 'json', cfg, 'lasersObj', Lfake, 'settle_s_laser', 0, 'cycles', 2));
g1 = cal(1); g2 = cal(2);
check(numel(cal) == 2 && near(g1.pxPerStep, [kUp(1) kDown(1); kUp(2) kDown(2)], 0.02) && ...
    near(g2.pxPerStep, [kUp(3) kDown(3); kUp(4) kDown(4)], 0.02), 'green1 and green2: + and - px/step recovered');
check(isequal(log(1:2), {'sted=0', 'green=1'}) && on.green == false && on.sted == true, ...
    sprintf('lasers: STED AOM off, green on, then back (%s)', strjoin(log, ', ')));
check(isequal(s0, [PiezoMirrors.get('sted1').getPosition() PiezoMirrors.get('sted2').getPosition()]), 'STED mirrors never moved');
try
    calibrateGreenMirrors(struct('mirrors', {{'sted1'}}));
    check(false, 'sted1 refused');
catch e
    check(strcmp(e.identifier, 'calibrateGreenMirrors:opts'), 'a STED mirror is refused');
end
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end
delete(cam); try, rmdir(tmp, 's'); catch, end

    function p = spot()
        cnt = gc.getPosition(1:4);
        d = cnt - last; last = cnt;
        stp = max(d, 0) .* kUp + min(d, 0) .* kDown;
        pos = pos + stp * dirs;
        p = pos;
    end
    function setL(w, v), on.(w) = v; log{end + 1} = sprintf('%s=%d', w, v); end
    function tf = near(a, b, rel), tf = all(abs(a(:) - b(:)) <= rel * abs(b(:)) + 1e-9); end
    function check(cond, msg)
        if cond, nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else, nFail = nFail + 1; fprintf('  FAIL  %s\n', msg); end
    end
end
