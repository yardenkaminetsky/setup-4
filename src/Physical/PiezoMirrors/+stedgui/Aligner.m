classdef Aligner < handle
    % stedgui.Aligner - the camera alignment of a laser through the iris with
    % its two piezo mirrors. The STED alignment window (stedGui) runs it; it
    % reports everything to the window and never opens windows of its own.
    %
    % The method (the way it is done by hand):
    %   the FAR mirror (sted2 / green1, upstream: it moves the beam at the iris
    %   most) walks one axis to where the spot is edgeDrop dimmer than the
    %   best (the first edge), then across to the same point on the other
    %   side; the brightness against the spot's position is fitted
    %   (stedgui.fitEdges) and the middle between the edges is where the far
    %   mirror goes (camera-guided); darker there than at the start = back.
    %   Then the NEAR mirror (sted1 / green2) puts the spot back on the target.
    %
    % Routines (run(name)):
    %   'align'       rounds of x and y in turn until the middle is within
    %                 doneFrac of the scan width (or donePx camera px) from
    %                 where the round started; an axis within it rests while
    %                 the other goes on, and is looked at once more at the end.
    %                 Overshoot (o.overshoot): when the middle drifts the same
    %                 way round after round, the far mirror goes past it by
    %                 what the drift says is still to come
    %   'axis'        one axis, again while a round makes the spot brighter
    %   'check'       one round per axis, but back to where it was: nothing changes
    %   'steps'       per axis: a check round says which side is brighter, then the
    %                 far mirror moves `step` steps that way, the near mirror
    %                 re-centres, again while each move gains at least stepGain
    %   'greenOnRed'  the red spot's position is the target; then 'align' with the
    %                 green mirrors; then red and green again: how far apart
    %   'centre'      the near mirror puts the spot on the target
    %
    % Scan 'continuous': the far mirror sweeps in one move per pass (every
    % picture recorded), and the near mirror centres in one move per axis
    % past the target (stopped when the spot crosses it), back by the
    % overshoot, then the small camera-guided moves.
    %
    % Walk (o.walk, align rounds): when an axis closes in too slowly (the far
    % mirror goes the same way round after round and the near mirror undoes
    % it), the far and near mirror of that axis move together, in turns,
    % towards more light, until it stops getting brighter; then back to the
    % brightest point and on with the rounds (walkWanted, walkAxis).
    %
    % The window (ui) must have: say, stage, logLine, roundStart, sweepPoints,
    % sweepFit, landed, roundEnd, stepDone, stopKind, ask, greenFix,
    % greenFixPoll, setTarget, snapshot, finished, showSteps, walkStart,
    % walkPoints, walkEnd. Every camera frame reaches it through the camera's
    % onSpot hook, which the window sets.

    properties (SetAccess = private)
        o                       % settings (stedgui.defaults + changes)
        cam                     % ThorlabsCamera
        ui                      % the window
        far                     % PiezoMirror that walks
        near                    % PiezoMirror that re-centres
        target                  % [x y] camera px where the near mirror puts the spot
        runDir = ''             % where this run is saved ('' = not saved)
        res = struct()          % the result of the last run
    end

    properties (Access = private)
        lasersObj = []          % stedLasers (or a test stand-in), once reached
        lasersWas = []          % how the lasers were when first reached
        stopNow = ''            % '' | 'now' | 'finish' (latched)
        fatal = ''              % a reason to stop everything
        models = struct()       % camera-guided moves: what each mirror axis does on the camera
        uKnown = struct('x', [], 'y', [])   % per axis: the line the spot moves on (from an earlier round)
        fullRaw                 % camera full scale (raw counts)
        sc                      % analysis pixel = sc x sc camera pixels (2 on a colour camera)
        lastC = [NaN NaN]       % the latest spot position seen
        rec                     % the current round's recording
        cRef                    % the spot where the round started
        cnt0                    % the far mirror's counter (this axis) where the round started
        best                    % the best brightness of the round
        ax = 'x'; axi = 1       % the axis of the current round
        u = [NaN NaN]           % the line the spot moves on in this round
        startPt = [NaN NaN]     % the round's start: [brightness, ring evenness]
        T0                      % run clock
        summaryLines = {}
        satAccept = false       % the spot saturates at the shortest exposure: saturated pictures count (compressed)
        satWarn = ''             % that, said once at the end of the run
        stepNo = [0 0]          % align rounds: [step, steps in the round] (for the headings)
        chips = []              % the status bar's step chips (stedgui.Window.showSteps), [] = none
        walkedAt = struct('x', -Inf, 'y', -Inf)   % the round after which each axis last walked
        drift = struct('x', [], 'y', [])          % per axis, the last round: its middle (m) and where the far went (g), px
    end

    methods
        function obj = Aligner(cam, ui, o, target, lasers)
            obj.cam = cam;
            obj.ui = ui;
            obj.o = o;
            obj.target = double(target(:)');
            if nargin >= 5, obj.lasersObj = lasers; end
            obj.fullRaw = 2^cam.bitDepth - 1;
            obj.sc = 1 + double(cam.isColor);
            [fn, nn] = stedgui.Aligner.pairNames(o.pair);
            obj.far = PiezoMirrors.get(fn);
            obj.near = PiezoMirrors.get(nn);
        end

        function res = run(obj, routine)
            % Runs one routine; the lasers are put back as they were at the end.
            obj.T0 = tic;
            obj.stopNow = ''; obj.fatal = '';
            obj.satAccept = false; obj.satWarn = ''; obj.stepNo = [0 0];
            obj.chips = []; obj.walkedAt = struct('x', -Inf, 'y', -Inf); obj.drift = struct('x', [], 'y', []);
            obj.summaryLines = {};
            if obj.o.save && ~isempty(obj.o.outDir)
                obj.runDir = fullfile(obj.o.outDir, sprintf('stedGui_%s_%s_%s', routine, obj.o.pair, ...
                    datestr(now, 'yyyymmdd_HHMMSS')));
                mkdir(obj.runDir);
            else
                obj.runDir = '';
            end
            obj.note('%s (%s): %s walks, %s re-centres onto (%.1f, %.1f) px', upper(routine), obj.o.pair, ...
                obj.far.name, obj.near.name, obj.target);
            obj.note('start counters: %s %s, %s %s', obj.far.name, mat2str(obj.far.getPosition()), ...
                obj.near.name, mat2str(obj.near.getPosition()));
            putBack = onCleanup(@() obj.restoreLasers()); %#ok<NASGU>
            switch routine
                case 'align',      res = obj.alignRounds(obj.o.axes);
                case 'axis',       res = obj.alignRounds(obj.o.axes(1));
                case 'check',      res = obj.checkRounds();
                case 'steps',      res = obj.brightnessSteps();
                case 'greenOnRed', res = obj.greenOnRed();
                case 'centre',     res = obj.centreOnly();
                case 'record',     res = obj.recordTest();
                otherwise, error('stedgui:routine', 'Unknown routine "%s".', routine);
            end
            res.routine = routine;
            res.counters = struct('far', obj.far.getPosition(), 'near', obj.near.getPosition());
            res.runDir = obj.runDir;
            res.seconds = toc(obj.T0);
            obj.res = res;
            obj.writeSummary(res);
        end

        function requestStop(obj, kind)
            % 'now' or 'finish' (tests; the window answers stopKind itself)
            if ~strcmp(obj.stopNow, 'now'), obj.stopNow = kind; end
        end
    end

    % =====================================================================
    % routines
    % =====================================================================
    methods (Access = private)
        function res = alignRounds(obj, axList, inner)
            % inner = true: part of a bigger routine (green on red): no end report
            if nargin < 3, inner = false; end
            res = obj.emptyResult();
            if ~obj.prepare()
                res.stopReason = obj.fatal;
                if ~inner, res = obj.endRun(res, obj.fatal); end
                return
            end
            if obj.o.pair == "sted" && obj.o.greenFirst && numel(axList) > 1
                [ok, msg] = obj.greenCheck();
                res.green = msg;
                if ~ok, res = obj.endRun(res, ['not aligned: ' msg]); return; end
            end
            obj.chips = struct('round', NaN, 'maxRounds', obj.o.maxRounds, 'labels', ...
                {{sprintf('NEAR  %s  %s  centre first', obj.near.name, char(8594))}}, 'kinds', {{'near'}}, ...
                'current', 1, 'done', false);
            obj.pushChips();
            obj.centreFirst();
            % A round: the far mirror to the brightest point along x, then
            % along y (each from where the last left it); then the near mirror
            % puts the spot back on the camera centre. Aligned (the end) only
            % when in one round the brightest point was at the centre on
            % every axis - the far mirror then had (almost) nothing to do.
            % Walk ticked: after a round, an axis that closes in too slowly
            % walks (far and near together), then the rounds go on.
            % An axis whose brightest point is at the centre (within
            % "aligned below") rests while the others go on. When none is
            % left, every axis not looked at since the last round in which
            % some axis was off is checked again, in a round of its own (an
            % axis found off again goes back into the rounds). Aligned when
            % every axis was within the limit after the last round in which
            % one was not.
            stopReason = '';
            axTxt = strjoin(cellstr(axList(:))', ' and ');
            sweep = axList;                               % the axes of the next round
            lastDone = -Inf(1, numel(axList));            % the round in which each axis was last within the limit
            lastBad = 0;                                  % the last round in which a swept axis was not
            checking = false;
            for r = 1:obj.o.maxRounds
                obj.chipsRound(r, sweep, checking);
                anyMoved = false;
                doneNow = false(1, numel(sweep));
                for i = 1:numel(sweep)
                    obj.stepNo = [i, numel(sweep) + 1];
                    obj.chipAt(i);
                    R = obj.sweepRound(r, sweep(i), 'align', i == numel(sweep));
                    res.rounds = obj.addRound(res.rounds, R);
                    j = find(axList == sweep(i), 1);
                    doneNow(i) = R.done;
                    if R.done, lastDone(j) = r; else, lastBad = r; end
                    anyMoved = anyMoved || (~strcmp(R.answer, 'back') && ~R.wentBack);
                    if obj.stopping(), break; end
                end
                obj.stepNo = [0 0];
                if ~obj.stopping(), obj.chipAt(0); end
                if obj.stopping(), break; end
                if ~all(doneNow) && ~anyMoved
                    % the far mirror went back on every axis (nothing brighter
                    % found, or "back" chosen): another round would do the same
                    stopReason = sprintf(['round %d: on %s the far mirror found nowhere brighter to go (or "back" was ' ...
                        'chosen), so it stayed; not aligned'], r, strjoin(cellstr(sweep(:))', ' and '));
                    break
                end
                still = sweep(~doneNow);
                if isempty(still)
                    recheck = axList(lastDone <= lastBad);
                    if isempty(recheck)
                        res.aligned = true;
                        if all(lastDone == r)
                            stopReason = sprintf(['aligned: in round %d the brightest point was at the camera centre on %s ' ...
                                '(within %s)'], r, axTxt, obj.doneText());
                        else
                            when = arrayfun(@(k) sprintf('%s in round %d', axList(k), lastDone(k)), 1:numel(axList), ...
                                'UniformOutput', false);
                            stopReason = sprintf(['aligned: the brightest point was at the camera centre on %s (within %s; ' ...
                                '%s)'], axTxt, obj.doneText(), strjoin(when, ', '));
                        end
                        break
                    end
                    obj.note('---- %s at the centre; %s rested meanwhile: looked at once more ----', ...
                        strjoin(cellstr(sweep(:))', ' and '), strjoin(cellstr(recheck(:))', ' and '));
                    sweep = recheck; checking = true;
                else
                    if any(doneNow)
                        obj.note('---- %s at the centre (within %s): it rests while %s goes on ----', ...
                            strjoin(cellstr(sweep(doneNow))', ' and '), obj.doneText(), strjoin(cellstr(still(:))', ' and '));
                    end
                    sweep = still; checking = false;
                end
                if r == obj.o.maxRounds
                    stopReason = sprintf(['%d rounds done (the most allowed), not aligned yet: the brightest point ' ...
                        'is not at the centre on %s'], r, strjoin(cellstr(sweep(:))', ' and '));
                    break
                end
                % slow on an axis still in the rounds (Walk ticked): far and near walk together
                if obj.o.walk && ~checking
                    for i = 1:numel(sweep)
                        W = obj.walkWanted(res.rounds, sweep(i), r);
                        if isempty(W), continue; end
                        Wk = obj.walkAxis(sweep(i), W, r);
                        if isempty(res.walks), res.walks = Wk; else, res.walks(end + 1) = Wk; end
                        if obj.stopping(), break; end
                    end
                    if obj.stopping(), break; end
                end
            end
            if obj.o.pair == "sted" && obj.o.greenAfter && numel(axList) > 1 && ~obj.stopping() && ~isempty(res.rounds)
                res.overlap = obj.greenVsSted();
            end
            res.ok = isempty(obj.fatal) && ~strcmp(obj.stopNow, 'now') && ~isempty(res.rounds);
            res.stopReason = stopReason;
            extra = {};
            for k = 1:numel(res.walks)
                Wk = res.walks(k);
                extra{end + 1} = sprintf('Walk %s after round %d: %d moves, brightness %+.1f%% (%s).', Wk.axis, Wk.round, ...
                    Wk.moves, 100 * Wk.gain, Wk.endWhy); %#ok<AGROW>
            end
            if ~inner, res = obj.endRun(res, stopReason, extra); end
        end

        function res = checkRounds(obj)
            res = obj.emptyResult();
            if ~obj.prepare(), res = obj.endRun(res, obj.fatal); return; end
            axList = obj.o.axes;
            for r = 1:numel(axList)
                R = obj.sweepRound(r, axList(r), 'check');
                res.rounds = obj.addRound(res.rounds, R);
                if obj.stopping(), break; end
            end
            lines = {};
            ok = numel(res.rounds) == numel(axList) && ~obj.stopping();
            for k = 1:numel(res.rounds)
                R = res.rounds(k);
                if ~isfinite(R.offFrac)
                    lines{end + 1} = sprintf('%s %s: could not tell (no middle found: %s).', obj.far.name, R.axis, R.fitMsg); %#ok<AGROW>
                    ok = false;
                elseif R.done
                    lines{end + 1} = sprintf('%s %s: ALIGNED - the middle is %.1f px (about %+d steps) away: %.0f%% of the scan width (limit %s).', ...
                        obj.far.name, R.axis, abs(R.middle), R.offsetSteps, 100 * R.offFrac, obj.doneText()); %#ok<AGROW>
                else
                    lines{end + 1} = sprintf('%s %s: NOT YET - the middle is %.1f px (about %+d steps) away: %.0f%% of the scan width (limit %s).', ...
                        obj.far.name, R.axis, abs(R.middle), R.offsetSteps, 100 * R.offFrac, obj.doneText()); %#ok<AGROW>
                    ok = false;
                end
            end
            if ~obj.stopping()
                [c, q] = obj.cam.spot(obj.o.nAvg);
                dC = norm(c - obj.target);
                centred = obj.usable(c, q) && dC <= obj.o.checkCentre_px;
                lines{end + 1} = sprintf('Spot: %.1f px from the target (limit %.1f px)%s.', dC, obj.o.checkCentre_px, ...
                    ifelse(centred, '', ' - the near mirror should re-centre it'));
                ok = ok && centred;
                if ~isempty(res.rounds) && ~isempty(res.rounds(1).lightBefore)
                    Lend = obj.measureLight();
                    back = Lend.b / res.rounds(1).lightBefore.b;
                    lines{end + 1} = sprintf('Brightness after the check: %.1f%% of before (the mirror went back).', 100 * back);
                end
            end
            res.aligned = ok;
            if ok, res.verdict = 'ALIGNED'; else, res.verdict = 'NOT YET ALIGNED'; end
            if obj.stopping(), res.verdict = 'NOT FINISHED'; end
            res.lines = lines;
            res.ok = isempty(obj.fatal) && ~strcmp(obj.stopNow, 'now');
            res = obj.endRun(res, res.verdict, lines);
        end

        function res = brightnessSteps(obj)
            % per axis: the curve (a check round) says which side is brighter;
            % then `step` far-mirror steps that way, the near mirror re-centres,
            % the light is measured; again while a move gains at least stepGain
            % (a move that made it darker is undone); the curve again every
            % recheckEvery moves. Passes over the axes until one gains nothing.
            res = obj.emptyResult();
            if ~obj.prepare(), res = obj.endRun(res, obj.fatal); return; end
            obj.centreFirst();
            res.steps = zeros(0, 7);       % pass, axis (1/2), move, dir, light, gain, kept
            L = obj.measureLight();
            res.lightStart = L.b;
            stopReason = '';
            nMove = 0;
            for pass = 1:obj.o.maxPasses
                anyGain = false;
                for axr = obj.o.axes
                    [gained, why] = stepAxis(pass, axr);
                    anyGain = anyGain || gained;
                    obj.note('%s', why);
                    if obj.stopping(), break; end
                end
                if obj.stopping(), break; end
                if ~anyGain
                    stopReason = sprintf('pass %d: no axis gained %.3g%% in a move', pass, 100 * obj.o.stepGain);
                    break
                end
                if pass == obj.o.maxPasses, stopReason = sprintf('%d passes done (the most allowed)', pass); end
            end
            L = obj.measureLight();
            res.lightEnd = L.b;
            res.ok = isempty(obj.fatal) && ~strcmp(obj.stopNow, 'now');
            res = obj.endRun(res, stopReason, {sprintf('Brightness %.4g -> %.4g /ms (%+.2f%%).', ...
                res.lightStart, res.lightEnd, 100 * (res.lightEnd / res.lightStart - 1))});

            function [gained, why] = stepAxis(pass, axr)
                gained = false;
                ai = 1 + (axr == 'y');
                dirn = curve(pass, axr);
                if dirn == 0, why = sprintf('%s: the curve gave no direction', axr); return; end
                Lp = obj.measureLight(); prev = Lp.b;
                n = 0;
                while n < obj.o.maxStepsPerAxis
                    if obj.stopping(), why = 'stopped'; return; end
                    n = n + 1; nMove = nMove + 1;
                    d = [0 0]; d(ai) = dirn * obj.o.step;
                    obj.say(sprintf('BRIGHTNESS STEPS  |  pass %d  |  %s %s, move %d', pass, obj.far.name, axr, n), ...
                        {sprintf('%s moves %+d steps on %s (towards more light), then %s re-centres.', ...
                        obj.far.name, d(ai), axr, obj.near.name)});
                    obj.stage(sprintf('%s %s %+d', obj.far.name, axr, d(ai)));
                    obj.moveLive(obj.far, d);
                    obj.settle(obj.o.settle_s);
                    if obj.stopping(), why = 'stopped'; return; end
                    [cMoved, qMoved] = obj.cam.spot(obj.o.nAvg);
                    obj.recentre();
                    if obj.stopping(), why = 'stopped'; return; end
                    Lb = obj.measureLight(); b = Lb.b;
                    g = b / prev - 1;
                    kept = g >= 0;
                    res.steps(end + 1, :) = [pass ai n dirn b g kept];
                    obj.ui.landed(struct('kind', 'step', 'n', nMove, 'axis', axr, 'spot', cMoved, ...
                        'ok', qMoved.ok, 'target', obj.target, 'kept', kept, 'b', b, 'offFrac', NaN));
                    obj.ui.stepDone(struct('n', nMove, 'axis', axr, 'pass', pass, 'light', b, 'gain', g, ...
                        'kept', kept, 'lightStart', res.lightStart));
                    obj.note('pass %d %s %s move %d (%+d): light %.5g (%+.3f%%)', pass, obj.far.name, axr, n, d(ai), b, 100 * g);
                    if g < obj.o.stepGain
                        if ~kept
                            % back by the same ANGLE (json calibration: + and - steps
                            % differ), then the near mirror re-centres: both mirrors
                            % are then where they were before the move
                            back = [0 0];
                            back(ai) = obj.far.stepsForAngle(ai, -obj.far.angleForSteps(ai, d(ai)));
                            obj.say(sprintf('BRIGHTNESS STEPS  |  %s %s', obj.far.name, axr), ...
                                {sprintf('Darker (%+.3f%%): the move is undone (%+d steps: the same angle back).', 100 * g, back(ai))});
                            obj.moveLive(obj.far, back); obj.settle(obj.o.settle_s);
                            obj.recentre();
                        end
                        gained = n > 1;
                        why = sprintf('%s %s: move %d gained %+.3f%% (less than %.3g%%): done with this axis', ...
                            obj.far.name, axr, n, 100 * g, 100 * obj.o.stepGain);
                        return
                    end
                    gained = true;
                    prev = b;
                    if mod(n, obj.o.recheckEvery) == 0
                        newDir = curve(pass, axr);
                        if newDir == 0, why = sprintf('%s: the curve gave no direction', axr); return; end
                        dirn = newDir;
                        Lp = obj.measureLight(); prev = Lp.b;
                    end
                end
                why = sprintf('%s %s: %d moves done (the most per axis)', obj.far.name, axr, n);
            end

            function dirn = curve(pass, axr)
                R = obj.sweepRound(pass, axr, 'curve');
                res.rounds = obj.addRound(res.rounds, R);
                dirn = sign(R.offsetSteps);
                if ~isfinite(dirn), dirn = 0; end
                obj.note('curve %s: the brighter side is %+d (middle %+g steps away)', axr, dirn, R.offsetSteps);
            end
        end

        function res = greenOnRed(obj)
            % the red spot's centre = the target; then the alignment with the
            % green mirrors onto it; then red and green again
            res = obj.emptyResult();
            if ~obj.reachLasers()
                res = obj.endRun(res, obj.fatal); return
            end
            if obj.o.checkRed
                R = obj.lookLaser('red');
                res.red = R;
                if ~R.ok, res = obj.endRun(res, ['red: ' R.msg]); return; end
                obj.target = R.spot;
                obj.ui.setTarget(R.spot);
            else
                R = struct('ok', true, 'spot', obj.target, 'msg', 'not looked at');
                res.red = R;
            end
            G = obj.lookLaser('green');
            res.green = G;
            if ~G.ok, res = obj.endRun(res, ['green: ' G.msg]); return; end
            d0 = G.spot - R.spot;
            obj.note('red at (%.1f, %.1f) px, green at (%.1f, %.1f) px: %.1f px apart', R.spot, G.spot, norm(d0));
            if obj.stopping(), res = obj.endRun(res, 'stopped'); return; end
            % green on, STED off: the alignment (no green check: this IS the green)
            r1 = obj.alignRounds('xy', true);
            res.rounds = r1.rounds;
            if obj.stopping(), res = obj.endRun(res, r1.stopReason); return; end
            if obj.o.checkRed, R2 = obj.lookLaser('red'); else, R2 = R; end
            G2 = obj.lookLaser('green');
            res.redAfter = R2; res.greenAfter = G2;
            if R2.ok && G2.ok
                d1 = G2.spot - R2.spot;
                res.dist_px = norm(d1);
                res.ok = res.dist_px <= max(1, 2 * obj.o.centreTol_px) || ...
                    (~isempty(obj.o.donePx) && res.dist_px <= obj.o.donePx);
                msg = sprintf('green is %.1f px from red (x %+.1f, y %+.1f); it was %.1f px; the red spot moved %.1f px meanwhile', ...
                    res.dist_px, d1, norm(d0), norm(R2.spot - R.spot));
            else
                msg = sprintf('aligned, but the last look failed: %s', ifelse(R2.ok, ['green: ' G2.msg], ['red: ' R2.msg]));
            end
            res = obj.endRun(res, msg);
        end

        function res = centreOnly(obj)
            res = obj.emptyResult();
            if ~obj.prepare(), res = obj.endRun(res, obj.fatal); return; end
            r = obj.recentre();
            res.ok = r.ok;
            res = obj.endRun(res, sprintf('%s: the spot is %.2f px from the target', obj.near.name, r.finalDist));
        end

        function res = recordTest(obj)
            % The recording test, per axis: the far mirror moves testSteps
            % out and back in one move each while every camera picture is
            % recorded; then it goes back (camera-guided) to where the spot
            % was. Says how many pictures per step a continuous scan gets.
            res = obj.emptyResult();
            if ~obj.prepare(), res = obj.endRun(res, obj.fatal); return; end
            lines = {};
            for i = 1:numel(obj.o.axes)
                if obj.stopping(), break; end
                R = obj.recordRound(i, obj.o.axes(i));
                res.rounds = obj.addRound(res.rounds, R);
                if ~isempty(R.record), lines = [lines, R.record.lines]; end %#ok<AGROW>
            end
            res.ok = isempty(obj.fatal) && ~strcmp(obj.stopNow, 'now') && ~isempty(res.rounds);
            res.lines = lines;
            res = obj.endRun(res, 'recording test done', lines);
        end

        function R = recordRound(obj, r, axr)
            R = obj.emptyRound();
            R.round = r; R.axis = axr; R.mode = 'record'; R.scan = 'continuous';
            obj.ax = axr; obj.axi = 1 + (axr == 'y');
            hdr = sprintf('RECORDING TEST  |  %s %s', obj.far.name, axr);
            obj.ui.roundStart(struct('kind', 'record', 'round', r, 'axis', axr, 'far', obj.far.name, ...
                'near', obj.near.name, 'edgePct', NaN, 'maxRounds', numel(obj.o.axes)));
            obj.note('---- recording test: %s %s, %d steps out and back ----', obj.far.name, axr, obj.o.testSteps);
            obj.say([hdr '  |  brightness at the start'], {'Measuring the brightness where the mirrors are now.'});
            R.lightBefore = obj.measureLight();
            obj.rec = stedgui.Aligner.newRec();
            obj.u = [NaN NaN];
            obj.cRef = R.lightBefore.c; obj.lastC = obj.cRef;
            obj.cnt0 = obj.counter();
            obj.best = R.lightBefore.b;
            obj.startPt = [R.lightBefore.b R.lightBefore.ring];
            E1 = obj.sweepToEdge(obj.o.firstDir, 1, hdr, obj.o.testSteps);
            R.why = {E1.why};
            E2 = [];
            if ~obj.stopping('now') && isempty(obj.fatal) && obj.counter() ~= obj.cnt0
                E2 = obj.sweepToEdge(-obj.o.firstDir, 2, hdr, abs(obj.counter() - obj.cnt0));
                R.why{2} = E2.why;
            end
            R.nFrames = numel(obj.rec.t);
            R.lightAfter = R.lightBefore;
            if R.nFrames >= 3, obj.finishRec(); end
            R.record = obj.recordStats(E1, E2);
            obj.ui.recorded(R.record);
            obj.say([hdr '  |  result'], [R.record.lines, R.record.details]);
            obj.note('%s', strjoin([R.record.lines, R.record.details], ' '));
            % back to where the spot was (the counter came back; the spot may not have exactly)
            if ~obj.stopping('now') && isempty(obj.fatal) && R.nFrames >= 3
                obj.goAlong(0, 'back to where it started');
                R.lightAfter = obj.measureLight();
            end
            obj.ui.roundEnd(R);
            obj.saveRound(R);
        end

        function S = recordStats(obj, E1, E2)
            % per pass: pictures recorded / taken, steps per s, steps and px
            % per picture; a verdict for the continuous scan
            r = obj.rec;
            S = struct('axis', obj.ax, 'far', obj.far.name, 'pass', [], 't', r.t, 'cnt', r.cnt - obj.cnt0, ...
                'passOf', r.pass, 'dxy', [r.cx r.cy] - obj.cRef, 'ok', r.ok, 'lines', {{}}, 'stepsPerPicture', NaN);
            Es = {E1};
            if ~isempty(E2), Es{2} = E2; end
            good = r.ok & ~r.sat;
            spp = NaN(1, numel(Es));
            for p = 1:numel(Es)
                E = Es{p};
                P = struct('steps', E.moved, 'tMove', E.tMove, 'stepsPerS', abs(E.moved) / max(E.tMove, eps), ...
                    'recorded', E.frames, 'whileMoving', E.framesMoving, 'taken', E.camFrames, ...
                    'lost', max(E.camFrames - E.frames - E.stale, 0), 'stale', E.stale, ...
                    'picturesPerS', E.framesMoving / max(E.tMove, eps), 'stepsPerPicture', NaN, ...
                    'pxPerStep', NaN, 'pxPerPicture', NaN, 'bRange', [NaN NaN], 'why', E.why);
                P.stepsPerPicture = abs(E.moved) / max(E.framesMoving, 1);
                kk = E.k(good(E.k));
                if numel(kk) >= 3 && isfield(r, 's') && numel(r.s) >= max(kk)
                    travel = max(r.s(kk)) - min(r.s(kk));
                    P.pxPerStep = travel / max(abs(E.moved), 1);
                    P.pxPerPicture = P.pxPerStep * P.stepsPerPicture;
                    P.bRange = 100 * [min(r.b(kk)) max(r.b(kk))] / max(obj.startPt(1), eps);
                end
                spp(p) = P.stepsPerPicture;
                S.pass = [S.pass P];
            end
            S.stepsPerPicture = max(spp);
            S.details = {};
            for p = 1:numel(S.pass)
                P = S.pass(p);
                S.details{end + 1} = sprintf(['%s %s pass %d: %+d steps in %.2f s (%.0f steps/s); %d pictures ' ...
                    'while moving (%.1f /s), %d recorded of %d taken%s: %.1f steps and %.2f px per picture.'], ...
                    obj.far.name, obj.ax, p, P.steps, P.tMove, P.stepsPerS, P.whileMoving, P.picturesPerS, ...
                    P.recorded, P.taken, ifelse(P.lost > 0, sprintf(' (%d lost)', P.lost), ''), ...
                    P.stepsPerPicture, P.pxPerPicture);
            end
            % one line: the numbers, then what they mean for the continuous scan
            m = obj.o.edgeMinStep;
            spp = S.stepsPerPicture;
            if ~isfinite(spp)
                S.lines = {sprintf('%s %s: no pictures recorded while the mirror moved.', obj.far.name, obj.ax)};
                return
            end
            px = max([S.pass.pxPerPicture]);
            lostAll = sum([S.pass.lost]); takenAll = sum([S.pass.taken]);
            nums = sprintf('%s %s: %.0f steps%s between pictures (%.0f pictures/s at %.0f steps/s, %s)', ...
                obj.far.name, obj.ax, spp, ifelse(isfinite(px), sprintf(' (%.1f px)', px), ''), ...
                mean([S.pass.picturesPerS]), mean([S.pass.stepsPerS]), ...
                ifelse(lostAll == 0, 'none lost', sprintf('%d of %d lost', lostAll, takenAll)));
            if spp <= m
                v = sprintf('finer than the step scan''s smallest step (%d): continuous is fine.', m);
            elseif spp <= 2.5 * m
                v = sprintf('about as fine as the step scan near an edge (%d): continuous is usable.', m);
            else
                v = sprintf('coarser than the step scan (%d near an edge): use steps, or a shorter exposure.', m);
            end
            if takenAll > 0 && lostAll > 0.1 * takenAll
                v = [v ' Many pictures were lost: the computer did not keep up.'];
            end
            S.lines = {sprintf('%s - %s', nums, v)};
        end

        % ---------------- start / end of a run ----------------
        function ok = prepare(obj)
            % exposure, the beam colour (once, before any mirror moves: every
            % routine starts here), and a usable spot to start from
            obj.cam.autoExpose(obj.o.exposurePeak);
            [c, q, img] = obj.cam.spot(obj.o.nAvg);
            if ~obj.colourOk(img), ok = false; return; end
            if ~q.ok && startsWith(q.msg, 'saturated') && all(isfinite(c))
                % too bright: shorter exposures; at the camera's shortest the
                % run goes on anyway (the spot is there, only its brightness
                % is compressed)
                for k = 1:8
                    was = obj.cam.exposure_ms;
                    obj.cam.setExposure(was / 2);
                    if obj.cam.exposure_ms >= was, obj.atShortest(); break; end
                    [c, q] = obj.cam.spot(obj.o.nAvg);
                    if ~startsWith(q.msg, 'saturated'), break; end
                end
                if obj.satAccept && all(isfinite(c)), q.ok = true; end
            end
            ok = q.ok;
            if ok
                obj.lastC = c;
            else
                obj.fatal = sprintf('no usable spot on the camera (%s)', q.msg);
                obj.say('NO SPOT', {[upper(obj.fatal(1)) obj.fatal(2:end) '.'], ...
                    'Bring the spot onto the camera first (mirror column), then start again.'}, 'alert');
            end
        end

        function atShortest(obj)
            % the spot saturates at the camera's shortest exposure: from now on
            % saturated pictures count (their brightness is compressed, but it
            % still rises and falls with the light)
            if obj.satAccept, return; end
            obj.satAccept = true;
            obj.satWarn = sprintf(['Note: the spot saturates even at the shortest exposure (%.3g ms), so brightness ' ...
                'readings are compressed. A filter in front of the camera would give better readings.'], obj.cam.exposure_ms);
            obj.note('%s Going on anyway.', obj.satWarn);
        end

        function tf = usable(~, c, q)
            % a spot to steer by: found, saturated or not
            tf = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
        end

        function ok = colourOk(obj, img)
            % the spot must be this pair's beam colour (red for the STED
            % mirrors, green for the green ones); unclear = not checked
            ok = true;
            [want, word] = stedgui.pairColour(obj.o.pair);
            if ~obj.o.colourCheck || isempty(want) || ~obj.cam.isColor, return; end
            col = stedgui.beamColour(img, obj.cam.bayer);
            if isempty(col.name)
                obj.note('beam colour: unclear (%s), so not checked', col.why);
                return
            end
            obj.note('beam colour: %s', col.why);
            if strcmp(col.name, want), return; end
            ok = false;
            obj.fatal = sprintf(['wrong beam colour: %s and %s are %s mirrors, but the spot on the camera is %s. ' ...
                'Nothing moved'], obj.far.name, obj.near.name, word, upper(col.name));
            fix = sprintf('Turn the %s beam on, or pick the %s pair (Laser), then START again.', ...
                ifelse(strcmp(want, 'red'), 'STED', 'green'), ifelse(strcmp(want, 'red'), 'Green', 'STED'));
            obj.say('WRONG BEAM COLOUR: NOT STARTED', {[upper(obj.fatal(1)) obj.fatal(2:end) '.'], fix}, 'alert');
            obj.ui.alert(sprintf('NOT STARTED: %s.\n%s (%s)', obj.fatal, fix, col.why));
        end

        function centreFirst(obj)
            if ~obj.o.centreFirst || obj.stopping(), return; end
            [c, q] = obj.cam.spot(obj.o.nAvg);
            if obj.usable(c, q) && norm(c - obj.target) > obj.o.centreTol_px
                obj.say('START  |  the near mirror centres the spot', ...
                    {sprintf('%s moves the spot onto the target (it is %.1f px away).', obj.near.name, norm(c - obj.target))});
                obj.recentre();
            end
        end

        function res = emptyResult(obj)
            res = struct('ok', false, 'stopReason', '', 'rounds', obj.emptyRound(), 'aligned', false, ...
                'verdict', '', 'lines', {{}}, 'green', '', 'overlap', '', 'target', obj.target, 'walks', []);
            res.rounds(1) = [];
        end

        function res = endRun(obj, res, reason, extra)
            if nargin < 4, extra = {}; end
            switch obj.stopNow
                case 'now',    reason = 'stopped (STOP): the mirrors stayed where they were';
                case 'finish', reason = ['finished early (Finish round). ' reason];
            end
            if ~isempty(obj.fatal), reason = obj.fatal; end
            res.stopReason = reason;
            lines = [{[upper(reason(1:min(1, end))) reason(min(2, end + 1):end) '.']}, extra(:)'];
            [c, q] = obj.cam.spot(obj.o.nAvg);
            if obj.usable(c, q)
                lines{end + 1} = sprintf('The spot is %.2f px from the target.', norm(c - obj.target));
                res.finalSpot = c;
            end
            if ~isempty(res.rounds) && strcmp(res.rounds(end).mode, 'align')
                b0 = res.rounds(1).lightBefore.b;
                bEnd = res.rounds(end).lightAfter.b;
                if isfinite(b0) && isfinite(bEnd)
                    lines{end + 1} = sprintf('Brightness %.4g -> %.4g /ms (%+.1f%%).', b0, bEnd, 100 * (bEnd / b0 - 1));
                end
            end
            if isstruct(res.overlap) && isfield(res.overlap, 'msg'), lines{end + 1} = res.overlap.msg; end
            if ~isempty(obj.satWarn), lines{end + 1} = obj.satWarn; end
            obj.note('%s', strjoin(lines, ' '));
            if ~isempty(obj.chips) && obj.chips.current > 0          % (no step running any more)
                obj.chips.current = 0;
                obj.pushChips();
            end
            obj.ui.finished(res.ok, lines);
        end

        % =====================================================================
        % one round
        % =====================================================================
        function R = sweepRound(obj, r, axr, mode, recentreAfter)
            % mode 'align' (to the middle - or, with an edge missing, to the
            % brightest point seen), 'check' (back, nothing changes) or
            % 'curve' (as check; for the brightness steps). recentreAfter
            % (align; default true): the near mirror then puts the spot back
            % on the target (false: the next axis comes first; Finish round
            % re-centres anyway).
            if nargin < 5, recentreAfter = true; end
            R = obj.emptyRound();
            R.round = r; R.axis = axr; R.mode = mode;
            obj.ax = axr; obj.axi = 1 + (axr == 'y');
            moveIt = strcmp(mode, 'align');
            word = struct('align', 'ROUND', 'check', 'CHECK', 'curve', 'CURVE');
            if strcmp(mode, 'align') && obj.stepNo(2) > 0
                hdr = sprintf('ROUND %d, step %d/%d: %s %s (far) to the brightest', r, obj.stepNo(1), obj.stepNo(2), obj.far.name, axr);
                hdrC = sprintf('ROUND %d, step %d/%d: %s (near) centres x and y', r, obj.stepNo(2), obj.stepNo(2), obj.near.name);
            else
                hdr = sprintf('%s %d  |  %s %s', word.(mode), r, obj.far.name, axr);
                hdrC = [hdr '  |  re-centring'];
            end
            obj.ui.roundStart(struct('kind', mode, 'round', r, 'axis', axr, 'far', obj.far.name, ...
                'near', obj.near.name, 'edgePct', 100 * (1 - obj.o.edgeDrop), 'maxRounds', obj.o.maxRounds));
            obj.note('---- %s %d: %s %s ----', lower(word.(mode)), r, obj.far.name, axr);

            % 1. brightness at the start
            obj.say([hdr '  |  brightness at the start'], {'Measuring the brightness where the mirrors are now.'});
            obj.stage('measuring the light');
            R.lightBefore = obj.measureLight();
            obj.rec = stedgui.Aligner.newRec();
            obj.u = [NaN NaN];
            obj.cRef = R.lightBefore.c;
            obj.lastC = obj.cRef;
            obj.cnt0 = obj.counter();
            obj.best = R.lightBefore.b;
            obj.startPt = [R.lightBefore.b R.lightBefore.ring];
            obj.showPoints();

            % 2. to the first edge (in steps, or in one move recording every picture)
            dirn = obj.o.firstDir;
            cont = strcmp(obj.o.scan, 'continuous');
            R.scan = obj.o.scan;
            if cont, E1 = obj.sweepToEdge(dirn, 1, hdr); else, E1 = obj.stepToEdge(dirn, 1, obj.o.edgeStep, hdr); end
            R.edgeSteps = abs(obj.counter() - obj.cnt0);
            % 3. across, to the same point on the other side. Also after the
            % camera edge, unless it was still getting brighter there (then
            % the brightest point is on this side)
            across = E1.reached;
            if ~across && E1.atCam
                kb = find(obj.rec.ok & ~obj.rec.sat, 1, 'last');
                across = isempty(kb) || obj.rec.b(kb) < (1 + max(0.05, 2 * obj.o.minGain)) * R.lightBefore.b;
                if ~across
                    obj.note('pass 1 ended at the camera edge still getting brighter (%+.0f%%): the brightest point is that way', ...
                        100 * (obj.rec.b(kb) / R.lightBefore.b - 1));
                end
            end
            if across && ~obj.stopping()
                if cont
                    E2 = obj.sweepToEdge(-dirn, 2, hdr);
                else
                    a1 = obj.far.angleForSteps(obj.axi, dirn * R.edgeSteps);
                    plan = abs(obj.far.stepsForAngle(obj.axi, -2 * a1));
                    S2 = min(obj.o.edgeStep, max(obj.o.edgeMinStep, round(plan / 20)));
                    E2 = obj.stepToEdge(-dirn, 2, S2, hdr);
                end
                R.why = {E1.why, E2.why};
            else
                R.why = {E1.why};
            end

            % 4. the middle
            R.nFrames = numel(obj.rec.t);
            if R.nFrames < 3 || strcmp(obj.stopNow, 'now') || ~isempty(obj.fatal)
                R.fitMsg = ifelse(R.nFrames < 3, ['too few pictures (' E1.why ')'], 'stopped');
                R.lightAfter = R.lightBefore;
                if ~strcmp(obj.stopNow, 'now') && isempty(obj.fatal) && R.nFrames > 0
                    obj.goAlong(0, 'back to where the round started');
                end
                obj.ui.roundEnd(R);
                obj.saveRound(R);
                return
            end
            obj.finishRec();
            obj.stage('analysing');
            F = stedgui.fitEdges(obj.rec.s, obj.rec.b, obj.rec.sat, obj.rec.dir, obj.o.fitDrop);
            R.fit = F;
            R.middle = F.middle; R.sigma = F.sigma; R.fitMsg = F.msg;
            [R.offFrac, R.width, R.offsetSteps, R.possibleGain] = obj.assess(F);
            obj.showFit(R);
            if isfinite(R.middle)
                midTxt = sprintf(['The middle between the edges is %+.1f px along the sweep from where the round started ' ...
                    '(about %+d steps of %s %s): %.0f%% of the scan width (%.1f px).'], R.middle, R.offsetSteps, ...
                    obj.far.name, axr, 100 * R.offFrac, R.width);
                if isfinite(R.possibleGain), midTxt = sprintf('%s There it is about %+.1f%% brighter.', midTxt, 100 * R.possibleGain); end
            else
                midTxt = sprintf('No middle found (%s).', F.msg);
            end
            obj.note('%s', midTxt);
            R.done = obj.withinDone(R);

            % check / curve: back to where it was, nothing changes
            if ~moveIt
                obj.say([hdr '  |  the middle, then back'], {midTxt, ifelse(R.done, ...
                    sprintf('Within %s: aligned on %s. Now back to where it was.', obj.doneText(), axr), ...
                    sprintf('More than %s: not aligned on %s. Now back to where it was.', obj.doneText(), axr))});
                if ~strcmp(obj.stopNow, 'now'), obj.goAlong(0, 'back to where it was'); end
                R.lightAfter = R.lightBefore;
                R.answer = 'back';
                obj.ui.roundEnd(R);
                obj.saveRound(R);
                return
            end

            % 5. to the middle (asked, if so set). No middle (an edge not
            % reached: the camera edge or maxSteps came first, i.e. it was
            % still getting brighter): to the brightest point seen, if that is
            % clearly brighter than the start
            R.answer = 'middle';
            sGo = R.middle; goName = 'the middle';
            if ~isfinite(R.middle)
                [sB, gB] = obj.brightestSeen(R.lightBefore);
                if isfinite(sB)
                    sGo = sB; goName = 'the brightest point seen';
                    R.brightest = sB;
                    R.answer = 'brightest';
                    midTxt = sprintf(['%s The brightest point seen is %+.1f px along the sweep (about %+d steps of %s %s), ' ...
                        '%+.0f%% brighter than the start: going there.'], midTxt, sB, obj.stepsFor(sB), obj.far.name, axr, 100 * gB);
                    obj.note('%s', midTxt);
                else
                    R.answer = 'back';
                end
            end
            if isfinite(sGo) && obj.o.ask
                a = obj.ui.ask(sprintf('%s Where should %s go?', midTxt, obj.far.name), ...
                    {'go', 'back'}, {['Go to ' goName], 'Back to the round''s start'});
                if strcmp(a, 'back'), R.answer = 'back'; end
            end
            if obj.halted(), R.lightAfter = R.lightBefore; obj.ui.roundEnd(R); obj.saveRound(R); return; end
            % overshoot (Overshoot ticked): when the middle drifts the same
            % way round after round (the near mirror's re-centring pulls it
            % back each time), go past it by what that drift says is still
            % to come - never past where this sweep saw the spot
            sMid = sGo;
            if ~strcmp(R.answer, 'back')
                ex = obj.overshootFor(R, axr, r, sMid);
                if ex ~= 0
                    sGo = sMid + ex; R.overshoot = ex;
                    goName = sprintf('%+.1f px past the middle (the drift)', ex);
                end
            end
            obj.say([hdr '  |  to ' goName], {midTxt});
            if ~strcmp(R.answer, 'back')
                obj.goAlong(sGo, ['to ' goName]);
                if obj.halted(), R.lightAfter = R.lightBefore; obj.ui.roundEnd(R); obj.saveRound(R); return; end
                R.lightMiddle = obj.measureLight();
                gm = R.lightMiddle.b / R.lightBefore.b - 1;
                nm = hypot(R.lightBefore.sigma, R.lightMiddle.sigma) / R.lightBefore.b;
                % (past the middle on purpose it is darker there: the near
                % mirror's re-centring brings the light back)
                R.wentBack = gm < -max(obj.o.minGain, 3 * nm) && R.overshoot == 0;
                obj.ui.landed(struct('kind', 'middle', 'n', r, 'axis', axr, 'spot', R.lightMiddle.c, ...
                    'ok', R.lightMiddle.ok, 'target', obj.target, 'kept', ~R.wentBack, 'b', R.lightMiddle.b, ...
                    'offFrac', R.offFrac));
                if R.wentBack
                    obj.say([hdr '  |  back'], {sprintf('At %s it is darker than at the start (%+.1f%%): back to where the sweep started.', goName, 100 * gm)});
                    obj.goAlong(0, 'back to where the sweep started');
                else
                    obj.say([hdr '  |  there'], {sprintf('At %s: %+.1f%% compared with the start of the sweep. Staying.', goName, 100 * gm)});
                end
            else
                obj.goAlong(0, 'back to where the sweep started');
            end
            if obj.halted(), R.lightAfter = R.lightBefore; obj.ui.roundEnd(R); obj.saveRound(R); return; end
            % where the far mirror went this round, in steps from the round's
            % start (from the camera: the counter itself is no guide, + and -
            % steps differ and the sweep went out and back), and the
            % brightest point's distance as a share of the scan width (for
            % the walk)
            if strcmp(R.answer, 'middle') && ~R.wentBack
                obj.drift.(axr) = struct('m', sMid, 'g', sGo, 'round', r);   % (for the next round's overshoot)
            else
                obj.drift.(axr) = [];
            end
            if ~strcmp(R.answer, 'back') && ~R.wentBack
                R.farGo = obj.stepsFor(sMid);
                if strcmp(R.answer, 'middle')
                    R.goFrac = R.offFrac;
                else
                    good = obj.rec.ok & ~obj.rec.sat & isfinite(obj.rec.s);
                    if nnz(good) >= 3, R.goFrac = abs(sMid) / max(max(obj.rec.s(good)) - min(obj.rec.s(good)), eps); end
                end
            end

            % 6. the near mirror re-centres (after the round's last axis, or
            % when Finish round was pressed); 7. brightness after
            if recentreAfter || obj.stopping('finish')
                if obj.stepNo(2) > 0, obj.chipAt(obj.stepNo(2)); end
                obj.say([hdrC '  |  centring the spot'], {sprintf('%s puts the spot back on the camera centre (x and y).', obj.near.name)});
                rc = obj.recentre();
                R.centreSteps = rc.moved;
                if obj.halted(), R.lightAfter = R.lightBefore; obj.ui.roundEnd(R); obj.saveRound(R); return; end
                obj.say([hdrC '  |  brightness after'], {'Measuring the brightness after the round.'});
                obj.stage('measuring the light');
                R.lightAfter = obj.measureLight();
            elseif ~strcmp(R.answer, 'back') && ~R.wentBack
                R.lightAfter = R.lightMiddle;                % (the next axis starts from here)
            else
                R.lightAfter = R.lightBefore;
            end
            R.gain = R.lightAfter.b / R.lightBefore.b - 1;
            noise = hypot(R.lightBefore.sigma, R.lightAfter.sigma) / R.lightBefore.b;
            R.improved = ~strcmp(R.answer, 'back') && ~R.wentBack && R.gain > max(obj.o.minGain, 3 * noise);
            obj.note('light %.5g -> %.5g /ms (%+.1f%%, noise %.1f%%): %s; middle %.0f%% of the width (done below %s)', ...
                R.lightBefore.b, R.lightAfter.b, 100 * R.gain, 100 * noise, ifelse(R.improved, 'brighter', 'not brighter'), ...
                100 * R.offFrac, obj.doneText());
            obj.ui.roundEnd(R);
            obj.saveRound(R);
        end

        function E = stepToEdge(obj, dirn, pass, S, hdr)
            % Steps in direction dirn, a picture after each, until the
            % brightness is edgeDrop below the best of the round. Big steps on
            % the top, half steps once it is edgeDrop/2 down; too far past the
            % edge: back the same angle, then on with a quarter of the step.
            % Pass 2 (across): an edge counts only once the spot is past where
            % the round started (the far edge lies beyond it).
            E = struct('reached', false, 'why', '', 'atCam', false);
            S0 = S;
            prevB = obj.best;
            if ~isempty(obj.rec.b) && obj.rec.ok(end), prevB = obj.rec.b(end); end
            lvl = 1 - obj.o.edgeDrop;
            sg = ifelse(dirn > 0, '+', '-');
            stepName = ifelse(pass == 1, 'to the first edge', 'across to the other edge');
            obj.stage(sprintf('%s %s steps %s %s', obj.far.name, obj.ax, sg, stepName));
            dCam0 = obj.camEdgeDist(obj.lastC);
            k0 = numel(obj.rec.t);                            % (this pass's pictures come after)
            while true
                if obj.stopping(), E.why = ifelse(strcmp(obj.stopNow, 'now'), 'STOP', 'Finish round'); break; end
                if abs(obj.counter() + dirn * S - obj.cnt0) > obj.o.maxSteps
                    E.why = sprintf('%d steps from the round''s start (the most allowed)', obj.o.maxSteps); break
                end
                fr = obj.stepAndLook(dirn * S, pass, dirn);
                if obj.stopping('now'), E.why = 'STOP'; break; end
                if ~isempty(obj.fatal), E.why = obj.fatal; break; end
                where = sprintf('%s %s moved %+d steps; %+d from where the round started.', obj.far.name, obj.ax, ...
                    fr.moved, obj.rec.cnt(end) - obj.cnt0);
                if obj.farStuck(k0), E.why = obj.fatal; break; end      % (the counter runs, the spot does not move)
                dCam = obj.camEdgeDist(fr.c);
                if fr.located && dCam < obj.o.camMargin_px && dCam < dCam0 - 5
                    E.atCam = true;
                    E.why = sprintf(['the spot reached the camera edge (%.0f px from it) before the brightness edge, ' ...
                        '%d steps from the round''s start'], dCam, abs(obj.rec.cnt(end) - obj.cnt0));
                    obj.say([hdr '  |  ' stepName], {where, 'The spot is at the camera edge: this pass ends here.'});
                    break
                end
                if fr.located && fr.sat
                    obj.say([hdr '  |  ' stepName], {where, 'Brighter than the camera can show: not an edge.'});
                    continue
                end
                past = pass == 1 || dirn * (obj.rec.cnt(end) - obj.cnt0) > 0;
                low = false; justPast = false;
                if fr.located
                    obj.best = max(obj.best, fr.b);
                    low = fr.b < lvl * obj.best;
                    justPast = fr.b >= (lvl - 0.03) * obj.best;
                    bTxt = sprintf('Brightness %.0f%% of the best of this round (the edge: %.0f%%).%s', ...
                        100 * fr.b / obj.best, 100 * lvl, fr.note);
                else
                    bTxt = 'The spot was not found in this picture.';
                end
                if (~fr.located || low) && past
                    if fr.located && justPast                         % just past the edge
                        E.reached = true;
                        E.why = sprintf('edge: %.0f%% below the best, %d steps from the round''s start', ...
                            100 * (1 - fr.b / obj.best), abs(obj.counter() - obj.cnt0));
                        obj.say([hdr '  |  ' stepName], {where, bTxt, 'Edge reached.'});
                        break
                    end
                    qNow = fr.located * fr.b / obj.best; qPrev = prevB / obj.best;
                    if S <= obj.o.edgeMinStep && fr.located && abs(qNow - lvl) <= abs(qPrev - lvl) && qNow >= lvl - 0.1
                        E.reached = true;
                        E.why = sprintf('edge: %.0f%% below the best (as close as %d-step steps get), %d steps from the round''s start', ...
                            100 * (1 - qNow), S, abs(obj.counter() - obj.cnt0));
                        obj.say([hdr '  |  ' stepName], {where, bTxt, 'Edge reached (as close as these steps get).'});
                        break
                    end
                    nBack = obj.backSteps(S, dirn);
                    obj.say([hdr '  |  ' stepName], {where, bTxt, ...
                        sprintf('Too far past the edge: back %d steps (the same angle), then on with smaller steps.', nBack)});
                    fb = obj.stepAndLook(-dirn * nBack, pass, -dirn);
                    for kb = 1:3
                        if ~isempty(obj.fatal) || obj.stopping('now') || ~fb.located || fb.sat, break; end
                        if fb.b >= lvl * obj.best, break; end
                        fb = obj.stepAndLook(-dirn * nBack, pass, -dirn);
                    end
                    if obj.stopping('now'), E.why = 'STOP'; break; end
                    if ~isempty(obj.fatal), E.why = obj.fatal; break; end
                    if ~fb.located, E.why = 'the spot was lost'; break; end
                    if S <= obj.o.edgeMinStep
                        E.reached = true;
                        E.why = sprintf('steep edge: within %d steps it goes from %.0f%% to %.0f%%; the scan starts at the %.0f%% point', ...
                            S, 100 * qPrev, 100 * qNow, 100 * fb.b / obj.best);
                        obj.say([hdr '  |  ' stepName], {sprintf('Steep edge: the scan starts at the %.0f%% point.', 100 * fb.b / obj.best)});
                        break
                    end
                    S = max(obj.o.edgeMinStep, round(S / 4));
                    prevB = fb.b;
                    continue
                end
                if fr.located, prevB = fr.b; end
                if fr.located && fr.b < (1 - obj.o.edgeDrop / 2) * obj.best
                    S = max(obj.o.edgeMinStep, round(S / 2));
                    nxt = sprintf('Next: %+d steps (smaller: close to the edge).', dirn * S);
                else
                    S = min(S0, 2 * S);
                    nxt = sprintf('Next: %+d steps.', dirn * S);
                end
                obj.say([hdr '  |  ' stepName], {where, bTxt, nxt});
            end
            obj.note('pass %d (%s): %d pictures so far, counter now %d: %s', pass, sg, numel(obj.rec.t), obj.counter(), E.why);
        end

        function E = sweepToEdge(obj, dirn, pass, hdr, nFixed)
            % The continuous scan: ONE move of the far mirror in direction
            % dirn, every camera picture on the way recorded (the camera's
            % stream), the mirror stopped as soon as edgeFrames pictures in a
            % row are edgeDrop below the best of the round (pass 2: only once
            % past where the round started) or the spot is gone; else the move
            % ends maxSteps from the round's start. nFixed (the recording
            % test): exactly that many steps, no edge looked for.
            fixed = nargin >= 5 && ~isempty(nFixed);
            E = struct('reached', false, 'why', '', 'atCam', false, 'frames', 0, 'framesMoving', 0, 'camFrames', NaN, ...
                'stale', 0, 'seconds', 0, 'tMove', NaN, 'moved', 0, 'darker', 0, 'k', []);
            lvl = 1 - obj.o.edgeDrop;
            sg = ifelse(dirn > 0, '+', '-');
            cur = obj.counter();
            if fixed
                n = dirn * abs(round(nFixed));
                stepName = ifelse(pass == 1, 'out', 'back');
            else
                n = obj.cnt0 + dirn * obj.o.maxSteps - cur;
                if abs(n) > obj.far.maxSingleMove, n = sign(n) * obj.far.maxSingleMove; end   % (one move at most)
                stepName = ifelse(pass == 1, 'to the first edge', 'across to the other edge');
            end
            if n == 0 || (~fixed && dirn * n <= 0)
                E.why = sprintf('%d steps from the round''s start (the most allowed)', obj.o.maxSteps);
                return
            end
            obj.stage(sprintf('%s %s %s %s: one move, every picture recorded', obj.far.name, obj.ax, sg, stepName));
            obj.say([hdr '  |  ' stepName], {sprintf(['%s %s moves %+d steps in one go; every camera picture on ' ...
                'the way is recorded%s.'], obj.far.name, obj.ax, n, ifelse(fixed, '', ', and it stops at the edge'))});
            k0 = numel(obj.rec.t);
            d = [0 0]; d(obj.axi) = n;
            obj.cam.streamStart(16);
            endStream = onCleanup(@() obj.cam.streamStop()); %#ok<NASGU>
            tStart = tic;
            t0 = toc(obj.T0);                                 % the move's start on the run's clock
            obj.far.startMoveBy(d);
            moving = true; tEnd = []; nLow = 0; nGone = 0; fn = [NaN NaN];
            tShow = tic; tCheck = tic;
            dCam0 = NaN; edgeAt = NaN; edgeWhy = ''; extraMax = Inf;
            timeout = abs(n) / 20 + 15;                       % s; the cubes step at hundreds of steps per s
            while true
                % STOP: looked at every picture without redrawing (the
                % pictures shown let the button through); a full look 1/s
                if toc(tCheck) > 1, tCheck = tic; halt = obj.stopping('now'); else, halt = obj.stopAsked(); end
                if halt
                    obj.far.stop(); E.why = 'STOP'; break
                end
                [img, info] = obj.cam.streamNext();
                if isnan(fn(1)), fn(1) = info.frameNo; end
                fn(2) = info.frameNo;
                if moving && ~obj.far.isMoving()
                    moving = false; tEnd = tic; E.tMove = toc(tStart);
                end
                if info.stale
                    E.stale = E.stale + 1;
                else
                    ex = info.exposure_ms;
                    if ~isfinite(ex), ex = obj.cam.exposure_ms; end
                    keepCrop = mod(numel(obj.rec.t) - k0, 10) == 0;    % (a cut-out kept for every 10th picture)
                    fr = obj.addFrame(img, pass, dirn, ex, info.frameNo, keepCrop);   % (cutOut takes only the part it needs)
                    if moving, E.framesMoving = E.framesMoving + 1; end
                    if ~isempty(obj.cam.onSpot)                   % the live picture (the window draws a few per s)
                        q = fr.q; q.exposure_ms = ex; q.bayer = obj.cam.bayer;
                        try, obj.cam.onSpot(img, fr.c, q); catch, end
                    end
                    if fr.located && fr.sat                       % too bright: half the exposure (brightness is per ms)
                        was = obj.cam.exposure_ms;
                        obj.cam.setExposure(was / 2);
                        if obj.cam.exposure_ms < was, E.darker = E.darker + 1; else, obj.atShortest(); end
                    end
                    if mod(numel(obj.rec.t) - k0, 10) == 0 && obj.farStuck(k0)   % (the counter runs, the spot does not move)
                        obj.far.stop(); E.why = obj.fatal; break
                    end
                    if fixed
                        if fr.located, nGone = 0; else, nGone = nGone + 1; end
                        if nGone >= 15
                            obj.far.stop(); E.why = 'the spot was lost'; break
                        end
                    else
                        past = pass == 1 || dirn * (obj.rec.cnt(end) - obj.cnt0) > 0;
                        low = false; deep = false;
                        if fr.located && ~fr.sat
                            obj.best = max(obj.best, fr.b);
                            low = fr.b < lvl * obj.best;
                            deep = fr.b < (lvl - obj.o.edgeBeyond) * obj.best;
                        end
                        % the camera edge: the end of the pass (the spot would leave the camera)
                        dCam = obj.camEdgeDist(fr.c);
                        if isnan(dCam0), dCam0 = dCam; end
                        if fr.located && dCam < obj.o.camMargin_px && dCam < dCam0 - 5
                            obj.far.stop();
                            E.atCam = true;
                            if E.reached
                                E.why = sprintf('%s; then on to the camera edge', edgeWhy);
                            else
                                E.why = sprintf(['the spot reached the camera edge (%.0f px from it) before the brightness ' ...
                                    'edge, %d steps from the round''s start'], dCam, abs(obj.rec.cnt(end) - obj.cnt0));
                            end
                            break
                        end
                        if ~E.reached
                            if (~fr.located || low) && past, nLow = nLow + 1; else, nLow = 0; end
                            if nLow >= obj.o.edgeFrames
                                kk = k0 + 1:numel(obj.rec.t);
                                E.reached = any(obj.rec.ok(kk) & ~obj.rec.sat(kk) & obj.rec.b(kk) < lvl * obj.best);
                                if ~E.reached
                                    obj.far.stop(); E.why = 'the spot was lost'; break
                                end
                                % the edge: on a little further, so the fit sees the light fall
                                edgeAt = obj.rec.cnt(end);
                                edgeWhy = sprintf('edge: %.0f%% below the best, %d steps from the round''s start', ...
                                    100 * obj.o.edgeDrop, abs(edgeAt - obj.cnt0));
                                extraMax = max(10 * obj.o.edgeMinStep, round(0.3 * abs(edgeAt - cur)));
                                nLow = 0;
                            end
                        else
                            if ~fr.located || deep, nLow = nLow + 1; else, nLow = 0; end
                            beyond = abs(obj.rec.cnt(end) - edgeAt);
                            if nLow >= 1 || beyond >= extraMax          % (the first picture that far down: never lose the spot)
                                obj.far.stop();
                                E.why = sprintf('%s; on %d steps past it (%.0f%% below the best)', edgeWhy, beyond, ...
                                    100 * (1 - obj.rec.b(end) / obj.best));
                                break
                            end
                        end
                    end
                    if toc(tShow) > 0.25, tShow = tic; obj.showPoints(); end
                end
                if ~moving && toc(tEnd) > 0.15                     % the move ended (and a picture or two after it)
                    if fixed
                        E.why = 'done';
                    else
                        if E.reached
                            E.why = sprintf('%s; then to the end of the move (%d steps from the round''s start, the most allowed)', edgeWhy, obj.o.maxSteps);
                        else
                            E.why = sprintf('%d steps from the round''s start (the most allowed): no edge', obj.o.maxSteps);
                        end
                    end
                    break
                end
                if toc(tStart) > timeout
                    obj.far.stop(); E.why = sprintf('the move took longer than %.0f s: stopped', timeout); break
                end
            end
            if isnan(E.tMove), E.tMove = toc(tStart); end
            % a stopped cube coasts for a moment, and the controller reports
            % its counter only every 250 ms: a few more pictures, then the counter
            dummy = obj.far.controller.isDummy;
            t1 = tic;
            while toc(t1) < ifelse(dummy, 0.15, 0.35) && ~strcmp(E.why, 'STOP')
                [img, info] = obj.cam.streamNext();
                fn(2) = info.frameNo;
                if ~info.stale
                    ex = info.exposure_ms; if ~isfinite(ex), ex = obj.cam.exposure_ms; end
                    obj.addFrame(img, pass, dirn, ex, info.frameNo, false);
                end
            end
            E.seconds = toc(tStart);
            E.moved = obj.counter() - cur;
            E.k = k0 + 1:numel(obj.rec.t);
            % each picture's counter: the one read lags (it is reported every
            % 250 ms), so it is spread evenly in time from the start of the
            % move to when the counter first read its final value (less half
            % the report period); the counter as read is kept in cntRead
            if ~isempty(E.k)
                kk = E.k;
                obj.rec.cntRead(kk, 1) = obj.rec.cnt(kk);
                tRow = obj.rec.t(kk);                         % (on the run's clock, as t0)
                iFin = find(obj.rec.cnt(kk) == cur + E.moved, 1);
                if isempty(iFin), tFin = tRow(end); else, tFin = tRow(iFin) - ifelse(dummy, 0, 0.125); end
                if tFin > t0
                    obj.rec.cnt(kk) = round(cur + E.moved * min(max((tRow - t0) / (tFin - t0), 0), 1));
                end
            end
            E.frames = numel(E.k);
            E.camFrames = fn(2) - fn(1) + 1;
            obj.showPoints();
            obj.note('pass %d (%s, one move): %+d steps in %.2f s, %d pictures recorded (%d while moving) of %d taken: %s', ...
                pass, sg, E.moved, E.tMove, E.frames, E.framesMoving, E.camFrames, E.why);
        end

        function tf = stopAsked(obj)
            % STOP pressed? (without redrawing the window)
            k = obj.ui.stopKind(true);
            if strcmp(k, 'now'), obj.stopNow = 'now'; end
            tf = strcmp(obj.stopNow, 'now');
        end

        function n = backSteps(obj, S, dirn)
            % steps in -dirn that tilt the mirror back as far as S steps in dirn did
            n = max(1, abs(obj.far.stepsForAngle(obj.axi, -obj.far.angleForSteps(obj.axi, dirn * S))));
        end

        function fr = stepAndLook(obj, n, pass, dirn)
            % one move of the swept axis, settle, a picture (exposure halved
            % while the spot saturates), one row of the recording
            cur = obj.counter();
            d = [0 0]; d(obj.axi) = n;
            stopped = obj.moveLive(obj.far, d);
            moved = obj.counter() - cur;
            if ~stopped && ~obj.stopping('now') && sign(n) * moved < 0.5 * abs(n)
                obj.fatal = sprintf(['the counter of %s %s moved %+d steps after a %+d step move: stopped ' ...
                    '(check the cube before going on)'], obj.far.name, obj.ax, moved, n);
            end
            if ~stopped, obj.settle(obj.o.settle_s); end
            note = '';
            exp0 = obj.cam.exposure_ms;
            for k = 1:6
                [~, ~, img] = obj.cam.spot(obj.o.nAvg);
                [~, ~, satRaw] = obj.cutOut(img, obj.lastC);
                if satRaw < 0.98 * obj.fullRaw || obj.satAccept, break; end
                was = obj.cam.exposure_ms;
                obj.cam.setExposure(was / 2);
                if obj.cam.exposure_ms >= was, obj.atShortest(); break; end      % the shortest exposure
            end
            if obj.cam.exposure_ms < exp0
                note = sprintf(' Too bright for the camera: exposure %.3g -> %.3g ms (brightness is per ms, so it compares).', ...
                    exp0, obj.cam.exposure_ms);
            end
            fr = obj.addFrame(img, pass, dirn);
            fr.moved = moved;
            fr.note = note;
            obj.showPoints();
        end

        function fr = addFrame(obj, img, pass, dirn, ex, frameNo, keepCrop)
            % one row of the recording; ex = the picture's exposure (ms, default
            % the camera's), frameNo = the camera's picture number (NaN)
            if nargin < 5 || ~isfinite(ex), ex = obj.cam.exposure_ms; end
            if nargin < 6, frameNo = NaN; end
            if nargin < 7, keepCrop = true; end
            [crop, org, satRaw] = obj.cutOut(img, obj.lastC);
            [cq, q] = ThorlabsCamera.spotCentroid(crop, false, obj.fullRaw * obj.sc^2);
            if ~q.ok && startsWith(q.msg, 'spot within'), q.ok = true; end   % the cut-out's border, not the sensor's
            c = obj.sc * (cq + org - 1) - (obj.sc - 1) / 2;
            sat = satRaw >= 0.98 * obj.fullRaw && ~obj.satAccept;   % (at the shortest exposure saturated pictures count)
            ok = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
            if ok, obj.lastC = c; end
            k = numel(obj.rec.t) + 1;
            obj.rec.t(k, 1) = toc(obj.T0);
            obj.rec.pass(k, 1) = pass;   obj.rec.dir(k, 1) = dirn;   obj.rec.cnt(k, 1) = obj.counter();
            obj.rec.cx(k, 1) = c(1);     obj.rec.cy(k, 1) = c(2);    obj.rec.ok(k, 1) = ok;
            obj.rec.sat(k, 1) = sat;     obj.rec.total(k, 1) = q.total;   obj.rec.b(k, 1) = q.total / ex;
            obj.rec.ringEven(k, 1) = q.ringEven;   obj.rec.expo(k, 1) = ex;   obj.rec.frameNo(k, 1) = frameNo;
            obj.rec.cntRead(k, 1) = obj.rec.cnt(k);
            if keepCrop, obj.rec.crop{k, 1} = uint16(max(crop, 0)); else, obj.rec.crop{k, 1} = []; end
            fr = struct('located', ok, 'sat', sat, 'b', q.total / ex, 'ring', q.ringEven, 'c', c, 'q', q);
        end

        function [crop, org, satRaw] = cutOut(obj, img, cc)
            % (2*cropHalf+1)^2 analysis pixels around cc (camera px); org = the
            % cut-out's first analysis pixel on the whole (summed) sensor
            h = obj.o.cropHalf; s = obj.sc;
            W = floor(obj.cam.width / s); H = floor(obj.cam.height / s);
            if ~all(isfinite(cc)), cc = [obj.cam.width obj.cam.height] / 2; end
            cs = (cc + (s - 1) / 2) / s;
            x0 = min(max(round(cs(1)) - h, 1), max(W - 2 * h, 1));
            y0 = min(max(round(cs(2)) - h, 1), max(H - 2 * h, 1));
            x1 = min(x0 + 2 * h, W); y1 = min(y0 + 2 * h, H);
            raw = double(img((s * (y0 - 1) + 1):(s * y1), (s * (x0 - 1) + 1):(s * x1)));
            satRaw = max(raw(:));
            if s == 2
                crop = raw(1:2:end, 1:2:end) + raw(2:2:end, 1:2:end) + raw(1:2:end, 2:2:end) + raw(2:2:end, 2:2:end);
            else
                crop = raw;
            end
            org = [x0 y0];
        end

        function finishRec(obj)
            % the line the spot moved on, every frame's position along it (s,
            % px from the round's start; + = the counter's + direction); frames
            % without a spot get s from the nearest frames in time
            r = obj.rec;
            good = r.ok & ~r.sat;
            obj.u = obj.lineDir(good);
            C = [r.cx r.cy];
            sG = (C(good, :) - obj.cRef) * obj.u';
            if numel(sG) >= 3 && max(sG) - min(sG) >= 2, obj.uKnown.(obj.ax) = obj.u; end
            s = NaN(size(r.t));
            s(good) = sG;
            for p = unique(r.pass)'
                ip = find(r.pass == p);
                g = ip(good(ip));
                if numel(g) < 3, continue; end
                for i = ip(~good(ip))'
                    [dt, ord] = sort(abs(r.t(g) - r.t(i)));
                    if dt(1) > 3, continue; end
                    nn = g(ord(1:min(15, numel(ord))));
                    if max(r.t(nn)) - min(r.t(nn)) < eps
                        s(i) = mean(s(nn));
                    else
                        pf = polyfit(r.t(nn) - r.t(i), s(nn), 1);
                        s(i) = pf(2);
                    end
                end
            end
            obj.rec.s = s;
            obj.rec.u = obj.u;
            obj.rec.cRef = obj.cRef;
            obj.rec.cnt0 = obj.cnt0;
            obj.rec.axis = obj.ax;
            obj.rec.mirror = obj.far.name;
        end

        function uu = lineDir(obj, good)
            % the main direction of the spot positions, + = the counter going up;
            % until the spot has moved enough to tell: the line of an earlier
            % round on this axis, else the way it went from the start
            C = [obj.rec.cx obj.rec.cy];
            uu = obj.uKnown.(obj.ax);
            if isempty(uu), uu = [0 0]; uu(obj.axi) = 1; end
            if any(good)
                D0 = C(good, :) - obj.cRef;
                [dMax, iMax] = max(sqrt(sum(D0 .^ 2, 2)));
                if isempty(obj.uKnown.(obj.ax)) && dMax >= 0.5, uu = D0(iMax, :) / dMax; end
            end
            if nnz(good) >= 3
                D = C(good, :) - mean(C(good, :), 1);
                [~, ~, V] = svd(D, 'econ');
                if max(abs(D * V(:, 1))) >= 2, uu = V(:, 1)'; end
            end
            if any(good)
                sT = (C(good, :) - obj.cRef) * uu';
                if sum(sT .* (obj.rec.cnt(good) - obj.cnt0)) < 0, uu = -uu; end
            end
            uu = uu / norm(uu);
        end

        function [offFrac, width, nSteps, gain] = assess(obj, F)
            % how far the middle is from the round's start: share of the scan
            % width and steps; and how much brighter the fit is there
            offFrac = NaN; width = NaN; nSteps = NaN; gain = NaN;
            good = obj.rec.ok & ~obj.rec.sat & isfinite(obj.rec.s);
            if nnz(good) < 3 || ~isfinite(F.middle), return; end
            width = max(obj.rec.s(good)) - min(obj.rec.s(good));
            offFrac = abs(F.middle) / max(width, eps);
            nSteps = obj.stepsFor(F.middle);
            if ~isempty(F.curve)
                [sC, iu] = unique(F.curve(:, 1));
                yC = F.curve(iu, 2);
                if min(sC) <= min(0, F.middle) && max(sC) >= max(0, F.middle)
                    y0 = interp1(sC, yC, 0);
                    if y0 > 0, gain = interp1(sC, yC, F.middle) / y0 - 1; end
                end
            end
        end

        function tf = farStuck(obj, k0)
            % The far mirror's counter moved stuckSteps or more in this pass
            % (pictures k0+1 on) but the spot moved less than stuckPx: the
            % actuator steps without moving the mirror (loose, not touching
            % it, at the end of its travel). Sets fatal: the run stops, and
            % nothing is moved back (back would move the mirror for real).
            tf = false;
            r = obj.rec;
            k = find((1:numel(r.t))' > k0 & r.ok & isfinite(r.cx));
            if numel(k) < 2, return; end
            nSteps = abs(r.cnt(k(end)) - r.cnt(k(1)));
            if nSteps < obj.o.stuckSteps, return; end
            c = [r.cx(k) r.cy(k)];
            dPx = max(sqrt(sum((c - c(1, :)).^2, 2)));
            if dPx >= obj.o.stuckPx, return; end
            tf = true;
            obj.fatal = sprintf(['%s %s is not moving the spot: its counter went %+d steps but the spot moved only %.1f px ' ...
                '(it shakes in place). The actuator is probably not pushing the mirror (a loose screw, or not touching ' ...
                'the mount). Stopped; nothing was moved back'], obj.far.name, obj.ax, r.cnt(k(end)) - r.cnt(k(1)), dPx);
            obj.say(sprintf('%s %s IS NOT MOVING THE SPOT: STOPPED', upper(obj.far.name), upper(obj.ax)), ...
                {[upper(obj.fatal(1)) obj.fatal(2:end) '.'], ...
                sprintf('Its counter is now off by about that many steps (the mirror did not follow).')}, 'alert');
        end

        function d = camEdgeDist(obj, c)
            % camera px from the spot c to the nearest edge of the camera (Inf if unknown)
            d = Inf;
            if numel(c) ~= 2 || ~all(isfinite(c)), return; end
            d = min([c(1) - 1, c(2) - 1, obj.cam.width - c(1), obj.cam.height - c(2)]);
        end

        function [sB, gain] = brightestSeen(obj, L0)
            % the brightest point of this sweep (running mean of 5 pictures,
            % against noise): where along the sweep (px) and how much brighter
            % than L0 (the start); NaN if not clearly brighter
            sB = NaN; gain = NaN;
            r = obj.rec;
            good = find(r.ok & ~r.sat & isfinite(r.s));
            if numel(good) < 5 || ~isfinite(L0.b) || L0.b <= 0, return; end
            bs = movmean(r.b(good), 5);
            [bMax, k] = max(bs);
            gain = bMax / L0.b - 1;
            noise = max(L0.sigma / L0.b, 0);
            if gain > max(obj.o.minGain, 3 * noise) && gain > 0.02
                sB = r.s(good(k));
            end
        end

        function n = stepsFor(obj, dsPx)
            % far-mirror steps that move the spot dsPx along the sweep: px per
            % step from the across pass, for the other direction scaled by the
            % json step calibration (+ and - steps differ)
            n = NaN;
            r = obj.rec;
            good = r.ok & ~r.sat & isfinite(r.s);
            sel = good & r.pass == 2;
            if nnz(sel) < 3, sel = good; end
            if ~isfinite(dsPx) || nnz(sel) < 3 || max(r.cnt(sel)) <= min(r.cnt(sel)), return; end
            pf = polyfit(r.cnt(sel), r.s(sel), 1);
            if abs(pf(1)) < eps, return; end
            dPass = sign(median(r.dir(sel)));
            n = dsPx / pf(1);
            if n ~= 0 && sign(n) ~= dPass
                aPass = abs(obj.far.angleForSteps(obj.axi, 100 * dPass));
                aOther = abs(obj.far.angleForSteps(obj.axi, -100 * dPass));
                if aOther > 0, n = n * aPass / aOther; end
            end
            n = round(n);
        end

        function tf = withinDone(obj, R)
            if ~isfinite(R.offFrac), tf = false;
            elseif ~isempty(obj.o.donePx), tf = R.offFrac * R.width <= obj.o.donePx;
            else, tf = R.offFrac <= obj.o.doneFrac;
            end
        end

        function t = doneText(obj)
            if ~isempty(obj.o.donePx), t = sprintf('%.2g px', obj.o.donePx);
            else, t = sprintf('%.0f%% of the scan width', 100 * obj.o.doneFrac);
            end
        end

        % ---------------- camera-guided moves ----------------
        function goAlong(obj, sTarget, what)
            % the far mirror to position sTarget along this round's sweep line,
            % guided by the camera (across the line the spot stays as it is)
            if ~isfinite(sTarget) || ~all(isfinite(obj.cRef)), return; end
            if ~all(isfinite(obj.u))
                good = obj.rec.ok & ~obj.rec.sat;
                if ~any(good), return; end
                obj.u = obj.lineDir(good);
            end
            [cNow, qNow] = obj.cam.spotAuto(obj.o.nAvg);
            if ~obj.usable(cNow, qNow)
                % no usable spot here (past an edge, too dim): first by the
                % counter to where the recording had the spot at sTarget,
                % then by the camera
                nGo = obj.counterAt(sTarget) - obj.counter();
                if isfinite(nGo) && nGo ~= 0
                    obj.note('%s %s %s: no usable spot here (%s): %+d steps by the counter first', obj.far.name, ...
                        obj.ax, what, qNow.msg, nGo);
                    d = [0 0]; d(obj.axi) = nGo;
                    obj.moveLive(obj.far, d);
                    obj.settle(obj.o.settle_s);
                    if obj.halted(), return; end
                end
                cNow = obj.cam.spotAuto(obj.o.nAvg);
            end
            if ~all(isfinite(cNow)), cNow = obj.lastC; end
            v = [-obj.u(2) obj.u(1)];
            tgt = obj.cRef + sTarget * obj.u + ((cNow - obj.cRef) * v') * v;
            obj.stage(sprintf('%s %s %s', obj.far.name, obj.ax, what));
            r = obj.steer(obj.far, tgt, obj.ax);
            obj.note('%s %s %s: moved %s steps, spot %.2f px from where it should be', obj.far.name, obj.ax, what, ...
                mat2str(r.moved), r.finalDist);
        end

        function n = counterAt(obj, sTarget)
            % the far mirror's counter where this round's recording had the
            % spot at sTarget along the sweep (0 = where the round started)
            n = NaN;
            if sTarget == 0, n = obj.cnt0; return; end
            r = obj.rec;
            if ~isfield(r, 's') || numel(r.s) ~= numel(r.cnt), return; end
            k = find(r.ok & isfinite(r.s));
            if isempty(k), return; end
            [~, j] = min(abs(r.s(k) - sTarget));
            n = r.cnt(k(j));
        end

        function r = recentre(obj)
            % the near mirror puts the spot on the target: continuous scan =
            % one move per axis past the target, then the small moves; in
            % steps = the small camera-guided moves only
            obj.stage(sprintf('%s re-centres', obj.near.name));
            if strcmp(obj.o.scan, 'continuous')
                r = obj.centreContinuous(obj.near, obj.target);
            else
                r = obj.steer(obj.near, obj.target, 'xy');
            end
            obj.note('%s re-centred: moved %s steps, spot %.2f px from the target', obj.near.name, mat2str(r.moved), r.finalDist);
        end

        function r = centreContinuous(obj, m, tgt)
            % Mirror m (the near one) puts the spot on tgt, the continuous way:
            % per axis ONE move towards the target, every camera picture
            % looked at, the mirror stopped as soon as the spot has crossed
            % the target along that axis' line; back by the overshoot (the
            % same angle); then the small camera-guided moves (steer) finish.
            % First time in a run: three probe moves per axis say which way
            % the axis moves the spot (as steer does).
            key = matlab.lang.makeValidName([m.name '_xy']);
            start = m.getPosition();
            maxNet = 2 * obj.o.maxSteps + 1000;
            [c, q] = obj.cam.spotAuto(obj.o.nAvg);
            if obj.usable(c, q)
                for a = 1:2
                    if obj.halted(), break; end
                    M = obj.modelOf(key);
                    if isnan(M.u(a, 1))
                        [M, c, ok] = obj.probeAxis(m, a, M, c);
                        obj.models.(key) = M;
                        if ~ok || obj.halted(), break; end
                    end
                    e = (tgt - c) * M.u(a, :)';               % px to go along this axis' line
                    if abs(e) <= max(2, 2 * obj.o.centreTol_px), continue; end   % (close: the small moves do it)
                    dirn = sign(e);
                    k = M.k(a, 1 + (dirn < 0));
                    nEst = abs(e) / max(k, eps);
                    n = round(max(1.5 * nEst, nEst + 300));    % past the target: stopped when the spot crosses it
                    cur = m.getPosition();
                    n = min([n, m.maxSingleMove, maxNet - dirn * (cur(a) - start(a))]);
                    if n <= 0, continue; end
                    S = obj.crossMove(m, a, dirn * n, tgt, M.u(a, :), c);
                    if obj.halted(), break; end
                    % what one step of this direction does on the camera
                    if S.moved ~= 0 && abs(S.pxMoved) >= 2
                        M.k(a, 1 + (S.moved < 0)) = abs(S.pxMoved / S.moved);
                        if norm(S.dc) >= 2
                            un = sign(S.moved) * S.dc / norm(S.dc);
                            M.u(a, :) = (M.u(a, :) + un) / norm(M.u(a, :) + un);
                        end
                    end
                    obj.models.(key) = M;
                    c = S.cEnd;
                    if S.crossed
                        % back by what it went past: those steps' angle, in the other direction
                        over = (c - tgt) * M.u(a, :)';
                        nOver = round(abs(over) / max(M.k(a, 1 + (dirn < 0)), eps));
                        if nOver > 0
                            d = [0 0]; d(a) = m.stepsForAngle(a, -m.angleForSteps(a, dirn * nOver));
                            obj.stage(sprintf('%s %s: back %+d steps (it went %.1f px past the centre)', m.name, ...
                                ifelse(a == 1, 'x', 'y'), d(a), abs(over)));
                            if obj.moveLive(m, d), break; end
                            obj.settle(obj.o.settle_s);
                        end
                        [c, q] = obj.cam.spotAuto(obj.o.nAvg);
                        if ~obj.usable(c, q), break; end
                    end
                end
            end
            if obj.halted()
                r = struct('ok', false, 'finalDist', NaN, 'reason', 'stopped', 'moved', m.getPosition() - start, ...
                    'spot', [NaN NaN], 'stuck', false);
                return
            end
            r = obj.steer(m, tgt, 'xy');                      % the last px: small camera-guided moves
            r.moved = m.getPosition() - start;
        end

        function M = modelOf(obj, key)
            if isfield(obj.models, key), M = obj.models.(key); else, M = struct('u', nan(2, 2), 'k', nan(2, 2)); end
        end

        function [M, c, ok] = probeAxis(obj, m, a, M, c)
            % +200, -200, -200 steps on axis a: which way it moves the spot
            % and how far per step (as steer's probe); none moves it: fatal
            ok = false;
            p0 = m.getPosition();
            for s = [1 -1 -1] * 200
                d = [0 0]; d(a) = s;
                if obj.moveLive(m, d), return; end
                obj.settle(obj.o.settle_s);
                [cn, qn] = obj.cam.spotAuto(obj.o.nAvg);
                if ~obj.usable(cn, qn), continue; end
                dc = cn - c; c = cn;
                if norm(dc) >= 0.5
                    M.u(a, :) = sign(s) * dc / norm(dc);
                    M.k(a, :) = norm(dc) / abs(s);
                    ok = true;
                    return
                end
            end
            reason = sprintf('%s %s does not move the spot (3 probe moves of 200 steps)', m.name, ifelse(a == 1, 'x', 'y'));
            obj.fatal = sprintf(['%s: it moved %s steps without moving the spot. The actuator is probably not pushing ' ...
                'the mirror (a loose screw, or not touching the mount). Stopped'], reason, mat2str(m.getPosition() - p0));
            obj.say(sprintf('%s IS NOT MOVING THE SPOT: STOPPED', upper(m.name)), {[upper(obj.fatal(1)) obj.fatal(2:end) '.']}, 'alert');
        end

        function S = crossMove(obj, m, a, n, tgt, u, c0)
            % One move of n steps on axis a of mirror m, every camera picture
            % looked at; the mirror is stopped as soon as the spot has crossed
            % tgt along u (or comes near the camera edge, or is lost, or the
            % counter runs while the spot stays: stuck = fatal).
            S = struct('crossed', false, 'moved', 0, 'pxMoved', 0, 'dc', [0 0], 'cEnd', c0, 'why', '');
            dirn = sign(n);
            nm = sprintf('%s %s', m.name, ifelse(a == 1, 'x', 'y'));
            obj.stage(sprintf('%s %+d: one move towards the centre, stopped once the spot has passed it', nm, n));
            p = m.getPosition(); cur = p(a);
            d = [0 0]; d(a) = n;
            obj.cam.streamStart(16);
            endStream = onCleanup(@() obj.cam.streamStop());
            tStart = tic; tCheck = tic;
            m.startMoveBy(d);
            moving = true; tEnd = []; nGone = 0; dCam0 = NaN; cLast = c0; nPic = 0;
            cs = c0;
            timeout = abs(n) / 20 + 15;
            while true
                if toc(tCheck) > 1, tCheck = tic; halt = obj.stopping('now'); else, halt = obj.stopAsked(); end
                if halt, m.stop(); S.why = 'STOP'; break; end
                [img, info] = obj.cam.streamNext();
                if moving && ~m.isMoving(), moving = false; tEnd = tic; end
                if ~info.stale
                    [cc, okk, q] = obj.locate(img, cLast);
                    obj.showLive(img, cc, q, info);
                    if okk
                        nGone = 0; cLast = cc; cs(end + 1, :) = cc; %#ok<AGROW>
                        nPic = nPic + 1;
                        if (tgt - cc) * u' * dirn <= 0
                            m.stop(); S.crossed = true; S.why = 'it passed the centre'; break
                        end
                        dCam = obj.camEdgeDist(cc);
                        if isnan(dCam0), dCam0 = dCam; end
                        if dCam < obj.o.camMargin_px && dCam < dCam0 - 5
                            m.stop(); S.why = 'the spot came to the camera edge'; break
                        end
                        if mod(nPic, 10) == 0                      % stuck: the counter runs, the spot does not move
                            pp = m.getPosition();
                            if abs(pp(a) - cur) >= obj.o.stuckSteps && max(sqrt(sum((cs - c0) .^ 2, 2))) < obj.o.stuckPx
                                m.stop();
                                obj.fatal = sprintf(['%s is not moving the spot: its counter went %+d steps but the spot ' ...
                                    'moved only %.1f px. The actuator is probably not pushing the mirror (a loose screw, ' ...
                                    'or not touching the mount). Stopped; nothing was moved back'], nm, pp(a) - cur, ...
                                    max(sqrt(sum((cs - c0) .^ 2, 2))));
                                obj.say(sprintf('%s IS NOT MOVING THE SPOT: STOPPED', upper(nm)), ...
                                    {[upper(obj.fatal(1)) obj.fatal(2:end) '.']}, 'alert');
                                S.why = obj.fatal; break
                            end
                        end
                    else
                        nGone = nGone + 1;
                        if nGone >= 15, m.stop(); S.why = 'the spot was lost'; break; end
                    end
                end
                if ~moving && toc(tEnd) > 0.15, S.why = 'the move ended before the centre'; break; end
                if toc(tStart) > timeout, m.stop(); S.why = sprintf('the move took longer than %.0f s', timeout); break; end
            end
            % a stopped cube coasts for a moment (pictures meanwhile)
            t1 = tic;
            while toc(t1) < ifelse(m.controller.isDummy, 0.15, 0.35) && ~strcmp(S.why, 'STOP')
                [img, info] = obj.cam.streamNext();
                if ~info.stale
                    [cc, okk, q] = obj.locate(img, cLast);
                    if okk, cLast = cc; end
                    obj.showLive(img, cc, q, info);
                end
            end
            clear endStream
            if ~obj.halted()
                [cE, qE] = obj.cam.spotAuto(obj.o.nAvg);
                if obj.usable(cE, qE), cLast = cE; end
            end
            S.cEnd = cLast;
            p = m.getPosition(); S.moved = p(a) - cur;
            S.dc = S.cEnd - c0; S.pxMoved = S.dc * u';
            obj.note('%s %+d of %+d steps in one move (%s): the spot %+.1f px along the axis, %.1f px from the target', ...
                nm, S.moved, n, S.why, S.pxMoved, norm(S.cEnd - tgt));
        end

        function [c, ok, q] = locate(obj, img, cc)
            % the spot in a recorded picture, from the cut-out around cc
            [crop, org] = obj.cutOut(img, cc);
            [cq, q] = ThorlabsCamera.spotCentroid(crop, false, obj.fullRaw * obj.sc^2);
            if ~q.ok && startsWith(q.msg, 'spot within'), q.ok = true; end   % the cut-out's border, not the sensor's
            c = obj.sc * (cq + org - 1) - (obj.sc - 1) / 2;
            ok = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
        end

        function showLive(obj, img, c, q, info)
            % a recorded picture to the window (it draws a few per second)
            if isempty(obj.cam.onSpot), return; end
            ex = info.exposure_ms; if ~isfinite(ex), ex = obj.cam.exposure_ms; end
            q.exposure_ms = ex; q.bayer = obj.cam.bayer;
            try, obj.cam.onSpot(img, c, q); catch, end
        end

        % ---------------- the overshoot of a round ----------------
        function ex = overshootFor(obj, R, axr, r, m)
            % How far past this round's middle m (px along the sweep) the far
            % mirror goes. Each round closes a share q of the way that is
            % still to go (the near mirror's re-centring pulls the middle
            % back): last round the middle was m1 and the far went g1 (past
            % it too, if it overshot), so q = (|m1| - |m|) / |g1| and the
            % whole way still to go is |m| / q. The far goes overshootDamp of
            % the part past the middle, at most overshootMax x |m|, and never
            % past where this sweep saw the spot (less 5% of its width).
            % Only on a middle (not "brightest"), the same way as last round,
            % in the round right after it, and not when already aligned.
            ex = 0;
            if ~obj.o.overshoot || ~strcmp(R.answer, 'middle') || R.done || ~isfinite(m) || m == 0, return; end
            P = obj.drift.(axr);
            if isempty(P) || P.round ~= r - 1 || sign(P.m) ~= sign(m) || P.g == 0, return; end
            a1 = abs(P.m); a2 = abs(m); g1 = abs(P.g);
            q = (a1 - a2) / g1;                       % the share of the way one round closes
            if q >= 1, return; end                    % (closing fast, or last round went too far)
            if q <= 0
                want = obj.o.overshootMax * a2;       % not closing at all: the most
            else
                want = obj.o.overshootDamp * (a2 / q - a2);
            end
            extra = min(want, obj.o.overshootMax * a2);
            good = obj.rec.ok & ~obj.rec.sat & isfinite(obj.rec.s);
            if nnz(good) < 3, return; end
            s = obj.rec.s(good);
            w = max(s) - min(s);
            if m > 0, lim = max(s) - 0.05 * w; else, lim = -min(s) - 0.05 * w; end
            extra = min(extra, lim - a2);
            if extra < 0.5, return; end
            ex = sign(m) * extra;
            obj.note(['overshoot %s: the middle was %+.1f px last round (the far went %+.1f px), %+.1f px now: ' ...
                'each round closes %.0f%% of the way, about %.1f px still to come; going %+.1f px past the middle'], ...
                axr, P.m, P.g, m, 100 * max(q, 0), ifelse(q > 0, a2 / max(q, eps) - a2, Inf), ex);
        end

        % ---------------- the walk: far and near of one axis together ----------------
        function W = walkWanted(obj, rounds, axr, r)
            % After round r: does axis axr close in too slowly? Yes when in
            % rounds r-1 and r the far mirror went the same way on it, the
            % near mirror went back the same way each time, and at that pace
            % (the brightest point's distance shrinking by rho a round) more
            % than walkRounds rounds would still be needed. W = [] = no;
            % else the walk's plan (and why).
            W = [];
            if r < 2 || r - obj.walkedAt.(axr) < 2 || isempty(rounds), return; end
            rn = [rounds.round];
            isAx = [rounds.axis] == axr & strcmp({rounds.mode}, 'align');
            A = rounds(find(isAx & rn == r - 1, 1));
            B = rounds(find(isAx & rn == r, 1));
            if isempty(A) || isempty(B), return; end
            nA = centreOf(r - 1); nB = centreOf(r);
            fA = A.farGo; fB = B.farGo;
            if ~all(isfinite([fA fB nA nB])) || fA == 0 || fB == 0 || ~any(nB), return; end
            % the far the same way both rounds, and the near back the same
            % way both times (its x and y together: its axes need not be
            % parallel to the far mirror's)
            if sign(fA) ~= sign(fB) || dot(nA, nB) <= 0, return; end
            if isfinite(A.goFrac) && isfinite(B.goFrac) && A.goFrac > 0
                rho = B.goFrac / A.goFrac;
            else
                rho = abs(fB) / abs(fA);
            end
            g = B.goFrac;
            if ~isfinite(g), g = 1; end
            if rho >= 0.95
                nLeft = Inf;
            elseif g <= obj.o.doneFrac
                nLeft = 0;
            else
                nLeft = log(obj.o.doneFrac / g) / log(rho);
            end
            if nLeft <= obj.o.walkRounds, return; end
            % the way still to go (far steps): each round closes 1 - rho of
            % it; the walk takes it in about four moves, then goes on past
            if rho < 0.95, T = abs(fB) * rho / (1 - rho); else, T = 19 * abs(fB); end
            W = struct('farDir', sign(fB), 'farStep', min(obj.o.walkMaxStep, max(obj.o.walkMinStep, round(T / 4))), ...
                'rho', rho, 'nLeft', nLeft, 'T', T, 'why', '');
            W.why = sprintf(['the rounds close in slowly on %s: %s went %+d, then %+d steps, and %s %s, then %s back - ' ...
                'only %.0f%% closer a round, %s more rounds at this pace (about %d steps still to go)'], axr, obj.far.name, ...
                fA, fB, obj.near.name, mat2str(nA), mat2str(nB), 100 * (1 - min(rho, 1)), ifelse(isinf(nLeft), 'no end in', ...
                sprintf('about %d', ceil(nLeft))), round(T));

            function n = centreOf(rr)
                % the near mirror's re-centring steps [x y] in round rr
                n = [NaN NaN];
                k = find(rn == rr & strcmp({rounds.mode}, 'align'));
                for j = k
                    cs = rounds(j).centreSteps;
                    if all(isfinite(cs)), n = cs; end
                end
            end
        end

        function Wk = walkAxis(obj, axr, W, r)
            % The walk on axis axr: the far mirror moves W.farStep steps the
            % way the rounds kept going, then the near mirror puts the spot
            % back on the target in one move (from its camera model; the
            % small moves only if that missed by more than walkTol_px). Like a
            % sweep it goes on PAST the brightest point: it stops once two
            % moves in a row are clearly darker than the brightest (walkDrop,
            % or 3x the noise), or after walkPatience moves without getting
            % brighter. Then both go back to the peak (a parabola through the
            % points around the brightest; the far by the same angle, the
            % near re-centres) and the rounds go on.
            ai = 1 + (axr == 'y');
            obj.ax = axr; obj.axi = ai;
            Wk = struct('axis', axr, 'round', r, 'moves', 0, 'best', 0, 'peak', NaN, 'step', W.farDir * W.farStep, ...
                'gain', 0, 'farSteps', 0, 'why', W.why, 'endWhy', '');
            keyN = matlab.lang.makeValidName([obj.near.name '_xy']);
            M = obj.modelOf(keyN);
            if any(isnan(M.u(:)))
                obj.note('walk %s: not started (%s has no camera model yet)', axr, obj.near.name);
                Wk.endWhy = 'not started'; return
            end
            obj.walkedAt.(axr) = r;
            obj.drift.(axr) = [];                         % (the next round's overshoot starts afresh)
            hdr = sprintf('WALK %s', axr);
            F = W.farDir * W.farStep;
            obj.chipWalk(axr, 'now');
            obj.say(sprintf('%s  |  %s and %s walk together', hdr, obj.far.name, obj.near.name), ...
                {sprintf('Switching to the walk: %s.', W.why), sprintf(['%s %s moves %+d steps at a time and %s puts ' ...
                'the spot back after each; past the brightest point until clearly darker, then back to the peak and on with the rounds.'], ...
                obj.far.name, axr, F, obj.near.name)}, 'walk');
            obj.note('==== WALK %s (after round %d): %s ====', axr, r, W.why);
            obj.ui.walkStart(struct('axis', axr, 'far', obj.far.name, 'near', obj.near.name, 'round', r));
            p0 = obj.far.getPosition();
            L0 = obj.measureLight();
            if ~L0.ok || ~(L0.b > 0)
                Wk.endWhy = 'no usable spot to start from';
            else
                best = L0.b; bestK = 0; nWorse = 0;
                dropTol = max(obj.o.walkDrop, 3 * max(L0.sigma / L0.b, 0));
                steps = zeros(0, 1); bPct = zeros(0, 1); bs = zeros(0, 1);
                farSum = 0; pxSum = 0;
                why = sprintf('%d moves (the most allowed)', obj.o.walkMaxMoves);
                for k = 1:obj.o.walkMaxMoves
                    if obj.halted(), why = 'stopped'; break; end
                    obj.say(sprintf('%s  |  move %d: %s %s %+d, then %s re-centres', hdr, k, obj.far.name, axr, F, ...
                        obj.near.name), {});
                    obj.stage(sprintf('walk %s, move %d: %s %s %+d steps', axr, k, obj.far.name, axr, F));
                    [c0, q0] = obj.cam.spot(obj.o.nAvg);
                    d = [0 0]; d(ai) = F;
                    if obj.moveLive(obj.far, d), why = 'stopped'; break; end
                    obj.settle(obj.o.settle_s);
                    [c1, q1] = obj.cam.spotAuto(obj.o.nAvg);
                    if ~obj.usable(c1, q1), why = sprintf('the spot was lost (%s)', q1.msg); break; end
                    if obj.usable(c0, q0)                         % stuck far: the counter runs, the spot does not move
                        farSum = farSum + abs(F); pxSum = pxSum + norm(c1 - c0);
                        if farSum >= obj.o.stuckSteps && pxSum < obj.o.stuckPx
                            obj.fatal = sprintf(['%s %s is not moving the spot: its counter went %+d steps in the walk but ' ...
                                'the spot moved only %.1f px. The actuator is probably not pushing the mirror (a loose ' ...
                                'screw, or not touching the mount). Stopped; nothing was moved back'], obj.far.name, axr, ...
                                k * F, pxSum);
                            obj.say(sprintf('%s %s IS NOT MOVING THE SPOT: STOPPED', upper(obj.far.name), upper(axr)), ...
                                {[upper(obj.fatal(1)) obj.fatal(2:end) '.']}, 'alert');
                            why = obj.fatal; break
                        end
                    end
                    % the near mirror: the spot back on the target in one move (its model)
                    nn = obj.nearSteps(M, obj.target - c1);
                    if all(isfinite(nn)) && any(nn ~= 0)
                        obj.stage(sprintf('walk %s, move %d: %s %s steps', axr, k, obj.near.name, mat2str(nn)));
                        if obj.moveLive(obj.near, nn), why = 'stopped'; break; end
                        obj.settle(obj.o.settle_s);
                    end
                    L = obj.measureLight();
                    if L.ok && norm(L.c - obj.target) > obj.o.walkTol_px      % the model was off: the small moves
                        obj.steer(obj.near, obj.target, 'xy');
                        M = obj.modelOf(keyN);
                        if obj.halted(), why = 'stopped'; break; end
                        L = obj.measureLight();
                    end
                    if ~L.ok, why = 'the spot was lost'; break; end
                    b = L.b;
                    steps(k, 1) = k * F; bPct(k, 1) = 100 * b / L0.b; bs(k, 1) = b;
                    Wk.moves = k;
                    if b > best * (1 + obj.o.minGain / 2), best = b; bestK = k; nWorse = 0; else, nWorse = nWorse + 1; end
                    obj.ui.walkPoints(struct('steps', steps, 'bPct', bPct, 'best', bestK, 'n', k, 'axis', axr, 'b', b));
                    obj.note('walk %s move %d: %s %s %+d, %s %s: brightness %.5g (%+.2f%% of the start; brightest %+.2f%% at move %d)', ...
                        axr, k, obj.far.name, axr, F, obj.near.name, mat2str(nn), b, 100 * (b / L0.b - 1), ...
                        100 * (best / L0.b - 1), bestK);
                    if k >= 2 && all(bs(k - 1:k) < best * (1 - dropTol))   % (two in a row: not one noisy picture)
                        why = sprintf('%.1f%% darker than at move %d (two moves in a row): past the brightest point', ...
                            100 * (1 - mean(bs(k - 1:k)) / best), bestK);
                        break
                    end
                    if nWorse >= obj.o.walkPatience
                        why = sprintf('no brighter for %d moves', nWorse);
                        break
                    end
                end
                % back to the peak: the far by the same angle, then the near re-centres
                xPeak = obj.walkPeak([0; steps], [L0.b; bs], bestK + 1);
                nBack = Wk.moves * F - xPeak;
                Wk.peak = xPeak;
                if ~obj.halted() && abs(nBack) >= 1
                    back = [0 0]; back(ai) = obj.far.stepsForAngle(ai, -obj.far.angleForSteps(ai, round(nBack)));
                    obj.note('walk %s: the peak is at %+d far steps (brightest measured: move %d, %+d): back %+d steps', ...
                        axr, round(xPeak), bestK, bestK * F, back(ai));
                    obj.say(sprintf('%s  |  back to the peak (%+d steps from the start)', hdr, round(xPeak)), {});
                    obj.stage(sprintf('walk %s: %s %s %+d steps back', axr, obj.far.name, axr, back(ai)));
                    if ~obj.moveLive(obj.far, back)
                        obj.settle(obj.o.settle_s);
                        obj.recentre();
                    end
                end
                Wk.best = bestK; Wk.endWhy = why;
                if ~obj.halted()
                    Lend = obj.measureLight();
                    Wk.gain = Lend.b / L0.b - 1;
                end
            end
            p1 = obj.far.getPosition();
            Wk.farSteps = p1(ai) - p0(ai);
            obj.note('==== WALK %s ended (%s): %d moves, brightness %+.1f%%, %s %s %+d steps net: back to the rounds ====', ...
                axr, Wk.endWhy, Wk.moves, 100 * Wk.gain, obj.far.name, axr, Wk.farSteps);
            obj.ui.walkEnd(struct('round', r, 'axis', axr, 'gainPct', 100 * Wk.gain));
            obj.chipWalk(axr, 'done', sprintf('%+.1f%%', 100 * Wk.gain));
            if ~obj.halted()
                obj.say(sprintf('%s  |  done: back to the rounds', hdr), {sprintf(['Walk %s ended (%s): brightness ' ...
                    '%+.1f%% after %d moves. Back to the rounds.'], axr, Wk.endWhy, 100 * Wk.gain, Wk.moves)}, 'run');
            end
        end

        function xp = walkPeak(~, x, b, iBest)
            % the walk's peak (far steps from its start): a parabola through
            % the brightest point and up to two on each side; the brightest
            % point itself if that has no top inside them
            xp = x(iBest);
            k = max(1, iBest - 2):min(numel(x), iBest + 2);
            if numel(k) < 3 || numel(unique(x(k))) < 3, return; end
            sc = max(abs(x(k))); if sc == 0, return; end
            p = polyfit(x(k) / sc, b(k) / max(b(k)), 2);
            if p(1) >= 0, return; end                     % (no top)
            t = -p(2) / (2 * p(1)) * sc;
            if t >= min(x(k)) && t <= max(x(k)), xp = t; end
        end

        function n = nearSteps(~, M, dpx)
            % near-mirror steps [x y] that move the spot by dpx (camera px),
            % from its camera model (+ and - steps differ); NaN if unknown
            n = [NaN NaN];
            kAvg = mean(M.k, 2, 'omitnan');
            if any(~isfinite(kAvg)) || any(isnan(M.u(:))), return; end
            A = [M.u(1, :)' * kAvg(1), M.u(2, :)' * kAvg(2)];
            if rcond(A) < 1e-6, return; end
            v = A \ dpx(:);
            for it = 1:2                                  % the step size of the direction each axis goes
                kk = [M.k(1, 1 + (v(1) < 0)), M.k(2, 1 + (v(2) < 0))];
                kk(~isfinite(kk)) = kAvg(~isfinite(kk));
                A = [M.u(1, :)' * kk(1), M.u(2, :)' * kk(2)];
                v = A \ dpx(:);
            end
            n = round(v');
        end

        function r = steer(obj, m, tgt, axesStr)
            % Moves mirror m until the spot is at tgt (camera px), one axis at a
            % time. Learns which way each axis moves the spot and how far per +
            % and per - step from its own moves (first time: three probe moves),
            % aims at tol/2, success = within tol. Neither the counter nor the
            % step size is trusted: the camera decides.
            tol = obj.o.centreTol_px;
            chunk = min(1000, m.maxSingleMove);
            maxNet = 2 * obj.o.maxSteps + 1000;
            key = matlab.lang.makeValidName([m.name '_' axesStr]);
            if isfield(obj.models, key), M = obj.models.(key); else, M = struct('u', nan(2, 2), 'k', nan(2, 2)); end
            start = m.getPosition();
            axisList = find(ismember('xy', axesStr));
            nMoves = 0;
            reason = '';
            [c, q] = obj.cam.spotAuto(obj.o.nAvg);
            d = norm(c - tgt);
            if ~obj.usable(c, q)
                reason = ['spot not usable: ' q.msg];
            elseif isscalar(axisList)
                reason = searchAxis(axisList, inf);
            else
                for pass = 1:8
                    stopAll = false;
                    for a = axisList
                        if d <= tol / 2, break; end
                        [reason, stopAll] = searchAxis(a, 10);
                        if stopAll, break; end
                    end
                    if stopAll || d <= tol / 2, break; end
                end
            end
            [c, q] = obj.cam.spotAuto(obj.o.nAvg);
            if obj.usable(c, q), d = norm(c - tgt); end
            obj.models.(key) = M;
            r = struct('ok', obj.usable(c, q) && d <= tol, 'finalDist', d, 'reason', reason, 'moved', m.getPosition() - start, ...
                'spot', c);
            r.stuck = contains(reason, 'moves the spot as expected') || contains(reason, 'does not move the spot');
            if r.stuck && isempty(obj.fatal)
                obj.fatal = sprintf(['%s: it moved %s steps without moving the spot. The actuator is probably not pushing ' ...
                    'the mirror (a loose screw, or not touching the mount). Stopped'], reason, mat2str(r.moved));
                obj.say(sprintf('%s IS NOT MOVING THE SPOT: STOPPED', upper(m.name)), {[upper(obj.fatal(1)) obj.fatal(2:end) '.']}, 'alert');
            end

            function [why, stopAll] = searchAxis(a, cap)
                why = ''; stopAll = false;
                if isnan(M.u(a, 1))
                    [why, stopAll] = probe(a);
                    if stopAll, return; end
                end
                gain = 1; odd = 0; ePrev = NaN; bestD = d; sinceBest = 0; nHere = 0;
                while true
                    ua = M.u(a, :);
                    e = (tgt - c) * ua';
                    if abs(e) <= tol / 2, return; end
                    if nHere >= cap, return; end
                    if sinceBest >= 8, why = 'stopped improving'; return; end
                    if ~isnan(ePrev)
                        if sign(e) ~= sign(ePrev), gain = max(gain / 2, 0.2); else, gain = min(1, gain * 1.25); end
                    end
                    ePrev = e;
                    k = M.k(a, 1 + (e < 0));
                    n = round(gain * e / k);
                    n = max(-chunk, min(chunk, n));
                    if n == 0, n = sign(e); end
                    [ok, why, stopAll, dc] = doMove(a, n, false);
                    if ~ok, return; end
                    moved = dc * ua';
                    expected = n * k;
                    if abs(expected) >= 1 && moved / expected < 0.2
                        odd = odd + 1;
                        if odd >= 3
                            why = sprintf('%s %s no longer moves the spot as expected (3 moves in a row)', m.name, ifelse(a == 1, 'x', 'y'));
                            stopAll = true; return
                        end
                    else
                        odd = 0;
                    end
                    nHere = nHere + 1;
                    if abs(moved) >= 0.5 && sign(moved) == sign(n)
                        j = 1 + (n < 0);
                        M.k(a, j) = min(max(moved / n, M.k(a, j) / 4), 4 * M.k(a, j));
                    end
                    if norm(dc) >= 2 && sign(moved) == sign(n)
                        un = sign(n) * dc / norm(dc);
                        M.u(a, :) = (ua + un) / norm(ua + un);
                    end
                    if d < bestD - 0.05, bestD = d; sinceBest = 0; else, sinceBest = sinceBest + 1; end
                end
            end

            function [why, stopAll] = probe(a)
                % +200, -200, -200 steps: which way this axis moves the spot
                why = ''; stopAll = false;
                for s = [1 -1 -1] * 200
                    [ok, why, stopAll, dc] = doMove(a, s, true);
                    if stopAll, return; end
                    if ~ok, continue; end
                    if norm(dc) >= 0.5
                        M.u(a, :) = sign(s) * dc / norm(dc);
                        M.k(a, :) = norm(dc) / abs(s);
                        return
                    end
                end
                why = sprintf('%s %s does not move the spot (3 probe moves of 200 steps)', m.name, ifelse(a == 1, 'x', 'y'));
                stopAll = true;
            end

            function [ok, why, stopAll, dc] = doMove(a, n, soft)
                ok = false; why = ''; stopAll = false; dc = [0 0];
                unit = [0 0]; unit(a) = 1;
                if obj.stopping('now'), why = 'STOP'; stopAll = true; return; end
                if nMoves >= 150, why = '150 moves made'; stopAll = true; return; end
                cur = m.getPosition();
                if abs(cur(a) + n - start(a)) > maxNet
                    why = sprintf('the next move would take it more than %d steps from where it started', maxNet);
                    stopAll = true; return
                end
                obj.moveLive(m, n * unit);
                nMoves = nMoves + 1;
                obj.settle(obj.o.settle_s);
                [cn, qn] = obj.cam.spotAuto(obj.o.nAvg);
                if ~obj.usable(cn, qn)
                    obj.moveLive(m, -n * unit);
                    obj.settle(obj.o.settle_s);
                    why = ['spot not usable: ' qn.msg ' (the move was undone)'];
                    [cb, qb] = obj.cam.spotAuto(obj.o.nAvg);
                    if obj.usable(cb, qb), c = cb; d = norm(cb - tgt); end
                    stopAll = ~soft || ~obj.usable(cb, qb);
                    return
                end
                dc = cn - c;
                c = cn;
                d = norm(cn - tgt);
                ok = true;
            end
        end

        function stopped = moveLive(obj, m, d)
            % a move (in pieces of at most 1000 steps), camera frames shown while
            % it runs; STOP stops the mirror at once
            stopped = false;
            chunk = min(1000, m.maxSingleMove);
            d = round(d);
            while any(d ~= 0)
                if obj.stopping('now'), stopped = true; return; end
                p = sign(d) .* min(abs(d), chunk);
                m.startMoveBy(p);
                while m.isMoving()
                    obj.cam.spot(1);
                    if obj.stopping('now')
                        m.stop(); stopped = true; return
                    end
                end
                d = d - p;
            end
        end

        function settle(obj, sec)
            t0 = tic;
            while toc(t0) < sec
                obj.cam.spot(1);
                if obj.stopping('now'), return; end
            end
        end

        % ---------------- brightness ----------------
        function L = measureLight(obj)
            % brightness per ms of exposure: mean and its standard error over
            % nLight frames (from the cut-out around the spot, as for the
            % recorded frames); exposure shortened first if the camera saturates
            L = struct('b', NaN, 'sigma', NaN, 'exposure_ms', NaN, 'c', [NaN NaN], 'ok', false, 'ring', NaN);
            [v, cs, nSat, ok, ring] = lightFrames();
            if nSat > 0 && ~obj.satAccept
                obj.cam.autoExpose(obj.o.exposurePeak);
                [v, cs, nSat, ok, ring] = lightFrames();
                if nSat > 0                                     % still: the shortest exposure?
                    was = obj.cam.exposure_ms;
                    obj.cam.setExposure(was / 2);
                    if obj.cam.exposure_ms >= was, obj.atShortest(); else, [v, cs, ~, ok, ring] = lightFrames(); end
                end
            end
            L.b = mean(v); L.sigma = std(v) / sqrt(numel(v));
            L.exposure_ms = obj.cam.exposure_ms;
            L.ok = any(ok);
            if L.ok, L.c = mean(cs(ok, :), 1); else, L.c = cs(end, :); end
            L.ring = ring;

            function [v, cs, nSat, ok, ring] = lightFrames()
                n = obj.o.nLight;
                v = zeros(n, 1); cs = NaN(n, 2); ok = false(n, 1); nS = zeros(n, 1);
                for k = 1:n
                    [c, q, img] = obj.cam.spot(1);
                    ok(k) = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
                    cc = c; if ~ok(k), cc = obj.lastC; end
                    crop = obj.cutOut(img, cc);
                    [~, qc] = ThorlabsCamera.spotCentroid(crop, false, obj.fullRaw * obj.sc^2);
                    v(k) = qc.total / obj.cam.exposure_ms;
                    cs(k, :) = c;
                    nS(k) = nnz(img >= 0.98 * obj.fullRaw);
                    if obj.stopping('now'), v = v(1:k); cs = cs(1:k, :); ok = ok(1:k); nS = nS(1:k); break; end
                end
                nSat = round(mean(nS));
                [~, q] = obj.cam.spot(obj.o.nAvg);
                ring = q.ringEven;
                if ~isfinite(ring), ring = 1; end
                if any(ok), obj.lastC = mean(cs(ok, :), 1); end
            end
        end

        % ---------------- lasers ----------------
        function ok = reachLasers(obj)
            ok = ~isempty(obj.lasersObj) && ~isempty(obj.lasersWas);
            if ok, return; end
            try
                if isempty(obj.lasersObj), obj.lasersObj = stedLasers(); end
                L = obj.lasersObj;
                obj.lasersWas = struct('green', logical(L.isOn('green')), 'sted', logical(L.isOn('sted')));
                if isfield(L, 'fresh') && L.fresh, obj.lasersWas = struct('green', false, 'sted', true); end
                ok = true;
            catch err
                obj.fatal = sprintf('the lasers could not be reached (%s)', err.message);
                ok = false;
            end
        end

        function setLasers(obj, green, sted)
            % off first, then on (never both on in between)
            L = obj.lasersObj;
            if ~green, L.set('green', false); end
            if ~sted, L.set('sted', false); end
            if green, L.set('green', true); end
            if sted, L.set('sted', true); end
            t0 = tic;
            while toc(t0) < obj.o.greenSettle_s, obj.cam.spot(1); end
        end

        function restoreLasers(obj)
            if isempty(obj.lasersWas), return; end
            try
                obj.lasersObj.set('green', obj.lasersWas.green);
                obj.lasersObj.set('sted', obj.lasersWas.sted);
            catch
            end
        end

        function [ok, msg] = greenCheck(obj)
            % STED AOM off, green on: is the green spot green and on the target?
            % If not, the camera stays live with the green on until "Check green
            % again" finds it right (or STOP). Then green off, STED AOM on.
            hdr = 'GREEN LASER  |  is the green spot on the target?';
            obj.say(hdr, {'The STED AOM goes off and the green laser on, to see where the green spot is.', ...
                sprintf('It must be green and within %.1f px of the target; if not, no alignment.', obj.o.greenTol_px)});
            obj.stage('green laser check');
            ok = false;
            if ~obj.reachLasers(), msg = obj.fatal; obj.fatal = ''; return; end
            try, obj.setLasers(true, false); catch err, msg = ['the green laser could not be switched on: ' err.message]; return; end
            [ok, msg] = judge();
            if ~ok
                obj.ui.greenFix(true, msg);
                while ~ok
                    obj.say(hdr, {['NOT YET: ' msg '.'], 'Fix the green laser while watching the camera (the green + is the target), then press "Check green again". STOP = no alignment.'}, 'ask');
                    a = '';
                    while isempty(a)
                        obj.cam.spotAuto(1);
                        a = obj.ui.greenFixPoll();
                        if obj.stopping('now'), a = 'stop'; end
                    end
                    if strcmp(a, 'stop'), msg = [msg '; stopped while fixing it']; break; end
                    [ok, msg] = judge();
                end
                obj.ui.greenFix(false, '');
            end
            try, obj.setLasers(false, true); catch err, ok = false; msg = ['the STED AOM could not be switched back on: ' err.message]; end
            obj.cam.autoExpose(obj.o.exposurePeak);
            obj.say(hdr, {[upper(msg(1)) msg(2:end) ifelse(ok, ': OK. Green off, STED AOM on: the alignment starts.', '.')]});
            obj.note('green check: %s', msg);

            function [ok, msg] = judge()
                ok = false;
                obj.cam.autoExpose(obj.o.exposurePeak);
                [c, q, img] = obj.cam.spot(obj.o.nAvg);
                found = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
                if ~found, msg = sprintf('no green spot seen (%s)', q.msg); return; end
                if numel(obj.cam.bayer) == 4
                    col = ThorlabsCamera.spotColour(img, obj.cam.bayer, c, max(8, 2.5 * q.radius));
                    if col.greenRatio < obj.o.greenMinRatio
                        msg = sprintf(['the spot is not green (green only %.1fx the brighter of red / blue): the green ' ...
                            'laser may be off or the STED AOM still on'], col.greenRatio);
                        return
                    end
                end
                dist = norm(c - obj.target);
                if dist > obj.o.greenTol_px
                    msg = sprintf('the green spot is %.1f px from the target (x %+.1f, y %+.1f; limit %.1f px)', ...
                        dist, c - obj.target, obj.o.greenTol_px);
                else
                    ok = true;
                    msg = sprintf('the green spot is %.2f px from the target (limit %.1f px)', dist, obj.o.greenTol_px);
                end
            end
        end

        function V = greenVsSted(obj)
            % after aligning: how far apart are the green and the STED spot centres?
            V = struct('msg', '', 'dist', NaN, 'd', [NaN NaN]);
            [cS, qS] = obj.cam.spot(obj.o.nAvg);
            if ~qS.ok || ~obj.reachLasers(), V.msg = 'Green vs STED: not measured.'; obj.fatal = ''; return; end
            obj.say('GREEN vs STED  |  how far apart are the two spots?', {'STED AOM off, green on, to see where the green spot is.'});
            try
                obj.setLasers(true, false);
                exS = obj.cam.exposure_ms;
                obj.cam.autoExpose(obj.o.exposurePeak);
                [cG, qG] = obj.cam.spot(obj.o.nAvg);
                obj.setLasers(false, true);
                obj.cam.setExposure(exS);
            catch err
                V.msg = ['Green vs STED: the lasers could not be switched (' err.message ').'];
                return
            end
            if ~((qG.ok || startsWith(qG.msg, 'saturated')) && all(isfinite(cG)))
                V.msg = sprintf('Green vs STED: no green spot seen (%s).', qG.msg); return
            end
            V.d = cG - cS; V.dist = norm(V.d);
            V.msg = sprintf('The green and STED spot centres are %.2f px apart (green minus STED: x %+.2f, y %+.2f px).', V.dist, V.d);
        end

        function S = lookLaser(obj, which)
            % green on red: one laser on, the other off; where is its spot?
            S = struct('ok', false, 'spot', [NaN NaN], 'msg', '');
            obj.say(sprintf('GREEN ON RED  |  looking at the %s spot', which), ...
                {sprintf('Switching the lasers (green %s, STED AOM %s) and setting the exposure.', ...
                ifelse(strcmp(which, 'green'), 'on', 'off'), ifelse(strcmp(which, 'red'), 'on', 'off'))});
            try
                obj.setLasers(strcmp(which, 'green'), strcmp(which, 'red'));
            catch err
                S.msg = ['the lasers could not be switched: ' err.message]; return
            end
            for it = 1:8                                 % automatic exposure, never above maxExposure_ms
                [~, ~, im] = obj.cam.spot(1);
                v = sort(double(im(:)), 'descend');
                pk = (v(5) - median(double(im(:)))) / obj.fullRaw;
                if v(5) >= 0.98 * obj.fullRaw, want = obj.cam.exposure_ms / 4;
                elseif abs(pk - obj.o.exposurePeak) < 0.15 * obj.o.exposurePeak, break;
                else, want = obj.cam.exposure_ms * obj.o.exposurePeak / max(pk, 0.005);
                end
                want = min(want, obj.o.maxExposure_ms);
                if want == obj.cam.exposure_ms
                    if pk <= 0.05
                        S.msg = sprintf('no %s light even at %.0f ms exposure', which, obj.o.maxExposure_ms); return
                    end
                    break
                end
                obj.cam.setExposure(want);
            end
            [c, q] = obj.cam.spot(obj.o.nAvg);
            if ~((q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c)))
                S.msg = sprintf('no %s spot on the camera (%s)', which, q.msg); return
            end
            S.spot = c; S.ok = true;
            obj.note('%s spot at (%.1f, %.1f) px', which, c);
        end

        % ---------------- reporting ----------------
        function showPoints(obj)
            r = obj.rec;
            good = r.ok & ~r.sat;
            P = struct('s', zeros(0, 1), 'bPct', zeros(0, 1), 'ring', zeros(0, 1), 'pass', zeros(0, 1), ...
                'startPct', 100 * obj.startPt(1) / max(obj.best, eps), 'startRing', obj.startPt(2));
            if any(good)
                uu = obj.lineDir(good);
                s = ([r.cx r.cy] - obj.cRef) * uu';
                P.s = s(good); P.bPct = 100 * r.b(good) / max(obj.best, eps);
                P.ring = r.ringEven(good); P.pass = r.pass(good);
            end
            obj.ui.sweepPoints(P);
        end

        function showFit(obj, R)
            F = R.fit;
            k = 100 / max(obj.best, eps);
            good = obj.rec.ok & ~obj.rec.sat & isfinite(obj.rec.s);
            P = struct('s', obj.rec.s(good), 'bPct', k * obj.rec.b(good), 'ring', obj.rec.ringEven(good), ...
                'pass', obj.rec.pass(good), 'startPct', k * obj.startPt(1), 'startRing', obj.startPt(2));
            obj.ui.sweepPoints(P);
            curve = zeros(0, 2);
            if ~isempty(F.curve), curve = [F.curve(:, 1), k * F.curve(:, 2)]; end
            obj.ui.sweepFit(struct('curve', curve, 'edges', F.edges, 'middle', F.middle, 'sigma', F.sigma, ...
                'offFrac', R.offFrac, 'offsetSteps', R.offsetSteps, 'levelPct', k * F.level, 'msg', F.msg, ...
                'axis', R.axis, 'round', R.round, 'kind', R.mode));
        end

        function say(obj, header, lines, kind)
            % kind: '' (a step of the run) or 'alert' / 'ask' / 'info' /
            % 'walk' / 'run' (the window shows the lines too; Window.say)
            if ischar(lines), lines = {lines}; end
            if nargin < 4 || isempty(kind)
                obj.ui.say(header, lines);
            else
                obj.ui.say(header, lines, kind);
            end
        end

        % ---------------- the step chips of the status bar ----------------
        function chipsRound(obj, r, axList, checking)
            % round r: the far mirror per axis, then the near mirror
            % (checking: the axes that rested, looked at once more)
            if nargin < 4, checking = false; end
            labels = {}; kinds = {};
            for a = axList(:)'
                if checking
                    labels{end + 1} = sprintf('CHECK  %s %s  %s  still centred?', obj.far.name, a, char(8594)); %#ok<AGROW>
                else
                    labels{end + 1} = sprintf('FAR  %s %s  %s  brightest', obj.far.name, a, char(8594)); %#ok<AGROW>
                end
                kinds{end + 1} = 'far'; %#ok<AGROW>
            end
            labels{end + 1} = sprintf('NEAR  %s  %s  centre', obj.near.name, char(8594));
            kinds{end + 1} = 'near';
            obj.chips = struct('round', r, 'maxRounds', obj.o.maxRounds, 'labels', {labels}, 'kinds', {kinds}, ...
                'current', 0, 'done', false(1, numel(labels)));
            obj.pushChips();
        end

        function chipAt(obj, k)
            % step k runs now (the one before is done); 0 = none
            if isempty(obj.chips), return; end
            c = obj.chips.current;
            if c > 0 && c ~= k, obj.chips.done(c) = true; end
            obj.chips.current = k;
            obj.pushChips();
        end

        function chipWalk(obj, axr, state, txt)
            % the walk's chip: state 'now' (runs) or 'done' (txt: its result)
            if isempty(obj.chips), return; end
            lab = sprintf('WALK %s  %s + %s', axr, obj.far.name, obj.near.name);
            if nargin >= 4, lab = sprintf('%s  %s', lab, txt); end
            k = find(strcmp(obj.chips.kinds, 'walk') & startsWith(obj.chips.labels, ['WALK ' axr ' ']), 1);
            if isempty(k)
                obj.chips.labels{end + 1} = lab; obj.chips.kinds{end + 1} = 'walk'; obj.chips.done(end + 1) = false;
                k = numel(obj.chips.labels);
            else
                obj.chips.labels{k} = lab;
            end
            if strcmp(state, 'now')
                obj.chipAt(k);
            else
                obj.chips.done(k) = true;
                if obj.chips.current == k, obj.chips.current = 0; end
                obj.pushChips();
            end
        end

        function pushChips(obj)
            try, obj.ui.showSteps(obj.chips); catch, end
        end

        function stage(obj, txt)
            obj.ui.stage(txt);
        end

        function note(obj, fmt, varargin)
            line = sprintf(fmt, varargin{:});
            obj.summaryLines{end + 1} = sprintf('%s  %s', datestr(now, 'HH:MM:SS'), line);
            obj.ui.logLine(line);
        end

        function tf = halted(obj)
            % STOP, or something that stops everything (a stuck mirror, ...)
            tf = obj.stopping('now') || ~isempty(obj.fatal);
        end

        function tf = stopping(obj, kind)
            % true when STOP (or, without kind, also Finish round) was asked
            k = obj.ui.stopKind();
            if strcmp(k, 'now') || (strcmp(k, 'finish') && ~strcmp(obj.stopNow, 'now'))
                obj.stopNow = k;
            end
            if nargin >= 2
                tf = strcmp(obj.stopNow, kind);
            else
                tf = ~isempty(obj.stopNow) || ~isempty(obj.fatal);
            end
        end

        function c = counter(obj)
            p = obj.far.getPosition();
            c = p(obj.axi);
        end

        function saveRound(obj, R)
            if isempty(obj.runDir), return; end
            rec = obj.rec; %#ok<PROPLC>
            f = fullfile(obj.runDir, sprintf('%s%d_%s.mat', R.mode, R.round, R.axis));
            save(f, 'R', 'rec', '-v7');
            try, obj.ui.snapshot(strrep(f, '.mat', '.png')); catch, end
        end

        function writeSummary(obj, res)
            if isempty(obj.runDir), return; end
            try
                save(fullfile(obj.runDir, 'result.mat'), 'res', '-v7');
                fid = fopen(fullfile(obj.runDir, 'summary.txt'), 'w');
                fprintf(fid, '%s\n', obj.summaryLines{:});
                fclose(fid);
                obj.ui.snapshot(fullfile(obj.runDir, 'end.png'));
            catch
            end
        end
    end

    methods (Static)
        function [farName, nearName] = pairNames(pair)
            switch lower(pair)
                case {'sted', 'red'}, farName = 'sted2'; nearName = 'sted1';
                case 'green',         farName = 'green1'; nearName = 'green2';
                otherwise, error('stedgui:pair', 'The pair must be ''sted'' or ''green''.');
            end
        end

        function r = newRec()
            r = struct('t', zeros(0, 1), 'pass', zeros(0, 1), 'dir', zeros(0, 1), 'cnt', zeros(0, 1), ...
                'cx', zeros(0, 1), 'cy', zeros(0, 1), 'ok', false(0, 1), 'sat', false(0, 1), 'total', zeros(0, 1), ...
                'b', zeros(0, 1), 'ringEven', zeros(0, 1), 'expo', zeros(0, 1), 'frameNo', zeros(0, 1), 'cntRead', zeros(0, 1), ...
                'crop', {cell(0, 1)}, 's', zeros(0, 1));
        end

        function R = emptyRound()
            L = struct('b', NaN, 'sigma', NaN, 'exposure_ms', NaN, 'c', [NaN NaN], 'ok', false, 'ring', NaN);
            R = struct('round', 0, 'axis', '', 'mode', '', 'lightBefore', L, 'lightMiddle', L, 'lightAfter', L, ...
                'edgeSteps', NaN, 'why', {{}}, 'nFrames', 0, 'fit', [], 'middle', NaN, 'sigma', NaN, 'fitMsg', '', ...
                'offFrac', NaN, 'width', NaN, 'offsetSteps', NaN, 'possibleGain', NaN, 'answer', '', ...
                'wentBack', false, 'centreSteps', [NaN NaN], 'gain', 0, 'improved', false, 'done', false, ...
                'scan', 'steps', 'record', [], 'brightest', NaN, 'farGo', NaN, 'goFrac', NaN, 'overshoot', 0);
        end

        function list = addRound(list, R)
            if isempty(list), list = R; else, list(end + 1) = R; end
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
