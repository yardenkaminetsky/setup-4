function res = checkStepTable(opts)
% checkStepTable - does the json calibration make round trips come back?
% For each axis and move size N: go N steps one way, then come back by the
% number of steps the calibration says gives the same tilt, and measure on
% the camera how far the spot ends from where the trip started. Three ways
% of choosing the steps back are compared (in alternation):
%   plain  N steps back (no correction)
%   ratio  json "uradPerStep" (one value per direction)
%   table  json "uradPerStepByMoveSize" (value depends on the move size)
% Trips start with + and with - moves. After each N the spot is steered
% back to where that N started, so the alignment is kept.
%
%   res = checkStepTable();                        % sted1, N = 30 50 100 200 500 800
%   res = checkStepTable(struct('mirrors', {{'sted1', 'sted2'}}));
%
% The mirror's calibration is the one loaded when PiezoMirrors connected:
% after editing the json, reconnect (PiezoMirrors.close, then the GUI or
% PiezoMirrors.init) before running this.
%
% Options: mirrors {'sted1'}, stepList [30 50 100 200 500 800], repeats 2,
%   settle_s 0.3, nAvg 3, exposure_ms [], camera [], json, live true,
%   plot true, outDir 'C:\lab\piezoMirrorCalibration', returnTol_px 0.5,
%   focal_mm 200, pixel_um [], telescopeMag 1
%
% res (one per axis): errPct(iN, method, start) = where the trip ended, as
% % of the move: + = did not come all the way back, - = went past.

if nargin < 1 || isempty(opts), opts = struct(); end
o = defaults(opts);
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
if isempty(o.pixel_um), o.pixel_um = cam.pixelSize_um; end
live = [];
if o.live
    live = SpotLiveView('calibration check: camera');
    live.section('first look');
    oldHook = cam.onSpot;
    cam.onSpot = @(img, c, q) live.update(img, c, q);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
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
        error('checkStepTable:mirrors', 'Mirror(s) %s not in the open PiezoMirrors connection.', strjoin(missing, ', '));
    end
end

if isempty(o.exposure_ms), cam.autoExpose(0.6); else, cam.setExposure(o.exposure_ms); end
[c, q] = cam.spot(o.nAvg);
if ~q.ok, error('checkStepTable:spot', 'Spot not usable: %s', q.msg); end
uradPerPx = o.pixel_um / (o.focal_mm * 1e3) * 1e6 * o.telescopeMag / 2;
fprintf('\nCamera %s: exposure %.3g ms, spot at (%.1f, %.1f) px.\n', cam.serial, cam.exposure_ms, c);

t0 = datestr(now, 'yyyy-mm-dd HH:MM:SS');
res = struct([]);
for k = 1:numel(names)
    m = PiezoMirrors.get(names{k});
    methods = {'plain'};
    if ~isempty(m.uradPerStep), methods{end + 1} = 'ratio'; end %#ok<AGROW>
    if ~isempty(m.stepTable), methods{end + 1} = 'table'; end %#ok<AGROW>
    if numel(methods) == 1
        warning('checkStepTable:uncalibrated', '%s has no calibration loaded: only "plain" is tested.', m.name);
    elseif ~any(strcmp(methods, 'table'))
        warning('checkStepTable:noTable', ['%s has no "uradPerStepByMoveSize" loaded. If you just added it to ' ...
            'the json, reconnect (PiezoMirrors.close) first.'], m.name);
    end
    for ax = 1:2
        r = checkAxis(m, ax, methods, cam, o, live, uradPerPx);
        if isempty(res), res = r; else, res(end + 1) = r; end %#ok<AGROW>
    end
end

txt = report(res, o, t0);
fprintf('%s', txt);
outDir = '';
if ~isempty(o.outDir)
    outDir = fullfile(o.outDir, ['check_' datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(outDir);
    settings = rmfield(o, 'camera'); %#ok<NASGU>
    save(fullfile(outDir, 'checkStepTable.mat'), 'res', 'settings');
    fid = fopen(fullfile(outDir, 'summary.txt'), 'w');
    if fid >= 0, fprintf(fid, '%s', txt); fclose(fid); end
end
if o.plot
    f = plotCheck(res);
    if ~isempty(outDir), exportgraphics(f, fullfile(outDir, 'checkStepTable.png')); end
end
if ~isempty(outDir), fprintf('Saved to %s\n', outDir); end
end

% =====================================================================
function r = checkAxis(m, ax, methods, cam, o, live, uradPerPx)
axName = 'xy';
unit = [0 0]; unit(ax) = 1;
Ns = o.stepList(:)';
nM = numel(methods);
rows = zeros(0, 11);   % [N method start stepsBack prevX prevY midX midY endX endY brightness]
fprintf('%s %s (ch%d): N = %s, methods %s, %d repeats\n', m.name, axName(ax), m.channels(ax), ...
    mat2str(Ns), strjoin(methods, '/'), o.repeats);
for iN = 1:numel(Ns)
    N = Ns(iN);
    if ~isempty(live), live.section(sprintf('%s %s, N = %d', m.name, axName(ax), N)); end
    [c0, q] = cam.spot(o.nAvg);
    if ~q.ok, error('checkStepTable:spot', '%s %s: spot not usable: %s', m.name, axName(ax), q.msg); end
    b0 = q.total;
    cPrev = c0;
    try
        for rep = 1:o.repeats
            for im = 1:nM
                for s = [1 -1]
                    M = stepsBack(m, ax, methods{im}, s, N);
                    if ~isempty(live)
                        live.label = sprintf('%s: %+d then %+d', methods{im}, s * N, -s * M);
                    end
                    m.moveBy(s * N * unit);
                    pause(o.settle_s);
                    [cMid, q] = cam.spot(o.nAvg);
                    if ~q.ok, error('checkStepTable:spot', 'spot lost: %s', q.msg); end
                    m.moveBy(-s * M * unit);
                    pause(o.settle_s);
                    [cEnd, q] = cam.spot(o.nAvg);
                    if ~q.ok, error('checkStepTable:spot', 'spot lost: %s', q.msg); end
                    rows(end + 1, :) = [N, im, s, M, cPrev, cMid, cEnd, 100 * q.total / b0]; %#ok<AGROW>
                    cPrev = cEnd;
                end
            end
        end
    catch err
        fprintf(2, '   ABORTED (%s); steering back to the start.\n', err.message);
        steerBack(m, ax, cam, o, c0, live);
        rethrow(err);
    end
    back = steerBack(m, ax, cam, o, c0, live);
    sel = rows(:, 1) == N;
    fprintf('   N = %4d done, brightness %.0f-%.0f%%, back within %.2f px\n', N, ...
        min(rows(sel, 11)), max(rows(sel, 11)), back);
end

% camera direction of a + move, from the first leg of every trip
go = rows(:, 7:8) - rows(:, 5:6);
u = sum(go .* rows(:, 3), 1);
u = u / norm(u);
goAlong = (go * u') .* rows(:, 3);                          % px moved by the first leg (commanded direction)
errAlong = ((rows(:, 9:10) - rows(:, 5:6)) * u') .* rows(:, 3);   % + = still on the side of the first leg
errPct = nan(numel(Ns), nM, 2);
errUrad = nan(numel(Ns), nM, 2);
back = nan(numel(Ns), nM, 2);
for iN = 1:numel(Ns)
    for im = 1:nM
        for is = 1:2
            s = 3 - 2 * is;                                 % 1 -> +, 2 -> -
            sel = rows(:, 1) == Ns(iN) & rows(:, 2) == im & rows(:, 3) == s;
            errPct(iN, im, is) = 100 * mean(errAlong(sel) ./ goAlong(sel));
            errUrad(iN, im, is) = mean(errAlong(sel)) * uradPerPx;
            back(iN, im, is) = mean(rows(sel, 4));
        end
    end
end

r = struct();
r.mirror = m.name;
r.axis = axName(ax);
r.channel = m.channels(ax);
r.stepList = Ns;
r.methods = methods;
r.errPct = errPct;             % (N, method, start: 1 = +, 2 = -)
r.errUrad = errUrad;
r.stepsBack = back;
r.cameraDir = u;
r.rows = rows;
r.brightness = [min(rows(:, 11)), max(rows(:, 11))];
end

function M = stepsBack(m, ax, method, s, N)
% Steps (positive) to move in direction -s to undo a move of s*N steps.
switch method
    case 'plain'
        M = N;
    case 'ratio'
        kGo = m.uradPerStep(ax, 1 + (s < 0));
        kBack = m.uradPerStep(ax, 1 + (s > 0));
        M = round(N * kGo / kBack);
    case 'table'
        M = abs(m.stepsForAngle(ax, -m.angleForSteps(ax, s * N)));
end
end

function err = steerBack(m, ax, cam, o, c0, live)
axName = 'xy';
if ~isempty(live)
    live.label = 'steering back to the start';
    live.setTarget(c0);
end
ret = steerMirrorToSpot(m, c0, struct('axes', axName(ax), 'camera', cam, 'tol_px', o.returnTol_px, ...
    'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', 'plot', false, 'verbose', false, 'live', false));
err = ret.finalDist_px;
noteReturn(ret, o.returnTol_px, 'the start');            % a small miss is only a comment
end

% =====================================================================
function txt = report(res, o, t0)
L = {};
L{end+1} = sprintf('\n==== calibration check  %s ====', t0);
L{end+1} = sprintf(['Round trip: N steps one way, then back by the steps each method gives. Numbers: where the ' ...
    'trip ends, %% of the move (+ = not all the way back, - = went past), for trips starting + / starting -. ' ...
    'Mean of %d repeats.'], o.repeats);
for k = 1:numel(res)
    r = res(k);
    L{end+1} = ''; %#ok<AGROW>
    L{end+1} = sprintf('%s %s (ch%d)   brightness %.0f-%.0f%% of start%s', r.mirror, r.axis, r.channel, ...
        r.brightness, ifelse(r.brightness(2) - r.brightness(1) > 15, '  <- changed a lot: beam clipped?', '')); %#ok<AGROW>
    hdr = sprintf('  %6s', 'N');
    for im = 1:numel(r.methods), hdr = [hdr sprintf('  %22s', [r.methods{im} ' (back steps)'])]; end %#ok<AGROW>
    L{end+1} = hdr; %#ok<AGROW>
    for iN = 1:numel(r.stepList)
        line = sprintf('  %6d', r.stepList(iN));
        for im = 1:numel(r.methods)
            line = [line sprintf('  %+5.1f%% / %+5.1f%% (%d/%d)', r.errPct(iN, im, 1), r.errPct(iN, im, 2), ...
                round(r.stepsBack(iN, im, 1)), round(r.stepsBack(iN, im, 2)))]; %#ok<AGROW>
        end
        L{end+1} = line; %#ok<AGROW>
    end
    avg = squeeze(mean(mean(abs(r.errPct), 3), 1));
    L{end+1} = ['  mean |error|: ' strjoin(arrayfun(@(im) sprintf('%s %.1f%%', r.methods{im}, avg(im)), ...
        1:numel(r.methods), 'UniformOutput', false), ',  ')]; %#ok<AGROW>
end
L{end+1} = '';
txt = sprintf('%s\n', L{:});
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function f = plotCheck(res)
n = numel(res);
f = figure('Name', 'calibration check', 'Color', 'w', 'Position', [100 100 380 * n 420]);
tl = tiledlayout(f, 1, n, 'TileSpacing', 'compact');
col = struct('plain', [0.5 0.5 0.5], 'ratio', [0.85 0.4 0], 'table', [0 0.45 0.8]);
for k = 1:n
    r = res(k);
    a = nexttile(tl);
    h = gobjects(0);
    for im = 1:numel(r.methods)
        cc = col.(r.methods{im});
        h(end + 1) = plot(a, r.stepList, r.errPct(:, im, 1), 'o-', 'Color', cc, 'MarkerFaceColor', cc, 'LineWidth', 1.2); %#ok<AGROW>
        hold(a, 'on');
        plot(a, r.stepList, r.errPct(:, im, 2), 's--', 'Color', cc, 'LineWidth', 1.2);
    end
    yline(a, 0, 'k-');
    set(a, 'XScale', 'log', 'XTick', r.stepList);
    grid(a, 'on');
    xlabel(a, 'steps per move (N)');
    ylabel(a, 'trip error, % of the move');
    title(a, sprintf('%s %s (o start +, s start -)', r.mirror, r.axis), 'Interpreter', 'none');
    legend(a, h, r.methods, 'Location', 'best');
end
end

function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function o = defaults(opts)
o = struct('mirrors', {{'sted1'}}, 'stepList', [30 50 100 200 500 800], 'repeats', 2, 'settle_s', 0.3, ...
    'nAvg', 3, 'exposure_ms', [], 'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, 'live', true, ...
    'plot', true, 'outDir', 'C:\lab\piezoMirrorCalibration', 'returnTol_px', 0.5, 'focal_mm', 200, ...
    'pixel_um', [], 'telescopeMag', 1);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('checkStepTable:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
end
