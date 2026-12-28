function res = sweepAxis(ax, opts)
% sweepAxis - align the STED beam through the iris by its edges, the way it
% is done by hand. Usually started through
%   alignStedBeam        rounds of sted2 x and y in turn until aligned, no questions
%   checkStedAlignment   one look per axis, nothing changed: aligned or not yet
%
%   res = sweepAxis('x');                                   % one axis, asks where to go
%   res = sweepAxis('xy', struct('ask', false, 'useFit', 'A', 'withB', false));
%   res = sweepAxis('xy', struct('mode', 'check'));
%
% Why sted2 moves and sted1 re-centres: sted2 is the mirror farther from
% the camera (further upstream), so it moves the beam at the iris more
% than sted1 does for the same spot shift on the camera; sted1, close to
% the camera, mainly sets where the spot lands. A round then leaves only a
% fraction of the error (about half, on the real setup).
%
% Before anything (greenFirst, on in alignStedBeam): the STED AOM goes off
% and the green laser on; the green spot must be within greenTol_px of the
% camera centre (the target), and be green (colour camera: its green pixels
% clearly brighter than its red ones - so it is not the red STED spot). If
% not, with a live window: the green stays on and the camera live, to fix
% it by hand; "Check green again" checks again (right -> the alignment
% goes on), STOP gives up. Without a live window, or if no green spot is
% seen, or the lasers cannot be switched: nothing moves, no alignment, and
% it says why. Then green off, STED AOM on. After aligning (greenAfter): the same
% once more, to say how far apart the green and STED spot centres are. At
% the end: green off, STED AOM as it was (stedLasers; lasers [] = the setup's).
%
% A round (one axis of sted2):
%   1. brightness at the start (per ms of exposure, nLight frames).
%   2. first edge: sted2 steps + (edgeStep, halved once the light is
%      edgeDrop/2 down, down to edgeMinStep), measuring after every step,
%      until the brightness is edgeDrop (30%) below the best seen in this
%      round. Too far past it: back the same angle (- steps differ from +
%      steps: the json step calibration), then on with a quarter of the step.
%   3. across: steps - to the same point on the other side (planned from
%      the steps of 2: back to the start and as far again). Big steps on
%      the top (>= 85% of the best), small ones near the edges. scanFrac > 0:
%      that share of the plan first as one continuous move (on the real
%      setup that records only 1-3 frames, so the default is 0).
%      A picture that saturates: the exposure is halved and the picture
%      taken again (brightness is counted per ms, so it stays comparable).
%   4. analysis A (sweepFit1D: brightness against the spot's position
%      along the scan, "an opening blurred by the beam"; the middle is
%      halfway between its edges) - and B (sweepFit2D) if withB. Then the
%      question where to go (ask), or straight to A's / B's middle (useFit).
%      sted2 goes there guided by the camera; the light is measured: darker
%      than at the start of the round -> back to the start.
%   5. sted1 re-centres the spot.
%   6. brightness after the round.
% Check mode: 1-4, but instead of going to the middle sted2 goes back to
% where it was (nothing changes); sted1 does not move. Then the verdict.
%
% When it ends:
%   'x' or 'y':  again on that axis while the spot gets brighter (minGain);
%                with donePx: until the middle is within donePx px, or maxRounds.
%   'xy':        x, y, x, y, ... until the last x round and the last y round
%                both found the middle within doneFrac (10%) of the
%                edge-to-edge distance from where the round started, or maxRounds.
%   check:       one round per axis; aligned = every axis within doneFrac
%                and the spot within checkCentre_px of the camera centre.
%
% The live camera window shows the camera all the time (also while moving,
% settling and waiting), A's brightness and ring symmetry for the current
% round, and in words what is happening: round, step, which mirror moves
% where and by how much.
% Safety: a move stops at once if the counter goes the wrong way; neither
% direction goes further than maxSteps from the round's start.
% Stopping: STOP (or Esc, or closing the window) stops at once, the mirrors
% stay where they are; Finish now ends the current scan, then the round
% finishes and no more rounds follow.
%
% Position of a frame = where the spot is on the camera along the line it
% moves on, px from where the round started (+ = the axis' + direction).
% Ring symmetry (the "shape") = how evenly the light around the core is
% spread all round: 1 = the rings are equally bright on every side; lower =
% brighter on one side (the beam is clipped on that side).
%
% Options (struct, all optional):
%   mode 'align' ('check')  sweepMirror 'sted2'  centreMirror 'sted1'  target [] (= the sensor's centre)
%   edgeDrop 0.3   edgeBy 'brightness' ('both': also the ring symmetry edgeDrop below its best)
%   edgeStep 100   edgeMinStep 20   firstDir +1   scanFrac 0   stopFrames 2   maxSteps 6000
%   maxRounds 5    minGain 0.02 (brighter by more = improved; also: darker by more = go back)
%   doneFrac 0.1   donePx [] (a number: aligned = middle within that many camera px, doneFrac unused)   checkCentre_px 2
%   ask true       answerFcn [] = @(info) 'B'|'A'|'back' (tests)   useFit 'B'   withB true
%   fitDrop 0.05   exposure_ms [] (automatic)   exposurePeak 0.5   nLight 10
%   chunk []       nQueue 64   cropHalf 80   centreFirst true   centreTol_px 0.5
%   settle_s 0.3   nAvg 3   camera []   json   live true   liveView []   plot true
%   greenFirst false   greenTol_px 2   greenSettle_s 1   lasers [] (stedLasers; tests: struct with set, isOn, fresh)
%   greenAfter false (after aligning: green and STED spot centres, how far apart)
%   greenMinRatio 2 (colour camera: the green spot's green pixels at least 2x its red / blue ones)
%   greenFix true (green not right + live window: keep it on, live, until "Check green again" or STOP)
%   greenFixMax_s 1800   greenFixFcn [] (tests: @(k, G) '' | 'retry' | 'stop')
%   outDir 'C:\lab\piezoMirrorCalibration' ('' = do not save)
%
% res: rounds (per round: axis, middles, offset, the answer, light before /
% at the middle / after, gain, improved, done, A, B, ...), final spot and
% counters, stopReason; check mode also aligned, verdict, lines.
% Saved in outDir\<sweep|stedAlign|stedCheck>_<time>: round<k>.mat (R and
% rec, the recording, one row per picture with the cut-out pictures),
% round<k>.png (the live window at the end of the round), summary.txt.
% Rerun the analysis of a saved round:
%   d = load('...\round1.mat'); A = sweepFit1D(d.rec); plotSweep(d.rec, A, []);

if nargin < 1 || isempty(ax), ax = 'x'; end
if nargin < 2 || isempty(opts), opts = struct(); end
o = defaults(opts);
axList = lower(char(ax));
if ~any(strcmp(axList, {'x', 'y', 'xy'}))
    error('sweepAxis:axis', 'The axis must be ''x'', ''y'' or ''xy''.');
end
checkMode = strcmp(o.mode, 'check');
ax = axList(1);
axi = find('xy' == ax);
nMax = o.maxRounds;
if checkMode, nMax = numel(axList); end
r = 0;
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
names = {o.sweepMirror, o.centreMirror};
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('sweepAxis:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
mS = PiezoMirrors.get(o.sweepMirror);
mC = PiezoMirrors.get(o.centreMirror);
chunk = o.chunk;
if isempty(chunk), chunk = mS.maxSingleMove; end
chunk = min(chunk, mS.maxSingleMove);
startS = mS.getPosition();
startC = mC.getPosition();
if checkMode, what0 = 'checks the alignment of'; else, what0 = 'aligns with'; end
fprintf(['\n%s: %s %s (%s), %s re-centres the spot on (%.1f, %.1f) px.\n' ...
    'Start counters: %s %s, %s %s  (to go back: PiezoMirrors.get(''%s'').moveTo(%s) etc.)\n'], ...
    upper(o.mode), what0, mS.name, axList, mC.name, target, mS.name, mat2str(startS), mC.name, mat2str(startC), ...
    mS.name, mat2str(startS));

live = [];
if ~isempty(o.liveView)
    live = o.liveView;
elseif o.live
    if checkMode, wt = 'STED alignment check'; else, wt = 'STED alignment'; end
    live = SpotLiveView(wt, true, struct('sweep', true));     % with STOP / Finish now buttons
end
if ~isempty(live)
    live.section(sprintf('%s %s', mS.name, axList));
    live.setTarget(target);
    oldHook = cam.onSpot;
    cam.onSpot = @(img, cc, qq) live.update(img, cc, qq);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
end

% ---------------- shared by the nested functions ----------------
sc = 1 + double(cam.isColor);            % analysis pixel = sc x sc camera pixels
fullRaw = 2^cam.bitDepth - 1;
rec = []; cRef = [NaN NaN]; cnt0 = 0; u = [NaN NaN];
best = 0; ringBest = 0; exposure = cam.exposure_ms; T0 = tic; passes = [];
models = struct('x', [], 'y', []); modelC = [];
uKnown = struct('x', [], 'y', []);         % per axis: the line the spot moves on (camera), from an earlier round
userKind = '';                             % '' | 'now' (STOP) | 'finish'
fatal = '';                                % a reason to stop everything (e.g. the counter went the wrong way)
lastSay = {};
nReexposed = 0;
lastMove = [NaN NaN NaN];                  % the latest goAlong: [steps estimated, steps made, px from its target]
lastCentre = [NaN NaN NaN];                % the latest sted1 re-centring: [x steps, y steps, px from the centre]
lastC = [NaN NaN];
cStart = [NaN NaN];

runDir = '';
if ~isempty(o.outDir)
    if checkMode, pre = 'stedCheck_'; elseif numel(axList) > 1, pre = 'stedAlign_'; else, pre = 'sweep_'; end
    runDir = fullfile(o.outDir, [pre datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
end

% ---------------- the green laser first: at the camera centre? ----------------
green = struct('checked', false, 'ok', true, 'found', false, 'spot', [NaN NaN], 'dist', NaN, ...
    'tol_px', o.greenTol_px, 'exposure_ms', NaN, 'msg', '', 'was', []);
laserCleanup = []; %#ok<NASGU>             % when sweepAxis ends: green off, STED AOM as before
lasersL = [];                              % the lasers (stedLasers or o.lasers), once reached
overlap = struct('measured', false, 'green', [NaN NaN], 'sted', [NaN NaN], 'd', [NaN NaN], 'dist', NaN, 'msg', '');
startPt = [NaN NaN];                       % the round's start: [brightness per ms, ring symmetry]
greenStop = '';
if o.greenFirst
    green = greenCheck();
    if ~green.ok, greenStop = ['not aligned: ' green.msg]; end
end

% ---------------- start ----------------
if isempty(greenStop)
    if isempty(o.exposure_ms), cam.autoExpose(o.exposurePeak); else, cam.setExposure(o.exposure_ms); end
    exposure = cam.exposure_ms;
    [cStart, qStart] = cam.spot(o.nAvg);
    lastC = cStart;
    if ~qStart.ok
        error('sweepAxis:spot', 'No usable spot at the start (%s). Find it first (findSpot / alignLaser).', qStart.msg);
    end
    if o.centreFirst && norm(cStart - target) > o.centreTol_px
        fprintf('\nSTART - %s centres the spot (%.1f px from the target)\n', mC.name, norm(cStart - target));
        say('', {sprintf('sted1 moves the spot to the camera centre (it is %.1f px away).', norm(cStart - target))});
        setLabel(sprintf('centring with %s', mC.name));
        r0 = steerLive(mC, target, 'xy', modelC);
        modelC = r0.model;
        sayMove(mC, r0, 'centring');
        d0 = r0.endCounter - r0.startCounter;
        say('', {sprintf('sted1 moved x %+d, y %+d steps; the spot is %.2f px from the centre.', d0, r0.finalDist_px)});
    end
end
rounds = emptyRound(0, ax);
rounds(1) = [];
txtRounds = '';
stopReason = '';

% ---------------- rounds ----------------
done = struct('x', false, 'y', false);       % its last round found the middle close to where it started
noMid = struct('x', 0, 'y', 0);              % rounds in a row without a middle
nRun = nMax;
if ~isempty(greenStop), nRun = 0; end         % green not at the centre: no rounds
for r = 1:nRun
    ax = axList(1 + mod(r - 1, numel(axList)));
    axi = find('xy' == ax);
    R = runRound(r);
    rounds(r) = R;
    txtRounds = [txtRounds roundText(R)]; %#ok<AGROW>
    if ~isempty(runDir), writeSummary(); end
    if ~isempty(userKind) || ~isempty(fatal), break; end
    if checkMode, continue; end
    done.(ax) = R.done;
    if isfinite(R.offFrac), noMid.(ax) = 0; else, noMid.(ax) = noMid.(ax) + 1; end
    if numel(axList) > 1 && noMid.(ax) >= 2
        stopReason = sprintf('sted2 %s: no middle found in two rounds in a row (%s)', ax, strjoin(R.resultLines, ' '));
        fprintf(2, '\n%s: stopping.\n', stopReason);
        say(6, [R.resultLines; {['Stopping: ' stopReason '.']}]);
        break
    end
    if numel(axList) == 1
        if ~isempty(o.donePx)
            % one axis with donePx: done only when the middle is within donePx
            if R.done
                stopReason = sprintf('round %d: middle %.2f px from the start, within %.2f px', r, R.offFrac * R.width, o.donePx);
                fprintf('\nDone: %s.\n', stopReason);
                say(6, [R.resultLines; {['Done: ' stopReason '.']}]);
                break
            end
        elseif ~R.improved
            stopReason = sprintf('round %d did not make the spot brighter (%+.1f%%)', r, 100 * R.gain);
            fprintf('\n%s: done with %s %s.\n', stopReason, mS.name, ax);
            say(6, [R.resultLines; {['Done: ' stopReason '.']}]);
            break
        end
        nextTxt = sprintf('Next: round %d, again on sted2 %s.', r + 1, ax);
    else
        if done.x && done.y
            stopReason = sprintf(['in the last x round and the last y round the middle was within %.0f%% of the ' ...
                'edge-to-edge distance from where the round started'], 100 * o.doneFrac);
            fprintf('\nDone: %s.\n', stopReason);
            say(6, [R.resultLines; {['Done: ' stopReason '.']}]);
            break
        end
        nextTxt = sprintf('Next: round %d on sted2 %s.', r + 1, axList(1 + mod(r, numel(axList))));
    end
    if r == nMax
        stopReason = sprintf('maxRounds = %d done', nMax);
        nextTxt = ['Stopping: ' stopReason '.'];
    end
    fprintf('   %s\n', nextTxt);
    say(6, [R.resultLines; {nextTxt}]);
end

if isempty(stopReason), stopReason = 'no round'; end
switch userKind
    case 'now',    stopReason = 'stopped by you (STOP): mirrors left where they were';
    case 'finish', stopReason = 'finished early by you (Finish now)';
end
if ~isempty(fatal), stopReason = fatal; end
if ~isempty(greenStop), stopReason = greenStop; end

% ---------------- check: the verdict ----------------
aligned = false; verdict = ''; checkLines = {};
if checkMode && isempty(greenStop)
    [aligned, verdict, checkLines] = checkVerdict();
    stopReason = verdict;
elseif checkMode
    verdict = 'NOT CHECKED (green laser)';
    checkLines = {greenStop};
end

[cFin, qFin] = cam.spot(o.nAvg);
% ---------------- after aligning: how far apart are the green and STED spots? ----------------
if o.greenAfter && isempty(greenStop) && ~isempty(rounds) && ~strcmp(userKind, 'now') && isempty(fatal)
    overlap = greenAndSted(cFin, qFin);
end
res = struct();
res.ok = ~isempty(rounds) && isempty(fatal) && ~strcmp(userKind, 'now') && qFin.ok && ...
    (checkMode || norm(cFin - target) <= max(1, 2 * o.centreTol_px));
res.mode = o.mode;
res.axes = axList;
res.sweepMirror = mS.name;
res.centreMirror = mC.name;
res.rounds = rounds;
res.stopReason = stopReason;
res.aligned = aligned;
res.verdict = verdict;
res.lines = checkLines;
res.target = target;
res.green = green;
res.overlap = overlap;
res.startSpot = cStart;
res.finalSpot = cFin;
res.finalBrightness = qFin.total / cam.exposure_ms;
res.counters = struct('start', [startS; startC], 'final', [mS.getPosition(); mC.getPosition()], ...
    'mirrors', {{mS.name, mC.name}});
res.outDir = runDir;
if ~isempty(rounds)
    last = rounds(end);
    res.middleA = last.middleA; res.middleB = last.middleB; res.middle = last.middle; res.used = last.answer;
else
    res.middleA = NaN; res.middleB = NaN; res.middle = NaN; res.used = '';
end
txt = summaryText();
res.summary = txt;
fprintf('%s', txt);
if ~isempty(runDir), writeSummary(); fprintf('Saved to %s\n', runDir); end
if ~isempty(live)
    if ~isempty(greenStop)
        live.explain({'NOT ALIGNED - the green laser is not at the camera centre', ...
            [upper(green.msg(1)) green.msg(2:end) '.'], ...
            'Nothing was moved. Centre the green laser on the camera first, then run alignStedBeam again.', ...
            'Green laser off, STED AOM as before.'});
        live.done(greenStop);
    elseif checkMode
        live.explain([{['CHECK RESULT:  ' verdict]}; checkLines(:)]);
        live.done(verdict);
    else
        b0 = NaN; b1 = res.finalBrightness;
        if ~isempty(rounds) && ~isempty(rounds(1).lightBefore), b0 = rounds(1).lightBefore.b; end
        if ~isempty(rounds) && ~isempty(rounds(end).lightAfter), b1 = rounds(end).lightAfter.b; end
        gTxt = {};
        if green.checked
            gTxt = {sprintf('Green laser (checked first): %.2f px from the camera centre.', green.dist)};
        end
        if overlap.measured
            gTxt{end + 1} = [upper(overlap.msg(1)) overlap.msg(2:end) '.'];
        end
        live.explain([{sprintf('DONE after %d round(s): %s.', numel(rounds), stopReason), ...
            sprintf('Brightness %.4g -> %.4g /ms (%+.1f%%). The spot is %.2f px from the camera centre.', ...
            b0, b1, 100 * (b1 / b0 - 1), norm(cFin - target))}, gTxt, {'To verify: checkStedAlignment'}]);
        live.done(sprintf('done: %d round(s); %s', numel(rounds), stopReason));
    end
end

    % =================================================================
    function [ok, msg, was] = reachLasers()
        % the lasers (o.lasers or the setup's), and what to do with them when
        % sweepAxis ends (laserCleanup: green off, STED AOM as it is now)
        ok = ~isempty(lasersL); msg = ''; was = [];
        if ok, return; end
        try
            L = o.lasers;
            if isempty(L), L = stedLasers(); end
            was = struct('green', logical(L.isOn('green')), 'sted', logical(L.isOn('sted')));
            if isfield(L, 'fresh') && L.fresh
                % just created: the switches start off, so how they were is not
                % known; afterwards STED AOM on (as for aligning)
                was = struct('green', false, 'sted', true);
            end
            lasersL = L;
            laserCleanup = onCleanup(@() putLasersBack(L, was));
            ok = true;
        catch err
            msg = sprintf('the lasers could not be reached (%s)', err.message);
        end
    end

    function V = greenAndSted(cS, qS)
        % after aligning: STED AOM off, green on; how far is the green spot's
        % centre from the STED spot's (cS)? Then green off, STED AOM on.
        V = overlap;
        V.measured = true;
        if ~qS.ok || ~all(isfinite(cS))
            V.msg = sprintf('no STED spot to compare with (%s)', qS.msg);
            return
        end
        [okL, V.msg] = reachLasers();
        if ~okL, fprintf(2, '   %s\n', V.msg); return; end
        fprintf('\nGREEN vs STED - how far apart are the two spots? STED AOM off, green on.\n');
        say('overlap', {sprintf('The STED spot is at (%.1f, %.1f) px.', cS), ...
            'Now the STED AOM goes off and the green laser on, to see where the green spot is.'});
        setLabel('green vs STED');
        expSted = cam.exposure_ms;
        M = lookAtGreen('green_after.png');
        cam.setExposure(expSted);
        cam.spot(1);                               % the live window shows the STED spot again
        V.colourMsg = M.colourMsg;
        if ~M.switched || ~M.found || ~M.isGreen, V.msg = M.msg; fprintf(2, '   %s\n', V.msg); return; end
        V.green = M.spot; V.sted = cS; V.d = M.spot - cS; V.dist = norm(V.d);
        V.msg = sprintf(['the green and STED spot centres are %.2f px apart (green minus STED: x %+.2f, ' ...
            'y %+.2f px)'], V.dist, V.d);
        fprintf('   %s\n', V.msg);
        say('overlap', {[upper(V.msg(1)) V.msg(2:end) '.'], ...
            sprintf('Green (%.1f, %.1f) px, STED (%.1f, %.1f) px. Green off, STED AOM on.', V.green, V.sted)});
    end

    function M = lookAtGreen(pngName)
        % STED AOM off, green on: where is the green spot? Then green off,
        % STED AOM on. M: switched, found, spot, exposure_ms, msg, isGreen.
        M = emptyLook();
        M.msg = greenOn();
        if ~isempty(M.msg), M.switched = false; return; end
        M = measureGreen(pngName);
        msg = greenOff();
        if ~isempty(msg), M.msg = msg; M.switched = false; end
    end

    function M = emptyLook()
        M = struct('switched', true, 'found', false, 'spot', [NaN NaN], 'exposure_ms', NaN, 'msg', '', ...
            'isGreen', false, 'colour', [], 'colourMsg', '');
    end

    function msg = greenOn()
        % STED AOM off, green laser on ('' = done, else why not)
        msg = '';
        try
            lasersL.set('sted', false);
            lasersL.set('green', true);
        catch err
            msg = sprintf('the green laser could not be switched on (%s)', err.message);
            return
        end
        pause(o.greenSettle_s);
    end

    function msg = greenOff()
        % green laser off, STED AOM on ('' = done, else why not)
        msg = '';
        try
            lasersL.set('green', false);
            lasersL.set('sted', true);
        catch err
            msg = sprintf('the STED AOM could not be switched back on (%s)', err.message);
            return
        end
        pause(o.greenSettle_s);
    end

    function M = measureGreen(pngName)
        % (green on, STED AOM off) where is the spot, and is it green?
        M = emptyLook();
        cam.autoExpose(o.exposurePeak);
        [c, q, img] = cam.spot(o.nAvg);
        M.exposure_ms = cam.exposure_ms;
        M.found = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
        if M.found, M.spot = c; else, M.msg = sprintf('no green spot seen on the camera (%s)', q.msg); end
        % is it really the green laser (not the red STED spot)? the colour pixels say
        if M.found && numel(cam.bayer) == 4
            col = ThorlabsCamera.spotColour(img, cam.bayer, c, max(8, 2.5 * q.radius));
            M.colour = col;
            M.isGreen = col.greenRatio >= o.greenMinRatio;
            M.colourMsg = sprintf('colour pixels in the spot: red %.0f, green %.0f, blue %.0f (green %.1fx the brighter of red / blue)', ...
                col.rgb, col.greenRatio);
            if ~M.isGreen
                M.msg = sprintf(['the spot seen with the green laser on is not green (green only %.1fx the ' ...
                    'brighter of red / blue, at least %.1fx needed): the green laser may not be on, or the STED AOM ' ...
                    'is still on'], col.greenRatio, o.greenMinRatio);
            end
        elseif M.found
            M.isGreen = true;                          % mono camera: the colour cannot be checked
            M.colourMsg = 'mono camera: the colour was not checked';
        end
        if M.found, fprintf('   %s\n', M.colourMsg); end
        if ~isempty(live) && ~isempty(runDir) && ~isempty(pngName)
            try, live.snapshot(fullfile(runDir, pngName)); catch, end
        end
    end

    function G = judgeGreen(G, M)
        % the verdict on one look at the green laser
        G.found = M.found; G.spot = M.spot; G.exposure_ms = M.exposure_ms;
        G.isGreen = M.isGreen; G.colour = M.colour; G.colourMsg = M.colourMsg;
        G.dist = NaN; G.ok = false;
        if G.found, G.dist = norm(M.spot - target); end
        if ~M.switched || ~G.found || ~M.isGreen
            G.msg = M.msg;
        elseif G.dist > o.greenTol_px
            G.msg = sprintf(['the green laser is %.1f px from the camera centre (x %+.1f, y %+.1f px; ' ...
                'limit %.1f px)'], G.dist, M.spot - target, o.greenTol_px);
        else
            G.ok = true;
            G.msg = sprintf('the green laser is %.2f px from the camera centre (limit %.1f px)', G.dist, o.greenTol_px);
        end
    end

    function G = greenCheck()
        % STED AOM off, green on: is the green spot (green, not the red STED)
        % within greenTol_px of the camera centre? If not, and there is a
        % live window: the green stays on, the camera live, until "Check green
        % again" finds it right (or STOP). Then green off, STED AOM on. At the
        % end of sweepAxis (laserCleanup), whatever happens: green off, STED
        % AOM as before.
        G = green;
        G.checked = true; G.ok = false; G.tries = 0;
        fprintf('\nGREEN - is the green laser at the camera centre (%.1f, %.1f) px? STED AOM off, green on.\n', target);
        say('green', {'The STED AOM goes off and the green laser on, to see where the green spot is.', ...
            sprintf('It must be green and within %.1f px of the camera centre; if not, no alignment.', o.greenTol_px)});
        setLabel('green laser check');
        [okL, G.msg, G.was] = reachLasers();
        if ~okL, fprintf(2, '   %s\n', G.msg); return; end
        G.msg = greenOn();
        if ~isempty(G.msg), fprintf(2, '   %s\n', G.msg); return; end
        G = judgeGreen(G, measureGreen('green.png'));
        G.tries = 1;
        if ~G.ok && o.greenFix && ~isempty(live)
            G = fixGreen(G);                  % the green stays on while you fix it
        end
        msg = greenOff();
        if ~isempty(msg), G.ok = false; G.msg = msg; end
        if G.ok
            fprintf('   %s: OK. Green off, STED AOM on.\n', G.msg);
            say('green', {[upper(G.msg(1)) G.msg(2:end) ': OK.'], 'Green off, STED AOM on: the alignment starts.'});
        else
            fprintf(2, '   %s: NO ALIGNMENT.\n', G.msg);
            say('green', {[upper(G.msg(1)) G.msg(2:end) '.'], 'No alignment: nothing is moved.'});
        end
    end

    function G = fixGreen(G)
        % The green laser is not right: keep it on with the camera live so it
        % can be fixed by hand; "Check green again" checks it again, STOP gives
        % up (no alignment). Tests: greenFixFcn(k, G) -> '' | 'retry' | 'stop'.
        fprintf(2, '   %s\n', G.msg);
        fprintf(['   Fix the green laser while watching the live camera, then press "Check green again" ' ...
            '(STOP = no alignment).\n']);
        live.greenFixMode(true);
        fixHelp = {'Fix the green laser now while watching the camera: move it onto the green + (the camera centre).', ...
            'Then press "Check green again". STOP = no alignment.'};
        say('green', [{['NOT YET: ' G.msg '.']}, fixHelp]);
        setLabel('green laser: fix it, then "Check green again"');
        t0 = tic; tShow = tic; k = 0;
        while true
            k = k + 1;
            act = '';
            if ~isempty(o.greenFixFcn), act = o.greenFixFcn(k, G); end
            if strcmp(act, 'stop'), live.requestStop('now'); end
            if strcmp(userStop(), 'now')
                G.msg = [G.msg '; stopped while fixing it (STOP)'];
                break
            end
            if strcmp(act, 'retry') || live.takeRetry()
                fprintf('   checking the green laser again ...\n');
                say('green', {'Checking the green laser again ...'});
                G = judgeGreen(G, measureGreen(sprintf('green_try%d.png', G.tries + 1)));
                G.tries = G.tries + 1;
                if G.ok, break; end
                fprintf(2, '   try %d: %s\n', G.tries, G.msg);
                say('green', [{sprintf('Try %d - NOT YET: %s.', G.tries, G.msg)}, fixHelp]);
                live.greenFixMode(true);
                continue
            end
            if toc(t0) > o.greenFixMax_s
                G.msg = sprintf('%s; gave up after %.0f min of waiting', G.msg, o.greenFixMax_s / 60);
                break
            end
            [c, q] = cam.spotAuto(1);              % live picture (the window follows the camera)
            if toc(tShow) > 0.5
                tShow = tic;
                if q.ok && all(isfinite(c))
                    live.setStatus(sprintf('green spot %.1f px from the centre (x %+.1f, y %+.1f px)', ...
                        norm(c - target), c - target));
                else
                    live.setStatus(sprintf('no clear spot (%s)', q.msg));
                end
            end
        end
        live.greenFixMode(false);
    end

    function R = runRound(r)
        R = emptyRound(r, ax);
        if checkMode, word = 'check'; else, word = 'round'; end
        fprintf('\n======== %s %d: %s %s ========\n', word, r, mS.name, ax);
        if ~isempty(live)
            live.section(sprintf('%s %s', mS.name, ax));
            live.sweepStart(sprintf('%s %d, %s %s', word, r, mS.name, ax), 100 * (1 - o.edgeDrop));
        end
        setLabel(sprintf('%s %d: measuring the light', word, r));
        say(1, {'Measuring the brightness where the mirrors are now (pictures, brightness per ms of exposure).'});
        R.lightBefore = measureLight();
        fprintf('STEP 1 - light at the start: %s\n', lightText(R.lightBefore));
        say(1, {sprintf('Brightness %.4g per ms (exposure %.3g ms).', R.lightBefore.b, R.lightBefore.exposure_ms)});
        exposure = cam.exposure_ms;
        rec = newRec();
        passes = struct('pass', {}, 'dir', {}, 'why', {}, 'cntStart', {}, 'cntEnd', {}, 'nFrames', {}, 'how', {});
        u = [NaN NaN];
        cRef = R.lightBefore.c;
        lastC = cRef;
        cnt0 = axisCounter();
        best = R.lightBefore.b;
        ringBest = R.lightBefore.ring;
        startPt = [R.lightBefore.b R.lightBefore.ring];
        if ~isempty(live), live.sweepStartPoint(100, startPt(2)); end
        T0 = tic;
        dirn = o.firstDir;

        % ---- 2. to the edge, in small steps ----
        fprintf('STEP 2 - %s %s steps %s until the spot is %.0f%% below the best\n', mS.name, ax, ...
            ifelse(dirn > 0, '+', '-'), 100 * o.edgeDrop);
        E1 = stepToEdge(dirn, 1, o.edgeStep);
        R.edgeSteps = abs(axisCounter() - cnt0);
        % ---- 3. across ----
        if isempty(userKind) && isempty(fatal) && E1.reached
            a1 = mS.angleForSteps(axi, dirn * R.edgeSteps);
            plan = abs(mS.stepsForAngle(axi, -2 * a1));          % back to the start and as far again
            R.scanPlan = plan;
            nCont = round(o.scanFrac * plan);
            % about 20 pictures across (A needs at least 12)
            S2 = min(o.edgeStep, max(o.edgeMinStep, round(plan / 20)));
            fprintf(['STEP 3 - across %s: about %d steps (%d to the edge, x2, %s step calibration), ' ...
                '%d-step steps on the top, smaller near the edge%s\n'], ifelse(dirn > 0, '-', '+'), plan, ...
                R.edgeSteps, mS.calibrationSource(), S2, ...
                ifelse(nCont > 0, sprintf('; first %d steps in one move', nCont), ''));
            reached = false;
            if nCont > 0
                reached = scanAcross(-dirn, nCont, 2);
            end
            if ~reached && isempty(userKind) && isempty(fatal)
                stepToEdge(-dirn, 2, S2);
            end
        elseif ~E1.reached
            fprintf(2, '   no edge found in %s (%s): no scan\n', ifelse(dirn > 0, '+', '-'), E1.why);
        end
        R.passes = passes;

        % ---- 4. analysis ----
        if numel(rec.t) < 3
            R.answer = 'none (too few frames)';
            R.lightAfter = R.lightBefore; R.gain = 0; R.done = true;
            R.resultLines = {sprintf('Too few pictures for the analysis (%s).', E1.why)};
            return
        end
        finishRec();
        setLabel(sprintf('%s %d: analysing %d frames', word, r, numel(rec.t)));
        A = sweepFit1D(rec, struct('score', o.edgeBy, 'edgeDrop', o.fitDrop));
        B = [];
        if o.withB, B = sweepFit2D(rec); end
        R.A = A; R.B = B;
        R.middleA = A.middle; R.sigmaA = A.sigma;
        if ~isempty(B), R.middleB = B.middle; R.sigmaB = B.sigma; R.chi2 = B.chi2; end
        R.nFrames = numel(rec.t);
        R.fps = R.nFrames / max(max(rec.t) - min(rec.t), eps);
        R.lostFrames = lostFrames();
        R.sweepLine = struct('origin', cRef, 'direction', u);
        R.secPerStep = mean(rec.tStep(isfinite(rec.tStep)));
        fprintf('STEP 4 - analysis of %d pictures\n', numel(rec.t));
        fprintf('   A: middle %+.2f +- %.2f px   (+ direction %+.2f, - direction %+.2f)\n', ...
            A.middle, A.sigma, A.middlePlus, A.middleMinus);
        if ~isempty(B)
            fprintf('   B (2-D): middle %+.2f +- %.2f px   (+ direction %+.2f, - direction %+.2f), mirror mismatch %.2f\n', ...
                B.middle, B.sigma, B.middlePlus, B.middleMinus, B.chi2);
            if isfinite(B.chi2) && B.chi2 > 4
                fprintf(2, ['   the two sides do not look like mirror images (mismatch %.1f, ~1 = alike): ' ...
                    'the middle is less certain than its +- says\n'], B.chi2);
            end
        end
        midUse = A.middle;
        if strcmp(o.useFit, 'B') && ~isempty(B) && isfinite(B.middle), midUse = B.middle; end
        [R.possibleGain, R.offFrac, R.offsetSteps, R.width] = assess(midUse, A);
        showFit(A);
        if isfinite(midUse)
            midTxt = sprintf(['A: the middle between the edges is %+.1f px along the scan from where the round ' ...
                'started (about %+d steps of sted2 %s): %.0f%% of the edge-to-edge distance (%.1f px).'], ...
                midUse, R.offsetSteps, ax, 100 * R.offFrac, R.width);
            if isfinite(R.possibleGain)
                midTxt = sprintf('%s There the spot is about %+.1f%% brighter.', midTxt, 100 * R.possibleGain);
            end
        else
            midTxt = sprintf('A found no middle (%s).', A.msg);
        end
        fprintf('   %s\n', midTxt);
        if o.plot
            f = plotSweep(rec, A, B, sprintf('%s %s, %s %d', mS.name, ax, word, r));
            drawnow;
            if ~isempty(runDir)
                fp = sprintf('round%d.png', r);
                if ~isempty(live), fp = sprintf('round%d_analysis.png', r); end
                try, exportgraphics(f, fullfile(runDir, fp)); catch, end
            end
        end
        if ~isempty(runDir)
            if ~isempty(live), try, live.snapshot(fullfile(runDir, sprintf('round%d.png', r))); catch, end, end
            R.file = fullfile(runDir, sprintf('round%d.mat', r));
            save(R.file, 'R', 'rec', '-v7');
        end

        % ---- check: back to where it was, nothing changes ----
        if checkMode
            R.aligned = withinDone(R);
            R.answer = 'back (check)';
            say(4, {midTxt, sprintf('%s. Now back to where it was.', ...
                ifelse(R.aligned, sprintf('Within %.0f%%: aligned on %s', 100 * o.doneFrac, ax), ...
                sprintf('More than %.0f%%: not aligned on %s', 100 * o.doneFrac, ax)))});
            if ~strcmp(userKind, 'now') && isempty(fatal)
                goAlong(0, 'back to where it was');
            end
            R.resultLines = {midTxt};
            if ~isempty(runDir), save(R.file, 'R', 'rec', '-v7'); end
            return
        end

        % ---- 4. to the middle ----
        say(4, {midTxt});
        R.answer = askUser(r, A, B);
        switch R.answer
            case {'A', 'B'}
                if strcmp(R.answer, 'A'), R.middle = A.middle; else, R.middle = B.middle; end
                lastMove = [NaN NaN NaN];
                goAlong(R.middle, sprintf('to %s''s middle', R.answer));
                R.moveEst = lastMove(1); R.moveDone = lastMove(2); R.moveDist = lastMove(3);
                if strcmp(userKind, 'now'), R.lightAfter = R.lightBefore; return; end
                say(4, {sprintf('Measuring the brightness at %s''s middle.', R.answer)});
                R.lightMiddle = measureLight();
                gm = R.lightMiddle.b / R.lightBefore.b - 1;
                nm = hypot(R.lightBefore.sigma, R.lightMiddle.sigma) / R.lightBefore.b;
                fprintf('   light at the middle: %s  (%+.1f%%)\n', lightText(R.lightMiddle), 100 * gm);
                if gm < -max(o.minGain, 3 * nm)
                    fprintf(2, '   darker than at the start of the round (%+.1f%%): back to the start\n', 100 * gm);
                    say(4, {sprintf('At the middle the spot is darker than at the start of the round (%+.1f%%).', 100 * gm), ...
                        'Going back to where the round started.'});
                    goAlong(0, 'back to where the round started');
                    R.wentBack = true;
                else
                    say(4, {sprintf('At the middle the spot is %+.1f%% compared with the start of the round: staying.', 100 * gm)});
                end
            case 'back'
                goAlong(0, 'back to where the round started');
            otherwise                                                  % STOP: stay
                R.lightAfter = R.lightBefore; R.gain = 0;
                if ~isempty(runDir), save(R.file, 'R', 'rec', '-v7'); end
                return
        end
        if strcmp(userKind, 'now'), R.lightAfter = R.lightBefore; return; end

        % ---- 5. sted1 re-centres ----
        lastCentre = [NaN NaN NaN];
        recentre();
        R.centreSteps = lastCentre(1:2); R.centreDist = lastCentre(3);
        if strcmp(userKind, 'now'), R.lightAfter = R.lightBefore; return; end

        % ---- 6. light after ----
        setLabel(sprintf('round %d: measuring the light', r));
        say(6, {'Measuring the brightness after the round.'});
        R.lightAfter = measureLight();
        R.gain = R.lightAfter.b / R.lightBefore.b - 1;
        noise = hypot(R.lightBefore.sigma, R.lightAfter.sigma) / R.lightBefore.b;
        R.improved = any(strcmp(R.answer, {'A', 'B'})) && ~R.wentBack && R.gain > max(o.minGain, 3 * noise);
        R.done = withinDone(R);
        if ~isempty(o.donePx) && isfinite(R.offFrac)
            fprintf('   middle %.2f px from the start (limit %.2f px): %s\n', R.offFrac * R.width, o.donePx, ifelse(R.done, 'aligned', 'not aligned'));
        end
        fprintf('STEP 6 - light after the round: %s  ->  %+.1f%% (noise %.1f%%): %s\n', lightText(R.lightAfter), ...
            100 * R.gain, 100 * noise, ifelse(R.improved, 'BRIGHTER', 'not brighter'));
        if isfinite(R.offFrac)
            mTxt = sprintf('The middle was %.0f%% of the edge-to-edge distance away (done below %.0f%%).', ...
                100 * R.offFrac, 100 * o.doneFrac);
        else
            mTxt = sprintf('A found no middle (%s): sted2 went back to where the round started.', A.msg);
        end
        R.resultLines = {sprintf('Round %d (sted2 %s): brightness %+.1f%% (noise %.1f%%): %s. %s', ...
            r, ax, 100 * R.gain, 100 * noise, ifelse(R.improved, 'brighter', 'not brighter'), mTxt)};
        if ~isempty(runDir), save(R.file, 'R', 'rec', '-v7'); end
    end

    function E = stepToEdge(dirn, pass, S)
        % Steps in direction dirn, measuring after each, until the
        % brightness is edgeDrop below the best of the round. Big steps while
        % the light is within edgeDrop/2 of the best, smaller near the edge.
        E = struct('reached', false, 'why', '');
        S0 = S;
        P = newPass(pass, dirn, 'steps');
        n0 = numel(rec.t);
        prevB = best; prevR = ringBest;          % light at the point before the next step
        if numel(rec.b) > 0 && rec.ok(end), prevB = rec.b(end); prevR = rec.ringEven(end); end
        sg = ifelse(dirn > 0, '+', '-');
        lvlPct = 100 * (1 - o.edgeDrop);
        setLabel(sprintf('pass %d: steps %s to the edge', pass, sg));
        say(1 + pass, {sprintf('sted2 %s steps %s, %d steps at a time, until the brightness is %.0f%% below the best of this round.', ...
            ax, sg, S, 100 * o.edgeDrop)});
        while true
            k = userStop();
            if ~isempty(k), userKind = k; E.why = ifelse(strcmp(k, 'now'), 'STOP pressed', 'Finish now pressed'); break; end
            if abs(axisCounter() + dirn * S - cnt0) > o.maxSteps
                E.why = sprintf('maxSteps (%d steps from the round''s start) reached', o.maxSteps); break
            end
            fr = stepAndLook(dirn * S, pass, dirn);
            if strcmp(userKind, 'now'), E.why = 'STOP pressed'; break; end
            if ~isempty(fatal), E.why = fatal; break; end
            where = sprintf('sted2 %s moved %+d steps; it is now %+d steps from where this round started.', ...
                ax, fr.moved, rec.cnt(end) - cnt0);
            if fr.located && fr.sat                  % brighter than the camera can show even at its shortest exposure
                say(1 + pass, {where, 'The spot is brighter than the camera can show: not an edge.', ...
                    sprintf('Next: %+d steps.', dirn * S)});
                continue
            end
            lowB = false; lowR = false; nearB = false; nearR = false;
            if fr.located
                best = max(best, fr.b);
                if isfinite(fr.ring), ringBest = max(ringBest, fr.ring); end
                lowB = fr.b < (1 - o.edgeDrop) * best;
                nearB = fr.b >= (1 - o.edgeDrop - 0.03) * best;
                useR = strcmp(o.edgeBy, 'both') && isfinite(fr.ring);
                lowR = useR && fr.ring < (1 - o.edgeDrop) * ringBest;
                nearR = ~useR || fr.ring >= (1 - o.edgeDrop - 0.03) * ringBest;
                bTxt = sprintf('Brightness %.0f%% of the best of this round (the edge: %.0f%%).%s', ...
                    100 * fr.b / best, lvlPct, fr.note);
            else
                bTxt = 'The spot was not found in this picture.';
            end
            if ~fr.located || lowB || lowR
                if fr.located && nearB && nearR               % just past the edge: the scan starts here
                    E.reached = true;
                    E.why = sprintf('%s %.0f%% below the best (%d steps from the round''s start)', ...
                        ifelse(lowB, 'brightness', 'ring symmetry'), ...
                        100 * (1 - ifelse(lowB, fr.b / best, fr.ring / ringBest)), abs(axisCounter() - cnt0));
                    say(1 + pass, {where, bTxt, 'Edge reached.'});
                    break
                end
                % at the smallest step: of the points before and after, the one
                % closer to the edge level
                lvl = 1 - o.edgeDrop;
                if lowB || ~fr.located, qNow = fr.located * fr.b / best; qPrev = prevB / best;
                else, qNow = fr.ring / ringBest; qPrev = prevR / ringBest;
                end
                if S <= o.edgeMinStep && fr.located && abs(qNow - lvl) <= abs(qPrev - lvl) && qNow >= lvl - 0.1
                    E.reached = true;
                    E.why = sprintf('%s %.0f%% below the best, the closest a %d-step step gets (%d steps from the round''s start)', ...
                        ifelse(lowB, 'brightness', 'ring symmetry'), 100 * (1 - qNow), S, abs(axisCounter() - cnt0));
                    say(1 + pass, {where, bTxt, 'Edge reached (as close as these steps get).'});
                    break
                end
                % too far past the edge (or the spot gone): back to the point
                % before it - the same angle back (- steps differ from +
                % steps: the step calibration), further while still past the
                % edge - then on with a quarter of the step
                nBack = backSteps(S, dirn);
                say(1 + pass, {where, bTxt, sprintf('Too far past the edge: back %d steps (the same angle), then on with smaller steps.', nBack)});
                fb = stepAndLook(-dirn * nBack, pass, -dirn);
                for kb = 1:3
                    if ~isempty(fatal) || strcmp(userKind, 'now') || ~fb.located || fb.sat, break; end
                    still = (lowB || ~fr.located) && fb.b < (1 - o.edgeDrop) * best || ...
                        lowR && isfinite(fb.ring) && fb.ring < (1 - o.edgeDrop) * ringBest;
                    if ~still, break; end
                    fb = stepAndLook(-dirn * nBack, pass, -dirn);
                end
                if strcmp(userKind, 'now'), E.why = 'STOP pressed'; break; end
                if ~isempty(fatal), E.why = fatal; break; end
                if ~fb.located, E.why = 'the spot was lost'; break; end
                if S <= o.edgeMinStep
                    E.reached = true;
                    if lowB || ~fr.located, qBack = fb.b / best; else, qBack = fb.ring / ringBest; end
                    E.why = sprintf(['steep edge: within %d steps the %s goes from %.0f%% to %.0f%% of the best; ' ...
                        'the scan starts at the %.0f%% point (%d steps from the round''s start)'], S, ...
                        ifelse(lowB || ~fr.located, 'brightness', 'ring symmetry'), 100 * qPrev, 100 * qNow, ...
                        100 * qBack, abs(axisCounter() - cnt0));
                    say(1 + pass, {sprintf('Steep edge: the scan starts at the %.0f%% point.', 100 * qBack)});
                    break
                end
                S = max(o.edgeMinStep, round(S / 4));
                prevB = fb.b; prevR = fb.ring;
                continue
            end
            prevB = fr.b; prevR = fr.ring;
            nearEdge = fr.b < (1 - o.edgeDrop / 2) * best || ...
                strcmp(o.edgeBy, 'both') && isfinite(fr.ring) && fr.ring < (1 - o.edgeDrop / 2) * ringBest;
            if nearEdge
                S = max(o.edgeMinStep, round(S / 2));
                nxt = sprintf('Next: %+d steps (smaller: close to the edge).', dirn * S);
            else
                % on the top: bigger steps again (A needs the edges; B wants
                % even sampling, so not with B)
                if ~o.withB, S = min(S0, 2 * S); end
                nxt = sprintf('Next: %+d steps.', dirn * S);
            end
            say(1 + pass, {where, bTxt, nxt});
        end
        P.why = E.why;
        endPass(P, n0);
    end

    function n = backSteps(S, dirn)
        % steps in -dirn that tilt the mirror back as far as S steps in dirn did
        n = max(1, abs(mS.stepsForAngle(axi, -mS.angleForSteps(axi, dirn * S))));
    end

    function fr = stepAndLook(n, pass, dirn)
        % One move of n steps of the swept axis (live), settle, picture,
        % record. A picture that saturates: exposure halved, taken again.
        % Sets `fatal` if the counter did not move as asked.
        t0 = tic;
        cur = axisCounter();
        d = [0 0]; d(axi) = n;
        stopped = moveLive(mS, d);
        moved = axisCounter() - cur;
        if ~stopped && sign(n) * moved < 0.5 * abs(n)
            fatal = sprintf(['the counter of %s %s moved %+d steps after a %+d step move: stopped ' ...
                '(check the cube before going on)'], mS.name, ax, moved, n);
        end
        tMove = toc(t0);
        t1 = tic;
        if ~stopped, settleLive(o.settle_s); end
        tSettle = toc(t1);
        t2 = tic;
        note = '';
        exp0 = cam.exposure_ms;
        for k = 1:6
            [~, ~, img] = cam.spot(o.nAvg);
            [~, ~, satRaw] = cutOut(img, lastC);
            if satRaw < 0.98 * fullRaw, break; end
            was = cam.exposure_ms;
            cam.setExposure(was / 2);
            if cam.exposure_ms >= was, break; end         % the camera's shortest exposure
            exposure = cam.exposure_ms;
            nReexposed = nReexposed + 1;
        end
        if cam.exposure_ms < exp0
            note = sprintf([' The spot got brighter than the camera can show: exposure %.3g -> %.3g ms ' ...
                '(brightness is counted per ms, so it stays comparable).'], exp0, cam.exposure_ms);
            fprintf('      (saturated: exposure %.3g -> %.3g ms)\n', exp0, cam.exposure_ms);
        end
        tFrames = toc(t2);
        fr = addFrame(img, struct('frameNo', NaN, 'tCam', NaN, 'queued', 0), pass, dirn, [tMove tSettle tFrames]);
        fr.moved = moved;
        fr.note = note;
        liveSweep();
        rec.tStep(end) = toc(t0);
    end

    function reached = scanAcross(dirn, nSteps, pass)
        % One continuous move of nSteps (in moves of at most chunk), every
        % frame recorded; stops early once the light is edgeDrop below the
        % best after having been well inside again.
        reached = false;
        P = newPass(pass, dirn, 'continuous');
        n0 = numel(rec.t);
        setLabel(sprintf('pass %d: scan %s', pass, ifelse(dirn > 0, '+', '-')));
        say(1 + pass, {sprintf('sted2 %s moves %+d steps in one go while the camera records.', ax, dirn * nSteps)});
        startCnt = axisCounter();
        goal = startCnt + dirn * nSteps;
        goal = min(max(goal, cnt0 - o.maxSteps), cnt0 + o.maxSteps);
        inside = false; nLow = 0; nLost = 0; seen = false; lastUi = -inf; prevCnt = startCnt;
        recentR = []; allB = [];                  % decisions on medians of the last frames (noise)
        why = '';
        cam.streamStart(o.nQueue);
        streamCleanup = onCleanup(@() stopStream(cam));
        try
            while true
                if ~mS.isMoving()
                    remaining = goal - axisCounter();
                    if dirn * remaining <= 0, why = sprintf('planned %d steps done', nSteps); break; end
                    d = [0 0]; d(axi) = dirn * min(abs(remaining), chunk);
                    mS.startMoveBy(d);
                end
                [img, info] = cam.streamNext();
                [fr, qL] = addFrame(img, info, pass, dirn, [NaN NaN NaN]);
                c = rec.cnt(end);
                if dirn * (c - prevCnt) < -50 || dirn * (c - startCnt) < -50
                    fatal = sprintf('the counter of %s %s went the wrong way (%d -> %d during a %s scan): stopped', ...
                        mS.name, ax, prevCnt, c, ifelse(dirn > 0, '+', '-'));
                    why = fatal; break
                end
                prevCnt = c;
                if fr.located
                    seen = true; nLost = 0;
                end
                if fr.ok                                  % located and not saturated
                    allB(end + 1) = fr.b; %#ok<AGROW>
                    if isfinite(fr.ring), recentR = [recentR(max(1, end - 3):end), fr.ring]; end
                    bm = median(allB(max(1, end - 4):end));               % now: median of the last 5
                    if numel(allB) >= 9, best = max(best, median(allB(end - 8:end))); end   % best: of 9 (a max of
                    % noisy values creeps up), and a drop must be clear of the frame-to-frame noise
                    sig = 0;                                  % (second differences: the trend of a slope drops out)
                    if numel(allB) >= 7, sig = 1.4826 * median(abs(diff(allB, 2))) / sqrt(6) * 1.25 / sqrt(5); end
                    useR = strcmp(o.edgeBy, 'both') && ~isempty(recentR);
                    rm = NaN;
                    if useR, rm = median(recentR); ringBest = max(ringBest, rm); end
                    % inside = clearly good again (by everything that counts), so the
                    % low frames where the scan started do not stop it
                    if bm >= (1 - o.edgeDrop / 2) * best && (~useR || rm >= (1 - o.edgeDrop / 2) * ringBest)
                        inside = true;
                    end
                    % the far edge lies beyond where the round started: no stop before that
                    past = dirn * (c - cnt0) > 0;
                    lowB = past && bm < (1 - o.edgeDrop) * best - 2 * sig;
                    lowR = past && useR && rm < (1 - o.edgeDrop) * ringBest;
                    if inside, nLow = (nLow + 1) * (lowB || lowR); end
                elseif ~fr.located
                    nLost = nLost + 1;
                end
                if fr.located && fr.edgeDist < 60
                    why = sprintf('the spot is %.0f px from the sensor edge', fr.edgeDist);
                elseif seen && nLost >= o.stopFrames + 1
                    why = 'the spot was lost';
                elseif nLow >= o.stopFrames
                    reached = true;
                    why = sprintf('%.0f%% below the best on this side', 100 * o.edgeDrop);
                end
                if ~isempty(live)
                    if info.t - lastUi >= 0.25                % the picture 4x per s
                        lastUi = info.t;
                        live.update(double(img), [fr.cx fr.cy], qL);
                        liveSweep();
                    end
                    k = live.stopRequested;
                    if ~isempty(k)
                        userKind = k;
                        why = ifelse(strcmp(k, 'now'), 'STOP pressed', 'Finish now pressed');
                    end
                end
                if ~isempty(why), break; end
            end
        catch err
            mS.stop();
            stopStream(cam);
            rethrow(err);
        end
        mS.stop();
        stopStream(cam);
        P.why = why;
        endPass(P, n0);
    end

    function P = newPass(pass, dirn, how)
        P = struct('pass', pass, 'dir', dirn, 'why', '', 'cntStart', axisCounter(), 'cntEnd', NaN, ...
            'nFrames', 0, 'how', how);
        fprintf('   pass %d (%s, %s) ... ', pass, ifelse(dirn > 0, '+', '-'), how);
    end

    function endPass(P, n0)
        P.cntEnd = axisCounter();
        P.nFrames = numel(rec.t) - n0;
        passes(end + 1) = P;
        i = (n0 + 1):numel(rec.t);
        tm = '';
        if ~isempty(i)
            T = [rec.tStep(i) rec.tMove(i) rec.tSettle(i) rec.tFrames(i)];
            okT = all(isfinite(T), 2);
            if any(okT)
                m = mean(T(okT, :), 1);
                tm = sprintf(' [%.1f s per step: move %.1f, settle %.1f, pictures %.1f, the rest %.1f]', ...
                    m(1), m(2), m(3), m(4), m(1) - sum(m(2:4)));
            end
        end
        fprintf('%d frames, counter %d -> %d: %s%s\n', P.nFrames, P.cntStart, P.cntEnd, P.why, tm);
    end

    function stopped = moveLive(m, d)
        % a move, showing camera frames while it runs (if there is a live
        % window); STOP stops the mirror at once
        stopped = false;
        if isempty(live), m.moveBy(d); return; end
        m.startMoveBy(d);
        while m.isMoving()
            cam.spot(1);                                   % the onSpot hook updates the window
            if strcmp(userStop(), 'now')
                m.stop(); stopped = true; userKind = 'now'; return
            end
        end
    end

    function settleLive(sec)
        if isempty(live), pause(sec); return; end
        t0 = tic;
        while toc(t0) < sec
            cam.spot(1);
        end
    end

    function goAlong(sTarget, what)
        % sted2 to position sTarget along this round's scan line (camera-
        % guided; across the line it stays as it is). sted1 does not move.
        if ~isfinite(sTarget) || ~all(isfinite(u)) || ~all(isfinite(cRef))
            fprintf(2, '   no valid target to go to (%s): the mirrors stay where they are\n', what);
            return
        end
        cNow = cam.spot(o.nAvg);
        if all(isfinite(cNow)), lastC = cNow; end
        vdir = [-u(2) u(1)];
        tgt = cRef + sTarget * u + ((cNow - cRef) * vdir') * vdir;
        nEst = stepsAlong(sTarget);
        fprintf('   %s %s %s, camera-guided\n', mS.name, ax, what);
        setLabel(sprintf('%s %s %s', mS.name, ax, what));
        say(4, {sprintf(['sted2 %s goes %s: about %+d steps. Guided by the camera: it moves until the spot is ' ...
            'where it was seen at that point of the scan.'], ax, what, nEst)});
        r1 = steerLive(mS, tgt, ax, models.(ax));
        models.(ax) = r1.model;
        sayMove(mS, r1, what);
        d = r1.endCounter - r1.startCounter;
        lastMove = [nEst d(axi) r1.finalDist_px];
        say(4, {sprintf('sted2 %s moved %+d steps (%s); the spot is %.2f px from where it should be.', ...
            ax, d(axi), what, r1.finalDist_px)});
    end

    function recentre()
        cNow = cam.spot(o.nAvg);
        fprintf('STEP 5 - %s re-centres the spot\n', mC.name);
        setLabel(sprintf('%s re-centres', mC.name));
        say(5, {sprintf('sted1 moves the spot back to the camera centre (it is %.1f px away).', norm(cNow - target))});
        r2 = steerLive(mC, target, 'xy', modelC);
        modelC = r2.model;
        sayMove(mC, r2, 'centring');
        d = r2.endCounter - r2.startCounter;
        lastCentre = [d(:)' r2.finalDist_px];
        say(5, {sprintf('sted1 moved x %+d, y %+d steps; the spot is %.2f px from the centre.', d, r2.finalDist_px)});
    end

    function r = steerLive(m, tgt, axes_, model)
        r = steerMirrorToSpot(m, tgt, struct('axes', axes_, 'camera', cam, 'tol_px', o.centreTol_px, ...
            'maxStep', chunk, 'maxNetSteps', 2 * o.maxSteps + 1000, 'model', model, 'settle_s', o.settle_s, ...
            'nAvg', o.nAvg, 'outDir', '', 'plot', false, 'verbose', false, 'live', false, ...
            'stopFcn', @() strcmp(userStop(), 'now'), 'chunk', chunk, 'liveMoves', ~isempty(live)));
    end

    function L = measureLight()
        % Brightness per ms of exposure (mean and its standard error over
        % nLight frames), from frames that are not saturated: if the
        % camera saturates, the exposure is shortened first. nSat = pixels
        % at >= 98% of full scale at the exposure the measurement began with.
        L = struct('b', NaN, 'sigma', NaN, 'exposure_ms', NaN, 'nSat', 0, 'satExposure_ms', cam.exposure_ms, ...
            'reexposed', false, 'c', [NaN NaN], 'ok', false, 'ring', NaN, 'shape', NaN);
        [v, cs, nSat, ok, ring] = lightFrames();
        L.nSat = nSat;
        if nSat > 0
            cam.autoExpose(o.exposurePeak);
            L.reexposed = true;
            [v, cs, ~, ok, ring] = lightFrames();
        end
        L.b = mean(v); L.sigma = std(v) / sqrt(numel(v));
        L.exposure_ms = cam.exposure_ms;
        L.c = mean(cs(ok, :), 1);
        if ~any(ok), L.c = cs(end, :); end
        L.ok = any(ok);
        L.ring = ring; L.shape = ring;
    end

    function [v, cs, nSat, ok, ring] = lightFrames()
        n = o.nLight;
        v = zeros(n, 1); cs = zeros(n, 2); ok = false(n, 1); nS = zeros(n, 1);
        for k = 1:n
            [c, q, img] = cam.spot(1);
            % brightness from the cut-out around the spot, exactly as for the
            % recorded frames (so the round's best and its frames compare)
            ok(k) = q.ok || startsWith(q.msg, 'saturated');
            cc = c; if ~ok(k) || ~all(isfinite(cc)), cc = lastC; end
            crop = cutOut(img, cc);
            [~, qc] = ThorlabsCamera.spotCentroid(crop, false, fullRaw * sc^2);
            v(k) = qc.total / cam.exposure_ms;
            cs(k, :) = c;
            nS(k) = nnz(img >= 0.98 * fullRaw);
        end
        nSat = round(mean(nS));
        [~, q] = cam.spot(o.nAvg);
        ring = q.ringEven; if ~isfinite(ring), ring = 1; end
    end

    function ch = askUser(r, A, B)
        % 'B', 'A', 'back' or 'stay' (after STOP)
        if strcmp(userKind, 'now') || ~isempty(fatal), ch = 'stay'; return; end
        okA = isfinite(A.middle); okB = ~isempty(B) && isfinite(B.middle);
        def = upper(o.useFit);
        if strcmp(def, 'B') && ~okB, def = 'A'; end
        if strcmp(def, 'A') && ~okA, def = ifelse(okB, 'B', 'back'); end
        if ~o.ask, ch = def; return; end
        if ~isempty(o.answerFcn)
            ch = o.answerFcn(struct('round', r, 'A', A, 'B', B, 'default', def, 'rec', rec));
            if (strcmp(ch, 'A') && ~okA) || (strcmp(ch, 'B') && ~okB), ch = 'back'; end   % no such middle
            return
        end
        stepsTo = @(s) stepsAlong(s);
        lines = {sprintf('Round %d, %s %s: scanned from %+.1f to %+.1f px along the sweep.', r, mS.name, ax, ...
            min(rec.s), max(rec.s))};
        if okB
            lines{end + 1} = sprintf('B (whole picture, rings): middle %+.2f +- %.2f px (about %+d steps from here); mirror mismatch %.1f', ...
                B.middle, B.sigma, stepsTo(B.middle), B.chi2);
        elseif ~isempty(B)
            lines{end + 1} = sprintf('B: no middle (%s)', B.msg);
        end
        if okA
            lines{end + 1} = sprintf('A (brightness / shape curves): middle %+.2f +- %.2f px (about %+d steps from here)', ...
                A.middle, A.sigma, stepsTo(A.middle));
        else
            lines{end + 1} = sprintf('A: no middle (%s)', A.msg);
        end
        lines{end + 1} = 'See the live camera window. Where should sted2 go?';
        bt = {};
        if okB, bt{end + 1} = 'Go to B''s middle'; end
        if okA, bt{end + 1} = 'Go to A''s middle'; end
        bt{end + 1} = 'Back to the round''s start';
        dflt = bt{1};
        if strcmp(def, 'A') && okA, dflt = 'Go to A''s middle'; end
        tmr = startLiveTimer();
        try
            if numel(bt) == 3
                a = questdlg(lines, sprintf('sweep round %d', r), bt{1}, bt{2}, bt{3}, dflt);
            elseif numel(bt) == 2
                a = questdlg(lines, sprintf('sweep round %d', r), bt{1}, bt{2}, dflt);
            else
                a = questdlg(lines, sprintf('sweep round %d', r), bt{1}, dflt);
            end
        catch
            a = '';
        end
        stopLiveTimer(tmr);
        if contains(a, 'B''s'), ch = 'B';
        elseif contains(a, 'A''s'), ch = 'A';
        else, ch = 'back';                          % also when the dialog was closed
        end
        fprintf('   your answer: %s\n', ifelse(isempty(a), '(closed) back to the start', a));
    end

    function n = stepsAlong(s)
        % rough steps of the swept axis from where the spot is now to position s
        n = 0;
        if ~isfinite(s) || ~all(isfinite(u)), return; end
        n = stepsFor(s - (lastC - cRef) * u');
        if ~isfinite(n), n = 0; end
    end

    function n = stepsFor(dsPx)
        % steps of the swept axis that move the spot dsPx along the scan
        % line: px per step from this round's across pass (many steps, one
        % direction); for the other direction scaled with the json step
        % calibration (+ and - steps differ)
        n = NaN;
        good = rec.ok & ~rec.sat & isfinite(rec.s);
        sel = good & rec.pass == 2;
        if nnz(sel) < 3, sel = good; end
        if ~isfinite(dsPx) || nnz(sel) < 3 || max(rec.cnt(sel)) <= min(rec.cnt(sel)), return; end
        pf = polyfit(rec.cnt(sel), rec.s(sel), 1);    % px per counter step, made in that pass's direction
        if abs(pf(1)) < eps, return; end
        dPass = sign(median(rec.dir(sel)));
        n = dsPx / pf(1);
        if n ~= 0 && sign(n) ~= dPass
            aPass = abs(mS.angleForSteps(axi, 100 * dPass));
            aOther = abs(mS.angleForSteps(axi, -100 * dPass));
            if aOther > 0, n = n * aPass / aOther; end
        end
        n = round(n);
    end

    function tf = withinDone(Rk)
        % aligned: middle within donePx camera px (absolute) or, without
        % donePx, within doneFrac of the edge-to-edge distance
        if ~isfinite(Rk.offFrac), tf = false;
        elseif ~isempty(o.donePx), tf = Rk.offFrac * Rk.width <= o.donePx;
        else, tf = Rk.offFrac <= o.doneFrac;
        end
    end

    function [g, offFrac, nSteps, width] = assess(mid, A)
        % How far the middle is from where the round started: as a share of
        % the edge-to-edge distance and in steps; and how much brighter the
        % fitted brightness is there than where the round started.
        g = NaN; offFrac = NaN; nSteps = NaN; width = NaN;
        good = rec.ok & ~rec.sat & isfinite(rec.s);
        if nnz(good) < 3 || ~isfinite(mid), return; end
        width = max(rec.s(good)) - min(rec.s(good));
        offFrac = abs(mid) / max(width, eps);
        nSteps = stepsFor(mid);
        F = A.bright;
        if ~isempty(F) && ~isempty(F.curve)
            [sC, iu] = unique(F.curve(:, 1));
            yC = F.curve(iu, 2);
            if min(sC) <= min(0, mid) && max(sC) >= max(0, mid)
                y0 = interp1(sC, yC, 0);
                if y0 > 0, g = interp1(sC, yC, mid) / y0 - 1; end
            end
        end
    end

    function [ok, verdict, lines] = checkVerdict()
        % After the check rounds: every axis close enough to its middle, the
        % spot centred, and the light the same as before the check.
        lines = {};
        ok = numel(rounds) == numel(axList) && isempty(fatal) && ~strcmp(userKind, 'now');
        for k = 1:numel(rounds)
            Rk = rounds(k);
            if ~isfinite(Rk.offFrac)
                why = 'too few pictures';
                if ~isempty(Rk.A) && ~isempty(Rk.A.msg), why = Rk.A.msg; end
                lines{end + 1} = sprintf('sted2 %s: could not tell - no middle found (%s).', Rk.axis, why); %#ok<AGROW>
                ok = false;
                continue
            end
            gTxt = '';
            if isfinite(Rk.possibleGain), gTxt = sprintf('; there the spot would be %+.1f%% brighter', 100 * Rk.possibleGain); end
            if Rk.aligned
                lines{end + 1} = sprintf(['sted2 %s: ALIGNED - the middle between the edges is %.1f px (about %d steps) ' ...
                    'from here: %.0f%% of the edge-to-edge distance (limit %.0f%%)%s.'], Rk.axis, abs(Rk.middleA), ...
                    abs(Rk.offsetSteps), 100 * Rk.offFrac, 100 * o.doneFrac, gTxt); %#ok<AGROW>
            else
                lines{end + 1} = sprintf(['sted2 %s: NOT YET ALIGNED - the middle is %.1f px away (about %+d steps of ' ...
                    'sted2 %s): %.0f%% of the edge-to-edge distance (limit %.0f%%)%s.'], Rk.axis, abs(Rk.middleA), ...
                    Rk.offsetSteps, Rk.axis, 100 * Rk.offFrac, 100 * o.doneFrac, gTxt); %#ok<AGROW>
                ok = false;
            end
        end
        if ~isempty(fatal) || strcmp(userKind, 'now')
            verdict = 'NOT FINISHED';
            lines{end + 1} = ['The check did not finish: ' ifelse(isempty(fatal), 'STOP pressed', fatal) '.'];
            return
        end
        [cE, qE] = cam.spot(o.nAvg);
        dC = norm(cE - target);
        centred = qE.ok && dC <= o.checkCentre_px;
        if centred
            lines{end + 1} = sprintf('Spot: %.1f px from the camera centre (limit %.1f px).', dC, o.checkCentre_px);
        else
            lines{end + 1} = sprintf('Spot: %.1f px from the camera centre (limit %.1f px): sted1 should re-centre it (alignStedBeam does).', ...
                dC, o.checkCentre_px);
            ok = false;
        end
        if ~isempty(rounds)
            setLabel('check: brightness after');
            Lend = measureLight();
            back = Lend.b / rounds(1).lightBefore.b;
            lines{end + 1} = sprintf('After the check the brightness is %.1f%% of what it was before (the mirrors went back).', 100 * back);
            if abs(back - 1) > 0.05
                lines{end + 1} = 'That differs by more than 5%: the mirrors may not be exactly where they were.';
            end
        end
        if ok, verdict = 'ALIGNED'; else, verdict = 'NOT YET ALIGNED (run alignStedBeam)'; end
        fprintf('\n==== CHECK: %s ====\n', verdict);
        fprintf('  %s\n', lines{:});
    end

    function tmr = startLiveTimer()
        % keeps the live window going while waiting for an answer
        tmr = [];
        if isempty(live), return; end
        tmr = timer('Name', 'sweepAxisLive', 'ExecutionMode', 'fixedSpacing', 'Period', 0.3, 'BusyMode', 'drop', ...
            'TimerFcn', @(~, ~) liveTick());
        start(tmr);
    end

    function liveTick()
        try
            if ~cam.inUse(), cam.spot(1); end
        catch
        end
    end

    function stopLiveTimer(tmr)
        if ~isempty(tmr) && isvalid(tmr), stop(tmr); delete(tmr); end
    end

    function [fr, qL] = addFrame(img, info, pass, dirn, tm)
        % Cut out the picture around the spot (analysis pixels), measure it,
        % and append one row to the recording.
        [crop, org, satRaw] = cutOut(img, lastC);
        [cq, q] = ThorlabsCamera.spotCentroid(crop, false, fullRaw * sc^2);
        if ~q.ok && startsWith(q.msg, 'spot within')   % the cut-out's own border, not the sensor's
            q.ok = true; q.msg = '';
        end
        c = sc * (cq + org - 1) - (sc - 1) / 2;         % full-sensor camera pixels
        edgeDist = min([c(1) - 1, c(2) - 1, cam.width - c(1), cam.height - c(2)]);
        sat = satRaw >= 0.98 * fullRaw;
        % a saturated spot is still a spot (brighter than the camera shows), not a lost one
        ok = (q.ok || startsWith(q.msg, 'saturated')) && all(isfinite(c));
        if ok, lastC = c; end
        ring = q.ringEven;
        k = numel(rec.t) + 1;
        rec.t(k, 1) = toc(T0);       rec.tCam(k, 1) = info.tCam;    rec.frameNo(k, 1) = info.frameNo;
        rec.queued(k, 1) = info.queued;
        rec.pass(k, 1) = pass;       rec.dir(k, 1) = dirn;          rec.cnt(k, 1) = axisCounter();
        rec.cx(k, 1) = c(1);         rec.cy(k, 1) = c(2);           rec.ok(k, 1) = ok;
        rec.snr(k, 1) = q.snr;       rec.total(k, 1) = q.total;     rec.b(k, 1) = q.total / exposure;
        rec.peakFrac(k, 1) = satRaw / fullRaw;   rec.sat(k, 1) = sat;
        rec.radius(k, 1) = q.radius * sc;        rec.roundness(k, 1) = q.roundness;
        rec.symmetry(k, 1) = q.symmetry;         rec.ringEven(k, 1) = ring;
        rec.shape(k, 1) = ring;                  % A's "shape": the ring symmetry
        rec.edgeDist(k, 1) = edgeDist;
        rec.orgX(k, 1) = org(1);     rec.orgY(k, 1) = org(2);
        rec.expo(k, 1) = exposure;
        rec.tMove(k, 1) = tm(1);     rec.tSettle(k, 1) = tm(2);     rec.tFrames(k, 1) = tm(3);
        rec.tStep(k, 1) = NaN;
        rec.crop{k, 1} = uint16(max(crop, 0));
        s = NaN;
        if all(isfinite(u)) && ok, s = (c - cRef) * u'; end
        fr = struct('located', ok, 'sat', sat, 'ok', ok && ~sat, 'b', q.total / exposure, 'ring', ring, ...
            'edgeDist', edgeDist, 'cx', c(1), 'cy', c(2), 's', s);
        qL = struct('ok', ok, 'msg', q.msg, 'total', q.total, 'exposure_ms', exposure, 'radius', q.radius * sc);
    end

    function [crop, org, satRaw] = cutOut(img, cc)
        % (2*cropHalf+1)^2 analysis pixels around cc (camera px); org = the
        % cut-out's first analysis pixel on the whole (summed) sensor.
        h = o.cropHalf;
        W = floor(cam.width / sc); H = floor(cam.height / sc);
        cs = (cc + (sc - 1) / 2) / sc;                  % camera px -> analysis px
        x0 = min(max(round(cs(1)) - h, 1), max(W - 2 * h, 1));
        y0 = min(max(round(cs(2)) - h, 1), max(H - 2 * h, 1));
        x1 = min(x0 + 2 * h, W); y1 = min(y0 + 2 * h, H);
        raw = img((sc * (y0 - 1) + 1):(sc * y1), (sc * (x0 - 1) + 1):(sc * x1));
        satRaw = double(max(raw(:)));
        rr = double(raw);
        if sc == 2
            crop = rr(1:2:end, 1:2:end) + rr(2:2:end, 1:2:end) + rr(1:2:end, 2:2:end) + rr(2:2:end, 2:2:end);
        else
            crop = rr;
        end
        org = [x0 y0];
    end

    function uu = lineDir(good)
        % the line the spot moves on (main direction of the located spots),
        % + = the way the counter goes up. Before the spot has moved far
        % enough to tell: this axis' line from an earlier round, else the
        % way the spot went from the round's start. Always oriented by the
        % counter, so the first points are not drawn on the wrong side.
        C = [rec.cx rec.cy];
        uu = uKnown.(ax);
        if isempty(uu), uu = [0 0]; uu(axi) = 1; end
        if any(good)
            D0 = C(good, :) - cRef;
            [dMax, iMax] = max(sqrt(sum(D0 .^ 2, 2)));
            if isempty(uKnown.(ax)) && dMax >= 0.5, uu = D0(iMax, :) / dMax; end
        end
        if nnz(good) >= 3
            D = C(good, :) - mean(C(good, :), 1);
            [~, ~, V] = svd(D, 'econ');
            v1 = V(:, 1)';
            if max(abs(D * v1')) >= 2, uu = v1; end      % moved enough to tell
        end
        if any(good)
            sTmp = (C(good, :) - cRef) * uu';
            if sum(sTmp .* (rec.cnt(good) - cnt0)) < 0, uu = -uu; end
        end
        uu = uu / norm(uu);
    end

    function liveSweep()
        % the round's pictures so far in the live window's A panels
        if isempty(live), return; end
        good = rec.ok & ~rec.sat;
        if ~any(good), return; end
        uu = lineDir(good);
        s = ([rec.cx rec.cy] - cRef) * uu';
        live.sweepPoints(s(good), 100 * rec.b(good) / max(best, eps), rec.ringEven(good), rec.dir(good) > 0);
        live.sweepStartPoint(100 * startPt(1) / max(best, eps), startPt(2));
    end

    function showFit(A)
        % A's fits, edges and middle in the live window
        if isempty(live), return; end
        good = rec.ok & ~rec.sat & isfinite(rec.s);
        k = 100 / max(best, eps);
        live.sweepPoints(rec.s(good), k * rec.b(good), rec.ringEven(good), rec.dir(good) > 0);
        live.sweepStartPoint(k * startPt(1), startPt(2));
        bC = []; rC = [];
        if ~isempty(A.bright) && ~isempty(A.bright.curve), bC = [A.bright.curve(:, 1), k * A.bright.curve(:, 2)]; end
        if ~isempty(A.shape) && ~isempty(A.shape.curve), rC = A.shape.curve; end
        live.sweepFit(bC, rC, A.middle, A.edges);
    end

    function finishRec()
        % The scan line, every frame's position along it (s, px from the
        % round's start; + = the axis' + direction) and across it.
        good = rec.ok & ~rec.sat;
        C = [rec.cx rec.cy];
        rec.cRef = cRef;
        u = lineDir(good);
        rec.u = u;
        rec.v = [-u(2) u(1)];
        sG = (C(good, :) - cRef) * u';
        if numel(sG) >= 3 && max(sG) - min(sG) >= 2, uKnown.(ax) = u; end   % for the next round of this axis
        % time base: the camera's own time stamps if every frame has one,
        % else when each frame was fetched
        tb = rec.t;
        if all(isfinite(rec.tCam)) && all(diff(rec.tCam) > 0)
            tb = rec.tCam - rec.tCam(1) + rec.t(1);
        end
        rec.tb = tb;
        s = NaN(size(rec.t));
        across = NaN(size(rec.t));
        s(good) = (C(good, :) - cRef) * u';
        across(good) = (C(good, :) - cRef) * rec.v';
        fromTime = false(size(s));
        for p = unique(rec.pass)'
            ip = find(rec.pass == p);
            g = ip(good(ip));
            bad = ip(~good(ip));
            if numel(g) < 3, continue; end
            for i = bad'
                [dt, ord] = sort(abs(tb(g) - tb(i)));
                if dt(1) > 3, continue; end              % more than 3 s from any located frame
                nn = g(ord(1:min(15, numel(ord))));
                if max(tb(nn)) - min(tb(nn)) < eps
                    s(i) = mean(s(nn));
                else
                    pf = polyfit(tb(nn) - tb(i), s(nn), 1);
                    s(i) = pf(2);
                end
                fromTime(i) = true;
            end
        end
        rec.s = s;
        rec.across = across;
        rec.sFromTime = fromTime;
        rec.scale = sc;
        rec.cropHalf = o.cropHalf;
        rec.exposure_ms = exposure;
        rec.axis = ax;
        rec.mirror = mS.name;
        rec.cnt0 = cnt0;
        rec.score = o.edgeBy;
    end

    function n = lostFrames()
        n = 0;
        f = rec.frameNo(isfinite(rec.frameNo));
        if numel(f) > 1, n = sum(max(diff(f) - 1, 0)); end
    end

    function c = axisCounter()
        p = mS.getPosition();
        c = p(axi);
    end

    function sayMove(m, r, what)
        d = r.endCounter - r.startCounter;
        why = '';
        if ~(r.finalDist_px <= max(1, 2 * o.centreTol_px)), why = sprintf(' (%s)', r.reason); end
        fprintf('      %s %s: x %+d, y %+d steps (%d moves) -> spot %.2f px from its target%s\n', ...
            m.name, what, d, size(r.trace, 1), r.finalDist_px, why);
    end

    function say(stage, body)
        % in words, in the live window: round, step, what moves where
        if ischar(body), body = {body}; end
        if isnumeric(stage) && ~isempty(stage)
            if checkMode
                nm = {'step 1/4: brightness at the start', 'step 2/4: to the first edge', ...
                    'step 3/4: across to the other edge', 'step 4/4: the middle, then back to where it was'};
                hdr = sprintf('CHECK  |  sted2 %s (axis %d of %d)  |  %s', ax, r, nMax, nm{min(stage, 4)});
            else
                nm = {'step 1/6: brightness at the start', 'step 2/6: to the first edge', ...
                    'step 3/6: across to the other edge', 'step 4/6: sted2 to the middle', ...
                    'step 5/6: sted1 re-centres the spot', 'step 6/6: brightness after the round'};
                hdr = sprintf('ROUND %d of up to %d  |  sted2 %s  |  %s', r, nMax, ax, nm{stage});
            end
        elseif strcmpi(stage, 'green')
            hdr = 'GREEN LASER  |  is the green spot at the camera centre?';
        elseif strcmpi(stage, 'overlap')
            hdr = 'GREEN vs STED  |  how far apart are the two spots?';
        else
            hdr = 'START  |  sted1 centres the spot on the camera';
        end
        lastSay = [{hdr}; body(:)];
        if ~isempty(live), live.explain(lastSay); end
    end

    function k = userStop()
        k = userKind;
        if ~isempty(live)
            drawnow;
            if ~isempty(live.stopRequested), k = live.stopRequested; end
        end
    end

    function setLabel(s)
        if ~isempty(live), live.label = s; end
    end

    function t = roundText(R)
        pl = '';
        for k = 1:numel(R.passes)
            p = R.passes(k);
            pl = sprintf('%s    pass %d (%s, %s): counter %d -> %d, %d frames: %s\n', pl, p.pass, ...
                ifelse(p.dir > 0, '+', '-'), p.how, p.cntStart, p.cntEnd, p.nFrames, p.why);
        end
        lb = ''; la = '';
        if ~isempty(R.lightBefore), lb = lightText(R.lightBefore); end
        if ~isempty(R.lightAfter), la = lightText(R.lightAfter); end
        bl = '';
        if ~isempty(R.B)
            zl = '';
            for k = 1:numel(R.B.zoneNames)
                zl = sprintf('%s%s %.0f-%.0f px: middle %+.2f, lopsided %.2f;  ', zl, R.B.zoneNames{k}, ...
                    R.B.zones(k, 1) * sc, R.B.zones(k, 2) * sc, R.B.zoneMiddles(k), R.B.lopsidedAtMiddle(k));
            end
            bl = sprintf('    B: middle %+.2f +- %.2f px, mirror mismatch %.2f; zones: %s\n', R.middleB, R.sigmaB, R.chi2, zl);
        end
        t = sprintf(['  round %d (%s %s): edge after %d steps, scan planned %d steps; %d frames (%.1f s per step)\n%s' ...
            '    A: middle %+.2f +- %.2f px = %.0f%% of the edge-to-edge distance (%.1f px), about %+d steps%s\n%s'], ...
            R.round, mS.name, R.axis, R.edgeSteps, R.scanPlan, R.nFrames, R.secPerStep, pl, R.middleA, R.sigmaA, ...
            100 * R.offFrac, R.width, R.offsetSteps, ...
            ifelse(isfinite(R.possibleGain), sprintf(', %+.1f%% brighter there (fit)', 100 * R.possibleGain), ''), bl);
        if checkMode
            t = sprintf('%s    check: back to where it was;  light at the start: %s\n', t, lb);
            return
        end
        t = sprintf('%s    answer: %s\n', t, R.answer);
        if isfinite(R.moveDone)
            lm = '';
            if ~isempty(R.lightMiddle)
                lm = sprintf(';  light there %.4g /ms (%+.1f%%)', R.lightMiddle.b, ...
                    100 * (R.lightMiddle.b / R.lightBefore.b - 1));
            end
            t = sprintf('%s    sted2 %s to the middle: about %+d steps planned, %+d made, spot %.2f px from the middle%s%s\n', ...
                t, R.axis, R.moveEst, R.moveDone, R.moveDist, lm, ifelse(R.wentBack, ' - darker: went back', ''));
        end
        if all(isfinite(R.centreSteps))
            t = sprintf('%s    %s re-centred: x %+d, y %+d steps, spot %.2f px from the centre\n', ...
                t, mC.name, R.centreSteps, R.centreDist);
        end
        if ~isempty(R.lightAfter) && ~isempty(R.lightBefore)
            thr = max(o.minGain, 3 * hypot(R.lightBefore.sigma, R.lightAfter.sigma) / R.lightBefore.b);
            t = sprintf('%s    light before: %s;  after: %s;  %+.1f%% (%s)\n', t, lb, la, 100 * R.gain, ...
                ifelse(R.improved, 'brighter', sprintf('below the %.1f%% that counts as brighter', 100 * thr)));
        end
    end

    function txt = summaryText()
        if checkMode
            body = sprintf('  %s\n', checkLines{:});
        else
            body = '';
        end
        gl = '';
        if green.checked
            if green.found
                gl = sprintf('green laser first: spot at (%.1f, %.1f) px, %.2f px from the camera centre (limit %.1f px) at %.3g ms: %s\n', ...
                    green.spot, green.dist, green.tol_px, green.exposure_ms, ifelse(green.ok, 'OK', ['NOT OK - ' green.msg]));
            else
                gl = sprintf('green laser first: %s\n', green.msg);
            end
            if isfield(green, 'colourMsg') && ~isempty(green.colourMsg)
                gl = sprintf('%s    %s\n', gl, green.colourMsg);
            end
            if isfield(green, 'tries') && green.tries > 1
                gl = sprintf('%s    checked %d times (fixed by hand in between)\n', gl, green.tries);
            end
        end
        ol = '';
        if overlap.measured
            if isfinite(overlap.dist)
                ol = sprintf('green vs STED after aligning: green (%.2f, %.2f) px, STED (%.2f, %.2f) px: %s\n', ...
                    overlap.green, overlap.sted, overlap.msg);
            else
                ol = sprintf('green vs STED after aligning: %s\n', overlap.msg);
            end
        end
        txt = sprintf(['\n==== %s  %s ====\n%s' ...
            '%s %s moved, %s re-centres; edge = %.0f%% below the best (%s); %d round(s)\n%s%s' ...
            'final : spot %.2f px from the target, brightness %.4g /ms\n%s' ...
            'counters: %s %s -> %s,  %s %s -> %s\n' ...
            'stopped: %s\n'], ...
            upper(o.mode), datestr(now, 'yyyy-mm-dd HH:MM:SS'), gl, mS.name, axList, mC.name, 100 * o.edgeDrop, o.edgeBy, ...
            numel(rounds), txtRounds, body, norm(cFin - target), res.finalBrightness, ol, ...
            mS.name, mat2str(startS), mat2str(mS.getPosition()), mC.name, mat2str(startC), mat2str(mC.getPosition()), ...
            stopReason);
    end

    function writeSummary()
        fid = fopen(fullfile(runDir, 'summary.txt'), 'w');
        if fid < 0, return; end
        if exist('txt', 'var') && ~isempty(txt)
            fprintf(fid, '%s', txt);
        else
            fprintf(fid, '==== %s (in progress) %s %s ====\n%s', o.mode, mS.name, axList, txtRounds);
        end
        fclose(fid);
    end
end

% =====================================================================
function R = emptyRound(r, ax)
R = struct('round', r, 'axis', ax, 'middleA', NaN, 'sigmaA', NaN, 'middleB', NaN, 'sigmaB', NaN, 'chi2', NaN, ...
    'answer', '', 'middle', NaN, 'width', NaN, 'offFrac', NaN, 'offsetSteps', NaN, 'possibleGain', NaN, ...
    'aligned', false, 'done', false, 'wentBack', false, 'lightBefore', [], 'lightMiddle', [], 'lightAfter', [], ...
    'gain', NaN, 'improved', false, 'passes', [], 'edgeSteps', NaN, 'scanPlan', NaN, 'A', [], 'B', [], ...
    'nFrames', 0, 'fps', NaN, 'lostFrames', 0, 'sweepLine', [], 'file', '', 'secPerStep', NaN, ...
    'moveEst', NaN, 'moveDone', NaN, 'moveDist', NaN, 'centreSteps', [NaN NaN], 'centreDist', NaN, ...
    'resultLines', {{}});
end

function t = lightText(L)
t = sprintf('%.4g /ms +- %.1f%% (exposure %.3g ms%s; %d saturated pixels at %.3g ms)', L.b, ...
    100 * L.sigma / max(L.b, eps), L.exposure_ms, ifelse(L.reexposed, ', shortened: it saturated', ''), ...
    L.nSat, L.satExposure_ms);
end

function r = newRec()
f = {'t', 'tCam', 'frameNo', 'queued', 'pass', 'dir', 'cnt', 'cx', 'cy', 'ok', 'snr', 'total', 'b', ...
    'peakFrac', 'sat', 'radius', 'roundness', 'symmetry', 'ringEven', 'shape', 'edgeDist', 'orgX', 'orgY', ...
    'expo', 'tMove', 'tSettle', 'tFrames', 'tStep'};
r = struct();
for k = 1:numel(f), r.(f{k}) = zeros(0, 1); end
r.ok = false(0, 1); r.sat = false(0, 1);
r.crop = cell(0, 1);
end

function stopStream(cam)
if isvalid(cam), cam.streamStop(); end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function putLasersBack(L, was)
% at the end: the green laser off, the STED AOM as it was before sweepAxis
try
    L.set('green', false);
    L.set('sted', was.sted);
    fprintf('Lasers: green off, STED AOM %s (as before).\n', ifelse(was.sted, 'on', 'off'));
catch err
    fprintf(2, 'Could not set the lasers at the end (%s): check them.\n', err.message);
end
end

function o = defaults(opts)
o = struct('mode', 'align', 'sweepMirror', 'sted2', 'centreMirror', 'sted1', 'target', [], 'edgeDrop', 0.3, ...
    'edgeBy', 'brightness', 'edgeStep', 100, 'edgeMinStep', 20, 'firstDir', 1, 'scanFrac', 0, 'stopFrames', 2, ...
    'maxSteps', 6000, 'maxRounds', 5, 'minGain', 0.02, 'doneFrac', 0.1, 'donePx', [], 'checkCentre_px', 2, ...
    'ask', true, 'answerFcn', [], 'useFit', 'B', 'withB', true, 'fitDrop', 0.05, ...
    'exposure_ms', [], 'exposurePeak', 0.5, 'nLight', 10, 'chunk', [], 'nQueue', 64, 'cropHalf', 80, ...
    'centreFirst', true, 'centreTol_px', 0.5, 'settle_s', 0.3, 'nAvg', 3, 'camera', [], ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'live', true, 'liveView', [], 'plot', true, ...
    'greenFirst', false, 'greenTol_px', 2, 'greenSettle_s', 1, 'lasers', [], 'greenAfter', false, ...
    'greenMinRatio', 2, 'greenFix', true, 'greenFixFcn', [], 'greenFixMax_s', 1800, ...
    'outDir', 'C:\lab\piezoMirrorCalibration');
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('sweepAxis:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
o.mode = lower(char(o.mode));
if ~any(strcmp(o.mode, {'align', 'check'})), error('sweepAxis:opts', 'mode must be ''align'' or ''check''.'); end
o.edgeBy = lower(char(o.edgeBy));
if ~any(strcmp(o.edgeBy, {'brightness', 'both'}))
    error('sweepAxis:opts', 'edgeBy must be ''brightness'' or ''both''.');
end
o.useFit = upper(char(o.useFit));
if ~any(strcmp(o.useFit, {'A', 'B'}))
    error('sweepAxis:opts', 'useFit must be ''A'' or ''B''.');
end
if strcmp(o.useFit, 'B') && ~o.withB, o.useFit = 'A'; end
if ~any(o.firstDir == [1 -1]), error('sweepAxis:opts', 'firstDir must be +1 or -1.'); end
if o.edgeDrop <= 0 || o.edgeDrop >= 1, error('sweepAxis:opts', 'edgeDrop must be between 0 and 1.'); end
if o.cropHalf < 30
    error('sweepAxis:opts', 'cropHalf must be at least 30 analysis pixels.');
end
end
