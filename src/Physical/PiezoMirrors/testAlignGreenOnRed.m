function ok = testAlignGreenOnRed()
% testAlignGreenOnRed - alignGreenOnRed offline: dummy mirrors, a pretend
% camera (lookFcn) and steering (steerFcn). No hardware, no lasers.

nPass = 0; nFail = 0;
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'c', 'serial', 'simC', 'dummy', true, 'stepRate', 2000), ...
    struct('nickname', 'g', 'serial', 'simG', 'dummy', true, 'stepRate', 2000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'c', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'c', 'channels', [3 4], 'maxSingleMove', 2000), ...
    struct('name', 'green1', 'group', 'green', 'controller', 'g', 'channels', [1 2], 'maxSingleMove', 2000), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'g', 'channels', [3 4], 'maxSingleMove', 2000)};
PiezoMirrors.init(cfg);
g2 = PiezoMirrors.get('green2'); s1 = PiezoMirrors.get('sted1'); s2 = PiezoMirrors.get('sted2');
J = [0.05 0.01; -0.01 0.06];            % px per step of green2 [x y]
red = [700 540]; green0 = [730 520]; c0 = g2.getPosition();
greenIsGreen = true;
common = struct('lookFcn', @look, 'steerFcn', @steer, 'answerFcn', @(q) 'Move', 'outDir', '', 'json', cfg);

% 1. green 36 px off -> steered onto red; only green2 moved
st0 = [s1.getPosition() s2.getPosition()];
r1 = alignGreenOnRed(common);
check(r1.ok && r1.dist_px <= 1 && isequal([s1.getPosition() s2.getPosition()], st0) && ~isequal(g2.getPosition(), c0), ...
    sprintf('green onto red: %.1f px -> %.2f px; green2 %s -> %s; STED mirrors untouched', norm(green0 - red), ...
    r1.dist_px, mat2str(r1.counterStart), mat2str(r1.counterEnd)));

% 2. already on red: nothing moves
c2 = g2.getPosition();
r2 = alignGreenOnRed(common);
check(~isempty(r2.steer) && strcmp(r2.steer.sw.sweepMirror, 'green1'), ['already on red: the green1 walk still runs (' r2.why ')']);

green0 = green0 + [20 0]; c3 = g2.getPosition();
% 3. the red alignment's settings, with green1 walked and green2 re-centring onto red
check(strcmp(r1.steer.sw.sweepMirror, 'green1') && strcmp(r1.steer.sw.centreMirror, 'green2') && ...
    isequal(r1.steer.sw.target, red) && r1.steer.sw.live && r1.steer.sw.maxRounds == 20 && r1.steer.sw.doneFrac == 0.05 && r1.steer.sw.edgeDrop == 0.15, ...
    'sweepAxis xy: walk green1, centre green2 onto red, live window, alignStedBeam settings, edges at 85%');

% 4. the "green" spot is not green: stop before any move
greenIsGreen = false;
r4 = alignGreenOnRed(common);
check(~r4.ok && contains(r4.why, 'not green') && isequal(g2.getPosition(), c3), ['not green: ' r4.why]);
greenIsGreen = true;
r3 = alignGreenOnRed(setfield(common, 'sweepOpts', struct('edgeDrop', 0.3))); %#ok<SFLD>
check(r3.steer.sw.edgeDrop == 0.3, 'edgeDrop can still be set (sweepOpts edgeDrop 0.3)');

% 5. a STED mirror is refused
try
    alignGreenOnRed(struct('mirror', 'sted1'));
    check(false, 'sted1 refused');
catch e
    check(contains(e.message, 'green mirrors only'), ['sted1 refused: ' e.message]);
end

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function S = look(which)
        S = struct('ok', true, 'spot', [NaN NaN], 'msg', '', 'colour', []);
        if strcmp(which, 'red')
            S.spot = red;
        else
            S.spot = green0 + (J * (g2.getPosition() - c0)')';
            if ~greenIsGreen, S.ok = false; S.msg = 'the spot is not green (green 0.8x red/blue)'; end
        end
    end

    function r = steer(name, tgt, oo)
        % closed loop in two moves, as steerMirrorToSpot would
        mm = PiezoMirrors.get(name);
        for it = 1:3
            g = green0 + (J * (mm.getPosition() - c0)')';
            mm.moveBy(round((J \ (tgt - g)')'));
        end
        r = struct('ok', true, 'stopReason', 'aligned', 'sw', oo);
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end
