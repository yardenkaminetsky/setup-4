function res = mirrorSweepXZ(opts)
% mirrorSweepXZ - xz scans (axis x) or yz scans (axis y) at 7 step values of one mirror axis:
% -900, -600, -300, 0, +300, +600, +900 (from where it is now), shown side by side in
% step order; at the end the mirror goes back to where it started.
% The user, 24 Dec 2026: "prepare a code that scan xz than moves 300, 600 and
% to the other side as well, gives you 5 photos organized by step value".
%
%   res = mirrorSweepXZ();                                    % asks mirror + axis
%   res = mirrorSweepXZ(struct('mirror', 'sted1', 'axis', 'x'));
%
% FIRST it finds the gold bead (mirror not moved): an xy scan (findWindow 3 um)
% around the stage -> the brightest spot = the bead's x, y; then an xz through
% it (xz for axis x, yz for axis y; findZ 6 um tall) -> its z. No clear bead (peak not above minPeak 100 and
% 5x the noise) = it stops, nothing moved. The sweep scans are centred there.
% Order: scan at 0, +300, +600, +900, back to 0, -300, -600, -900, back to 0 (start).
% The scan is centred where the stage is now (or 'centre' [x y], 'z').
% Axis: 'x' or 'y' of the mirror (as in the GUI: x = its first channel, y = its second).
%
% Options: mirror '', axis '' (asked when empty), steps -900:300:900,
%   window [5 4] (um, lateral and z), points [25 25], pixelTime 0.015, fastScan true,
%   findWindow 3, findZ 6, findPoints 25, minPeak 100,
%   autoSave false (scans are not saved), settle 1 (s), maxOneMove 500, centre [], z [],
%   json, stageName '', show true (false = no window; alignBySweeps draws its own),
%   saveDir 'C:\lab\mirrorSweeps' (every sweep saved there as .mat + .png; '' = not saved); tests: mirrorObj (getPosition/moveBy), scanFcn
%   (S = scanFcn(c, window, points) with S.img rows = z, S.a, S.b), askFcn.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('mirror', '', 'axis', '', 'steps', -900:300:900, 'window', [5 4], ...
    'points', [25 25], 'pixelTime', 0.015, 'fastScan', true, 'autoSave', false, 'settle', 1, ...
    'maxOneMove', 500, 'centre', [], 'z', [], 'findWindow', 3, 'findZ', 6, 'findPoints', 25, 'minPeak', 100, 'json', PiezoMirrorGui.DEFAULT_JSON, 'stageName', '', ...
    'show', true, 'saveDir', 'C:\lab\mirrorSweeps', 'mirrorObj', [], 'scanFcn', [], 'askFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('mirrorSweepXZ:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
steps = sort(double(o.steps(:)'));
if ~any(steps == 0), steps = sort([steps 0]); end

% ---------------- which mirror / axis ----------------
if isempty(o.mirror) || isempty(o.axis)
    if ~isempty(o.askFcn)
        a = o.askFcn();
    else
        a = inputdlg({'Mirror (sted1, sted2, green1, green2):', 'Axis (x or y):'}, ...
            'mirrorSweepXZ', 1, {'sted1', 'x'});
    end
    if isempty(a), res = struct('stopped', 'cancelled'); disp('Cancelled.'); return; end
    o.mirror = lower(strtrim(a{1})); o.axis = lower(strtrim(a{2}));
end
o.axis = lower(char(o.axis));
if ~any(strcmp(o.axis, {'x', 'y'})), error('mirrorSweepXZ:axis', 'Axis must be x or y.'); end
mAx = 1 + strcmp(o.axis, 'y');        % x -> the mirror's first channel, y -> its second
kindZ = [o.axis 'z'];                 % axis x -> xz scans, axis y -> yz scans

mir = o.mirrorObj;
if isempty(mir)
    inst = PiezoMirrors.getInstanceIfExists();
    if isempty(inst)
        PiezoMirrors.init(o.json, {o.mirror});
    else
        have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
        if ~any(strcmpi(have, o.mirror))
            fprintf('Reconnecting mirrors with %s added (nothing moves).\n', o.mirror);
            PiezoMirrors.close(); PiezoMirrors.init(o.json, unique([have(:)' {o.mirror}], 'stable'));
        end
    end
    mir = PiezoMirrors.get(o.mirror);
end
p0 = mir.getPosition();

% ---------------- scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner), error('mirrorSweepXZ:scanner', 'No stage scanner: start the lab setup (the GUI) first.'); end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.z), o.z = stage.Pos('z'); end
end
if isempty(o.centre), o.centre = [0 0]; end
if isempty(o.z), o.z = 0; end
c = [double(o.centre(1:2)) double(o.z)];
fprintf('%s %s starts at [%d %d]; steps %s; scan centre %.3f %.3f z %.3f.\n', ...
    o.mirror, o.axis, p0, mat2str(steps), c);

% ---------------- find the gold bead first (mirror at its start) ----------------
% xy at the stage z -> the bead's x, y; then xz through it -> the bead's z.
% The sweep's window stays there, so a mirror move shows as the bead shifting.
T = scanK('xy', [o.findWindow o.findWindow], [o.findPoints o.findPoints]);
[pk, bx, by, okB] = brightest(T);
if ~okB
    res = struct('stopped', 'no bead'); fprintf(['No gold bead found in the xy scan (%.1f um around %.3f %.3f, peak %.0f): ' ...
        'put the stage on the bead and start again. Nothing moved.\n'], o.findWindow, c(1:2), pk); return
end
c(1:2) = [bx by];
T = scanK(kindZ, [o.window(1) o.findZ], [o.points(1) o.findPoints]);
[pk, ~, bz, okB] = brightest(T);
if ~okB
    res = struct('stopped', 'no bead'); fprintf('Bead seen in xy but not in the z scan (peak %.0f): check z and start again. Nothing moved.\n', pk); return
end
c(3) = bz;
fprintf('Gold bead found at x %.3f  y %.3f  z %.3f (peak %.0f): the sweep scans are centred there.\n', c, pk);

% ---------------- the sweep: 0, +, back, -, back ----------------
order = [0, steps(steps > 0), 0, fliplr(steps(steps < 0)), 0];
S = cell(1, numel(steps)); cur = 0;
try
    for k = 1:numel(order)
        goTo(order(k));
        j = find(steps == order(k), 1);
        if k == numel(order) || ~isempty(S{j}), continue; end       % back-to-0 legs: no new scan
        fprintf('  scan at %+d ...\n', order(k));
        S{j} = scanK(kindZ, o.window, o.points);
    end
catch err
    fprintf('Stopped (%s): going back to the start.\n', err.message);
    goTo(0);
    rethrow(err);
end
fprintf('%s back at [%d %d].\n', o.mirror, mir.getPosition());

% ---------------- the pictures, in step order ----------------
f = [];
if o.show
f = figure('Name', sprintf('mirrorSweepXZ %s %s', o.mirror, o.axis), 'Color', 'w', ...
    'Position', [60 200 300 * numel(steps) 380]);
for j = 1:numel(steps)
    ax = subplot(1, numel(steps), j);
    imagesc(ax, S{j}.a, S{j}.b, S{j}.img); axis(ax, 'image', 'xy');
    pk = max(S{j}.img(:));
    title(ax, sprintf('%s %s  %+d\npos %d  |  peak %.0f', o.mirror, o.axis, steps(j), ...
        p0(mAx) + steps(j), pk));
    xlabel(ax, [o.axis ' (\mum)']); if j == 1, ylabel(ax, 'z (\mum)'); end
end
drawnow
end
res = struct('mirror', o.mirror, 'axis', o.axis, 'start', p0, 'steps', steps, 'bead', c, ...
    'scans', {S}, 'figure', f, 'stopped', '', 'file', '');
if ~isempty(o.saveDir)
    % every sweep is kept (user, 24 Dec): saveDir\sweep_<time>_<mirror>_<axis>.mat / .png (not the AutoSave folder)
    if ~isfolder(o.saveDir), mkdir(o.saveDir); end
    base = fullfile(o.saveDir, sprintf('sweep_%s_%s_%s', datestr(now, 'yyyymmdd_HHMMSS'), o.mirror, o.axis));
    r = res; r.figure = []; save([base '.mat'], 'r');
    if ~isempty(f) && isgraphics(f), try, exportgraphics(f, [base '.png']); catch, end, end
    res.file = [base '.mat']; fprintf('Saved: %s.mat\n', base);
end

    function goTo(s)
        d = s - cur;
        while d ~= 0
            piece = sign(d) * min(abs(d), o.maxOneMove);
            v = [0 0]; v(mAx) = piece; mir.moveBy(v); d = d - piece;
        end
        if s ~= cur && o.settle > 0 && isempty(o.scanFcn), pause(o.settle); end
        cur = s;
    end

    function [pk, xa, xb, ok] = brightest(T)
        % the brightest point of the smoothed picture; ok = it stands clearly above the background
        k3 = ones(3) / 9;
        Sm = conv2(T.img, k3, 'same') ./ conv2(ones(size(T.img)), k3, 'same');
        [pk, i] = max(Sm(:)); [ib, ia] = ind2sub(size(Sm), i);
        xa = T.a(ia); xb = T.b(ib);
        bg = median(Sm(:)); nz = 1.4826 * median(abs(Sm(:) - bg));
        ok = pk > o.minPeak && pk > bg + 5 * max(nz, 1);
    end

    function T = scanK(kind, win, pts)
        hw = win / 2;
        if ~isempty(o.scanFcn)
            T = o.scanFcn(kind, c, win, pts);
        else
            sp = StageScanParams();
            if strcmp(kind, 'xy')
                sp.from = [c(1) - hw(1), c(2) - hw(2), c(3)]; sp.to = [c(1) + hw(1), c(2) + hw(2), c(3)];
                sp.numPoints = [pts(1) pts(2) 1]; sp.isFixed = [false false true];
            elseif strcmp(kind, 'yz')
                sp.from = [c(1), c(2) - hw(1), c(3) - hw(2)]; sp.to = [c(1), c(2) + hw(1), c(3) + hw(2)];
                sp.numPoints = [1 pts(1) pts(2)]; sp.isFixed = [true false false];
            else
                sp.from = [c(1) - hw(1), c(2), c(3) - hw(2)]; sp.to = [c(1) + hw(1), c(2), c(3) + hw(2)];
                sp.numPoints = [pts(1) 1 pts(2)]; sp.isFixed = [false true false];
            end
            sp.fixedPos = c; sp.pixelTime = o.pixelTime; sp.continuous = false; sp.fastScan = o.fastScan;
            sp.autoSave = o.autoSave; sp.isMWContrastScan = false;
            if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
            img = [];
            for t = 1:3
                try, scanner.startScan(sp); img = scanner.mScan; break
                catch e, fprintf('  scan did not run (%s) - trying again.\n', e.message); pause(1); end
            end
            a = sp.getFirstScanAxisVector(); b = sp.getSecondScanAxisVector();
            if isempty(img), img = zeros(numel(b), numel(a)); end
            T = struct('img', img(:, :, 1), 'a', a, 'b', b);
        end
        T.img = double(T.img); T.a = double(T.a(:)'); T.b = double(T.b(:)');
    end
end
