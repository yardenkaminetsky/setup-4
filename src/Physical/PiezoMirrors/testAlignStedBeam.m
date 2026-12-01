function ok = testAlignStedBeam(seedBase)
% testAlignStedBeam - offline test of alignStedBeam (rounds of sted2 x and
% y in turn until the middle is close on both) and checkStedAlignment (one
% look per axis, nothing changed, verdict), on dummy hardware with a model
% of the iris like testSweepAxis, here with both axes of sted2.
%
%   ok = testAlignStedBeam();
%
% Model: the spot on the camera = c0 + a1 + a2 (sted1 / sted2 tilts in px),
% the beam at the iris = a1 + 3*a2 - irisCentre (sted2 is the upstream
% mirror: 3x the lever). Brightness: 'peak' (iris almost closed) or 'flat'
% (iris open: flat top with soft edges); rings brighter on the clipped side.

if nargin < 1 || isempty(seedBase), seedBase = 200; end
nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
rng(seedBase);

kUp   = [0.060 0.055 0.062 0.058];      % px per step, counter up / down, per channel
kDown = [0.050 0.060 0.044 0.050];
% sted2: + steps move the spot up-left / down-left on the camera, as on the
% real setup (1 Dec 2026), so "+" along the scan is not the camera's +x / +y
dirs  = [-1 0.05; 0.02 1; -0.75 0.66; -0.7 -0.72];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
uh = dirs(3, :);                         % sted2 x moves the spot this way
tilt = zeros(1, 4); last = zeros(1, 4);
irisCentre = [0 0];
S = struct();
frames = 0;

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 500)};
cfg.mirrors = { ...
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 300), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 300, ...
        'uradPerStep', 10 * [kUp(3) kDown(3); kUp(4) kDown(4)])};
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
m2 = PiezoMirrors.get('sted2');
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1, 'width', 800, 'height', 600));
c0 = [(cam.width + 1) / 2, (cam.height + 1) / 2];

base = struct('kind', 'peak', 'P', 40, 'we', 15, 'sp', 30, 'A1', 0.08, 'A2', 0.04, 'D1', 80, 'D2', 50, ...
    'lopPow', 2, 'irisStart', [18 -14], 'laser', 0.005);
% the lasers: STED on, green off; the green spot (when green on and STED off) at greenPos
LS = struct('green', false, 'sted', true);
greenPos = c0 + [0.6 -0.4];
greenBright = 0.6;
laserLog = {};
failSwitch = false;
stuck = false;
fakeL = struct('set', @setLaser, 'isOn', @isOnLaser, 'fresh', false);
common = struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'exposure_ms', 1, 'live', false, 'outDir', '', ...
    'lasers', fakeL, 'greenSettle_s', 0);

% ---------------- 1. peak, off in x and y: rounds x, y, x, y ... until close ----------------
S = base;
resetOptics();
[~, b0, d0] = model();
v = SpotLiveView('alignStedBeam test', true, struct('sweep', true));
o1 = common; o1.liveView = v; o1.outDir = tmp;
laserLog = {};
res = alignStedBeam(o1);
[p, b1, d1] = model();
check(res.green.checked && res.green.ok && abs(res.green.dist - norm(greenPos - c0)) < 0.2 && ...
    isequal(laserLog(1:4), {'sted off', 'green on', 'green off', 'sted on'}) && ~LS.green && LS.sted, ...
    sprintf('green first: %.2f px from the centre (true %.2f), lasers %s, then green off / STED on', ...
    res.green.dist, norm(greenPos - c0), strjoin(laserLog(1:min(4, end)), ', ')));
ov = res.overlap;
check(ov.measured && norm(ov.green - res.green.spot) < 0.15 && norm(ov.sted - res.finalSpot) < 0.15 && ...
    abs(ov.dist - norm(ov.green - ov.sted)) < 1e-9 && numel(laserLog) >= 8 && ...
    isequal(laserLog(5:8), {'sted off', 'green on', 'green off', 'sted on'}) && ~LS.green && LS.sted, ...
    sprintf('after aligning: green and STED centres %.2f px apart (x %+.2f, y %+.2f); at the end green off, STED on', ...
    ov.dist, ov.d));
check(res.green.isGreen && res.green.colour.greenRatio > 3, sprintf('the green spot is green: %s', res.green.colourMsg));
imH = findobj(v.fig, 'Type', 'image');
C = get(imH(1), 'CData');
mc = squeeze(max(max(C, [], 1), [], 2));
check(size(C, 3) == 3 && mc(1) > mc(2) && mc(2) > mc(3), sprintf(['camera shown in colour (the STED spot red on ' ...
    'the dummy sensor: brightest red %.2f, green %.2f, blue %.2f)'], mc));
st0 = v.sweepStartShown;
check(st0(1) == 0 && st0(2) > 50 && st0(2) <= 100 + 1e-9 && isfinite(st0(3)), ...
    sprintf('round start drawn at position 0 in its own colour (brightness %.0f%% of the best, ring %.2f)', st0(2:3)));
seq = [res.rounds.axis];
check(strncmp(seq, repmat('xy', 1, 10), numel(seq)) && numel(seq) >= 2, sprintf('rounds alternate: %s', seq));
check(contains(res.stopReason, 'within 10%'), sprintf('stops because both axes are close: %s', res.stopReason));
check(norm(d1) < 6 && b1 > b0 && norm(p - c0) <= 1, sprintf(['peak: beam at the iris %.1f -> %.1f from the centre in %d rounds, ' ...
    'brightness %.2f -> %.2f, spot %.2f px from the camera centre'], norm(d0), norm(d1), numel(seq), b0, b1, norm(p - c0)));
est = [res.rounds.moveEst]; made = [res.rounds.moveDone];
use = isfinite(est) & isfinite(made) & abs(made) >= 30;
check(any(use) && all(abs(est(use) - made(use)) <= 0.3 * abs(made(use)) + 15), sprintf(['the "about N steps" ' ...
    'said before moving to the middle: %s, the moves made: %s'], mat2str(est), mat2str(made)));
offs = [res.rounds.offFrac];
check(offs(end) <= 0.1 && offs(end - 1) <= 0.1, sprintf('last x and y rounds: middle %s of the edge-to-edge distance away', ...
    mat2str(round(100 * offs)) ));

% the live window: words for every step, both axes; A panels filled; no rms / radius
lg = v.explainLog;
need = {'step 1/6', 'step 2/6', 'step 3/6', 'step 4/6', 'step 5/6', 'step 6/6', 'sted2 x', 'sted2 y', ...
    'moved', 'steps from where this round started', 'Brightness', 'DONE', 'GREEN LASER', 'GREEN vs STED'};
have = cellfun(@(t) any(contains(lg, t)), need);
check(all(have), sprintf('live window explains every step (%d messages; missing: %s)', numel(lg), strjoin(need(~have), ', ')));
check(v.sweepN >= 10, sprintf('live window: %d pictures of the last round in the A panels', v.sweepN));
% a picture never jumps to the other side of the graph as more pictures come in
lgS = v.sweepLog; nFlip = 0; nCmp = 0;
for k = 2:numel(lgS)
    a = lgS{k - 1}; b = lgS{k};
    if isempty(a) || isempty(b) || iscell(a) || iscell(b), continue; end
    n = min(numel(a), numel(b));
    big = abs(a(1:n)) > 0.3 & abs(b(1:n)) > 0.3;
    nFlip = nFlip + nnz(big & sign(a(1:n)) ~= sign(b(1:n)));
    nCmp = nCmp + nnz(big);
end
check(nCmp > 50 && nFlip == 0, sprintf(['live A panels: no point changes side as the round goes on ' ...
    '(%d of %d compared)'], nFlip, nCmp));
h = findall(v.fig, '-property', 'String');
ss = {};
for k = 1:numel(h)
    s = get(h(k), 'String');
    if iscell(s), ss = [ss; s(:)]; elseif ~isempty(s), ss = [ss; cellstr(s)]; end %#ok<AGROW>
end
ss = ss(cellfun(@ischar, ss));
check(~any(contains(lower(ss), {'radius', 'rms', 'roundness'})), 'live window shows no rms radius / roundness');
try
    print(v.fig, fullfile(tmp, 'liveWindow.png'), '-dpng', '-r72');
    fprintf('        (the live window at the end: %s)\n', fullfile(tmp, 'liveWindow.png'));
catch
end
close(v.fig);

% the summary: what each move did; no meaningless "after" in a check
dd = dir(fullfile(tmp, 'stedAlign_*'));
if ~isempty(dd)
    txt = fileread(fullfile(dd(1).folder, dd(1).name, 'summary.txt'));
    check(contains(txt, 'to the middle: about') && contains(txt, 're-centred: x') && ~contains(txt, 'NaN') && ...
        contains(txt, 'green laser first: spot at') && isfile(fullfile(dd(1).folder, dd(1).name, 'green.png')) && ...
        contains(txt, 'green vs STED after aligning: green (') && isfile(fullfile(dd(1).folder, dd(1).name, 'green_after.png')), ...
        ['summary: the green check, each move to the middle, each re-centring, green vs STED written, no NaN; ' ...
        'green.png, green_after.png saved']);
end

% saved files, and the time per step measured
dd = dir(fullfile(tmp, 'stedAlign_*'));
okFiles = ~isempty(dd) && all(cellfun(@(f) isfile(fullfile(dd(1).folder, dd(1).name, f)), ...
    {'round1.mat', 'round1.png', 'round2.mat', 'summary.txt'}));
check(okFiles, 'saved: round<k>.mat, round<k>.png (the live window), summary.txt');
if okFiles
    L = load(fullfile(dd(1).folder, dd(1).name, 'round1.mat'));
    check(all(isfinite(L.rec.tStep)) && all(L.rec.tStep >= L.rec.tMove), ...
        sprintf('time per step recorded (median %.2f s here)', median(L.rec.tStep)));
end

% ---------------- 2. check right after: aligned, nothing changed ----------------
[pB, ~, dB] = model();
c1 = ctrl.getPosition(1:2);
[al, rc] = checkStedAlignment(common);
[pA, ~, dA] = model();
check(al && strcmp(rc.verdict, 'ALIGNED') && numel(rc.rounds) == 2, sprintf('check after aligning: %s', rc.verdict));
if isfield(rc, 'summary') && ~isempty(rc.summary)
    check(~contains(rc.summary, 'NaN') && ~contains(rc.summary, 'not brighter'), 'check summary: no "after / NaN / not brighter"');
end
fprintf('        %s\n', rc.lines{:});
check(norm(dA - dB) < 2 && norm(pA - pB) < 1 && isequal(ctrl.getPosition(1:2), c1), sprintf(['check leaves it as it was: ' ...
    'beam at the iris moved %.2f, spot %.2f px, sted1 not moved'], norm(dA - dB), norm(pA - pB)));

% ---------------- 3. misaligned on x: the check says so, and goes back ----------------
m2.moveBy([120 0]);
cam.spot(1);                             % the model follows the counters when a picture is taken
[~, ~, dM] = model();
[al2, rc2] = checkStedAlignment(common);
[~, ~, dM2] = model();
check(~al2 && ~rc2.rounds(1).aligned && rc2.rounds(2).aligned && contains(rc2.lines{1}, 'NOT YET ALIGNED'), ...
    sprintf('x moved 120 steps (beam %.1f off at the iris): %s / %s', norm(dM), rc2.lines{1}, rc2.lines{2}));
check(rc2.rounds(1).offsetSteps < 0, sprintf('it says which way: about %+d steps of sted2 x', rc2.rounds(1).offsetSteps));
check(norm(dM2 - dM) < 2.5, sprintf('and goes back (beam at the iris moved %.2f)', norm(dM2 - dM)));

% ---------------- 4. flat top (iris open), off-centre: cannot get brighter, still centred ----------------
S = base; S.kind = 'flat'; S.irisStart = [20 12];
resetOptics();
[~, ~, d4a] = model();
res4 = alignStedBeam(common);
[~, ~, d4] = model();
check(norm(d4) < 7 && numel(res4.rounds) >= 3, sprintf(['flat top: brightness cannot improve, yet %d rounds bring ' ...
    'the beam at the iris %.1f -> %.1f from the centre'], numel(res4.rounds), norm(d4a), norm(d4)));

% ---------------- 5. the spot saturates as it gets aligned: exposure shortened, no saturated picture used ----------------
S = base; S.irisStart = 26 * uh;         % off along sted2 x's line: round 1 gets it bright
resetOptics();
t5 = tempname; mkdir(t5);
o5 = common; o5.exposure_ms = 2.7; o5.outDir = t5; o5.maxRounds = 2;
res5 = alignStedBeam(o5);
d5 = dir(fullfile(t5, 'stedAlign_*'));
L5 = load(fullfile(d5(1).folder, d5(1).name, 'round1.mat'));
check(nnz(L5.rec.sat) == 0 && min(L5.rec.expo) < 2.7 && res5.rounds(1).improved, sprintf(['saturating: exposure ' ...
    '2.7 -> %.2g ms during round 1, %d saturated pictures recorded, round 1 %+.0f%%'], min(L5.rec.expo), ...
    nnz(L5.rec.sat), 100 * res5.rounds(1).gain));

% ---------------- 6. darker at the middle than at the start: back ----------------
S = base; S.irisStart = 25 * uh;
resetOptics();
o6 = common; o6.ask = true; o6.answerFcn = @moveIris; o6.useFit = 'A'; o6.withB = false; o6.maxRounds = 1;
r6 = sweepAxis('x', o6);
check(r6.rounds(1).wentBack && ~r6.rounds(1).improved, sprintf(['middle darker than the start (iris moved during ' ...
    'the round): went back = %d, %+.0f%%'], r6.rounds(1).wentBack, 100 * r6.rounds(1).gain));

% ---------------- 7. green laser not at the centre: no alignment, nothing moves ----------------
S = base;
resetOptics();
LS = struct('green', true, 'sted', true);    % green was on before: off afterwards all the same
greenPos = c0 + [4 -3];
cnt7 = ctrl.getPosition(1:4);
t7 = tempname; mkdir(t7);
v7 = SpotLiveView('green test', true, struct('sweep', true));
o7 = common; o7.liveView = v7; o7.outDir = t7;
o7.greenFixFcn = @(k, G) ifelseT(k >= 3, 'stop', '');     % live view for a while, then STOP
res7 = alignStedBeam(o7);
d7 = dir(fullfile(t7, 'stedAlign_*'));
txt7 = fileread(fullfile(d7(1).folder, d7(1).name, 'summary.txt'));
check(isempty(res7.rounds) && ~res7.ok && isequal(ctrl.getPosition(1:4), cnt7) && ...
    ~isempty(regexp(res7.stopReason, 'green laser is [45]\.\d px from the camera centre', 'once')) && ...
    contains(res7.stopReason, 'STOP') && contains(txt7, 'NOT OK'), ...
    sprintf('green 5 px off, live view, then STOP: no rounds, counters unchanged; "%s"', res7.stopReason));
check(~LS.green && LS.sted && ~res7.overlap.measured, sprintf(['at the end green off, STED on (green %d, STED %d); ' ...
    'no green vs STED without aligning'], LS.green, LS.sted));
check(any(contains(v7.explainLog, 'NOT ALIGNED')) && any(contains(v7.explainLog, 'Check green again')), ...
    'live window says how to fix it, and why it does not align');
close(v7.fig);

% ---------------- 7b. green off, fixed by hand, "Check green again": the alignment goes on ----------------
S = base;
resetOptics();
LS = struct('green', false, 'sted', true);
greenPos = c0 + [4 -3];
t7b = tempname; mkdir(t7b);
v7b = SpotLiveView('green fix test', true, struct('sweep', true));
o7b = common; o7b.liveView = v7b; o7b.outDir = t7b; o7b.maxRounds = 2;
o7b.greenFixFcn = @fixByHand;
laserLog = {};
res7b = alignStedBeam(o7b);
d7b = dir(fullfile(t7b, 'stedAlign_*'));
check(res7b.green.ok && res7b.green.tries == 2 && numel(res7b.rounds) == 2 && ...
    isequal(laserLog(1:4), {'sted off', 'green on', 'green off', 'sted on'}) && ...
    isfile(fullfile(d7b(1).folder, d7b(1).name, 'green_try2.png')), ...
    sprintf('green fixed by hand (green on all the time), checked again: %s; %d rounds, lasers %s', ...
    res7b.green.msg, numel(res7b.rounds), strjoin(laserLog(1:min(4, end)), ', ')));
close(v7b.fig);
greenPos = c0 + [0.6 -0.4];

% ---------------- 7c. the STED AOM stays on, the green does not come on: the red spot is not taken for green ----------------
S = base;
resetOptics();
LS = struct('green', false, 'sted', true);
stuck = true;
res7c = alignStedBeam(common);
stuck = false;
check(isempty(res7c.rounds) && contains(res7c.stopReason, 'not green'), ...
    sprintf('red STED spot at the centre instead of the green: no alignment ("%s")', res7c.stopReason));

% ---------------- 8. no green spot (green blocked) ----------------
LS = struct('green', false, 'sted', true);
greenPos = c0; greenBright = 0;
res8 = alignStedBeam(common);
check(isempty(res8.rounds) && contains(res8.stopReason, 'no green spot') && ~LS.green && LS.sted, ...
    sprintf('no green spot: no alignment ("%s")', res8.stopReason));
greenBright = 0.6;

% ---------------- 9. the lasers cannot be switched ----------------
failSwitch = true;
res9 = alignStedBeam(common);
failSwitch = false;
check(isempty(res9.rounds) && contains(res9.stopReason, 'could not be switched'), ...
    sprintf('lasers not switchable: no alignment ("%s")', res9.stopReason));

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function a = moveIris(info)
        % after the scan: move the iris so the round's start is brighter
        % than A's middle (as if something drifted)
        rec = info.rec;
        [~, ~, dn] = model();
        g = find(rec.ok & isfinite(rec.s), 1, 'last');
        truth = rec.s(g) - (dn * uh') / 3;         % where the middle really is (px along the scan)
        irisCentre = irisCentre + (-6 * truth) * uh;
        a = 'A';
    end

    function resetOptics()
        tilt = zeros(1, 4);
        last = ctrl.getPosition(1:4);
        irisCentre = -S.irisStart;
    end

    function [p, b, d, L1, L2] = model()
        a1 = tilt(1) * dirs(1, :) + tilt(2) * dirs(2, :);
        a2 = tilt(3) * dirs(3, :) + tilt(4) * dirs(4, :);
        p = c0 + a1 + a2;
        d = (1 * a1 + 3 * a2) - irisCentre;            % beam at the iris, from its centre
        off = norm(d);
        switch S.kind
            case 'flat', b = exp(-max(off - S.P, 0)^2 / (2 * S.we^2));
            otherwise,   b = exp(-off^2 / (2 * S.sp^2));
        end
        L1 = lopOf(d, S.D1);
        L2 = lopOf(d, S.D2);
    end

    function L = lopOf(d, D)
        r = norm(d);
        if r == 0 || ~isfinite(D), L = [0 0]; return; end
        L = d / r * min(1, (r / D)^S.lopPow);
    end

    function out = spot()
        frames = frames + 1;
        cnt = ctrl.getPosition(1:4);
        dlt = cnt - last;
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        [p, b, ~, L1, L2] = model();
        b = b * (1 + S.laser * randn);
        out = [p b 1 1 0 S.A1 L1 S.A2 L2];       % [x y brightness wX wY stray ring1 lop1 ring2 lop2]
        if ~LS.sted                              % STED off: the green spot (green on the colour sensor), or nothing
            out = [greenPos greenBright * LS.green 1 1 0 0 0 0 0 0 0 1];
        end
    end

    function setLaser(w, tf)
        if failSwitch, error('test:laser', 'pulse streamer not reachable'); end
        if stuck && strcmpi(w, 'sted') && ~tf, return; end     % the STED AOM does not go off
        if stuck && strcmpi(w, 'green') && tf, return; end     % and the green does not come on
        LS.(lower(w)) = logical(tf);
        laserLog{end + 1} = sprintf('%s %s', lower(w), ifelseT(tf, 'on', 'off'));
    end

    function a = fixByHand(k, ~)
        % the live view runs a little, then the green is moved to the centre and the button pressed
        a = '';
        if k == 3, greenPos = c0 + [0.5 0.3]; a = 'retry'; end
    end

    function tf = isOnLaser(w)
        tf = LS.(lower(w));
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
