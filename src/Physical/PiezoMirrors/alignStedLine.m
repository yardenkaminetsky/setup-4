function res = alignStedLine(opts)
% alignStedLine - align the STED (red) beam on a gold bead with line scans:
% one z plane and one mirror at a time (the simple method, 2 Dec 2026).
%
%   res = alignStedLine(struct('zPlanes', [4958.83 4959.58], 'centre', [-1.21 12.47]));
%   res = alignStedLine(struct('zPlanes', [4958.83 4959.58], 'axes', 'y'));   % y only
%   res = alignStedLine(struct('zPlanes', 4915.21, 'centre', [3323.33 733.07]));   % ONE plane (z0), sted2
%   res = alignStedLine();      % one plane at z0 = where alignStedTilt last left the bead, sted2
%
% ONE z point (20 Dec 2026, the user: "1 z point (z0) and the mirror I don't
% use in tilt alignment"): zPlanes = z0 alone. Then only plane A, with
% planeMirrors{1} = sted2 by default (alignStedTilt walks sted1), cycles of
% that one plane until it starts within doneFrac. zPlanes [] = z0 and the
% centre from outDir\stedTilt_last.mat (where the last tilt run left the bead).
%
% Put the stage on the bead first (its xy position is the first xy scan's
% centre; or give centre), the red laser on, lifetime off.
%
% The order (axes 'yx', the default):
%   y: cycles of plane A then plane B, until in one cycle BOTH planes
%      started within doneFrac (5%) of their middle - or maxCycles (5);
%   then x the same way;
%   then again y, then x (a "pass"), until in one pass both axes were
%      within 5% already in their first cycle - or maxPasses (3).
% "Within 5%": the plane's start balance was within 5% of the edge-to-edge
% range (2 x edge) from the middle's balance - going to the middle changed
% less than 5%. (A plane whose balance hardly changes with its mirror
% counts as settled too.)
%
% For one axis (the line's direction = the mirrors' axis that moves): plane
% A = zPlanes(1) with planeMirrors{1} (sted2), then plane B = zPlanes(2)
% with planeMirrors{2} (sted1). Per plane:
%   1. ONE xy scan at the plane: the middle of the bead's shadow and its
%      circle (where the shadow is half as deep). A bright bead on a dark
%      background (the red bead of 16-17 Dec) works the same way: the middle
%      of its light and the circle where it is half as bright (beadKind:
%      'auto' decides at the first xy scan; 'shadow' or 'bright' to force).
%   2. a line scan along the axis through the middle (for 'y': along y, at
%      the middle's x), from the middle -lineHalf to +lineHalf. The line is
%      folded at the shadow's centre and the two halves are compared
%      (lineSymmetry): balance = (lower - upper) / (|lower| + |upper|);
%      0 = both halves the same, + = the lower (left) half brighter.
%   3. pass 1: the plane's mirror steps + on that axis, one line per step,
%      until the balance reaches the edge (|balance| = edge and getting
%      worse); smaller steps near it.
%   4. pass 2: steps - back across the start to the edge on the other side
%      (the balance with the other sign).
%   5. the middle between the two edges, from pass 2's lines (all moved the
%      same way, so their counters agree), and the balance at the middle.
%   6. it ASKS you first (buttons in the window): Go to the middle / Back to
%      the start / Stay here (/ Go, and don't ask again this run). Then the
%      mirror steps to that balance (the middle's, or the plane's start
%      balance), steered by line scans (the counters are only the first
%      guess: + and - steps differ and do not repeat).
%   7. (xyAfter, off) one more xy scan, to see the result.
% Nothing re-centres the beam and red is not moved onto green. Brightness
% (the shadow's depth) is only a guard: a side where the
% shadow is less than dimFrac as deep as at the plane's start counts as that
% side's edge.
%
% Every scan is checked: a line with zeros (the lab scanner losing count)
% is scanned again (scanRetries), then the run stops. A bright point never
% makes a line bad (17 Dec 2026: no more "absurd" > 20 x median check).
% Along the line the shadow's centre is measured on every line: when it is
% more than followAt um from the line's centre, the next lines are centred
% on it (the line moves only along itself; its other coordinate stays at
% the middle). It may not jump more than maxJump um between two lines (+1 nm
% per mirror step moved in between: the mirror moves the shadow too), nor
% be more than maxShift um from the xy scan's middle (another bead or
% drift: the run stops).
%
% Options (struct): zPlanes (required, um), axes 'yx' ('y', 'x', 'xy'; axis
%   = the same), doneFrac 0.05, maxCycles 5 (per axis per pass), maxPasses 3,
%   planeMirrors
%   {'sted2','sted1'}, centre [], xyWindow 4.4 um, xyPoints 23, lineHalf []
%   (= circle radius + 1.5 um, at least 1.8), lineStep 0.05 um, pixelTime
%   0.005 s, fastScan false, autoSave [] (= the GUI's box), step 20, minStep
%   5, maxStep 80, maxTravel 600 (steps from the plane's start, every move
%   included), edge 0.1, tolB 0.004, maxGuide 8, maxLines 40 (per pass),
%   dimFrac 0.3, followAt 0.3 um, maxJump 0.4 um, maxShift 1.2 um,
%   scanRetries 2, xyAfter false, ask true (before step 6), answerFcn []
%   (tests: c = answerFcn(P, rec) returns 'go', 'goall', 'back' or 'stay'),
%   settle_s 0.2, live true, liveView [], outDir
%   'C:\lab\piezoMirrorCalibration', json, stageName '', beadKind 'auto'
%   ('shadow', 'bright'), scanFcn []
%   (tests: S = scanFcn(centre, z, oo) with S.img, S.xv, S.yv; a line has
%   oo.points = [1 n] for y or [n 1] for x).
% Saved in outDir\stedLine_<time>: scans.csv (one line per scan),
% plane<k>.png (the window at the end of the plane), plane<k>_xy.png and
% plane<k>_xyAfter.png, plane<k>_lines.png (every line, folded),
% plane<k>.mat, summary.txt. Each scan is also printed in the command window.

if nargin < 1, opts = struct(); end
o = defaults(opts);
axNames = 'xy';
axName = ''; ai = 1; oi = 2; sides = {'left', 'right'}; view = [];
setAxis(o.axes(1));                 % ai = the aligned axis = the line's direction, oi = the line's fixed coordinate

% ---------------- mirrors ----------------
names = {'sted1', 'sted2'};
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('alignStedLine:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
mir = cellfun(@(nm) PiezoMirrors.get(nm), o.planeMirrors, 'UniformOutput', false);
nPl = numel(o.zPlanes);             % 1 (z0 only) or 2 planes
start = struct('sted1', PiezoMirrors.get('sted1').getPosition(), 'sted2', PiezoMirrors.get('sted2').getPosition());

% ---------------- scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('alignStedLine:scanner', 'No stage scanner: start the lab setup (Setup.init / the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('alignStedLine:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.autoSave)
        try, o.autoSave = logical(stage.scanParams.autoSave); catch, o.autoSave = false; end
    end
end
if isempty(o.autoSave), o.autoSave = false; end
if isempty(o.centre) || numel(o.centre) ~= 2
    error('alignStedLine:centre', 'Give centre = [x y] of the bead (um).');
end
centre = snapC(double(o.centre(:)'));

% ---------------- output, window ----------------
runDir = ''; csvFile = '';
if ~isempty(o.outDir)
    runDir = fullfile(o.outDir, ['stedLine_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
    csvFile = fullfile(runDir, 'scans.csv');
    fid = fopen(csvFile, 'w');
    if fid >= 0
        fprintf(fid, ['scan,time,cycle,plane,kind,pass,status,mirror,counter,fromPlaneStart,z_um,xFrom_um,xTo_um,nx,' ...
            'yFrom_um,yTo_um,ny,pixelTime_ms,fastScan,duration_s,centreX_um,centreY_um,balance,asym,depth,' ...
            'background,noise,note\n']);
        fclose(fid);
    else
        csvFile = '';
    end
end
view = o.liveView;
if isempty(view) && o.live, view = LineAlignView('STED alignment on a bead (line scans)', axName); end
if ~isempty(view) && ~isempty(scanner), view.onStop = @() scanner.stopScan(); end
planeName = {'A', 'B'};
settingsLine = sprintf(['axes %s in turn (cycles of A, B until both within %.0f%%, at most %d cycles per axis, ' ...
    '%d passes); xy scans %.1f x %.1f um, %d x %d points; lines %.2f um apart; %g ms per point, ' ...
    '%s scans, GUI autosave %s; mirror steps %d (%d..%d), at most %d steps from a plane''s start; edge = balance +-%.2f'], ...
    o.axes, 100 * o.doneFrac, o.maxCycles, o.maxPasses, o.xyWindow, o.xyWindow, o.xyPoints, o.xyPoints, o.lineStep, ...
    1000 * o.pixelTime, ifelse(o.fastScan, 'fast', 'slow'), ifelse(o.autoSave, 'on', 'off'), o.step, o.minStep, ...
    o.maxStep, o.maxTravel, o.edge);
fprintf(['\nalignStedLine: %s.\n%s\n' ...
    'First xy scan centred at x %.3f, y %.3f um.\n' ...
    'Start counters: sted1 %s, sted2 %s (to go back: PiezoMirrors.get(''sted1'').moveTo(%s) etc. - open loop)\n'], ...
    planesWords(o), settingsLine, ...
    centre(1), centre(2), mat2str(start.sted1), mat2str(start.sted2), mat2str(start.sted1));
if ~isempty(runDir)
    fprintf('Saving to %s (every scan: scans.csv)\n', runDir);
    if ~isempty(view), view.setStatus(['saving to ' runDir]); end
end

planes = struct('pass', {}, 'axis', {}, 'cycle', {}, 'plane', {}, 'z', {}, 'mirror', {}, 'middleXY', {}, ...
    'rCircle', {}, 'line', {}, 'cntStart', {}, 'cntEnd', {}, 'bStart', {}, 'bEnd', {}, 'Astart', {}, 'Aend', {}, ...
    'depthStart', {}, 'edges', {}, 'edgesOk', {}, 'middle', {}, 'target', {}, 'targetWhy', {}, 'offFrac', {}, ...
    'settled', {}, 'done', {}, 'nLines', {}, 'why', {}, 'choice', {}, 'resultLine', {});
userKind = '';          % '' | 'finish' | 'now' (the STOP button) | 'abort' (a check stopped the run)
abortWhy = '';
autoGo = false;         % "Go, and don't ask again"
nScansAll = 0;          % every scan
scanLog = {};
iPass = 0; cyc = 0; plane = 1; z = o.zPlanes(1); m = mir{1}; cnt0 = 0; kPlane = 0;
lineC = NaN; lineC0 = NaN; fixedC = NaN; H = NaN; nPts = 0; rFold = 1.5; depth0 = NaN;
beadKind = lower(char(o.beadKind));     % 'auto' until the first xy scan has seen the bead
movedSince = 0;         % mirror steps since the last line (for the jump check)
rec = []; P = [];
axisLog = {};           % one line per axis block: how many cycles, settled or not
stopReason = '';

% ---------------- passes: y cycles until settled, then x, then again ----------------
for iPass = 1:o.maxPasses
    firstSettled = false(1, numel(o.axes));
    for ia = 1:numel(o.axes)
        setAxis(o.axes(ia));
        settledAxis = false;
        for cyc = 1:o.maxCycles
            stl = false(1, nPl);
            for plane = 1:nPl
                if ~isempty(userKind), break; end
                kPlane = kPlane + 1;
                z = o.zPlanes(plane);
                m = mir{plane};
                P = runPlane();
                planes(end + 1) = P; %#ok<AGROW>
                stl(plane) = P.settled;
                writeSummary();
            end
            if ~isempty(userKind), break; end
            if all(stl)
                settledAxis = true;
                firstSettled(ia) = cyc == 1;
                break
            end
        end
        axisLog{end + 1} = sprintf('pass %d, %s: %d cycle(s), %s', iPass, axName, cyc, ifelse(settledAxis, ...
            sprintf('both planes within %.0f%% in the last one', 100 * o.doneFrac), ...
            ifelse(isempty(userKind), sprintf('not settled after %d cycles (maxCycles)', o.maxCycles), 'stopped'))); %#ok<AGROW>
        fprintf('\n   ---- %s ----\n', axisLog{end});
        if ~isempty(userKind), break; end
    end
    if ~isempty(userKind), break; end
    if all(firstSettled)
        stopReason = sprintf(['aligned: in pass %d every axis (%s) was within %.0f%% in its first cycle - nothing ' ...
            'more to gain'], iPass, o.axes, 100 * o.doneFrac);
        break
    end
    if iPass == o.maxPasses, stopReason = sprintf('maxPasses = %d done (not yet within %.0f%% everywhere)', ...
            o.maxPasses, 100 * o.doneFrac); end
end
if ~isempty(abortWhy)
    stopReason = abortWhy;
elseif strcmp(userKind, 'now')
    stopReason = 'stopped by you (STOP): mirrors left where they were';
elseif strcmp(userKind, 'finish')
    stopReason = 'finished early by you (Finish this plane)';
end
if isempty(stopReason), stopReason = sprintf('done: %d plane(s)', numel(planes)); end

res = struct();
res.planes = planes;
res.stopReason = stopReason;
res.ok = ~isempty(planes) && isempty(abortWhy) && isempty(userKind) && startsWith(stopReason, 'aligned');
res.axisLog = axisLog;
res.counters = struct('start', start, 'final', struct('sted1', PiezoMirrors.get('sted1').getPosition(), ...
    'sted2', PiezoMirrors.get('sted2').getPosition()));
res.nScans = nScansAll;
res.scanLog = scanLog;
res.beadKind = beadKind;            % 'shadow' or 'bright' (as measured), 'auto' = no bead seen
res.outDir = runDir;
res.summary = summaryText();
fprintf('%s', res.summary);
writeSummary();
if ~isempty(view)
    say('done', {sprintf('DONE: %s.', stopReason), sprintf('Counters: sted1 %s -> %s, sted2 %s -> %s.', ...
        mat2str(start.sted1), mat2str(res.counters.final.sted1), mat2str(start.sted2), mat2str(res.counters.final.sted2))});
    view.done(stopReason);
end
if ~isempty(runDir), fprintf('Saved to %s\n', runDir); end

    % =================================================================
    function P = runPlane()
        P = struct('pass', iPass, 'axis', axName, 'cycle', cyc, 'plane', plane, 'z', z, 'mirror', m.name, ...
            'middleXY', [NaN NaN], 'rCircle', NaN, 'line', [NaN NaN NaN], 'cntStart', axisCounter(), 'cntEnd', NaN, ...
            'bStart', NaN, 'bEnd', NaN, 'Astart', NaN, 'Aend', NaN, 'depthStart', NaN, 'edges', [NaN NaN], ...
            'edgesOk', [false false], 'middle', NaN, 'target', NaN, 'targetWhy', '', 'offFrac', NaN, 'settled', false, ...
            'done', false, 'nLines', 0, 'why', '', 'choice', '', 'resultLine', '');
        rec = struct('cnt', zeros(0, 1), 'b', zeros(0, 1), 'A', zeros(0, 1), 'xc', zeros(0, 1), ...
            'depth', zeros(0, 1), 'bg', zeros(0, 1), 'kind', zeros(0, 1), 'scanNo', zeros(0, 1), ...
            'p', {{}}, 'pos', {{}});
        cnt0 = P.cntStart;
        xyStart = []; xyEnd = [];
        hdr = sprintf('pass %d, %s cycle %d: plane %s (z = %.2f um) | %s %s', iPass, axName, cyc, planeName{plane}, z, ...
            m.name, axName);
        fprintf('\n======== %s ========\n', hdr);
        if ~isempty(view)
            view.planeStart(sprintf('%s cycle %d, plane %s: %s %s', axName, cyc, planeName{plane}, m.name, axName), o.edge, NaN);
        end

        % ---- 1. one xy scan: the middle and the circle ----
        say(1, {sprintf('xy scan at this plane: the middle of the bead''s %s and its circle.', bw())});
        xyStart = xyFind(centre, 'xy');
        if isempty(xyStart), P.why = ifelse(isempty(abortWhy), 'stopped', abortWhy); finishPlane(); return; end
        centre = xyStart.c;
        P.middleXY = xyStart.c; P.rCircle = xyStart.r;
        lineC = xyStart.c(ai); fixedC = xyStart.c(oi); lineC0 = lineC;
        H = o.lineHalf;
        if isempty(H), H = max(1.8, xyStart.r + 1.5); end
        nPts = round(2 * H / o.lineStep) + 1;
        rFold = min(xyStart.r + 0.8, H - 0.5);
        P.line = [lineC - H, lineC + H, fixedC];
        [lx, ly] = lineXY();
        if ~isempty(view)
            view.showXY(xyStart.img, xyStart.xv, xyStart.yv, xyStart.c, xyStart.r, lx, ly, sprintf(['plane %s, z %.2f: ' ...
                'middle (%.2f, %.2f) um, circle r %.2f um; line along %s at %s = %.2f'], planeName{plane}, z, ...
                xyStart.c(1), xyStart.c(2), xyStart.r, axName, axNames(oi), fixedC));
            if ~isempty(runDir), try, view.snapshot(fullfile(runDir, sprintf('plane%d_xy.png', kPlane))); catch, end, end
        end
        say(1, {sprintf('The middle is at x %.2f, y %.2f um; the circle (%s) has radius %.2f um.', ...
            xyStart.c(1), xyStart.c(2), ifelse(strcmp(beadKind, 'bright'), 'half as bright', 'half-deep shadow'), xyStart.r), sprintf(['From now on only lines along %s through the middle ' ...
            '(%s %.2f to %.2f um at %s = %.2f, %d points).'], axName, axName, lineC - H, lineC + H, axNames(oi), fixedC, nPts)});

        % ---- 2. the first line ----
        q = lineHere(0);
        if halted() || q.lost
            if ~halted(), abort(sprintf('no clear %s on the first line at plane %s - mirrors left where they are', ...
                    bw(), planeName{plane})); end
            P.why = abortWhy; finishPlane(); return
        end
        depth0 = q.depth;
        P.bStart = q.balance; P.Astart = q.A; P.depthStart = q.depth;
        if ~isempty(view)
            view.planeStart(sprintf('%s cycle %d, plane %s: %s %s', axName, cyc, planeName{plane}, m.name, axName), ...
                o.edge, o.dimFrac * depth0);
            plotPoints();
        end
        say(2, {sprintf('Start: balance %+.3f (%s). Edges at %+.2f and %+.2f.', q.balance, balanceWords(q.balance), ...
            o.edge, -o.edge)});

        % ---- 3. pass 1: + to the edge ----
        why1 = sweep(+1, 1);
        % ---- 4. pass 2: - across to the other edge ----
        why2 = '';
        if ~halted(), why2 = sweep(-1, 2); end
        P.why = strtrim(strjoin({why1, why2}, ' '));
        if halted(), finishPlane(); return; end

        % ---- 5. the middle between the edges ----
        [P.edges, P.edgesOk, P.middle, P.target, P.targetWhy] = analyse();
        if ~isempty(view), view.marks(P.edges, P.middle, P.target); end
        say(5, {sprintf('Edges at %s steps (%s), middle at %+.0f steps from the plane''s start.', ...
            mat2str(round(P.edges)), edgeWords(P.edgesOk), P.middle), ...
            sprintf('Target: balance %+.3f (%s).', P.target, P.targetWhy)});
        fprintf('   analysis: edges %s steps (%s), middle %+.0f, target balance %+.3f (%s)\n', ...
            mat2str(round(P.edges)), edgeWords(P.edgesOk), P.middle, P.target, P.targetWhy);

        % ---- 6. ask, then to the target, steered by the lines ----
        P.choice = askMove();
        switch P.choice
            case 'go'
                if isfinite(P.target), goTarget(P.target); else, backByCounter(); end
            case 'back'
                % back to the balance the plane started with (steered by the
                % lines; by the counter only when the balance hardly changes)
                if isfinite(P.target) && isfinite(P.bStart), goTarget(P.bStart); else, backByCounter(); end
            otherwise
                say(6, {sprintf('%s %s stays here (%+d steps from the plane''s start), as you chose.', m.name, ...
                    axName, axisCounter() - cnt0)});
        end
        if halted(), finishPlane(); return; end

        % ---- 7. xy scan after ----
        if o.xyAfter && ~halted()
            say(7, {'xy scan at this plane again, to see the result (nothing moves).'});
            xyEnd = xyFind(centre, 'xyAfter');
            if ~isempty(xyEnd)
                centre = xyEnd.c;
                if ~isempty(view)
                    view.showXY(xyEnd.img, xyEnd.xv, xyEnd.yv, xyEnd.c, xyEnd.r, lx, ly, sprintf(['plane %s after: ' ...
                        'middle (%.2f, %.2f) um, circle r %.2f um'], planeName{plane}, xyEnd.c(1), xyEnd.c(2), xyEnd.r));
                    if ~isempty(runDir), try, view.snapshot(fullfile(runDir, sprintf('plane%d_xyAfter.png', kPlane))); catch, end, end
                end
            end
        end
        finishPlane();

        % ---- helpers of the plane ----
        function why = sweep(dirn, passNo)
            why = '';
            sideName = ifelse(dirn > 0, '+', '-');
            S = o.step;
            bPrev = lastB();
            s1 = sign(bPrev);
            small1 = abs(bPrev) < o.edge / 4;       % pass 2 starts near 0: either side ends it
            for k = 1:o.maxLines
                userStop();                         % (Finish: this plane is finished first)
                if halted(), break; end
                d = axisCounter() - cnt0;
                left = o.maxTravel - dirn * d;      % steps left before maxTravel on this side
                if left < o.minStep
                    why = sprintf('%s side: %+d steps from the start (maxTravel).', sideName, d); break
                end
                S = min(S, left);
                moveAxis(dirn * S);
                q = lineHere(passNo);
                if halted(), break; end
                if q.lost
                    why = sprintf('%s side: the %s was lost on the line.', sideName, bw()); break
                end
                if dirn * (axisCounter() - cnt0) > 0 && q.depth < o.dimFrac * depth0   % (only on this pass's own side: pass 2 starts on the other, dim edge)
                    why = sprintf('%s side: too dim (the %s %.0f%% as %s as at the start).', sideName, bw(), ...
                        100 * q.depth / depth0, ifelse(strcmp(beadKind, 'bright'), 'bright', 'deep')); break
                end
                b = q.balance;
                away = abs(b) > abs(bPrev);
                crossed = passNo == 1 || small1 || sign(b) ~= s1;
                say(2 + passNo, {sprintf('%s %s moved %+d steps (now %+d from the plane''s start).', m.name, axName, ...
                    dirn * S, axisCounter() - cnt0), sprintf('Balance %+.3f (%s); edges at %+.2f and %+.2f.', b, ...
                    balanceWords(b), o.edge, -o.edge)});
                if crossed && away && abs(b) >= o.edge, break; end          % the edge on this side
                rate = abs(b - bPrev) / S;                                    % balance per step, this step
                if crossed && away && abs(b) > 0.5 * o.edge && rate > 0
                    % close to the edge: about two more steps to it, finer near it
                    S = max(o.minStep, min(o.maxStep, round(0.6 * (o.edge - abs(b)) / rate)));
                elseif abs(b - bPrev) < o.edge / 4
                    S = min(o.maxStep, 2 * S);                                % hardly changes: bigger steps
                end
                bPrev = b;
            end
        end

        function [edges, okE, mid, target, why] = analyse()
            % pass 2's lines (and the line where it started): edges, middle,
            % and the balance at the middle
            edges = [NaN NaN]; okE = [false false]; mid = NaN; target = NaN; why = '';
            k2 = find(rec.kind == 2);
            if isempty(k2), why = 'no pass 2'; return; end
            idx = k2;
            if k2(1) > 1, idx = [k2(1) - 1; k2]; end
            n = rec.cnt(idx) - cnt0; b = rec.b(idx);
            g = isfinite(b); n = n(g); b = b(g);
            if numel(n) < 3, why = 'too few lines'; return; end
            s1 = sign(b(1)); if s1 == 0, s1 = 1; end
            i = find(abs(b) < o.edge, 1);
            if isempty(i)
                why = 'the balance never came inside the edges';
            else
                if i == 1, edges(1) = n(1); else, edges(1) = cross(n(i - 1), n(i), b(i - 1), b(i), s1 * o.edge); okE(1) = true; end
                j = find((1:numel(b))' > i & sign(b) == -s1 & abs(b) >= o.edge, 1);
                if isempty(j), edges(2) = n(end); else, edges(2) = cross(n(j - 1), n(j), b(j - 1), b(j), -s1 * o.edge); okE(2) = true; end
            end
            zc = find(sign(b(1:end-1)) ~= sign(b(2:end)) & b(1:end-1) ~= 0, 1);
            if all(okE)
                mid = mean(edges);
                target = interp1(n, b, mid, 'linear');
                why = 'the middle between the two edges';
            elseif ~isempty(zc)
                mid = cross(n(zc), n(zc + 1), b(zc), b(zc + 1), 0);
                target = 0;
                why = sprintf('%s; the balance crossed 0 - steered to 0', edgeWords(okE));
            else
                bAll = rec.b(isfinite(rec.b));
                [~, im] = min(abs(bAll));
                if abs(P.bStart) - abs(bAll(im)) > o.tolB
                    target = bAll(im);
                    why = 'no edge and no 0 crossing - steered to the most balanced line seen';
                else
                    target = NaN;
                    why = 'the balance hardly changes with this mirror - back to the start counter (open loop)';
                end
            end
        end

        function goTarget(target)
            % steer to the balance target. First move: from the passes'
            % slopes near the target, 80% of the way (so it does not shoot
            % past); then from what the last move really did (secant), each
            % move at most 1.5x the last one.
            kLoc = NaN; lastN = 0;
            for it = 1:o.maxGuide
                userStop();
                if halted(), return; end
                bNow = lastB();
                err = target - bNow;
                if abs(err) <= o.tolB, break; end
                if ~isfinite(kLoc)
                    kM = slopeOf(2, target); kP = slopeOf(1, target);   % balance per step, - moves and + moves
                    kRef = kM; if ~isfinite(kRef), kRef = kP; end
                    if ~isfinite(kRef) || kRef == 0
                        say(6, {sprintf('%s %s: no clear link between steps and balance - staying here.', m.name, axName)});
                        break
                    end
                    dirn = sign(err / kRef);
                    kUse = ifelse(dirn > 0, kP, kM);
                    if ~isfinite(kUse) || sign(kUse) ~= sign(kRef) || abs(kUse) < abs(kRef) / 3 || abs(kUse) > 3 * abs(kRef)
                        kUse = kRef;
                    end
                    n = round(0.8 * err / kUse);
                else
                    n = round(err / kLoc);
                    n = sign(n) * min(abs(n), max(o.minStep, round(1.5 * abs(lastN))));
                end
                if n == 0, n = sign(err / ifelse(isfinite(kLoc), kLoc, kUse)) * o.minStep; end
                d = axisCounter() - cnt0;
                n = max(-o.maxTravel - d, min(o.maxTravel - d, n));
                if n == 0
                    say(6, {sprintf('%s %s: the target is beyond maxTravel - staying here.', m.name, axName)}); break
                end
                moveAxis(n);
                q = lineHere(3);
                lastN = n;
                if isfinite(q.balance) && abs(q.balance - bNow) > 0.005
                    kLoc = (q.balance - bNow) / n;                % what this move really did
                end
                say(6, {sprintf('%s %s to the target: moved %+d steps (now %+d from the plane''s start).', m.name, ...
                    axName, n, axisCounter() - cnt0), sprintf('Balance %+.3f, target %+.3f.', q.balance, target)});
                if halted() || q.lost, return; end
            end
        end

        function c = askMove()
            % before moving: show where the middle is and ask (go / back /
            % stay). 'go' without asking when o.ask is false.
            c = 'go';
            here = axisCounter() - cnt0;
            if isfinite(P.target) && isfinite(P.middle)
                q1 = sprintf(['Move %s %s to the middle? It is at about %+.0f steps from the plane''s start (balance %+.3f ' ...
                    'there); the mirror is now at %+d steps (balance %+.3f).'], m.name, axName, P.middle, P.target, here, lastB());
            elseif isfinite(P.target)
                q1 = sprintf('Move %s %s to balance %+.3f (%s)? The mirror is now at %+d steps (balance %+.3f).', ...
                    m.name, axName, P.target, P.targetWhy, here, lastB());
            else
                q1 = sprintf('No clear middle (%s). Move %s %s back to the start counter (%+d steps)?', P.targetWhy, ...
                    m.name, axName, -here);
            end
            if isfinite(P.target) && isfinite(P.bStart)
                q1 = sprintf('%s The plane started %.0f%% of the edge-to-edge range from the middle (settled below %.0f%%).', ...
                    q1, 100 * abs(P.bStart - P.target) / (2 * o.edge), 100 * o.doneFrac);
            end
            q2 = sprintf(['Go to the middle  /  Go, and don''t ask again  /  Back to the start (balance %+.3f, steered ' ...
                'by the lines)  /  Stay here (%+d steps)'], P.bStart, here);
            say(6, {q1, q2});
            fprintf('   QUESTION: %s\n   %s\n', q1, q2);
            if ~o.ask || autoGo
                if autoGo, fprintf('   (not asked: you chose "Go, and don''t ask again")\n'); end
                return
            end
            labels = {'Go to the middle', 'Go, don''t ask again', 'Back to the start', 'Stay here'};
            keys = {'go', 'goall', 'back', 'stay'};
            if ~isempty(o.answerFcn)
                c = lower(char(o.answerFcn(P, rec)));
            elseif ~isempty(view) && view.isOpen()
                k = view.ask('Waiting for you: go to the middle?', labels);
                if k == 0, userStop(); c = 'stay'; else, c = keys{k}; end
            else
                s = lower(strtrim(input('   go / all (go, don''t ask again) / back / stay? ', 's')));
                c = 'stay';
                if startsWith(s, 'g'), c = 'go'; elseif startsWith(s, 'a'), c = 'goall';
                elseif startsWith(s, 'b'), c = 'back'; end
            end
            if ~any(strcmp(c, keys)), c = 'stay'; end
            fprintf('   your answer: %s\n', c);
            if strcmp(c, 'goall'), autoGo = true; c = 'go'; end
        end

        function backByCounter()
            n = cnt0 - axisCounter();
            if n ~= 0, moveAxis(n); end
            q = lineHere(3);
            say(6, {sprintf('%s %s back to the start counter: moved %+d steps. Balance %+.3f (start %+.3f).', ...
                m.name, axName, n, q.balance, P.bStart)});
        end

        function k = slopeOf(passNo, target)
            % balance per counter step from the lines of one pass, near the
            % target balance (within one edge of it), where it is about straight
            k = NaN;
            sel = find(rec.kind == passNo & isfinite(rec.b));
            if passNo == 2
                k2 = find(rec.kind == 2, 1);
                if ~isempty(k2) && k2 > 1 && isfinite(rec.b(k2 - 1)), sel = [k2 - 1; sel]; end
            end
            if numel(sel) < 2, return; end
            c = sel(abs(rec.b(sel) - target) <= o.edge);
            if numel(c) >= 2 && max(rec.cnt(c)) > min(rec.cnt(c)), sel = c; end
            if max(rec.cnt(sel)) == min(rec.cnt(sel)), return; end
            pp = polyfit(rec.cnt(sel), rec.b(sel), 1);
            k = pp(1);
        end

        function finishPlane()
            P.cntEnd = axisCounter();
            P.bEnd = lastB();
            g = find(isfinite(rec.A), 1, 'last'); if ~isempty(g), P.Aend = rec.A(g); end
            P.nLines = numel(rec.cnt);
            P.done = isempty(abortWhy) && strcmp(P.choice, 'go') && isfinite(P.target) && isfinite(P.bEnd) && abs(P.bEnd - P.target) <= o.tolB;
            % settled: the start was already within doneFrac of the middle
            % (in balance: doneFrac x the edge-to-edge range 2 x edge), and it
            % went there; or the balance hardly changes with this mirror
            flat = ~isfinite(P.target) && contains(P.targetWhy, 'hardly changes');
            if isfinite(P.target) && isfinite(P.bStart), P.offFrac = abs(P.bStart - P.target) / (2 * o.edge); end
            P.settled = isempty(abortWhy) && ((P.done && P.offFrac <= o.doneFrac) || flat);
            stx = P.targetWhy;
            if ~isempty(P.why), stx = strtrim([stx '; ' P.why]); end
            if ~isempty(P.choice), stx = strtrim([stx '; your choice: ' P.choice]); end
            P.resultLine = sprintf(['pass %d, %s cycle %d, plane %s (z %.2f, %s %s): balance %+.3f -> %+.3f (target %+.3f); ' ...
                'started %.0f%% from the middle%s; edges %s steps (%s), middle %+.0f; counter %d -> %d; %d lines%s'], ...
                iPass, axName, cyc, planeName{plane}, z, m.name, axName, P.bStart, P.bEnd, P.target, 100 * P.offFrac, ...
                ifelse(P.settled, sprintf(' (within %.0f%%: settled)', 100 * o.doneFrac), ''), mat2str(round(P.edges)), ...
                edgeWords(P.edgesOk), P.middle, P.cntStart, P.cntEnd, P.nLines, ifelse(isempty(stx), '', ['; ' stx]));
            fprintf('   %s\n', P.resultLine);
            say(7, {P.resultLine});
            if ~isempty(runDir)
                try, view.snapshot(fullfile(runDir, sprintf('plane%d.png', kPlane))); catch, end
                try, saveLines(rec, cnt0, fullfile(runDir, sprintf('plane%d_lines.png', kPlane)), ...
                        sprintf('plane %s (z = %.2f um), %s %s: every line, folded at the bead''s centre', ...
                        planeName{plane}, z, m.name, axName), sides); catch, end
                save(fullfile(runDir, sprintf('plane%d.mat', kPlane)), 'P', 'rec', 'xyStart', 'xyEnd', '-v7');
            end
        end
    end

    % =================================================================
    function X = xyFind(c, label)
        % one xy scan at plane z around c: the middle and the circle. A
        % scan with lost lines is scanned again (scanRetries); when the
        % middle is far from the window's centre the scan is repeated once
        % centred on it (to see the whole circle).
        X = []; tries = 0; recentred = false;
        while tries <= o.scanRetries
            userStop();
            if halted(), return; end
            [S, err] = rawScan('xy', c, z);
            [okS, nDone, nTot] = scanComplete(S.img);
            if ~okS
                tries = tries + 1;
                logScan('xy', 0, 'not used', S, [], sprintf('incomplete: %d of %d lines good%s', nDone, nTot, ...
                    ifelse(isempty(err), '', ['; scanner: ' err])));
                continue
            end
            X = findCircle(S.img, S.xv, S.yv, c, beadKind);
            X.c = snapC(X.c);
            logScan(label, 0, 'used', S, X, '');
            if X.lost
                abort(sprintf('%s in the xy scan at plane %s (z %.2f um) - mirrors left where they are', ...
                    noBeadWords(), planeName{plane}, z));
                X = []; return
            end
            if strcmp(beadKind, 'auto')
                % the first bead seen decides for the whole run
                beadKind = X.kind;
                kindMsg = sprintf(['The bead is %s (beadKind ''auto''): from now on every xy scan and line ' ...
                    'is measured that way.'], ifelse(strcmp(beadKind, 'bright'), ...
                    'a BRIGHT spot on a dark background', 'a DARK shadow on a bright surface'));
                fprintf('   %s\n', kindMsg);
                say(1, {kindMsg});
            end
            if norm(X.c - c) > 0.8 && ~recentred
                fprintf('      (the middle is %.2f um from the window''s centre: once more, centred on it)\n', norm(X.c - c));
                recentred = true; c = X.c;
                continue
            end
            return
        end
        abort(sprintf('xy scan incomplete %d times in a row - the lab scanner keeps losing lines; mirrors left where they are', ...
            o.scanRetries + 1));
        X = [];
    end

    function q = lineHere(passNo)
        % one line along the axis through the middle; checked, measured,
        % recorded, shown
        q = lostLine();
        for t = 1:(1 + o.scanRetries)
            userStop();
            if halted(), return; end
            c2 = [0 0]; c2(ai) = lineC; c2(oi) = fixedC;
            [S, err] = rawScan('line', c2, z);
            p = S.p;
            % only zeros or empty points make a line bad (the scanner losing
            % count); a bright point never does - a bright bead on a dark
            % background is far above the median (17 Dec 2026)
            bad = ~isfinite(p) | p <= 0;
            if any(bad)
                logScan('line', passNo, 'not used', S, [], sprintf('%d of %d points zero (scanner lost count%s)', ...
                    nnz(bad), numel(p), ifelse(isempty(err), '', ['; ' err])));
                continue
            end
            q = lineSymmetry(p, S.pos, struct('hint', lineC, 'searchR', 1, 'rFold', rFold, ...
                'kind', ifelse(strcmp(beadKind, 'bright'), 'bright', 'shadow')));
            gPrev = find(isfinite(rec.xc), 1, 'last');
            rec.cnt(end + 1, 1) = axisCounter(); rec.b(end + 1, 1) = q.balance; rec.A(end + 1, 1) = q.A;
            rec.xc(end + 1, 1) = q.xc; rec.depth(end + 1, 1) = q.depth; rec.bg(end + 1, 1) = q.bg;
            rec.kind(end + 1, 1) = passNo; rec.scanNo(end + 1, 1) = nScansAll + 1;
            rec.p{end + 1, 1} = p; rec.pos{end + 1, 1} = S.pos;
            % same bead: no jump between two lines, not too far from the xy
            % scan's middle; the line moves along itself with the shadow
            note = ''; stopNote = '';
            if ~q.lost
                jumpLim = o.maxJump + 0.001 * movedSince;    % (+1 nm per mirror step since the last line)
                if ~isempty(gPrev) && abs(q.xc - rec.xc(gPrev)) > jumpLim
                    stopNote = sprintf(['the %s jumped %+.2f um along the line since the last line (more than ' ...
                        '%.2f um after %d mirror steps: another bead?)'], bw(), q.xc - rec.xc(gPrev), jumpLim, movedSince);
                elseif abs(q.xc - lineC0) > o.maxShift
                    stopNote = sprintf(['the %s is %+.2f um from the xy scan''s middle along the line (more than ' ...
                        '%.1f um: drift or another bead)'], bw(), q.xc - lineC0, o.maxShift);
                elseif abs(q.xc - lineC) > o.followAt
                    note = sprintf('the line follows the %s: centre %s %.2f -> %.2f um', bw(), axName, lineC, snapC(q.xc));
                    lineC = snapC(q.xc);
                end
            end
            movedSince = 0;
            logScan('line', passNo, 'used', S, q, strtrim([note ' ' stopNote]));
            if ~isempty(view)
                view.showLine(S.pos, p, q, sprintf('line %d (%s): balance %+.3f (%s), %s at %s %.2f um', ...
                    numel(rec.cnt), passName(passNo), q.balance, balanceWords(q.balance), bw(), axName, q.xc));
                plotPoints();
            end
            if ~isempty(stopNote)
                abort(sprintf('%s - mirrors left where they are. Run again', stopNote));
            end
            return
        end
        abort(sprintf('line scan incomplete %d times in a row - the lab scanner keeps losing count; mirrors left where they are', ...
            1 + o.scanRetries));
    end

    function plotPoints()
        if isempty(view), return; end
        view.points(rec.cnt - cnt0, rec.b, rec.depth, rec.kind);
    end

    function [lx, ly] = lineXY()
        if ai == 1, lx = [lineC - H, lineC + H]; ly = [fixedC fixedC];
        else, lx = [fixedC fixedC]; ly = [lineC - H, lineC + H]; end
    end

    function b = lastB()
        g = find(isfinite(rec.b), 1, 'last');
        if isempty(g), b = NaN; else, b = rec.b(g); end
    end

    function s = balanceWords(b)
        if ~isfinite(b), s = ['no ' bw()];
        elseif abs(b) < 0.02, s = 'both halves alike';
        elseif b > 0, s = sprintf('%s half brighter', sides{1});
        else, s = sprintf('%s half brighter', sides{2}); end
    end

    function s = bw()
        % what the bead looks like, in words
        switch beadKind
            case 'bright', s = 'bright spot';
            case 'shadow', s = 'shadow';
            otherwise,     s = 'bead';
        end
    end

    function s = noBeadWords()
        switch beadKind
            case 'bright', s = 'no bright bead';
            case 'shadow', s = 'no bead shadow';
            otherwise,     s = 'no bead shadow or bright spot';
        end
    end

    function [S, msg] = rawScan(kind, c, zz)
        % one call of the scanner (or the test's scan function)
        msg = ''; lastwarn('');
        oo = struct('pixelTime', o.pixelTime, 'fastScan', o.fastScan, 'autoSave', o.autoSave);
        if strcmp(kind, 'xy')
            oo.window = [o.xyWindow o.xyWindow]; oo.points = [o.xyPoints o.xyPoints];
        else
            oo.window = [0 0]; oo.window(ai) = 2 * H;
            oo.points = [1 1]; oo.points(ai) = nPts;
        end
        t0 = tic;
        try
            if ~isempty(o.scanFcn), S = o.scanFcn(c, zz, oo); else, S = labScan(c, zz, oo); end
        catch e
            msg = e.message;
            hw = oo.window / 2;
            S = struct('img', zeros(oo.points(2), oo.points(1)), 'xv', c(1) + linspace(-hw(1), hw(1), oo.points(1)), ...
                'yv', c(2) + linspace(-hw(2), hw(2), oo.points(2)), 'z', zz);
        end
        S.img = double(S.img(:, :, 1));
        S.kind = kind; S.z = zz; S.duration = toc(t0);
        if strcmp(kind, 'line')
            S.p = S.img(:)';
            if ai == 1, S.pos = double(S.xv(:)'); else, S.pos = double(S.yv(:)'); end
            if numel(S.p) ~= numel(S.pos) || numel(S.p) ~= nPts
                S.p = zeros(1, nPts); S.pos = lineC + linspace(-H, H, nPts);
            end
        end
        if isempty(msg), msg = lastwarn; end
    end

    function S = labScan(c, zz, oo)
        % an xy scan, or a line along x or y, at height zz around c
        sp = StageScanParams();
        hw = oo.window / 2;
        sp.from = [c(1) - hw(1), c(2) - hw(2), zz];
        sp.to = [c(1) + hw(1), c(2) + hw(2), zz];
        sp.numPoints = [oo.points(1) oo.points(2) 1];
        sp.fixedPos = [c(1) c(2) zz];
        sp.isFixed = [oo.points(1) == 1, oo.points(2) == 1, true];
        sp.pixelTime = oo.pixelTime;
        sp.continuous = false;
        sp.fastScan = oo.fastScan;
        sp.autoSave = oo.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        if all(~sp.isFixed(1:2))
            if isempty(img) || ~isnumeric(img) || ~isequal(size(img(:, :, 1)), [oo.points(2) oo.points(1)])
                img = zeros(oo.points(2), oo.points(1));
            end
            S = struct('img', double(img(:, :, 1)), 'xv', sp.getFirstScanAxisVector(), ...
                'yv', sp.getSecondScanAxisVector(), 'z', zz);
        else
            v = sp.getFirstScanAxisVector();
            n = numel(v);
            if isempty(img) || ~isnumeric(img) || numel(img(:, 1)) ~= n, img = zeros(n, 1); end
            img = double(img(:, 1));
            if sp.isFixed(2)        % a line along x
                S = struct('img', img', 'xv', v, 'yv', c(2), 'z', zz);
            else                    % a line along y
                S = struct('img', img, 'xv', c(1), 'yv', v, 'z', zz);
            end
        end
    end

    function logScan(kind, passNo, status, S, q, note)
        nScansAll = nScansAll + 1;
        cnt = axisCounter();
        xv = S.xv; yv = S.yv;
        cx = NaN; cy = NaN; bal = NaN; asym = NaN; dep = NaN; bgv = NaN; nz = NaN;
        if ~isempty(q)
            if isfield(q, 'balance')            % a line
                bal = q.balance; asym = q.A; dep = q.depth; bgv = q.bg; nz = q.noise;
                if ai == 1, cx = q.xc; cy = fixedC; else, cx = fixedC; cy = q.xc; end
            else                                % an xy scan
                cx = q.c(1); cy = q.c(2); dep = q.depth; bgv = q.bg; nz = q.noise;
            end
        end
        if strcmp(kind, 'line'), pn = passName(passNo); else, pn = kind; end
        line = sprintf(['   scan %3d  %s  plane %s %-8s %-8s | %s %s %d (%+d) | z %.3f | x %.2f..%.2f (%d) y %.2f..%.2f (%d) ' ...
            '| %.1f s | %s: centre (%.3f, %.3f) balance %+.3f depth %.0f%s'], nScansAll, datestr(now, 'HH:MM:SS'), ...
            planeName{plane}, pn, status, m.name, axName, cnt, cnt - cnt0, S.z, min(xv), max(xv), numel(xv), ...
            min(yv), max(yv), numel(yv), S.duration, kind, cx, cy, bal, dep, ifelse(isempty(note), '', ['  ' note]));
        fprintf('%s\n', line);
        scanLog{end + 1} = line;
        if isempty(csvFile), return; end
        fid = fopen(csvFile, 'a');
        if fid < 0, return; end
        fprintf(fid, '%d,%s,%d,%s,%s,%s,%s,%s,%d,%d,%.4f,%.4f,%.4f,%d,%.4f,%.4f,%d,%g,%d,%.2f,%.4f,%.4f,%.4f,%.4f,%.1f,%.1f,%.2f,"%s"\n', ...
            nScansAll, datestr(now, 'HH:MM:SS'), cyc, planeName{plane}, kind, pn, status, m.name, cnt, cnt - cnt0, ...
            S.z, min(xv), max(xv), numel(xv), min(yv), max(yv), numel(yv), 1000 * o.pixelTime, o.fastScan, ...
            S.duration, cx, cy, bal, asym, dep, bgv, nz, strrep(note, '"', ''''));
        fclose(fid);
    end

    function abort(why)
        if isempty(abortWhy), abortWhy = why; end
        userKind = 'abort';
        fprintf('   STOPPING: %s\n', why);
        if ~isempty(view), view.setStatus(['STOPPED: ' why]); end
    end

    function moveAxis(n)
        d = [0 0]; d(ai) = n;
        m.moveBy(d);
        movedSince = movedSince + abs(n);
        if o.settle_s > 0, pause(o.settle_s); end
    end

    function c = axisCounter()
        pp = m.getPosition();
        c = pp(ai);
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
        nm = {'step 1/7: one xy scan - the middle and the circle', 'step 2/7: the first line', ...
            'step 3/7: pass 1, + to the edge', 'step 4/7: pass 2, - across to the other edge', ...
            'step 5/7: the middle between the edges', 'step 6/7: to the middle (steered by the lines)', ...
            'step 7/7: result'};
        if ischar(stage)
            hdr = 'DONE';
        else
            hdr = sprintf('PASS %d  |  %s AXIS, CYCLE %d of up to %d  |  PLANE %s (z = %.2f um)  |  %s %s  |  %s', ...
                iPass, upper(axName), cyc, o.maxCycles, planeName{plane}, z, m.name, axName, nm{min(stage, 7)});
        end
        if ~isempty(view), view.explain([{hdr}; body(:)]); end
    end

    function setAxis(a)
        % the axis that is aligned now: the mirrors' axis and the line's
        % direction (the line's other coordinate stays at the middle)
        axName = a;
        ai = find(axNames == a);
        oi = 3 - ai;
        if ai == 1, sides = {'left', 'right'}; else, sides = {'lower', 'upper'}; end
        if ~isempty(view), view.setAxis(a); end
    end

    function txt = summaryText()
        lines = arrayfun(@(PP) ['  ' PP.resultLine], planes, 'UniformOutput', false);
        axl = cellfun(@(s) ['  ' s], axisLog, 'UniformOutput', false);
        txt = sprintf(['\n==== STED alignment on a bead, line scans  %s ====\n%s\n%s\nfirst xy scan centred at x %.3f, y %.3f um\n%s\n%s\n' ...
            '%d scans (every scan: scans.csv)\ncounters: sted1 %s -> %s, sted2 %s -> %s\nstopped: %s\n'], ...
            datestr(now, 'yyyy-mm-dd HH:MM:SS'), planesWords(o), settingsLine, snapC(double(o.centre(1))), snapC(double(o.centre(2))), ...
            strjoin(lines, newline), strjoin(axl, newline), nScansAll, mat2str(start.sted1), ...
            mat2str(PiezoMirrors.get('sted1').getPosition()), mat2str(start.sted2), ...
            mat2str(PiezoMirrors.get('sted2').getPosition()), stopReasonNow());
    end

    function s = stopReasonNow()
        if exist('stopReason', 'var') == 1, s = stopReason; else, s = '(running)'; end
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
function X = findCircle(img, xv, yv, hint, kind)
% the middle of the bead's shadow in an xy scan and its circle (the radius
% where the shadow is half as deep as in the middle). kind (17 Dec 2026):
% 'shadow' (a dark shadow on a bright surface, the sample of 2 Dec),
% 'bright' (a bright spot on a dark background: the middle of the light and
% the radius where it is half as bright), or 'auto' (default: the stronger
% of the two near hint). X.kind says which one was used.
if nargin < 5 || isempty(kind), kind = 'auto'; end
img = double(img); xv = double(xv(:)'); yv = double(yv(:)');
[Xg, Yg] = meshgrid(xv, yv);
b = 2;
border = [reshape(img(1:b, :), [], 1); reshape(img(end-b+1:end, :), [], 1); ...
    reshape(img(:, 1:b), [], 1); reshape(img(:, end-b+1:end), [], 1)];
bg = median(border);
noise = max(1.4826 * median(abs(border - bg)), eps);
inner = false(size(img)); inner(b + 1:end - b, b + 1:end - b) = true;
w = inner & hypot(Xg - hint(1), Yg - hint(2)) <= 1.5;
if ~any(w(:)), w = inner; end
Dm = median3(img) - bg;          % (a 3 x 3 median: one hot pixel is not a bead)
if strcmpi(kind, 'auto')
    if max(Dm(w)) > max(-Dm(w)), kind = 'bright'; else, kind = 'shadow'; end
end
if strcmpi(kind, 'bright')
    D = img - bg;                                % spot height
    Ds = Dm;
else
    D = bg - img;                                % shadow depth
    Ds = conv2(D, ones(3) / 9, 'same');
end
t = Ds; t(~w) = -inf;
[dmax, k] = max(t(:));
X = struct('c', [NaN NaN], 'r', NaN, 'depth', dmax, 'bg', bg, 'noise', noise, 'lost', true, ...
    'img', img, 'xv', xv, 'yv', yv, 'kind', lower(kind));
if ~(dmax >= 8 * noise), return; end
c = [Xg(k) Yg(k)];
Dp = D; Dp(Dp < 2 * noise) = 0;
if strcmpi(kind, 'bright'), Dp(Dp < 0.7 * dmax) = 0; end   % the spot's core: a one-sided tail does not pull the middle
for it = 1:3
    s = hypot(Xg - c(1), Yg - c(2)) <= 0.9;
    if sum(Dp(s)) <= 0, break; end
    c = [sum(Xg(s) .* Dp(s)) sum(Yg(s) .* Dp(s))] / sum(Dp(s));
end
r = hypot(Xg - c(1), Yg - c(2));
D0 = mean(D(r <= 0.2));
if ~isfinite(D0), D0 = dmax; end
edges = 0:0.1:max(r(:));
rm = NaN(1, numel(edges) - 1);
for e = 1:numel(edges) - 1
    s = r >= edges(e) & r < edges(e + 1);
    if any(s(:)), rm(e) = mean(D(s)); end
end
rc = edges(1:end-1) + 0.05;
i = find(rm < D0 / 2, 1);
rHalf = NaN;
if ~isempty(i) && i > 1 && isfinite(rm(i - 1))
    rHalf = rc(i - 1) + (D0 / 2 - rm(i - 1)) / (rm(i) - rm(i - 1)) * (rc(i) - rc(i - 1));
elseif ~isempty(i)
    rHalf = rc(i);
end
X.c = c; X.r = rHalf; X.depth = D0; X.lost = false;
if ~isfinite(X.r), X.r = 0.6; end
end

function M = median3(img)
% 3 x 3 median of an image (edges repeated), without the Image Processing Toolbox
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

function [ok, nDone, nTotal] = scanComplete(img)
% an xy scan is complete when no line has an empty or zero pixel (the lab
% scanner gives up or loses count part way). A bright pixel never makes a
% line bad: the 20 x median "absurd" check threw out the bright bead's
% rows on a dark background (17 Dec 2026) and was removed.
img = double(img(:, :, 1));
badPix = ~isfinite(img) | img <= 0;
if size(img, 1) <= size(img, 2), bad = any(badPix, 2); else, bad = any(badPix, 1)'; end
nTotal = numel(bad); nDone = nnz(~bad); ok = ~any(bad);
end

function saveLines(rec, cnt0, file, ttl, sides)
% every line of a plane, folded at the shadow's centre (one tile per line)
n = numel(rec.p);
if n == 0, return; end
nc = min(n, 6);
f = figure('Visible', 'off', 'Color', 'w', 'Position', [0 0 1600 max(400, 260 * ceil(n / nc))]);
cleanup = onCleanup(@() close(f));
t = tiledlayout(f, ceil(n / nc), nc, 'TileSpacing', 'compact', 'Padding', 'compact');
title(t, ttl, 'Interpreter', 'none');
for k = 1:n
    ax = nexttile(t); hold(ax, 'on');
    pos = rec.pos{k}; p = rec.p{k};
    plot(ax, pos, p, '-', 'Color', [0.2 0.45 0.8], 'LineWidth', 1.2);
    if isfinite(rec.xc(k))
        plot(ax, 2 * rec.xc(k) - pos, p, '--', 'Color', [0.85 0.33 0.1], 'LineWidth', 1);
        xline(ax, rec.xc(k), ':', 'Color', [0.4 0.4 0.4]);
    end
    xlim(ax, [min(pos) max(pos)]);
    title(ax, sprintf('scan %d, %s, %+d steps: b %+.3f', rec.scanNo(k), passName(rec.kind(k)), rec.cnt(k) - cnt0, ...
        rec.b(k)), 'FontSize', 8, 'FontWeight', 'normal', 'Interpreter', 'none');
    set(ax, 'FontSize', 7);
end
annotation(f, 'textbox', [0 0 1 0.03], 'String', sprintf(['blue: the line; orange dashed: mirrored at the shadow''s ' ...
    'centre; b > 0 = the %s half brighter'], sides{1}), 'EdgeColor', 'none', 'FontSize', 9);
print(f, file, '-dpng', '-r80');
end

function e = cross(n1, n2, b1, b2, level)
% where the balance passes level between two lines (linear)
if b2 == b1, e = (n1 + n2) / 2; return; end
t = (level - b1) / (b2 - b1);
t = max(0, min(1, t));
e = n1 + t * (n2 - n1);
end

function s = edgeWords(okE)
if all(okE), s = 'both edges reached';
elseif ~any(okE), s = 'no edge reached';
elseif okE(1), s = 'the second edge not reached';
else, s = 'the first edge not reached'; end
end

function q = lostLine()
q = struct('xc', NaN, 'balance', NaN, 'A', NaN, 'depth', NaN, 'bg', NaN, 'noise', NaN, 'lost', true, ...
    'fold', zeros(3, 0), 'xMin', NaN);
end

function s = passName(pass)
nm = {'start', 'pass+', 'pass-', 'to-mid'};
s = nm{min(pass, 3) + 1};
end

function c = snapC(c)
c = round(c / 0.01) * 0.01;                 % scan centres on a 10 nm grid
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('zPlanes', [], 'axes', 'yx', 'axis', '', 'doneFrac', 0.05, 'maxCycles', 5, 'maxPasses', 3, ...
    'planeMirrors', {{'sted2', 'sted1'}}, 'centre', [], ...
    'xyWindow', 4.4, 'xyPoints', 23, 'lineHalf', [], 'lineStep', 0.05, 'pixelTime', 0.005, 'fastScan', false, ...
    'autoSave', [], 'step', 20, 'minStep', 5, 'maxStep', 80, 'maxTravel', 600, 'edge', 0.1, 'tolB', 0.004, ...
    'maxGuide', 8, 'maxLines', 40, 'dimFrac', 0.3, 'followAt', 0.3, 'maxJump', 0.4, 'maxShift', 1.2, 'scanRetries', 2, ...
    'xyAfter', false, 'ask', true, 'answerFcn', [], 'settle_s', 0.2, 'live', true, 'liveView', [], 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', 'beadKind', 'auto', 'scanFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignStedLine:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if isempty(o.zPlanes)
    % z0: where the last alignStedTilt run left the bead (and its centre)
    f = fullfile(o.outDir, 'stedTilt_last.mat');
    if isempty(o.outDir) || ~isfile(f)
        error('alignStedLine:opts', 'zPlanes = z0 (one plane) or [zA zB] (um); no %s to take z0 from.', f);
    end
    s = load(f);
    o.zPlanes = s.lastC(3);
    if isempty(o.centre), o.centre = s.lastC(1:2); end
    fprintf('z0 %.3f um and centre (%.3f, %.3f): where alignStedTilt last left the bead (%s)\n', s.lastC, s.lastTime);
end
if ~any(numel(o.zPlanes) == [1 2]), error('alignStedLine:opts', 'zPlanes = z0 (one plane) or [zA zB] (um).'); end
if numel(o.zPlanes) == 1 && ~isfield(opts, 'planeMirrors')
    o.planeMirrors = {'sted2'};          % one plane: the mirror alignStedTilt does not walk
end
if ~isempty(o.axis), o.axes = o.axis; end                % (the old option: one axis)
o.axes = lower(char(o.axes));
if isempty(o.axes) || ~all(ismember(o.axes, 'xy')) || numel(unique(o.axes)) ~= numel(o.axes)
    error('alignStedLine:opts', 'axes: ''yx'' (default), ''xy'', ''y'' or ''x''.');
end
if ischar(o.planeMirrors), o.planeMirrors = {o.planeMirrors}; end
if ~iscell(o.planeMirrors) || numel(o.planeMirrors) ~= numel(o.zPlanes) || ...
        ~all(ismember(lower(o.planeMirrors), {'sted1', 'sted2'}))
    error('alignStedLine:opts', 'planeMirrors = one STED mirror per plane (e.g. {''sted2''} for one plane).');
end
if ~any(strcmpi(o.beadKind, {'auto', 'shadow', 'bright'}))
    error('alignStedLine:opts', 'beadKind: ''auto'' (default), ''shadow'' or ''bright''.');
end
end

function s = planesWords(o)
if numel(o.zPlanes) == 1
    s = sprintf('ONE plane: z0 = %.3f um with %s', o.zPlanes(1), o.planeMirrors{1});
else
    s = sprintf('plane A z = %.3f um with %s, plane B z = %.3f um with %s', o.zPlanes(1), o.planeMirrors{1}, ...
        o.zPlanes(2), o.planeMirrors{2});
end
end
