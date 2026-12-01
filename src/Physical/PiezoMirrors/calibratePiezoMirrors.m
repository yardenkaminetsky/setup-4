function cal = calibratePiezoMirrors(opts)
% calibratePiezoMirrors - measure the real tilt per step of PIM1 mirrors,
% separately for + and - moves, from the beam spot on a camera that sits
% in the focal plane of a lens.
%
%   cal = calibratePiezoMirrors();          % sted1 and sted2, defaults below
%   cal = calibratePiezoMirrors(struct('mirrors', {{'sted1'}}, 'steps', 300));
%
% Setup: camera (CS165CU1) in the focal plane of the f = 200 mm lens. The
% spot position then depends only on the beam ANGLE:
%     spot shift = f * beam angle,   mirror tilt = beam angle / 2
% (times the magnification of any telescope between mirror and lens).
% Before running: close ThorCam (it holds the camera) and the Kinesis GUI,
% open the iris and attenuate the beam so it is well below saturation; the
% exposure is set automatically. Do not touch the mirrors (GUI, Kinesis,
% KIM101 wheel) while it runs.
%
% First sted1 (centreWith) steers the spot to the middle of the camera
% (centreSpotOnCamera), so the test starts there. Then
% for each mirror axis: a frame, then `cycles` x (+steps, frame, -steps,
% frame). Each move's spot displacement, projected on that axis's
% direction on the camera, gives px/step for + and for - moves. The +/-
% RATIO needs no distances; urad uses focal_mm and the pixel pitch.
% Then the spot is steered back to where it started (steerMirrorToSpot:
% closed loop on the camera), so the alignment is restored (the step
% counter will NOT be back where it started: that difference is the
% asymmetry).
%
% Options (struct fields, all optional):
%   mirrors       {'sted1','sted2'}
%   steps         500     steps per move (~30 px on the camera at f = 200 mm)
%   cycles        5       +/- pairs per axis
%   settle_s      0.3     wait after a move before the frame
%   nAvg          3       frames averaged per spot measurement
%   focal_mm      200     focal length of the lens in front of the camera
%   pixel_um      []      pixel pitch ([] = from the camera: 3.45 for the CS165)
%   telescopeMag  1       beam magnification of a telescope between mirror and lens
%   exposure_ms   []      [] = automatic
%   returnToStart true    servo the spot back to its start position afterwards
%   returnTol_px  0.5     how close the spot must get back (0.5 px ~ 4 urad tilt, a few steps)
%   camera        []      ThorlabsCamera object, or a config struct for one
%   json          []      setup json for PiezoMirrors.init if not connected yet
%   outDir        'C:\lab\piezoMirrorCalibration'  ('' = do not save)
%   plot          true
%   live          true    live camera window during the run (SpotLiveView)
%   centreWith    'sted1' mirror that first centres the spot ('' = start where it is)
%   centreTarget  []      [x y] px to centre on ([] = the sensor's centre)
%   centreTol_px  0.5
%
% Output: one struct per mirror (px/step, urad/step, ratio, scatter, camera
% direction, sideways wobble, spot brightness and size after every move,
% raw centroids), also saved as .mat + .txt + .png
% in outDir\<time>. The printed "uradPerStep" line goes into that mirror's
% entry in the setup json; it is in the mirror's own x/y (after "invert").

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
    live = SpotLiveView('PIM1 calibration: camera');
    live.section('first look');
    oldHook = cam.onSpot;
    cam.onSpot = @(img, c, q) live.update(img, c, q);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
end

% ---------------- mirrors ----------------
names = cellstr(o.mirrors);
need = names;
if ~isempty(o.centreWith) && ~any(strcmpi(names, o.centreWith)), need = [names, {o.centreWith}]; end
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, need);
else
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    missing = need(~ismember(lower(need), lower(have)));
    if ~isempty(missing)
        error('calibratePiezoMirrors:mirrors', ['Mirror(s) %s not in the open PiezoMirrors connection. ' ...
            'Run PiezoMirrors.close first (or open the GUI with all mirrors).'], strjoin(missing, ', '));
    end
end

% ---------------- exposure + first look ----------------
if isempty(o.exposure_ms)
    cam.autoExpose(0.6);
else
    cam.setExposure(o.exposure_ms);
end
centreLine = '';
if ~isempty(o.centreWith)
    cen = centreSpotOnCamera(o.centreWith, cam, struct('target', o.centreTarget, 'tol_px', o.centreTol_px, ...
        'settle_s', o.settle_s, 'nAvg', o.nAvg, 'live', live));
    if ~cen.ok
        error('calibratePiezoMirrors:centre', ['Could not centre the spot with %s: %s. ' ...
            '(To calibrate from where the spot is now: struct(''centreWith'', ''''))'], o.centreWith, cen.reason);
    end
    centreLine = sprintf('%s first centred the spot: (%.1f, %.1f) -> (%.1f, %.1f) px, %s counter %s -> %s', ...
        o.centreWith, cen.startSpot, cen.finalSpot, o.centreWith, mat2str(cen.startCounter), mat2str(cen.endCounter));
    if isempty(o.exposure_ms), cam.autoExpose(0.6); else, cam.setExposure(o.exposure_ms); end
end
[c0, q] = cam.spot(o.nAvg);
fprintf('\nCamera %s: exposure %.3g ms, spot at (%.1f, %.1f) px, peak %.0f%% of full scale, SNR %.0f\n', ...
    cam.serial, cam.exposure_ms, c0, 100 * q.peakFrac, q.snr);
if ~q.ok, error('calibratePiezoMirrors:spot', 'Spot not usable: %s', q.msg); end

% urad of MIRROR TILT per camera pixel of spot shift
uradPerPx = o.pixel_um / (o.focal_mm * 1e3) * 1e6 * o.telescopeMag / 2;
fprintf('1 px = %.3g urad mirror tilt (pixel %.3g um, f = %g mm, telescope x%g)\n\n', ...
    uradPerPx, o.pixel_um, o.focal_mm, o.telescopeMag);

% ---------------- run ----------------
t0 = datestr(now, 'yyyy-mm-dd HH:MM:SS');
cal = struct([]);
for k = 1:numel(names)
    m = PiezoMirrors.get(names{k});
    r = struct('mirror', m.name, 'invert', m.invert, 'channels', m.channels, ...
        'startCounter', m.getPosition(), 'axis', []);
    ax = struct([]);
    for a = 1:2
        res = calibrateAxis(m, a, cam, o, uradPerPx, live);
        if isempty(ax), ax = res; else, ax(a) = res; end
    end
    r.axis = ax;
    r.xyAngle_deg = acosd(min(1, abs(dot(ax(1).cameraDir, ax(2).cameraDir))));   % 90 = x and y square on the camera
    r.pxPerStep   = [ax(1).pxPerStep; ax(2).pxPerStep];      % [x+ x-; y+ y-]
    r.uradPerStep = r.pxPerStep * uradPerPx;
    r.endCounter  = m.getPosition();
    if isempty(cal), cal = r; else, cal(k) = r; end
end

% ---------------- report ----------------
txt = report(cal, o, cam, t0, uradPerPx, centreLine);
fprintf('%s', txt);
outDir = '';
if ~isempty(o.outDir)
    outDir = fullfile(o.outDir, datestr(now, 'yyyymmdd_HHMMSS'));
    if ~isfolder(outDir), mkdir(outDir); end
    settings = rmfield(o, 'camera'); %#ok<NASGU>
    save(fullfile(outDir, 'calibration.mat'), 'cal', 'settings');
    fid = fopen(fullfile(outDir, 'summary.txt'), 'w');
    if fid >= 0, fprintf(fid, '%s', txt); fclose(fid); end
end
if o.plot
    f = plotCal(cal);
    if ~isempty(outDir), exportgraphics(f, fullfile(outDir, 'calibration.png')); end
end
if ~isempty(outDir), fprintf('Saved to %s\n', outDir); end
end

% =====================================================================
function a = calibrateAxis(m, ax, cam, o, uradPerPx, live)
axName = 'xy';
unit = [0 0]; unit(ax) = 1;
startCounter = m.getPosition();
if ~isempty(live)
    live.section(sprintf('%s %s (ch%d)', m.name, axName(ax), m.channels(ax)));
    live.label = 'start';
end
[c0, q] = cam.spot(o.nAvg);
if ~q.ok, error('calibratePiezoMirrors:spot', '%s %s: spot not usable before starting: %s', m.name, axName(ax), q.msg); end

n = 2 * o.cycles;
dirs = repmat([1; -1], o.cycles, 1);
C = nan(n + 1, 2);  C(1, :) = c0;
B = nan(n + 1, 1);  B(1) = q.total;          % brightness
R = nan(n + 1, 1);  R(1) = q.radius;         % spot size
counters = nan(n + 1, 2);  counters(1, :) = startCounter;
fprintf('%s %s (KIM101 ch%d): %d x (+%d, -%d) steps\n', m.name, axName(ax), m.channels(ax), o.cycles, o.steps, o.steps);
try
    for i = 1:n
        if ~isempty(live), live.label = sprintf('move %d/%d: %+d steps', i, n, dirs(i) * o.steps); end
        m.moveBy(dirs(i) * o.steps * unit);
        pause(o.settle_s);
        [C(i + 1, :), q] = cam.spot(o.nAvg);
        B(i + 1) = q.total;
        R(i + 1) = q.radius;
        counters(i + 1, :) = m.getPosition();
        dd = C(i + 1, :) - C(i, :);
        fprintf('   move %2d/%d  %+5d steps  spot moved (%+7.2f, %+7.2f) px   brightness %3.0f%%  radius %.1f px\n', ...
            i, n, dirs(i) * o.steps, dd, 100 * B(i + 1) / B(1), R(i + 1));
        if ~q.ok
            error('calibratePiezoMirrors:spot', 'spot lost after move %d: %s', i, q.msg);
        end
    end
catch err
    fprintf('   ABORTED (%s); moving the counter back to %s\n', err.message, mat2str(startCounter));
    try, m.moveTo(startCounter); catch, end
    rethrow(err);
end

D = diff(C);                                   % px moved by each move
u = sum(D .* dirs, 1);                         % camera direction of a + move
travel = norm(u) / n;                          % mean |displacement| per move
if travel < 0.5
    try, m.moveTo(startCounter); catch, end
    error('calibratePiezoMirrors:noMotion', ['%s %s: the spot moved only %.2f px per %d-step move. ' ...
        'Is the beam on the camera reflected by this mirror? Is the channel right?'], ...
        m.name, axName(ax), travel, o.steps);
end
u = u / norm(u);
v = [-u(2) u(1)];
along = D * u';
across = D * v';
fwd = along(dirs > 0) / o.steps;
bwd = -along(dirs < 0) / o.steps;

a = struct();
a.axis = axName(ax);
a.channel = m.channels(ax);
a.steps = o.steps;
a.pxPerStep = [mean(fwd) mean(bwd)];
a.pxPerStepAll = [fwd(:) bwd(:)];
a.scatter = [std(fwd) / mean(fwd), std(bwd) / mean(bwd)];
a.ratio = mean(fwd) / mean(bwd);
a.uradPerStep = a.pxPerStep * uradPerPx;
a.cameraDir = u;
a.cameraAngle_deg = atan2d(u(2), u(1));
a.sideways = std(across) / mean(abs(along));   % wobble across the axis direction, relative to the move
a.drift_px = (C(end, :) - C(1, :)) * u';
a.drift_steps = a.drift_px / mean(a.pxPerStep);
a.centroids = C;
a.brightness = 100 * B / B(1);               % % of the axis's first frame
a.radius_px = R;
a.moves = dirs * o.steps;
a.counters = counters;
fprintf('   + %.4f px/step, - %.4f px/step, ratio %.3f; counter back at start but spot off by %+.2f px (%+.0f steps)\n', ...
    a.pxPerStep, a.ratio, a.drift_px, a.drift_steps);

% ---- steer the spot back to where it started (closed loop on the camera)
a.returnOk = false;
a.returnErr_px = NaN;
a.returnReason = 'not tried';
if o.returnToStart
    if ~isempty(live)
        live.label = 'steering back to the start';
        live.setTarget(c0);
    end
    ret = steerMirrorToSpot(m, c0, struct('axes', axName(ax), 'camera', cam, 'tol_px', o.returnTol_px, ...
        'settle_s', o.settle_s, 'nAvg', o.nAvg, 'outDir', '', 'plot', false, 'verbose', false));
    a.returnOk = ret.ok;
    a.returnErr_px = ret.finalDist_px;
    a.returnReason = ret.reason;
    if ret.ok
        fprintf('   returned: spot %.2f px from its start after %d moves (counter %+d vs start)\n', ...
            ret.finalDist_px, size(ret.trace, 1), m.getPosition() * unit' - startCounter * unit');
    else
        noteReturn(ret, o.returnTol_px, 'its start');     % a small miss is only a comment
    end
end
a.endCounter = m.getPosition();
end

% =====================================================================
function txt = report(cal, o, cam, t0, uradPerPx, centreLine)
L = {};
L{end+1} = sprintf('\n==== PIM1 calibration  %s ====', t0);
L{end+1} = sprintf('camera %s (%s), exposure %.3g ms, pixel %.3g um, lens f = %g mm, telescope x%g => 1 px = %.3g urad tilt', ...
    cam.serial, cam.model, cam.exposure_ms, o.pixel_um, o.focal_mm, o.telescopeMag, uradPerPx);
if ~isempty(centreLine), L{end+1} = centreLine; end
L{end+1} = sprintf('%d x (+%d, -%d) steps per axis', o.cycles, o.steps, o.steps);
L{end+1} = '';
L{end+1} = sprintf('%-7s %-4s %-4s %10s %10s %8s %15s %17s %8s %9s %14s', 'mirror', 'axis', 'ch', ...
    '+ px/step', '- px/step', '+/- ', 'scatter +/-', 'urad/step +/-', 'cam dir', 'sideways', 'drift/cycles');
for k = 1:numel(cal)
    for a = 1:2
        x = cal(k).axis(a);
        L{end+1} = sprintf('%-7s %-4s %-4d %10.4f %10.4f %8.3f %7.1f%% %5.1f%% %8.3f %7.3f %7.0f deg %8.1f%% %+9.0f steps', ...
            cal(k).mirror, x.axis, x.channel, x.pxPerStep, x.ratio, 100 * x.scatter, x.uradPerStep, ...
            x.cameraAngle_deg, 100 * x.sideways, x.drift_steps); %#ok<AGROW>
    end
end
L{end+1} = '';
for k = 1:numel(cal)
    x = cal(k).axis;
    ret = '';
    tried = ~strcmp({x.returnReason}, 'not tried');
    errs = [x.returnErr_px];
    bad = find(tried & ~(errs <= 2));                     % more than 2 px off, or no spot
    near = find(tried & ~[x.returnOk] & errs <= 2);       % a small miss: only a comment
    if ~isempty(bad), ret = sprintf('   NOT returned: %s', strjoin({x(bad).axis}, ', ')); end
    for j = near
        ret = [ret sprintf('   (note: %s back within %.2f px - fine)', x(j).axis, errs(j))]; %#ok<AGROW>
    end
    L{end+1} = sprintf('%-7s x and y move the spot %.0f deg apart on the camera (90 = square)%s', ...
        cal(k).mirror, cal(k).xyAngle_deg, ret); %#ok<AGROW>
end
for k = 1:numel(cal)
    for a = 1:2
        x = cal(k).axis(a);
        flag = '';
        if min(x.brightness) < 80, flag = '   <- brightness fell: beam probably clipped'; end
        L{end+1} = sprintf('%-7s %s  spot brightness %.0f-%.0f%% of start, radius %.1f-%.1f px%s', ...
            cal(k).mirror, x.axis, min(x.brightness), max(x.brightness), min(x.radius_px), max(x.radius_px), flag); %#ok<AGROW>
    end
end
L{end+1} = '"sideways" = move-to-move wobble across the axis direction, relative to the move size.';
L{end+1} = '';
L{end+1} = '"uradPerStep" for the setup json (mirror x/y after "invert", [[x+, x-], [y+, y-]] urad tilt per step):';
for k = 1:numel(cal)
    u = cal(k).uradPerStep;
    inv = '';
    if any(cal(k).invert), inv = sprintf('   (json invert = [%d %d]: swap + and - of an axis if you change it)', cal(k).invert); end
    L{end+1} = sprintf('  %-6s "uradPerStep": [[%.4f, %.4f], [%.4f, %.4f]]%s', cal(k).mirror, u(1, :), u(2, :), inv); %#ok<AGROW>
end
L{end+1} = '';
L{end+1} = ['To come back after N steps one way, move N * (px/step this way) / (px/step other way) the other way. ' ...
    '"drift" = how far off the spot ended after the +/- cycles with the counter back at its start.'];
L{end+1} = '';
txt = sprintf('%s\n', L{:});
end

function f = plotCal(cal)
nAx = 2 * numel(cal);
f = figure('Name', 'PIM1 calibration', 'Color', 'w', 'Position', [100 100 300 * nAx 600]);
tl = tiledlayout(f, 2, nAx, 'TileSpacing', 'compact');
col = 0;
for k = 1:numel(cal)
    for a = 1:2
        col = col + 1;
        x = cal(k).axis(a);
        C = x.centroids - x.centroids(1, :);
        ax1 = nexttile(tl, col);
        plot(ax1, C(:, 1), C(:, 2), '-', 'Color', [0.7 0.7 0.7]); hold(ax1, 'on');
        plot(ax1, C(1, 1), C(1, 2), 'ko', 'MarkerFaceColor', 'k');
        plot(ax1, C(end, 1), C(end, 2), 'rs', 'MarkerFaceColor', 'r');
        axis(ax1, 'equal'); grid(ax1, 'on');
        xlabel(ax1, 'camera x [px]'); ylabel(ax1, 'camera y [px]');
        title(ax1, sprintf('%s %s: spot (o start, red = after cycles)', cal(k).mirror, x.axis), 'Interpreter', 'none');
        ax2 = nexttile(tl, col + nAx);
        plot(ax2, x.pxPerStepAll(:, 1), 'bo-', 'MarkerFaceColor', 'b'); hold(ax2, 'on');
        plot(ax2, x.pxPerStepAll(:, 2), 'rs-', 'MarkerFaceColor', 'r');
        grid(ax2, 'on');
        xlabel(ax2, 'cycle'); ylabel(ax2, 'px / step');
        legend(ax2, {'+ moves', '- moves'}, 'Location', 'best');
        title(ax2, sprintf('ratio +/- = %.3f', x.ratio));
    end
end
end

% =====================================================================
function restoreHook(cam, h)
if isvalid(cam), cam.onSpot = h; end
end

function o = defaults(opts)
o = struct('mirrors', {{'sted1', 'sted2'}}, 'steps', 500, 'cycles', 5, 'settle_s', 0.3, ...
    'nAvg', 3, 'focal_mm', 200, 'pixel_um', [], 'telescopeMag', 1, 'exposure_ms', [], ...
    'returnToStart', true, 'returnTol_px', 0.5, 'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, ...
    'outDir', 'C:\lab\piezoMirrorCalibration', 'plot', true, 'live', true, ...
    'centreWith', 'sted1', 'centreTarget', [], 'centreTol_px', 0.5);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k})
        error('calibratePiezoMirrors:opts', 'Unknown option "%s".', fn{k});
    end
    o.(fn{k}) = opts.(fn{k});
end
if o.cycles < 2, error('calibratePiezoMirrors:opts', 'cycles must be >= 2 (to estimate the scatter).'); end
end
