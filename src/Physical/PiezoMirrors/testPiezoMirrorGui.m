function ok = testPiezoMirrorGui()
% testPiezoMirrorGui - smoke test of PiezoMirrorGui with dummy KIM101s.
% Opens the window, drives it through its public methods, closes it.
% No hardware is touched; logs go to a temp folder.

nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());

cfg.positionFile = fullfile(tmp, 'pos.json');
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 1000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], ...
           'limits', [-500 500; -500 500]), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4])};

addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
camCfg = struct('dummy', true, 'spotFcn', @() [700 500 1], 'exposure_ms', 1);   % never the real camera
g = PiezoMirrorGui(cfg, [], tmp, camCfg);
check(isvalid(g.fig) && ~isempty(PiezoMirrors.getInstanceIfExists()), 'window opens and connects');

% camera window: open from the start, keeps updating on its own
check(~isempty(g.feed) && g.feed.isOpen(), 'camera window opens with the GUI');
n0 = g.feed.nShown;
waitFor(@() g.feed.nShown >= n0 + 3, 3);
check(g.feed.nShown >= n0 + 3 && norm(g.feed.lastSpot - [700 500]) < 2, ...
    sprintf('camera window keeps updating with nothing moving (%d frames, spot at %s)', ...
    g.feed.nShown - n0, mat2str(round(g.feed.lastSpot))));

% a script opening its own (dummy) camera alongside: works, and the window shows its frames
cam2 = ThorlabsCamera(struct('dummy', true, 'spotFcn', @() [300 260 1], 'exposure_ms', 1));
k0 = g.feed.nFromScripts;
c2 = cam2.spot(1);
waitFor(@() g.feed.nFromScripts > k0, 2);
check(norm(c2 - [300 260]) < 2 && g.feed.nFromScripts > k0, ...
    'a second camera object works alongside the window, which shows its frame');
delete(cam2);
n1 = g.feed.nShown;
waitFor(@() g.feed.nShown >= n1 + 2, 3);
check(g.feed.nShown >= n1 + 2, 'camera window goes on after the script''s camera is deleted');
g.feed.tick();                                     % (callable directly too)
txt = get(findall(g.fig, 'Type', 'uilabel'), 'Text');
txt = strjoin(cellfun(@(t) strjoin(cellstr(t), ' '), txt, 'UniformOutput', false), ' | ');
check(~isempty(strfind(txt, 'NOT calibrated')) && ~isempty(strfind(txt, [char(181) 'rad tilt (nominal)'])), ...
    'units line and step-size conversion shown');

g.moveBy([200 -100]);
check(~isempty(g.moving), 'moveBy starts a non-blocking move');
waitIdle(g);
m = PiezoMirrors.get('sted1');
check(isequal(m.getPosition(), [200 -100]), 'GUI move reaches target');

g.moveTo([NaN 50]);
waitIdle(g);
check(isequal(m.getPosition(), [200 50]), 'Go to with empty x keeps x');

g.moveTo([400 50]);
pause(0.1);
g.stopAll();
p = m.getPosition();
check(isempty(g.moving) && p(1) >= 200 && p(1) < 400, 'STOP ALL halts the move');

% the position timer stopped (as it was in the lab): the next move must still
% start without STOP once the previous one has ended
% (this window's own timer, g.tmr: another one with the same name may be
% left over from an earlier window in this MATLAB)
p0 = m.getPosition();
g.moveBy([30 0]);
stop(g.tmr);                                       % nobody sees the move end now
pause(0.3);                                        % 30 steps at 1000 steps/s: long done
stale = ~isempty(g.moving);
g.moveBy([30 0]);                                  % must not say "wait", must not need STOP
waitIdle(g);
running = timerRunning(g);
check(stale && isequal(m.getPosition(), p0 + [60 0]) && running, ...
    sprintf('timer stopped: next move still starts (move seen as unfinished: %d, position %s, expected %s, timer running again: %d)', ...
    stale, mat2str(m.getPosition()), mat2str(p0 + [60 0]), running));

% the timer deleted altogether: same
delete(g.tmr);
p0 = m.getPosition();
g.moveBy([20 0]);
waitIdle(g);
running = timerRunning(g);
check(isequal(m.getPosition(), p0 + [20 0]) && running, ...
    sprintf('timer deleted: the next move starts it again (position %s, expected %s, timer running: %d)', ...
    mat2str(m.getPosition()), mat2str(p0 + [20 0]), running));

% a move button pressed while the move really is still running: refused (no second move)
p1 = m.getPosition();
g.moveBy([-300 0]);                                % 0.3 s at 1000 steps/s
g.moveBy([10 0]);                                  % at once: still moving -> "wait", nothing started
waitIdle(g);
check(isequal(m.getPosition(), p1 + [-300 0]), ...
    sprintf('a move pressed while one really is running is refused (ended at %s, expected %s)', ...
    mat2str(m.getPosition()), mat2str(p1 + [-300 0])));

check(isfile(fullfile(tmp, 'piezoMirrorGuiLog.txt')), 'GUI log written to logDir');

fd = g.feed;
g.close();
check(~isvalid(g.fig), 'window closes');
check(~isvalid(fd), 'camera window closes with it');
check(~isempty(PiezoMirrors.getInstanceIfExists()), 'connection stays open after close');

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function tf = timerRunning(g)
tf = ~isempty(g.tmr) && isvalid(g.tmr) && strcmp(g.tmr.Running, 'on');
end

function waitIdle(g)
t0 = tic;
while ~isempty(g.moving) && toc(t0) < 5
    pause(0.1);   % lets the GUI timer run
end
end

function waitFor(cond, maxS)
t0 = tic;
while ~cond() && toc(t0) < maxS
    pause(0.05);  % lets the timers run
end
end
