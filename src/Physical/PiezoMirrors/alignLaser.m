function res = alignLaser(opts)
% alignLaser - automatic alignment of the STED beam with the two piezo
% mirrors and the camera (behind the partly closed iris and the f = 200 mm
% lens).
%
%   res = alignLaser();
%   res = alignLaser(struct('target', [700 560], 'rounds', 3));
%
% Goals:  1. the spot on the camera's middle point ('target') - set by sted1
%         2. as much light through the iris as possible, with a round spot
%            - set by sted2
%
% How: sted1 first centres the spot. Then sted2 is "walked": after every
% sted2 move, sted1 brings the spot back to the target and the spot's
% brightness is measured. So sted2 only changes where the beam crosses the
% iris, not where it lands on the camera, and the two goals do not fight.
%
% method 'edges' (default) - the way it is done by hand: for each sted2
% axis (x, then y), walk one way in steps of edgeStep until the spot
% starts to fade or lose its symmetry (more than edgeDrop below the best
% seen on that axis), then the other way, then go to the middle between
% the two edges. If the walk started on a slope it has already crossed the
% edge on the other side on its way up, and does not walk back. Positions
% are the spot shifts sted2 caused on the camera, so + and - steps being
% different does not matter. Then x and y again with half the step
% (edgeRounds rounds). Good on a flat top (iris open: the light hardly
% changes until the beam is clipped) and on a peak (iris partly closed).
%
% method 'climb': sted2 x and y are searched in turn (keep going while it
% gets better, reverse with half the step when it gets worse), in rounds
% with smaller steps, until a round gains less than minGain. Finally sted2
% goes back to the best point found, sted1 re-centres, and a short search
% with small steps (polishStep down to minStep) climbs back to the peak.
%
% What counts ('score'):
%   with 'edges': 'both' = the spot fades OR loses its symmetry,
%   'shape' = loses its symmetry, 'brightness' = fades. With 'climb', what is maximised:
%   'both'        brightness x (roundness x evenness x ring)^shapeWeight   (default)
%   'shape'       roundness x evenness x ring only - e.g. a first phase with the iris
%                 OPEN: a round, symmetric spot = the beam is not clipped anywhere
%   'brightness'  brightness only - e.g. a second phase with the iris partly closed
% Brightness is per ms of exposure, so the automatic exposure changes do not
% matter; roundness is 1 for a round spot, evenness 1 for a spot that looks
% the same turned 180 deg, ring 1 when the light around the core (diffraction
% rings) is spread evenly all round - a fan of fringes on one side means
% the beam is clipped off-centre somewhere (ThorlabsCamera.ringEvenness).
%   Two phases:   res1 = alignLaser(struct('score', 'both'));         % iris open: fading or symmetry
%                 res2 = alignLaser(struct('score', 'brightness'));   % iris partly closed (or 'both')
%
% No spot on the camera at the start (findSpot true): sted2 searches for it
% first (findSpot, x then y), then the alignment goes on from there.
%
% Stopping (buttons under the live camera window):
%   STOP (stay here)  - also Esc or closing the window: stops after the
%                       current move; both mirrors stay where they are
%   Finish now        - stops searching, goes to the best point found so far
%                       ('edges': the last middle point found)
%                       and re-centres with sted1
% "show whole camera" in the same window shows the full sensor instead of
% the cut-out around the spot. Ctrl+C in MATLAB also stops at once.
%
% If a sted2 move loses the spot (beam blocked by the iris), that move is
% undone, counted as "worse" (turn around, half the step) and the search
% goes on; it stops only if the spot does not come back.
%
% Safety: no step larger than maxStep, made in moves of at most chunk; neither mirror goes more than maxTravel
% steps per axis from where it started; at most maxEvals sted2 positions.
% The start counters are printed first, so you can go back with
% PiezoMirrors.get(..).moveTo. Close ThorCam first.
%
% Options (struct, all optional):
%   centreMirror 'sted1'   walkMirror 'sted2'
%   target       []        [x y] px on the camera ([] = the sensor's centre)
%   maxStep      5000      largest step of the search (and of a steering move), both mirrors
%   chunk        1000      a move bigger than this is made as several moves of this size
%                          (+ the rest): e.g. 3000 = 3 x 1000, 2500 = 1000 + 1000 + 500
%   method       'edges'   'edges' or 'climb' (see above)
%   edgeStep     200       'edges': sted2 step of the first round (then 100, ...)
%   edgeRounds   2         'edges': x-then-y rounds
%   edgeDrop     0.05      'edges': an edge = 5% below the best on that axis (or 3x the noise, if bigger)
%   edgeMaxSteps 6000      'edges': no edge within this many steps of the axis start = that end counts as the edge
%   startStep    3000      'climb': first sted2 step; halves every round (3000, 1500, 750, ...)
%   minStep      10        smallest sted2 step (both methods)
%   polishStep   100       'climb': first step of the final small search around the best point (0 = none)
%   rounds       6         'climb': x-then-y search rounds
%   minGain      0.01      'climb': stop when a round improves the score by less (1%)
%   score        'both'    'both', 'shape' or 'brightness' (what counts, see above)
%   shapeWeight  2         with 'both': how much the spot's shape counts
%   findSpot     true      no spot at the start: search for it with sted2 first
%   centreTol_px 0.5       how well sted1 must centre the spot
%   maxTravel    40000     steps per axis from the start, each mirror
%   maxEvals     200       sted2 positions tried at most
%   settle_s 0.3, nAvg 3, exposure_ms 5.04 ([] = automatic; corrected only if the
%   spot saturates or is too dim), camera [], json,
%   live true, liveView [] (an existing SpotLiveView(.., true) to use),
%   plot true, outDir 'C:\lab\piezoMirrorCalibration'
%
% res: start/final spot, brightness, roundness, counters, the log of every
% sted2 position tried, and why it stopped; saved in outDir\align_<time>.

if nargin < 1 || isempty(opts), opts = struct(); end
o = defaults(opts);
if exist('ThorlabsCamera', 'class') ~= 8
    addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
end

% ---------------- camera ----------------
if isa(o.camera, 'ThorlabsCamera')
    cam = o.camera;
else
    cam = ThorlabsCamera(o.camera);
    camCleanup = onCleanup(@() delete(cam)); %#ok<NASGU>
end
if isempty(o.target), o.target = [(cam.width + 1) / 2, (cam.height + 1) / 2]; end
target = double(o.target(:)');

% ---------------- mirrors ----------------
names = {o.centreMirror, o.walkMirror};
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('alignLaser:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
m1 = PiezoMirrors.get(o.centreMirror);
m2 = PiezoMirrors.get(o.walkMirror);
start1 = m1.getPosition();
start2 = m2.getPosition();
fprintf(['\nalignLaser: %s centres the spot on (%.1f, %.1f) px, %s maximises the light through the iris.\n' ...
    'Start counters: %s %s, %s %s  (to go back: PiezoMirrors.get(''%s'').moveTo(%s) etc.)\n'], ...
    m1.name, target, m2.name, m1.name, mat2str(start1), m2.name, mat2str(start2), m2.name, mat2str(start2));

live = [];
if ~isempty(o.liveView)
    live = o.liveView;
elseif o.live
    live = SpotLiveView('alignment: camera', true);      % with STOP / Finish now buttons
end
if ~isempty(live)
    live.section('alignment');
    live.setTarget(target);
    oldHook = cam.onSpot;
    cam.onSpot = @(img, cc, qq) live.update(img, cc, qq);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
end
if isempty(o.exposure_ms), cam.autoExpose(0.5); else, cam.setExposure(o.exposure_ms); end

% ---------------- state shared with the nested functions ----------------
model1 = [];
model2 = [];             % what steering learned about sted2 (for camera-guided returns)
A2 = [0 0];              % sum of sted2's real moves, as spot shifts on the camera (px)
log = zeros(0, 13);      % [eval round axis step cnt1x cnt1y cnt2x cnt2y spotX spotY brightness roundness score]
edgesLog = zeros(0, 8);  % 'edges': [round axis plusX plusY minusX minusY middleX middleY] (A2, px)
noiseB = 0; noiseS = 0;
edgePiece = 10;          % 'edges': piece size (px) for walking sted2 back
nEval = 0;
nLost = 0;               % sted2 moves that lost the spot and were undone
round_ = 0;
stopNow = false;
beamLost = false;        % a lost spot could not be restored with the camera
stopReason = '';
axName = 'xy';

% ---------------- start ----------------
mStart = measure();
found = [];              % findSpot's result, when it ran
if ~mStart.ok && o.findSpot
    % no spot: sted2 searches for it (x, then y), then the alignment goes on from there
    fprintf('\nSTEP 0 - no spot on the camera (%s): %s searches for it\n', mStart.msg, m2.name);
    setLabel(sprintf('no spot: %s searches for it', m2.name));
    fsOpts = struct('camera', cam, 'live', false, 'toMiddle', false, 'settle_s', o.settle_s, 'chunk', o.chunk);
    found = findSpot(m2, 'x', fsOpts);
    if ~found.found, found = findSpot(m2, 'y', fsOpts); end
    if isempty(o.exposure_ms), cam.autoExpose(0.5); else, cam.setExposure(o.exposure_ms); end
    mStart = measure();
end
if ~mStart.ok, error('alignLaser:spot', 'Spot not usable at the start: %s', mStart.msg); end
fprintf('start: spot (%.1f, %.1f) px, %.1f px from the target; brightness %.4g /ms; round %.2f, even %.2f, ring %.2f\n', ...
    mStart.c, norm(mStart.c - target), mStart.bright, mStart.round, mStart.sym, mStart.ring);
fprintf('\nSTEP 1 - %s centres the spot on the camera\n', m1.name);
setLabel(sprintf('centring with %s', m1.name));
okStart = centre();
if ~okStart && ~strcmp(userStop(), 'now')
    error('alignLaser:centre', 'Could not centre the spot with %s: %s', m1.name, stopReason);
end
cur = measure();
fs = zeros(1, 4); fb = fs; fsh = fs;
for i = 1:4, mm = measure(); fs(i) = score(mm); fb(i) = mm.bright; fsh(i) = mm.shape; end
cur.score = mean(fs);
tolRel = max(0.005, 2 * std(fs) / mean(fs));            % changes smaller than this count as noise
noiseB = std(fb) / mean(fb);                            % relative noise of brightness and shape ('edges')
noiseS = std(fsh) / max(mean(fsh), eps);
fprintf('centred: brightness %.4g /ms, round %.2f, even %.2f, ring %.2f, score noise %.1f%%\n', ...
    cur.bright, cur.round, cur.sym, cur.ring, 100 * tolRel / 2);
first = cur;
best = struct('score', cur.score, 'cnt1', m1.getPosition(), 'cnt2', m2.getPosition(), 'A2', A2, 'eval', 0);
addLog(0, 0, 0, cur);

% ---------------- search ----------------
edges = strcmp(o.method, 'edges');
if edges, edgeSearch(); end
for r = 1:o.rounds * ~edges
    if ~isempty(userStop()), break; end
    round_ = r;
    S0 = max(o.minStep, min(o.maxStep, round(o.startStep / 2^(r - 1))));
    before = best.score;
    if r == 1
        fprintf(['\nSTEP 2 - search: %s moves (x, then y), %s re-centres after every move; ' ...
            'up to %d rounds, each starting with half the step of the one before\n'], m2.name, m1.name, o.rounds);
    end
    fprintf('\nround %d: first step %d\n', r, S0);
    for ax = 1:2
        walkAxis(ax, S0);
        if stopNow || ~isempty(userStop()), break; end
    end
    gain = best.score / before - 1;
    fprintf('round %d (first step %d): best score %.4g (%+.1f%% this round, x%.2f since the first centring)\n', ...
        r, S0, best.score, 100 * gain, best.score / first.score);
    if stopNow, break; end
    if r > 1 && gain < o.minGain
        stopReason = sprintf('round %d improved by less than %.0f%%', r, 100 * o.minGain);
        break
    end
end
switch userStop()
    case 'now',    stopReason = 'stopped by you (STOP): mirrors left where they were';
    case 'finish', stopReason = 'finished early by you (Finish now)';
end
if isempty(stopReason), stopReason = sprintf('%d rounds done', o.rounds); end

% ---------------- finish at the best point (not after STOP) ----------------
if ~strcmp(userStop(), 'now') && beamLost
    % Lost the beam and could not restore it with the camera: go back to
    % the best point's step counters (not exact, but close), then the
    % normal finish below centres and polishes from there.
    fprintf('\nbeam lost: going back to the best point''s step counters, then polishing.\n');
    setLabel('beam lost: back to the best point by step counters');
    fprintf('      %s by counter: %s steps\n', m2.name, mat2str(best.cnt2 - m2.getPosition()));
    movePieces(m2, best.cnt2 - m2.getPosition());
    fprintf('      %s by counter: %s steps\n', m1.name, mat2str(best.cnt1 - m1.getPosition()));
    movePieces(m1, best.cnt1 - m1.getPosition());
    back = measure();
    if back.ok
        A2 = best.A2;
        stopNow = false;
        beamLost = false;
        stopReason = [stopReason '; beam found again at the best point''s counters'];
    else
        stopReason = [stopReason '; not found at the best point''s counters either'];
    end
end
bestName = ifelse(edges, 'the last middle point', 'the best point');
if ~strcmp(userStop(), 'now') && ~stopNow
    if norm(best.A2 - A2) > o.centreTol_px && ~startsWith(stopReason, 'spot')
        setLabel(sprintf('going back to %s (camera-guided)', bestName));
        fprintf(['\nSTEP 3 - back to %s: %s moves the spot by (%.1f, %.1f) px in pieces of <= 40 px, ' ...
            '%s re-centres after each\n'], bestName, m2.name, best.A2 - A2, m1.name);
        if ~goToBest()
            fprintf(2, '   camera-guided return failed (%s); using the step counter instead.\n', stopReason);
            fprintf('      %s by counter: %s steps\n', m2.name, mat2str(best.cnt2 - m2.getPosition()));
            movePieces(m2, best.cnt2 - m2.getPosition());
        end
    else
        fprintf('\nSTEP 3 - already at %s\n', bestName);
    end
    fprintf('\nSTEP 4 - %s centres the spot again\n', m1.name);
    setLabel('final centring');
    centre();
    % A last search with small steps around the best point, in case the
    % return was not exact. Skipped after "Finish now".
    if ~edges && isempty(userStop()) && ~stopNow && o.polishStep >= o.minStep
        cur = measure();
        cur.score = score(cur);
        round_ = round_ + 1;
        fprintf('\nSTEP 5 - polishing around the best point: the same search with small steps (%d down to %d)\n', ...
            o.polishStep, o.minStep);
        for ax = 1:2
            setLabel('polishing around the best point');
            walkAxis(ax, o.polishStep);
            if stopNow || ~isempty(userStop()), break; end
        end
        if ~strcmp(userStop(), 'now')
            fprintf('\nSTEP 6 - %s centres the spot one last time\n', m1.name);
            setLabel('final centring');
            centre();
        end
    end
end
fin = measure();

res = struct();
res.ok = fin.ok && norm(fin.c - target) <= max(1, 2 * o.centreTol_px);
res.stopReason = stopReason;
res.target = target;
res.startSpot = mStart.c;    res.finalSpot = fin.c;
res.startBrightness = mStart.bright;   res.centredBrightness = first.bright;   res.finalBrightness = fin.bright;
res.startRoundness = mStart.round;     res.finalRoundness = fin.round;
res.startEvenness = mStart.sym;        res.finalEvenness = fin.sym;
res.startRingEvenness = mStart.ring;   res.finalRingEvenness = fin.ring;
res.gain = fin.bright / mStart.bright;            % vs before anything moved
res.gainVsCentred = fin.bright / first.bright;   % vs right after sted1 first centred the spot
res.score = o.score;
res.method = o.method;
res.edges = edgesLog;    % 'edges': per axis searched, the two edges and the middle (A2: px of sted2 spot motion)
res.edgesColumns = {'round', 'axis', 'plusX', 'plusY', 'minusX', 'minusY', 'middleX', 'middleY'};
res.startShape = mStart.shape;         res.finalShape = fin.shape;   % roundness x evenness x ring
res.counters = struct('start', [start1; start2], 'final', [m1.getPosition(); m2.getPosition()], ...
    'mirrors', {{m1.name, m2.name}});
res.lostMoves = nLost;
res.findSpot = found;     % [] when the spot was there from the start
res.log = log;
res.logColumns = {'eval', 'round', 'axis', 'step', 'cnt1x', 'cnt1y', 'cnt2x', 'cnt2y', 'spotX', 'spotY', ...
    'brightness', 'shape', 'score'};

scoreText = struct('both', sprintf('brightness x shape^%g', o.shapeWeight), 'shape', 'shape only (round x even x ring)', ...
    'brightness', 'brightness only');
if edges
    methodText = sprintf(['edges: each axis walked both ways until the spot %s (> %.0f%% below the best), ' ...
        'then to the middle; steps %d, halved each round, %d rounds'], edgeWhat(), 100 * o.edgeDrop, o.edgeStep, o.edgeRounds);
    for k = 1:size(edgesLog, 1)
        methodText = sprintf('%s\n   round %d, %s %s: edges %.1f px apart, middle %.1f px from where the axis started', ...
            methodText, edgesLog(k, 1), m2.name, axName(edgesLog(k, 2)), norm(edgesLog(k, 3:4) - edgesLog(k, 5:6)), ...
            norm(edgesLog(k, 7:8) - ifelse(k > 1, edgesLog(max(k - 1, 1), 7:8), [0 0])));
    end
else
    methodText = sprintf('max step %d (moves of <= %d); maximised: %s', o.maxStep, o.chunk, scoreText.(o.score));
end
txt = sprintf(['\n==== alignment  %s ====\n' ...
    'target (%.1f, %.1f) px; %s centres, %s walks; %s\n' ...
    'start : spot %.1f px from the target, brightness %.4g /ms, round %.2f, even %.2f, ring %.2f (shape %.2f)\n' ...
    'final : spot %.2f px from the target, brightness %.4g /ms (x%.2f vs start, x%.2f vs after the first centring), round %.2f, even %.2f, ring %.2f (shape %.2f)\n' ...
    'counters: %s %s -> %s,  %s %s -> %s\n' ...
    '%d sted2 positions tried; stopped: %s\n'], ...
    datestr(now, 'yyyy-mm-dd HH:MM:SS'), target, m1.name, m2.name, methodText, ...
    norm(mStart.c - target), mStart.bright, mStart.round, mStart.sym, mStart.ring, mStart.shape, norm(fin.c - target), fin.bright, res.gain, ...
    res.gainVsCentred, fin.round, fin.sym, fin.ring, fin.shape, ...
    m1.name, mat2str(start1), mat2str(m1.getPosition()), m2.name, mat2str(start2), mat2str(m2.getPosition()), ...
    nEval, stopReason);
fprintf('%s', txt);
if ~isempty(live)
    live.done(sprintf('done: %s. Spot %.1f px from the target, brightness x%.2f.', stopReason, ...
        norm(fin.c - target), res.gain));
end
if ~isempty(o.outDir)
    outDir = fullfile(o.outDir, ['align_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(outDir);
    settings = rmfield(o, 'camera'); %#ok<NASGU>
    save(fullfile(outDir, 'align.mat'), 'res', 'settings');
    fid = fopen(fullfile(outDir, 'summary.txt'), 'w');
    if fid >= 0, fprintf(fid, '%s', txt); fclose(fid); end
    if o.plot
        f = plotLog(res);
        exportgraphics(f, fullfile(outDir, 'align.png'));
        if ~isempty(live) && live.isOpen(), live.snapshot(fullfile(outDir, 'camera_final.png')); end
    end
    fprintf('Saved to %s\n', outDir);
elseif o.plot
    plotLog(res);
end

    % =================================================================
    function walkAxis(ax, S)
        % Hill-climb sted2 on one axis; sted1 re-centres after every move.
        dirn = 1;
        reversed = false;
        while S >= o.minStep && ~stopNow
            if ~isempty(userStop()), return; end
            if nEval >= o.maxEvals
                stopNow = true; stopReason = sprintf('maxEvals = %d reached', o.maxEvals); return
            end
            p = m2.getPosition();
            if abs(p(ax) + dirn * S - start2(ax)) > o.maxTravel
                if reversed, return; end
                dirn = -dirn; reversed = true; S = floor(S / 2);
                continue
            end
            [st, mm] = trialMove(ax, dirn * S, sprintf('round %d: %s %s %+d', round_, m2.name, axName(ax), dirn * S));
            if strcmp(st, 'stop'), return; end
            if strcmp(st, 'lost')
                fprintf('      (turning around with half the step)\n');
                dirn = -dirn; reversed = true; S = floor(S / 2);
                continue
            end
            mm.score = score(mm);
            addLog(round_, ax, dirn * S, mm);
            better = mm.score > cur.score * (1 + tolRel);
            fprintf('      -> brightness %.4g /ms (x%.3f), round %.2f, even %.2f, ring %.2f (shape %.2f): %s\n', ...
                mm.bright, mm.bright / first.bright, mm.round, mm.sym, mm.ring, mm.shape, ifelse(better, 'better', 'worse'));
            if mm.score > best.score
                best = struct('score', mm.score, 'cnt1', m1.getPosition(), 'cnt2', m2.getPosition(), 'A2', A2, 'eval', nEval);
            end
            if better
                if ~reversed, S = min(round(S * 1.5), o.maxStep); end
            else
                dirn = -dirn; reversed = true; S = floor(S / 2);
            end
            cur = mm;
        end
    end

    function [st, mm, stepPx] = trialMove(ax, n, label)
        % One sted2 move of n steps on axis ax, then sted1 re-centres and the
        % spot is measured. st: 'ok'; 'lost' = the move lost the spot and
        % both mirrors were put back; 'stop' = STOP pressed, or the spot
        % could not be restored (stopNow / beamLost set). stepPx: what the
        % sted2 move did to the spot on the camera ([NaN NaN] if not seen).
        unit = [0 0]; unit(ax) = 1;
        mm = []; stepPx = [NaN NaN];
        setLabel(label);
        cPre = cur.c;                      % spot before the move (centred)
        cnt1Pre = m1.getPosition();
        moveChunked(m2, n * unit);         % over `chunk` steps: several moves of `chunk`
        pause(o.settle_s);
        mid = measure();                   % where sted2 alone put the spot (sted1 not moved yet)
        nEval = nEval + 1;
        pieces = '';
        if abs(n) > o.chunk, pieces = sprintf(' (%d moves of <= %d)', ceil(abs(n) / o.chunk), o.chunk); end
        if mid.ok
            stepPx = mid.c - cPre;
            fprintf('   %s %s %+d%s: spot moved (%+.1f, %+.1f) px\n', m2.name, axName(ax), n, pieces, stepPx);
        else
            fprintf('   %s %s %+d%s: spot not usable (%s)\n', m2.name, axName(ax), n, pieces, mid.msg);
        end
        st = 'stop';
        if strcmp(userStop(), 'now'), return; end
        okc = mid.ok;
        if okc
            A2 = A2 + stepPx;              % sted2's real move, as seen on the camera
            okc = centre();
            if strcmp(userStop(), 'now'), return; end          % STOP: stay exactly here
            mm = measure();
            okc = okc && mm.ok;
        end
        if okc, st = 'ok'; return; end
        why = ifelse(mid.ok, stopReason, mid.msg);
        fprintf('      -> lost the spot (%s): putting both mirrors back\n', why);
        setLabel(sprintf('spot lost: undoing %s %s %+d', m2.name, axName(ax), n));
        addLog(round_, ax, n, struct('c', [NaN NaN], 'bright', NaN, 'shape', NaN, 'score', NaN));  % lost: NaN
        cMid = [];
        if mid.ok, cMid = mid.c; end
        if ~restoreBefore(ax, n, cPre, cMid, cnt1Pre)
            beamLost = true;
            if ~strcmp(userStop(), 'now')
                stopNow = true;
                stopReason = ['spot lost and could not be restored: ' stopReason];
            end
            return
        end
        if mid.ok, A2 = A2 - stepPx; end   % sted2 is back where it was
        stopReason = '';
        nLost = nLost + 1;
        st = 'lost';
    end

    % ------------- 'edges': the way it is done by hand -------------
    function edgeSearch()
        % For each sted2 axis: walk one way until the spot starts to fade
        % or lose its symmetry, then the other way, then go to the middle
        % between the two edges. Rounds with half the step.
        fprintf(['\nSTEP 2 - edges: %s walks each axis one way until the spot %s (more than %.0f%% below ' ...
            'the best on that axis), then the other way, then goes to the middle; %s re-centres after every move\n'], ...
            m2.name, edgeWhat(), 100 * o.edgeDrop, m1.name);
        for r = 1:o.edgeRounds
            round_ = r;
            S = max(o.minStep, round(o.edgeStep / 2^(r - 1)));
            fprintf('\nround %d: steps of %d\n', r, S);
            for ax = 1:2
                edgeAxis(ax, S);
                if stopNow || ~isempty(userStop()), return; end
            end
        end
        stopReason = sprintf('%d edge rounds done', o.edgeRounds);
    end

    function s = edgeWhat()
        switch o.score
            case 'shape',      s = 'loses its symmetry';
            case 'brightness', s = 'fades';
            otherwise,         s = 'fades or loses its symmetry';
        end
    end

    function edgeAxis(ax, S)
        a0 = A2;                                   % where this axis starts
        cnt0 = m2.getPosition();
        cur.score = score(cur);
        % points along this axis, ordered from the - end to the + end:
        % [A2x A2y brightness shape score]
        seq = [A2, cur.bright, cur.shape, cur.score];
        how = {'', ''};                            % how the + / - end was reached: edge, lost, limit
        px = {[NaN NaN], [NaN NaN]};               % the last move's spot shift at that end
        [seq, how{1}, px{1}, ok] = walkSide(ax, S, +1, cnt0, seq);
        if ~ok, return; end
        i1 = plateauRun(seq);
        if i1 == 1
            % the good part reaches where the axis started: walk the other way too
            if norm(A2 - a0) > o.centreTol_px
                fprintf('   %s back to where this axis started (%.1f px of spot motion)\n', m2.name, norm(A2 - a0));
                setLabel(sprintf('edges: %s back to the start of its %s axis', m2.name, axName(ax)));
                if ~goToA2(a0, pieceOf(px), axName(ax))
                    stopNow = true;
                    stopReason = sprintf('%s could not walk back to the start of its %s axis', m2.name, axName(ax));
                    return
                end
                cur = measure();
            end
            [seq, how{2}, px{2}, ok] = walkSide(ax, S, -1, cnt0, seq);
            if ~ok, return; end
        else
            fprintf('   (the walk started on a slope: it already crossed the edge on the other side)\n');
        end
        [i1, i2] = plateauRun(seq);
        eMinus = endPoint(seq, i1, -1, how{2}, px{2});
        ePlus = endPoint(seq, i2, +1, how{1}, px{1});
        midA2 = (eMinus + ePlus) / 2;
        edgesLog(end + 1, :) = [round_, ax, ePlus, eMinus, midA2];
        fprintf('   %s %s: edges %.1f px apart (spot motion on the camera) -> to the middle, %.1f px from where this axis started\n', ...
            m2.name, axName(ax), norm(ePlus - eMinus), norm(midA2 - a0));
        setLabel(sprintf('edges: %s to the middle of its %s axis', m2.name, axName(ax)));
        if norm(midA2 - A2) > o.centreTol_px && ~goToA2(midA2, pieceOf(px), axName(ax))
            stopNow = true;
            stopReason = sprintf('%s could not walk to the middle of its %s axis', m2.name, axName(ax));
            return
        end
        cur = measure();
        cur.score = score(cur);
        best = struct('score', cur.score, 'cnt1', m1.getPosition(), 'cnt2', m2.getPosition(), 'A2', A2, 'eval', nEval);
        fprintf('      -> at the middle: brightness %.4g /ms (x%.3f), round %.2f, even %.2f, ring %.2f (shape %.2f)\n', ...
            cur.bright, cur.bright / first.bright, cur.round, cur.sym, cur.ring, cur.shape);
    end

    function [seq, how, lastPx, ok] = walkSide(ax, S, side, cnt0, seq)
        % sted2 axis ax one way (side +1 / -1) in steps of S until the spot
        % fades / loses its symmetry (an edge), is lost, or edgeMaxSteps
        ok = false; how = ''; lastPx = [NaN NaN];
        fprintf('   %s %s: walking %s until the spot %s\n', m2.name, axName(ax), ifelse(side > 0, '+', '-'), edgeWhat());
        while true
            if ~isempty(userStop()), return; end
            if nEval >= o.maxEvals
                stopNow = true; stopReason = sprintf('maxEvals = %d reached', o.maxEvals); return
            end
            p = m2.getPosition();
            if side * (p(ax) - cnt0(ax)) + S > o.edgeMaxSteps || abs(p(ax) + side * S - start2(ax)) > o.maxTravel
                how = 'limit';
                fprintf('      -> no edge within %d steps of where this axis started: the farthest point counts as the edge\n', ...
                    o.edgeMaxSteps);
                ok = true; return
            end
            [st, mm, stepPx] = trialMove(ax, side * S, ...
                sprintf('edges, round %d: %s %s %+d', round_, m2.name, axName(ax), side * S));
            if strcmp(st, 'stop'), return; end
            if all(isfinite(stepPx)), lastPx = stepPx; end
            if strcmp(st, 'lost')
                how = 'lost';
                fprintf('      -> EDGE: the spot was lost there (the edge counts as half a step beyond the last good point)\n');
                ok = true; return
            end
            mm.score = score(mm);
            addLog(round_, ax, side * S, mm);
            pt = [A2, mm.bright, mm.shape, mm.score];
            if side > 0, seq(end + 1, :) = pt; else, seq = [pt; seq]; end %#ok<AGROW>
            cur = mm;
            [thr, ref, cols, critName] = thresholds(seq);
            low = find(pt(cols) < thr);
            why = '';
            for c = low
                why = sprintf('%s%s %.0f%% below the best on this axis; ', why, critName{c}, 100 * (1 - pt(cols(c)) / ref(c)));
            end
            fprintf('      -> brightness %.4g /ms (x%.3f), round %.2f, even %.2f, ring %.2f (shape %.2f)%s\n', ...
                mm.bright, mm.bright / first.bright, mm.round, mm.sym, mm.ring, mm.shape, ...
                ifelse(isempty(low), '', ['   EDGE: ' why(1:end - 2)]));
            if ~isempty(low), how = 'edge'; ok = true; return; end
        end
    end

    function [thr, ref, cols, names] = thresholds(seq)
        % a point is good while brightness and/or shape (as 'score' says)
        % stay within edgeDrop (or 3x their noise, if bigger) of the best on this axis
        cols = []; names = {}; drops = [];
        if ~strcmp(o.score, 'shape')
            cols(end + 1) = 3; names{end + 1} = 'brightness'; drops(end + 1) = max(o.edgeDrop, 3 * noiseB);
        end
        if ~strcmp(o.score, 'brightness')
            cols(end + 1) = 4; names{end + 1} = 'shape'; drops(end + 1) = max(o.edgeDrop, 3 * noiseS);
        end
        drops = min(drops, 0.3);
        ref = max(seq(:, cols), [], 1);
        thr = (1 - drops) .* ref;
    end

    function [i1, i2] = plateauRun(seq)
        % the run of good points around the best one (first and last index in seq)
        [thr, ~, cols] = thresholds(seq);
        good = all(seq(:, cols) >= thr, 2);
        s = seq(:, 5);
        if any(good), s(~good) = -inf; end
        [~, ib] = max(s);
        i1 = ib; while i1 > 1 && good(i1 - 1), i1 = i1 - 1; end
        i2 = ib; while i2 < size(seq, 1) && good(i2 + 1), i2 = i2 + 1; end
    end

    function e = endPoint(seq, i, side, how, lastPx)
        % The edge at one end of the good run: between its last good point
        % and the next (bad) one, where the value crosses the threshold.
        % Without a bad neighbour: half a step beyond (spot lost there) or
        % the point itself (edgeMaxSteps reached).
        j = i + side;
        if j >= 1 && j <= size(seq, 1)
            [thr, ~, cols] = thresholds(seq);
            G = seq(i, :); B = seq(j, :);
            fr = 1;
            for c = 1:numel(cols)
                vg = G(cols(c)); vb = B(cols(c));
                if vb < thr(c) && vg > vb, fr = min(fr, (vg - thr(c)) / (vg - vb)); end
            end
            e = G(1:2) + min(max(fr, 0), 1) * (B(1:2) - G(1:2));
        elseif strcmp(how, 'lost') && all(isfinite(lastPx))
            e = seq(i, 1:2) + 0.5 * lastPx;
        else
            e = seq(i, 1:2);
        end
    end

    function ok = restoreBefore(ax, n, cPre, cMid, cnt1Pre)
        % Put both mirrors back where they were before a sted2 move of n
        % steps on axis ax, using the camera (not the step counters):
        %   1. if sted1 had started re-centring: sted1 back until the spot
        %      is where the sted2 move left it (cMid)
        %   2. sted2 back until the spot is where it was before (cPre)
        ok = false;
        unit2 = [0 0]; unit2(ax) = 1;
        if ~isempty(cMid)
            v1 = m1.getPosition() - cnt1Pre;                  % what re-centring did to sted1
            mm = measure();
            if ~mm.ok                                         % first roughly, by counter
                fprintf('      %s back by counter: %s steps\n', m1.name, mat2str(-v1));
                movePieces(m1, -v1);
                mm = searchSpot(m1, v1);
            end
            if ~mm.ok, return; end
            r1 = steerMirrorToSpot(m1, cMid, steerOpts('xy', model1));
            model1 = r1.model;
            sayMove(m1, r1, 'back to where the sted2 move left the spot');
            if r1.finalDist_px > max(1, 2 * o.centreTol_px), return; end
        end
        v2 = n * unit2;
        fprintf('      %s back by counter: %s steps\n', m2.name, mat2str(-v2));
        movePieces(m2, -v2);                                  % roughly back by counter ...
        mm = searchSpot(m2, v2);
        if ~mm.ok, return; end
        r2 = steerMirrorToSpot(m2, cPre, steerOpts(axName(ax), model2));   % ... then exactly, with the camera
        model2 = r2.model;
        sayMove(m2, r2, 'spot back to where it was before the move');
        ok = r2.finalDist_px <= max(1, 2 * o.centreTol_px);
    end

    function ok = goToBest()
        ok = goToA2(best.A2, ifelse(edges, edgePiece, 40), 'xy');
    end

    function p = pieceOf(px)
        % 'edges': walk back in pieces no bigger than one search step, so a
        % piece never pushes the beam further off the aperture than a step
        % of the search did (sted2 alone, before sted1 re-centres, moves the
        % beam off it the same way the walk did)
        n = cellfun(@(v) norm(v), px);
        n = n(isfinite(n) & n > 0);
        p = 10;
        if ~isempty(n), p = max(2, max(n)); end
        edgePiece = p;
    end

    function ok = goToA2(tA2, maxPiece, axes_)
        % Walk sted2 to the point tA2 (the sum of its moves, as spot shifts
        % on the camera), in pieces (<= maxPiece px of spot motion each).
        % Each piece is a walk step done in reverse: sted1 first moves the
        % spot the opposite way, then sted2 brings it back to the centre.
        % sted1 sits further upstream, so moving it first takes the beam
        % (at the iris) the way the whole piece goes, a bit further: going
        % back towards a good point from an edge it never goes further
        % out. (sted2 first would push it further out first - the way the
        % walk went - and lose it at an edge.)
        ok = true;
        for it = 1:60
            d = tA2 - A2;
            if norm(d) <= o.centreTol_px, return; end
            if strcmp(userStop(), 'now'), ok = false; return; end
            piece = d;
            if norm(piece) > maxPiece, piece = piece * maxPiece / norm(piece); end
            here = measure();
            if ~here.ok, ok = false; return; end
            r1 = steerMirrorToSpot(m1, here.c - piece, steerOpts('xy', model1));
            model1 = r1.model;
            sayMove(m1, r1, sprintf('a piece of the way back (%.0f px), first', norm(piece)));
            if norm(r1.finalSpot - (here.c - piece)) > 2, ok = false; return; end
            r = steerMirrorToSpot(m2, here.c, steerOpts(axes_, model2));
            model2 = r.model;
            sayMove(m2, r, 'spot back to the centre');
            A2 = A2 + (r.finalSpot - r1.finalSpot);
            if norm(r.finalSpot - here.c) > 2, ok = false; return; end
            if ~centre(), ok = false; return; end
        end
        ok = norm(tA2 - A2) <= 2;
    end

    function s = steerOpts(axes_, model)
        s = struct('axes', axes_, 'camera', cam, 'tol_px', o.centreTol_px, 'maxStep', o.maxStep, ...
            'maxNetSteps', o.maxTravel, 'model', model, 'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', ...
            'plot', false, 'verbose', false, 'live', false, 'stopFcn', @() strcmp(userStop(), 'now'), 'chunk', o.chunk);
    end

    function mm = searchSpot(m, v)
        % After a rough undo (by counter) of a move v, the spot may still
        % be blocked because + and - steps differ: try a bit further back,
        % then a bit the other way (25% and 50% of v each side).
        mm = measure();
        if mm.ok, return; end
        for t = [-0.25 -0.25 0.75 0.25]                       % -> -25%, -50%, +25%, +50% of v
            movePieces(m, round(t * v));
            mm = measure();
            if mm.ok, return; end
        end
        movePieces(m, round(-0.5 * v));                       % back to the rough undo
    end

    function movePieces(m, d)
        moveChunked(m, d);
        pause(o.settle_s);
    end

    function sayMove(m, r, what)
        % one line per camera-guided move of a mirror: what it was for, steps, result
        d = r.endCounter - r.startCounter;
        tgt = 'its target';
        if strcmp(what, 'centring'), tgt = 'the centre'; end
        why = '';
        if ~(r.finalDist_px <= max(1, 2 * o.centreTol_px)), why = sprintf(' (%s)', r.reason); end
        fprintf('      %s %s: x %+d, y %+d steps (%d moves) -> spot %.2f px from %s%s\n', ...
            m.name, what, d, size(r.trace, 1), r.finalDist_px, tgt, why);
    end

    function moveChunked(m, d)
        % a move bigger than `chunk` steps is made as several moves of `chunk` steps + the rest
        while any(d ~= 0)
            p = sign(d) .* min(abs(d), o.chunk);
            m.moveBy(p);
            d = d - p;
        end
    end

    function ok = centre()
        ret = steerMirrorToSpot(m1, target, struct('axes', 'xy', 'camera', cam, 'tol_px', o.centreTol_px, ...
            'maxStep', o.maxStep, 'maxNetSteps', o.maxTravel, 'model', model1, 'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', ...
            'plot', false, 'verbose', false, 'live', false, 'stopFcn', @() strcmp(userStop(), 'now'), 'chunk', o.chunk));
        model1 = ret.model;
        ok = ret.finalDist_px <= max(1, 2 * o.centreTol_px);
        sayMove(m1, ret, 'centring');
        if ~ok, stopReason = sprintf('centring with %s: %s', m1.name, ret.reason); end
        if any(abs(m1.getPosition() - start1) > o.maxTravel)
            ok = false;
            stopNow = true;
            stopReason = sprintf('%s moved more than maxTravel = %d steps from its start', m1.name, o.maxTravel);
        end
    end

    function mm = measure()
        % Spot, brightness per ms of exposure, shape. The exposure is
        % corrected first when the spot is near saturation or dim.
        [c, q] = cam.spotAuto(o.nAvg);
        sym = q.symmetry;
        if ~isfinite(sym), sym = 1; end
        ring = q.ringEven;                 % NaN: no light around the core to judge
        if ~isfinite(ring), ring = 1; end
        mm = struct('c', c, 'ok', q.ok, 'msg', q.msg, 'bright', q.total / q.exposure_ms, ...
            'round', q.roundness, 'sym', sym, 'ring', ring, ...
            'shape', max(q.roundness, 0) * max(sym, 0) * max(ring, 0), 'score', NaN);
    end

    function s = score(mm)
        switch o.score
            case 'shape',      s = mm.shape;
            case 'brightness', s = mm.bright;
            otherwise,         s = mm.bright * mm.shape^o.shapeWeight;
        end
    end

    function addLog(r, ax, step, mm)
        log(end + 1, :) = [nEval, r, ax, step, m1.getPosition(), m2.getPosition(), mm.c, mm.bright, mm.shape, mm.score];
    end

    function setLabel(s)
        if ~isempty(live), live.label = s; end
    end

    function k = userStop()
        % '' (keep going), 'now' (STOP / Esc / window closed) or 'finish'
        k = '';
        if ~isempty(live), drawnow; k = live.stopRequested; end
    end
end

% =====================================================================
function f = plotLog(res)
L = res.log;
f = figure('Name', 'alignment', 'Color', 'w', 'Position', [100 100 1000 420]);
tl = tiledlayout(f, 1, 2, 'TileSpacing', 'compact');
a = nexttile(tl);
plot(a, L(:, 1), L(:, 11) / L(1, 11), 'k.-'); hold(a, 'on');
plot(a, L(:, 1), L(:, 12), 'b.-');
grid(a, 'on');
xlabel(a, 'sted2 position tried'); ylabel(a, 'relative to start / shape');
legend(a, {'brightness (x start)', 'shape (round x even x ring)'}, 'Location', 'best');
title(a, res.stopReason, 'Interpreter', 'none', 'FontWeight', 'normal');
a = nexttile(tl);
plot(a, L(:, 7) - L(1, 7), L(:, 8) - L(1, 8), '.-', 'Color', [0.5 0.5 0.5]); hold(a, 'on');
scatter(a, L(:, 7) - L(1, 7), L(:, 8) - L(1, 8), 30, L(:, 11) / L(1, 11), 'filled');
[~, ib] = max(L(:, 13));
plot(a, L(ib, 7) - L(1, 7), L(ib, 8) - L(1, 8), 'rp', 'MarkerSize', 16, 'MarkerFaceColor', 'r');
lost = isnan(L(:, 11));                                % moves that blocked the beam (undone)
plot(a, L(lost, 7) - L(1, 7), L(lost, 8) - L(1, 8), 'kx', 'MarkerSize', 10, 'LineWidth', 1.5);
colorbar(a); grid(a, 'on'); axis(a, 'equal');
xlabel(a, 'sted2 x steps from start'); ylabel(a, 'sted2 y steps from start');
title(a, 'sted2 positions (colour = brightness, star = best)', 'FontWeight', 'normal');
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function o = defaults(opts)
o = struct('centreMirror', 'sted1', 'walkMirror', 'sted2', 'target', [], 'maxStep', 5000, ...
    'startStep', 3000, 'minStep', 10, 'polishStep', 100, 'rounds', 6, 'minGain', 0.01, 'shapeWeight', 2, 'centreTol_px', 0.5, ...
    'maxTravel', 40000, 'maxEvals', 200, 'settle_s', 0.3, 'nAvg', 3, 'exposure_ms', 5.04, 'camera', [], ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'live', true, 'liveView', [], 'plot', true, ...
    'outDir', 'C:\lab\piezoMirrorCalibration', 'chunk', 1000, 'score', 'both', 'findSpot', true, ...
    'method', 'edges', 'edgeStep', 200, 'edgeRounds', 2, 'edgeDrop', 0.05, 'edgeMaxSteps', 6000);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('alignLaser:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
o.score = lower(char(o.score));
if ~any(strcmp(o.score, {'both', 'shape', 'brightness'}))
    error('alignLaser:opts', 'score must be ''both'', ''shape'' or ''brightness''.');
end
o.method = lower(char(o.method));
if ~any(strcmp(o.method, {'edges', 'climb'}))
    error('alignLaser:opts', 'method must be ''edges'' or ''climb''.');
end
if o.startStep > o.maxStep
    error('alignLaser:opts', 'startStep (%d) is larger than maxStep (%d).', o.startStep, o.maxStep);
end
end
