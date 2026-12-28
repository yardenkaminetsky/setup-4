function res = alignByBrightnessSteps(opts)
% alignByBrightnessSteps - camera alignment by small steps towards more light
% (the user, 28 Dec 2026). For each axis:
%   1. THE CURVE: sweepAxis in check mode (far mirror to both edges and back,
%      nothing changes) says on which side of the start it is brighter.
%   2. STEPS: the FAR mirror moves 'step' (100) steps that way, the NEAR mirror
%      brings the spot back to the camera centre, the light is measured.
%   3. Again and again, until one step makes it brighter by less than minGain
%      (0.05%). A step that made it darker is undone.
%   4. Every 'recheckEvery' (7) steps the curve is done again, to check the
%      direction (the steps then go the way the new curve says).
% Then the next axis. Passes over the axes repeat until a whole pass
% gained nothing (its first step on every axis was below minGain), or maxPasses.
% The lasers are NOT switched: set them by hand (red: STED on, green off;
% green: green on, STED off). Close ThorCam first.
%
%   res = alignByBrightnessSteps();                          % red: sted2 far, sted1 near
%   res = alignByBrightnessSteps(struct('pair', 'green'));   % green1 far, green2 near
%   res = alignByBrightnessSteps(struct('pair', 'green', 'axes', 'y', 'step', 50));
%
% Options: pair 'red' ('red'/'sted' or 'green'), axes 'xy', step 100,
%   minGain 0.0005 (0.05%), recheckEvery 7, maxSteps 60 (per axis per pass),
%   maxPasses 3, nLight 10 (frames per light measurement), nAvg 3,
%   target [] (camera centre), centreTol_px 0.5, settle_s 0.5,
%   exposurePeak 0.5, curveOpts struct() (any sweepAxis option for the curve,
%   e.g. edgeDrop, edgeMinStep), camera [], json, outDir
%   'C:\lab\piezoMirrorCalibration', show true (window with STOP);
%   tests: mirrorObjs {far, near}, lightFcn @() [b sigma], curveFcn @(ax) dirn,
%   recentreFcn @() distPx.
% res: pair, far, near, steps (table: pass, axis, step, dir, light, gain, kept),
%   curves (pass, axis, dir, offsetSteps), startCounters, endCounters,
%   lightStart, lightEnd, stopReason, file.
%
% See also sweepAxis, alignStedBeam, alignGreenOnRed, steerMirrorToSpot.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('pair', 'red', 'axes', 'xy', 'step', 100, 'minGain', 0.0005, 'recheckEvery', 7, ...
    'maxSteps', 60, 'maxPasses', 3, 'nLight', 10, 'nAvg', 3, 'target', [], 'centreTol_px', 0.5, ...
    'settle_s', 0.5, 'exposurePeak', 0.5, 'curveOpts', struct(), 'camera', [], ...
    'json', PiezoMirrorGui.DEFAULT_JSON, 'outDir', 'C:\lab\piezoMirrorCalibration', 'show', true, ...
    'mirrorObjs', [], 'lightFcn', [], 'curveFcn', [], 'recentreFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignByBrightnessSteps:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
switch lower(o.pair)
    case {'red', 'sted'}, farN = 'sted2'; nearN = 'sted1';
    case 'green',         farN = 'green1'; nearN = 'green2';
    otherwise, error('alignByBrightnessSteps:opts', 'pair: ''red'' or ''green''.');
end
axList = lower(char(o.axes));
if ~all(ismember(axList, 'xy')), error('alignByBrightnessSteps:opts', 'axes: ''x'', ''y'' or ''xy''.'); end
testMode = ~isempty(o.lightFcn);

% ---- mirrors ----
if ~isempty(o.mirrorObjs)
    mF = o.mirrorObjs{1}; mN = o.mirrorObjs{2};
else
    inst = PiezoMirrors.getInstanceIfExists();
    if isempty(inst)
        PiezoMirrors.init(o.json, {farN, nearN});
    end
    mF = PiezoMirrors.get(farN); mN = PiezoMirrors.get(nearN);
end

% ---- camera ----
cam = [];
if ~testMode
    if exist('ThorlabsCamera', 'class') ~= 8
        addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
    end
    if isa(o.camera, 'ThorlabsCamera'), cam = o.camera;
    else, cam = ThorlabsCamera(o.camera); camCleanup = onCleanup(@() delete(cam)); %#ok<NASGU>
    end
    if isempty(o.target), o.target = [(cam.width + 1) / 2, (cam.height + 1) / 2]; end
    cam.autoExpose(o.exposurePeak);
end

res = struct('pair', o.pair, 'far', farN, 'near', nearN, 'steps', [], 'curves', [], ...
    'startCounters', {{mF.getPosition(), mN.getPosition()}}, 'endCounters', {{}}, ...
    'lightStart', NaN, 'lightEnd', NaN, 'stopReason', '', 'file', '');
stepRows = zeros(0, 7);      % pass, axis(1/2), step no, dir, light, gain, kept
curveRows = zeros(0, 4);     % pass, axis, dir, offsetSteps
stopNow = false;

% ---- window ----
fig = []; hTxt = []; hBig = [];
if o.show
    fig = figure('Name', sprintf('Brightness steps (%s)', o.pair), 'NumberTitle', 'off', ...
        'MenuBar', 'none', 'Color', 'w', 'Position', [200 200 760 300], ...
        'CloseRequestFcn', @(~, ~) pressStop());
    hBig = uicontrol(fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.02 0.62 0.96 0.33], ...
        'FontSize', 15, 'FontWeight', 'bold', 'BackgroundColor', [1 1 0.75], 'String', 'starting');
    hTxt = uicontrol(fig, 'Style', 'text', 'Units', 'normalized', 'Position', [0.02 0.22 0.96 0.38], ...
        'FontSize', 11, 'HorizontalAlignment', 'left', 'BackgroundColor', 'w', 'String', '');
    uicontrol(fig, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.3 0.03 0.4 0.16], ...
        'String', 'STOP (stay here)', 'FontSize', 13, 'FontWeight', 'bold', ...
        'BackgroundColor', [0.85 0.15 0.15], 'ForegroundColor', 'w', 'Callback', @(~, ~) pressStop());
end

fprintf('\nalignByBrightnessSteps (%s): %s walks %d steps at a time towards more light, %s re-centres.\n', ...
    o.pair, farN, o.step, nearN);
fprintf('   start counters: %s %s, %s %s\n', farN, mat2str(mF.getPosition()), nearN, mat2str(mN.getPosition()));
fprintf('   stop on an axis when a step gains less than %.3g%%; the curve again every %d steps\n', ...
    100 * o.minGain, o.recheckEvery);

try
    recentre();
    L = light(); res.lightStart = L(1);
    show(sprintf('start: light %.4g', L(1)), {});
    for pass = 1:o.maxPasses
        anyGain = false;
        for ax = axList
            [gained, why] = doAxis(pass, ax);
            anyGain = anyGain || gained;
            if stopNow, res.stopReason = why; break; end
        end
        if stopNow, break; end
        if ~anyGain
            res.stopReason = sprintf('pass %d: no axis gained %.3g%% in a step', pass, 100 * o.minGain);
            break
        end
        if pass == o.maxPasses, res.stopReason = sprintf('maxPasses (%d) done', o.maxPasses); end
    end
catch err
    finish();
    rethrow(err);
end
finish();

    % ------------------------------------------------------------
    function [gained, why] = doAxis(pass, ax)
        gained = false; why = '';
        axi = 1 + (ax == 'y');
        dirn = curve(pass, ax);
        if dirn == 0, why = sprintf('%s: the curve gave no direction', ax); return; end
        prev = light(); prev = prev(1);
        nInAxis = 0;
        while nInAxis < o.maxSteps
            if stopNow, why = 'STOP pressed'; return; end
            nInAxis = nInAxis + 1;
            d = [0 0]; d(axi) = dirn * o.step;
            show(sprintf('PASS %d | %s %s %+d | step %d', pass, farN, ax, dirn * o.step, nInAxis), ...
                {sprintf('%s moves %+d steps on %s, then %s re-centres.', farN, dirn * o.step, ax, nearN)});
            mF.moveBy(d);
            recentre();
            Lb = light(); b = Lb(1);
            g = b / prev - 1;
            kept = g >= 0;
            stepRows(end + 1, :) = [pass axi nInAxis dirn b g kept]; %#ok<AGROW>
            fprintf('   pass %d  %s %s step %2d (%+d): light %.5g (%+.3f%%)\n', pass, farN, ax, nInAxis, ...
                dirn * o.step, b, 100 * g);
            if g < o.minGain
                if ~kept
                    fprintf('   darker: undoing this step\n');
                    mF.moveBy(-d); recentre();
                else
                    prev = b; gained = gained || g > 0 && nInAxis > 1;
                end
                why = sprintf('%s: step %d gained %+.3f%% (< %.3g%%)', ax, nInAxis, 100 * g, 100 * o.minGain);
                show(sprintf('%s %s done', farN, ax), {why});
                fprintf('   %s\n', why);
                if nInAxis > 1, gained = true; end
                return
            end
            gained = true;
            prev = b;
            if mod(nInAxis, o.recheckEvery) == 0
                newDir = curve(pass, ax);
                if newDir == 0, why = sprintf('%s: the curve gave no direction', ax); return; end
                if newDir ~= dirn
                    fprintf('   the curve now says the other way (%+d)\n', newDir);
                end
                dirn = newDir;
                Lb = light(); prev = Lb(1);
            end
        end
        why = sprintf('%s: maxSteps (%d) reached', ax, o.maxSteps);
    end

    function dirn = curve(pass, ax)
        show(sprintf('PASS %d | %s %s | THE CURVE', pass, farN, ax), ...
            {'Both edges and back (nothing changes): which side is brighter.'});
        if ~isempty(o.curveFcn)
            dirn = o.curveFcn(ax); off = dirn;
        else
            sw = struct('mode', 'check', 'sweepMirror', farN, 'centreMirror', nearN, 'camera', cam, ...
                'target', o.target, 'greenFirst', false, 'greenAfter', false, 'ask', false, ...
                'useFit', 'A', 'withB', false, 'plot', false, 'live', true, 'edgeDrop', 0.15, ...
                'json', o.json, 'outDir', o.outDir);
            f2 = fieldnames(o.curveOpts);
            for k2 = 1:numel(f2), sw.(f2{k2}) = o.curveOpts.(f2{k2}); end
            r = sweepAxis(ax, sw);
            off = NaN;
            if isfield(r, 'rounds') && ~isempty(r.rounds), off = r.rounds(end).offsetSteps; end
            dirn = sign(off); if ~isfinite(dirn), dirn = 0; end
            if ~isempty(cam) && isfield(r, 'stopReason') && contains(lower(r.stopReason), 'stop'), stopNow = true; end
        end
        curveRows(end + 1, :) = [pass 1 + (ax == 'y') dirn off];
        fprintf('   curve %s: brighter side %+d (middle %+g steps away)\n', ax, dirn, off);
    end

    function L = light()
        % [mean, standard error] of the spot's total counts per ms over nLight frames
        if ~isempty(o.lightFcn), L = o.lightFcn(); return; end
        v = zeros(o.nLight, 1);
        for k3 = 1:o.nLight
            [~, q] = cam.spot(1);
            if isfield(q, 'msg') && startsWith(q.msg, 'saturated')
                cam.autoExpose(o.exposurePeak); [~, q] = cam.spot(1);
            end
            v(k3) = q.total / cam.exposure_ms;
        end
        L = [mean(v) std(v) / sqrt(o.nLight)];
    end

    function recentre()
        if ~isempty(o.recentreFcn), o.recentreFcn(); return; end
        steerMirrorToSpot(mN, o.target, struct('axes', 'xy', 'camera', cam, 'tol_px', o.centreTol_px, ...
            'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', 'plot', false, 'verbose', false));
        pause(o.settle_s);
    end

    function show(big, lines)
        if isempty(fig) || ~isvalid(fig), return; end
        hBig.String = big;
        if ~isempty(lines), hTxt.String = lines; end
        drawnow;
    end

    function pressStop()
        stopNow = true;
        if ~isempty(fig) && isvalid(fig), hBig.String = 'STOPPING after this move...'; drawnow; end
    end

    function finish()
        res.steps = array2table(stepRows, 'VariableNames', {'pass', 'axis', 'step', 'dir', 'light', 'gain', 'kept'});
        res.curves = array2table(curveRows, 'VariableNames', {'pass', 'axis', 'dir', 'offsetSteps'});
        res.endCounters = {mF.getPosition(), mN.getPosition()};
        try, L2 = light(); res.lightEnd = L2(1); catch, end %#ok<NOCOM>
        fprintf('\nalignByBrightnessSteps: %s\n   light %.5g -> %.5g (%+.2f%%); %s %s -> %s, %s %s -> %s\n', ...
            res.stopReason, res.lightStart, res.lightEnd, 100 * (res.lightEnd / res.lightStart - 1), ...
            farN, mat2str(res.startCounters{1}), mat2str(res.endCounters{1}), ...
            nearN, mat2str(res.startCounters{2}), mat2str(res.endCounters{2}));
        if ~isempty(o.outDir)
            if ~exist(o.outDir, 'dir'), mkdir(o.outDir); end
            res.file = fullfile(o.outDir, sprintf('brightSteps_%s_%s.mat', datestr(now, 'yyyymmdd_HHMMSS'), o.pair));
            save(res.file, 'res');
            fprintf('   saved %s\n', res.file);
        end
        if ~isempty(fig) && isvalid(fig), delete(fig); end
    end
end
