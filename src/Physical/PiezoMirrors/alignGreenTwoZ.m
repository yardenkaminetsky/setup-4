function res = alignGreenTwoZ(opts)
% alignGreenTwoZ - GREEN alignment on a gold bead with line scans at two
% heights, z0 and z0 + dz (the user, 22 Dec 2026; was z0 - dz and z0 + dz). Green code only:
% it moves only green1 and green2.
%
%   res = alignGreenTwoZ(struct('centre', [3324.93 734.28], 'z0', 4906.5));
%   res = alignGreenTwoZ(struct('centre', [3324.93 734.28], 'z0', 4906.5, 'dz', 1.0, 'axes', 'x'));
%
% Put the stage on the gold bead (centre [x y], z0 = its focus), the green
% laser on. FIRST an xy scan at z0 (xyHalf 1.5 um around centre, 31 x 31),
% then (focusFirst, OFF by default since 22 Dec) an xz scan through the bead (x +- xzHalf 3, z0 +- zHalf 3 um, xzPoints 25 on both axes):
% its brightest z is the new z0, an xy scan there, lines at z0 -/+ dz. No questions.
% finds the bead: its brightest spot (smoothed), refined by the centroid of
% the light above half its height within 0.5 um; the lines start there. No
% bead found (or more than maxShift from centre): scanned again; still not:
% the run stops. (xyFirst false: no xy scan, the lines start at centre.)
% Per round, for x and then y (axes 'xy'):
%   2. MATCH (green1, after the symmetry): an x line at z0 and one at z0 + dz. Each peak is
%      found with an asymmetric Gaussian (a different width on each side, so
%      a one-sided profile still gives its top). green1 moves until the +dz
%      peak is above the z0 peak: |peak(+dz) - peak(z0)| <= tol (0.05 um).
%   1. SYMMETRY (green2, FIRST in each pass - the user, 22 Dec): only x lines at z0 + dz. green2 moves until that
%      line is symmetric: |skew| <= symTol (0.01), skew = (wR - wL)/(wR + wL), measured at
%      symLevel (0.2) of the height: the TAILS (the user, 22 Dec; 0.5 = half height),
%      wL / wR measured on the POINTS (22 Dec): from the peak (the fit gives only
%      its position) to where the points drop below symLevel x the height, each side.
%   Steps 1-2 are repeated on x (passes) until a pass in which nothing
%   moved (both within tol), at most axisPasses (8); THEN the same for y.
%   Rounds (x until done, then y until done) repeat until a whole round
%   starts within tol and nothing moves ("aligned"), or maxRounds (4).
%   The lines follow the bead: an x line is centred on the last x peaks and
%   runs at the last y peak (the y lines update it), and the other way round.
% NO FIT on a line (no peak above the noise, peak outside the line): that
% line is scanned once more; still no fit: a question: click the
% peak on the graph yourself (the fit is then made around your click), or
% Stop. The same for the xy scan: click the bead in the picture. (askPeak
% false: it just stops.)
%
% HOW A MIRROR IS STEERED (closed loop, no step table needed): the value is
% measured, the mirror makes probeSteps (3) test steps of probeStep (500)
% the same way (+), a scan after each; if |value| got bigger after every one
% (only worse) it goes back to the start. It stops the test steps early when
% the value crosses 0 (already past the target). A straight line through the test
% scans gives the change per step; then moves of gain (80%) of the predicted way, minStep..maxStep
% (5..500) steps, a new measurement after every move (the rate is updated
% from each move: + and - steps differ). The rate is remembered for the next
% round. Stops at the tolerance, after maxMoves (15) moves, at maxTravel
% A mirror starts moving only when the value is outside tol, and once it
% moves it aims inside aimFrac (50%) of tol, so noise near the edge does not
% keep the rounds going.
% (5000) steps from the run's start on that mirror axis, when the bead is
% below dimKcps (100 kcps above background), or STOP. The lines follow the
% bead: every line is centred on the peaks seen last.
% The mirror axis for x lines is mirrorAxes(1) (1 = the json's x channel),
% for y lines mirrorAxes(2). The direction is measured, not assumed.
%
% Options (struct): centre [x y] (um; [] = the stage's), z0 (um; [] = the
%   stage's z), dz 1.5, tol 0.05 (um), symTol 0.01, matchMirror 'green1',
%   symMirror 'green2', mirrorAxes [1 2], axes 'xy' ('x', 'y', 'yx'),
%   maxRounds 4, axisPasses 8, xyFirst true, xyHalf 1.5 (um), xyPoints 31,
%   maxShift 1.5 (um, the bead found at most this far from centre), lineHalf 3.0 (um, a 6 um line), linePoints 121 (0.05 um apart), pixelTime 0.015,
%   fastScan false (slow scans), autoSave [] (= the GUI's box), probeStep 500, probeSteps 3,
%   symStep 200 (green2 test steps and biggest move), symProbeSteps 10 (green2 test steps before 'no clear change'), symStay false (true = once symmetric, green2 is not checked again on that axis),
%   minStep 5, maxStep 500, gain 0.8, maxMoves 15, maxTravel 5000,
%   askPeak true (no peak found: you click it), pickFcn [] (tests),
%   askMoves true (before EVERY mirror move a box shows the suggested
%   steps: OK moves them, or type your own signed number, 0 = done with this
%   part, Cancel = STOP; and before each part: Go / Skip / Stop), askFcn [] (tests),
%   mode 'sweep' (default; see sweep() for the EDGES): sweepStep 100 (midStep 50 when
%   |value| <= midZone 4 x tol, sweepFine 20 when <= fineZone 2 x tol), sweepMax 2000,
%   dirFile 'C:\lab\piezoMirrorCalibration\greenTwoZ_lastDirs.mat' (the side that
%   improved last, per mirror and axis, kept between runs; '' = not kept),
%   maxOneMove 400 (no mirror move bigger than this in one go: bigger ones in pieces),
%   crossStep 20, crossMax 5 (crossed 0 without a point within tol: back in steps of
%   100 / 50 / 20 as in the sweep, at most 5, until within tol), sweepFine 20 (also the steps CLOSER
%   after the move to the best point: at most fineMax 30, the other way after fineWorse 6 worse), sweepWorse 6, edgeMargin 0.5 um, bestRetries 8 (not within tol at the best
%   point: to the start and to it again, up to 8 times); mode 'estimate' = test steps + estimate (steer()),
%   dimKcps 100 (stop a part when the bead peak, above background, is below
%   100 kcps), dimFrac 0 (> 0: also stop below that fraction of the start), aimFrac 0.5, settle_s 0.2, live true, outDir
%   'C:\lab\piezoMirrorCalibration', json, stageName '', scanFcn [] (tests:
%   S = scanFcn(c, z, oo), oo.kind 'line', oo.dir 'x'|'y', oo.half, oo.n;
%   S.p counts, S.pos positions - as greenTwoZScan).
% STOP button (or closing the window): stops after the scan running now;
% the mirrors stay where they are.
% Saved in outDir\greenTwoZAlign_<time>: summary.txt, result.mat, window.png.
% See also greenTwoZScan (the same scans, no moves), alignGreenTilt.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('centre', [], 'z0', [], 'dz', 1.5, 'tol', 0.05, 'symTol', 0.01, 'symLevel', 0.2, 'matchMirror', 'green1', ...
    'symMirror', 'green2', 'mirrorAxes', [1 2], 'axes', 'xy', 'maxRounds', 4, 'axisPasses', 8, 'xyFirst', true, 'xyHalf', 1.5, 'xyPoints', 31, 'focusFirst', false, 'xzHalf', 3.0, 'xzPoints', 25, 'zHalf', 3.0, 'maxShift', 1.5, 'lineHalf', 3.0, ...
    'linePoints', 121, 'pixelTime', 0.015, 'fastScan', false, 'autoSave', [], 'probeStep', 500, 'probeSteps', 3, 'symStep', 200, 'symProbeSteps', 10, 'symStay', false, ...
    'maxProbe', 2000, 'minStep', 5, 'maxStep', 500, 'gain', 0.8, 'maxMoves', 15, 'maxTravel', 5000, ...
    'askPeak', true, 'pickFcn', [], 'askMoves', true, 'askFcn', [], 'mode', 'sweep', 'sweepStep', 100, 'midStep', 50, 'midZone', 4, 'sweepFine', 20, 'crossStep', 20, 'crossMax', 5, 'fineZone', 2, 'fineMax', 30, 'fineWorse', 6, 'sweepMax', 2000, 'sweepWorse', 6, 'bestRetries', 8, 'maxOneMove', 400, 'dirFile', 'C:\lab\piezoMirrorCalibration\greenTwoZ_lastDirs.mat', 'edgeMargin', 0.5, 'dimKcps', 100, 'dimFrac', 0, 'aimFrac', 0.5, 'settle_s', 0.2, 'live', true, 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'scanFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignGreenTwoZ:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
grp = {o.matchMirror, o.symMirror};
if ~all(ismember(lower(grp), {'green1', 'green2'}))
    error('alignGreenTwoZ:opts', 'Only the green mirrors (green1, green2) can be used here.');
end
if ~all(ismember(o.axes, 'xy')) || isempty(o.axes), error('alignGreenTwoZ:opts', 'axes must be ''x'', ''y'', ''xy'' or ''yx''.'); end
if ~(o.dz > 0), error('alignGreenTwoZ:opts', 'dz must be more than 0 um.'); end
if o.linePoints < 15, error('alignGreenTwoZ:opts', 'linePoints must be at least 15.'); end

% ---------------- the mirrors ----------------
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, {'green1', 'green2'});
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    if ~all(ismember(lower(grp), lower(have)))
        want = unique([have(:)', {'green1', 'green2'}], 'stable');
        fprintf('The open mirror connection has %s: reconnecting with %s (nothing moves)\n', ...
            strjoin(have, ', '), strjoin(want, ', '));
        PiezoMirrors.close();
        PiezoMirrors.init(o.json, want);
    end
end
mir = struct('match', PiezoMirrors.get(o.matchMirror), 'sym', PiezoMirrors.get(o.symMirror));
start = struct('match', mir.match.getPosition(), 'sym', mir.sym.getPosition());

% ---------------- the scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('alignGreenTwoZ:scanner', 'No stage scanner: start the lab setup (the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if (isempty(stageName) || (isnumeric(stageName) && isnan(stageName))) && ~isempty(getObjByName(ClassMCS2.NAME))
        stageName = ClassMCS2.NAME;
    end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('alignGreenTwoZ:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.z0), o.z0 = stage.Pos('z'); end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if isempty(o.centre) || numel(o.centre) ~= 2, error('alignGreenTwoZ:centre', 'Give centre = [x y] (um).'); end
if isempty(o.z0), error('alignGreenTwoZ:z0', 'Give z0 (um): the bead''s focus.'); end
c = double(o.centre(:)');
lastTyped = [];                  % the number you typed last in the move box
zs = o.z0 + [0 1] * o.dz;

% ---------------- state ----------------
stopped = false; lostMsg = ''; t0 = datetime('now');
rates = containers.Map();      % 'match_x' etc. -> value change per step
sweepDir = containers.Map();   % 'sym_x' etc. -> the side (+1/-1) that improved in the last sweep
% the last directions are kept between runs in dirFile (the user, 22 Dec)
if ~isempty(o.dirFile) && exist(o.dirFile, 'file')
    try
        Ld = load(o.dirFile, 'dirs'); kk = fieldnames(Ld.dirs);
        for iD = 1:numel(kk), sweepDir(kk{iD}) = Ld.dirs.(kk{iD}); end
        fprintf('alignGreenTwoZ: last sweep directions (%s): %s\n', o.dirFile, ...
            strjoin(cellfun(@(q) sprintf('%s %+d', q, sweepDir(q)), kk(:)', 'UniformOutput', false), ', '));
    catch
    end
end
amp0 = containers.Map();       % the bead's height at the start, per line kind
hist = struct('n', {}, 'round', {}, 'axis', {}, 'step', {}, 'mirror', {}, 'counter', {}, 'value', {}, 'note', {});
steps = struct('round', {}, 'pass', {}, 'axis', {}, 'step', {}, 'mirror', {}, 'v0', {}, 'v1', {}, 'moves', {}, 'moved', {}, ...
    'reached', {}, 'why', {});
inSweep = false; xzScan = [];
nScans = 0; last = struct('x', [], 'y', []); beadXY = [NaN NaN];
V = makeWindow();
banner(sprintf('Start: bead (%.3f, %.3f), z0 %.3f, dz %.2f um; %s %s, %s %s', c, o.z0, o.dz, ...
    o.matchMirror, mat2str(start.match), o.symMirror, mat2str(start.sym)));
fprintf('alignGreenTwoZ: start counters %s %s, %s %s (to go back: PiezoMirrors.get(''%s'').moveTo(%s))\n', ...
    o.matchMirror, mat2str(start.match), o.symMirror, mat2str(start.sym), o.matchMirror, mat2str(start.match));

% ---------------- the xy scan: where is the bead ----------------
if o.xyFirst
    findBead(o.centre);
    % then an xz scan through the bead: the brightest z is the new z0, an xy
    % scan there, lines at z0 and z0 + dz (the user, 22 Dec: no questions here)
    if o.focusFirst && ~stopped
        findFocus();
        if ~stopped, findBead(c); end
    end
end

% ---------------- the rounds ----------------
stopReason = sprintf('maxRounds (%d) reached', o.maxRounds);
aligned = false; iRound = 0; iPass = 0;
while iRound < o.maxRounds && ~stopped
    iRound = iRound + 1;
    movedRound = 0;
    if o.live && isgraphics(V.fig)            % a new round: clear the last round's line graphs
        clearAx(V.hm); clearAx(V.hs);
        for axC = 'xy', clearAx(V.ax.(axC)); legend(V.ax.(axC), 'off'); title(V.ax.(axC), sprintf('%s lines, round %d', axC, iRound), 'FontSize', 9); end
    end
    for ax = o.axes
        % this axis again and again until a pass in which nothing moved
        axisDone = false;
        symDone = false;                 % symStay: once symmetric, green2 stays there
        for iPass = 1:o.axisPasses
            if stopped, break; end
            movedPass = 0;
            if ~symDone && askNext(ax, 'symmetry', mir.sym.name)
                r = part('sym', ax, @() symValue(ax), o.symTol, 'symmetry');     % 1. green2: +dz symmetric
                movedPass = movedPass + r.moved;
                symDone = o.symStay && r.reached;
                if symDone, fprintf('  %s symmetric: green2 stays here (symStay)\n', ax); end
            end
            if stopped, break; end
            if askNext(ax, 'match', mir.match.name)
                r = part('match', ax, @() matchValue(ax), o.tol, 'match');        % 2. green1: peaks
                movedPass = movedPass + r.moved;
            end
            movedRound = movedRound + movedPass;
            if stopped, break; end
            if movedPass == 0, axisDone = true; break; end
        end
        if stopped, break; end
        if axisDone
            fprintf('  round %d: %s within tol (pass %d)\n', iRound, ax, iPass);
        else
            fprintf('  round %d: %s NOT within tol after %d passes (axisPasses): on to the next\n', iRound, ax, o.axisPasses);
        end
    end
    if stopped, break; end
    if movedRound == 0
        aligned = true;
        stopReason = sprintf('aligned: round %d started within tol on every axis, nothing moved', iRound);
        break;
    end
end
if stopped
    if ~isempty(lostMsg), stopReason = lostMsg; else, stopReason = 'STOP'; end
end

% ---------------- the result ----------------
endPos = struct('match', mir.match.getPosition(), 'sym', mir.sym.getPosition());
txt = summaryLines();
res = struct('ok', aligned, 'stopped', stopped, 'stopReason', stopReason, 'rounds', iRound, 'steps', steps, ...
    'history', hist, 'bead', beadXY, 'xz', xzScan, 'centre', c, 'z', zs, 'start', start, 'end', endPos, 'summary', {txt}, 'opts', o, 'outDir', '');
fprintf('alignGreenTwoZ: %s\n%s\n', stopReason, strjoin(txt, newline));
if o.live && isgraphics(V.fig)
    set(V.banner, 'BackgroundColor', ifelse(aligned, [0.85 1 0.85], [1 0.88 0.75]));
end
banner(sprintf('DONE: %s', stopReason));
if ~isempty(o.outDir)
    res.outDir = saveAll(fullfile(o.outDir, ['greenTwoZAlign_' stamp('yyyyMMdd_HHmmss')]));
end

% ====================================================================
    function r = part(which, ax, valueFcn, tol, label)
        if strcmpi(o.mode, 'sweep'), r = sweep(which, ax, valueFcn, tol, label);
        else, r = steer(which, ax, valueFcn, tol, label); end
    end

    function r = sweep(which, ax, valueFcn, tol, label)
        % SWEEP (the user, 22 Dec): steps of sweepStep (50) to the + side, a scan
        % after each, until an EDGE; back to the start; the same to the - side;
        % then to the scanned point with the smallest |value|.
        % EDGES: past the best (|value| worse than that side's best sweepWorse (6)
        % points in a row), too dim (peak below dimKcps), bead lost (no peak
        % twice), peak within edgeMargin (0.5 um) of a line end, sweepMax (2000)
        % steps from the start (or maxTravel from the run's start).
        mAx = o.mirrorAxes(1 + (ax == 'y'));
        mName = mir.(which).name;
        r = struct('round', iRound, 'pass', iPass, 'axis', ax, 'step', label, 'mirror', mName, 'v0', NaN, 'v1', NaN, ...
            'moves', 0, 'moved', 0, 'reached', false, 'why', '');
        [v, okv, msg] = valueFcn();
        record(which, ax, label, v, msg);
        r.v0 = v; r.v1 = v;
        if ~okv, r.why = ['no good fit: ' msg]; fin(); return; end
        if abs(v) <= tol, r.reached = true; r.why = 'within tol, nothing moved'; fin(); return; end
        inSweep = true; inTol = false;
        off = 0;                                  % steps from the start
        P = struct('off', 0, 'v', v, 'good', ~isDim());
        % edges{1} = the + side, edges{2} = the - side. The side that improved in
        % the last sweep of this mirror and axis goes FIRST (the user, 22 Dec)
        dKey = sprintf('%s_%s', which, ax); d0 = 1;
        if isKey(sweepDir, dKey), d0 = sweepDir(dKey); end
        edges = {'', ''}; sides = [d0 -d0]; sideNames = {'+', '-'};
        if d0 < 0, fprintf('  %s %s (%s): the - side first (it improved last time)\n', ax, label, mName); end
        for kS = 1:2
            sd = sides(kS); ie = 1 + (sd < 0);
            if stopped, break; end
            if off ~= 0                           % back to the start
                if ~move(which, mAx, -off), edges{ie} = 'travel limit going back'; break; end
                r.moves = r.moves + 1; r.moved = r.moved + abs(off); off = 0;
            end
            best = abs(P(1).v); nW = 0;
            while ~stopped
                % close to the tol boundaries (|value| <= fineZone x tol): smaller steps
                n = sd * stepFor(v, okv, tol, o.sweepFine);       % 100; 50 within midZone x tol; 20 within fineZone x tol
                if abs(off + n) > o.sweepMax, edges{ie} = sprintf('%d steps from the start (sweepMax)', o.sweepMax); break; end
                banner(sprintf('round %d, %s %s sweep, %s side: %s %+d (at %+d from the start)', iRound, ax, label, sideNames{ie}, mName, n, off));
                if ~move(which, mAx, n), edges{ie} = sprintf('maxTravel (%d from the run''s start)', o.maxTravel); break; end
                r.moves = r.moves + 1; r.moved = r.moved + abs(n); off = off + n;
                [v, okv, msg] = valueFcn(); record(which, ax, [label ' sweep'], v, msg);
                dimNow = okv && isDim();
                P(end + 1) = struct('off', off, 'v', v, 'good', okv && ~dimNow && isfinite(v)); %#ok<AGROW>
                if stopped, break; end
                if ~okv, edges{ie} = ['bead lost: no peak twice (' strtrim(msg) ')']; break; end
                if dimNow, edges{ie} = sprintf('too dim: bead peak below %g kcps', o.dimKcps); break; end
                if peakNearEnd(ax), edges{ie} = sprintf('peak within %.1f um of a line end', o.edgeMargin); break; end
                if abs(v) <= tol, inTol = true; edges{ie} = sprintf('within tol here (%+.3f): staying', v); break; end
                vPrev = P(end - 1).v;
                if P(end - 1).good && vPrev ~= 0 && sign(v) ~= sign(vPrev)
                    % crossed 0 between the last two points but not within tol:
                    % back in small steps (crossStep 20) until within tol (the user, 22 Dec)
                    vFar = v;
                    if crossBack(sd, vPrev), inTol = true; edges{ie} = sprintf('crossed 0, back: within tol (%+.3f): staying', v); end
                    if inTol || stopped, break; end
                    edges{ie} = sprintf('crossed 0 (%+.3f -> %+.3f), back (steps of %d, %d close): none within tol', vPrev, vFar, o.sweepStep, o.crossStep);
                    break;
                end
                if abs(v) < best, best = abs(v); nW = 0;
                else
                    nW = nW + 1;
                    if nW >= o.sweepWorse, edges{ie} = sprintf('past the best: %d points in a row worse', o.sweepWorse); break; end
                end
            end
            if stopped, break; end
            if inTol
                fprintf('  %s %s sweep (%s): within tol at %+d (%+.3f) - staying here\n', ax, label, mName, off, v);
                break;
            end
            fprintf('  %s %s sweep (%s), %s side: EDGE at %+d: %s\n', ax, label, mName, sideNames{ie}, off, edges{ie});
            if kS == 1
                a = askChoice(sprintf('%s %s sweep (%s): the %s side ended at %+d steps.\nEDGE: %s\n\nNow the %s side?', ...
                    ax, label, mName, sideNames{ie}, off, edges{ie}, sideNames{3 - ie}), {'Go other side', 'Skip other side', 'Stop'}, 'edge');
                if strcmp(a, 'Stop'), stopped = true; break; end
                if strcmp(a, 'Skip other side'), edges{3 - ie} = 'skipped (you)'; break; end
            end
        end
        inSweep = false;
        if stopped
            r.why = 'STOP'; r.v1 = v; fin(); return;
        end
        if inTol
            % a point within tol: stay there (the user, 22 Dec)
            if off ~= 0, sweepDir(dKey) = sign(off); saveDirs(); end
            r.reached = true;
            r.why = sprintf('sweep: within tol at %+d (%+.3f) - stayed there', off, v);
            fin(); return;
        end
        G = P([P.good]);
        if isempty(G), r.why = sprintf('no good point (edges: + %s, - %s)', edges{1}, edges{2}); fin(); return; end
        [~, ib] = min(abs([G.v]));
        bOff = G(ib).off; bV = G(ib).v;
        if bOff ~= 0, sweepDir(dKey) = sign(bOff); saveDirs(); end
        a = askChoice(sprintf(['%s %s sweep (%s):\nedges: + side: %s\n- side: %s\n\nBEST point: %+d steps from the start, ' ...
            'value %+.3f (aim 0 +- %.3f).\nNow at %+d. Go there (back to the start, then to the best)?'], ...
            ax, label, mName, edges{1}, edges{2}, bOff, bV, tol, off), {'Go to best', 'Stay here', 'Stop'}, 'best');
        if strcmp(a, 'Stop'), stopped = true; r.why = 'STOP'; fin(); return; end
        if strcmp(a, 'Go to best')
            % always back to the start first, then to the best (the same way the sweep went there)
            if off ~= 0 && move(which, mAx, -off), r.moves = r.moves + 1; r.moved = r.moved + abs(off); off = 0; end
            if bOff ~= off
                if move(which, mAx, bOff - off), r.moves = r.moves + 1; r.moved = r.moved + abs(bOff - off); off = bOff; end
            end
        end
        [v, okv, msg] = valueFcn(); record(which, ax, [label ' best'], v, msg);
        fineWalk();
        % not within tol at the best point: back to the start and to it again
        % (the mirror does not land on the same spot every time), up to bestRetries
        nTry = 0;
        while strcmp(a, 'Go to best') && ~stopped && ~(okv && abs(v) <= tol) && nTry < o.bestRetries
            nTry = nTry + 1;
            fprintf('  %s %s (%s): at the best point %+.3f, not within tol %.3f - to the start and to it again (%d of %d)\n', ...
                ax, label, mName, v, tol, nTry, o.bestRetries);
            banner(sprintf('round %d, %s %s: not within tol at the best point (%+.3f) - again (%d of %d)', iRound, ax, label, v, nTry, o.bestRetries));
            if off ~= 0 && move(which, mAx, -off), r.moves = r.moves + 1; r.moved = r.moved + abs(off); off = 0; end
            if bOff ~= off && move(which, mAx, bOff - off), r.moves = r.moves + 1; r.moved = r.moved + abs(bOff - off); off = bOff; end
            [v, okv, msg] = valueFcn(); record(which, ax, [label ' best again'], v, msg);
            fineWalk();
        end
        r.v1 = v;
        r.reached = okv && abs(v) <= tol;
        r.why = sprintf('sweep: best at %+d (%+.3f), now %+.3f%s; edges + %s / - %s', bOff, bV, v, ...
            ifelse(nTry > 0, sprintf(' after %d more tries', nTry), ''), edges{1}, edges{2});
        fin();

        function ok = crossBack(dir, vBefore)
            % crossed 0 going `dir` (from vBefore to v), not within tol: back in
            % steps of crossStep (20), at most crossMax (5), until within tol;
            % stops if it goes over 0 again (the user, 22 Dec)
            ok = false; vFar0 = v;
            fprintf('  %s %s (%s): crossed 0 (%+.3f -> %+.3f) - back (steps of %d, %d when close)\n', ax, label, mName, vBefore, vFar0, o.sweepStep, o.crossStep);
            for kB = 1:o.crossMax
                % far from 0: the normal sweep step; close (|value| <= fineZone x tol): crossStep (20)
                nb = -dir * stepFor(v, okv, tol, o.crossStep);
                banner(sprintf('round %d, %s %s: crossed 0 - back %s %+d (value %+.3f)', iRound, ax, label, mName, nb, v));
                if ~move(which, mAx, nb), break; end
                r.moves = r.moves + 1; r.moved = r.moved + abs(nb); off = off + nb;
                [v, okv, msg] = valueFcn(); record(which, ax, [label ' back over 0'], v, msg);
                dimB = okv && isDim();
                P(end + 1) = struct('off', off, 'v', v, 'good', okv && ~dimB && isfinite(v));
                if stopped || ~okv, break; end
                if abs(v) <= tol, ok = true; break; end
                if sign(v) ~= sign(vFar0), break; end              % over 0 again
            end
            fprintf('  %s %s (%s): back over 0: %+.3f%s\n', ax, label, mName, v, ifelse(ok, ' - within tol', ' - none within tol'));
        end

        function fineWalk()
            % at the best point but not within tol: CLOSER in steps of sweepFine
            % (20), the way the sweep's slope there says (|value| down); worse
            % fineWorse (6) times in a row: the other way once; at most fineMax (30)
            if ~strcmp(a, 'Go to best') || stopped || ~okv || abs(v) <= tol, return; end
            G2 = P([P.good] & abs([P.off] - bOff) <= 3 * o.sweepStep);
            sl = 0;
            if numel(G2) >= 2, pf = polyfit([G2.off], [G2.v], 1); sl = pf(1); end
            d = -sign(v) * sign(sl); if d == 0, d = 1; end
            bestA = abs(v); nW = 0; flipped = false; v0w = v; kW = 0;
            for kW = 1:o.fineMax
                if stopped, break; end
                n = d * o.sweepFine;
                banner(sprintf('round %d, %s %s: closer - %s %+d (value %+.3f, aim 0 +- %.3f)', iRound, ax, label, mName, n, v, tol));
                if ~move(which, mAx, n), break; end
                r.moves = r.moves + 1; r.moved = r.moved + abs(n); off = off + n;
                vPrevW = v;
                [v, okv, msg] = valueFcn(); record(which, ax, [label ' closer'], v, msg);
                if ~okv || abs(v) <= tol, break; end
                if vPrevW ~= 0 && sign(v) ~= sign(vPrevW)
                    crossBack(d, vPrevW);                      % over 0, not within tol: back in small steps
                    break;
                end
                if abs(v) < bestA, bestA = abs(v); nW = 0;
                else
                    nW = nW + 1;
                    if nW >= o.fineWorse
                        if flipped, break; end
                        d = -d; flipped = true; nW = 0;
                    end
                end
            end
            fprintf('  %s %s (%s): closer in steps of %d: %+.3f -> %+.3f (%d moves)%s\n', ax, label, mName, o.sweepFine, ...
                v0w, v, kW, ifelse(okv && abs(v) <= tol, ' - within tol', ''));
        end

        function fin()
            r.v1 = v;
            steps(end + 1) = r;
            fprintf('  round %d pass %d %s %s (%s): %+.3f -> %+.3f, %d moves, %d steps: %s\n', iRound, iPass, ax, label, ...
                mName, r.v0, r.v1, r.moves, r.moved, r.why);
        end
    end

    function n = stepFor(v, okv, tol, nFine)
        % the step size by how far the value is from 0 (the user, 22 Dec):
        % sweepStep (100); |value| <= midZone (4) x tol: midStep (50);
        % |value| <= fineZone (2) x tol: nFine (20)
        n = o.sweepStep;
        if okv && isfinite(v)
            if abs(v) <= o.fineZone * tol, n = nFine;
            elseif abs(v) <= o.midZone * tol, n = o.midStep; end
        end
    end

    function saveDirs()
        if isempty(o.dirFile), return; end
        dirs = struct(); kk = keys(sweepDir);
        for iD = 1:numel(kk), dirs.(kk{iD}) = sweepDir(kk{iD}); end
        try, save(o.dirFile, 'dirs'); catch e, warning('alignGreenTwoZ:dirs', 'Could not save the directions: %s', e.message); end
    end

    function tf = peakNearEnd(ax)
        tf = false;
        F = last.(ax);
        for i = 1:numel(F)
            if F(i).ok && ~isempty(F(i).pos)
                tf = tf || F(i).mu - F(i).pos(1) < o.edgeMargin || F(i).pos(end) - F(i).mu < o.edgeMargin;
            end
        end
    end

    function a = askChoice(q, choices, what)
        % a box with up to 3 buttons; askMoves false: the first. Tests: o.askFcn.
        a = choices{1};
        if ~o.askMoves || stopped, return; end
        if ~isempty(o.askFcn)
            b = o.askFcn(struct('axis', '', 'step', '', 'mirror', '', 'what', what, 'n', NaN, 'value', NaN, 'tol', NaN, 'q', q));
            if ischar(b), a = b; end
            return;
        end
        if ~(o.live && isgraphics(V.fig)), return; end
        banner(['waiting for you: ' strrep(q, newline, ' ')]);
        b = questdlg(q, 'alignGreenTwoZ', choices{:}, choices{1});
        if isempty(b), a = 'Stop'; else, a = b; end
    end

    function r = steer(which, ax, valueFcn, tol, label)
        % closed loop: move mirror `which` on the axis for lines along `ax`
        % until |value| <= tol
        mAx = o.mirrorAxes(1 + (ax == 'y'));
        key = sprintf('%s_%s', which, ax);
        mName = mir.(which).name;
        r = struct('round', iRound, 'pass', iPass, 'axis', ax, 'step', label, 'mirror', mName, 'v0', NaN, 'v1', NaN, ...
            'moves', 0, 'moved', 0, 'reached', false, 'why', '');
        [v, okv, msg] = valueFcn();
        record(which, ax, label, v, msg);
        r.v0 = v; r.v1 = v;
        if ~okv, r.why = ['no good fit: ' msg]; finish(); return; end
        if abs(v) <= tol, r.reached = true; r.why = 'within tol, nothing moved'; finish(); return; end
        % the rate: remembered, or probed
        if isKey(rates, key)
            rate = rates(key);
        else
            % probeSteps (3) steps of probeStep the same way (+), a scan after each;
            % |value| bigger after every one of them (only got worse): back to
            % the start. The change per step: a straight line through all of them.
            s = ifelse(strcmp(which, 'sym'), o.symStep, o.probeStep); tot = 0; vStart = v; tt = 0; vv = v; worse = true;
            nP = ifelse(strcmp(which, 'sym'), o.symProbeSteps, o.probeSteps);
            for kP = 1:nP
                if stopped, break; end
                banner(sprintf('round %d, %s %s: test step %d of %d: %s %+d steps (value %+.3f)', iRound, ax, label, ...
                    kP, nP, mName, s, v));
                s = askMove(ax, label, mName, sprintf('test step %d of %d', kP, nP), s, v, tol);
                if stopped, break; end
                if s == 0, r.why = 'you: done with this part'; finish(); return; end
                if ~move(which, mAx, s), r.why = 'travel limit while probing'; finish(); return; end
                r.moves = r.moves + 1; r.moved = r.moved + abs(s); tot = tot + s;
                vPrev = v;
                [v, okv, msg] = valueFcn(); record(which, ax, [label ' probe'], v, msg);
                if ~okv, r.why = ['no good fit while probing: ' msg]; finish(); return; end
                if isDim(), r.why = sprintf('the bead peak fell below %g kcps while probing (dimKcps)', o.dimKcps); finish(); return; end
                tt(end + 1) = tot; vv(end + 1) = v; %#ok<AGROW>
                worse = worse && abs(v) > abs(vPrev);
                if sign(v) ~= sign(vStart), worse = false; break; end      % (crossed 0: past the target, enough)
                % askMoves: two points with a clear change are enough - the
                % estimate (direction and amount) comes next, going back included
                if o.askMoves && abs(v - vStart) >= tol, worse = false; break; end
            end
            if stopped, r.why = 'STOP'; finish(); return; end
            pf = polyfit(tt, vv, 1); rate = pf(1);
            if abs(rate * tot) < tol
                r.why = sprintf('no clear change after %d test steps (%+.3f -> %+.3f)', tot, vStart, v); finish(); return;
            end
            fprintf('  %s %s %s: %d test steps of %+d: %+.3f -> %+.3f (%+.2g per step)%s\n', ax, label, mName, ...
                nP, s, vStart, v, rate, ifelse(worse, ' - only got worse: back to the start', ''));
            if worse
                banner(sprintf('round %d, %s %s: only got worse - %s back %+d steps', iRound, ax, label, mName, -tot));
                nb = askMove(ax, label, mName, 'only got worse: back to the start', -tot, v, tol);
                if stopped, r.why = 'STOP'; finish(); return; end
                if nb ~= 0
                    if ~move(which, mAx, nb), r.why = 'travel limit going back'; finish(); return; end
                    r.moves = r.moves + 1; r.moved = r.moved + abs(nb);
                end
                [v, okv, msg] = valueFcn(); record(which, ax, [label ' back'], v, msg);
                if ~okv, r.why = ['no good fit after going back: ' msg]; finish(); return; end
            end
            rates(key) = rate;
        end
        % the moves
        while ~stopped
            if abs(v) <= o.aimFrac * tol, r.reached = true; r.why = sprintf('reached %.0f%% of tol', 100 * o.aimFrac); break; end
            if r.moves >= o.maxMoves, r.why = sprintf('maxMoves (%d)', o.maxMoves); break; end
            if o.askMoves
                % the estimate to reach 0 (straight line through the points), not cut: you decide
                n = -v / rate;
                n = round(sign(n) * max(o.minStep, abs(n)));
                n = askMove(ax, label, mName, sprintf('ESTIMATE from the scans so far: %+.3g per step, so %+d steps to reach 0', rate, n), n, v, tol);
            else
                n = -o.gain * v / rate;
                n = sign(n) * min(ifelse(strcmp(which, 'sym'), o.symStep, o.maxStep), max(o.minStep, abs(n)));
                n = round(n);
            end
            if stopped, break; end
            if n == 0, r.why = 'you: done with this part'; break; end
            banner(sprintf('round %d, %s %s: %s %+d steps (value %+.3f, aim 0 +- %.3f)', iRound, ax, label, mName, n, v, tol));
            if ~move(which, mAx, n), r.why = sprintf('maxTravel (%d steps from the start)', o.maxTravel); break; end
            r.moves = r.moves + 1; r.moved = r.moved + abs(n);
            vOld = v;
            [v, okv, msg] = valueFcn(); record(which, ax, label, v, msg);
            if ~okv, r.why = ['no good fit: ' msg]; break; end
            if isDim(), r.why = sprintf('the bead peak is below %g kcps (dimKcps)', o.dimKcps); break; end
            if abs(v - vOld) >= 0.5 * tol
                newRate = (v - vOld) / n;
                if isfinite(newRate) && newRate ~= 0, rate = newRate; rates(key) = rate; end
            end
        end
        if stopped && isempty(r.why), r.why = 'STOP'; end
        r.v1 = v;
        finish();

        function finish()
            r.v1 = v;
            steps(end + 1) = r;
            fprintf('  round %d pass %d %s %s (%s): %+.3f -> %+.3f, %d moves, %d steps: %s\n', iRound, iPass, ax, label, ...
                mName, r.v0, r.v1, r.moves, r.moved, r.why);
        end
    end

    function ok = move(which, mAx, n)
        m = mir.(which);
        p = m.getPosition(); s0 = start.(which);
        if abs(p(mAx) + n - s0(mAx)) > o.maxTravel, ok = false; return; end
        % never more than maxOneMove (400) steps in one go (the user, 22 Dec):
        % a bigger move is made of pieces of at most 400, the same way
        left = n;
        while left ~= 0
            piece = sign(left) * min(abs(left), o.maxOneMove);
            d = [0 0]; d(mAx) = piece;
            m.moveBy(d);
            left = left - piece;
            if o.settle_s > 0, pause(o.settle_s); end
        end
        ok = true;
    end

    function [v, ok, msg] = matchValue(ax)
        % peak(+dz) - peak(z0) on lines along ax
        F = scanPair(ax, [1 2]);
        ok = F(1).ok && F(2).ok; msg = [F(1).msg ' ' F(2).msg];
        v = F(2).mu - F(1).mu;
        show(ax, F, sprintf('match: peak(+dz) - peak(z0) = %+.3f um', v));
    end

    function [v, ok, msg] = symValue(ax)
        F = scanPair(ax, 2);
        ok = F(2).ok; msg = F(2).msg;
        v = F(2).skew;
        if ok && ~isfinite(v), ok = false; msg = F(2).skewMsg; end
        show(ax, F, sprintf('symmetry at +dz (points, at %.0f%% height): %+.3f   (at 50%%: %+.3f)', 100 * o.symLevel, v, F(2).skew50));
    end

    function F = scanPair(ax, which)
        % lines along ax at the z's in `which` (1 = z0, 2 = z0 + dz), centred on
        % the last peaks; F(i) the fit (empty fits for the ones not scanned)
        F = repmat(emptyFit(), 1, 2);
        prev = last.(ax);
        for i = which
            if stopped, return; end
            cc = c;
            if ~isempty(prev) && isfinite(prev(i).mu), cc(1 + (ax == 'y')) = prev(i).mu; end
            S = scanLine(ax, cc, zs(i));
            F(i) = asymGauss(S.pos, S.p, o.symLevel);
            if ~F(i).ok && ~stopped
                % no fit: the same line once more
                fprintf('  %s line at z %.3f: no fit (%s) - scanning it again\n', ax, zs(i), F(i).msg);
                S = scanLine(ax, cc, zs(i));
                F(i) = asymGauss(S.pos, S.p, o.symLevel);
                if ~F(i).ok && inSweep
                    % sweeping: no click - an edge
                elseif ~F(i).ok
                    % still no fit: YOU click the peak (or stop)
                    why = F(i).msg;
                    pk = pickPeak('line', struct('ax', ax, 'z', zs(i), 'pos', S.pos, 'p', S.p, 'why', why));
                    if ~isempty(pk)
                        F(i) = fitAt(S.pos, S.p, pk, o.symLevel);
                        fprintf('  %s line at z %.3f: peak chosen by hand at %.3f (fit there: skew %+.3f)\n', ax, zs(i), pk, F(i).skew);
                    end
                    if isempty(pk) || ~F(i).ok
                        lostMsg = sprintf(['STOPPED: no fit on the %s line at z %.3f twice (%s), and no peak ' ...
                            'chosen by hand; the mirrors stay here'], ax, zs(i), why);
                        stopped = true;
                        banner(lostMsg);
                    end
                end
            end
            F(i).z = zs(i); F(i).pos = S.pos; F(i).p = S.p;
            k = sprintf('%s%d', ax, i);
            if F(i).ok && ~isKey(amp0, k), amp0(k) = F(i).A; end
            F(i).dim = F(i).ok && (F(i).A < o.dimKcps || (o.dimFrac > 0 && isKey(amp0, k) && F(i).A < o.dimFrac * amp0(k)));
        end
        % keep the other z's last fit for display / centring
        if ~isempty(prev)
            for i = setdiff(1:2, which), F(i) = prev(i); end
        end
        last.(ax) = F;
        % the other coordinate follows the bead too
        good = F([F.ok]);
        if ~isempty(good), c(1 + (ax == 'y')) = mean([good.mu]); end
    end

    function tf = isDim()
        tf = false;
        for a = 'xy'
            F = last.(a);
            if ~isempty(F), tf = tf || any([F.dim]); end
        end
    end

    function S = scanLine(ax, cc, z)
        oo = struct('kind', 'line', 'dir', ax, 'half', o.lineHalf, 'n', o.linePoints, ...
            'pixelTime', o.pixelTime, 'fastScan', o.fastScan, 'autoSave', o.autoSave);
        nScans = nScans + 1;
        try
            if ~isempty(o.scanFcn), S = o.scanFcn(cc, z, oo); else, S = labScan(cc, z, oo); end
        catch e
            S = struct('p', zeros(1, oo.n), 'pos', cc(1 + (ax == 'y')) + linspace(-oo.half, oo.half, oo.n));
            warning('alignGreenTwoZ:scan', 'Scan failed: %s', e.message);
        end
        S.p = double(S.p(:)'); S.pos = double(S.pos(:)');
        if all(S.p == 0) && ~stopped        % empty: once more
            if ~isempty(o.scanFcn), S2 = o.scanFcn(cc, z, oo); else, S2 = labScan(cc, z, oo); end
            S.p = double(S2.p(:)'); S.pos = double(S2.pos(:)');
        end
    end

    function findFocus()
        % xz scan through the bead (x: +- xzHalf, z: z0 +- zHalf); the brightest z
        % (each z row's brightest x, smoothed, parabola through the top 3) -> z0
        oo = struct('kind', 'xz', 'dir', 'x', 'half', [o.xzHalf o.zHalf], 'n', [o.xzPoints o.xzPoints], ...
            'pixelTime', o.pixelTime, 'fastScan', o.fastScan, 'autoSave', o.autoSave);
        banner(sprintf('xz scan through the bead (%.3f, %.3f), z %.3f +- %.1f: the brightest z', c, o.z0, o.zHalf));
        nScans = nScans + 1;
        try
            if ~isempty(o.scanFcn), S = o.scanFcn(c, o.z0, oo); else, S = labScan(c, o.z0, oo); end
        catch e
            warning('alignGreenTwoZ:scan', 'xz scan failed: %s - z0 stays %.3f', e.message, o.z0);
            return;
        end
        img = double(S.img); xv = double(S.x(:)'); zv = double(S.z(:)');
        if isequal(size(img), [numel(xv) numel(zv)]) && numel(xv) ~= numel(zv), img = img'; end   % (rows must be z)
        if ~isequal(size(img), [numel(zv) numel(xv)]) || all(img(:) == img(1))
            fprintf('  xz scan: empty - z0 stays %.3f\n', o.z0); return;
        end
        prof = max(conv2(img, ones(1, 3) / 3, 'same'), [], 2)';      % brightest x per z
        prof = conv(prof, ones(1, 3) / 3, 'same');
        [~, k] = max(prof(2:end - 1)); k = k + 1;
        zb = zv(k);
        d = prof(k - 1) - 2 * prof(k) + prof(k + 1);
        if d < 0, zb = zv(k) + 0.5 * (prof(k - 1) - prof(k + 1)) / d * (zv(2) - zv(1)); end
        atEdge = k <= 2 || k >= numel(zv) - 1;
        zOld = o.z0;
        o.z0 = zb; zs = o.z0 + [0 1] * o.dz;
        xzScan = struct('img', img, 'x', xv, 'z', zv, 'zBest', zb, 'zOld', zOld);
        showXZ(xzScan);
        fprintf('alignGreenTwoZ: xz scan: brightest z %.3f (was %.3f, %+.3f)%s; lines at %.3f and %.3f\n', zb, zOld, zb - zOld, ...
            ifelse(atEdge, ' - AT THE EDGE of the z range, maybe not the real focus: give a bigger zHalf', ''), zs);
    end

    function showXZ(X)
        if ~o.live || ~isgraphics(V.fig), return; end
        h = V.ax.x; clearAx(h);
        imagesc(h, X.x, X.z, X.img); axis(h, 'xy'); colormap(h, parula); hold(h, 'on');
        yline(h, X.zBest, 'r-', 'LineWidth', 1.5); yline(h, X.zBest + o.dz, 'w--');
        hold(h, 'off'); xlabel(h, 'x [\mum]'); ylabel(h, 'z [\mum]');
        title(h, sprintf('xz: brightest z %.3f (red) = z0, +dz (white)', X.zBest), 'FontSize', 9);
        drawnow;
    end

    function findBead(cen)
        % an xy scan at z0 around cen; the bead's middle -> c
        oo = struct('kind', 'xy', 'dir', '', 'half', o.xyHalf, 'n', o.xyPoints, ...
            'pixelTime', o.pixelTime, 'fastScan', o.fastScan, 'autoSave', o.autoSave);
        for attempt = 1:2
            if stopped, return; end
            banner(sprintf('xy scan at z0 %.3f around (%.3f, %.3f): where is the bead? (try %d)', o.z0, cen, attempt));
            nScans = nScans + 1;
            try
                if ~isempty(o.scanFcn), S = o.scanFcn(cen, o.z0, oo); else, S = labScan(cen, o.z0, oo); end
            catch e
                S = struct('img', zeros(o.xyPoints), 'x', [], 'y', []);
                warning('alignGreenTwoZ:scan', 'xy scan failed: %s', e.message);
            end
            n = o.xyPoints;
            if ~isfield(S, 'x') || numel(S.x) ~= n, S.x = cen(1) + linspace(-o.xyHalf, o.xyHalf, n); end
            if ~isfield(S, 'y') || numel(S.y) ~= n, S.y = cen(2) + linspace(-o.xyHalf, o.xyHalf, n); end
            B = beadSpot(double(S.img), double(S.x(:)'), double(S.y(:)'));
            if B.ok && hypot(B.x - cen(1), B.y - cen(2)) > o.maxShift
                B.ok = false; B.msg = sprintf('found %.2f um from centre (more than maxShift %.1f)', ...
                    hypot(B.x - cen(1), B.y - cen(2)), o.maxShift);
            end
            showXY(S, B);
            if B.ok
                c = [B.x B.y];
                beadXY = c;
                fprintf('alignGreenTwoZ: the bead at (%.3f, %.3f) (xy scan at z0; %+.3f, %+.3f from centre)\n', ...
                    c, c - cen);
                return;
            end
            fprintf('  xy scan: no bead (%s)\n', B.msg);
        end
        pk = pickPeak('xy', struct('img', S.img, 'x', S.x, 'y', S.y, 'why', B.msg));
        if ~isempty(pk)
            c = pk(:)'; beadXY = c;
            fprintf('alignGreenTwoZ: the bead chosen by hand at (%.3f, %.3f)\n', c);
            showXY(S, struct('ok', true, 'x', c(1), 'y', c(2), 'msg', ''));
            return;
        end
        lostMsg = sprintf('STOPPED: no bead in the xy scan at z0 %.3f twice (%s), none chosen by hand; the mirrors did not move', o.z0, B.msg);
        stopped = true;
        banner(lostMsg);
    end

    function n = askMove(ax, label, mName, what, n, v, tol)
        % before every move (greenMoveBox): Move = the steps in the box (yours or
        % the suggestion); Done - next part (= 0); STOP or closing the box = STOP. Tests: o.askFcn(info).
        % The box starts with the number you typed last (the first time: the suggestion).
        if ~o.askMoves || stopped, return; end
        info = struct('axis', ax, 'step', label, 'mirror', mName, 'what', what, 'n', n, 'value', v, 'tol', tol);
        if ~isempty(o.askFcn)
            a = o.askFcn(info);
        elseif o.live && isgraphics(V.fig)
            q = sprintf(['round %d, %s %s (%s):\n%s\n\nvalue now %+.3f (aim 0 +- %.3f).  Suggested: %+d steps.\n\n' ...
                'Type the steps (+ or -) and Move, or Done - next part, or STOP.'], ...
                iRound, ax, label, mName, what, v, tol, n);
            if isempty(lastTyped) || startsWith(what, 'ESTIMATE'), def = sprintf('%d', n); else, def = sprintf('%d', lastTyped); end
            banner(sprintf('waiting for you: %s %s %s, suggested %+d', ax, label, what, n));
            [kind, a] = greenMoveBox(q, def);
            if strcmp(kind, 'move'), lastTyped = a; end
        else
            return;
        end
        if ~isfinite(a), stopped = true; banner('STOP (you)'); n = 0; return; end
        n = round(a);
    end

    function go = askNext(ax, label, mName)
        % before each part: Go / Skip / Stop. Tests: o.askFcn with what 'next'.
        go = true;
        if ~o.askMoves || stopped, return; end
        info = struct('axis', ax, 'step', label, 'mirror', mName, 'what', 'next', 'n', NaN, 'value', NaN, 'tol', NaN);
        if ~isempty(o.askFcn)
            a = o.askFcn(info);
            if ischar(a), a = lower(a); elseif ~isfinite(a), a = 'stop'; else, a = 'go'; end
        elseif o.live && isgraphics(V.fig)
            q = sprintf('Round %d, pass %d: next is %s %s with %s.', iRound, iPass, ax, label, mName);
            banner(['waiting for you: ' q]);
            a = lower(questdlg(q, 'alignGreenTwoZ: next?', 'Go', 'Skip', 'Stop', 'Go'));
            if isempty(a), a = 'stop'; end
        else
            return;
        end
        if strcmp(a, 'stop'), stopped = true; banner('STOP (you)'); go = false;
        elseif strcmp(a, 'skip'), go = false; fprintf('  %s %s: skipped (you)\n', ax, label);
        end
    end

    function pk = pickPeak(kind, D)
        % the peak by hand: [] = stop. Tests: o.pickFcn(kind, D).
        pk = [];
        if ~isempty(o.pickFcn), pk = o.pickFcn(kind, D); return; end
        if ~o.live || ~isgraphics(V.fig) || stopped || ~o.askPeak, return; end
        if strcmp(kind, 'xy')
            h = V.xy; S0 = struct('img', D.img, 'x', D.x, 'y', D.y);
            showXY(S0, struct('ok', false, 'x', NaN, 'y', NaN, 'msg', D.why));
            q = sprintf('No bead found in the xy scan (%s). Click the bead in the xy picture?', D.why);
        else
            h = V.ax.(D.ax); clearAx(h);
            plot(h, D.pos, D.p, 'k.-'); xlabel(h, sprintf('%s [\\mum]', D.ax)); ylabel(h, 'kcps');
            title(h, sprintf('%s line at z %.3f: NO peak found - click it', D.ax, D.z), 'FontSize', 9);
            q = sprintf('No peak found on the %s line at z %.3f (%s). Click the peak on the graph?', D.ax, D.z, D.why);
        end
        banner(q);
        a = questdlg(q, 'alignGreenTwoZ: peak by hand', 'Click it', 'Stop', 'Click it');
        if ~strcmp(a, 'Click it') || ~isgraphics(h), return; end
        banner('Click the peak in the marked graph (one click) ...');
        figure(V.fig); axes(h); %#ok<LAXES>
        try
            [gx, gy] = ginput(1);
        catch
            return;            % (window closed)
        end
        if isempty(gx), return; end
        if strcmp(kind, 'xy'), pk = [gx gy]; else, pk = gx; end
    end

    function showXY(S, B)
        if ~o.live || ~isgraphics(V.fig), return; end
        h = V.xy; clearAx(h);
        imagesc(h, S.x, S.y, S.img); axis(h, 'xy', 'image'); colormap(h, parula); hold(h, 'on');
        plot(h, o.centre(1), o.centre(2), 'wx', 'MarkerSize', 10, 'LineWidth', 1.5);
        if B.ok, plot(h, B.x, B.y, 'r+', 'MarkerSize', 14, 'LineWidth', 2); end
        hold(h, 'off'); xlabel(h, 'x [\mum]'); ylabel(h, 'y [\mum]');
        if B.ok, t2 = sprintf('+ bead (%.3f, %.3f)', B.x, B.y); else, t2 = ['NO bead: ' B.msg]; end
        title(h, {sprintf('xy at z0 %.3f (x: centre)', o.z0), t2}, 'FontSize', 9);
        drawnow;
    end

    function S = labScan(cc, z, oo)
        sp = StageScanParams();
        hw = oo.half;
        if strcmp(oo.kind, 'xz')
            sp.from = [cc(1) - hw(1), cc(2), z - hw(2)]; sp.to = [cc(1) + hw(1), cc(2), z + hw(2)];
            sp.numPoints = [oo.n(1) 1 oo.n(2)]; sp.isFixed = [false true false];
            sp.fixedPos = [cc(1) cc(2) z];
            sp.pixelTime = oo.pixelTime; sp.continuous = false; sp.fastScan = oo.fastScan;
            sp.autoSave = oo.autoSave; sp.isMWContrastScan = false;
            if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
            scanner.startScan(sp);
            img = scanner.mScan;
            xv = sp.getFirstScanAxisVector(); zv = sp.getSecondScanAxisVector();
            if isempty(img) || ~isnumeric(img), img = zeros(numel(zv), numel(xv)); end
            S = struct('img', double(img(:, :, 1)), 'x', double(xv(:))', 'z', double(zv(:))');
            return;
        end
        if strcmp(oo.kind, 'xy')
            sp.from = [cc(1) - hw, cc(2) - hw, z]; sp.to = [cc(1) + hw, cc(2) + hw, z];
            sp.numPoints = [oo.n oo.n 1]; sp.isFixed = [false false true];
            sp.fixedPos = [cc(1) cc(2) z];
            sp.pixelTime = oo.pixelTime; sp.continuous = false; sp.fastScan = oo.fastScan;
            sp.autoSave = oo.autoSave; sp.isMWContrastScan = false;
            if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
            scanner.startScan(sp);
            img = scanner.mScan;
            xv = sp.getFirstScanAxisVector(); yv = sp.getSecondScanAxisVector();
            nx = numel(xv); ny = numel(yv);
            if isempty(img) || ~isnumeric(img), img = zeros(ny, nx); end
            img = double(img(:, :, 1));
            if isequal(size(img), [nx ny]) && nx ~= ny, img = img'; end     % (rows must be y)
            if ~isequal(size(img), [ny nx]), img = zeros(ny, nx); end
            S = struct('img', img, 'x', double(xv(:))', 'y', double(yv(:))');
            return;
        end
        if strcmp(oo.dir, 'y')
            sp.from = [cc(1), cc(2) - hw, z]; sp.to = [cc(1), cc(2) + hw, z];
            sp.numPoints = [1 oo.n 1]; sp.isFixed = [true false true];
        else
            sp.from = [cc(1) - hw, cc(2), z]; sp.to = [cc(1) + hw, cc(2), z];
            sp.numPoints = [oo.n 1 1]; sp.isFixed = [false true true];
        end
        sp.fixedPos = [cc(1) cc(2) z];
        sp.pixelTime = oo.pixelTime;
        sp.continuous = false;
        sp.fastScan = oo.fastScan;
        sp.autoSave = oo.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        v = sp.getFirstScanAxisVector();
        if isempty(img) || ~isnumeric(img) || numel(img(:, 1)) ~= numel(v), img = zeros(numel(v), 1); end
        S = struct('p', double(img(:, 1))', 'pos', double(v(:))');
    end

    function record(which, ax, label, v, msg)
        p = mir.(which).getPosition();
        hist(end + 1) = struct('n', nScans, 'round', iRound, 'axis', ax, 'step', label, ...
            'mirror', mir.(which).name, 'counter', p, 'value', v, 'note', msg);
        showHistory();
    end

    % ---------------- window ----------------
    function V = makeWindow()
        V = struct('fig', []);
        if ~o.live, return; end
        V.fig = figure('Name', 'alignGreenTwoZ (green: match the peaks at z0 / +dz, then make +dz symmetric)', ...
            'NumberTitle', 'off', 'Color', 'w', 'Position', [60 60 1250 760], 'CloseRequestFcn', @onClose);
        V.banner = uicontrol(V.fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.01 0.955 0.86 0.04], ...
            'FontSize', 11, 'FontWeight', 'bold', 'HorizontalAlignment', 'left', 'BackgroundColor', [0.92 0.95 1]);
        uicontrol(V.fig, 'Style', 'pushbutton', 'String', 'STOP', 'Units', 'normalized', ...
            'Position', [0.885 0.955 0.105 0.04], 'FontWeight', 'bold', 'BackgroundColor', [1 0.8 0.8], ...
            'Callback', @(~, ~) doStop());
        V.xy = axes(V.fig, 'Position', [0.04 0.55 0.24 0.36]);
        V.ax.x = axes(V.fig, 'Position', [0.34 0.55 0.30 0.36]);
        V.ax.y = axes(V.fig, 'Position', [0.69 0.55 0.30 0.36]);
        V.hm = axes(V.fig, 'Position', [0.05 0.08 0.42 0.36]);
        V.hs = axes(V.fig, 'Position', [0.55 0.08 0.42 0.36]);
    end

    function show(ax, F, ttl)
        if ~o.live || ~isgraphics(V.fig), return; end
        h = V.ax.(ax); clearAx(h); hold(h, 'on');
        cols = {[0.2 0.4 0.9], [0.9 0.3 0.2]}; names = {'z0', '+dz'}; hp = gobjects(0);
        for i = 1:2
            if isempty(F(i).pos), continue; end
            hp(end + 1) = plot(h, F(i).pos, F(i).p, '.', 'Color', cols{i}, 'MarkerSize', 10, 'DisplayName', names{i}); %#ok<AGROW>
            if F(i).ok
                xx = linspace(F(i).pos(1), F(i).pos(end), 300);
                plot(h, xx, asymModel([F(i).b F(i).A F(i).mu F(i).sL F(i).sR], xx), '-', 'Color', cols{i}, 'LineWidth', 1.5, 'HandleVisibility', 'off');
                xline(h, F(i).mu, '--', 'Color', cols{i}, 'LineWidth', 1.2, 'HandleVisibility', 'off');
            end
        end
        hold(h, 'off');
        if ~isempty(hp), legend(h, hp, 'Location', 'northeast', 'FontSize', 7, 'Box', 'off'); end
        xlabel(h, sprintf('%s [\\mum]', ax)); ylabel(h, 'kcps');
        title(h, sprintf('%s lines, round %d - %s', ax, iRound, ttl), 'FontSize', 9);
        drawnow;
    end

    function showHistory()
        if ~o.live || ~isgraphics(V.fig) || isempty(hist), return; end
        isM = startsWith({hist.step}, 'match');
        for pp = 1:2
            h = ifelse(pp == 1, V.hm, V.hs); clearAx(h); hold(h, 'on');
            sel = ifelse(pp == 1, isM, ~isM) & [hist.round] == iRound;      % this round only
            tl = ifelse(pp == 1, o.tol, o.symTol);
            for a = 'xy'
                k = find(sel & [hist.axis] == a);
                if isempty(k), continue; end
                mAx = o.mirrorAxes(1 + (a == 'y'));
                cnt = arrayfun(@(hh) hh.counter(mAx), hist(k));
                plot(h, cnt, [hist(k).value], 'o-', 'DisplayName', sprintf('%s lines (mirror axis %d)', a, mAx));
                plot(h, cnt(end), hist(k(end)).value, 'o', 'MarkerSize', 10, 'LineWidth', 2, ...
                    'HandleVisibility', 'off');                % (the latest)
            end
            yline(h, tl, 'k:', 'HandleVisibility', 'off'); yline(h, -tl, 'k:', 'HandleVisibility', 'off');
            yline(h, 0, 'k-', 'HandleVisibility', 'off');
            hold(h, 'off');
            xlabel(h, sprintf('%s counter [steps]', ifelse(pp == 1, o.matchMirror, o.symMirror)));
            if pp == 1, ylabel(h, 'peak(+dz) - peak(z0) [\mum]'); title(h, sprintf('round %d: match (%s), tol %.3f um', iRound, o.matchMirror, tl));
            else, ylabel(h, 'skew at +dz'); title(h, sprintf('round %d: symmetry (%s), tol %.3f', iRound, o.symMirror, tl)); end
            if any(sel), legend(h, 'Location', 'best'); end
        end
        drawnow;
    end

    function banner(s)
        if o.live && isgraphics(V.fig), set(V.banner, 'String', s); drawnow; end
    end

    function doStop()
        stopped = true;
        banner('STOP pressed: stopping after the scan running now ...');
    end

    function onClose(src, ~)
        stopped = true;
        delete(src);
    end

    % ---------------- summary / save ----------------
    function txt = summaryLines()
        txt = {sprintf('%s | bead (%.3f, %.3f), z0 %.3f, dz %.2f | %s', stamp('yyyy-MM-dd HH:mm:ss'), ...
            o.centre, o.z0, o.dz, stopReason), ...
            sprintf('%s: %s -> %s; %s: %s -> %s', o.matchMirror, mat2str(start.match), mat2str(endPos.match), ...
            o.symMirror, mat2str(start.sym), mat2str(endPos.sym))};
        for ii = 1:numel(steps)
            s = steps(ii);
            txt{end + 1} = sprintf('round %d pass %d %s %-8s %s: %+.3f -> %+.3f, %d moves: %s', s.round, s.pass, s.axis, ...
                s.step, s.mirror, s.v0, s.v1, s.moves, s.why); %#ok<AGROW>
        end
    end

    function s = stamp(fmt)
        t1 = t0; t1.Format = fmt; s = char(t1);
    end

    function d = saveAll(d)
        try
            if ~exist(d, 'dir'), mkdir(d); end
            result = res; %#ok<NASGU>
            save(fullfile(d, 'result.mat'), 'result');
            fid = fopen(fullfile(d, 'summary.txt'), 'w'); fprintf(fid, '%s\n', txt{:}); fclose(fid);
            if o.live && isgraphics(V.fig), print(V.fig, fullfile(d, 'window.png'), '-dpng', '-r90'); end
        catch e
            warning('alignGreenTwoZ:save', 'Could not save the results: %s', e.message); d = '';
        end
    end
end

% ====================================================================
function F = emptyFit()
F = struct('ok', false, 'msg', '', 'mu', NaN, 'sL', NaN, 'sR', NaN, 'A', NaN, 'b', NaN, 'skew', NaN, 'skewFit', NaN, 'skewMsg', '', 'wL', NaN, 'wR', NaN, 'skew50', NaN, ...
    'z', NaN, 'pos', [], 'p', [], 'dim', false);
end

function F = asymGauss(x, y, level)
% asymmetric Gaussian: b + A exp(-(x-mu)^2 / (2 s^2)), s = sL left of mu, sR right
F = emptyFit();
x = x(:)'; y = y(:)';
if numel(x) < 7 || all(y == y(1)), F.msg = 'flat line'; return; end
ne = max(2, min(5, floor(numel(y) / 6)));
b0 = median([y(1:ne) y(end - ne + 1:end)]);
[A0, i0] = max(y - b0);
noise = std(diff([y(1:ne) y(end - ne + 1:end)])) / sqrt(2);
if A0 <= 0 || (noise > 0 && A0 < 3 * noise), F.msg = 'no peak above the noise'; return; end
half = (y - b0) >= A0 / 2;
w0 = max(abs(x(2) - x(1)), (max(x(half)) - min(x(half))) / 2.355);
p0 = [b0 A0 x(i0) w0 w0];
cost = @(p) sum((asymModel(p, x) - y).^2) + 1e12 * (any(p(4:5) <= 0) + (p(2) <= 0));
p = fminsearch(cost, p0, optimset('Display', 'off', 'MaxIter', 4000, 'MaxFunEvals', 8000, 'TolX', 1e-6));
F.b = p(1); F.A = p(2); F.mu = p(3); F.sL = abs(p(4)); F.sR = abs(p(5));
F.skewFit = (F.sR - F.sL) / (F.sR + F.sL);
F = pointSkew(F, x, y, ne, level);
if F.mu < x(1) || F.mu > x(end), F.msg = 'peak outside the line'; return; end
if F.A < 3 * max(noise, eps), F.msg = 'fit below the noise'; return; end
F.ok = true;
end

function F = pointSkew(F, x, y, ne, level)
% symmetry from the measured points; only the peak position mu is the fit's.
% background = median of the end points, top = mean of the points within one
% step of mu; wL / wR = distance from mu to where the points first drop below
% bg + level x (top - bg) on each side (interpolated between points).
% level = symLevel (0.2: the TAILS - the user, 22 Dec; 0.5 = half height).
% skew = (wR - wL) / (wR + wL). skew50: the same at half height (shown only).
F.skew = NaN; F.wL = NaN; F.wR = NaN; F.skew50 = NaN;
dx = abs(x(2) - x(1));
bg = median([y(1:ne) y(end - ne + 1:end)]);
near = abs(x - F.mu) <= 1.01 * dx;
if ~any(near) || F.mu < x(1) || F.mu > x(end), F.skewMsg = 'peak outside the line'; return; end
top = mean(y(near));
if top <= bg, F.skewMsg = 'no peak above the background'; return; end
[sk, wL, wR] = widthsAt(level);
if isnan(sk)
    F.skewMsg = sprintf('the points do not drop to %.0f%% of the height on both sides (line too short?)', 100 * level);
    return;
end
F.skew = sk; F.wL = wL; F.wR = wR;
F.skew50 = widthsAt(0.5);

    function [sk, wL, wR] = widthsAt(lv)
        sk = NaN; wL = NaN; wR = NaN;
        hl = bg + (top - bg) * lv;
        iR = find(x > F.mu, 1); iL = find(x < F.mu, 1, 'last');
        xr = NaN;
        for k = iR:numel(x)
            if y(k) < hl
                if k > iR, xr = x(k - 1) + (hl - y(k - 1)) * (x(k) - x(k - 1)) / (y(k) - y(k - 1)); else, xr = x(k); end
                break;
            end
        end
        xl = NaN;
        for k = iL:-1:1
            if y(k) < hl
                if k < iL, xl = x(k + 1) + (hl - y(k + 1)) * (x(k) - x(k + 1)) / (y(k) - y(k + 1)); else, xl = x(k); end
                break;
            end
        end
        if isnan(xr) || isnan(xl), return; end
        wL = max(F.mu - xl, eps); wR = max(xr - F.mu, eps);
        sk = (wR - wL) / (wR + wL);
    end
end

function F = fitAt(x, y, mu0, level)
% the asymmetric Gaussian around a peak chosen by hand (mu starts there and
% may move at most 0.3 um)
F = emptyFit();
x = x(:)'; y = y(:)';
ne = max(2, min(5, floor(numel(y) / 6)));
b0 = median([y(1:ne) y(end - ne + 1:end)]);
A0 = max(interp1(x, y, mu0, 'linear', 'extrap') - b0, eps);
w0 = max(abs(x(2) - x(1)), (x(end) - x(1)) / 10);
cost = @(p) sum((asymModel(p, x) - y).^2) + 1e12 * (any(p(4:5) <= 0) + (p(2) <= 0) + (abs(p(3) - mu0) > 0.3));
p = fminsearch(cost, [b0 A0 mu0 w0 w0], optimset('Display', 'off', 'MaxIter', 4000, 'MaxFunEvals', 8000));
F.b = p(1); F.A = p(2); F.mu = p(3); F.sL = abs(p(4)); F.sR = abs(p(5));
F.skewFit = (F.sR - F.sL) / (F.sR + F.sL);
F = pointSkew(F, x, y, ne, level);
F.ok = F.A > 0 && F.mu >= x(1) && F.mu <= x(end);
F.msg = 'peak chosen by hand';
end

function B = beadSpot(img, x, y)
% the bright bead in an xy scan (rows = y): the brightest point of the
% 3x3-smoothed image, refined by the centroid of the light above half its
% height within 0.5 um of it
B = struct('ok', false, 'x', NaN, 'y', NaN, 'msg', '');
if isempty(img) || all(img(:) == img(1)), B.msg = 'empty or flat scan'; return; end
k = ones(3) / 9;
sm = conv2(img, k, 'same');
bg = median(img(:));
noise = 1.4826 * median(abs(img(:) - bg));          % (robust spread of the image)
[pk, i0] = max(sm(:));
[iy, ix] = ind2sub(size(sm), i0);
if pk - bg < max(5 * noise / 3, eps)                 % (noise of a 3x3 mean = noise / 3)
    B.msg = sprintf('nothing bright: top %.1f over background %.1f', pk, bg); return;
end
[XX, YY] = meshgrid(x, y);
w = img - bg;
near = hypot(XX - x(ix), YY - y(iy)) <= 0.5;
w(~near | w < 0.5 * (pk - bg)) = 0;
if sum(w(:)) <= 0, B.x = x(ix); B.y = y(iy);
else, B.x = sum(w(:) .* XX(:)) / sum(w(:)); B.y = sum(w(:) .* YY(:)) / sum(w(:)); end
B.ok = true;
end

function v = asymModel(p, x)
s = p(4) * (x < p(3)) + p(5) * (x >= p(3));
v = p(1) + p(2) * exp(-(x - p(3)).^2 ./ (2 * s.^2));
end

function v = ifelse(t, a, b)
if t, v = a; else, v = b; end
end

function clearAx(h)
% cla leaves objects with HandleVisibility 'off' (fit curves, peak lines):
% delete everything drawn in the axes
delete(allchild(h)); legend(h, 'off');
end
