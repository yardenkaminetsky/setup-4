function res = maximizeStedBead(opts)
% maximizeStedBead - make the gold bead's signal at one point as strong as
% possible with SMALL moves of the STED mirrors, one mirror after the other.
%
%   res = maximizeStedBead();                                     % the point = where the stage is now
%   res = maximizeStedBead(struct('point', [-1.21 12.47 4970.2]));   % x y z (um)
%
% Put the stage on a clear, bright point of the gold bead first (light
% from the bead, at the z where it is bright), the red laser on, lifetime
% off.
%
% Rounds: mirror 1 (mirrors{1}, sted2), mirror 2 (sted1), mirror 1, ...
% Each round:
%   1. an xy scan around the point (xyWindow 2 um, xyPoints 21): the
%      brightest point of the bead near it (within searchR); the stage goes
%      there (at most maxRecentre um - farther means another feature or
%      the bead was lost: the run stops).
%   2. the counts there: nReads readings of readTime, averaged.
%   3. the round's mirror, its x axis then its y axis: steps of `step`
%      while the counts get better (by more than minGain and the noise);
%      at the first step that is not better it steps back and tries the
%      other way. Never more than maxTravel steps from where the axis
%      started in this round - small moves, so the bead stays in the focus.
%   4. the counts at the end of the round.
% Stops when the last round of each mirror gained less than minGain, after
% maxRounds, or with STOP (mirrors stay) / Finish this round.
%
% Options (struct): point [] (stage position), mirrors {'sted2','sted1'},
%   axes 'xy', step 10, maxTravel 60, readTime 0.1 s, nReads 3,
%   minGain 0.01, kNoise 2, maxRounds 8, xyWindow 2 um, xyPoints 21,
%   pixelTime 0.005 s, fastScan false, autoSave [] (= the GUI's box),
%   searchR 0.6 um, maxRecentre 0.5 um, lostK 8, scanRetries 2, settle_s
%   0.2, live true, liveView [], outDir 'C:\lab\piezoMirrorCalibration',
%   json, stageName '', scanFcn [], readFcn []
%   (tests: S = scanFcn(centre, z, oo) with S.img, S.xv, S.yv;
%   [kcps, ste] = readFcn([x y z], readTime)).
% Saved in outDir\stedMax_<time>: reads.csv (every reading), scans.csv
% (every xy scan), round<k>_xy.png (the window after the round's scan),
% round<k>.png (the window at the end of the round), run.mat, summary.txt.

if nargin < 1, opts = struct(); end
o = defaults(opts);
axIdx = arrayfun(@(c) find('xy' == c), o.axes);

% ---------------- mirrors ----------------
names = unique([{'sted1', 'sted2'}, o.mirrors]);
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('maximizeStedBead:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
mir = cellfun(@(nm) PiezoMirrors.get(nm), o.mirrors, 'UniformOutput', false);
start = struct('sted1', PiezoMirrors.get('sted1').getPosition(), 'sted2', PiezoMirrors.get('sted2').getPosition());

% ---------------- scanner, counter ----------------
scanner = []; stage = []; spcm = []; stageName = '';
if isempty(o.scanFcn) || isempty(o.readFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('maximizeStedBead:scanner', 'No stage scanner: start the lab setup (Setup.init / the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('maximizeStedBead:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    spcm = getObjByName(Spcm.NAME);
    if isempty(spcm), error('maximizeStedBead:spcm', 'No counter (Spcm) in the lab setup.'); end
    if isempty(o.point), o.point = [stage.Pos('x') stage.Pos('y') stage.Pos('z')]; end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if isempty(o.point) || numel(o.point) ~= 3
    error('maximizeStedBead:point', 'Give point = [x y z] of the bright bead point (um).');
end
pt = double(o.point(:)');
pt(1:2) = snapC(pt(1:2));
pt0 = pt;

% ---------------- output, window ----------------
runDir = ''; readsCsv = ''; scansCsv = '';
if ~isempty(o.outDir)
    runDir = fullfile(o.outDir, ['stedMax_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
    readsCsv = fullfile(runDir, 'reads.csv');
    scansCsv = fullfile(runDir, 'scans.csv');
    writeLine(readsCsv, ['reading,time,round,mirror,axis,what,counter,fromAxisStart,kcps,ste,x_um,y_um,z_um,' ...
        'kept,note']);
    writeLine(scansCsv, ['scan,time,round,status,z_um,xFrom_um,xTo_um,nx,yFrom_um,yTo_um,ny,pixelTime_ms,fastScan,' ...
        'duration_s,peakX_um,peakY_um,peak_kcps,background,noise,moved_um,note']);
end
view = o.liveView;
if isempty(view) && o.live, view = BeadMaxView('STED: maximise the bead signal'); end
if ~isempty(view) && ~isempty(scanner), view.onStop = @() scanner.stopScan(); end
settingsLine = sprintf(['mirrors %s then %s, axes %s, steps of %d, at most %d steps from where an axis started its ' ...
    'round; %d x %.2f s per reading; better = more than %.0f%% and %g x the noise; xy scan %.1f um, %d x %d, %g ms, %s'], ...
    o.mirrors{1}, o.mirrors{2}, o.axes, o.step, o.maxTravel, o.nReads, o.readTime, 100 * o.minGain, o.kNoise, ...
    o.xyWindow, o.xyPoints, o.xyPoints, 1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'));
fprintf(['\nmaximizeStedBead: the bead point x %.3f, y %.3f, z %.3f um.\n%s\n' ...
    'Start counters: sted1 %s, sted2 %s (to go back: PiezoMirrors.get(''sted1'').moveTo(%s) etc. - open loop)\n'], ...
    pt(1), pt(2), pt(3), settingsLine, mat2str(start.sted1), mat2str(start.sted2), mat2str(start.sted1));
if ~isempty(runDir)
    fprintf('Saving to %s\n', runDir);
    if ~isempty(view), view.setStatus(['saving to ' runDir]); end
end

rounds = struct('round', {}, 'mirror', {}, 'point', {}, 'kStart', {}, 'kEnd', {}, 'gain', {}, 'moves', {}, ...
    'why', {}, 'resultLine', {});
userKind = ''; abortWhy = '';
nRead = 0; nScan = 0; r = 0; mi = 1; m = mir{1};
ptHist = pt(1:2);
reads = struct('k', zeros(0, 1), 'round', zeros(0, 1), 'mirror', zeros(0, 1), 'axis', zeros(0, 1), ...
    'cnt', zeros(0, 1), 'kcps', zeros(0, 1), 'ste', zeros(0, 1), 'kept', false(0, 1));
lastGain = [NaN NaN];
stopReason = '';

% ---------------- rounds ----------------
for r = 1:o.maxRounds
    mi = 1 + mod(r - 1, 2);
    m = mir{mi};
    R = runRound();
    rounds(end + 1) = R; %#ok<AGROW>
    writeSummary();
    if ~isempty(abortWhy) || ~isempty(userKind), break; end
    lastGain(mi) = R.gain;
    if all(isfinite(lastGain)) && all(lastGain < o.minGain)
        stopReason = sprintf(['the last round of each mirror gained less than %.0f%% (%s %+.1f%%, %s %+.1f%%): ' ...
            'at the top'], 100 * o.minGain, o.mirrors{1}, 100 * lastGain(1), o.mirrors{2}, 100 * lastGain(2));
        break
    end
    if r == o.maxRounds, stopReason = sprintf('maxRounds = %d done', o.maxRounds); end
end
if ~isempty(abortWhy)
    stopReason = abortWhy;
elseif strcmp(userKind, 'now')
    stopReason = 'stopped by you (STOP): mirrors left where they were';
elseif strcmp(userKind, 'finish')
    stopReason = 'finished early by you (Finish this round)';
end
if isempty(stopReason), stopReason = 'no round'; end
if ~isempty(spcm), try, spcm.setSPCMEnable(false); catch, end, end

res = struct();
res.rounds = rounds;
res.stopReason = stopReason;
res.ok = ~isempty(rounds) && isempty(abortWhy) && isempty(userKind) && contains(stopReason, 'at the top');
res.point = pt; res.pointStart = pt0;
res.kStart = NaN; res.kEnd = NaN;
if ~isempty(rounds), res.kStart = rounds(1).kStart; res.kEnd = rounds(end).kEnd; end
res.counters = struct('start', start, 'final', struct('sted1', PiezoMirrors.get('sted1').getPosition(), ...
    'sted2', PiezoMirrors.get('sted2').getPosition()));
res.reads = reads;
res.outDir = runDir;
res.summary = summaryText();
fprintf('%s', res.summary);
writeSummary();
if ~isempty(runDir), save(fullfile(runDir, 'run.mat'), 'res', '-v7'); end
if ~isempty(view)
    say('done', {sprintf('DONE: %s.', stopReason), sprintf('Counts %.0f -> %.0f kcps (%+.1f%%). Counters: sted1 %s -> %s, sted2 %s -> %s.', ...
        res.kStart, res.kEnd, 100 * (res.kEnd / res.kStart - 1), mat2str(start.sted1), mat2str(res.counters.final.sted1), ...
        mat2str(start.sted2), mat2str(res.counters.final.sted2))});
    view.done(stopReason);
end
if ~isempty(runDir), fprintf('Saved to %s\n', runDir); end

    % =================================================================
    function R = runRound()
        R = struct('round', r, 'mirror', m.name, 'point', pt, 'kStart', NaN, 'kEnd', NaN, 'gain', NaN, ...
            'moves', zeros(1, 2), 'why', '', 'resultLine', '');
        fprintf('\n======== round %d: %s ========\n', r, m.name);

        % ---- 1. xy scan: the brightest bead point near the point ----
        say(1, {sprintf('xy scan around the bead point (x %.2f, y %.2f um): where is the bead brightest now?', pt(1), pt(2))});
        if ~findPoint()
            R.why = ifelse(isempty(abortWhy), 'stopped', abortWhy); finishRound(); return
        end
        R.point = pt;
        % ---- 2. counts at the start ----
        say(2, {sprintf('The stage is on the brightest point: x %.2f, y %.2f um. Counts there:', pt(1), pt(2))});
        [k0, s0] = readHere(0, 'start', true);
        if halted(), finishRound(); return; end
        R.kStart = k0;
        best = k0; bestSte = s0;
        % ---- 3. the mirror, x then y ----
        for a = axIdx
            userStop();
            if halted() || strcmp(userKind, 'finish'), break; end
            [best, bestSte, mv, why] = climbAxis(a, best, bestSte);
            R.moves(a) = mv;
            if ~isempty(why), R.why = strtrim([R.why ' ' why]); end
        end
        % ---- 4. counts at the end ----
        if ~halted()
            say(4, {'The counts at the end of the round:'});
            [kE, ~] = readHere(0, 'end', true);
            R.kEnd = kE;
        end
        finishRound();

        function [best, bestSte, mvTot, why] = climbAxis(a, best, bestSte)
            % steps of o.step on axis a while better; when not better: back,
            % and the other way (if the first way gave nothing)
            why = '';
            n0 = axisCounter(a);
            axName = 'xy'; axName = axName(a);
            gained = false;
            for dirn = [+1 -1]
                if dirn < 0 && gained, break; end
                while true
                    userStop();
                    if halted(), mvTot = axisCounter(a) - n0; return; end
                    if abs(axisCounter(a) + dirn * o.step - n0) > o.maxTravel
                        why = sprintf('%s %s: maxTravel (%d steps) reached;', m.name, axName, o.maxTravel);
                        break
                    end
                    moveAxis(a, dirn * o.step);
                    [k, s] = readHere(a, sprintf('%+d', dirn * o.step), false);
                    if halted(), mvTot = axisCounter(a) - n0; return; end
                    need = max(o.minGain * best, o.kNoise * hypot(s, bestSte));
                    if k > best + need
                        markKept();
                        say(3, {sprintf('%s %s %+d steps (%+d from where this axis started): %.0f kcps - better by %.1f%%: stays.', ...
                            m.name, axName, dirn * o.step, axisCounter(a) - n0, k, 100 * (k / best - 1)), ...
                            sprintf('Better = more than %.0f kcps (%.0f%% or %g x the noise).', need, 100 * o.minGain, o.kNoise)});
                        best = k; bestSte = s; gained = true;
                    else
                        say(3, {sprintf('%s %s %+d steps: %.0f kcps - not better than %.0f (needs > %.0f): back.', ...
                            m.name, axName, dirn * o.step, k, best, best + need)});
                        moveAxis(a, -dirn * o.step);
                        [best, bestSte] = readHere(a, 'back', true);       % fresh reference where it stays
                        break
                    end
                end
            end
            mvTot = axisCounter(a) - n0;
            fprintf('   %s %s: moved %+d steps in this round, %.0f kcps\n', m.name, axName, mvTot, best);
        end

        function finishRound()
            if isfinite(R.kStart) && isfinite(R.kEnd), R.gain = R.kEnd / R.kStart - 1; end
            R.resultLine = sprintf('round %d (%s): point (%.2f, %.2f) um; counts %.0f -> %.0f kcps (%+.1f%%); moved x %+d, y %+d steps%s', ...
                r, m.name, R.point(1), R.point(2), R.kStart, R.kEnd, 100 * R.gain, R.moves(1), R.moves(2), ...
                ifelse(isempty(R.why), '', ['; ' R.why]));
            fprintf('   %s\n', R.resultLine);
            say(5, {R.resultLine});
            if ~isempty(view), view.round(r, mi, R.kStart, R.kEnd); end
            if ~isempty(runDir), try, view.snapshot(fullfile(runDir, sprintf('round%d.png', r))); catch, end, end
        end
    end

    % =================================================================
    function ok = findPoint()
        % xy scan around pt; the stage goes to the brightest point near it
        ok = false;
        for t = 1:(1 + o.scanRetries)
            userStop();
            if halted(), return; end
            [S, err] = xyScan(pt(1:2), pt(3));
            nScan = nScan + 1;
            [okS, nDone, nTot] = scanComplete(S.img);
            if ~okS
                logScan(S, 'not used', [], sprintf('incomplete: %d of %d lines good%s', nDone, nTot, ...
                    ifelse(isempty(err), '', ['; scanner: ' err])));
                continue
            end
            X = brightPoint(S.img, S.xv, S.yv, pt(1:2), o.searchR, o.lostK);
            moved = norm(X.c - pt(1:2));
            if X.lost
                logScan(S, 'used', X, 'no bright bead point');
                abort(sprintf(['no bright bead point within %.1f um of x %.2f, y %.2f in the xy scan (peak %.0f over a ' ...
                    'background of %.0f kcps) - mirrors left where they are'], o.searchR, pt(1), pt(2), X.peak, X.bg));
                return
            end
            if moved > o.maxRecentre
                logScan(S, 'used', X, sprintf('the brightest point is %.2f um away', moved));
                abort(sprintf(['the brightest point is %.2f um from the bead point (more than %.1f um: another feature, ' ...
                    'or the bead was lost) - mirrors left where they are'], moved, o.maxRecentre));
                return
            end
            logScan(S, 'used', X, '');
            pt(1:2) = snapC(X.c);
            ptHist(end + 1, :) = pt(1:2);
            if ~isempty(view)
                view.showXY(S.img, S.xv, S.yv, pt(1:2), ptHist(1:end-1, :), sprintf(['round %d (%s): xy scan at z %.2f; ' ...
                    'brightest point (%.2f, %.2f) um, %.0f kcps, moved %.2f um'], r, m.name, pt(3), pt(1), pt(2), X.peak, moved));
                if ~isempty(runDir), try, view.snapshot(fullfile(runDir, sprintf('round%d_xy.png', r))); catch, end, end
            end
            ok = true;
            return
        end
        abort(sprintf('xy scan incomplete %d times in a row - the lab scanner keeps losing lines; mirrors left where they are', ...
            1 + o.scanRetries));
    end

    function [k, s] = readHere(a, what, kept)
        % nReads readings at the bead point, averaged
        v = NaN(1, o.nReads); e = NaN(1, o.nReads);
        for j = 1:o.nReads
            if halted(), break; end
            [v(j), e(j)] = readPoint();
        end
        g = isfinite(v);
        k = mean(v(g));
        s = std(v(g)) / sqrt(max(1, nnz(g)));
        if nnz(g) == 1, s = e(g); end
        if ~isfinite(s) || s <= 0, s = max(sqrt(max(k, 0) / max(o.readTime * 1000, eps)), eps); end
        nRead = nRead + 1;
        if a == 0, cnt = NaN; fromStart = NaN; axName = '-'; else, cnt = axisCounter(a); fromStart = NaN; axName = 'xy'; axName = axName(a); end
        reads.k(end + 1, 1) = nRead; reads.round(end + 1, 1) = r; reads.mirror(end + 1, 1) = mi;
        reads.axis(end + 1, 1) = a; reads.cnt(end + 1, 1) = cnt; reads.kcps(end + 1, 1) = k;
        reads.ste(end + 1, 1) = s; reads.kept(end + 1, 1) = kept;
        fprintf('   reading %3d  %s  round %d  %s %s %-6s | counter %s | %.1f +- %.1f kcps\n', nRead, ...
            datestr(now, 'HH:MM:SS'), r, m.name, axName, what, num2str(cnt), k, s);
        if ~isempty(readsCsv)
            writeLine(readsCsv, sprintf('%d,%s,%d,%s,%s,%s,%g,%g,%.2f,%.2f,%.4f,%.4f,%.4f,%d,""', nRead, ...
                datestr(now, 'HH:MM:SS'), r, m.name, axName, what, cnt, fromStart, k, s, pt(1), pt(2), pt(3), kept));
        end
        if ~isempty(view), view.reading(nRead, k, s, mi, max(a, 1), kept); end
    end

    function markKept()
        % the last reading is where the mirrors stay
        reads.kept(end) = true;
        if ~isempty(view), view.reading(reads.k(end), reads.kcps(end), reads.ste(end), mi, max(reads.axis(end), 1), true); end
    end

    function [k, s] = readPoint()
        if ~isempty(o.readFcn)
            [k, s] = o.readFcn(pt, o.readTime);
            return
        end
        try, spcm.stopExperimentCount; catch, end
        spcm.setSPCMEnable(true);
        sp = StageScanParams();
        sp.fixedPos = pt;
        sp.pixelTime = o.readTime;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        [k, s] = scanner.scanPoint(stage, spcm, sp);
    end

    function [S, msg] = xyScan(c, zz)
        msg = ''; lastwarn('');
        oo = struct('window', [o.xyWindow o.xyWindow], 'points', [o.xyPoints o.xyPoints], 'pixelTime', o.pixelTime, ...
            'fastScan', o.fastScan, 'autoSave', o.autoSave);
        t0 = tic;
        try
            if ~isempty(o.scanFcn), S = o.scanFcn(c, zz, oo); else, S = labScan(c, zz, oo); end
        catch e
            msg = e.message;
            hw = oo.window / 2;
            S = struct('img', zeros(oo.points(2), oo.points(1)), 'xv', c(1) + linspace(-hw(1), hw(1), oo.points(1)), ...
                'yv', c(2) + linspace(-hw(2), hw(2), oo.points(2)), 'z', zz);
        end
        S.img = double(S.img(:, :, 1)); S.z = zz; S.duration = toc(t0);
        if isempty(msg), msg = lastwarn; end
    end

    function S = labScan(c, zz, oo)
        sp = StageScanParams();
        hw = oo.window / 2;
        sp.from = [c(1) - hw(1), c(2) - hw(2), zz];
        sp.to = [c(1) + hw(1), c(2) + hw(2), zz];
        sp.numPoints = [oo.points(1) oo.points(2) 1];
        sp.fixedPos = [c(1) c(2) zz];
        sp.isFixed = [false false true];
        sp.pixelTime = oo.pixelTime;
        sp.continuous = false;
        sp.fastScan = oo.fastScan;
        sp.autoSave = oo.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        if isempty(img) || ~isnumeric(img) || ~isequal(size(img(:, :, 1)), [oo.points(2) oo.points(1)])
            img = zeros(oo.points(2), oo.points(1));
        end
        S = struct('img', double(img(:, :, 1)), 'xv', sp.getFirstScanAxisVector(), 'yv', sp.getSecondScanAxisVector(), 'z', zz);
    end

    function logScan(S, status, X, note)
        pk = NaN(1, 3); bgv = NaN; nz = NaN; mv = NaN;
        if ~isempty(X), pk = [X.c X.peak]; bgv = X.bg; nz = X.noise; mv = norm(X.c - pt(1:2)); end
        fprintf(['   scan %2d  %s  round %d  %-8s | z %.3f | x %.2f..%.2f (%d) y %.2f..%.2f (%d) | %.1f s | brightest ' ...
            '(%.3f, %.3f) %.0f kcps over %.0f, moved %.2f um%s\n'], nScan, datestr(now, 'HH:MM:SS'), r, status, S.z, ...
            min(S.xv), max(S.xv), numel(S.xv), min(S.yv), max(S.yv), numel(S.yv), S.duration, pk(1), pk(2), pk(3), bgv, ...
            mv, ifelse(isempty(note), '', ['  ' note]));
        if isempty(scansCsv), return; end
        writeLine(scansCsv, sprintf('%d,%s,%d,%s,%.4f,%.4f,%.4f,%d,%.4f,%.4f,%d,%g,%d,%.2f,%.4f,%.4f,%.1f,%.1f,%.2f,%.4f,"%s"', ...
            nScan, datestr(now, 'HH:MM:SS'), r, status, S.z, min(S.xv), max(S.xv), numel(S.xv), min(S.yv), max(S.yv), ...
            numel(S.yv), 1000 * o.pixelTime, o.fastScan, S.duration, pk(1), pk(2), pk(3), bgv, nz, mv, strrep(note, '"', '''')));
    end

    function abort(why)
        if isempty(abortWhy), abortWhy = why; end
        userKind = 'abort';
        fprintf('   STOPPING: %s\n', why);
        if ~isempty(view), view.setStatus(['STOPPED: ' why]); end
    end

    function moveAxis(a, n)
        d = [0 0]; d(a) = n;
        m.moveBy(d);
        if o.settle_s > 0, pause(o.settle_s); end
    end

    function c = axisCounter(a)
        pp = m.getPosition();
        c = pp(a);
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

    function say(stage, body)
        if ischar(body), body = {body}; end
        nm = {'step 1/4: xy scan - the brightest bead point', 'step 2/4: counts at the start', ...
            'step 3/4: small mirror steps while it gets better (x, then y)', 'step 4/4: counts at the end', 'result'};
        if ischar(stage)
            hdr = 'DONE';
        else
            hdr = sprintf('ROUND %d of up to %d  |  %s (mirror %d)  |  %s', r, o.maxRounds, m.name, mi, nm{min(stage, 5)});
        end
        if ~isempty(view), view.explain([{hdr}; body(:)]); end
    end

    function txt = summaryText()
        lines = arrayfun(@(RR) ['  ' RR.resultLine], rounds, 'UniformOutput', false);
        txt = sprintf(['\n==== STED: maximise the bead signal  %s ====\nbead point at the start x %.3f, y %.3f, z %.3f um; ' ...
            'at the end x %.3f, y %.3f um\n%s\n%s\n%d readings, %d xy scans\ncounters: sted1 %s -> %s, sted2 %s -> %s\n' ...
            'stopped: %s\n'], datestr(now, 'yyyy-mm-dd HH:MM:SS'), pt0(1), pt0(2), pt0(3), pt(1), pt(2), settingsLine, ...
            strjoin(lines, newline), nRead, nScan, mat2str(start.sted1), mat2str(PiezoMirrors.get('sted1').getPosition()), ...
            mat2str(start.sted2), mat2str(PiezoMirrors.get('sted2').getPosition()), stopReason);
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
function X = brightPoint(img, xv, yv, hint, searchR, lostK)
% the brightest point of the bead within searchR of hint: the smoothed
% maximum, refined by the weighted centre of what is above half of it
img = double(img); xv = double(xv(:)'); yv = double(yv(:)');
[Xg, Yg] = meshgrid(xv, yv);
b = 2;
border = [reshape(img(1:b, :), [], 1); reshape(img(end-b+1:end, :), [], 1); ...
    reshape(img(:, 1:b), [], 1); reshape(img(:, end-b+1:end), [], 1)];
bg = median(border);
noise = max(1.4826 * median(abs(border - bg)), eps);
sm = conv2(img, ones(3) / 9, 'same');
inner = false(size(img)); inner(2:end-1, 2:end-1) = true;
w = inner & hypot(Xg - hint(1), Yg - hint(2)) <= searchR;
if ~any(w(:)), w = inner; end
t = sm; t(~w) = -inf;
[pk, k] = max(t(:));
X = struct('c', [Xg(k) Yg(k)], 'peak', pk, 'bg', bg, 'noise', noise, 'lost', pk - bg < lostK * noise);
if X.lost, return; end
c = X.c;
J = sm - bg;
for it = 1:3
    s = hypot(Xg - c(1), Yg - c(2)) <= 0.25 & J >= 0.5 * (pk - bg);
    if ~any(s(:)), break; end
    c = [sum(Xg(s) .* J(s)) sum(Yg(s) .* J(s))] / sum(J(s));
end
X.c = c;
end

function [ok, nDone, nTotal] = scanComplete(img)
img = double(img(:, :, 1));
badPix = ~isfinite(img) | img <= 0;
pos = img(~badPix);
if ~isempty(pos), badPix = badPix | img > 20 * median(pos); end
if size(img, 1) <= size(img, 2), bad = any(badPix, 2); else, bad = any(badPix, 1)'; end
nTotal = numel(bad); nDone = nnz(~bad); ok = ~any(bad);
end

function writeLine(file, s)
fid = fopen(file, 'a');
if fid < 0, return; end
fprintf(fid, '%s\n', s);
fclose(fid);
end

function c = snapC(c)
c = round(c / 0.01) * 0.01;
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('point', [], 'mirrors', {{'sted2', 'sted1'}}, 'axes', 'xy', 'step', 10, 'maxTravel', 60, ...
    'readTime', 0.1, 'nReads', 3, 'minGain', 0.01, 'kNoise', 2, 'maxRounds', 8, 'xyWindow', 2, 'xyPoints', 21, ...
    'pixelTime', 0.005, 'fastScan', false, 'autoSave', [], 'searchR', 0.6, 'maxRecentre', 0.5, 'lostK', 8, ...
    'scanRetries', 2, 'settle_s', 0.2, 'live', true, 'liveView', [], 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'scanFcn', [], 'readFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('maximizeStedBead:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if ~iscell(o.mirrors) || numel(o.mirrors) ~= 2, error('maximizeStedBead:opts', 'mirrors = {first, second}.'); end
o.axes = lower(char(o.axes));
if isempty(o.axes) || ~all(ismember(o.axes, 'xy')), error('maximizeStedBead:opts', 'axes: ''xy'', ''x'' or ''y''.'); end
end
