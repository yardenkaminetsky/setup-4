function res = alignGreenOnRed(opts)
% alignGreenOnRed - put the GREEN spot on the RED (STED) spot on the camera
% (21 Dec 2026, the user: "camera align of green on red"). Camera behind the
% f = 200 mm lens (as alignLaser / alignStedBeam): the spot's place there is
% the beam's ANGLE, so this makes green go the same way as red.
% Only a GREEN mirror moves (green2 by default, the near one that centres;
% 'mirror', 'green1' for the far one). The STED mirrors never move.
%
%   res = alignGreenOnRed();
%   res = alignGreenOnRed(struct('mirror', 'green1', 'tol_px', 0.5));
%
% 1. RED: green off, STED AOM on -> the red spot's centre (its colour must
%    not be green) = the target.
% 2. GREEN: STED AOM off, green on -> the green spot (its colour must be green).
% 3. It ASKS (dialog; 'ask', false = no question): move <mirror> to put green on
%    red? (the distance in px and x / y)
% 4. steerMirrorToSpot moves the mirror, both axes, closed loop on the
%    camera (the counters are not trusted), until green is within tol_px of
%    the red centre.
% 5. RED once more (did it drift?) and GREEN once more: the final distance.
% At the end the lasers are as they were at the start.
% Close ThorCam first.
%
% Options: mirror 'green2', axes 'xy', tol_px 1, maxNetSteps 4000 (per axis,
%   from the start), maxStep 500, startStep 100, nAvg 3, exposurePeak 0.5,
%   greenMinRatio 2 (green's colour pixels at least 2x red/blue), redMaxRatio
%   1 (the red spot's green pixels below 1x red), settle_s 0.5, ask true,
%   camera [] (a ThorlabsCamera or its config), json, outDir
%   'C:\lab\piezoMirrorCalibration', lookFcn / steerFcn / answerFcn (tests).
% res: ok, why, red, green (start), steer (steerMirrorToSpot's result),
%   redAfter, greenAfter, dist_px (final), dxy_px, counterStart, counterEnd.
%
% See also alignStedBeam, steerMirrorToSpot, stedLasers, ThorlabsCamera.spotColour.

if nargin < 1, opts = struct(); end
o = struct('mirror', 'green2', 'axes', 'xy', 'tol_px', 1, 'maxNetSteps', 4000, 'maxStep', 500, 'startStep', 100, ...
    'nAvg', 3, 'exposurePeak', 0.5, 'greenMinRatio', 2, 'redMaxRatio', 1, 'settle_s', 0.5, 'ask', true, ...
    'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'lookFcn', [], 'steerFcn', [], 'answerFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignGreenOnRed:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if ~any(strcmp(o.mirror, {'green1', 'green2'}))
    error('alignGreenOnRed:opts', 'mirror: ''green2'' (default, the near one) or ''green1'' - green mirrors only.');
end
res = struct('ok', false, 'why', '', 'red', [], 'green', [], 'steer', [], 'redAfter', [], 'greenAfter', [], ...
    'dist_px', NaN, 'dxy_px', [NaN NaN], 'counterStart', [], 'counterEnd', []);

% ---- the green mirror (reconnect with it when the open connection lacks it) ----
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, {'green1', 'green2'});
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    if ~any(strcmpi(have, o.mirror))
        want = unique([have(:)', {'green1', 'green2'}], 'stable');
        fprintf('The open mirror connection has %s, not %s: reconnecting with %s (nothing moves)\n', ...
            strjoin(have, ', '), o.mirror, strjoin(want, ', '));
        PiezoMirrors.close();
        PiezoMirrors.init(o.json, want);
    end
end
m = PiezoMirrors.get(o.mirror);
res.counterStart = m.getPosition();

% ---- camera and lasers (only for the real run) ----
cam = []; L = [];
if isempty(o.lookFcn)
    if exist('ThorlabsCamera', 'class') ~= 8          % the camera code (src\Physical\Camera) on the path
        addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'Camera'));
    end
    if isobject(o.camera)
        cam = o.camera;
    else
        cam = ThorlabsCamera(o.camera);
        camCleanup = onCleanup(@() delete(cam)); %#ok<NASGU>
    end
    L = stedLasers();
    was = struct('green', L.isOn('green'), 'sted', L.isOn('sted'));
    laserCleanup = onCleanup(@() putBack(L, was)); %#ok<NASGU>
end

fprintf('\nalignGreenOnRed: the green spot onto the red one on the camera, moving %s only (counter %s).\n', ...
    o.mirror, mat2str(res.counterStart));

% ---- 1. red, 2. green ----
R = look('red');
res.red = R;
if ~R.ok, res = done(res, ['red: ' R.msg]); return; end
G = look('green');
res.green = G;
if ~G.ok, res = done(res, ['green: ' G.msg]); return; end
d0 = G.spot - R.spot;
fprintf('   red at (%.1f, %.1f) px, green at (%.1f, %.1f) px: green is %.1f px off (x %+.1f, y %+.1f)\n', ...
    R.spot, G.spot, norm(d0), d0);
if norm(d0) <= o.tol_px
    res.dist_px = norm(d0); res.dxy_px = d0; res.counterEnd = m.getPosition();
    res = done(res, sprintf('already on red: %.1f px (tol_px %.1f), nothing moved', norm(d0), o.tol_px), true); return
end

% ---- 3. ask ----
q = sprintf(['Move %s to put the green spot on the red one? Green is %.1f px off (x %+.1f, y %+.1f px). ' ...
    'Closed loop on the camera, at most %d steps per axis.'], o.mirror, norm(d0), d0, o.maxNetSteps);
if o.ask
    if ~isempty(o.answerFcn)
        a = o.answerFcn(q);
    else
        a = questdlg(q, 'Green on red', 'Move', 'Cancel', 'Move');
    end
    if ~strcmpi(a, 'Move'), res.counterEnd = m.getPosition(); res = done(res, 'cancelled: nothing moved'); return; end
end

% ---- 4. steer (green is on) ----
st = struct('axes', o.axes, 'tol_px', o.tol_px, 'maxNetSteps', o.maxNetSteps, 'maxStep', o.maxStep, ...
    'startStep', o.startStep, 'nAvg', o.nAvg, 'outDir', o.outDir, 'json', o.json);
if isempty(o.steerFcn)
    st.camera = cam;
    res.steer = steerMirrorToSpot(o.mirror, R.spot, st);
else
    res.steer = o.steerFcn(o.mirror, R.spot, st);
end
fprintf('   steering: %s\n', res.steer.reason);

% ---- 5. red again (drift), green again ----
R2 = look('red'); res.redAfter = R2;
G2 = look('green'); res.greenAfter = G2;
res.counterEnd = m.getPosition();
if ~(R2.ok && G2.ok)
    res = done(res, sprintf('steered (%s), but the check failed: %s', res.steer.reason, ...
        ifelse(R2.ok, ['green: ' G2.msg], ['red: ' R2.msg]))); return
end
d1 = G2.spot - R2.spot;
res.dist_px = norm(d1); res.dxy_px = d1;
drift = norm(R2.spot - R.spot);
ok = res.dist_px <= max(1, 2 * o.tol_px);
res = done(res, sprintf(['green is %.1f px from red (x %+.1f, y %+.1f) - was %.1f px; %s counter %s -> %s; ' ...
    'the red spot moved %.1f px meanwhile'], res.dist_px, d1, norm(d0), o.mirror, mat2str(res.counterStart), ...
    mat2str(res.counterEnd), drift), ok);

    % ------------------------------------------------------------
    function S = look(which)
        % one laser on, the other off: the spot and its colour
        if ~isempty(o.lookFcn), S = o.lookFcn(which); return; end
        S = struct('ok', false, 'spot', [NaN NaN], 'msg', '', 'colour', []);
        try
            L.set('green', strcmp(which, 'green'));
            L.set('sted', strcmp(which, 'red'));
        catch e
            S.msg = ['the lasers could not be switched: ' e.message]; return
        end
        pause(o.settle_s);
        cam.autoExpose(o.exposurePeak);
        [c, qq, img] = cam.spot(o.nAvg);
        if ~((qq.ok || startsWith(qq.msg, 'saturated')) && all(isfinite(c)))
            S.msg = sprintf('no %s spot on the camera (%s)', which, qq.msg); return
        end
        S.spot = c;
        if numel(cam.bayer) == 4
            col = ThorlabsCamera.spotColour(img, cam.bayer, c, max(8, 2.5 * qq.radius));
            S.colour = col;
            if strcmp(which, 'green') && col.greenRatio < o.greenMinRatio
                S.msg = sprintf('the spot is not green (green %.1fx red/blue): is the green laser on and the STED AOM off?', ...
                    col.greenRatio); return
            end
            if strcmp(which, 'red') && col.greenRatio >= o.redMaxRatio
                S.msg = sprintf('the spot looks green (green %.1fx red/blue): is the STED AOM on and the green off?', ...
                    col.greenRatio); return
            end
        end
        S.ok = true;
        fprintf('   %s spot at (%.1f, %.1f) px (exposure %.2f ms)\n', which, c, cam.exposure_ms);
    end
end

function r = done(r, why, ok)
if nargin < 3, ok = false; end
r.ok = ok; r.why = why;
fprintf('\n<strong>alignGreenOnRed: %s</strong>\n', why);
end

function putBack(L, was)
try, L.set('green', was.green); L.set('sted', was.sted); catch, end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
