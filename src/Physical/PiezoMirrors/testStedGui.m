function ok = testStedGui(outDir)
% testStedGui - the STED alignment window (stedGui) on fake hardware: dummy
% KIM101s (sted1/sted2, green1/green2), a dummy colour camera and a model of
% the iris, as in testAlignStedBeam. The window is hidden; every routine is
% run through it as START would, plus STOP, Finish round, a question, the
% green check with a fix by hand, and moves by hand. Pictures of the window
% are saved in outDir.
%
%   ok = testStedGui();               % pictures in a new temp folder
%   ok = testStedGui('C:\some\dir');
%
% Model: the red spot on the camera = c0 + a1 + a2 (sted1 / sted2 tilts in
% px); the beam at the iris = a1 + lever*a2 - irisCentre (sted2 is upstream: lever
% 3, the walk test 1.2). Brightness exp(-|d|^2 / (2*30^2)) (iris almost closed).
% Green the same with green2 near / green1 far and its own iris. STED on =
% the red spot; green on with STED off = the green spot.

if nargin < 1 || isempty(outDir)
    outDir = fullfile(tempdir, ['stedGuiTest_' datestr(now, 'yyyymmdd_HHMMSS')]);
end
if ~isfolder(outDir), mkdir(outDir); end
set(0, 'DefaultFigureVisible', 'off');
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'Camera'));
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
rng(11);
nPass = 0; nFail = 0;

% ---- the optics ----
kUp   = [0.060 0.055 0.062 0.058  0.052 0.058 0.060 0.050];   % px per step, counter up / down, per channel
kDown = [0.050 0.060 0.044 0.050  0.045 0.050 0.047 0.041];   % (1-4 sted1 x y, sted2 x y; 5-8 green1, green2)
dirs  = [-1 0.05; 0.02 1; -0.75 0.66; -0.7 -0.72;  0.8 0.6; -0.6 0.8; 1 0.03; -0.02 1];
dirs  = dirs ./ sqrt(sum(dirs .^ 2, 2));
tilt = zeros(1, 8); last = zeros(1, 8);
irisR = [0 0]; irisG = [0 0];
LS = struct('green', false, 'sted', true);
laserLog = {};
fakeL = struct('set', @setLaser, 'isOn', @isOnLaser, 'fresh', false);
nPoll = 0; askAnswer = 'middle'; confirmAnswer = 'yes';
irisW = 30; boost = 1;                % the iris's width (px at the iris); brightness x boost (saturation test)
lever = 3;                            % the far mirror's lever at the iris (near = 1); close to 1 = slow rounds (walk test)
deadCh = 0;                           % a channel whose steps do not move its mirror (a loose actuator)

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 2000), ...
    struct('nickname', 'green', 'serial', 'simGreen', 'dummy', true, 'stepRate', 2000)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 20000), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 20000, ...
        'uradPerStep', 10 * [kUp(3) kDown(3); kUp(4) kDown(4)]), ...
    struct('name', 'green1', 'group', 'green', 'controller', 'green', 'channels', [1 2], 'maxSingleMove', 20000, ...
        'uradPerStep', 10 * [kUp(5) kDown(5); kUp(6) kDown(6)]), ...
    struct('name', 'green2', 'group', 'green', 'controller', 'green', 'channels', [3 4], 'maxSingleMove', 20000)};
unplugged = false;                    % the camera unplugged: no frames (test 22)
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1, 'width', 800, 'height', 600, 'minExposure_ms', 0.064, ...
    'realTime', true, 'unpluggedFcn', @isUnplugged));    % (recordings at the camera's pace: exposure + 30 ms)
found = {cam.serial};                 % what "Find cameras" finds
c0 = [(cam.width + 1) / 2, (cam.height + 1) / 2];
greenBase = c0 + [0.6 -0.4];

w = stedGui('camera', cam, 'mirrors', cfg, 'lasers', fakeL, 'visible', false, 'answers', @answer, ...
    'outDir', outDir, 'logDir', outDir, 'cameraFinder', @findCams, 'cameraOpener', @(s) cam);
ctrlS = PiezoMirrors.get('sted1').controller;
ctrlG = PiezoMirrors.get('green1').controller;
w.setRunBar('scan', 'steps');                             % (not the last choice kept in the preferences)
w.setRunBar('walk', false);
w.setRunBar('overshoot', true);
resetOptics([18 -14], [0 0]);
fast = struct('settle_s', 0, 'nAvg', 1, 'greenSettle_s', 0);
pause(1.5);
w.snapshot(fullfile(outDir, '01_idle.png'));
check(~isempty(PiezoMirrors.getInstanceIfExists()) && numel(PiezoMirrors.getInstanceIfExists().mirrors) == 4, ...
    'the window connected the four mirrors');

% ---------------- 1. align (STED), green check first and green vs STED after ----------------
laserLog = {};
[~, b0, d0] = model('red');
t0 = tic;
res = w.start('align', fast);
[p1, b1, d1] = model('red');
check(res.ok && norm(d1) < 0.25 * norm(d0) && b1 > b0, sprintf(['align: %d rounds in %.0f s, beam at the iris %.1f -> %.1f ' ...
    '(from its centre), brightness %.3f -> %.3f (%s)'], numel(res.rounds), toc(t0), norm(d0), norm(d1), b0, b1, res.stopReason));
check(norm(p1 - c0) < 1, sprintf('align: the spot ends %.2f px from the target', norm(p1 - c0)));
axs = [res.rounds.axis]; rn = [res.rounds.round]; dn = [res.rounds.done];
cs = reshape([res.rounds.centreSteps], 2, [])';
okOrder = true; okRest = true;
for rr = unique(rn)
    k = find(rn == rr);                  % x before y; the near mirror centres after the round's last axis only
    okOrder = okOrder && issorted(double(axs(k))) && all(isnan(cs(k(1:end - 1), 1))) && all(isfinite(cs(k(end), :)));
end
for i = find(dn)                         % an axis at the centre rests while the other goes on
    nxt = find(rn == rn(i) + 1);
    if any(axs(nxt) == axs(i)) && any(axs(nxt) ~= axs(i)), okRest = false; end
end
check(okOrder && okRest && startsWith(res.stopReason, 'aligned'), ...
    sprintf(['align: each round far (x, y), then the near mirror centres; an axis at the centre rests (%s, rounds %s, ' ...
    'done %s); "%s"'], axs, mat2str(rn), mat2str(dn), res.stopReason));
check(strcmp(w.graphs.axSweep.Toolbar.Visible, 'on') && numel(w.graphs.axSweep.Toolbar.Children) >= 4, ...
    'graphs: zoom / pan / data tips / restore buttons');
symLines = findobj(w.graphs.axSym, 'Type', 'line');
check(any(arrayfun(@(l) any(isfinite(l.XData)), symLines)), 'graphs: ring evenness drawn round by round');
check(numel(laserLog) >= 8 && isequal(laserLog(1:4), {'sted off', 'green on', 'green off', 'sted on'}) && ...
    isequal(laserLog(5:8), {'sted off', 'green on', 'green off', 'sted on'}) && ~LS.green && LS.sted, ...
    sprintf('align: lasers %s; at the end green off, STED on', strjoin(laserLog, ', ')));
check(isstruct(res.overlap) && abs(res.overlap.dist - norm(greenBase - p1)) < 0.3, ...
    sprintf('align: green vs STED %.2f px (true %.2f)', res.overlap.dist, norm(greenBase - p1)));
check(isfolder(res.runDir) && ~isempty(dir(fullfile(res.runDir, 'align1_x.png'))) && ...
    ~isempty(dir(fullfile(res.runDir, 'align1_x.mat'))) && isfile(fullfile(res.runDir, 'summary.txt')), ...
    sprintf('align: rounds saved in %s', res.runDir));
w.snapshot(fullfile(outDir, '02_align_done.png'));

% ---------------- 2. check: nothing changes ----------------
[~, bB] = model('red');
pS2 = PiezoMirrors.get('sted2').getPosition();
res = w.start('check', fast);
[pA, bA] = model('red');
check(res.ok && numel(res.rounds) == 2 && strcmp(res.verdict, 'ALIGNED'), sprintf('check after align: %s (%s)', ...
    res.verdict, strjoin(res.lines, ' ')));
check(abs(bA / bB - 1) < 0.03 && norm(pA - c0) < 2, sprintf(['check: brightness %.1f%% of before, spot %.2f px from ' ...
    'the target, sted2 moved %s steps net'], 100 * bA / bB, norm(pA - c0), mat2str(PiezoMirrors.get('sted2').getPosition() - pS2)));
w.snapshot(fullfile(outDir, '03_check.png'));

% ---------------- 3. one axis (y) ----------------
irisR = irisR + [0 9];
[~, b0, d0] = model('red');
res = w.start('axis', mergeS(fast, struct('axes', 'y')));
[~, b1, d1] = model('red');
check(res.ok && all([res.rounds.axis] == 'y') && abs(d1(2)) < abs(d0(2)) && b1 > b0, ...
    sprintf('one axis y: %d rounds, iris y %.1f -> %.1f, brightness %.3f -> %.3f (%s)', numel(res.rounds), ...
    d0(2), d1(2), b0, b1, res.stopReason));

% ---------------- 4. brightness steps ----------------
irisR = irisR + [20 -15];
[~, b0] = model('red');
res = w.start('steps', fast);
[~, b1] = model('red');
check(res.ok && b1 > b0 && res.lightEnd > res.lightStart && size(res.steps, 1) >= 2, ...
    sprintf('brightness steps: %d moves, brightness %.4f -> %.4f (%s)', size(res.steps, 1), b0, b1, res.stopReason));
w.snapshot(fullfile(outDir, '04_steps.png'));

% ---------------- 5. green onto red ----------------
greenBase = c0 + [22 -15];
irisG = irisG + [10 8];
pR = model('red');
pG0 = model('green');
laserLog = {};
res = w.start('greenOnRed', fast);
pG = model('green');
check(res.ok && norm(pG - pR) < 2.5, sprintf('green onto red: %.1f -> %.2f px apart (result says %.2f; %s)', ...
    norm(pG0 - pR), norm(pG - pR), res.dist_px, res.stopReason));
check(~LS.green && LS.sted, sprintf('green onto red: lasers back to STED on, green off (%s)', strjoin(laserLog, ', ')));
w.snapshot(fullfile(outDir, '05_green_on_red.png'));

% ---------------- 6. centre the spot ----------------
w.mirrors.selectMirror('sted1');
w.mirrors.moveBy([300 -200]);
waitMove();
pOff = model('red');
res = w.start('centre', fast);
pC = model('red');
check(res.ok && norm(pC - c0) <= 0.6, sprintf('centre: %.1f -> %.2f px from the target', norm(pOff - c0), norm(pC - c0)));

% ---------------- 7. STOP during a run ----------------
irisR = irisR + [12 -10];
tm = timer('StartDelay', 4, 'TimerFcn', @(~, ~) w.pressStop());
start(tm);
res = w.start('align', fast);
delete(tm);
moving = any(ctrlS.isMoving(1:4)) || any(ctrlG.isMoving(1:4));
check(~res.ok && contains(res.stopReason, 'STOP') && ~moving && ~w.busy, ...
    sprintf('STOP: "%s", nothing moving afterwards', res.stopReason));
w.snapshot(fullfile(outDir, '07_stopped.png'));

% ---------------- 8. Finish round ----------------
tm = timer('StartDelay', 3, 'TimerFcn', @(~, ~) w.pressFinish());
start(tm);
res = w.start('align', mergeS(fast, struct('greenFirst', false, 'greenAfter', false)));
delete(tm);
check(numel(res.rounds) == 1 && contains(res.stopReason, 'Finish round'), ...
    sprintf('Finish round: %d round, "%s"', numel(res.rounds), res.stopReason));

% ---------------- 9. a question: back instead of the middle ----------------
askAnswer = 'back';
[~, ~, dBefore] = model('red');
res = w.start('axis', mergeS(fast, struct('ask', true, 'axes', 'x')));
askAnswer = 'middle';
[~, ~, dAfter] = model('red');
check(numel(res.rounds) == 1 && strcmp(res.rounds(1).answer, 'back') && norm(dAfter - dBefore) < 2, ...
    sprintf('ask -> back: %d round, answer %s, the beam at the iris ends %.2f px from where it was', ...
    numel(res.rounds), res.rounds(1).answer, norm(dAfter - dBefore)));

% ---------------- 10. green check: off, fixed by hand, then on ----------------
setGreenAt(c0 + [6 4]);
nPoll = 0;
laserLog = {};
res = w.start('align', mergeS(fast, struct('maxRounds', 1, 'greenAfter', false)));
check(contains(res.green, 'from the target (limit') && nPoll >= 3 && ~LS.green && LS.sted && ~isempty(res.rounds), ...
    sprintf('green check: fixed after %d looks: %s', nPoll, res.green));

% ---------------- 11. moves by hand (green beam on: green mirrors move) ----------------
setLaser('sted', false); setLaser('green', true);
w.mirrors.selectMirror('green2');
w.snapshot(fullfile(outDir, '10_green_selected.png'));
p0 = PiezoMirrors.get('green2').getPosition();
w.mirrors.moveBy([150 -80]);
waitMove();
check(isequal(PiezoMirrors.get('green2').getPosition() - p0, [150 -80]), 'by hand: green2 moved [150 -80] (green spot)');
confirmAnswer = 'no';
w.mirrors.moveBy([3000 0]);
waitMove();
confirmAnswer = 'yes';
check(isequal(PiezoMirrors.get('green2').getPosition() - p0, [150 -80]), 'by hand: a 3000-step move asked first; "no" = no move');

% ---------------- 11b. beam colour: the wrong colour stops a move, unclear does not ----------------
w.mirrors.selectMirror('sted1');
pS1 = PiezoMirrors.get('sted1').getPosition();
w.mirrors.moveBy([60 0]);                                 % sted1 with the green spot: refused
waitMove();
check(isequal(PiezoMirrors.get('sted1').getPosition(), pS1), 'colour: sted1 NOT moved while the spot is green');
setLaser('green', false); setLaser('sted', true);
w.mirrors.selectMirror('green2');
p0 = PiezoMirrors.get('green2').getPosition();
w.mirrors.moveBy([-150 80]);                              % green2 with the red spot: refused
waitMove();
check(isequal(PiezoMirrors.get('green2').getPosition(), p0), 'colour: green2 NOT moved while the spot is red');
setLaser('sted', false);                                  % no beam on the camera: colour unclear
w.mirrors.moveBy([-150 80]);
waitMove();
check(isequal(PiezoMirrors.get('green2').getPosition() - p0, [-150 80]), ...
    'colour: green2 moved with no beam on the camera (unclear colour = no check)');
setLaser('sted', true);
w.mirrors.selectMirror('sted1');
w.mirrors.moveBy([60 0]);                                 % sted1 with the red spot: moves
waitMove();
w.mirrors.moveBy([-60 0]);
waitMove();
check(isequal(PiezoMirrors.get('sted1').getPosition(), pS1), 'colour: sted1 moved +60 and back while the spot is red');
pG = [PiezoMirrors.get('green1').getPosition() PiezoMirrors.get('green2').getPosition()];
pS = [PiezoMirrors.get('sted1').getPosition() PiezoMirrors.get('sted2').getPosition()];
res = w.start('align', mergeS(fast, struct('pair', 'green')));   % green pair with the red spot: not started
pG2 = [PiezoMirrors.get('green1').getPosition() PiezoMirrors.get('green2').getPosition()];
pS2 = [PiezoMirrors.get('sted1').getPosition() PiezoMirrors.get('sted2').getPosition()];
check(~res.ok && contains(res.stopReason, 'wrong beam colour') && isequal(pG, pG2) && isequal(pS, pS2), ...
    sprintf('colour: START (green pair) with the red spot not started, nothing moved: "%s"', res.stopReason));
w.snapshot(fullfile(outDir, '10b_wrong_colour.png'));

% ---------------- 11c. the Laser stays as picked when the routine changes (green onto red: green) ----------------
w.setRunBar('pair', 'green');
w.setRoutine('axis'); l1 = w.laserPicked();
w.setRoutine('check'); l2 = w.laserPicked();
w.setRoutine('greenOnRed'); l3 = w.laserPicked();
w.setRunBar('pair', 'sted');
w.setRoutine('align'); l4 = w.laserPicked();
check(strcmp(l1, 'green') && strcmp(l2, 'green') && strcmp(l3, 'green') && strcmp(l4, 'sted'), ...
    sprintf('Laser kept when the routine changes: green -> one axis %s, check %s, green onto red %s; sted -> align %s', ...
    l1, l2, l3, l4));

% ---------------- 12. the Camera list: the cameras found (here the one) ----------------
[camItems, camOn] = w.cameraChoices();
check(isequal(camItems, {cam.serial}) && camOn, sprintf('camera list: %s, can be changed: %d', ...
    strjoin(camItems, ', '), camOn));

% ---------------- 13. recording test (KIM101 at 500 steps/s, camera at its own pace) ----------------
ctrlS.setDriveParameters(500, []);
pS2 = PiezoMirrors.get('sted2').getPosition();
[pR0, bR0] = model('red');
res = w.start('record', mergeS(fast, struct('axes', 'xy', 'testSteps', 150)));   % (600 would take the model's spot out of the iris)
[pR1, bR1] = model('red');
S = [res.rounds.record];
spp = [S.stepsPerPicture];
nRec = arrayfun(@(s) sum([s.pass.recorded]), S);
nTaken = arrayfun(@(s) sum([s.pass.taken]), S);
check(res.ok && numel(res.rounds) == 2 && all(isfinite(spp)) && all(spp > 5 & spp < 40) && all(nRec >= 0.9 * nTaken), ...
    sprintf('recording test: %.1f / %.1f steps per picture (x / y), %s of %s pictures recorded', spp, ...
    mat2str(nRec), mat2str(nTaken)));
check(norm(pR1 - pR0) < 1.5 && abs(bR1 / bR0 - 1) < 0.05, sprintf(['recording test: the spot ends %.2f px from where ' ...
    'it was, brightness %.1f%% of before (sted2 %s steps net)'], norm(pR1 - pR0), 100 * bR1 / bR0, ...
    mat2str(PiezoMirrors.get('sted2').getPosition() - pS2)));
check(numel(res.lines) == 2 && all(contains(res.lines, 'between pictures')), sprintf('recording test says: %s', ...
    strjoin(res.lines, ' | ')));
w.snapshot(fullfile(outDir, '12_record.png'));

% ---------------- 14. continuous align (one move per pass, every picture) ----------------
irisR = irisR + [14 -11];
[~, b0, d0] = model('red');
t0 = tic;
res = w.start('align', mergeS(fast, struct('scan', 'continuous', 'greenFirst', false, 'greenAfter', false, 'walk', true)));
[p1, b1, d1] = model('red');
fr = arrayfun(@(R) R.nFrames, res.rounds);
check(res.ok && norm(d1) < 0.25 * norm(d0) && b1 > b0 && all(strcmp({res.rounds.scan}, 'continuous')), ...
    sprintf(['continuous align: %d rounds in %.0f s (%s pictures a round), beam at the iris %.1f -> %.1f, ' ...
    'brightness %.3f -> %.3f (%s)'], numel(res.rounds), toc(t0), mat2str(fr), norm(d0), norm(d1), b0, b1, res.stopReason));
check(isempty(res.walks), sprintf('continuous align, Walk ticked but the rounds close in fast: no walk (%d)', numel(res.walks)));
summ = fileread(fullfile(res.runDir, 'summary.txt'));
check(contains(summ, 'it passed the centre'), 'continuous align: the near mirror centred in one move past the centre');
check(norm(p1 - c0) < 1, sprintf('continuous align: the spot ends %.2f px from the target', norm(p1 - c0)));
whys = [res.rounds.why];
check(any(contains(whys, 'past it')), sprintf('continuous align: past the edge before stopping (%s)', ...
    strjoin(whys(contains(whys, 'past it')), ' | ')));
w.snapshot(fullfile(outDir, '13_continuous.png'));

% ---------------- 15. STOP during a continuous pass ----------------
irisR = irisR + [10 8];
tm = timer('StartDelay', 2.5, 'TimerFcn', @(~, ~) w.pressStop());
start(tm);
res = w.start('align', mergeS(fast, struct('scan', 'continuous', 'greenFirst', false, 'greenAfter', false)));
delete(tm);
moving = any(ctrlS.isMoving(1:4));
check(~res.ok && contains(res.stopReason, 'STOP') && ~moving && ~w.busy, ...
    sprintf('STOP (continuous): "%s", nothing moving afterwards', res.stopReason));
ctrlS.setDriveParameters(2000, []);

% ---------------- 16. brightest point beyond the camera edge: the pass ends at the camera edge ----------------
res = w.start('centre', fast);
irisW = 600;                                              % a wide iris: brighter all the way to the camera edge
[~, ~, dNow] = model('red');
irisR = irisR + dNow + 1050 * dirs(3, :);                 % (the beam at the iris now -1050 px along sted2 x)
[~, b0] = model('red');
res = w.start('axis', mergeS(fast, struct('scan', 'continuous', 'axes', 'x', 'maxRounds', 1)));
[p1, b1] = model('red');
R1 = res.rounds(1);
check(res.ok && strcmp(R1.answer, 'brightest') && contains(R1.why{1}, 'camera edge') && b1 > 2 * b0 && norm(p1 - c0) < 1, ...
    sprintf(['camera edge: pass 1 "%s"; went to the %s (%+.0f px), brightness %.3f -> %.3f, spot %.2f px from ' ...
    'the target'], R1.why{1}, R1.answer, R1.brightest, b0, b1, norm(p1 - c0)));
w.snapshot(fullfile(outDir, '14_camera_edge.png'));
irisW = 30;

% ---------------- 17. saturated even at the shortest exposure: the run goes on ----------------
[~, ~, dNow] = model('red');
irisR = irisR + dNow - [8 -6];                            % close to aligned, and very bright
boost = 300;
[~, b0] = model('red');
res = w.start('align', mergeS(fast, struct('scan', 'continuous', 'greenFirst', false, 'greenAfter', false, ...
    'maxRounds', 4)));
[~, b1] = model('red');
mids = [res.rounds.middle];
check(~contains(res.stopReason, 'no usable spot') && ~isempty(res.rounds) && any(isfinite(mids)) && ...
    contains(fileread(fullfile(res.runDir, 'summary.txt')), 'saturates even at the shortest exposure') && b1 >= 0.97 * b0 && cam.exposure_ms <= 0.0641, ...
    sprintf('saturated start: %d sweeps, %d middles found, brightness %.3f -> %.3f, exposure %.3g ms (%s)', ...
    numel(res.rounds), nnz(isfinite(mids)), b0, b1, cam.exposure_ms, res.stopReason));
w.snapshot(fullfile(outDir, '15_saturated.png'));
boost = 1;

% ---------------- 18. a stuck far mirror (sted2 y steps, the mirror does not follow): the run stops ----------------
deadCh = 4;
for scanKind = {'continuous', 'steps'}
    pY = PiezoMirrors.get('sted2').getPosition();
    res = w.start('axis', mergeS(fast, struct('scan', scanKind{1}, 'axes', 'y', 'maxRounds', 3)));
    dY = PiezoMirrors.get('sted2').getPosition() - pY;
    check(~res.ok && contains(res.stopReason, 'sted2 y is not moving the spot') && abs(dY(2)) >= 1500 && abs(dY(2)) < 4000 ...
        && numel(res.rounds) == 1, sprintf('stuck far mirror (%s): stopped after %+d steps: "%s"', scanKind{1}, dY(2), ...
        res.stopReason));
end
w.snapshot(fullfile(outDir, '16_stuck_far.png'));
deadCh = 0;

% ---------------- 19. a stuck near mirror while it centres (sted1 y): the run stops ----------------
w.mirrors.selectMirror('sted1');
w.mirrors.moveBy([0 300]);
waitMove();
deadCh = 2;
res = w.start('centre', fast);
deadCh = 0;
check(~res.ok && contains(res.stopReason, 'sted1 y') && contains(res.stopReason, 'not pushing the mirror'), ...
    sprintf('stuck near mirror: "%s"', res.stopReason));
res = w.start('centre', fast);                            % (working again: back on the target)

% ---------------- 20. the near mirror centres continuously (Scan continuous) ----------------
w.mirrors.selectMirror('sted1');
w.mirrors.moveBy([450 -300]);
waitMove();
pOff = model('red');
t0 = tic;
res = w.start('centre', mergeS(fast, struct('scan', 'continuous')));
pC = model('red');
summ = fileread(fullfile(res.runDir, 'summary.txt'));
nCross = numel(strfind(summ, 'it passed the centre'));
check(res.ok && norm(pC - c0) <= 0.6 && nCross >= 1, sprintf(['continuous centring: %.1f -> %.2f px from the target ' ...
    'in %.1f s, %d axis move(s) stopped past the centre'], norm(pOff - c0), norm(pC - c0), toc(t0), nCross));
w.snapshot(fullfile(outDir, '17_centre_continuous.png'));

% ---------------- 21. walk: the rounds close in slowly (far and near almost the same lever) ----------------
res = w.start('centre', fast);
lever = 1.2;
resetOptics([10 -8], -irisG);
cfgW = mergeS(fast, struct('greenFirst', false, 'greenAfter', false, 'maxRounds', 6, 'overshoot', false));
[~, b0, d0] = model('red');
t0 = tic;
res0 = w.start('align', cfgW);                            % without the walk
[~, b1, d1] = model('red');
check(~res0.aligned && isempty(res0.walks), sprintf(['no walk: %d rounds in %.0f s, not aligned: beam at the iris %.1f ' ...
    '-> %.1f, brightness %.3f -> %.3f (%s)'], max([res0.rounds.round]), toc(t0), norm(d0), norm(d1), b0, b1, res0.stopReason));
rn0 = [res0.rounds.round]; ax0 = [res0.rounds.axis]; dn0 = [res0.rounds.done];
yDone = find(ax0 == 'y' & dn0, 1);
check(~isempty(yDone) && all(ax0(rn0 > rn0(yDone)) == 'x'), sprintf(['an axis at the centre rests: y within the limit in ' ...
    'round %d, then only x (%s, rounds %s)'], rn0(max([yDone 1])), ax0, mat2str(rn0)));
resetOptics([10 -8], -irisG);                             % the same start, with Overshoot
t0 = tic;
resO = w.start('align', mergeS(cfgW, struct('overshoot', true, 'maxRounds', 10)));
[pO, bO, dO] = model('red');
nOs = nnz([resO.rounds.overshoot] ~= 0);
lastR = resO.rounds([resO.rounds.round] == max([resO.rounds.round]));
check(resO.ok && resO.aligned && nOs >= 1 && norm(dO) < 0.3 * norm(d0) && norm(pO - c0) < 1 && any([lastR.axis] == 'y'), ...
    sprintf(['overshoot: aligned after %d rounds in %.0f s (%d overshoots, the last round looked at %s again): beam at ' ...
    'the iris %.1f -> %.1f, brightness %.3f -> %.3f (%s)'], max([resO.rounds.round]), toc(t0), nOs, [lastR.axis], ...
    norm(d0), norm(dO), b0, bO, resO.stopReason));
w.snapshot(fullfile(outDir, '18a_overshoot.png'));
resetOptics([10 -8], -irisG);                             % the same start again
t0 = tic;
res1 = w.start('align', mergeS(cfgW, struct('walk', true, 'maxRounds', 10)));
[p2, b2, d2] = model('red');
nW = numel(res1.walks);
wTxt = '';
for k = 1:nW
    wTxt = sprintf('%s %s after round %d: %d moves %+.1f%% (%s);', wTxt, res1.walks(k).axis, res1.walks(k).round, ...
        res1.walks(k).moves, 100 * res1.walks(k).gain, res1.walks(k).endWhy);
    wTxt = sprintf('%s step %+d, peak at %+.0f;', wTxt, res1.walks(k).step, res1.walks(k).peak);
end
gains = 0; if nW > 0, gains = [res1.walks.gain]; end
check(res1.ok && res1.aligned && nW >= 1 && any(gains > 0.01) && norm(d2) < 0.3 * norm(d0) && norm(p2 - c0) < 1, ...
    sprintf(['walk: aligned after %d rounds in %.0f s, %d walk(s):%s beam at the iris %.1f -> %.1f, brightness %.3f -> ' ...
    '%.3f, spot %.2f px from the target (%s)'], max([res1.rounds.round]), toc(t0), nW, wTxt, norm(d0), norm(d2), b0, b2, ...
    norm(p2 - c0), res1.stopReason));
summ = fileread(fullfile(res1.runDir, 'summary.txt'));
check(contains(summ, '==== WALK') && contains(summ, 'ended'), 'walk: its start and end are in the summary');
w.snapshot(fullfile(outDir, '18_walk.png'));
lever = 3;

% ---------------- 22. the camera unplugged: the live picture stops; "Find cameras" opens it again ----------------
unplugged = true; found = {};
pause(2.5);                                               % live pictures fail: the camera is let go
lostOk = ~w.hasCamera();
w.snapshot(fullfile(outDir, '19_camera_lost.png'));
w.pressFindCameras();                                     % nothing connected: nothing opened
noneOk = ~w.hasCamera();
unplugged = false; found = {cam.serial};                  % plugged in again
w.pressFindCameras();                                     % one found: opened at once
pause(1);
logTxt = fileread(fullfile(outDir, 'piezoMirrorGuiLog.txt'));
nLost = numel(strfind(logTxt, sprintf('Camera %s lost', cam.serial)));
check(lostOk && noneOk && w.hasCamera() && nLost == 1, sprintf(['camera unplugged: let go %d time(s) (%d), ' ...
    'Find cameras with none connected: none open (%d), plugged in + Find cameras: open again (%d)'], nLost, lostOk, ...
    noneOk, w.hasCamera()));
res = w.start('centre', fast);
check(res.ok, sprintf('camera back: a run works again (%s)', res.stopReason));
w.snapshot(fullfile(outDir, '20_camera_back.png'));

w.snapshot(fullfile(outDir, '11_end.png'));
delete(w);
delete(cam);
fprintf('\n%d passed, %d failed. Pictures in %s\n', nPass, nFail, outDir);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    % ================= the fake hardware =================
    function resetOptics(irisStartR, irisStartG)
        tilt = zeros(1, 8);
        last = [ctrlS.getPosition(1:4) ctrlG.getPosition(1:4)];
        irisR = -irisStartR;
        irisG = -irisStartG;
    end

    function [p, b, d, L1, L2] = model(which)
        if strcmp(which, 'red')
            a1 = tilt(1) * dirs(1, :) + tilt(2) * dirs(2, :);     % sted1 (near)
            a2 = tilt(3) * dirs(3, :) + tilt(4) * dirs(4, :);     % sted2 (far)
            p = c0 + a1 + a2;
            d = (a1 + lever * a2) - irisR;
        else
            a2 = tilt(5) * dirs(5, :) + tilt(6) * dirs(6, :);     % green1 (far)
            a1 = tilt(7) * dirs(7, :) + tilt(8) * dirs(8, :);     % green2 (near)
            p = greenBase + a1 + a2;
            d = (a1 + lever * a2) - irisG;
        end
        b = exp(-norm(d)^2 / (2 * irisW^2));
        L1 = lopOf(d, 80); L2 = lopOf(d, 50);
    end

    function setGreenAt(pos)
        % the green spot (with the green mirrors where they are now) at pos
        greenBase = pos - (tilt(5) * dirs(5, :) + tilt(6) * dirs(6, :) + tilt(7) * dirs(7, :) + tilt(8) * dirs(8, :));
    end

    function L = lopOf(d, D)
        r = norm(d);
        if r == 0, L = [0 0]; return; end
        L = d / r * min(1, (r / D)^2);
    end

    function tf = isUnplugged()
        tf = unplugged;
    end

    function L = findCams()
        L = found;
    end

    function out = spot()
        cnt = [ctrlS.getPosition(1:4) ctrlG.getPosition(1:4)];
        dlt = cnt - last;
        if deadCh > 0, dlt(deadCh) = 0; end
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        if LS.sted
            [p, b, ~, L1, L2] = model('red');
            out = [p boost * b * (1 + 0.005 * randn) 1 1 0 0.08 L1 0.04 L2];
        elseif LS.green
            [p, b, ~, L1, L2] = model('green');
            out = [p 0.7 * b * (1 + 0.005 * randn) 1 1 0 0.08 L1 0.04 L2 1];
        else
            out = [c0 0 1 1];
        end
    end

    function setLaser(which, tf)
        LS.(lower(which)) = logical(tf);
        laserLog{end + 1} = sprintf('%s %s', lower(which), ifelseT(tf, 'on', 'off'));
    end

    function tf = isOnLaser(which)
        tf = LS.(lower(which));
    end

    function a = answer(kind, ~, ~)
        switch kind
            case 'confirm', a = confirmAnswer;
            case 'ask', a = askAnswer;
            case 'greenFix'
                nPoll = nPoll + 1;
                a = '';
                if nPoll == 3, setGreenAt(c0 + [0.4 0.3]); end
                if nPoll >= 3, a = 'again'; end
                if nPoll > 50, a = 'stop'; end
            otherwise, a = '';
        end
    end

    function waitMove()
        t = tic;
        while ~isempty(w.mirrors.moving) && toc(t) < 20
            pause(0.1);
            w.mirrors.tick();
        end
        pause(0.3);
    end

    function s = mergeS(a, b)
        s = a;
        f = fieldnames(b);
        for k = 1:numel(f), s.(f{k}) = b.(f{k}); end
    end

    function v = ifelseT(c, a, b)
        if c, v = a; else, v = b; end
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end
