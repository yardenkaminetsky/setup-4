function ret = centreSpotOnCamera(mirror, cam, opts)
% centreSpotOnCamera - steer the beam spot to the middle of the camera (or
% to opts.target) with one mirror, both axes, closed loop on the camera
% (steerMirrorToSpot). calibratePiezoMirrors and stepSizeStudy call it
% with sted1 before they start, so every test starts from the middle of
% the camera, with the most room for big moves either way.
%
%   ret = centreSpotOnCamera('sted1', cam);
%   ret = centreSpotOnCamera('sted1', cam, struct('target', [720 540]));
%
% Options (struct, all optional):
%   target       []      [x y] px ([] = the sensor's centre)
%   tol_px       0.5     done when the spot is this close
%   maxStep      2000    largest single move
%   maxNetSteps  40000   per axis, from the counter at the start
%   settle_s 0.3,  nAvg 3,  live [] (a SpotLiveView: shows the target)
%
% ret: steerMirrorToSpot's result (ok, reason, startSpot, finalSpot,
% finalDist_px, startCounter, endCounter, ...), with ok = within
% max(1, 2 * tol_px) px, like alignLaser's centring.

if nargin < 3 || isempty(opts), opts = struct(); end
o = struct('target', [], 'tol_px', 0.5, 'maxStep', 2000, 'maxNetSteps', 40000, ...
    'settle_s', 0.3, 'nAvg', 3, 'live', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('centreSpotOnCamera:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if isa(mirror, 'PiezoMirror'), m = mirror; else, m = PiezoMirrors.get(mirror); end
if isempty(o.target), o.target = [(cam.width + 1) / 2, (cam.height + 1) / 2]; end
target = double(o.target(:)');

[c, q] = cam.spot(o.nAvg);
if ~q.ok, error('centreSpotOnCamera:spot', 'Spot not usable before centring: %s', q.msg); end
fprintf('\nCentring with %s: spot at (%.1f, %.1f) px, %.1f px from the centre (%.1f, %.1f). %s counter %s.\n', ...
    m.name, c, norm(c - target), target, m.name, mat2str(m.getPosition()));
if ~isempty(o.live)
    o.live.section(sprintf('centring with %s', m.name));
    o.live.label = sprintf('%s moves the spot to the centre', m.name);
    o.live.setTarget(target);
end
ret = steerMirrorToSpot(m, target, struct('axes', 'xy', 'camera', cam, 'tol_px', o.tol_px, ...
    'maxStep', o.maxStep, 'maxNetSteps', o.maxNetSteps, 'settle_s', o.settle_s, 'nAvg', o.nAvg, ...
    'outDir', '', 'plot', false, 'verbose', false, 'live', false));
ret.ok = isfinite(ret.finalDist_px) && ret.finalDist_px <= max(1, 2 * o.tol_px);
if ret.ok
    fprintf('Centred: spot %.2f px from the centre after %d moves. %s counter %s -> %s (to undo: PiezoMirrors.get(''%s'').moveTo(%s), roughly).\n', ...
        ret.finalDist_px, size(ret.trace, 1), m.name, mat2str(ret.startCounter), mat2str(ret.endCounter), ...
        m.name, mat2str(ret.startCounter));
else
    fprintf(2, 'NOT centred: %s. Spot %.2f px from the centre.\n', ret.reason, ret.finalDist_px);
end
end
