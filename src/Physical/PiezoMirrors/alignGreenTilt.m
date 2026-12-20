function res = alignGreenTilt(opts)
% alignGreenTilt - GREEN laser alignment on a bright bead with xz and yz
% scans: ONE green mirror (green1 by default, the mirror FARTHER from the sample,
% which walks the lean; green2 is the near one) is walked until the bead
% stands straight in yz, then in xz. Green code only: it loads and moves the
% green mirrors and never a STED mirror (alignStedTilt is the STED twin).
% The other green mirror is never moved.
%
%   res = alignGreenTilt(struct('centre', [3324.93 734.28], 'z', 4906.5));
%   res = alignGreenTilt(struct('centre', [3324.93 734.28], 'z', 4906.5, 'axes', 'x'));   % xz only
%
% Per round, first yz (the mirror's y), then xz (the mirror's x):
%   1. xy scan at the bead's z: the bead's middle (x, y).
%   2. xz scan through the middle (yz: through the middle's x), measured
%      with tiltSymmetry:
%        symmetry - the picture mirrored left-right about the bead's centre
%                   and compared: 1 = the same (straight), lower = leaning
%                   or one-sided;
%        lean     - how many um the bead moves sideways per um up in z
%                   (signed, 0 = straight); used to steer.
%      EVERY xz / yz scan centres the next one on the bead (x or y, and z):
%      the mirror moves the bead too. A scan whose picture jumps sideways
%      from one line on (the stage, not the bead: rowJump) is fixed at once
%      (lines after the jump moved back; IMAGE FIXED is printed) and measured.
%   STEERED BY THE LEAN (steerBy 'lean', the default since 20 Dec 2026):
%   3. round 1: every axis is walked, even when its first scan reads straight;
%      later rounds: an axis already straight (|lean| <= doneLean) is not walked
%      (skipStraight true: no walk when |lean| <= doneLean).
%   4. pass 1: the mirror steps (step 200 each; xz +, yz -: firstDir), one
%      scan per step, until the lean has
%      crossed 0 by leanPast, or |lean| is leanGrow worse than its best
%      (the wrong way), dimFrac, or maxTravel. Smaller steps near lean 0.
%   5. pass 2: the other way, back across the start, to the edge on the other side.
%   6. the best point: where a straight line through pass 2's leans
%      crosses 0. 7. as below, steered to lean 0 (within tolLean).
%   Rounds repeat until both axes have |lean| <= doneLean one after the
%   other with no mirror move in between.
%   steerBy 'sym' (the old way, by the symmetry):
%   3. symmetry already >= doneSym: nothing to do on this axis this round.
%   4. pass 1: the mirror steps + (one scan per step) until the symmetry is
%      edgeDrop below the best seen so far (the edge), the bead is dimmer
%      than dimFrac of its start, or maxTravel steps. Smaller steps near
%      the edge.
%   5. pass 2: the other way, back across the start, to the edge on the other side.
%   6. the best point, from pass 2's scans (all moved the same way, so their
%      counters agree): the middle between the two sides where the symmetry
%      is edgeDrop/2 below its best (else the most symmetric scan), and the
%      lean there.
%   7. it ASKS (buttons in the window): Go to the best / Back to the start /
%      Stay here / Go, and don't ask again. Then the mirror steps there
%      STEERED BY SCANS: a scan after every move, the lean brought to the
%      best point's lean (within tolLean) or the symmetry to within tolSym
%      of the best's - the step counts are only the first guess (+ and -
%      steps differ).
% Rounds repeat until both axes are measured >= doneSym one after the other
% with no mirror move in between (then it is aligned), or maxRounds.
%
% Options (struct): centre [x y] and z (um, the bead; z default: where the
%   last run left the bead (outDir\greenTilt_last.mat), else the stage's; centre default the stage's
%   position), mirror 'green1', mirrorAxes [1 2] (the mirror's axis that
%   moves for xz and for yz), axes 'yx' ('xy' = xz first, 'x' = xz only, 'y' = yz only;
%   the order is the order of the letters), maxRounds 4, steerBy 'lean'
%   ('sym' = the old way), doneLean 0.005, leanPast 0.05, leanGrow 0.1, doneSym 0.95,
%   edgeDrop 0.1, dimFrac 0.3, step 200 (every step of a pass; passAdapt true =
%   grow and shrink it as before), minStep 5 (steering), passMinStep 20
%   (the smallest step in a pass), firstDir [1 -1] (pass 1's direction for
%   [xz yz]: xz starts +, yz starts -), maxStep 80, maxTravel
%   600 (steps each way from the axis' start), maxScansPass 40, tolLean
%   0.005, tolSym 0.03, maxGuide 8, maxJump 1.0 um (the bead between two
%   scans, + 1 nm per mirror step moved), points 25 (the same number of
%   points on x, y and z, in every scan: xy 25 x 25, xz and yz 25 x 25),
%   xyWindow 2.5 um, tiltWindow [3 4.5] um (sideways, z), pixelTime
%   0.005 s, fastScan false, autoSave [] (= the GUI's box), scanRetries 2
%   (a scan with zeros is taken again, up to 2 more times), zeroWait_s 0
%   (it waits this many seconds first; STOP works while it waits),
%   settle_s 0.2, ask true, answerFcn [] (tests: answerFcn(P) returns 'go',
%   'goall', 'back', 'stay' or 'more' = continue the search), live true, outDir
%   'C:\lab\piezoMirrorCalibration', json, stageName '', scanFcn [] (tests:
%   S = scanFcn(kind, c, oo) with kind 'xy' | 'xz' | 'yz', c = [x y z] the
%   scan's centre, oo.window [a b], oo.points [na nb]; S.img (rows = b),
%   S.a, S.b the two axes), turnFcn [] (tests: tf = turnFcn(q) after each
%   pass scan, true = as the 'Wrong way - turn around' button),
%   leanPart 'all' ('upper': steer by the angle of the UPPER part only -
%   rows from upperFrom 0.8 um above the bead's centre, see upperLean; the
%   centre still follows the bead; used by alignGreenTail with green2).
% 'Wrong way - turn around' (the button above the row, any time in a pass):
% the pass ends after the scan that is running, as if it reached its edge.
% In pass 1 the mirror then goes the other way (pass 2); in pass 2 or a
% 'Continue the search' the best point is found and you are asked.
% Saved in outDir\greenTilt_<time>: scans.csv (every scan), round<r>_<xz|yz>.png
% (the window at the end of each axis), summary.txt, result.mat.
% See also tiltSymmetry, alignStedTilt (the STED twin), alignGreenLine.

if nargin < 1, opts = struct(); end
o = defaults(opts);
axisList = cell(1, numel(o.axes));
for iK = 1:numel(o.axes), axisList{iK} = [o.axes(iK) 'z']; end

% ---------------- the mirror (only this one moves) ----------------
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, {'green1', 'green2'});
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    if ~any(strcmpi(have, o.mirror))
        % the open connection was made without the green mirrors (e.g. for
        % STED): reconnect with what was open + green1 and green2, as the
        % GUI does. Nothing moves; the KIM101s keep their step counters.
        want = unique([have(:)', {'green1', 'green2'}], 'stable');
        fprintf(['The open mirror connection has %s, not %s: reconnecting with %s (nothing moves, the step ' ...
            'counters are kept; reopen PiezoMirrorGui afterwards)\n'], strjoin(have, ', '), o.mirror, strjoin(want, ', '));
        PiezoMirrors.close();
        PiezoMirrors.init(o.json, want);
        inst = PiezoMirrors.getInstanceIfExists();
        have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
        if ~any(strcmpi(have, o.mirror))
            error('alignGreenTilt:mirror', 'Mirror %s is still not in the PiezoMirrors connection (%s).', o.mirror, ...
                strjoin(have, ', '));
        end
    end
end
m = PiezoMirrors.get(o.mirror);
startPos = m.getPosition();

% ---------------- scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('alignGreenTilt:scanner', 'No stage scanner: start the lab setup (Setup.init / the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if (isempty(stageName) || (isnumeric(stageName) && isnan(stageName))) && ~isempty(getObjByName(ClassMCS2.NAME))
        stageName = ClassMCS2.NAME;         % no stage chosen in the GUI yet (e.g. after a restart): Setup 4's stage
    end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('alignGreenTilt:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.z)
        lastF = fullfile(o.outDir, 'greenTilt_last.mat');      % the bead's z where the last run ended
        if ~isempty(o.outDir) && isfile(lastF)
            Ls = load(lastF); o.z = Ls.lastC(3);
            fprintf('z %.3f um: where the last run (%s) left the bead (give ''z'' to choose another)\n', o.z, Ls.lastTime);
        else
            o.z = stage.Pos('z');
        end
    end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if numel(o.centre) ~= 2 || numel(o.z) ~= 1
    error('alignGreenTilt:centre', 'Give centre = [x y] and z of the bead (um).');
end
c = snapC([double(o.centre(:)') double(o.z)]);      % the scans' centre [x y z], follows the bead

% ---------------- output ----------------
runDir = ''; csvFile = '';
if ~isempty(o.outDir)
    runDir = fullfile(o.outDir, ['greenTilt_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
    csvFile = fullfile(runDir, 'scans.csv');
    fid = fopen(csvFile, 'w');
    if fid >= 0
        fprintf(fid, ['scan,time,round,axis,kind,pass,status,mirror,mirrorAxis,counter,fromAxisStart,x_um,y_um,z_um,' ...
            'aFrom_um,aTo_um,na,bFrom_um,bTo_um,nb,pixelTime_ms,fastScan,duration_s,beadX_um,beadY_um,beadZ_um,' ...
            'symmetry,lean,angle_deg,peak,background,note\n']);
        fclose(fid);
    else
        csvFile = '';
    end
end

% ---------------- state ----------------
userKind = '';          % '' | 'now' (STOP) | 'abort' (a check stopped the run)
abortWhy = '';
autoGo = false;         % "Go, and don't ask again"
stayAligned = false;    % this axis: you chose to stay at an aligned point found during a pass
askedAligned = false;   % this axis: already asked (asked once per axis and round)
travelLim = 0;          % this axis: steps allowed from its start (maxTravel, + maxTravel per 'Continue the search')
extending = false;      % a 'Continue the search' sweep: no 'worse than its best' edge
turnReq = false;        % you pressed 'Wrong way - turn around' during a pass
bestFrom = 1;           % this axis: the best point uses scans from this index on (the last search)
nScans = 0; scanLog = {};
iRound = 0; kindNow = 'xz'; mAx = o.mirrorAxes(1); hIdx = 1; cnt0 = 0; peak0 = NaN;
movedSince = 0;         % mirror steps since the last scan (the jump guard)
lastShift = 0;          % how far the last scan moved the centre (um)
rec = emptyRec();
lastSym = [NaN NaN];    % per axis (xz, yz): the symmetry last measured
lastLean = [NaN NaN];   % per axis: the lean last measured
byLean = strcmp(o.steerBy, 'lean');   % steer and finish by the lean (default), not the symmetry
movedAfter = [inf inf]; % per axis: mirror steps since that measurement
axesRes = struct('round', {}, 'axis', {}, 'mirror', {}, 'mirrorAxis', {}, 'cntStart', {}, 'cntEnd', {}, ...
    'symStart', {}, 'leanStart', {}, 'skipped', {}, 'edge1', {}, 'why1', {}, 'edge2', {}, 'why2', {}, ...
    'best', {}, 'choice', {}, 'reached', {}, 'symEnd', {}, 'leanEnd', {}, 'nScans', {}, 'why', {}, 'resultLine', {});
V = [];                 % the window
answer = '';            % a button's answer
if o.live, V = makeView(); end

settingsLine = sprintf(['mirror %s only (xz: its %s, yz: its %s); axes %s; aligned when both %s; steered by the %s; ' ...
    'edge = %s; at most %d rounds, %d steps each way; steps %d (%d..%d); %d points on every ' ...
    'axis (x, y, z); xy %.1f x %.1f um, xz/yz %.1f x %.1f um; %g ms per point, %s scans'], o.mirror, ...
    axLetter(o.mirrorAxes(1)), axLetter(o.mirrorAxes(2)), strjoin(axisList, ' then '), doneWords(), ...
    ifelse(strcmp(o.leanPart, 'upper'), sprintf('lean of the UPPER part (z > centre + %.1f um)', o.upperFrom), o.steerBy), ...
    edgeWords(), ...
    o.maxRounds, o.maxTravel, o.step, o.minStep, o.maxStep, o.points, o.xyWindow, o.xyWindow, o.tiltWindow(1), ...
    o.tiltWindow(2), 1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'));
fprintf(['\nalignGreenTilt: the bead at x %.3f, y %.3f, z %.3f um.\n%s\n' ...
    'Start counter: %s %s (to go back: PiezoMirrors.get(''%s'').moveTo(%s) - open loop)\n'], ...
    c(1), c(2), c(3), settingsLine, o.mirror, mat2str(startPos), o.mirror, mat2str(startPos));
if ~isempty(runDir), fprintf('Saving to %s (every scan: scans.csv)\n', runDir); end

% ---------------- rounds ----------------
stopReason = '';
for iRound = 1:o.maxRounds
    for kA = 1:numel(axisList)
        P = doAxis(axisList{kA});
        axesRes(end + 1) = P; %#ok<AGROW>
        if ~isempty(userKind) || alignedNow(), break; end
    end
    if ~isempty(userKind) || alignedNow(), break; end
end
if strcmp(userKind, 'now')
    stopReason = 'stopped by you (STOP): the mirror left where it is';
elseif strcmp(userKind, 'abort')
    stopReason = abortWhy;
elseif alignedNow()
    stopReason = sprintf('aligned: %s measured one after the other with no mirror move in between, all %s', ...
        symWords(), doneWords());
else
    stopReason = sprintf('maxRounds = %d done, not yet aligned (%s; aligned = all %s)', o.maxRounds, symWords(), doneWords());
end
endPos = m.getPosition();
if ~isempty(o.outDir) && all(isfinite(c))            % the next run starts from this z
    lastC = c; lastTime = datestr(now, 'yyyy-mm-dd HH:MM'); %#ok<NASGU>
    try, save(fullfile(o.outDir, 'greenTilt_last.mat'), 'lastC', 'lastTime'); catch, end
end

res = struct();
res.ok = alignedNow() && isempty(userKind);
res.stopReason = stopReason;
res.axes = axesRes;
res.mirror = o.mirror;
res.counterStart = startPos;
res.counterEnd = endPos;
res.centre = c;
res.lastSym = lastSym;
res.lastLean = lastLean;
res.scanLog = scanLog;
res.runDir = runDir;
res.options = o;

summary = {sprintf('==== green alignment on a bead, xz / yz scans (alignGreenTilt)  %s ====', datestr(now, 'yyyy-mm-dd HH:MM:SS')), ...
    settingsLine, sprintf('first centre x %.3f, y %.3f, z %.3f um; last x %.3f, y %.3f, z %.3f um', o.centre(1), o.centre(2), ...
    o.z, c(1), c(2), c(3))};
for iK = 1:numel(axesRes), summary{end + 1} = ['  ' axesRes(iK).resultLine]; end %#ok<AGROW>
summary = [summary, {sprintf('%d scans (every scan: scans.csv)', nScans), ...
    sprintf('counter %s: %s -> %s', o.mirror, mat2str(startPos), mat2str(endPos)), ['stopped: ' stopReason]}];
fprintf('\n%s\n', strjoin(summary, newline));
status(ifelse(res.ok, 'DONE - ALIGNED', 'DONE'), stopReason);
if ~isempty(runDir)
    fid = fopen(fullfile(runDir, 'summary.txt'), 'w');
    if fid >= 0, fprintf(fid, '%s\n', strjoin(summary, newline)); fclose(fid); end
    resSave = res;
    resSave.options.scanFcn = []; resSave.options.answerFcn = [];   % (handles do not belong in a .mat) %#ok<STRNU>
    try, save(fullfile(runDir, 'result.mat'), 'resSave'); catch, end
    fprintf('Saved to %s\n', runDir);
end

% =====================================================================
    function P = doAxis(kn)
        % one axis (xz or yz) of one round
        kindNow = kn; ax = axIndex(kn);
        mAx = o.mirrorAxes(ax); hIdx = ax;      % xz: the bead's x is c(1); yz: its y is c(2)
        P = struct('round', iRound, 'axis', kn, 'mirror', o.mirror, 'mirrorAxis', axLetter(mAx), 'cntStart', NaN, ...
            'cntEnd', NaN, 'symStart', NaN, 'leanStart', NaN, 'skipped', false, 'edge1', NaN, 'why1', '', ...
            'edge2', NaN, 'why2', '', 'best', [], 'choice', '', 'reached', false, 'symEnd', NaN, 'leanEnd', NaN, ...
            'nScans', 0, 'why', '', 'resultLine', '');
        rec = emptyRec(); stayAligned = false; askedAligned = false;
        travelLim = o.maxTravel; extending = false; bestFrom = 1;
        cnt0 = counter(); P.cntStart = cnt0; n0 = nScans;
        fprintf('\n======== round %d: %s | %s %s ========\n', iRound, upper(kn), o.mirror, axLetter(mAx));
        status(sprintf('ROUND %d, %s: xy scan to find the bead''s middle', iRound, upper(kn)), ...
            sprintf('then %s scans through it; only %s %s moves', kn, o.mirror, axLetter(mAx)));
        if ~xyFind(), finish('stopped at the xy scan'); return; end

        status(sprintf('ROUND %d, %s: the first %s scan', iRound, upper(kn), kn), 'symmetry and lean at the start');
        q = tiltScan(0);
        if ~halted() && ~q.lost && lastShift > 0.25 * min(o.tiltWindow)
            fprintf('      (the bead was %.2f um from the window''s centre: once more, centred on it)\n', lastShift);
            q = tiltScan(0);
        end
        if halted(), finish('stopped'); return; end
        if q.lost
            abort(sprintf('no bright bead in the %s scan (round %d) - mirror left where it is', kn, iRound));
            finish(abortWhy); return
        end
        peak0 = q.peak; P.symStart = q.sym; P.leanStart = q.lean;
        if (o.skipStraight || iRound > 1) && byLean && abs(q.lean) <= o.doneLean
            P.skipped = true;
            fprintf('   %s lean %+.3f (|lean| <= %.3f): nothing to do on this axis this round.\n', kn, q.lean, o.doneLean);
            finish(sprintf('already straight (lean %+.3f, |lean| <= %.3f): no move', q.lean, o.doneLean)); return
        elseif (o.skipStraight || iRound > 1) && ~byLean && q.sym >= o.doneSym
            P.skipped = true;
            fprintf('   %s symmetry %.3f >= %.2f: nothing to do on this axis this round.\n', kn, q.sym, o.doneSym);
            finish(sprintf('already symmetric (%.3f >= %.2f): no move', q.sym, o.doneSym)); return
        end

        % ---- pass 1: firstDir (xz +, yz -) to the edge ----
        d1 = o.firstDir(ax);
        if byLean
            edgeTxt = sprintf('until the lean is %.2f past 0 (the edge), or %.2f worse than its best', o.leanPast, o.leanGrow);
        else
            edgeTxt = sprintf('until the symmetry is %.2f below its best (the edge)', o.edgeDrop);
        end
        status(sprintf('ROUND %d, %s - PASS 1: %s %s %s steps', iRound, upper(kn), o.mirror, axLetter(mAx), sgnTxt(d1)), ...
            sprintf('one %s scan per step, %s', kn, edgeTxt));
        [P.edge1, P.why1] = sweep(d1, 1);
        if stayAligned, P.choice = 'stay'; P.reached = true; finish(P.why1); return; end
        if ~isempty(userKind), finish(P.why1); return; end
        % ---- pass 2: - across to the other edge ----
        status(sprintf('ROUND %d, %s - PASS 2: %s %s %s steps', iRound, upper(kn), o.mirror, axLetter(mAx), sgnTxt(-d1)), ...
            sprintf('back across the start to the edge on the other side, %s', edgeTxt));
        [P.edge2, P.why2] = sweep(-d1, 2);
        if stayAligned, P.choice = 'stay'; P.reached = true; finish(P.why2); return; end
        if ~isempty(userKind), finish(P.why2); return; end

        % ---- the best point (again after each 'Continue the search') ----
        nMore = 0;
        while true
        B = bestPoint();
        P.best = B;
        fprintf('   best point: %s at %+d steps from this axis'' start: symmetry %.3f, lean %+.3f (%s)\n', ...
            [o.mirror ' ' axLetter(mAx)], round(B.cnt - cnt0), B.sym, B.lean, B.why);
        k2 = rec.pass == 2 & isfinite(rec.sym);
        if contains(P.why1, 'no edge') && contains(P.why2, 'no edge') && nnz(k2) >= 2 && range2(rec.sym(k2)) < o.edgeDrop / 2
            fprintf(['   NOTE: %s %s hardly changes the %s picture over +-%d steps (symmetry %.3f..%.3f). If the ' ...
                'mirror''s axes are turned against the stage''s, try mirrorAxes [%d %d].\n'], o.mirror, axLetter(mAx), ...
                kn, o.maxTravel, min(rec.sym(k2)), max(rec.sym(k2)), o.mirrorAxes(2), o.mirrorAxes(1));
        end
        plotRecs(B);
        if ~isfinite(B.cnt)
            P.choice = 'stay';
            finish(['no best point: ' B.why ' - the mirror stays']); return
        end
        P.choice = askUser(P, B);
        if ~isempty(userKind), finish('stopped at the question'); return; end
        if ~strcmp(P.choice, 'more'), break; end
        % ---- Continue the search: the best was a local minimum. Search
        % maxTravel further out, past the edge on the more promising side
        % (its outermost scan nearer lean 0 / more symmetric; a tie: the
        % mirror's side), with no 'worse than its best' edge; then ask again.
        nMore = nMore + 1;
        dX = moreSide();
        travelLim = travelLim + o.maxTravel;
        far = cnt0 + dX * max([0; dX * (rec.cnt(:) - cnt0)]);    % the outermost scanned point on that side
        if dX * (far - counter()) > 0
            fprintf('   to the %s side''s outermost scanned point (%+d steps, by the counter, no scans on the way)\n', ...
                sgnTxt(dX), round(far - cnt0));
            while dX * (far - counter()) > 0, moveMirror(dX * min(o.maxTravel, dX * (far - counter()))); end
        end
        status(sprintf('ROUND %d, %s - CONTINUE THE SEARCH (%d): %s %s %s steps', iRound, upper(kn), nMore, o.mirror, ...
            axLetter(mAx), sgnTxt(dX)), sprintf(['past the edge, up to %d steps from the start; the best point is ' ...
            'then found from these scans'], travelLim));
        fprintf('   CONTINUE THE SEARCH (%d): %s steps from %+d, up to %d from the start\n', nMore, sgnTxt(dX), ...
            round(counter() - cnt0), travelLim);
        bestFrom = numel(rec.cnt) + 1;
        q0 = tiltScan(2);                        % where this search starts
        if halted() || q0.lost, finish('stopped at the start of the search'); return; end
        extending = true;
        [~, eW] = sweep(dX, 2);
        extending = false;
        P.why2 = sprintf('%s | search %d: %s', P.why2, nMore, eW);
        if stayAligned, P.choice = 'stay'; P.reached = true; finish(eW); return; end
        if ~isempty(userKind), finish(eW); return; end
        end
        switch P.choice
            case 'go'
                status(sprintf('ROUND %d, %s: to the best point, steered by %s scans', iRound, upper(kn), kn), ...
                    sprintf('target lean %+.3f (symmetry %.3f there)', B.lean, B.sym));
                P.reached = steer(B.lean, ifelse(byLean, NaN, B.sym), B.cnt, B.slope, 3);
            case 'back'
                status(sprintf('ROUND %d, %s: back to the start, steered by %s scans', iRound, upper(kn), kn), ...
                    sprintf('target lean %+.3f (the start)', P.leanStart));
                P.reached = steer(P.leanStart, NaN, cnt0, B.slope, 4);
            otherwise
                P.reached = true;
        end
        finish(sprintf('%s: %s', P.choice, ifelse(P.reached, 'reached', 'not reached in maxGuide scans')));

        function finish(why)
            P.why = why;
            P.cntEnd = counter(); P.nScans = nScans - n0;
            g = find(isfinite(rec.sym), 1, 'last');
            if ~isempty(g) && rec.cnt(g) == P.cntEnd
                P.symEnd = rec.sym(g); P.leanEnd = rec.lean(g);
                lastSym(ax) = P.symEnd; lastLean(ax) = P.leanEnd; movedAfter(ax) = 0;
            end
            P.resultLine = sprintf(['round %d, %s (%s %s): symmetry %.3f -> %.3f, lean %+.3f -> %+.3f; edges %s ' ...
                '(%s | %s); best %s; counter %d -> %d; %d scans; %s'], iRound, kn, o.mirror, axLetter(mAx), P.symStart, ...
                P.symEnd, P.leanStart, P.leanEnd, mat2str(round([P.edge1 P.edge2] - cnt0)), P.why1, P.why2, ...
                bestWords(P.best, P.cntStart), P.cntStart, P.cntEnd, P.nScans, why);
            fprintf('   %s\n', P.resultLine);
            plotRecs(P.best);
            if ~isempty(V) && ~isempty(runDir)
                snapshot(fullfile(runDir, sprintf('round%d_%s.png', iRound, kn)));
            end
        end
    end

    function [edgeCnt, why] = sweep(dirn, passNo)
        % steps in one direction, one scan per step, until the edge
        edgeCnt = NaN; why = '';
        turnReq = false;                      % a press before this pass does not count
        S = o.step;
        if byLean, [edgeCnt, why] = sweepLean(dirn, passNo); return; end
        g = find(isfinite(rec.sym), 1, 'last');
        if passNo == 1, best = rec.sym(g); else, best = -inf; end
        prev = rec.sym(g);
        for kS = 1:o.maxScansPass
            left = travelLim - dirn * (counter() - cnt0);
            if left <= 0
                why = sprintf('%d steps from the start (maxTravel): no edge', travelLim); edgeCnt = counter(); return
            end
            moveMirror(dirn * min(S, left));
            q = tiltScan(passNo);
            if halted(), why = 'stopped'; return; end
            if wrongWay(q), why = sprintf('you said: the wrong way (turned at %+d steps)', round(counter() - cnt0)); edgeCnt = counter(); return; end
            if q.lost, why = 'the bead was lost'; edgeCnt = counter(); return; end
            if dirn * (counter() - cnt0) > 0 && q.peak < o.dimFrac * peak0   % (only on this pass's own side: pass 2 starts on the other, dim edge)
                why = sprintf('too dim (%.0f%% of the start)', 100 * q.peak / peak0); edgeCnt = counter(); return
            end
            if alignedHere(q), why = sprintf('aligned point (symmetry %.3f): you chose to stay here', q.sym); edgeCnt = counter(); return; end
            best = max(best, q.sym);
            if ~extending && q.sym <= best - o.edgeDrop
                why = sprintf('the edge: symmetry %.3f, %.3f below the best %.3f', q.sym, best - q.sym, best);
                edgeCnt = counter(); return
            end
            if ~o.passAdapt
                % fixed step: always o.step
            elseif q.sym <= best - 0.6 * o.edgeDrop
                S = max(o.minStep, round(S / 2));           % near the edge: small steps
            elseif abs(q.sym - prev) < 0.02
                S = min(o.maxStep, 2 * S);                  % hardly changes: bigger steps
            end
            prev = q.sym;
        end
        why = sprintf('%d scans (maxScansPass): no edge', o.maxScansPass); edgeCnt = counter();
    end

    function [edgeCnt, why] = sweepLean(dirn, passNo)
        % steerBy 'lean': steps in one direction, one scan per step, until
        % the lean has crossed 0 by leanPast (the edge: the straight point
        % is behind), or |lean| is leanGrow worse than the best |lean| seen
        % in this pass (going the wrong way)
        edgeCnt = NaN; why = '';
        S = o.step;
        g = find(isfinite(rec.lean), 1, 'last');
        L0 = rec.lean(g); best = abs(L0); prev = L0;
        if passNo == 2, sgn0 = NaN; else, sgn0 = sign(L0); end
        for kS = 1:o.maxScansPass
            left = travelLim - dirn * (counter() - cnt0);
            if left <= 0
                why = sprintf('%d steps from the start (maxTravel): no edge', travelLim); edgeCnt = counter(); return
            end
            moveMirror(dirn * min(S, left));
            q = tiltScan(passNo);
            if halted(), why = 'stopped'; return; end
            if wrongWay(q), why = sprintf('you said: the wrong way (turned at %+d steps)', round(counter() - cnt0)); edgeCnt = counter(); return; end
            if q.lost, why = 'the bead was lost'; edgeCnt = counter(); return; end
            if dirn * (counter() - cnt0) > 0 && q.peak < o.dimFrac * peak0   % (only on this pass's own side: pass 2 starts on the other, dim edge)
                why = sprintf('too dim (%.0f%% of the start)', 100 * q.peak / peak0); edgeCnt = counter(); return
            end
            if ~isfinite(q.lean), continue; end
            if alignedHere(q), why = sprintf('aligned point (lean %+.3f): you chose to stay here', q.lean); edgeCnt = counter(); return; end
            if isnan(sgn0) && abs(q.lean) > o.leanPast, sgn0 = sign(q.lean); end   % pass 2: the side it starts on
            if isfinite(sgn0) && sgn0 ~= 0 && sign(q.lean) == -sgn0 && abs(q.lean) >= o.leanPast
                why = sprintf('the edge: lean %+.3f, past 0 by %.2f or more', q.lean, o.leanPast);
                edgeCnt = counter(); return
            end
            best = min(best, abs(q.lean));
            if ~extending && abs(q.lean) >= best + o.leanGrow
                why = sprintf('the edge: lean %+.3f, %.3f worse than the best %.3f (the wrong way)', q.lean, ...
                    abs(q.lean) - best, best);
                edgeCnt = counter(); return
            end
            if ~o.passAdapt
                % fixed step: always o.step (200)
            elseif abs(q.lean - prev) < 0.02
                S = min(o.maxStep, 2 * S);                  % the lean hardly changes: bigger steps
            elseif abs(q.lean) < abs(prev) && abs(q.lean) <= 2 * o.leanPast
                S = max(o.passMinStep, round(S / 2));       % really getting closer to 0: smaller steps
            end
            prev = q.lean;
        end
        why = sprintf('%d scans (maxScansPass): no edge', o.maxScansPass); edgeCnt = counter();
    end

    function B = bestPoint()
        % the best point from pass 2's scans
        B = struct('cnt', NaN, 'sym', NaN, 'lean', NaN, 'slope', NaN, 'cA', NaN, 'cB', NaN, 'why', '');
        if byLean, B = bestLean(B); return; end
        k = find(rec.pass == 2 & isfinite(rec.sym) & isfinite(rec.lean));
        kM = k(k >= bestFrom);
        if bestFrom > 1 && numel(kM) >= 3, k = kM; end
        if numel(k) < 3, B.why = sprintf('only %d usable scans in pass 2', numel(k)); return; end
        cc = rec.cnt(k); s = rec.sym(k); L = rec.lean(k);
        [sMax, iM] = max(s);
        lev = sMax - o.edgeDrop / 2;
        i1 = find(s(1:iM) < lev, 1, 'last');
        i2 = find(s(iM:end) < lev, 1, 'first');
        if ~isempty(i1), B.cA = cc(i1) + (lev - s(i1)) / (s(i1 + 1) - s(i1)) * (cc(i1 + 1) - cc(i1)); end
        if ~isempty(i2)
            i2 = i2 + iM - 1;
            B.cB = cc(i2 - 1) + (lev - s(i2 - 1)) / (s(i2) - s(i2 - 1)) * (cc(i2) - cc(i2 - 1));
        end
        if isfinite(B.cA) && isfinite(B.cB)
            B.cnt = round((B.cA + B.cB) / 2);
            B.why = sprintf('the middle between the two sides where the symmetry is %.3f (%.2f below its best %.3f)', ...
                lev, o.edgeDrop / 2, sMax);
        else
            B.cnt = cc(iM);
            B.why = sprintf('the most symmetric scan (%.3f): the symmetry did not drop %.2f on %s', sMax, ...
                o.edgeDrop / 2, ifelse(isfinite(B.cA) || isfinite(B.cB), 'one side', 'either side'));
        end
        [cu, iu] = unique(cc);
        if numel(cu) >= 2
            B.sym = interp1(cu, s(iu), B.cnt, 'linear', NaN);
            B.lean = interp1(cu, L(iu), B.cnt, 'linear', NaN);
        end
        if ~isfinite(B.sym), B.sym = sMax; B.lean = L(iM); end
        % how the lean changes with the counter near the best point
        span = max(cc) - min(cc);
        near = abs(cc - B.cnt) <= max(3 * o.maxStep, 0.3 * span);
        if nnz(near) < 3, near = true(size(cc)); end
        pf = polyfit(cc(near), L(near), 1);
        B.slope = pf(1);
    end

    function B = bestLean(B)
        % steerBy 'lean': where a straight line through pass 2's leans
        % (against the counter) crosses 0
        k = find(rec.pass == 2 & isfinite(rec.lean));
        kM = k(k >= bestFrom);                   % after 'Continue the search': that search's scans
        if bestFrom > 1 && numel(kM) >= 3, k = kM; end
        if numel(k) < 3      % few pass-2 scans (big steps): use pass 1's and the start too
            k = find(ismember(rec.pass, [0 1 2]) & isfinite(rec.lean));
        end
        if numel(k) < 3, B.why = sprintf('only %d usable scans', numel(k)); return; end
        cc = rec.cnt(k); L = rec.lean(k); s = rec.sym(k);
        near = abs(L) <= 0.3;
        if nnz(near) < 3, [~, ord] = sort(abs(L)); near = false(size(L)); near(ord(1:3)) = true; end
        pf = polyfit(cc(near), L(near), 1);
        B.slope = pf(1);
        if ~(abs(pf(1)) > 0) || ~isfinite(pf(1)) || range2(L) < 2 * o.tolLean
            [~, iM] = min(abs(L)); B.cnt = cc(iM); B.lean = L(iM); B.sym = s(iM);
            B.why = sprintf('the straightest scan (lean %+.3f): the lean hardly changes with the mirror', L(iM));
            return
        end
        c0z = -pf(2) / pf(1);
        if c0z < min(cc) || c0z > max(cc)
            [~, iM] = min(abs(L)); B.cnt = cc(iM); B.lean = L(iM);
            B.why = sprintf('the straightest scan (lean %+.3f): lean 0 is outside the scanned range', L(iM));
        else
            B.cnt = round(c0z); B.lean = 0;
            B.why = sprintf('lean 0 on a straight line through %d scans (%.4f lean per step)', nnz(near), pf(1));
        end
        [cu, iu] = unique(cc);
        B.sym = NaN;
        if numel(cu) >= 2, B.sym = interp1(cu, s(iu), B.cnt, 'linear', NaN); end
    end

    function ok = steer(tL, tS, tC, slope, passNo)
        % to the lean tL (counter tC as the first guess), a scan after every
        % move. Arrived: the lean within tolLean of tL, or (to the best point
        % only: tS finite) the symmetry within tolSym of the best's tS.
        ok = false;
        arrived = @(qL_, qS_) abs(qL_ - tL) <= o.tolLean || (isfinite(tS) && qS_ >= tS - o.tolSym);
        g = find(isfinite(rec.sym), 1, 'last');
        if isempty(g), return; end
        qL = rec.lean(g); qS = rec.sym(g);
        % the lean must change clearly along the pass, else steer by counter
        k2 = rec.pass == 2 & isfinite(rec.lean);
        if nnz(k2) < 3, k2 = ismember(rec.pass, [0 1 2]) & isfinite(rec.lean); end   % few pass-2 scans (big steps)
        useLean = isfinite(slope) && slope ~= 0 && nnz(k2) >= 3 && range2(rec.lean(k2)) >= 2 * o.tolLean;
        for gg = 1:o.maxGuide
            err = qL - tL;
            if arrived(qL, qS), ok = true; return; end
            if useLean
                n = round(-err / slope);
            else
                n = round(tC - counter());
            end
            n = max(-4 * o.maxStep, min(4 * o.maxStep, n));
            room = travelLim - sign(n) * (counter() - cnt0);      % never beyond maxTravel from the start
            n = sign(n) * min(abs(n), max(room, 0));
            if n == 0
                if useLean && room > 0, n = -sign(err / slope) * o.minStep; else, return; end
            end
            moveMirror(n);
            q = tiltScan(passNo);
            if halted() || q.lost, return; end
            dL = q.lean - qL;
            if useLean && abs(n) >= 10 && isfinite(dL) && dL ~= 0
                sNew = dL / n;
                if sign(sNew) == sign(slope) && abs(sNew) >= abs(slope) / 3 && abs(sNew) <= 3 * abs(slope)
                    slope = (slope + sNew) / 2;
                end
            end
            qL = q.lean; qS = q.sym;
        end
        ok = arrived(qL, qS);
    end

    % ================= scans =================
    function ok = xyFind()
        % an xy scan at the bead's z: its middle
        ok = false; recentred = false; tries = 0;
        while tries <= o.scanRetries
            userStop();
            if halted(), return; end
            [S, err] = rawScan('xy', c);
            if ~scanOk(S.img)
                tries = tries + 1;
                logScan('xy', 0, 'not used', S, [], sprintf('%d zero points%s', nnz(~(S.img > 0)), errNote(err)));
                if tries <= o.scanRetries, zeroWait('xy', nnz(~(S.img > 0))); end
                continue
            end
            X = xyMiddle(S.img, S.a, S.b, c(1:2));
            logScan('xy', 0, 'used', S, X, '');
            showScan(S, X);
            if X.lost
                abort(sprintf('no bright bead in the xy scan at z %.2f um (round %d, %s) - mirror left where it is', ...
                    c(3), iRound, kindNow));
                return
            end
            d = norm(X.c - c(1:2));
            c(1:2) = snapC(X.c);
            if d > 0.8 && ~recentred
                fprintf('      (the middle is %.2f um from the window''s centre: once more, centred on it)\n', d);
                recentred = true;
                continue
            end
            ok = true; return
        end
        abort(sprintf('xy scan incomplete %d times in a row - the lab scanner keeps losing count; mirror left where it is', ...
            o.scanRetries + 1));
    end

    function q = tiltScan(passNo)
        % one xz / yz scan at the centre c: measured, recorded, shown, and
        % the centre moved onto the bead
        q = struct('sym', NaN, 'lean', NaN, 'angle', NaN, 'c', [NaN NaN], 'w', [NaN NaN], 'peak', NaN, ...
            'bg', NaN, 'noise', NaN, 'lost', true);
        lastShift = 0;
        for t = 1:(1 + o.scanRetries)
            userStop();
            if halted(), return; end
            [S, err] = rawScan(kindNow, c);
            if ~scanOk(S.img)
                logScan(kindNow, passNo, 'not used', S, [], sprintf('%d zero points%s', nnz(~(S.img > 0)), errNote(err)));
                if t <= o.scanRetries, zeroWait(kindNow, nnz(~(S.img > 0))); end
                continue
            end
            jumpNote = '';
            if o.jumpCheck
                J = rowJump(S.img, S.a, S.b);
                if J.found
                    jw = sprintf('the picture jumped %+.2f um in %s between z %.2f and %.2f (the stage, not the bead)', ...
                        J.shift, axLetter(hIdx), J.b(1), J.b(2));
                    % no rescan: the lines after the jump are moved back, and
                    % symmetry, lean and centre are measured on the fixed picture
                    S.img = J.img;
                    jumpNote = [jw ' - IMAGE FIXED: lines after it moved back, analysis on the fixed image'];
                    fprintf('\n      <strong>*** IMAGE FIXED: %s scan jumped %+.2f um in %s from z %.2f on - lines moved back; symmetry and lean measured on the fixed image ***</strong>\n\n', ...
                        kindNow, J.shift, axLetter(hIdx), J.b(2));
                end
            end
            q = tiltSymmetry(S.img, S.a, S.b, struct('hint', [c(hIdx) c(3)]));
            if strcmp(o.leanPart, 'upper') && ~q.lost
                % steer by the UPPER part's angle (the tilted line above the
                % bead); the centre still follows the bead itself
                U = upperLean(S.img, S.a, S.b, q, struct('upperFrom', o.upperFrom));
                q.leanAll = q.lean; q.lean = U.lean; q.angle = U.angle;
                if ~isfinite(U.lean)
                    fprintf('      (no upper part to measure: %d rows with light above the bead - this scan does not steer)\n', U.nRows);
                end
            end
            note = jumpNote; stopNote = '';
            if ~q.lost
                newC = c; newC(hIdx) = q.c(1); newC(3) = q.c(2); newC = snapC(newC);
                lastShift = norm(newC([hIdx 3]) - c([hIdx 3]));
                lim = o.maxJump + 0.001 * movedSince;
                if passNo > 0 && lastShift > lim
                    stopNote = sprintf(['the bead jumped %.2f um since the last scan (more than %.2f um after %d mirror ' ...
                        'steps: another bead?)'], lastShift, lim, movedSince);
                else
                    if lastShift >= 0.01
                        cn = sprintf('next scan centred on the bead: %s %.2f -> %.2f, z %.2f -> %.2f', ...
                            axLetter(hIdx), c(hIdx), newC(hIdx), c(3), newC(3));
                        if isempty(jumpNote), note = cn; else, note = [jumpNote '; ' cn]; end
                    end
                    c = newC;
                end
            end
            movedSince = 0;
            rec.cnt(end + 1, 1) = counter(); rec.sym(end + 1, 1) = q.sym; rec.lean(end + 1, 1) = q.lean;
            rec.peak(end + 1, 1) = q.peak; rec.pass(end + 1, 1) = passNo; rec.scanNo(end + 1, 1) = nScans + 1;
            logScan(kindNow, passNo, 'used', S, q, note);
            showScan(S, q);
            plotRecs([]);
            if ~isempty(stopNote), abort(sprintf('%s - mirror left where it is. Run again', stopNote)); end
            return
        end
        abort(sprintf('%s scan incomplete %d times in a row - the lab scanner keeps losing count; mirror left where it is', ...
            kindNow, 1 + o.scanRetries));
    end

    function zeroWait(kind, nZero)
        % a scan came back with zeros (the scanner lost count): wait, then it
        % is taken again; STOP ends the wait
        if o.zeroWait_s <= 0, return; end
        fprintf('      %s scan had %d zero points: waiting %g s, then scanning again\n', kind, nZero, o.zeroWait_s);
        status(sprintf('%s scan had %d zero points - waiting %g s, then scanning again', kind, nZero, o.zeroWait_s), ...
            'The lab scanner lost count (zero points). Nothing was moved. STOP ends the wait.');
        tw = tic;
        while toc(tw) < o.zeroWait_s
            userStop();
            if halted(), return; end
            pause(min(0.2, max(0, o.zeroWait_s - toc(tw))));
        end
    end

    function [S, msg] = rawScan(kind, cc)
        % one call of the scanner (or the test's scan function)
        msg = ''; lastwarn('');
        oo = struct('pixelTime', o.pixelTime, 'fastScan', o.fastScan, 'autoSave', o.autoSave);
        if strcmp(kind, 'xy')
            oo.window = [o.xyWindow o.xyWindow]; oo.points = [o.points o.points];
        else
            oo.window = o.tiltWindow; oo.points = [o.points o.points];
        end
        t0 = tic;
        try
            if ~isempty(o.scanFcn), S = o.scanFcn(kind, cc, oo); else, S = labScan(kind, cc, oo); end
            S.img = double(S.img(:, :, 1));
            if ~isequal(size(S.img), [numel(S.b) numel(S.a)]), error('alignGreenTilt:size', 'scan size'); end
        catch e
            msg = e.message;
            hw = oo.window / 2;
            ca = cc(1); cb = cc(2);
            if strcmp(kind, 'xz'), cb = cc(3); elseif strcmp(kind, 'yz'), ca = cc(2); cb = cc(3); end
            S = struct('img', zeros(oo.points(2), oo.points(1)), 'a', ca + linspace(-hw(1), hw(1), oo.points(1)), ...
                'b', cb + linspace(-hw(2), hw(2), oo.points(2)));
        end
        S.a = double(S.a(:)'); S.b = double(S.b(:)');
        S.kind = kind; S.c = cc; S.duration = toc(t0);
        if isempty(msg), msg = lastwarn; end
    end

    function S = labScan(kind, cc, oo)
        % an xy, xz or yz scan around cc = [x y z]
        sp = StageScanParams();
        hw = oo.window / 2;
        switch kind
            case 'xy'
                sp.from = [cc(1) - hw(1), cc(2) - hw(2), cc(3)];
                sp.to = [cc(1) + hw(1), cc(2) + hw(2), cc(3)];
                sp.numPoints = [oo.points(1) oo.points(2) 1];
                sp.isFixed = [false false true];
            case 'xz'
                sp.from = [cc(1) - hw(1), cc(2), cc(3) - hw(2)];
                sp.to = [cc(1) + hw(1), cc(2), cc(3) + hw(2)];
                sp.numPoints = [oo.points(1) 1 oo.points(2)];
                sp.isFixed = [false true false];
            case 'yz'
                sp.from = [cc(1), cc(2) - hw(1), cc(3) - hw(2)];
                sp.to = [cc(1), cc(2) + hw(1), cc(3) + hw(2)];
                sp.numPoints = [1 oo.points(1) oo.points(2)];
                sp.isFixed = [true false false];
        end
        sp.fixedPos = cc;
        sp.pixelTime = oo.pixelTime;
        sp.continuous = false;
        sp.fastScan = oo.fastScan;
        sp.autoSave = oo.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        a = sp.getFirstScanAxisVector(); b = sp.getSecondScanAxisVector();
        if isempty(img) || ~isnumeric(img) || ~isequal(size(img(:, :, 1)), [numel(b) numel(a)])
            img = zeros(numel(b), numel(a));
        end
        S = struct('img', double(img(:, :, 1)), 'a', a, 'b', b);
    end

    function logScan(kind, passNo, status_, S, q, note)
        nScans = nScans + 1;
        cnt = counter();
        bx = NaN; by = NaN; bz = NaN; sy = NaN; le = NaN; an = NaN; pk = NaN; bgv = NaN;
        if ~isempty(q) && ~q.lost
            if strcmp(kind, 'xy')
                bx = q.c(1); by = q.c(2); bz = S.c(3);
            else
                bx = S.c(1); by = S.c(2); bz = q.c(2);
                if strcmp(kind, 'xz'), bx = q.c(1); else, by = q.c(1); end
                sy = q.sym; le = q.lean; an = q.angle;
            end
        end
        if ~isempty(q), pk = q.peak; bgv = q.bg; end
        pn = ifelse(strcmp(kind, 'xy'), 'xy', passName(passNo));
        line = sprintf(['   scan %3d  %s  round %d %-3s %-8s %-8s | %s %s %d (%+d) | x %.2f y %.2f z %.2f | %.1f s | ' ...
            'bead (%.3f, %.3f, %.3f) symmetry %.3f lean %+.3f (%+.1f deg) peak %.0f%s'], nScans, ...
            datestr(now, 'HH:MM:SS'), iRound, kindNow, pn, status_, o.mirror, axLetter(mAx), cnt, cnt - cnt0, ...
            S.c(1), S.c(2), S.c(3), S.duration, bx, by, bz, sy, le, an, pk, ifelse(isempty(note), '', ['  ' note]));
        fprintf('%s\n', line);
        scanLog{end + 1} = line;
        if isempty(csvFile), return; end
        fid = fopen(csvFile, 'a');
        if fid < 0, return; end
        fprintf(fid, ['%d,%s,%d,%s,%s,%s,%s,%s,%s,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%.4f,%.4f,%d,%g,%d,%.2f,' ...
            '%.4f,%.4f,%.4f,%.4f,%.4f,%.2f,%.1f,%.1f,"%s"\n'], nScans, datestr(now, 'HH:MM:SS'), iRound, kindNow, kind, ...
            pn, status_, o.mirror, axLetter(mAx), cnt, cnt - cnt0, S.c(1), S.c(2), S.c(3), min(S.a), max(S.a), numel(S.a), ...
            min(S.b), max(S.b), numel(S.b), 1000 * o.pixelTime, o.fastScan, S.duration, bx, by, bz, sy, le, an, pk, ...
            bgv, strrep(note, '"', ''''));
        fclose(fid);
    end

    % ================= the mirror =================
    function moveMirror(n)
        if n == 0, return; end
        d = [0 0]; d(mAx) = n;
        m.moveBy(d);
        movedSince = movedSince + abs(n);
        movedAfter = movedAfter + abs(n);
        if o.settle_s > 0, pause(o.settle_s); end
    end

    function v = counter()
        pp = m.getPosition();
        v = pp(mAx);
    end

    % ================= questions, stop =================
    function choice = askUser(P, B)
        q = sprintf(['Move %s %s to the best point? It is at about %+d steps from this axis'' start (symmetry %.3f, ' ...
            'lean %+.3f there); the mirror is now at %+d (symmetry %.3f). It is steered there by %s scans.'], ...
            o.mirror, axLetter(mAx), round(B.cnt - cnt0), B.sym, B.lean, counter() - cnt0, lastOf(rec.sym), kindNow);
        fprintf(['   QUESTION: %s\n   Go to the best  /  Go, and don''t ask again  /  Back to the start  /  Stay here' ...
            '  /  Continue the search (a local minimum)\n'], q);
        if ~o.ask || autoGo
            choice = 'go';
        elseif ~isempty(o.answerFcn)
            choice = lower(char(o.answerFcn(P)));
        elseif ~isempty(V) && isvalid(V.fig)
            status(sprintf('WHAT TO DO: answer the question - move %s %s to the best point?', o.mirror, axLetter(mAx)), q);
            choice = waitAnswer();
        else
            r = input('   [g]o / go [a]nd don''t ask again / [b]ack / [s]tay / [c]ontinue the search: ', 's');
            switch lower(strtrim(r))
                case {'a', 'goall'}, choice = 'goall';
                case {'b', 'back'}, choice = 'back';
                case {'s', 'stay'}, choice = 'stay';
                case {'c', 'more'}, choice = 'more';
                otherwise, choice = 'go';
            end
        end
        if strcmp(choice, 'goall'), autoGo = true; choice = 'go'; end
        if ~any(strcmp(choice, {'go', 'back', 'stay', 'more'})), choice = 'stay'; end
        fprintf('   your answer: %s\n', choice);
    end

    function d = moreSide()
        % the side to search further: the outermost scan nearer lean 0
        % (steerBy 'sym': more symmetric); a tie: the side the mirror is on
        k_ = find(isfinite(rec.lean) & isfinite(rec.sym));
        x_ = rec.cnt(k_) - cnt0;
        [~, iL] = min(x_); [~, iR] = max(x_);
        if byLean, vL = abs(rec.lean(k_(iL))); vR = abs(rec.lean(k_(iR)));
        else, vL = -rec.sym(k_(iL)); vR = -rec.sym(k_(iR)); end
        if isempty(k_) || vL == vR
            d = sign(counter() - cnt0); if d == 0, d = 1; end
        else
            d = ifelse(vL < vR, -1, 1);
        end
    end

    function tf = alignedHere(q)
        % during a pass: this scan is aligned (|lean| <= doneLean, or with
        % steerBy 'sym' symmetry >= doneSym). Asked once per axis and round:
        % stay here (the pass ends, the mirror stays) or continue the pass.
        tf = false;
        if askedAligned || halted() || q.lost, return; end
        if byLean, ok_ = abs(q.lean) <= o.doneLean; else, ok_ = q.sym >= o.doneSym; end
        if ~ok_, return; end
        askedAligned = true;
        qq = sprintf(['ALIGNED POINT REACHED: %s %s at %+d steps from this axis'' start, lean %+.3f, symmetry %.3f ' ...
            '(%s). Stay here, or continue the pass?'], o.mirror, axLetter(mAx), counter() - cnt0, q.lean, q.sym, doneWords());
        fprintf('\n   <strong>%s</strong>\n   Stay here (aligned)  /  Continue the pass\n', qq);
        if ~o.ask
            ch = 'continue';
        elseif ~isempty(o.answerFcn)
            ch = lower(char(o.answerFcn(struct('question', 'aligned', 'lean', q.lean, 'sym', q.sym))));
        elseif ~isempty(V) && isvalid(V.fig)
            status('WHAT TO DO: an aligned point is reached - stay here or continue the pass?', qq);
            ch = waitButtons({'Stay here (aligned)', 'Continue the pass'}, {'here', 'continue'});
        else
            r = input('   [s]tay here / [c]ontinue: ', 's');
            ch = ifelse(any(strcmpi(strtrim(r), {'s', 'stay', 'here'})), 'here', 'continue');
        end
        tf = any(strcmp(ch, {'here', 'stay'})) && isempty(userKind);
        stayAligned = tf;
        fprintf('   your answer: %s\n', ifelse(tf, 'stay here', 'continue'));
    end

    function ch = waitButtons(labels, keys)
        % buttons 2.. relabelled for one question, then put back
        old = get(V.btn(2:end), 'String'); oldCb = get(V.btn(2:end), 'Callback');
        n_ = numel(labels);
        for kb = 1:n_
            set(V.btn(kb + 1), 'String', labels{kb}, 'Callback', @(~, ~) onButton(keys{kb}));
        end
        answer = '';
        set(V.btn(2:n_ + 1), 'Enable', 'on');
        while isempty(answer) && isvalid(V.fig)
            drawnow; pause(0.1);
        end
        if isvalid(V.fig)
            for kb = 2:numel(V.btn), set(V.btn(kb), 'String', old{kb - 1}, 'Callback', oldCb{kb - 1}, 'Enable', 'off'); end
        end
        if strcmp(answer, 'stop') || isempty(answer)
            userKind = 'now'; ch = 'continue';
        else
            ch = answer;
        end
    end

    function abort(why)
        if isempty(abortWhy), abortWhy = why; end
        userKind = 'abort';
        fprintf('   STOPPING: %s\n', why);
        status('STOPPED', why);
    end

    function tf = halted()
        tf = any(strcmp(userKind, {'now', 'abort'}));
    end

    function userStop()
        if ~isempty(V)
            drawnow;
            if ~isvalid(V.fig) || V.stop
                if isempty(userKind), userKind = 'now'; end
            end
        end
    end

    function tf = alignedNow()
        ax = cellfun(@axIndex, axisList);
        if byLean
            tf = all(isfinite(lastLean(ax))) && all(abs(lastLean(ax)) <= o.doneLean) && all(movedAfter(ax) == 0);
        else
            tf = all(isfinite(lastSym(ax))) && all(lastSym(ax) >= o.doneSym) && all(movedAfter(ax) == 0);
        end
    end

    function s = doneWords()
        if byLean, s = sprintf('|lean| <= %.3f', o.doneLean); else, s = sprintf('>= %.2f symmetry', o.doneSym); end
    end

    function s = edgeWords()
        if byLean
            s = sprintf('the lean %.2f past 0, or %.2f worse than its best', o.leanPast, o.leanGrow);
        else
            s = sprintf('%.2f below the best symmetry', o.edgeDrop);
        end
    end

    function s = symWords()
        parts = {};
        for kk = 1:numel(axisList)
            ii = axIndex(axisList{kk});
            parts{end + 1} = sprintf('%s lean %+.3f symmetry %.3f', axisList{kk}, lastLean(ii), lastSym(ii)); %#ok<AGROW>
        end
        s = strjoin(parts, ', ');
    end

    % ================= the window =================
    function W = makeView()
        W = struct();
        W.stop = false;
        W.fig = figure('Name', 'green alignment on a bead (xz / yz scans)', 'NumberTitle', 'off', 'Color', 'w', ...
            'Units', 'normalized', 'Position', [0.08 0.08 0.8 0.8], 'CloseRequestFcn', @onClose);
        W.head = uicontrol(W.fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.01 0.93 0.98 0.06], ...
            'FontSize', 13, 'FontWeight', 'bold', 'BackgroundColor', 'w', 'HorizontalAlignment', 'left', 'String', '');
        W.body = uicontrol(W.fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.01 0.87 0.98 0.06], ...
            'FontSize', 10, 'BackgroundColor', 'w', 'HorizontalAlignment', 'left', 'String', '');
        W.axImg = axes(W.fig, 'Position', [0.05 0.12 0.4 0.7]);
        W.axSym = axes(W.fig, 'Position', [0.53 0.5 0.44 0.32]);
        W.axLean = axes(W.fig, 'Position', [0.53 0.12 0.44 0.3]);
        labels = {'STOP', 'Go to the best', 'Go, and don''t ask again', 'Back to the start', 'Stay here', ...
            'Continue the search (local minimum)'};
        keys = {'stop', 'go', 'goall', 'back', 'stay', 'more'};
        for kb = 1:6
            W.btn(kb) = uicontrol(W.fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
                'Position', [0.01 + (kb - 1) * 0.1635, 0.01, 0.158, 0.05], 'String', labels{kb}, 'FontSize', 10, ...
                'Callback', @(~, ~) onButton(keys{kb}), 'Enable', ifelse(kb == 1, 'on', 'off'));
        end
        set(W.btn(1), 'BackgroundColor', [1 0.75 0.75], 'FontWeight', 'bold');
        % during a pass: you see it is going the wrong way - end the pass, turn around
        W.turn = uicontrol(W.fig, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.79 0.065 0.2 0.045], ...
            'String', 'Wrong way - turn around', 'FontSize', 10, 'FontWeight', 'bold', ...
            'BackgroundColor', [1 0.9 0.6], 'Callback', @(~, ~) onTurn());
        drawnow;
    end

    function onClose(src, ~)
        if ~isempty(V), V.stop = true; end
        answer = 'stop';
        delete(src);
    end

    function tf = wrongWay(q)
        % 'Wrong way - turn around' pressed (or, in tests, turnFcn(q) true):
        % this pass ends here as its edge - after pass 1 the next pass goes
        % the other way; after pass 2 (or a search) the best point is asked
        if ~isempty(o.turnFcn) && o.turnFcn(q), turnReq = true; end
        tf = turnReq;
        if tf
            turnReq = false;
            fprintf('   <strong>YOU SAID: THE WRONG WAY - this pass ends at %+d steps</strong>\n', round(counter() - cnt0));
        end
    end

    function onTurn()
        turnReq = true;
        status('Wrong way: the pass ends after this scan and turns around', ...
            'After pass 1 the next pass goes the other way; after pass 2 the best point is found and asked.');
    end

    function onButton(key)
        if strcmp(key, 'stop'), V.stop = true; end
        answer = key;
    end

    function choice = waitAnswer()
        answer = '';
        set(V.btn(2:6), 'Enable', 'on');
        while isempty(answer) && isvalid(V.fig)
            drawnow; pause(0.1);
        end
        if isvalid(V.fig), set(V.btn(2:6), 'Enable', 'off'); end
        if strcmp(answer, 'stop') || isempty(answer)
            userKind = 'now'; choice = 'stay';
        else
            choice = answer;
        end
    end

    function status(head, body)
        if isempty(V) || ~isvalid(V.fig), return; end
        set(V.head, 'String', head);
        set(V.body, 'String', body);
        drawnow;
    end

    function showScan(S, q)
        if isempty(V) || ~isvalid(V.fig), return; end
        ax = V.axImg; cla(ax);
        imagesc(ax, S.a, S.b, S.img); axis(ax, 'xy'); axis(ax, 'image'); colormap(ax, hot); hold(ax, 'on');
        if strcmp(S.kind, 'xy')
            xlabel(ax, 'x [\mum]'); ylabel(ax, 'y [\mum]');
            if ~q.lost, plot(ax, q.c(1), q.c(2), 'c+', 'MarkerSize', 14, 'LineWidth', 1.5); end
            title(ax, sprintf('xy at z %.2f: middle (%.2f, %.2f)', S.c(3), q.c(1), q.c(2)));
        else
            xlabel(ax, sprintf('%s [\\mum]', S.kind(1))); ylabel(ax, 'z [\mum]');
            if ~q.lost
                zz = [min(S.b) max(S.b)];
                plot(ax, q.c(1) + [0 0], zz, 'w--', 'LineWidth', 1);                          % straight
                plot(ax, q.c(1) + q.lean * (zz - q.c(2)), zz, 'c-', 'LineWidth', 1.5);        % the bead's lean
                plot(ax, q.c(1), q.c(2), 'c+', 'MarkerSize', 14, 'LineWidth', 1.5);
            end
            title(ax, sprintf('%s: symmetry %.3f, lean %+.3f (%+.1f deg)', S.kind, q.sym, q.lean, q.angle));
        end
        hold(ax, 'off'); drawnow;
    end

    function plotRecs(B)
        if isempty(V) || ~isvalid(V.fig), return; end
        col = {[0 0 0], [0.85 0.33 0.1], [0 0.45 0.74], [0.2 0.6 0.2], [0.5 0.5 0.5]};
        mk = {'o', '^', 'v', 's', 'd'};
        x = rec.cnt - cnt0;
        for kp = 1:2
            ax = ifelse(kp == 1, V.axSym, V.axLean);
            y = ifelse(kp == 1, rec.sym, rec.lean);
            cla(ax); delete(findall(ax, 'Type', 'ConstantLine'));   % cla keeps the hidden best / target lines
            hold(ax, 'on');
            for pn = 0:4
                s = rec.pass == pn;
                if any(s), plot(ax, x(s), y(s), mk{pn + 1}, 'Color', col{pn + 1}, 'MarkerFaceColor', col{pn + 1}, ...
                        'DisplayName', passName(pn)); end
            end
            if kp == 1
                if ~byLean, yline(ax, o.doneSym, 'g--', sprintf('aligned %.2f', o.doneSym), 'HandleVisibility', 'off'); end
                ylabel(ax, 'symmetry (1 = straight)');
                title(ax, sprintf('round %d, %s: symmetry against %s %s steps (from the axis'' start)', iRound, ...
                    kindNow, o.mirror, axLetter(mAx)));
            else
                yline(ax, 0, 'k:', 'HandleVisibility', 'off');
                if byLean, yline(ax, [-1 1] * o.doneLean, 'g--', 'HandleVisibility', 'off'); end
                ylabel(ax, 'lean [\mum per \mum z]'); xlabel(ax, sprintf('%s %s steps from the axis'' start', o.mirror, axLetter(mAx)));
            end
            if ~isempty(B) && isfinite(B.cnt)
                xline(ax, B.cnt - cnt0, 'm-', 'best', 'HandleVisibility', 'off');
            end
            if any(isfinite(y)), legend(ax, 'Location', 'best'); end
            hold(ax, 'off');
        end
        drawnow;
    end

    function snapshot(f)
        ws = warning('off', 'all');             % ("UI components will not be included")
        try
            exportgraphics(V.fig, f);
        catch
            try, print(V.fig, f, '-dpng', '-r100'); catch, end
        end
        warning(ws);
    end
end

% =====================================================================
function X = xyMiddle(img, xv, yv, hint)
% the bright bead's middle in an xy scan: the weighted centre of its core
% (above 70% of its height), searched within 1.5 um of hint
img = double(img); xv = double(xv(:)'); yv = double(yv(:)');
[Xg, Yg] = meshgrid(xv, yv);
e = 2;
border = [reshape(img(1:e, :), [], 1); reshape(img(end-e+1:end, :), [], 1); ...
    reshape(img(:, 1:e), [], 1); reshape(img(:, end-e+1:end), [], 1)];
bg = median(border);
noise = max(1.4826 * median(abs(border - bg)), eps);
D = img - bg;
Dm = median3(D);
inner = false(size(img)); inner(e + 1:end - e, e + 1:end - e) = true;
w = inner & hypot(Xg - hint(1), Yg - hint(2)) <= 1.5;
if ~any(w(:)), w = inner; end
t = Dm; t(~w) = -inf;
[pk, k] = max(t(:));
X = struct('c', [NaN NaN], 'peak', pk, 'bg', bg, 'noise', noise, 'lost', true);
if ~(pk >= 8 * noise), return; end
c0 = [Xg(k) Yg(k)];
W = D .* (D >= 0.7 * pk & hypot(Xg - c0(1), Yg - c0(2)) <= 0.9);
if sum(W(:)) <= 0, return; end
X.c = [sum(Xg(:) .* W(:)) sum(Yg(:) .* W(:))] / sum(W(:));
X.lost = false;
end

function ok = scanOk(img)
% a scan is used when no point is empty or zero (the lab scanner losing
% count). A bright point never makes it bad.
ok = ~isempty(img) && all(isfinite(img(:))) && all(img(:) > 0);
end

function M = median3(img)
P = img([1 1:end end], [1 1:end end]);
[nr, nc] = size(img);
St = zeros(nr, nc, 9); k = 0;
for di = 0:2
    for dj = 0:2
        k = k + 1; St(:, :, k) = P(1 + di:nr + di, 1 + dj:nc + dj);
    end
end
M = median(St, 3);
end

function r = emptyRec()
r = struct('cnt', zeros(0, 1), 'sym', zeros(0, 1), 'lean', zeros(0, 1), 'peak', zeros(0, 1), ...
    'pass', zeros(0, 1), 'scanNo', zeros(0, 1));
end

function k = axIndex(kn)
k = find(strcmp(kn, {'xz', 'yz'}));
end

function s = passName(p)
names = {'start', 'pass1', 'pass2', 'to-best', 'to-start'};
s = names{p + 1};
end

function s = bestWords(B, c0)
if isempty(B) || ~isfinite(B.cnt), s = 'none'; return; end
s = sprintf('%+d steps, symmetry %.3f, lean %+.3f', round(B.cnt - c0), B.sym, B.lean);
end

function v = lastOf(x)
g = find(isfinite(x), 1, 'last');
if isempty(g), v = NaN; else, v = x(g); end
end

function r = range2(x)
r = max(x) - min(x);
end

function s = errNote(err)
if isempty(err), s = ''; else, s = ['; scanner: ' err]; end
end

function c = snapC(c)
c = round(c / 0.01) * 0.01;                 % scan centres on a 10 nm grid
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('centre', [], 'z', [], 'mirror', 'green1', 'mirrorAxes', [1 2], 'axes', 'yx', 'maxRounds', 4, ...
    'steerBy', 'lean', 'doneLean', 0.005, 'leanPast', 0.05, 'leanGrow', 0.1, ...
    'doneSym', 0.95, 'edgeDrop', 0.1, 'dimFrac', 0.3, 'step', 200, 'passAdapt', false, 'firstDir', [1 -1], 'skipStraight', false, 'minStep', 5, 'passMinStep', 20, 'maxStep', 80, 'maxTravel', 600, ...
    'maxScansPass', 40, 'tolLean', 0.005, 'tolSym', 0.03, 'maxGuide', 8, 'maxJump', 1.0, 'xyWindow', 2.5, ...
    'points', 25, 'tiltWindow', [3 4.5], 'pixelTime', 0.005, 'fastScan', false, ...
    'autoSave', [], 'scanRetries', 2, 'zeroWait_s', 0, 'jumpCheck', true, 'settle_s', 0.2, 'ask', true, 'answerFcn', [], 'live', true, ...
    'outDir', 'C:\lab\piezoMirrorCalibration', 'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'scanFcn', [], 'turnFcn', [], ...
    'leanPart', 'all', 'upperFrom', 0.8);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignGreenTilt:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
o.axes = lower(char(o.axes));
if isempty(o.axes) || ~all(ismember(o.axes, 'xy')) || numel(unique(o.axes)) ~= numel(o.axes)
    error('alignGreenTilt:opts', 'axes: ''yx'' (default: yz then xz), ''xy'' (xz then yz), ''x'' (xz only) or ''y'' (yz only).');
end
o.mirror = lower(char(o.mirror));
if ~any(strcmp(o.mirror, {'green1', 'green2'}))
    error('alignGreenTilt:opts', 'mirror: ''green1'' (default, farther from the sample) or ''green2'' (closer).');
end
if numel(o.mirrorAxes) ~= 2 || ~all(ismember(o.mirrorAxes, [1 2]))
    error('alignGreenTilt:opts', 'mirrorAxes = [axis for xz, axis for yz], each 1 (x) or 2 (y).');
end
o.steerBy = lower(char(o.steerBy));
if ~any(strcmp(o.leanPart, {'all', 'upper'}))
    error('alignGreenTilt:opts', 'leanPart: ''all'' (default: the whole bead''s lean) or ''upper'' (the part above the bead).');
end
if ~any(strcmp(o.steerBy, {'lean', 'sym'}))
    error('alignGreenTilt:opts', 'steerBy: ''lean'' (default: aim for lean 0) or ''sym'' (aim for the best symmetry).');
end
if ~isnumeric(o.zeroWait_s) || ~isscalar(o.zeroWait_s) || ~(o.zeroWait_s >= 0)
    error('alignGreenTilt:opts', 'zeroWait_s: seconds (0 or more) to wait before a scan with zeros is taken again.');
end
if ~isscalar(o.points) || o.points ~= round(o.points) || o.points < 9
    error('alignGreenTilt:opts', 'points: one whole number (at least 9), used for x, y and z in every scan.');
end
end

function s = axLetter(k)
s = 'xy';
s = s(k);
end

function s = sgnTxt(d)
if d > 0, s = '+'; else, s = '-'; end
end
