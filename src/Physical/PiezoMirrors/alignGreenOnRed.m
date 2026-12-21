function res = alignGreenOnRed(opts)
% alignGreenOnRed - put the GREEN spot on the RED (STED) spot on the camera
% (21 Dec 2026, the user: "camera align of green on red"). Camera behind the
% f = 200 mm lens (as alignLaser / alignStedBeam): the spot's place there is
% the beam's ANGLE, so this makes green go the same way as red.
% It works EXACTLY like the red camera alignment (alignStedBeam: sweepAxis
% 'xy', the same settings and the same live window) with the GREEN mirrors:
%   green1 (far)  is walked to its edges, one axis at a time (as sted2),
%   green2 (near) brings the spot back after every move (as sted1),
% and the spot is brought back onto the RED spot's centre, not the camera's.
% The edges: where the green spot is 15% dimmer than its best (edgeDrop 0.15,
% the user 21 Dec; the red alignment uses 0.3 = 30% dimmer).
% The STED mirrors never move.
%
%   res = alignGreenOnRed();
%   res = alignGreenOnRed(struct('sweepOpts', struct('maxRounds', 8)));
%   res = alignGreenOnRed(struct('method', 'fast'));   % FAST, less accurate: climbBrightness
%
% method 'edges' (default): the red alignment below (both edges each round).
% method 'fast': no edges - green1 steps the way the spot gets brighter, and
%   when it gets dimmer jumps straight to the top of a parabola through the
%   last three points; x, then y, rounds with half the step, until a round
%   gains < 1%. green2 keeps the spot on red after every move. Options for
%   it in fastOpts (help climbBrightness): step 400, minStep 50, maxRounds 4,
%   minGain 0.01, roundGain 0.01, maxStepsAxis 12, maxTravel 6000.
%
% 1. RED: green off, STED AOM on -> the red spot's centre = the target.
% 2. GREEN: STED AOM off, green on -> the green spot (colours are not checked).
% 3. The red alignment with green1 / green2 (live window, STOP button).
% 4. RED once more (did it drift?) and GREEN once more: the final distance.
% At the end the lasers are as they were at the start. Close ThorCam first.
%
% Options: mirror 'green2' (re-centres), walkMirror 'green1' (walked),
%   sweepOpts struct() (any sweepAxis / alignStedBeam option, e.g. maxRounds,
%   edgeDrop (here 0.15: edges at 85% of the best), doneFrac), tol_px 1 (only reported: the walk always runs), nAvg 3,
%   exposurePeak 0.5, maxExposure_ms 200, (greenMinRatio, redMaxRatio: accepted, no longer used), settle_s 0.5, camera [],
%   json, outDir 'C:\lab\piezoMirrorCalibration', lookFcn / steerFcn (tests).
% res: ok, why, red, green, steer (sweepAxis's result), redAfter, greenAfter,
%   dist_px (final), dxy_px, counterStart, counterEnd (of the re-centring mirror).
%
% See also alignStedBeam, steerMirrorToSpot, stedLasers, ThorlabsCamera.spotColour.

if nargin < 1, opts = struct(); end
o = struct('mirror', 'green2', 'axes', 'xy', 'tol_px', 1, 'maxNetSteps', 4000, 'maxStep', 500, 'startStep', 100, ...
    'nAvg', 3, 'exposurePeak', 0.5, 'greenMinRatio', 2, 'redMaxRatio', 1, 'settle_s', 0.5, 'ask', true, ...
    'camera', [], 'json', PiezoMirrorGui.DEFAULT_JSON, 'outDir', 'C:\lab\piezoMirrorCalibration', ...
    'maxExposure_ms', 200, 'lookFcn', [], 'steerFcn', [], 'answerFcn', [], 'walkMirror', 'green1', 'sweepOpts', struct(), ...
    'method', 'edges', 'fastOpts', struct(), 'fastLightFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('alignGreenOnRed:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if ~any(strcmp(o.mirror, {'green1', 'green2'})) || ~any(strcmp(o.walkMirror, {'green1', 'green2'})) || strcmp(o.mirror, o.walkMirror)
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
    if ~all(ismember({'green1', 'green2'}, lower(have)))
        want = unique([have(:)', {'green1', 'green2'}], 'stable');
        fprintf('The open mirror connection has %s, not both green mirrors: reconnecting with %s (nothing moves)\n', ...
            strjoin(have, ', '), strjoin(want, ', '));
        PiezoMirrors.close();
        PiezoMirrors.init(o.json, want);
    end
end
m = PiezoMirrors.get(o.mirror);
res.counterStart = m.getPosition();

% ---- camera and lasers (only for the real run) ----
cam = []; L = []; live = []; liveNow([]);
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
    % the live window from the start (the same one the red alignment uses);
    % sweepAxis then keeps using it
    live = SpotLiveView('Green on red', true, struct('sweep', true));
    oldHook = cam.onSpot;
    cam.onSpot = @(img, cc, qq) live.update(img, cc, qq);
    hookCleanup = onCleanup(@() restoreHook(cam, oldHook)); %#ok<NASGU>
    live.section('green on red');
    liveNow(live);
    L = stedLasers();
    was = struct('green', L.isOn('green'), 'sted', L.isOn('sted'));
    laserCleanup = onCleanup(@() putBack(L, was)); %#ok<NASGU>
end

fprintf(['\nalignGreenOnRed: the green spot onto the red one on the camera - the red alignment with %s walked ' ...
    'and %s re-centring (counters %s %s, %s %s).\n'], o.walkMirror, o.mirror, o.walkMirror, ...
    mat2str(PiezoMirrors.get(o.walkMirror).getPosition()), o.mirror, mat2str(res.counterStart));

% ---- 1. red, 2. green ----
R = look('red');
res.red = R;
if ~R.ok, res = done(res, ['red: ' R.msg]); return; end
G = look('green');
res.green = G;
if ~G.ok, res = done(res, ['green: ' G.msg]); return; end
d0 = G.spot - R.spot;
if ~isempty(live), live.setTarget(R.spot); end
fprintf('   red at (%.1f, %.1f) px, green at (%.1f, %.1f) px: green is %.1f px off (x %+.1f, y %+.1f)\n', ...
    R.spot, G.spot, norm(d0), d0);
if norm(d0) <= o.tol_px
    fprintf('   green is already on red (%.1f px); the walk with %s still runs, as in the red alignment\n', norm(d0), o.walkMirror);
end

% ---- 3. green on, STED off; 4. the red alignment, with the green mirrors ----
% exactly alignStedBeam (sweepAxis 'xy', same settings, live window), but:
% the walked mirror = green1, the re-centring mirror = green2, and the target
% = the red spot instead of the camera centre.
sw = struct('ask', false, 'useFit', 'A', 'withB', false, 'scanFrac', 0, 'maxRounds', 20, ...
    'minGain', 0.01, 'doneFrac', 0.05, 'edgeDrop', 0.15, 'plot', false, 'greenFirst', false, 'greenAfter', false, ...
    'sweepMirror', o.walkMirror, 'centreMirror', o.mirror, 'target', R.spot, 'live', true, ...
    'outDir', o.outDir, 'json', o.json, 'liveView', live);
f2 = fieldnames(o.sweepOpts);
for k = 1:numel(f2), sw.(f2{k}) = o.sweepOpts.(f2{k}); end
fprintf('   now the red alignment on green: %s walks, %s brings the green spot back onto red (%.1f, %.1f) px\n', ...
    o.walkMirror, o.mirror, R.spot);
if strcmp(o.method, 'fast')
    % the FAST way: no edges - go where it gets brighter, jump to the top
    fo = o.fastOpts; fo.live = live;
    if isempty(o.steerFcn)
        L.set('sted', false); L.set('green', true); pause(o.settle_s);
        fo.camera = cam;
    else
        fo.lightFcn = o.fastLightFcn; fo.centreFcn = @() o.steerFcn(o.mirror, R.spot, sw); fo.settle_s = 0;
    end
    fprintf('   FAST: %s climbs the brightness, %s keeps the green spot on red\n', o.walkMirror, o.mirror);
    res.steer = climbBrightness(o.walkMirror, o.mirror, R.spot, fo);
    res.steer.stopReason = res.steer.why; res.steer.sw = sw;
elseif isempty(o.steerFcn)
    L.set('sted', false); L.set('green', true); pause(o.settle_s);
    sw.camera = cam;
    res.steer = sweepAxis('xy', sw);
else
    res.steer = o.steerFcn(o.mirror, R.spot, sw);
end
if isfield(res.steer, 'stopReason'), why0 = res.steer.stopReason; else, why0 = res.steer.reason; end
fprintf('   alignment: %s\n', why0);
res.steer.reason = why0;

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
    function ok = exposeCapped()
        % as cam.autoExpose, but never above maxExposure_ms (a dark camera
        % would otherwise push the exposure to seconds per frame and hang)
        full = 2^cam.bitDepth - 1; ok = false;
        for it = 1:8
            [~, ~, im] = cam.spot(1);
            v = sort(double(im(:)), 'descend');
            pk = (v(5) - median(double(im(:)))) / full;
            if v(5) >= 0.98 * full
                want = cam.exposure_ms / 4;
            elseif abs(pk - o.exposurePeak) < 0.15 * o.exposurePeak
                ok = true; return
            else
                want = cam.exposure_ms * o.exposurePeak / max(pk, 0.005);
            end
            want = min(want, o.maxExposure_ms);
            if want == cam.exposure_ms
                ok = pk > 0.05; return                 % at the cap: enough light?
            end
            cam.setExposure(want);
        end
        ok = true;
    end

    function S = look(which)
        % one laser on, the other off: the spot and its colour
        if ~isempty(o.lookFcn), S = o.lookFcn(which); return; end
        S = struct('ok', false, 'spot', [NaN NaN], 'msg', '', 'colour', []);
        if ~isempty(live), live.explain({sprintf('%s: switching the lasers, then looking for the %s spot', which, which)}); end
        fprintf('   %s: switching the lasers (green %s, STED AOM %s) ...\n', which, ...
            ifelse(strcmp(which, 'green'), 'on', 'off'), ifelse(strcmp(which, 'red'), 'on', 'off'));
        try
            L.set('green', strcmp(which, 'green'));
            L.set('sted', strcmp(which, 'red'));
        catch e
            S.msg = ['the lasers could not be switched: ' e.message]; return
        end
        pause(o.settle_s);
        fprintf('   %s: setting the camera exposure ...\n', which);
        if ~exposeCapped()
            S.msg = sprintf(['no %s light on the camera even at %.0f ms exposure (maxExposure_ms): is the %s ' ...
                'laser on and its beam on the camera?'], which, o.maxExposure_ms, which);
            return
        end
        fprintf('   %s: exposure %.2f ms, looking for the spot ...\n', which, cam.exposure_ms);
        [c, qq, img] = cam.spot(o.nAvg);
        if ~((qq.ok || startsWith(qq.msg, 'saturated')) && all(isfinite(c)))
            S.msg = sprintf('no %s spot on the camera (%s)', which, qq.msg); return
        end
        S.spot = c;
        % no colour check (the user, 21 Dec): the right laser is switched on, that is enough
        S.ok = true;
        fprintf('   %s spot at (%.1f, %.1f) px (exposure %.2f ms)\n', which, c, cam.exposure_ms);
    end
end

function r = done(r, why, ok)
if nargin < 3, ok = false; end
r.ok = ok; r.why = why;
lv = liveNow();
if ~isempty(lv) && lv.isOpen(), try, lv.explain({why}); lv.done(why); catch, end, end
fprintf('\n<strong>alignGreenOnRed: %s</strong>\n', why);
end

function lv = liveNow(lv)
% the open live window, for done()
persistent keep
if nargin, keep = lv; end
lv = keep;
end

function restoreHook(cam, old)
try, cam.onSpot = old; catch, end
end

function putBack(L, was)
try, L.set('green', was.green); L.set('sted', was.sted); catch, end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
