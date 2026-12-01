function [ok, T] = testSweepAxis(seedBase)
% testSweepAxis - offline test of sweepAxis (rounds of: small steps to the
% 30%-down edge, scan across, analyses A and B, the question, go to the
% middle, re-centre, light measured) on dummy hardware with a model of the
% optics:
%   camera spot   = start + a1 + a2        (beam angle; a1, a2 = what each mirror adds)
%   beam at iris  = 1*a1 + 3*a2            (sted2 is farther from the camera: bigger lever)
% Brightness and the rings' lopsidedness depend on the beam's offset at the
% iris. The dummy KIM101 moves in real time, so frames taken during a move
% see the mirror part-way. The question is answered by a test function
% that also notes the true middle, so the table at the end compares A's
% and B's errors. No hardware.
%   ok = testSweepAxis();          [ok, T] = testSweepAxis(200);   % other random numbers; T = the table

if nargin < 1 || isempty(seedBase), seedBase = 100; end
nFail = 0; nPass = 0;
tmp = tempname; mkdir(tmp);
PiezoMirrors.close();
cleanup = onCleanup(@() PiezoMirrors.close());
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));

kUp   = [0.060 0.055 0.062 0.058];      % px per step, counter up / down, per channel
kDown = [0.050 0.060 0.044 0.050];      % (+ and - steps differ: the analyses must not care)
dirs  = [-1 0.05; 0.02 1; 0.95 0.2; -0.1 1];
dirs  = dirs ./ sqrt(sum(dirs.^2, 2));
uh = dirs(3, :);                         % sted2 x moves the spot (and the beam at the iris) this way
vh = [-uh(2) uh(1)];
tilt = zeros(1, 4); last = zeros(1, 4);
irisCentre = [0 0];
S = struct();
frames = 0; stopAt = inf; liveForStop = []; cntAtStop = []; glitchAt = inf;
answers = struct('round', {}, 'truth', {}, 'A', {}, 'B', {}, 'sA', {}, 'sB', {}, 'Ap', {}, 'Am', {}, 'Bp', {}, 'Bm', {}, ...
    'A50', {}, 'chi2', {}, 'zones', {}, 'edgeLow', {}, 'liveN', {});
answerWith = 'B'; liveForCount = [];

cfg.positionFile = '';
cfg.controllers = {struct('nickname', 'sted', 'serial', 'simSted', 'dummy', true, 'stepRate', 500)};
cfg.mirrors = { ...       % maxSingleMove 300: a scan is several moves back to back
    struct('name', 'sted1', 'group', 'sted', 'controller', 'sted', 'channels', [1 2], 'maxSingleMove', 300), ...
    struct('name', 'sted2', 'group', 'sted', 'controller', 'sted', 'channels', [3 4], 'maxSingleMove', 300, ...
        'uradPerStep', 10 * [kUp(3) kDown(3); kUp(4) kDown(4)])};    % the step calibration (its ratio is what counts)
PiezoMirrors.init(cfg);
ctrl = PiezoMirrors.get('sted1').controller;
m2 = PiezoMirrors.get('sted2');
cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @spot, 'exposure_ms', 1, 'width', 800, 'height', 600));
c0 = [(cam.width + 1) / 2, (cam.height + 1) / 2];

% ---------------- the counter read as 0 right after a stop (seen on the real cube) ----------------
ctrl.setPositionAs(3, 20000);        % far from 0, as on the real cube (a 0 near 150 is a small jump)
m2.moveBy([150 0]);
p = m2.getPosition();
ctrl.dummyZeroReads(3) = 2;
p2 = m2.getPosition();
ctrl.dummyZeroReads(3) = 1;
m2.startMoveBy([-50 0]);
while m2.isMoving(), pause(0.01); end
p3 = m2.getPosition();
check(isequal(p2, p) && p3(1) == p(1) - 50, sprintf(['a counter read as 0 is read again: %s (true %s); ' ...
    'a relative move right after it ends at %d (expected %d)'], mat2str(p2), mat2str(p), p3(1), p(1) - 50));

base = struct('kind', 'flat', 'P', 40, 'we', 15, 'sp', 30, 'wm', 15, 'wp', 15, 'A1', 0.08, 'A2', 0.04, ...
    'D1', 80, 'D2', 50, 'lopPow', 2, 'startAlong', 20, 'startAcross', 10, 'exposure', 1, 'laser', 0.005, ...
    'name', '', 'edgeBy', 'brightness', 'maxRounds', 5, 'nAvg', 1);
sc = {
    {'name', 'flat top (iris open), two rings', 'kind', 'flat'}
    {'name', 'peak (iris almost closed), no rings', 'kind', 'peak', 'A1', 0, 'A2', 0, 'D1', inf, 'D2', inf, ...
        'startAlong', -25, 'startAcross', 5}
    {'name', 'rings only (brightness constant)', 'kind', 'ringonly', 'D1', 60, 'D2', 45, 'lopPow', 1, ...
        'startAlong', 15, 'startAcross', 0, 'edgeBy', 'both'}
    {'name', 'asymmetric edges (soft -, sharp +)', 'kind', 'asym', 'wm', 15, 'wp', 3, 'startAlong', -10, 'startAcross', 0}
    {'name', 'flat top, noisy (dim, 3% laser noise)', 'kind', 'flat', 'exposure', 0.15, 'laser', 0.03, 'startAlong', -15, ...
        'nAvg', 3}
    {'name', 'peak, saturating once aligned', 'kind', 'peak', 'A1', 0, 'A2', 0, 'D1', inf, 'D2', inf, ...
        'startAlong', -25, 'startAcross', 0, 'exposure', 2.7, 'maxRounds', 2}
    };
T = struct('name', {}, 'truth', {}, 'A', {}, 'sA', {}, 'B', {}, 'sB', {}, 'Ap', {}, 'Am', {}, 'Bp', {}, 'Bm', {}, ...
    'A50', {}, 'chi2', {}, 'zones', {}, 'rounds', {}, 'off0', {}, 'off1', {}, 'res', {});
for k = 1:numel(sc)
    S = base;
    a = sc{k};
    for j = 1:2:numel(a), S.(a{j}) = a{j + 1}; end
    resetOptics();
    rng(seedBase + k);
    answers = answers([]);
    if k == 1, glitchAt = frames + 60; end              % a 0 counter reading in the middle of round 1's scan
    oo = struct('camera', cam, 'settle_s', 0, 'nAvg', S.nAvg, 'exposure_ms', S.exposure, 'live', false, ...
        'plot', k == 1, 'outDir', ifelse(k == 1, tmp, ''), 'answerFcn', @answer, 'edgeBy', S.edgeBy, ...
        'maxRounds', S.maxRounds, 'scanFrac', 0.8);   % B needs the dense continuous scan (A alone: testAlignStedBeam)
    res = sweepAxis('x', oo);
    [p, ~, ~, ~, d] = model();
    a1 = answers(1);
    T(k) = struct('name', S.name, 'truth', a1.truth, 'A', a1.A, 'sA', a1.sA, 'B', a1.B, 'sB', a1.sB, 'Ap', a1.Ap, ...
        'Am', a1.Am, 'Bp', a1.Bp, 'Bm', a1.Bm, 'A50', a1.A50, 'chi2', a1.chi2, 'zones', a1.zones, ...
        'rounds', numel(res.rounds), 'off0', S.startAlong, 'off1', d * uh', 'res', res);
    check(res.ok && norm(p - c0) <= 1 && isempty(strfind(res.stopReason, 'wrong way')), ...
        sprintf('%s: %d round(s), spot re-centred (%.2f px): %s', S.name, numel(res.rounds), norm(p - c0), res.stopReason));
    low = [answers.edgeLow];
    lim = 1 - 0.3 - 0.07 - 0.08 * (S.laser >= 0.03);   % (noisy: single frames scatter more)
    check(all(low >= lim), sprintf(['%s: the scans start and end close to 30%% below the best ' ...
        '(lowest edge %.0f%% of the best)'], S.name, 100 * min(low)));
end
close all

% ---------------- accuracy (first round of each scenario) ----------------
fprintf('\n%-40s %7s | %8s %6s %6s | %8s %6s %6s | %15s | %15s | %5s | %6s | %s\n', 'scenario', 'truth', 'A', 'err', '+-', ...
    'B', 'err', '+-', 'A +dir / -dir', 'B +dir / -dir', 'chi2', 'rounds', 'B zones');
for k = 1:numel(T)
    t = T(k);
    fprintf('%-40s %+7.2f | %+8.2f %+6.2f %6.2f | %+8.2f %+6.2f %6.2f | %+7.2f/%+7.2f | %+7.2f/%+7.2f | %5.2f | %6d | %s\n', ...
        t.name, t.truth, t.A, t.A - t.truth, t.sA, t.B, t.B - t.truth, t.sB, t.Ap, t.Am, t.Bp, t.Bm, t.chi2, t.rounds, t.zones);
end
fprintf('(px along the sweep on the camera, round 1; 1 px here = 3 units of beam offset at the iris)\n\n');
for k = [1 2]
    t = T(k);
    check(abs(t.A - t.truth) < 1 && abs(t.B - t.truth) < 1, sprintf('%s: A %+.2f, B %+.2f px off the true middle', ...
        t.name, t.A - t.truth, t.B - t.truth));
end
t = T(5);
check(abs(t.B - t.truth) < 1, sprintf('%s: B %+.2f px off the true middle (A %+.2f: the curve fit struggles with noise)', ...
    t.name, t.B - t.truth, t.A - t.truth));
t = T(3);
check(abs(t.B - t.truth) < 1, sprintf('%s: B %+.2f px off (rings); A %+.2f', t.name, t.B - t.truth, t.A - t.truth));
t = T(4);
check(abs(t.B - t.truth) < 2.5, sprintf('%s: B %+.2f px off, A %+.2f (the edges are not mirror images)', ...
    t.name, t.B - t.truth, t.A - t.truth));
check(strcmp(T(1).zones, 'core+ring 1+ring 2'), sprintf('B finds the core and both rings (%s)', T(1).zones));

% ---------------- rounds: again while it gets brighter ----------------
r2 = T(2).res.rounds;
check(numel(r2) >= 2 && all([r2(1:end-1).improved]) && ~r2(end).improved && abs(T(2).off1) < 3.5, ...
    sprintf(['peak: %d rounds (brighter: %s), the beam at the iris %.1f -> %.1f from the centre ' ...
        '(each round leaves 1/3: sted1''s share)'], numel(r2), mat2str([r2.improved]), T(2).off0, T(2).off1));
r1 = T(1).res.rounds;
check(numel(r1) == 1 && ~r1(1).improved, sprintf(['flat top: the brightness cannot improve on the flat top: ' ...
    '1 round (%+.1f%%), beam %.1f -> %.1f along'], 100 * r1(1).gain, T(1).off0, T(1).off1));
r6 = T(6).res.rounds;
check(r6(1).improved && r6(1).gain > 0.2 && r6(1).lightAfter.exposure_ms < r6(1).lightBefore.exposure_ms, ...
    sprintf(['saturating spot: more light noticed (%+.0f%%) although at the old exposure the camera saturated ' ...
    '(exposure %.2g -> %.2g ms; brightness compared per ms)'], 100 * r6(1).gain, r6(1).lightBefore.exposure_ms, ...
    r6(1).lightAfter.exposure_ms));

% ---------------- saved round: analyses rerun from the file ----------------
dd = dir(fullfile(tmp, 'sweep_*'));
okFiles = ~isempty(dd) && all(cellfun(@(f) isfile(fullfile(dd(1).folder, dd(1).name, f)), ...
    {'round1.mat', 'round1.png', 'summary.txt'}));
check(okFiles, 'round saved (round1.mat, round1.png, summary.txt)');
if okFiles
    L = load(fullfile(dd(1).folder, dd(1).name, 'round1.mat'));
    A2 = sweepFit1D(L.rec, struct('score', 'brightness', 'edgeDrop', 0.05));
    B2 = sweepFit2D(L.rec);
    same = @(a, b) abs(a - b) < 1e-6 || (isnan(a) && isnan(b));
    check(same(A2.middle, L.R.middleA) && same(B2.middle, L.R.middleB), ...
        sprintf('analyses rerun on the saved recording give the same middles (A %+.3f, B %+.3f)', A2.middle, B2.middle));
end

% ---------------- answer "back": the mirror returns to the round's start ----------------
S = base; S.name = 'back'; S.startAlong = 15;
resetOptics();
pStart = model();
answers = answers([]); answerWith = 'back';
rb = sweepAxis('x', struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'exposure_ms', 1, 'live', false, 'plot', false, ...
    'outDir', '', 'answerFcn', @answer));
[p, ~, ~, ~, d] = model();
check(numel(rb.rounds) == 1 && strcmp(rb.rounds(1).answer, 'back') && abs(d * uh' - S.startAlong) < 3 && norm(p - c0) <= 1, ...
    sprintf('answer "back": one round, beam at the iris back to %.1f along (started at %.1f), spot re-centred', ...
    d * uh', S.startAlong));
answerWith = 'B';

% ---------------- live window: frames also while steering (after the answer) ----------------
S = base; S.name = 'live'; S.startAlong = 15;
resetOptics();
v = SpotLiveView('sweep live test', true);
liveForCount = v; answers = answers([]);
rl = sweepAxis('x', struct('camera', cam, 'settle_s', 0.2, 'nAvg', 1, 'exposure_ms', 1, 'liveView', v, ...
    'plot', false, 'outDir', '', 'answerFcn', @answer, 'maxRounds', 1));
nAfter = v.n - answers(1).liveN;
check(rl.ok && nAfter >= 20, sprintf(['live window: %d frames shown in all, %d of them after the question ' ...
    '(steering sted2, re-centring with sted1, measuring the light)'], v.n, nAfter));
liveForCount = [];
close all

% ---------------- STOP during the scan: the mirrors stay ----------------
S = base; S.name = 'stop';
resetOptics();
v = SpotLiveView('sweep stop test', true);
liveForStop = v; stopAt = frames + 40;
r = sweepAxis('x', struct('camera', cam, 'settle_s', 0, 'nAvg', 1, 'exposure_ms', 1, 'liveView', v, ...
    'plot', false, 'outDir', '', 'answerFcn', @answer, 'scanFrac', 0.8));   % a long move to stop in the middle of
cntEnd = ctrl.getPosition(1:4);
check(contains(r.stopReason, 'STOP') && ~isempty(cntAtStop) && max(abs(cntEnd - cntAtStop)) <= 25, ...
    sprintf('STOP: %s; counters moved %d steps after the button', r.stopReason, max(abs(cntEnd - cntAtStop))));
liveForStop = []; stopAt = inf;
close all

check(throws(@() sweepAxis('x', struct('camera', cam, 'bogus', 1)), 'sweepAxis:opts'), 'unknown option refused');
check(throws(@() sweepAxis('z', struct('camera', cam)), 'sweepAxis:axis'), 'unknown axis refused');

delete(cam);
fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end

    function a = answer(info)
        % the question after a scan: note the truth and what A / B say, answer answerWith
        rec = info.rec;                                % sweepAxis' recording of this round
        [~, ~, ~, ~, dn] = model();
        good = find(rec.ok & isfinite(rec.s), 1, 'last');
        truth = rec.s(good) - (dn * uh') / 3;          % sted2 x moves the beam at the iris 3x what it moves the spot
        A = info.A; B = info.B;
        use = rec.ok & ~rec.sat;
        bb = sort(rec.b(use), 'descend');
        top = median(bb(1:min(5, end)));              % the best (not one noisy frame)
        endsB = [endOf(rec, 1), endOf(rec, 2)];
        liveN = NaN;
        if ~isempty(liveForCount), liveN = liveForCount.n; end
        answers(end + 1) = struct('round', info.round, 'truth', truth, 'A', A.middle, 'B', B.middle, 'sA', A.sigma, ...
            'sB', B.sigma, 'Ap', A.middlePlus, 'Am', A.middleMinus, 'Bp', B.middlePlus, 'Bm', B.middleMinus, ...
            'A50', A.middle50, 'chi2', B.chi2, 'zones', strjoin(B.zoneNames, '+'), ...
            'edgeLow', min(endsB) / top, 'liveN', liveN);
        a = answerWith;
        if strcmp(a, 'B'), a = info.default; end      % the suggested middle (B, or A if B has none)
    end

    function resetOptics()
        % the beam on the camera centre; beam at the iris startAlong / startAcross off its centre
        tilt = zeros(1, 4);
        last = ctrl.getPosition(1:4);
        irisCentre = -(S.startAlong * uh + S.startAcross * vh);
    end

    function [p, b, L1, L2, d] = model()
        a1 = tilt(1) * dirs(1, :) + tilt(2) * dirs(2, :);
        a2 = tilt(3) * dirs(3, :) + tilt(4) * dirs(4, :);
        p = c0 + a1 + a2;
        d = (1 * a1 + 3 * a2) - irisCentre;            % beam at the iris, from its centre
        off = norm(d);
        xa = d * uh'; ya = d * vh';
        switch S.kind
            case 'flat',     b = exp(-max(off - S.P, 0)^2 / (2 * S.we^2));
            case 'peak',     b = exp(-off^2 / (2 * S.sp^2));
            case 'ringonly', b = 1;
            case 'asym'
                b = 0.5 * (erf((xa + S.P) / (sqrt(2) * S.wm)) - erf((xa - S.P) / (sqrt(2) * S.wp))) * ...
                    exp(-max(abs(ya) - S.P, 0)^2 / (2 * 15^2));
            otherwise,       b = 1;
        end
        L1 = lopOf(d, S.D1);
        L2 = lopOf(d, S.D2);
    end

    function L = lopOf(d, D)
        % the rings get brighter on the side the beam is clipped, more the further off-centre
        r = norm(d);
        if r == 0 || ~isfinite(D), L = [0 0]; return; end
        L = d / r * min(1, (r / D)^S.lopPow);
    end

    function out = spot()
        frames = frames + 1;
        if ~isempty(liveForStop) && frames == stopAt          % "press" STOP
            cntAtStop = ctrl.getPosition(1:4);
            liveForStop.requestStop('now');
        end
        if frames == glitchAt, ctrl.dummyZeroReads(3) = 1; end   % the next counter reading of sted2 x: 0
        cnt = ctrl.getPosition(1:4);
        dlt = cnt - last;
        tilt = tilt + max(dlt, 0) .* kUp + min(dlt, 0) .* kDown;
        last = cnt;
        [p, b, L1, L2] = model();
        b = b * (1 + S.laser * randn);
        out = [p b 1 1 0 S.A1 L1 S.A2 L2];       % [x y brightness wX wY stray ring1 lop1 ring2 lop2]
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function b = endOf(rec, pass)
% brightness where a pass ended (median of its last 3 usable frames)
i = find(rec.pass == pass & rec.ok & ~rec.sat);
if isempty(i), b = NaN; return; end
b = median(rec.b(i(max(1, end - 2):end)));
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
