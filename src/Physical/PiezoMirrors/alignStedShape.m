function res = alignStedShape(opts)
%ALIGNSTEDSHAPE  STED (red) alignment on a gold bead by its SHAPE in yz / xz,
% the way the user aligns green by hand (23 Dec 2026): never by brightness.
%
%   res = alignStedShape();                                    % bead where the stage is
%   res = alignStedShape(struct('centre', [3322.1 731.9], 'z', 4918.6));
%   res = alignStedShape(struct('axes', 'y'));                 % yz only
%
% One round, per axis (y first, then x):
%   1. xy scan at the core's z -> centre on the bead.
%   2. yz (xz) scan: 5 um of z, the core 1.5 um below the top (1.5 um above
%      it for the lean, 3.5 um below for the tail). The span never grows.
%      Peak near 5000 kcps -> the red power goes down; too dim -> up
%      (red power only between 0.01 and 0.3).
%   3. stedShapeMeasure: TILT (the column's slope, core + whole tail),
%      LEAN (which side is darker next to the column, core and up),
%      SPLIT (two bright spots in the core; reported only).
%   4. One move of 500 steps (in one go), fixing tilt OR lean, taking turns:
%        tilt -> sted2 (far mirror), lean -> sted1 (near mirror).
%      Directions are learned: the first move of a mirror is its test; after
%      it the code knows which way that mirror pushes tilt / lean. If a move
%      makes its measure worse twice in a row, the direction is reversed -
%      and the code says why. Every move asks first (Move / Done - next part
%      / STOP), with what it saw and why it wants that move.
%   5. Tilt and lean both close to 0 -> on to the next axis at once;
%      else after 8 moves -> the next axis.
%   The core drifting near the top (< 1 um) or > 1 um in z: the z window
%   moves back (same 5 um span); comparisons restart, directions are kept.
%   Rounds until a round needs no move, or maxRounds, or STOP.
%
% CLOSE-UP (user, 24 Dec; limits are for 80 nm gold beads): once the bead looks wide (half-height width
%   >= closeWidth 0.57 um) and tilt and lean are already small (|tilt| <=
%   closeTilt 0.15, |lean| <= closeLean 0.7), and the bead is clean (core
%   length at half peak <= closeMaxLength 1.3 um, one bright spot, light
%   within 1 um even above/below |zSym| <= closeZSym 0.15, scan top < closeTopMax
%   20% of the peak: not joined to a bright surface), the axis switches to a close-up:
%   2 x 2 um window (closeLatSpan, closeZSpan), the core 0.75 um below the top,
%   TILT read from the middle between the bead's edges (M.edgeTilt, peak row
%   up), moves of closeStep 100, done when |tilt| <= closeTiltDone 0.03 and
%   |lean| < closeLeanDone 0.1. Each axis starts at 5 um again. closeUp false
%   = never switch.
%
% Options (defaults): centre [], z [] (stage position), axes 'yx',
%   tiltMirror 'sted2', leanMirror 'sted1', mirrorAxes [1 2] (mirror axis for
%   x lines, for y lines), step 500, maxOneMove 500, movesPerAxis 8,
%   maxRounds 4, tiltDone 0.03 (um per um), leanDone 0.3 (|lean|; a tie = 0), minLeanRows 1,
%   worseToReverse Inf (no automatic reversing; 2 = reverse after 2 worse moves), zSpan 5, zAbove 1.5, zMinTop 1.0, zDrift 1.0,
%   latSpan 5, latPoints 25, zPoints 25, xyWindow 2.5, xyPoints 25,
%   pixelTime 0.005, fastScan false, autoSave [], powerMin 0.01,
%   powerMax 0.3, peakHigh 5000, peakLow 300 (kcps), powerDown 0.7, powerUp 1.4,
%   setLasers true (green off, STED on at the start), maxTravel 10000 (per
%   mirror axis, from the start), settle_s 0.2, ask true, live true,
%   outDir 'C:\lab\piezoMirrorCalibration', dirFile (learned directions;
%   '' = none), forget false (true = start without the saved directions),
%   closeUp true, closeWidth 0.57, closeTilt 0.15, closeLean 0.7, closeLatSpan 2,
%   closeZSpan 2, closeZAbove 0.75, closeZMinTop 0.3, closeZDrift 0.4,
%   closeStep 100, closeTiltDone 0.03, closeLeanDone 0.1, closeMaxLength 1.3,
%   closeZSym 0.15, closeTopMax 0.2, jumpFix true (a sideways jump of the scan from
%   one line on is found on the lit pixels and moved back: stedRowJump),
%   json, stageName; tests: scanFcn, powerFcn, askFcn.
%
% res: stopReason, rounds, moves (a table of every move and why), effects
% (the directions learned), lastScan, runDir.
%
% See also stedShapeMeasure, alignStedTilt, greenMoveBox.

if nargin < 1, opts = struct(); end
o = defaults(opts);
V = [];                      % the window (made below; say() may run before it)
res = struct('stopReason', '', 'rounds', 0, 'moves', [], 'effects', struct(), 'lastScan', [], 'runDir', '', 'log', {{}});
names = {o.tiltMirror, o.leanMirror};

% ---------------- mirrors ----------------
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, {'sted1', 'sted2'});
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    if ~all(ismember(lower(names), lower(have)))
        want = unique([have(:)', {'sted1', 'sted2'}], 'stable');
        fprintf('The open mirror connection has %s: reconnecting with %s (nothing moves).\n', strjoin(have, ', '), strjoin(want, ', '));
        PiezoMirrors.close(); PiezoMirrors.init(o.json, want);
    end
end
mir = struct('tilt', PiezoMirrors.get(o.tiltMirror), 'lean', PiezoMirrors.get(o.leanMirror));
start = struct('tilt', mir.tilt.getPosition(), 'lean', mir.lean.getPosition());

% ---------------- scanner, stage, lasers ----------------
scanner = []; stageName = ''; red = [];
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner), error('alignStedShape:scanner', 'No stage scanner: start the lab setup (the GUI) in this MATLAB first.'); end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if (isempty(stageName) || (isnumeric(stageName) && isnan(stageName))) && ~isempty(getObjByName(ClassMCS2.NAME))
        stageName = ClassMCS2.NAME;
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.z), o.z = stage.Pos('z'); end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if isempty(o.powerFcn)
    red = getObjByName('STED Laser');
    if isempty(red), error('alignStedShape:laser', 'No ''STED Laser'' object: start the lab setup first.'); end
    if o.setLasers
        L = stedLasers(); L.set('green', false); L.set('sted', true);
        say('Lasers: green OFF, STED ON.');
    end
end
if numel(o.centre) ~= 2 || numel(o.z) ~= 1, error('alignStedShape:centre', 'Give centre = [x y] and z (um).'); end
c = [double(o.centre(:)') double(o.z)];      % [x y z]: x, y follow the bead; z = the CORE's z
zRef = c(3);                                 % the core's z when the window was last placed

% ---------------- learned directions ----------------
% E.(key) = the sign a + move gives the measure (+1 / -1), 0 = not known yet
E = struct();
if ~o.forget && ~isempty(o.dirFile) && isfile(o.dirFile)
    try, L0 = load(o.dirFile); E = L0.E; say(sprintf('Directions learned before: %s (forget = true to start without them).', effWords())); catch, end
end
worse = struct();

% ---------------- output, window ----------------
runDir = '';
if ~isempty(o.outDir)
    runDir = fullfile(o.outDir, ['stedShape_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
end
res.runDir = runDir;
moves = struct('round', {}, 'axis', {}, 'move', {}, 'fix', {}, 'mirror', {}, 'mAxis', {}, 'steps', {}, ...
    'tiltBefore', {}, 'tiltAfter', {}, 'leanBefore', {}, 'leanAfter', {}, 'why', {}, 'result', {});
hist = zeros(0, 4);          % [n tilt lean axis(1 x, 2 y)]
if o.live, V = makeView(); end
userStop = false;
zoom = false;                % true = close-up window (2 x 2 um, edge tilt, small steps)
leanLock = 0;                % close-up: the side of a one-sided dip first seen (-1 left, +1 right)

% ================= the run =================
say(sprintf('<strong>alignStedShape</strong>: bead at (%.2f, %.2f), z %.2f; tilt -> %s, lean -> %s; steps of %d.', ...
    c(1), c(2), c(3), o.tiltMirror, o.leanMirror, o.step));
for iRound = 1:o.maxRounds
    res.rounds = iRound; movedRound = false;
    for ax = o.axes
        if userStop, break; end
        kind = [ax 'z']; lat = 1 + (ax == 'y'); mAx = o.mirrorAxes(lat);
        say(sprintf('\n<strong>== round %d, %s: %s scans ==</strong>', iRound, upper(ax), kind));
        zoom = false; leanLock = 0;
        if ~xyCentre(), finish('STOPPED: no bead in the xy scan (twice).'); return; end
        [M, ~] = shapeScan(kind, lat);
        if ~M.ok, finish(['STOPPED: ' M.why]); return; end
        last = '';                       % 'tilt' / 'lean': the measure fixed by the last move
        for mv = 1:o.movesPerAxis
            if userStop, finish('STOPPED by you (STOP button / window closed).'); return; end
            if ~zoom && o.closeUp && isfinite(M.width) && M.width >= o.closeWidth && ...
                    abs(M.tilt) <= o.closeTilt && (~isfinite(M.lean) || abs(M.lean) <= o.closeLean) && ...
                    M.length50 <= o.closeMaxLength && abs(M.zSym) <= o.closeZSym && M.topLevel < o.closeTopMax && ~M.split
                say(sprintf(['<strong>CLOSE-UP</strong>: the bead is wide (%.2f um >= %.2f), short (%.2f um <= %.1f), one bright spot, ' ...
                    'light even above/below (%+.2f, limit %.2f), scan top dark (%.0f%% < %.0f%%); tilt %+.3f / lean %+.2f are small ' ...
                    '(<= %.2f / %.1f) -> %g x %g um window, tilt from the bead edges, moves of %d, done at |tilt| <= %.2f and |lean| < %.1f.'], ...
                    M.width, o.closeWidth, M.length50, o.closeMaxLength, M.zSym, o.closeZSym, 100 * M.topLevel, 100 * o.closeTopMax, ...
                    M.tilt, M.lean, o.closeTilt, o.closeLean, o.closeLatSpan, o.closeZSpan, ...
                    o.closeStep, o.closeTiltDone, o.closeLeanDone));
                zoom = true; zRef = c(3); last = ''; leanLock = 0;
                [M, ~] = shapeScan(kind, lat);
                if ~M.ok, finish(['STOPPED in the close-up: ' M.why]); return; end
            end
            [tOk, lOk] = closeEnough(M);
            if tOk && lOk
                say(sprintf('%s: tilt %+.3f and lean %+.2f are both close to 0%s -> on to the next step.', upper(ax), M.tilt, M.lean, ...
                    ifelse(zoom, ' (close-up)', '')));
                break
            end
            % take turns: the other measure than last time, unless it is already close to 0
            if tOk, fix = 'lean'; elseif lOk, fix = 'tilt';
            elseif strcmp(last, 'tilt'), fix = 'lean'; else, fix = 'tilt'; end
            mName = names{1 + strcmp(fix, 'lean')};
            key = sprintf('%s_%s_%s', mName, ax, fix);          % e.g. sted2_y_tilt
            v = M.(fix); e = getE(key);
            stp = ifelse(zoom, o.closeStep, o.step);
            if e == 0
                n = stp;
                why = sprintf(['%s is %s. First move of %s %s for the %s: I do not know its direction yet, so this ' ...
                    'move is the test (+%d); the next scan tells which way it pushes the %s.'], fix, valWords(fix, M, ax), mName, ax, fix, stp, fix);
            else
                n = -sign(v) * e * stp;
                why = sprintf(['%s is %s.\nKnown direction for %s %s:  %s + -> move %s %s %s,   %s - -> move %s %s %s.\n' ...
                    'Suggestion: %s %s %+d.'], fix, valWords(fix, M, ax), mName, ax, fix, mName, ax, pm(-e), ...
                    fix, mName, ax, pm(e), mName, ax, n);
            end
            [kindAns, n] = askMove(sprintf('Round %d, %s%s, move %d of %d: %s', iRound, upper(ax), ifelse(zoom, ' CLOSE-UP', ''), mv, o.movesPerAxis, why), n);
            if strcmp(kindAns, 'stop'), finish('STOPPED by you.'); return; end
            if strcmp(kindAns, 'next'), say('You: done with this axis - next step.'); break; end
            if n == 0, continue; end
            if ~move(fix, mAx, n), finish(sprintf('STOPPED: %s would go more than %d steps from its start.', mName, o.maxTravel)); return; end
            movedRound = true;
            [M2, reset] = shapeScan(kind, lat);
            if ~M2.ok
                [M2, reset2] = shapeScan(kind, lat); reset = reset || reset2;
                if ~M2.ok, finish(['STOPPED after the move: ' M2.why]); return; end
            end
            rec = struct('round', iRound, 'axis', ax, 'move', mv, 'fix', fix, 'mirror', mName, 'mAxis', mAx, 'steps', n, ...
                'tiltBefore', M.tilt, 'tiltAfter', M2.tilt, 'leanBefore', M.lean, 'leanAfter', M2.lean, 'why', why, 'result', '');
            v2 = M2.(fix);
            if reset
                rec.result = 'z window moved: no comparison for this move (directions kept)';
                say(['  ' rec.result]);
            elseif ~isfinite(v) || ~isfinite(v2)
                rec.result = sprintf('%s could not be measured before and after: nothing learned', fix);
                say(['  ' rec.result]);
            else
                dv = v2 - v;
                if e == 0 && dv ~= 0
                    E.(key) = sign(dv) * sign(n); saveE();
                    rec.result = sprintf('LEARNED: %s %s %+d moved the %s %s -> %s, so %s %s + makes the %s go %s.', ...
                        mName, ax, n, fix, num(fix, v), num(fix, v2), mName, ax, fix, upDown(E.(key)));
                elseif ~isfinite(o.worseToReverse)
                    rec.result = sprintf('%s %s -> %s', fix, num(fix, v), num(fix, v2));
                elseif abs(v2) < abs(v)
                    worse.(key) = 0;
                    rec.result = sprintf('better: %s %s -> %s', fix, num(fix, v), num(fix, v2));
                else
                    nw = getW(key) + 1; worse.(key) = nw;
                    rec.result = sprintf('worse (%d in a row): %s %s -> %s', nw, fix, num(fix, v), num(fix, v2));
                    if nw >= o.worseToReverse && e ~= 0
                        E.(key) = -E.(key); worse.(key) = 0; saveE();
                        rec.result = sprintf(['%s. REVERSING %s %s for the %s: it got worse %d times in a row, so the ' ...
                            'direction I had was wrong here; from now on %s %s + makes the %s go %s.'], rec.result, ...
                            mName, ax, fix, nw, mName, ax, fix, upDown(E.(key)));
                    end
                end
                other = setdiff({'tilt', 'lean'}, fix); other = other{1};
                rec.result = sprintf('%s  (%s, not aimed at: %s -> %s)', rec.result, other, num(other, M.(other)), num(other, M2.(other)));
                say(['  ' rec.result]);
            end
            moves(end + 1) = rec; %#ok<AGROW>
            hist(end + 1, :) = [size(hist, 1) + 1, M2.tilt, M2.lean, lat]; %#ok<AGROW>
            showHist();
            M = M2; last = fix;
        end
    end
    if userStop, break; end
    if ~movedRound
        finish(sprintf('ALIGNED: round %d needed no move on any axis.', iRound)); return;
    end
end
finish(sprintf('maxRounds (%d) reached.', o.maxRounds));

% ================= nested =================
    function ok = xyCentre()
        ok = false;
        for tr = 1:2
            S = doScan('xy', c, [o.xyWindow o.xyWindow], [o.xyPoints o.xyPoints]);
            Bs = conv2(max(S.img - prctile(S.img(:), 10), 0), ones(3) / 9, 'same');
            [mx, im] = max(Bs(:));
            if mx > 0
                [i2, i1] = ind2sub(size(Bs), im);
                c(1:2) = [S.a(i1) S.b(i2)];
                say(sprintf('xy scan: bead at (%.3f, %.3f).', c(1), c(2)));
                showScan(S, []); ok = true; return
            end
        end
    end

    function [M, reset] = shapeScan(kind, lat)
        % one yz / xz scan: window from the core's z, red power kept in range, measured
        reset = false;
        for tries = 1:4
            if zoom, w = [o.closeLatSpan o.closeZSpan o.closeZAbove o.closeZMinTop o.closeZDrift];
            else, w = [o.latSpan o.zSpan o.zAbove o.zMinTop o.zDrift]; end
            cc = c; cc(3) = c(3) + w(3) - w(2) / 2;                   % the core w(3) um below the top
            S = doScan(kind, cc, w(1:2), [o.latPoints o.zPoints]);
            if o.jumpFix
                J = stedRowJump(S.img, S.a, S.b);
                if J.found
                    S.img = J.img;
                    say(sprintf(['  *** IMAGE FIXED: the scan jumped %+.2f um sideways between z %.2f and %.2f (the stage, ' ...
                        'not the bead); the lines after it were moved back and the fixed picture is measured. ***'], J.shift, J.b(1), J.b(2)));
                end
            end
            M = stedShapeMeasure(S.img, S.a, S.b);
            M.tiltBright = M.tilt;
            if zoom, M.tilt = M.edgeTilt; M = closeLean(M); end        % close-up: tilt from the bead edges, lean by the dip rule
            p = getPower();
            if M.peak > o.peakHigh && p > o.powerMin
                np = max(o.powerMin, p * o.powerDown);
                say(sprintf('Peak %.0f kcps is above %d: red power %.3f -> %.3f, scanning again.', M.peak, o.peakHigh, p, np));
                setPower(np); continue
            end
            if (~M.ok || M.peak < o.peakLow) && p < o.powerMax
                np = min(o.powerMax, p * o.powerUp);
                say(sprintf('Peak %.0f kcps is too dim to read the shape (< %d): red power %.3f -> %.3f, scanning again.', ...
                    M.peak, o.peakLow, p, np));
                setPower(np); continue
            end
            if ~M.ok, break; end
            c(lat) = M.core(1);                                        % follow the bead sideways
            drift = M.core(2) - zRef;
            if M.zTop < w(4) || abs(drift) > w(5)
                say(sprintf(['z window moved: the core is %.2f um from the top and %.2f um from where the window ' ...
                    'was set (limits %.1f / %.1f). Same %g um span; comparisons restart, directions are kept.'], ...
                    M.zTop, drift, w(4), w(5), w(2)));
                c(3) = M.core(2); zRef = c(3); reset = true;
                continue
            end
            c(3) = M.core(2);
            break
        end
        res.lastScan = struct('S', S, 'M', M);
        showScan(S, M);
        if zoom && isfield(M, 'leanWhy') && ~isempty(M.leanWhy), say(['  close-up lean: ' M.leanWhy]); end
        say(sprintf('  %s%s: tilt %+.3f (%d rows) | width %.2f um | lean %+.2f (darker R in %d rows, L in %d) | curve L %.2f R %.2f um | split %s | peak %.0f', ...
            kind, ifelse(zoom, ' close-up (tilt from the edges)', ''), M.tilt, M.nRows, M.width, M.lean, M.nR, M.nL, M.curveL, M.curveR, ifelse(M.split, 'YES', 'no'), M.peak));
    end

    function S = doScan(kind, cc, win, pts)
        if ~isempty(o.scanFcn)
            S = o.scanFcn(kind, cc, struct('window', win, 'points', pts));
        else
            S = labScan(kind, cc, win, pts);
        end
        S.img = double(S.img(:, :, 1)); S.a = double(S.a(:)'); S.b = double(S.b(:)'); S.kind = kind; S.c = cc;
    end

    function S = labScan(kind, cc, win, pts)
        sp = StageScanParams(); hw = win / 2;
        switch kind
            case 'xy'
                sp.from = [cc(1) - hw(1), cc(2) - hw(2), cc(3)]; sp.to = [cc(1) + hw(1), cc(2) + hw(2), cc(3)];
                sp.numPoints = [pts(1) pts(2) 1]; sp.isFixed = [false false true];
            case 'xz'
                sp.from = [cc(1) - hw(1), cc(2), cc(3) - hw(2)]; sp.to = [cc(1) + hw(1), cc(2), cc(3) + hw(2)];
                sp.numPoints = [pts(1) 1 pts(2)]; sp.isFixed = [false true false];
            case 'yz'
                sp.from = [cc(1), cc(2) - hw(1), cc(3) - hw(2)]; sp.to = [cc(1), cc(2) + hw(1), cc(3) + hw(2)];
                sp.numPoints = [1 pts(1) pts(2)]; sp.isFixed = [true false false];
        end
        sp.fixedPos = cc; sp.pixelTime = o.pixelTime; sp.continuous = false; sp.fastScan = o.fastScan;
        sp.autoSave = o.autoSave; sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        img = [];
        for tryN = 1:3
            try
                scanner.startScan(sp); img = scanner.mScan; break
            catch err
                % the lab scanner returns nothing when the scan is stopped
                % before it starts (Stop pressed, or another scan running)
                say(sprintf('  scan %d did not run (%s) - trying again.', tryN, err.message));
                pause(1);
            end
        end
        a = sp.getFirstScanAxisVector(); b = sp.getSecondScanAxisVector();
        if isempty(img) || ~isnumeric(img) || ~isequal(size(img(:, :, 1)), [numel(b) numel(a)]), img = zeros(numel(b), numel(a)); end
        S = struct('img', double(img(:, :, 1)), 'a', a, 'b', b);
    end

    function p = getPower()
        if ~isempty(o.powerFcn), p = o.powerFcn(); else, p = red.source.value; end
    end

    function setPower(v)
        v = min(o.powerMax, max(o.powerMin, v));
        if ~isempty(o.powerFcn), o.powerFcn(v); else, red.source.value = v; end
    end

    function ok = move(fix, mAx, n)
        m = mir.(fix); p = m.getPosition(); s0 = start.(fix);
        if abs(p(mAx) + n - s0(mAx)) > o.maxTravel, ok = false; return; end
        left = n;
        while left ~= 0
            piece = sign(left) * min(abs(left), o.maxOneMove);
            d = [0 0]; d(mAx) = piece; m.moveBy(d); left = left - piece;
            if o.settle_s > 0, pause(o.settle_s); end
        end
        axL = 'xy'; pNow = m.getPosition();
        say(sprintf('  moved %s %s %+d (now %d).', m.name, axL(mAx), n, pNow(mAx)));
        ok = true;
    end

    function [kind, n] = askMove(q, n0)
        say(q);
        if ~o.ask, kind = 'move'; n = n0; return; end
        if ~isempty(o.askFcn)
            [kind, n] = o.askFcn(struct('text', q, 'steps', n0));
        else
            [kind, n] = greenMoveBox(sprintf('%s\n\nMove: %+d steps (change it if you want).', q, n0), sprintf('%d', n0));
        end
        if strcmp(kind, 'move') && n ~= n0, say(sprintf('You changed the move to %+d.', n)); end
    end

    function M = closeLean(M)
        % close-up lean (user, 24 Dec): dips on both sides -> computed from them;
        % a dip on ONE side only -> lean -1 / +1 (that side darker), moved 100 at a
        % time the same way until that dip is gone; no dips at all -> 0 (done).
        % The side is kept: a one-sided dip on the OTHER side later is not
        % chased back (overshoot) - the lean counts as done.
        M.leanWhy = '';
        if M.nBoth > 0
            M.leanWhy = sprintf('dips on both sides in %d rows -> lean from them', M.nBoth);
            return
        end
        if M.nOnlyL == 0 && M.nOnlyR == 0
            M.lean = 0; M.leanWhy = 'no dips at all -> lean 0';
            return
        end
        side = sign(M.nOnlyR - M.nOnlyL); if side == 0, side = leanLock; end
        if leanLock ~= 0 && side ~= leanLock
            M.lean = 0;
            M.leanWhy = sprintf(['the one-sided dip is now on the %s (it was on the %s): not chased back ' ...
                '(overshoot) -> lean counted as done'], lr(side), lr(leanLock));
            return
        end
        if leanLock == 0, leanLock = side; end
        M.lean = side;
        M.leanWhy = sprintf('a dip on the %s only (%d rows) -> lean %+d, moving %d steps at a time until it is gone', ...
            lr(side), max(M.nOnlyL, M.nOnlyR), side, o.closeStep);
    end

    function [tOk, lOk] = closeEnough(M)
        if zoom
            tOk = isfinite(M.tilt) && abs(M.tilt) <= o.closeTiltDone;
            lOk = isfinite(M.lean) && abs(M.lean) < o.closeLeanDone;      % no dips seen = not known, not done
        else
            tOk = isfinite(M.tilt) && abs(M.tilt) <= o.tiltDone;
            lOk = (M.nR + M.nL) < o.minLeanRows || (isfinite(M.lean) && abs(M.lean) <= o.leanDone);
        end
    end

    function e = getE(key)
        if isfield(E, key), e = E.(key); else, e = 0; end
    end

    function w = getW(key)
        if isfield(worse, key), w = worse.(key); else, w = 0; end
    end

    function saveE()
        if isempty(o.dirFile), return; end
        try, save(o.dirFile, 'E'); catch, end
    end

    function s = effWords()
        f = fieldnames(E); s = '';
        for i = 1:numel(f), s = sprintf('%s %s:%s', s, f{i}, upDown(E.(f{i}))); end
        if isempty(s), s = ' none'; end
    end

    function s = valWords(fix, M, ax)
        if strcmp(fix, 'tilt')
            s = sprintf('%+.3f um/um (the column leans %s going down)', M.tilt, ifelse(M.tilt > 0, ['to smaller ' ax], ['to larger ' ax]));
        else
            s = sprintf('%+.2f (darker on the %s: R in %d rows, L in %d)', M.lean, ifelse(M.lean > 0, 'RIGHT', 'LEFT'), M.nR, M.nL);
        end
    end

    function say(s)
        fprintf('%s\n', s);
        res.log{end + 1} = regexprep(s, '</?strong>', '');
        if ~isempty(V) && isgraphics(V.txt), V.txt.String = res.log(max(1, end - 7):end); drawnow limitrate; end
    end

    function finish(why)
        res.stopReason = why; res.moves = moves; res.effects = E;
        say(sprintf('\n<strong>alignStedShape: %s</strong>', why));
        say(sprintf('Directions learned:%s', effWords()));
        if ~isempty(runDir)
            fid = fopen(fullfile(runDir, 'log.txt'), 'w');
            if fid >= 0, fprintf(fid, '%s\n', res.log{:}); fclose(fid); end
            r = res; save(fullfile(runDir, 'result.mat'), 'r');
            if ~isempty(V) && isgraphics(V.f), try, exportgraphics(V.f, fullfile(runDir, 'window.png')); catch, end, end
        end
    end

    % ---------------- the window ----------------
    function W = makeView()
        W.f = figure('Name', 'alignStedShape', 'NumberTitle', 'off', 'Color', 'w', 'Position', [80 80 1300 720], ...
            'CloseRequestFcn', @(src, ~) onClose(src));
        W.img = axes(W.f, 'Position', [0.05 0.36 0.42 0.58]);
        W.hist = axes(W.f, 'Position', [0.55 0.58 0.42 0.36]);
        W.txt = uicontrol(W.f, 'Style', 'text', 'Units', 'normalized', 'Position', [0.52 0.03 0.46 0.48], ...
            'HorizontalAlignment', 'left', 'FontSize', 9, 'BackgroundColor', 'w', 'String', '');
        uicontrol(W.f, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.05 0.05 0.12 0.07], 'String', 'STOP', ...
            'FontWeight', 'bold', 'Callback', @(~, ~) pressStop());
    end

    function onClose(src)
        userStop = true; delete(src);
    end

    function pressStop()
        userStop = true; say('STOP pressed: the run ends after this step.');
    end

    function showScan(S, M)
        if isempty(V) || ~isgraphics(V.f), return; end
        h = V.img; cla(h, 'reset'); imagesc(h, S.a, S.b, S.img); axis(h, 'xy'); axis(h, 'tight'); hold(h, 'on'); colorbar(h);
        if ~isempty(M) && M.ok, stedShapeDraw(h, M); end
        if strcmp(S.kind, 'xy'), xlabel(h, 'x [\mum]'); ylabel(h, 'y [\mum]'); title(h, 'xy');
        else, xlabel(h, [S.kind(1) ' [\mum]']); ylabel(h, 'z [\mum]');
            if ~isempty(M), title(h, sprintf('%s  tilt %+.3f  lean %+.2f (R %d / L %d)  split %s', S.kind, M.tilt, M.lean, M.nR, M.nL, ifelse(M.split, 'YES', 'no'))); end
        end
        drawnow limitrate;
    end

    function showHist()
        if isempty(V) || ~isgraphics(V.f), return; end
        h = V.hist; cla(h); hold(h, 'on');
        plot(h, hist(:, 1), hist(:, 2), 'o-', 'DisplayName', 'tilt (um/um)');
        plot(h, hist(:, 1), hist(:, 3), 's-', 'DisplayName', 'lean (-1..1)');
        yline(h, 0, 'k:', 'HandleVisibility', 'off'); xlabel(h, 'move'); legend(h, 'Location', 'best'); grid(h, 'on');
        axL = 'xy'; ch = [1; find(diff(hist(:, 4)) ~= 0) + 1];
        for q = ch', xline(h, hist(q, 1) - 0.5, '-', upper(axL(hist(q, 4))), 'HandleVisibility', 'off', 'LabelVerticalAlignment', 'top'); end
        drawnow limitrate;
    end
end

% ================= local functions =================
function stedShapeDraw(h, M)
% the marks of the measures on a yz / xz picture
for i = find(M.band), plot(h, [min(M.a) max(M.a)], [M.b(i) M.b(i)], '-', 'Color', [1 .5 0], 'LineWidth', 1.5); end
for i = find(M.gapRows), plot(h, [min(M.a) max(M.a)], [M.b(i) M.b(i)], 'w:'); end
up = M.keep & M.b >= M.core(2); dn = M.keep & M.b < M.core(2);
plot(h, M.trace(up), M.b(up), 'r.', 'MarkerSize', 12); plot(h, M.trace(dn), M.b(dn), 'm.', 'MarkerSize', 12);
drop = isfinite(M.trace) & ~M.keep; plot(h, M.trace(drop), M.b(drop), 'wx', 'MarkerSize', 9, 'LineWidth', 2);
zk = M.b(M.keep); plot(h, polyval(M.fit, zk), zk, 'w-', 'LineWidth', 2);
plot(h, M.core(1), M.core(2), 'wp', 'MarkerSize', 14, 'MarkerFaceColor', 'w');
plot(h, M.dipL, M.dipZ, 'cv-', 'MarkerFaceColor', 'c', 'MarkerSize', 5);
plot(h, M.dipR, M.dipZ, 'cv-', 'MarkerFaceColor', 'c', 'MarkerSize', 5);
if isfield(M, 'edgeMid') && numel(M.edgeMid) >= 2, plot(h, M.edgeMid, M.edgeZ, 'g-', 'LineWidth', 2); end
if ~isempty(M.splitAt), plot(h, M.trace(M.splitAt), M.b(M.splitAt), 'go', 'MarkerSize', 13, 'LineWidth', 2); end
end

function s = lr(sd)
if sd > 0, s = 'RIGHT'; else, s = 'LEFT'; end
end

function s = pm(e)
if e > 0, s = '+'; else, s = '-'; end
end

function s = upDown(e)
if e > 0, s = 'UP'; else, s = 'DOWN'; end
end

function s = num(fix, v)
if strcmp(fix, 'tilt'), s = sprintf('%+.3f', v); else, s = sprintf('%+.2f', v); end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('centre', [], 'z', [], 'axes', 'yx', 'tiltMirror', 'sted2', 'leanMirror', 'sted1', 'mirrorAxes', [1 2], ...
    'step', 500, 'maxOneMove', 500, 'movesPerAxis', 8, 'maxRounds', 4, 'tiltDone', 0.03, 'leanDone', 0.3, ...
    'minLeanRows', 1, 'worseToReverse', Inf, 'zSpan', 5, 'zAbove', 1.5, 'zMinTop', 1.0, 'zDrift', 1.0, ...
    'latSpan', 5, 'latPoints', 25, 'zPoints', 25, 'xyWindow', 2.5, 'xyPoints', 25, 'pixelTime', 0.005, ...
    'fastScan', false, 'autoSave', [], 'powerMin', 0.01, 'powerMax', 0.3, 'peakHigh', 5000, 'peakLow', 300, ...
    'powerDown', 0.7, 'powerUp', 1.4, 'setLasers', true, 'maxTravel', 10000, 'settle_s', 0.2, 'ask', true, ...
    'live', true, 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'dirFile', 'C:\lab\piezoMirrorCalibration\stedShape_directions.mat', 'forget', false, ...
    'closeUp', true, 'closeWidth', 0.57, 'closeTilt', 0.15, 'closeLean', 0.7, 'closeLatSpan', 2, ...
    'closeZSpan', 2, 'closeZAbove', 0.75, 'closeZMinTop', 0.3, 'closeZDrift', 0.4, 'closeStep', 100, ...
    'jumpFix', true, 'closeTiltDone', 0.03, 'closeLeanDone', 0.1, 'closeMaxLength', 1.3, 'closeZSym', 0.15, 'closeTopMax', 0.2, ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'scanFcn', [], 'powerFcn', [], 'askFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignStedShape:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
o.axes = lower(char(o.axes));
if isempty(o.axes) || ~all(ismember(o.axes, 'xy')), error('alignStedShape:opts', 'axes: ''yx'', ''xy'', ''x'' or ''y''.'); end
if o.powerMin < 0.01 || o.powerMax > 0.3 || o.powerMin > o.powerMax
    error('alignStedShape:opts', 'Red power limits must stay within 0.01 .. 0.3.');
end
if o.step > 500, error('alignStedShape:opts', 'step: at most 500.'); end
end
