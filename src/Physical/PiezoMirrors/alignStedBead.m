function res = alignStedBead(opts)
% alignStedBead - align the STED (red) beam on a gold bead by the symmetry of
% its xy scans at two z planes, one mirror per plane, in rounds - like
% walking a beam through two irises, and built like alignStedBeam (edges,
% middle, guided move, rounds).
%
%   res = alignStedBead(struct('zPlanes', [4959.0 4960.4]));
%   res = alignStedBead(struct('zPlanes', [4959.0 4960.4], 'centre', [-1.45 12.2]));
%
% Put the stage on the bead first (its xy position is the first scan's
% centre; or give centre), the red laser on, lifetime off and the count
% rate moderate (< ~1.5 Mcps).
%
% One round (plane A = zPlanes(1) with planeMirrors{1}, plane B with {2}):
%   1. xy scan at the plane: where the bead pattern is and how symmetric it
%      is in x (the pattern compared with itself mirrored about the vertical
%      line through its centre: 0 = symmetric).
%   2. pass 1: the plane's mirror steps + (x axis), one xy scan per step,
%      until the asymmetry is edgeDrop worse than the best seen (smaller
%      steps near the edge), or maxTravel steps from the round's start.
%   3. pass 2: steps - back across the start to the same level on the other
%      side.
%   4. analysis: asymmetry against the pattern's position (it moves with the
%      mirror, like the spot on the camera): the edges, and the middle
%      between them = the most symmetric place.
%   5. the mirror goes there, steered by the measured pattern position (the
%      counters are only the first guess). If it is less symmetric there
%      than at the start of the round, it goes back to the round's start
%      counter.
% Rounds: A, B, A, B, ... until the last round on A and the last on B are
% both done - or maxRounds. A round is done when its middle was close to
% where it started (within doneFrac = 10% of the edge-to-edge distance, or
% within tolDone = 0.05 um), or when the start was already within doneDrop
% (0.03) of the lowest asymmetry seen. Nothing re-centres the beam and red
% is not moved onto green.
%
% Every scan is checked before it is used:
%   - complete: the lab scanner stops the whole scan when one line times
%     out (its line retries cannot work: the Time Tagger count is not
%     restarted) and returns the rest as zeros - fast and slow scans; and
%     before that its counting can go out of step with the pixels (pixels
%     reading exactly 0 or absurd values). Such lines are bad; the bad lines
%     are scanned again as a smaller scan and put in place (up to maxResume
%     parts). A scan still incomplete is never used: it is scanned again
%     (scanRetries times), then the run stops.
%   - same bead: the pattern may not jump more than maxJump um between two
%     scans at a plane (one re-scan, then stop), nor be more than maxDrift
%     um from where the bead was at the start of the run (stop).
% The scan window stays on the bead: it moves only when the pattern is more
% than followAt um from the window's centre (positions on a 10 nm grid).
% Brightness is only a guard: a pattern too faint to judge stops the run
% ("bead lost"); the routine never steers for brightness.
%
% Options (struct): zPlanes (required, um), axis 'x', planeMirrors
%   {'sted2','sted1'}, centre [] (stage position), window [3.6 3.6] um,
%   points [19 19] (0.2 um pixels), pixelTime 0.005 s, fastScan false (slow,
%   pixel by pixel: ~55 ms of stage moves per pixel on top of the pixel
%   time, so ~20 s per scan; fast scans often stop after the first line),
%   autoSave [] (= the GUI's Auto-Save box; true/false to force),
%   step 20, minStep 5, maxStep [] (2 x step), maxTravel 400 steps,
%   edgeDrop 0.12, maxSweep 10, doneFrac 0.1, tolDone 0.05 um, doneDrop 0.03,
%   tolS 0.05 um, maxGuide 5, maxRounds 8, rSym 1.5 um, scanRetries 2, maxResume 10,
%   followAt 0.5 um, searchR 1 um, maxJump 0.8 um, maxDrift 1.5 um,
%   settle_s 0.2, live true, liveView [], outDir
%   'C:\lab\piezoMirrorCalibration', json, stageName '', scanFcn []
%   (tests: S = scanFcn(centre, z, o) with S.img, S.xv, S.yv).
% Saved in outDir\stedBead_<time>:
%   scans.csv        one line per scan (also the incomplete ones): time,
%                    round, plane, mirror counter, z, x and y range, points,
%                    pixel time, fast/slow, duration, lines done, pattern
%                    centre, distance from the start bead, asymmetry, signal
%   round<k>.mat     the round (R), every scan used (rec) and every scan
%                    not used (tries)
%   round<k>.png     the window at the end of the round
%   round<k>_scans.png  all of the round's scans side by side
%   summary.txt      settings, one line per round, how it ended
% Each scan is also printed in the command window.

if nargin < 1, opts = struct(); end
o = defaults(opts);
ai = find('xy' == o.axis);
axName = o.axis;

% ---------------- mirrors ----------------
names = {'sted1', 'sted2'};
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('alignStedBead:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
mir = {PiezoMirrors.get(o.planeMirrors{1}), PiezoMirrors.get(o.planeMirrors{2})};
start = struct('sted1', PiezoMirrors.get('sted1').getPosition(), 'sted2', PiezoMirrors.get('sted2').getPosition());

% ---------------- scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('alignStedBead:scanner', 'No stage scanner: start the lab setup (Setup.init / the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('alignStedBead:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if isempty(o.centre) || numel(o.centre) ~= 2
    error('alignStedBead:centre', 'Give centre = [x y] of the bead (um).');
end
centre = snapC(double(o.centre(:)'));

% ---------------- output, window ----------------
runDir = '';
csvFile = '';
if ~isempty(o.outDir)
    runDir = fullfile(o.outDir, ['stedBead_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
    csvFile = fullfile(runDir, 'scans.csv');
    fid = fopen(csvFile, 'w');
    if fid >= 0
        fprintf(fid, ['scan,time,round,plane,pass,status,mirror,counter,fromRoundStart,z_um,xFrom_um,xTo_um,nx,' ...
            'yFrom_um,yTo_um,ny,pixelTime_ms,fastScan,duration_s,linesDone,linesTotal,xc_um,yc_um,' ...
            'fromStartBead_um,asym,asymOther,signal,background,noise,note\n']);
        fclose(fid);
    else
        csvFile = '';
    end
end
view = o.liveView;
if isempty(view) && o.live, view = BeadAlignView('STED alignment on a bead'); end
if ~isempty(view) && ~isempty(scanner), view.onStop = @() scanner.stopScan(); end   % STOP ends the running scan too
planeName = {'A', 'B'};
settingsLine = sprintf(['xy scans %.2f x %.2f um, %d x %d points (%.3f x %.3f um pixels), %g ms per pixel, %s scan, ' ...
    'GUI autosave %s; mirror steps %d (%d..%d), at most %d steps from a round''s start'], o.window(1), o.window(2), ...
    o.points(1), o.points(2), o.window(1) / max(o.points(1) - 1, 1), o.window(2) / max(o.points(2) - 1, 1), ...
    1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'), ifelse(o.autoSave, 'on', 'off'), o.step, o.minStep, ...
    o.maxStep, o.maxTravel);
fprintf(['\nalignStedBead: axis %s; plane A z = %.3f um with %s %s, plane B z = %.3f um with %s %s.\n' ...
    '%s\nFirst scan centred at x %.3f, y %.3f um.\n' ...
    'Start counters: sted1 %s, sted2 %s (to go back: PiezoMirrors.get(''sted1'').moveTo(%s) etc.)\n'], ...
    axName, o.zPlanes(1), o.planeMirrors{1}, axName, o.zPlanes(2), o.planeMirrors{2}, axName, settingsLine, ...
    centre(1), centre(2), mat2str(start.sted1), mat2str(start.sted2), mat2str(start.sted1));
if ~isempty(runDir)
    fprintf('Saving to %s (every scan: scans.csv)\n', runDir);
    if ~isempty(view), view.setStatus(['saving to ' runDir]); end
end

rounds = struct('round', {}, 'plane', {}, 'z', {}, 'mirror', {}, 'cntStart', {}, 'cntEnd', {}, ...
    'Astart', {}, 'Aend', {}, 'edges', {}, 'middle', {}, 'width', {}, 'offFrac', {}, 'sBest', {}, ...
    'done', {}, 'wentBack', {}, 'nScans', {}, 'nNotUsed', {}, 'why', {}, 'coordinate', {}, 'resultLine', {});
done = [false false];
stopReason = '';
userKind = '';          % '' | 'finish' | 'now' (the STOP button) | 'abort' (a check stopped the run)
abortWhy = '';
nScansAll = 0;          % scans used
nTriesAll = 0;          % every scan, also the ones not used
lastQ = [];
beadStart = [];         % where the bead pattern was at the run's first good scan
firstCentred = false;
lastGood = {[], []};    % per plane: the last good pattern centre
r = 0; plane = 1; z = o.zPlanes(1); m = mir{1}; cnt0 = 0; lastSay = {};
scanLog = {};

% ---------------- rounds ----------------
for r = 1:o.maxRounds
    plane = 1 + mod(r - 1, 2);
    z = o.zPlanes(plane);
    m = mir{plane};
    R = runRound();
    rounds(end + 1) = R; %#ok<AGROW>
    writeSummary();
    if ~isempty(view), view.history(r, plane, R.Astart); end
    if ~isempty(abortWhy), stopReason = abortWhy; break; end
    if halted() || strcmp(userKind, 'finish'), break; end
    if strcmp(R.why, 'lost')
        stopReason = sprintf('bead lost at plane %s (too faint to judge its symmetry)', planeName{plane});
        break
    end
    done(plane) = R.done;
    if all(done)
        stopReason = ['the last round on plane A and the last on plane B were both done (the most symmetric ' ...
            'place was where the round started)'];
        break
    end
    if r == o.maxRounds, stopReason = sprintf('maxRounds = %d done', o.maxRounds); end
end
if isempty(abortWhy)
    switch userKind
        case 'now',    stopReason = 'stopped by you (STOP): mirrors left where they were';
        case 'finish', stopReason = 'finished early by you (Finish this round)';
    end
end
if isempty(stopReason), stopReason = 'no round'; end

res = struct();
res.rounds = rounds;
res.stopReason = stopReason;
res.ok = ~isempty(rounds) && all(done) && isempty(abortWhy);
res.counters = struct('start', start, 'final', struct('sted1', PiezoMirrors.get('sted1').getPosition(), ...
    'sted2', PiezoMirrors.get('sted2').getPosition()));
res.centre = centre;
res.beadStart = beadStart;
res.nScans = nScansAll;
res.nTries = nTriesAll;
res.scanLog = scanLog;
res.outDir = runDir;
res.summary = summaryText();
fprintf('%s', res.summary);
writeSummary();
if ~isempty(view)
    say('done', {sprintf('DONE after %d round(s): %s.', numel(rounds), stopReason), ...
        sprintf('%d xy scans used (%d scanned). Counters: sted1 %s -> %s, sted2 %s -> %s.', nScansAll, nTriesAll, ...
        mat2str(start.sted1), mat2str(res.counters.final.sted1), mat2str(start.sted2), mat2str(res.counters.final.sted2))});
    view.done(sprintf('done: %s', stopReason));
end
if ~isempty(runDir), fprintf('Saved to %s\n', runDir); end

    % =================================================================
    function R = runRound()
        R = struct('round', r, 'plane', plane, 'z', z, 'mirror', m.name, 'cntStart', NaN, 'cntEnd', NaN, ...
            'Astart', NaN, 'Aend', NaN, 'edges', [NaN NaN], 'middle', NaN, 'width', NaN, 'offFrac', NaN, ...
            'sBest', NaN, 'done', false, 'wentBack', false, 'nScans', 0, 'nNotUsed', 0, 'why', '', ...
            'coordinate', 'pattern position', 'resultLine', '');
        rec = struct('cnt', zeros(0, 1), 'cx', zeros(0, 1), 'cy', zeros(0, 1), 'A', zeros(0, 1), 'Ao', zeros(0, 1), ...
            'lost', false(0, 1), 'plus', false(0, 1), 'pass', zeros(0, 1), 'signal', zeros(0, 1), ...
            'dur', zeros(0, 1), 'scanNo', zeros(0, 1), 'img', {{}}, 'xv', {{}}, 'yv', {{}});
        tries = struct('scanNo', {}, 'status', {}, 'note', {}, 'cnt', {}, 'img', {}, 'xv', {}, 'yv', {});
        hdr = sprintf('plane %s (z = %.2f um) | %s %s', planeName{plane}, z, m.name, axName);
        fprintf('\n======== round %d: %s ========\n', r, hdr);
        if ~isempty(view), view.roundStart(sprintf('round %d: %s', r, hdr)); end
        cnt0 = axisCounter();
        R.cntStart = cnt0;

        % ---- 1. first scan ----
        say(1, {'xy scan at this plane: where the bead pattern is and how symmetric it is in x.'});
        q = scanHere(0, true, 0);
        R.Astart = q.A;
        if q.lost
            R.why = ifelse(halted(), 'stopped', 'lost'); R.Aend = q.A; R.cntEnd = axisCounter(); finishRound(); return
        end
        best = q.A;
        say(1, {sprintf('Start: asymmetry %.3f (0 = symmetric), pattern at x %.2f, y %.2f um.', q.A, q.xc, q.yc)});
        pause(0.05);

        % ---- 2. pass 1: + until the edge (bigger steps while it keeps
        %      getting clearly more symmetric, smaller near the edge) ----
        S = o.step; prevA = R.Astart;
        for k = 1:o.maxSweep
            if userStop(), break; end
            if axisCounter() - cnt0 + S > o.maxTravel
                R.why = sprintf('+ side: %d steps from the start (maxTravel)', axisCounter() - cnt0); break
            end
            moveAxis(S);
            q = scanHere(1, true, S);
            say(2, {sprintf('%s %s moved +%d steps (now %+d from the round''s start).', m.name, axName, S, ...
                axisCounter() - cnt0), sprintf('Asymmetry %.3f (best so far %.3f, edge at %.3f).', q.A, ...
                min(best, q.A), min(best, q.A) + o.edgeDrop)});
            if q.lost, R.why = ifelse(halted(), 'stopped', 'lost on the + side'); break; end
            improving = q.A < prevA - o.edgeDrop / 4;
            best = min(best, q.A);
            if q.A > best + o.edgeDrop, break; end
            if q.A > best + o.edgeDrop / 2, S = max(o.minStep, round(S / 2));
            elseif improving, S = min(o.maxStep, 2 * S); end
            prevA = q.A;
        end
        % ---- 3. pass 2: - back across the start to the other edge ----
        S = o.step; prevA = q.A;
        for k = 1:(3 * o.maxSweep)
            if userStop(), break; end
            if cnt0 - axisCounter() + S > o.maxTravel
                R.why = strtrim([R.why ' ' sprintf('- side: %d steps from the start (maxTravel)', axisCounter() - cnt0)]);
                break
            end
            moveAxis(-S);
            q = scanHere(2, false, -S);
            crossed = axisCounter() < cnt0;
            say(3, {sprintf('%s %s moved -%d steps (now %+d from the round''s start).', m.name, axName, S, ...
                axisCounter() - cnt0), sprintf('Asymmetry %.3f (best so far %.3f).', q.A, min(best, q.A))});
            if q.lost
                if halted(), R.why = 'stopped'; elseif isempty(R.why), R.why = 'lost on the - side'; end
                break
            end
            improving = q.A < prevA - o.edgeDrop / 4;
            best = min(best, q.A);
            if crossed && q.A > best + o.edgeDrop, break; end
            if crossed && q.A > best + o.edgeDrop / 2, S = max(o.minStep, round(S / 2));
            elseif improving, S = min(o.maxStep, 2 * S);
            elseif ~crossed, S = o.step; end
            prevA = q.A;
        end
        if halted(), R.cntEnd = axisCounter(); R.Aend = q.A; finishRound(); return; end

        % ---- 4. analysis ----
        [s, u] = positions();
        good = ~rec.lost & isfinite(s);
        if nnz(good) < 3
            R.why = 'lost'; R.cntEnd = axisCounter(); R.Aend = q.A; finishRound(); return;
        end
        sg = s(good); Ag = rec.A(good);
        [sg, ord] = sort(sg); Ag = Ag(ord);
        [Amin, iMin] = min(Ag);
        level = Amin + o.edgeDrop;
        [eLo, okLo] = crossing(sg, Ag, iMin, -1, level);
        [eHi, okHi] = crossing(sg, Ag, iMin, +1, level);
        mid = (eLo + eHi) / 2;
        width = eHi - eLo;
        R.edges = [eLo eHi]; R.middle = mid; R.width = width; R.sBest = sg(iMin);
        R.offFrac = abs(mid) / max(width, eps);
        if ~okLo || ~okHi
            R.why = strtrim([R.why ' ' sprintf('edge not reached on the %s side', ifelse(~okLo, '-', '+'))]);
        end
        if ~isempty(view)
            view.points(s(good), rec.A(good), rec.plus(good), rec.pass(good) == 0);
            view.fit([eLo eHi], mid, level, []);
        end
        say(4, {sprintf(['The most symmetric place: the middle between the edges at %.2f and %.2f um = %.2f um ' ...
            '(%.0f%% of the edge-to-edge distance from the round''s start).'], eLo, eHi, mid, 100 * R.offFrac), ...
            sprintf('Lowest asymmetry seen %.3f at %.2f um.', Amin, R.sBest)});
        fprintf('   analysis: edges %.3f / %.3f um, middle %.3f um (%.0f%%), best %.3f at %.3f um%s\n', ...
            eLo, eHi, mid, 100 * R.offFrac, Amin, R.sBest, ifelse(isempty(R.why), '', [' (' R.why ')']));

        % ---- 5. to the middle, steered by the pattern position ----
        qm = goTo(mid, 'to the middle', u);
        if halted()
            R.cntEnd = axisCounter();
            if isempty(qm), R.Aend = q.A; else, R.Aend = qm.A; end
            finishRound(); return
        end
        if isempty(qm), qm = lastQ; end
        if ~isempty(qm) && ~qm.lost && qm.A > R.Astart + max(0.03, 0.25 * o.edgeDrop)
            say(5, {sprintf('Here the asymmetry is %.3f, worse than at the start (%.3f): back to the start counter %d.', ...
                qm.A, R.Astart, cnt0)});
            qm = backToStart();
            R.wentBack = true;
            if halted(), R.cntEnd = axisCounter(); R.Aend = qm.A; finishRound(); return; end
        end
        if isempty(qm), qm = q; end
        R.Aend = qm.A;
        R.cntEnd = axisCounter();
        % done: the middle is close to where the round started (a share of
        % the edge-to-edge distance, or within what the scans can resolve),
        % or the start was already about as symmetric as the best seen
        nearMid = okLo && okHi && (R.offFrac <= o.doneFrac || abs(mid) <= o.tolDone);
        R.done = isfinite(mid) && ~R.wentBack && (nearMid || R.Astart - Amin <= o.doneDrop);
        finishRound();

        % ---- helpers of the round ----
        function q = scanHere(pass, isPlus, ~)
            % one xy scan here, checked: complete, same bead, near the
            % start bead. Not usable -> scanned again or the run stops
            % (q.lost = true and userKind = 'abort').
            nBad = 0; nJump = 0;
            while true
                pause(o.settle_s);
                Sc = doScan(centre, z);
                if ~Sc.complete
                    nBad = nBad + 1;
                    note = sprintf('incomplete: %d of %d lines good after %d part(s)%s', Sc.linesDone, ...
                        Sc.linesTotal, Sc.parts, ifelse(isempty(Sc.err), '', [' (scanner: ' Sc.err ')']));
                    keepTry(Sc, 'incomplete', note);
                    logScan(Sc, [], pass, 'incomplete', note);
                    stageOf = [1 2 3 5];
                    say(stageOf(pass + 1), {sprintf('Scan %d was %s - not used.', nTriesAll, note), ...
                        ifelse(nBad <= o.scanRetries, 'Scanning again.', 'Stopping.')});
                    if userStop(), q = lostQ(); return; end
                    if nBad > o.scanRetries
                        abort(sprintf(['scan incomplete %d times in a row (last: %d of %d lines good) - the lab scanner ' ...
                            'keeps losing lines; mirrors left where they are. Run again%s'], ...
                            nBad, Sc.linesDone, Sc.linesTotal, ifelse(o.fastScan, ', or with ''fastScan'', false', '')));
                        q = lostQ(); return
                    end
                    continue
                end
                hintR = o.searchR;
                if isempty(beadStart), hintR = 2 * o.rSym; end
                qq = beadSymmetry(Sc.img, Sc.xv, Sc.yv, struct('rSym', o.rSym, 'hint', centre, 'searchR', hintR));
                qq.A = ifelse(ai == 1, qq.Ax, qq.Ay);
                lg = lastGood{plane};
                if ~qq.lost && ~isempty(lg) && hypot(qq.xc - lg(1), qq.yc - lg(2)) > o.maxJump
                    nJump = nJump + 1;
                    note = sprintf('jump: the pattern centre is %.2f um from the last scan''s (limit %.2f um)', ...
                        hypot(qq.xc - lg(1), qq.yc - lg(2)), o.maxJump);
                    keepTry(Sc, 'jump', note);
                    logScan(Sc, qq, pass, 'jump', note);
                    if userStop(), q = lostQ(); return; end
                    if nJump > 1
                        abort(sprintf(['the bead pattern jumped %.2f um between two scans (twice): maybe another bead or ' ...
                            'a scan artifact; mirrors left where they are'], hypot(qq.xc - lg(1), qq.yc - lg(2))));
                        q = lostQ(); return
                    end
                    continue
                end
                if ~qq.lost && ~firstCentred && isempty(beadStart) && hypot(qq.xc - centre(1), qq.yc - centre(2)) > o.followAt
                    firstCentred = true;
                    note = sprintf('first scan: the bead is %.2f um from the window''s centre - centring on it and scanning again', ...
                        hypot(qq.xc - centre(1), qq.yc - centre(2)));
                    keepTry(Sc, 'recentred', note);
                    logScan(Sc, qq, pass, 'recentred', note);
                    centre = snapC([qq.xc qq.yc]);
                    if userStop(), q = lostQ(); return; end
                    continue
                end
                q = qq;
                break
            end
            note = Sc.resumeNote;
            if ~q.lost
                if isempty(beadStart)
                    beadStart = [q.xc q.yc];
                    if ~isempty(view), view.markStart(q.xc, q.yc); end
                end
                dStart = hypot(q.xc - beadStart(1), q.yc - beadStart(2));
                if dStart > o.maxDrift
                    note = strtrim([note sprintf(' %.2f um from the start bead (limit %.2f um)', dStart, o.maxDrift)]);
                    abort(sprintf(['the bead pattern is %.2f um from where the bead was at the start (limit %.2f um): ' ...
                        'maybe another bead; mirrors left where they are'], dStart, o.maxDrift));
                end
            end
            nScansAll = nScansAll + 1;
            R.nScans = R.nScans + 1;
            kk = numel(rec.cnt) + 1;
            rec.cnt(kk, 1) = axisCounter(); rec.cx(kk, 1) = q.xc; rec.cy(kk, 1) = q.yc;
            rec.A(kk, 1) = q.A; rec.Ao(kk, 1) = ifelse(ai == 1, q.Ay, q.Ax);
            rec.lost(kk, 1) = q.lost; rec.plus(kk, 1) = isPlus; rec.pass(kk, 1) = pass; rec.signal(kk, 1) = q.signal;
            rec.dur(kk, 1) = Sc.duration; rec.scanNo(kk, 1) = nTriesAll + 1;
            rec.img{kk, 1} = single(Sc.img); rec.xv{kk, 1} = Sc.xv; rec.yv{kk, 1} = Sc.yv;
            logScan(Sc, q, pass, ifelse(q.lost, 'used (pattern too faint)', 'used'), note);
            if ~isempty(abortWhy), q.lost = true; end
            if ~q.lost
                lastGood{plane} = [q.xc q.yc];
                if hypot(q.xc - centre(1), q.yc - centre(2)) > o.followAt
                    centre = snapC([q.xc q.yc]);            % the window stays on the bead
                end
            end
            lastQ = q;
            if ~isempty(view)
                view.showScan(Sc.img, Sc.xv, Sc.yv, q, sprintf(['round %d, plane %s, %s %s at %d: asymmetry %.3f\n' ...
                    'x %.2f..%.2f, y %.2f..%.2f um, z %.2f um, %dx%d, %g ms/px %s, %.1f s'], r, planeName{plane}, ...
                    m.name, axName, axisCounter(), q.A, Sc.xv(1), Sc.xv(end), Sc.yv(1), Sc.yv(end), z, numel(Sc.xv), ...
                    numel(Sc.yv), 1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'), Sc.duration));
                [sNow, ~] = positions();
                ok = ~rec.lost & isfinite(sNow);
                view.points(sNow(ok), rec.A(ok), rec.plus(ok), rec.pass(ok) == 0);
            end
        end

        function keepTry(Sc, status, note)
            R.nNotUsed = R.nNotUsed + 1;
            tries(end + 1) = struct('scanNo', nTriesAll + 1, 'status', status, 'note', note, 'cnt', axisCounter(), ...
                'img', single(Sc.img), 'xv', Sc.xv, 'yv', Sc.yv);
        end

        function logScan(Sc, qq, pass, status, note)
            % one line per scan: in the command window and in scans.csv
            nTriesAll = nTriesAll + 1;
            cnt = axisCounter();
            if isempty(qq)
                qq = struct('xc', NaN, 'yc', NaN, 'A', NaN, 'Ax', NaN, 'Ay', NaN, 'signal', NaN, 'bg', NaN, 'noise', NaN);
            end
            Ao = ifelse(ai == 1, qq.Ay, qq.Ax);
            dS = NaN;
            if ~isempty(beadStart), dS = hypot(qq.xc - beadStart(1), qq.yc - beadStart(2)); end
            line = sprintf(['scan %3d | r%d %s %s | %s %s %d (%+d) | z %.3f | x %.3f..%.3f (%d) y %.3f..%.3f (%d) | ' ...
                '%g ms %s | %.1f s | lines %d/%d'], nTriesAll, r, planeName{plane}, passName(pass), m.name, axName, ...
                cnt, cnt - cnt0, z, Sc.xv(1), Sc.xv(end), numel(Sc.xv), Sc.yv(1), Sc.yv(end), numel(Sc.yv), ...
                1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'), Sc.duration, Sc.linesDone, Sc.linesTotal);
            if isfinite(qq.xc)
                line = [line sprintf(' | centre %.3f, %.3f (%.2f um from the start bead) | asym %.3f | signal %.0f', ...
                    qq.xc, qq.yc, dS, qq.A, qq.signal)];
            end
            line = [line ' | ' status];
            if ~isempty(note), line = [line ': ' note]; end
            fprintf('   %s\n', line);
            scanLog{end + 1, 1} = line;
            if isempty(csvFile), return; end
            fid = fopen(csvFile, 'a');
            if fid < 0, return; end
            fprintf(fid, '%d,%s,%d,%s,%s,%s,%s,%d,%d,%.4f,%.4f,%.4f,%d,%.4f,%.4f,%d,%g,%d,%.2f,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.1f,%.1f,%.2f,"%s"\n', ...
                nTriesAll, datestr(now, 'HH:MM:SS'), r, planeName{plane}, passName(pass), status, m.name, cnt, cnt - cnt0, ...
                z, Sc.xv(1), Sc.xv(end), numel(Sc.xv), Sc.yv(1), Sc.yv(end), numel(Sc.yv), 1000 * o.pixelTime, ...
                o.fastScan, Sc.duration, Sc.linesDone, Sc.linesTotal, qq.xc, qq.yc, dS, qq.A, Ao, qq.signal, qq.bg, ...
                qq.noise, strrep(note, '"', ''''));
            fclose(fid);
        end

        function [s, uu] = positions()
            % the pattern position along the line it moves on (um from the
            % round's start, + = the counter going up), like the spot on the camera
            C = [rec.cx rec.cy];
            ok = ~rec.lost;
            uu = [0 0]; uu(ai) = 1;
            if nnz(ok) >= 3
                D = C(ok, :) - mean(C(ok, :), 1);
                [~, ~, V] = svd(D, 'econ');
                v1 = V(:, 1)';
                if max(abs(D * v1')) >= 0.05, uu = v1; end
            end
            c0 = C(1, :);
            if any(ok)
                t = (C(ok, :) - c0) * uu';
                if sum(t .* (rec.cnt(ok) - cnt0)) < 0, uu = -uu; end
            end
            uu = uu / norm(uu);
            s = (C - c0) * uu';
            R.coordinate = 'pattern position';
        end

        function qq = goTo(target, what, uu) %#ok<INUSD>
            % move the mirror until the pattern is at position target (um
            % along uu), steered by the scans; counters only as the first guess
            qq = [];
            for it = 1:o.maxGuide
                userStop();
                if halted(), return; end
                [sNow, ~] = positions();
                sCur = sNow(end);
                err = target - sCur;
                if abs(err) <= o.tolS, break; end
                sl = slopeFor(sign(err), sNow);
                if ~isfinite(sl) || sl == 0
                    say(5, {sprintf('%s %s %s: no clear link between steps and pattern position - staying here.', ...
                        m.name, axName, what)});
                    break
                end
                n = round(err / sl);
                n = max(-o.maxTravel, min(o.maxTravel, n));
                if n == 0, n = sign(err) * o.minStep; end
                moveAxis(n);
                qq = scanHere(3, n > 0, n);
                [sNow, ~] = positions();
                say(5, {sprintf('%s %s %s: moved %+d steps; the pattern is at %.2f um (target %.2f um).', ...
                    m.name, axName, what, n, sNow(end), target), sprintf('Asymmetry %.3f.', qq.A)});
                if qq.lost, return; end
            end
            if isempty(qq), qq = lastQ; end
        end

        function qq = backToStart()
            % back to the round's start counter (the counters are what we
            % know for sure about the start), then a check scan
            n = cnt0 - axisCounter();
            if n ~= 0, moveAxis(n); end
            qq = scanHere(3, n > 0, n);
            say(5, {sprintf('%s %s back to the start: moved %+d steps (counter %d). Asymmetry %.3f.', m.name, axName, ...
                n, axisCounter(), qq.A)});
        end

        function sl = slopeFor(dirSign, sNow)
            % pattern um per counter step, from the scans of the pass that
            % moved the same way (+ and - steps differ)
            sl = NaN;
            okp = ~rec.lost & isfinite(sNow) & rec.pass > 0 & (rec.plus == (dirSign > 0));
            if nnz(okp) >= 2
                P = polyfit(rec.cnt(okp), sNow(okp), 1); sl = P(1);
            end
            if ~isfinite(sl) || sl <= 0
                okp = ~rec.lost & isfinite(sNow);
                if nnz(okp) >= 2, P = polyfit(rec.cnt(okp), sNow(okp), 1); sl = P(1); end
            end
            if sl <= 0, sl = NaN; end
        end

        function finishRound()
            if isempty(R.why) && R.done, st = 'done'; else, st = R.why; end
            R.resultLine = sprintf(['round %d (plane %s, z %.2f, %s %s): asymmetry %.3f -> %.3f; middle %.2f um ' ...
                '(%.0f%% of %.2f um edge to edge)%s; counter %d -> %d; %d scans used%s%s'], r, planeName{plane}, z, ...
                m.name, axName, R.Astart, R.Aend, R.middle, 100 * R.offFrac, R.width, ifelse(R.wentBack, ', went back', ''), ...
                R.cntStart, R.cntEnd, R.nScans, ifelse(R.nNotUsed > 0, sprintf(' (%d not used)', R.nNotUsed), ''), ...
                ifelse(isempty(st), '', ['; ' st]));
            fprintf('   %s\n', R.resultLine);
            say(5, {R.resultLine});
            if ~isempty(runDir)
                try, view.snapshot(fullfile(runDir, sprintf('round%d.png', r))); catch, end
                try, saveRoundScans(rec, tries, beadStart, fullfile(runDir, sprintf('round%d_scans.png', r)), ...
                        sprintf('round %d: plane %s (z = %.2f um), %s %s', r, planeName{plane}, z, m.name, axName)); catch, end
                save(fullfile(runDir, sprintf('round%d.mat', r)), 'R', 'rec', 'tries', '-v7');
            end
        end
    end

    function q = lostQ()
        q = struct('xc', NaN, 'yc', NaN, 'Ax', NaN, 'Ay', NaN, 'A', NaN, 'lr', NaN, 'signal', 0, 'noise', NaN, ...
            'bg', NaN, 'lost', true, 'rSym', o.rSym, 'mirrorUsed', 0);
    end

    function abort(why)
        if isempty(abortWhy), abortWhy = why; end
        userKind = 'abort';
        fprintf('   STOPPING: %s\n', why);
        if ~isempty(view), view.setStatus(['STOPPED: ' why]); end
    end

    function S = doScan(c, zz)
        % one xy scan. When the lab scanner gives up part way (a line timed
        % out: it then stops the whole scan), the missing lines are scanned
        % as a smaller scan and put in place - up to maxResume times, while
        % each part adds lines.
        t0 = tic;
        [S, err] = rawScan(c, zz, o);
        [S.complete, S.linesDone, S.linesTotal, dimL, i1, i2] = scanComplete(S.img);
        S.parts = 1;
        firstBad = [i1 i2];
        noGain = 0;
        while ~S.complete && S.linesDone > 0 && S.parts <= o.maxResume && noGain < 2
            if userStop(), break; end
            if i2 - i1 + 1 < 2                          % a part needs 2 lines (1 line = a 1D scan)
                if i2 < S.linesTotal, i2 = i2 + 1; else, i1 = i1 - 1; end
            end
            oo = o; cc = c;
            if dimL == 1                                % lines run along x: the bad y rows
                oo.points(2) = i2 - i1 + 1; oo.window(2) = S.yv(i2) - S.yv(i1); cc(2) = (S.yv(i1) + S.yv(i2)) / 2;
            else                                        % lines run along y: the bad x columns
                oo.points(1) = i2 - i1 + 1; oo.window(1) = S.xv(i2) - S.xv(i1); cc(1) = (S.xv(i1) + S.xv(i2)) / 2;
            end
            fprintf('      (%d of %d lines good%s: scanning lines %d-%d again)\n', S.linesDone, S.linesTotal, ...
                ifelse(isempty(err), '', [', scanner: ' err]), i1, i2);
            [P, e2] = rawScan(cc, zz, oo);
            if ~isempty(e2), err = e2; end
            S.parts = S.parts + 1;
            Pi = P.img;
            want = [i2 - i1 + 1, size(S.img, 2)];
            if dimL == 2, want = [size(S.img, 1), i2 - i1 + 1]; end
            if ~isequal(size(Pi), want), break; end
            badS = lineBad(S.img, dimL, NaN);           % (median of the good lines so far)
            Sg = S.img; if dimL == 1, Sg = Sg(~badS, :); else, Sg = Sg(:, ~badS); end
            gl = find(~lineBad(Pi, dimL, median(Sg(Sg > 0))));
            before = S.linesDone;
            if dimL == 1, S.img(i1 - 1 + gl, :) = Pi(gl, :); else, S.img(:, i1 - 1 + gl) = Pi(:, gl); end
            [S.complete, S.linesDone, S.linesTotal, ~, i1, i2] = scanComplete(S.img);
            if S.linesDone > before, noGain = 0; else, noGain = noGain + 1; end
        end
        S.duration = toc(t0);
        S.err = err;
        if S.parts > 1 && S.complete
            S.resumeNote = sprintf('done in %d parts (lines %d-%d were bad at first%s)', S.parts, firstBad(1), ...
                firstBad(2), ifelse(isempty(err), '', ['; scanner: ' err]));
        else
            S.resumeNote = '';
        end
    end

    function [S, msg] = rawScan(c, zz, oo)
        % one call of the scanner (or the test's scan function); msg = its
        % error, or the warning it left (the lab scanner warns 'Timeout
        % while waiting for scan' when a line fails)
        msg = '';
        lastwarn('');
        try
            if ~isempty(o.scanFcn)
                S = o.scanFcn(c, zz, oo);
            else
                S = labScan(c, zz, oo);
            end
        catch e
            msg = e.message;
            hw = oo.window / 2;
            S = struct('img', zeros(oo.points(2), oo.points(1)), 'xv', c(1) + linspace(-hw(1), hw(1), oo.points(1)), ...
                'yv', c(2) + linspace(-hw(2), hw(2), oo.points(2)), 'z', zz);
        end
        S.img = double(S.img(:, :, 1));
        if isempty(msg), msg = lastwarn; end
    end

    function S = labScan(c, zz, oo)
        % an xy scan at height zz around c with the lab's stage scanner
        sp = StageScanParams();
        hw = oo.window / 2;
        sp.from = [c(1) - hw(1), c(2) - hw(2), zz];
        sp.to = [c(1) + hw(1), c(2) + hw(2), zz];
        sp.numPoints = [oo.points(1) oo.points(2) 1];
        sp.fixedPos = [c(1) c(2) zz];
        sp.isFixed = [false false true];
        sp.pixelTime = o.pixelTime;
        sp.continuous = false;
        sp.fastScan = o.fastScan;
        sp.autoSave = o.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        if isempty(img) || ~isnumeric(img) || isscalar(img)
            img = zeros(oo.points(2), oo.points(1));     % nothing came back: counts as incomplete
        end
        S = struct('img', double(img(:, :, 1)), 'xv', sp.getFirstScanAxisVector(), ...
            'yv', sp.getSecondScanAxisVector(), 'z', zz);
    end

    function moveAxis(n)
        d = [0 0]; d(ai) = n;
        m.moveBy(d);
    end

    function c = axisCounter()
        p = m.getPosition();
        c = p(ai);
    end

    function tf = halted()
        tf = any(strcmp(userKind, {'now', 'abort'}));
    end

    function tf = userStop()
        if ~isempty(view)
            drawnow;
            kReq = view.stopRequested;
            if ~isempty(kReq) && ~strcmp(userKind, 'abort') && ~strcmp(userKind, 'now'), userKind = kReq; end
        end
        tf = ~isempty(userKind);
    end

    function c = snapC(c)
        c = round(c / 0.01) * 0.01;                 % scan centres on a 10 nm grid
    end

    function say(stage, body)
        if ischar(body), body = {body}; end
        nm = {'step 1/5: xy scan at this plane', 'step 2/5: pass 1, + to the edge', ...
            'step 3/5: pass 2, - back across to the other edge', 'step 4/5: the most symmetric place', ...
            'step 5/5: to the middle (steered by the scans)'};
        if ischar(stage)
            hdr = 'DONE';
        else
            hdr = sprintf('ROUND %d of up to %d  |  plane %s (z = %.2f um)  |  %s %s  |  %s', r, o.maxRounds, ...
                planeName{plane}, z, m.name, axName, nm{min(stage, 5)});
        end
        lastSay = [{hdr}; body(:)];
        if ~isempty(view), view.explain(lastSay); end
    end

    function txt = summaryText()
        lines = arrayfun(@(R) ['  ' R.resultLine], rounds, 'UniformOutput', false);
        bs = 'not found';
        if ~isempty(beadStart), bs = sprintf('x %.3f, y %.3f um', beadStart(1), beadStart(2)); end
        txt = sprintf(['\n==== STED alignment on a bead  %s ====\naxis %s; plane A z = %.3f um (%s), ' ...
            'plane B z = %.3f um (%s); edge = asymmetry %.2f above the best\n%s\n' ...
            'first scan centred at x %.3f, y %.3f um; bead pattern at the start: %s\n%s\n' ...
            '%d xy scans used, %d scanned (every scan: scans.csv)\n' ...
            'counters: sted1 %s -> %s, sted2 %s -> %s\nstopped: %s\n'], datestr(now, 'yyyy-mm-dd HH:MM:SS'), ...
            axName, o.zPlanes(1), o.planeMirrors{1}, o.zPlanes(2), o.planeMirrors{2}, o.edgeDrop, settingsLine, ...
            snapC(double(o.centre(1))), snapC(double(o.centre(2))), bs, strjoin(lines, newline), nScansAll, nTriesAll, ...
            mat2str(start.sted1), mat2str(PiezoMirrors.get('sted1').getPosition()), mat2str(start.sted2), ...
            mat2str(PiezoMirrors.get('sted2').getPosition()), stopReason);
    end

    function writeSummary()
        if isempty(runDir), return; end
        fid = fopen(fullfile(runDir, 'summary.txt'), 'w');
        if fid < 0, return; end
        fprintf(fid, '%s', summaryText());
        fclose(fid);
    end
end

% =====================================================================
function [ok, nDone, nTotal, dimL, i1, i2] = scanComplete(img)
% Which lines of a scan are good. Lines run along x (rows, dimL = 1) or y
% (columns, dimL = 2), as the lab scanner chose (x unless there are more y
% points). A line is bad when the scanner never filled it (all zeros) or
% when its counting went out of step with the pixels: then some pixels
% read exactly 0 (impossible at these count rates) or absurd values (> 20x
% the scan's median). i1..i2: the first and the last bad line.
img = double(img(:, :, 1));
empty = ~isfinite(img) | img == 0;
zr = all(empty, 2); zc = all(empty, 1);
if any(zr) && ~all(zr), dimL = 1;
elseif any(zc) && ~all(zc), dimL = 2;
else, dimL = 1 + (size(img, 1) > size(img, 2)); end
pos = img(isfinite(img) & img > 0);
med = median(pos);
if isempty(pos), med = NaN; end
bad = lineBad(img, dimL, med);
nTotal = numel(bad); nDone = nnz(~bad); ok = ~any(bad);
i1 = find(bad, 1); i2 = find(bad, 1, 'last');
end

function bad = lineBad(img, dimL, med)
% bad lines (see scanComplete); med = the typical value of good pixels
img = double(img(:, :, 1));
badPix = ~isfinite(img) | img == 0;
if isfinite(med), badPix = badPix | img > 20 * med; end
if dimL == 1, bad = any(badPix, 2); else, bad = any(badPix, 1)'; end
end

function saveRoundScans(rec, tries, beadStart, file, ttl)
% all of a round's scans side by side (used ones and the ones not used),
% with the pattern centre and where the bead was at the start of the run
n = numel(rec.img) + numel(tries);
if n == 0, return; end
f = figure('Visible', 'off', 'Color', 'w', 'Position', [0 0 1600 max(400, 330 * ceil(n / 6))]);
cleanup = onCleanup(@() close(f));
t = tiledlayout(f, ceil(n / 6), min(n, 6), 'TileSpacing', 'compact', 'Padding', 'compact');
title(t, ttl, 'Interpreter', 'none');
items = [num2cell([rec.scanNo(:) (1:numel(rec.img))' ones(numel(rec.img), 1)], 2); ...
    num2cell([[tries.scanNo]' (1:numel(tries))' zeros(numel(tries), 1)], 2)];
order = cellfun(@(c) c(1), items);
[~, ix] = sort(order);
for k = ix(:)'
    it = items{k};
    ax = nexttile(t);
    if it(3) == 1
        j = it(2); img = rec.img{j}; xv = rec.xv{j}; yv = rec.yv{j};
        lab = sprintf('scan %d: cnt %d, asym %.3f', it(1), rec.cnt(j), rec.A(j));
        cxy = [rec.cx(j) rec.cy(j)];
    else
        j = it(2); img = tries(j).img; xv = tries(j).xv; yv = tries(j).yv;
        lab = sprintf('scan %d: NOT USED (%s)', it(1), tries(j).status);
        cxy = [NaN NaN];
    end
    imagesc(ax, xv, yv, img); set(ax, 'YDir', 'normal'); axis(ax, 'image'); hold(ax, 'on');
    plot(ax, cxy(1), cxy(2), 'm+', 'MarkerSize', 10, 'LineWidth', 1.5);
    if ~isempty(beadStart), plot(ax, beadStart(1), beadStart(2), 'wx', 'MarkerSize', 9, 'LineWidth', 1.5); end
    title(ax, lab, 'FontSize', 8, 'FontWeight', 'normal', 'Interpreter', 'none');
    set(ax, 'FontSize', 7);
end
print(f, file, '-dpng', '-r80');
end

function s = passName(pass)
nm = {'start', 'pass+', 'pass-', 'goto'};
s = nm{min(pass, 3) + 1};
end

function [e, ok] = crossing(s, A, iMin, dirn, level)
% from the most symmetric point, walk in direction dirn until the asymmetry
% reaches level; interpolate. ok = false: the level was not reached (the
% last point on that side is used).
ok = false;
j = iMin;
while true
    jn = j + dirn;
    if jn < 1 || jn > numel(s), e = s(j); return; end
    if A(jn) >= level
        t = (level - A(j)) / max(A(jn) - A(j), eps);
        e = s(j) + t * (s(jn) - s(j));
        ok = true;
        return
    end
    j = jn;
end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('zPlanes', [], 'axis', 'x', 'planeMirrors', {{'sted2', 'sted1'}}, 'centre', [], ...
    'window', [3.6 3.6], 'points', [19 19], 'pixelTime', 0.005, 'fastScan', false, 'autoSave', [], ...
    'step', 20, 'minStep', 5, 'maxStep', [], 'maxTravel', 400, 'edgeDrop', 0.12, 'maxSweep', 10, 'doneFrac', 0.1, ...
    'tolDone', 0.05, 'doneDrop', 0.03, 'tolS', 0.05, ...
    'maxGuide', 5, 'maxRounds', 8, 'rSym', 1.5, 'scanRetries', 2, 'maxResume', 10, 'followAt', 0.5, 'searchR', 1, ...
    'maxJump', 0.8, 'maxDrift', 1.5, 'settle_s', 0.2, 'live', true, 'liveView', [], ...
    'outDir', 'C:\lab\piezoMirrorCalibration', 'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'scanFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignStedBead:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if numel(o.zPlanes) ~= 2, error('alignStedBead:opts', 'zPlanes = [zA zB] (um, the two z planes).'); end
o.axis = lower(char(o.axis));
if ~any(strcmp(o.axis, {'x', 'y'})), error('alignStedBead:opts', 'axis must be ''x'' or ''y''.'); end
if ~iscell(o.planeMirrors) || numel(o.planeMirrors) ~= 2
    error('alignStedBead:opts', 'planeMirrors = {mirror for plane A, mirror for plane B}.');
end
if isempty(o.maxStep), o.maxStep = 2 * o.step; end
if numel(o.window) == 1, o.window = [o.window o.window]; end
if numel(o.points) == 1, o.points = [o.points o.points]; end
end
