function res = optimizeWithScans(opts)
% optimizeWithScans - maximise the brightness in the main GUI's scan with
% the two STED piezo mirrors: one mirror at a time (x, then y), in small
% steps, repeated in rounds.
%
%   res = optimizeWithScans();
%   res = optimizeWithScans(struct('startStep', 30, 'rounds', 3));
%
% Run it in the MATLAB where the main GUI runs (after main), with the scan
% set up in the GUI the way you want it. It runs exactly that scan, the
% same way the GUI's Scan button does: no scan parameters, lasers or
% anything else are changed. Turn "continuous" scanning off in the GUI
% first. Each scan also shows in the GUI (and is saved if autosave is
% ticked there).
%
% Order: sted1 x, sted1 y, sted2 x, sted2 y; then again with half the step.
% For each mirror axis: brightness here, at +d and at -d, where d is the
% round's step turned into a mirror angle with the json calibration (so +
% and - really are the same angle); a parabola through the three gives
% the best point (at most 2d away), the mirror moves there and a scan
% checks it; if that is not better, it goes to the brightest of the three.
% Brightness = the scan's peak above its background (3x3 smoothed); with
% metric 'total', all signal above background.
%
% Stops when a round gains less than minGain (or than the scan noise),
% when the step gets below minStep, after maxScans scans, or by its buttons:
%   STOP (stay here) / Esc / closing the window: aborts the running scan,
%       mirrors stay where they are
%   Finish now: lets the scan end, then goes to the best point found
% Otherwise it ends at the best point found (a last scan confirms it).
%
% Options (struct, all optional):
%   mirrors     {'sted1','sted2'}   startStep 40 (steps)   minStep 4
%   rounds      4                   minGain 0.01           metric 'peak' | 'total'
%   maxScans    80                  maxTravel 3000 (steps per axis from the start)
%   noiseScans  3 (repeat scans at the start, to know the noise)
%   stageName   [] (= the stage the GUI scanned last)
%   settle_s    0.3   json   live true   outDir 'C:\lab\piezoMirrorCalibration'
%   scanFcn, stopScanFcn, testStopAt   (for offline tests only)
%
% res: start/final/best brightness, the log of every scan (mirror angles
% and counters), why it stopped; saved in outDir\scanopt_<time>.

if nargin < 1 || isempty(opts), opts = struct(); end
o = defaults(opts);

% ---------------- the GUI's scan ----------------
if isempty(o.scanFcn)
    if exist('StageScanner', 'class') ~= 8 || exist('getObjByName', 'file') ~= 2
        error('optimizeWithScans:gui', 'Run this in the MATLAB where the main GUI runs (after main).');
    end
    scanner = getObjByName(StageScanner.NAME);
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if isempty(stageName) || (isnumeric(stageName) && any(isnan(stageName)))
        error('optimizeWithScans:gui', 'Scan once from the GUI first (so the stage is known), or give stageName.');
    end
    stage = getObjByName(stageName);
    if stage.scanParams.continuous
        error('optimizeWithScans:gui', ['"Continuous" scanning is ticked in the GUI. Untick it first ' ...
            '(this routine does not change scan parameters).']);
    end
    if scanner.mCurrentlyScanning
        error('optimizeWithScans:gui', 'A scan is running in the GUI. Wait for it to end, or stop it.');
    end
    scanFcn = @() guiScan(scanner, stageName);
    stopScanFcn = @() scanner.stopScan();
else
    scanFcn = o.scanFcn;
    stopScanFcn = o.stopScanFcn;
end

% ---------------- mirrors ----------------
names = cellstr(o.mirrors);
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, names);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = names(~ismember(lower(names), lower(have)));
    if ~isempty(missing)
        error('optimizeWithScans:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end
M = cellfun(@(n) PiezoMirrors.get(n), names, 'UniformOutput', false);
knobs = zeros(0, 2);                     % rows [mirror index, axis]
for i = 1:numel(M), knobs = [knobs; i 1; i 2]; end %#ok<AGROW>
nK = size(knobs, 1);
axName = 'xy';
knobName = arrayfun(@(k) sprintf('%s %s', M{knobs(k, 1)}.name, axName(knobs(k, 2))), 1:nK, 'UniformOutput', false);
startCnt = cellfun(@(m) m.getPosition(), M, 'UniformOutput', false);
fprintf('\noptimizeWithScans: %s; start counters: %s\n', strjoin(knobName, ', '), ...
    strjoin(cellfun(@(m, c) sprintf('%s %s', m.name, mat2str(c)), M, startCnt, 'UniformOutput', false), ', '));
for i = 1:numel(M)
    if ~M{i}.isCalibrated()
        fprintf('   (%s has no calibration in the json: + and - steps are assumed equal)\n', M{i}.name);
    end
end

% ---------------- state (shared with the nested functions) ----------------
ang = zeros(1, nK);          % mirror angle of every knob relative to the start, urad (from the calibration)
nScans = 0;
log = zeros(0, 4 + 2 * nK);  % [scan round knob brightness angles(1..nK) counters(1..nK)]
round_ = 0;
stopNow = false;
stopReason = '';
stopKind = '';               % '' | 'now' | 'finish'
V = struct();                % view handles
lastImg = [];
cur = NaN; startB = NaN; noiseRel = 0; tolRel = 0.005;
best = struct('b', -Inf, 'ang', ang);
if o.live, makeView(); end

% ---------------- start: brightness and noise ----------------
bs = nan(1, o.noiseScans);
for i = 1:o.noiseScans
    e = evaluate(0, 0, sprintf('start: scan %d of %d', i, o.noiseScans));
    if e.stopped, break; end
    bs(i) = e.b;
end
bs = bs(isfinite(bs));
if isempty(bs), finishUp(); return; end
cur = mean(bs);
noiseRel = 0;
if numel(bs) > 1, noiseRel = std(bs) / mean(bs); end
tolRel = max(0.005, 2 * noiseRel);
startB = cur;
best = struct('b', cur, 'ang', ang);
fprintf('start: brightness %.4g (noise %.1f%%)\n', cur, 100 * noiseRel);

% ---------------- rounds ----------------
for r = 1:o.rounds
    if ~isempty(stopKind) || stopNow, break; end
    round_ = r;
    S = round(o.startStep / 2^(r - 1));
    if S < o.minStep
        stopReason = sprintf('step below minStep = %d', o.minStep); break
    end
    before = cur;
    for k = 1:nK
        optimizeKnob(k, S);
        if ~isempty(stopKind) || stopNow, break; end
    end
    gain = cur / before - 1;
    fprintf('round %d (step %d): brightness %.4g (%+.1f%% this round, x%.3f since the start)\n', ...
        r, S, cur, 100 * gain, cur / startB);
    if ~isempty(stopKind) || stopNow, break; end
    if r > 1 && gain < max(o.minGain, tolRel)
        stopReason = sprintf('round %d gained less than %.1f%%', r, 100 * max(o.minGain, tolRel));
        break
    end
end
finishUp();

    % =================================================================
    function optimizeKnob(k, S)
        m = M{knobs(k, 1)};
        ax = knobs(k, 2);
        d = abs(m.angleForSteps(ax, S));               % the step as an angle (urad)
        bC = cur;
        if ~moveKnob(k, +d), return; end
        eP = evaluate(k, round_, sprintf('round %d: %s %+.1f urad', round_, knobName{k}, d));
        if eP.stopped, return; end
        if ~moveKnob(k, -2 * d), return; end
        eM = evaluate(k, round_, sprintf('round %d: %s %+.1f urad', round_, knobName{k}, -d));
        if eM.stopped, return; end
        xs = [-d 0 d];
        b3 = [eM.b bC eP.b];
        curv = b3(1) - 2 * b3(2) + b3(3);
        [bMax, jMax] = max(b3);
        if curv < 0
            xv = d * (b3(1) - b3(3)) / (2 * curv);
        elseif jMax ~= 2
            xv = 2 * xs(jMax);                         % no top in between: go on towards the better side
        else
            xv = 0;
        end
        xv = max(-2 * d, min(2 * d, xv));
        if ~moveKnob(k, xv - (-d)), return; end        % from -d to xv
        [dist, jNear] = min(abs(xs - xv));
        if dist <= 0.15 * d
            newB = b3(jNear);                          % already measured there
        else
            eV = evaluate(k, round_, sprintf('round %d: %s at the parabola top %+.1f urad', round_, knobName{k}, xv));
            if eV.stopped, return; end
            newB = eV.b;
            if newB < bMax * (1 - tolRel)              % the top was not better: take the best measured point
                if ~moveKnob(k, xs(jMax) - xv), return; end
                newB = bMax;
                xv = xs(jMax);
            end
        end
        fprintf('   %-8s step %4.1f urad: %.4g / %.4g / %.4g at -d/0/+d  ->  %+.1f urad, brightness %.4g\n', ...
            knobName{k}, d, b3, xv, newB);
        cur = newB;
    end

    function ok = moveKnob(k, dAng)
        % Move one mirror axis by an angle (urad), using the json
        % calibration to get the steps. Refuses to go past maxTravel.
        ok = true;
        m = M{knobs(k, 1)};
        ax = knobs(k, 2);
        n = m.stepsForAngle(ax, dAng);
        if n == 0, return; end
        p = m.getPosition();
        if abs(p(ax) + n - startCnt{knobs(k, 1)}(ax)) > o.maxTravel
            ok = false; stopNow = true;
            stopReason = sprintf('%s would go more than maxTravel = %d steps from its start', knobName{k}, o.maxTravel);
            return
        end
        unit = [0 0]; unit(ax) = 1;
        m.moveBy(n * unit);
        ang(k) = ang(k) + m.angleForSteps(ax, n);
        pause(o.settle_s);
    end

    function e = evaluate(k, r, label)
        % One scan: brightness, log, view. e.stopped = true if STOP was
        % pressed (the scan is then discarded) or maxScans is reached.
        e = struct('b', NaN, 'stopped', false);
        if strcmp(stopKind, 'now') || stopNow, e.stopped = true; return; end
        if nScans >= o.maxScans
            stopNow = true; stopReason = sprintf('maxScans = %d reached', o.maxScans);
            e.stopped = true; return
        end
        setStatus(['scanning - ' label]);
        img = scanFcn();
        nScans = nScans + 1;
        if ~isempty(o.testStopAt) && nScans == o.testStopAt.scan, request(o.testStopAt.kind); end
        drawnow;
        if strcmp(stopKind, 'now'), e.stopped = true; return; end
        if isempty(img), error('optimizeWithScans:scan', 'The scan returned no data.'); end
        e.b = brightness(img);
        lastImg = img;
        log(end + 1, :) = [nScans, r, k, e.b, ang, counters()];
        if e.b > best.b, best = struct('b', e.b, 'ang', ang); end %#ok<NASGU> (used after the loop)
        updateView(label);
        if strcmp(stopKind, 'finish'), e.stopped = true; end
    end

    function b = brightness(img)
        img = double(img);
        if isvector(img)
            sm = movmean(img(:), 3);
        else
            sm = conv2(img, ones(3) / 9, 'same');
        end
        bg = median(img(:));
        if strcmp(o.metric, 'total')
            b = sum(max(img(:) - bg, 0));
        else
            b = max(sm(:)) - bg;
        end
    end

    function c = counters()
        c = zeros(1, nK);
        for kk = 1:nK
            p = M{knobs(kk, 1)}.getPosition();
            c(kk) = p(knobs(kk, 2));
        end
    end

    function finishUp()
        if strcmp(stopKind, 'now')
            stopReason = 'stopped by you (STOP): mirrors left where they were';
        else
            if strcmp(stopKind, 'finish'), stopReason = 'finished early by you (Finish now)'; end
            if isempty(stopReason), stopReason = sprintf('%d rounds done', o.rounds); end
            if isfinite(best.b) && any(abs(best.ang - ang) > 1e-9)
                fprintf('going to the best point (angles %s urad from the start)\n', mat2str(round(best.ang, 1)));
                stopNow = false;
                for kk = 1:nK
                    moveKnob(kk, best.ang(kk) - ang(kk));
                end
                stopKind = '';                       % allow the confirming scan
                o.maxScans = inf;
                cur = best.b;
                e = evaluate(0, round_ + 1, 'confirming the best point');
                if ~e.stopped, cur = e.b; end
            end
        end
        res = struct();
        res.stopReason = stopReason;
        res.startBrightness = startB; res.finalBrightness = cur; res.bestBrightness = best.b;
        res.gain = res.finalBrightness / res.startBrightness;
        res.angles = ang;                            % urad from the start, per knob
        res.knobs = knobName;
        res.counters = struct('start', {startCnt}, 'final', {cellfun(@(m) m.getPosition(), M, 'UniformOutput', false)});
        res.nScans = nScans;
        res.log = log;
        res.logColumns = [{'scan', 'round', 'knob', 'brightness'}, strcat('urad_', knobName), strcat('cnt_', knobName)];
        txt = sprintf(['\n==== optimizeWithScans  %s ====\n%s; brightness %.4g -> %.4g (x%.3f), %d scans\n' ...
            'angles from the start [urad]: %s\nstopped: %s\n'], datestr(now, 'yyyy-mm-dd HH:MM:SS'), ...
            strjoin(knobName, ', '), res.startBrightness, res.finalBrightness, res.gain, nScans, ...
            strjoin(arrayfun(@(kk) sprintf('%s %+.1f', knobName{kk}, ang(kk)), 1:nK, 'UniformOutput', false), ', '), ...
            stopReason);
        fprintf('%s', txt);
        setStatus(sprintf('done: %s (x%.3f)', stopReason, res.gain));
        if isfield(V, 'fig') && isvalid(V.fig)
            set([V.stop V.finish], 'Enable', 'off');
            set(V.fig, 'CloseRequestFcn', 'closereq', 'WindowKeyPressFcn', '');
        end
        if ~isempty(o.outDir)
            outDir = fullfile(o.outDir, ['scanopt_' datestr(now, 'yyyymmdd_HHMMSS')]);
            mkdir(outDir);
            settings = rmfield(o, {'scanFcn', 'stopScanFcn'}); %#ok<NASGU>
            save(fullfile(outDir, 'scanopt.mat'), 'res', 'settings', 'lastImg');
            fid = fopen(fullfile(outDir, 'summary.txt'), 'w');
            if fid >= 0, fprintf(fid, '%s', txt); fclose(fid); end
            if isfield(V, 'layout') && isvalid(V.layout), exportgraphics(V.layout, fullfile(outDir, 'scanopt.png')); end
            fprintf('Saved to %s\n', outDir);
        end
    end

    % ---------------- view ----------------
    function makeView()
        V.fig = figure('Name', 'optimizeWithScans', 'NumberTitle', 'off', 'Color', 'w', 'Position', [80 80 1100 600], ...
            'WindowKeyPressFcn', @(~, ev) keyStop(ev), 'CloseRequestFcn', @(f, ~) closeStop(f));
        holder = uipanel(V.fig, 'Position', [0 0.08 1 0.92], 'BorderType', 'none', 'BackgroundColor', 'w');
        V.layout = tiledlayout(holder, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');
        V.axImg = nexttile(V.layout, 1, [2 1]);
        V.img = imagesc(V.axImg, zeros(2)); axis(V.axImg, 'image'); colorbar(V.axImg);
        title(V.axImg, 'last scan', 'FontWeight', 'normal');
        V.axB = nexttile(V.layout, 2);
        V.hB = plot(V.axB, NaN, NaN, 'k.-'); grid(V.axB, 'on');
        ylabel(V.axB, 'brightness'); title(V.axB, 'brightness of every scan', 'FontWeight', 'normal');
        V.axA = nexttile(V.layout, 4);
        V.hA = plot(V.axA, NaN(2, nK), NaN(2, nK), '.-'); grid(V.axA, 'on');
        legend(V.axA, knobName, 'Location', 'best', 'Interpreter', 'none');
        xlabel(V.axA, 'scan'); ylabel(V.axA, 'angle from start [\murad]');
        V.stop = uicontrol(V.fig, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.01 0.012 0.2 0.056], ...
            'String', 'STOP (stay here)   [Esc]', 'FontWeight', 'bold', 'FontSize', 11, ...
            'BackgroundColor', [0.85 0.15 0.15], 'ForegroundColor', 'w', 'Callback', @(~, ~) request('now'));
        V.finish = uicontrol(V.fig, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.22 0.012 0.22 0.056], ...
            'String', 'Finish now (go to best point)', 'FontSize', 11, 'Callback', @(~, ~) request('finish'));
        V.status = uicontrol(V.fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.45 0.012 0.54 0.045], ...
            'String', 'starting', 'FontSize', 10, 'HorizontalAlignment', 'left', 'BackgroundColor', 'w');
        drawnow;
    end

    function updateView(label)
        if ~isfield(V, 'fig') || ~isvalid(V.fig), return; end
        img = double(lastImg);
        if isvector(img), img = img(:)'; end
        set(V.img, 'CData', img);
        axis(V.axImg, 'tight');
        title(V.axImg, sprintf('scan %d: %s   brightness %.4g', nScans, label, log(end, 4)), ...
            'FontWeight', 'normal', 'Interpreter', 'none');
        set(V.hB, 'XData', log(:, 1), 'YData', log(:, 4));
        for kk = 1:nK, set(V.hA(kk), 'XData', log(:, 1), 'YData', log(:, 4 + kk)); end
        drawnow;
    end

    function setStatus(s)
        if isfield(V, 'status') && isvalid(V.status), set(V.status, 'String', s); drawnow; end
    end

    function request(kind)
        if strcmp(stopKind, 'now'), return; end
        stopKind = kind;
        if strcmp(kind, 'now')
            setStatus('STOPPING: aborting the scan; mirrors stay where they are');
            if ~isempty(stopScanFcn), try, stopScanFcn(); catch, end, end
        else
            setStatus('FINISHING: after this scan, going to the best point');
        end
        if isfield(V, 'finish') && isvalid(V.finish)
            set(V.finish, 'Enable', 'off');
            if strcmp(kind, 'now'), set(V.stop, 'Enable', 'off'); end
        end
    end

    function keyStop(ev)
        if strcmp(ev.Key, 'escape'), request('now'); end
    end

    function closeStop(f)
        request('now');
        delete(f);
    end
end

% =====================================================================
function img = guiScan(scanner, stageName)
% Exactly what the GUI's Scan button does.
scanner.switchTo(stageName);
scanner.startScan();
img = double(scanner.mScan);
end

function o = defaults(opts)
o = struct('mirrors', {{'sted1', 'sted2'}}, 'startStep', 40, 'minStep', 4, 'rounds', 4, 'minGain', 0.01, ...
    'metric', 'peak', 'maxScans', 80, 'maxTravel', 3000, 'noiseScans', 3, 'stageName', [], 'settle_s', 0.3, ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'live', true, 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'scanFcn', [], 'stopScanFcn', [], 'testStopAt', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('optimizeWithScans:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
if ~any(strcmp(o.metric, {'peak', 'total'}))
    error('optimizeWithScans:opts', 'metric must be ''peak'' or ''total''.');
end
end
