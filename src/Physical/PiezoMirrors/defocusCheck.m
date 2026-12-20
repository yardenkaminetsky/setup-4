function res = defocusCheck(opts)
% defocusCheck - is the laser beam centred in the objective's back aperture?
% xy scans of a bead ABOVE and BELOW the focus. Away from the focus the
% light has not converged yet, so the bead's out-of-focus picture is a
% scaled shadow of the beam in the pupil (upside down below the focus):
%   centred beam   -> a round, evenly lit disk, the same above and below
%   off-centre     -> one side brighter; the bright side swaps between
%                     above and below; the light's centre moves with z (= the lean)
%   clipped        -> an edge cut flat / missing, less light
% No mirror moves: it only scans (the stage scans, as in any scan).
%
%   res = defocusCheck(struct('centre', [3324.59 734.58], 'z', 4915, 'label', 'green'));             % A
%   res = defocusCheck(struct('centre', [3324.59 734.58], 'z', 4915, 'label', 'green', 'mode', 'B')); % B
%
% Protocol A (mode 'A', default): an xy scan at the focus (finds the bead's
%   middle), xy scans at z - dz and z + dz (dz 1 um), the focus again (drift).
% Protocol B (mode 'B'): the same through a stack, zRange [-2 2] um around
%   the focus in zStep 0.5 um; the light's centre against z gives the lean in
%   x AND y at once (compare with the xz / yz tilt scans).
%
% Per plane: the light's centre (counts-weighted) and the disk's middle (the
% lit area's centre), its radius, roundness (1 = round), the four sides'
% brightness (E = +x, N = +y, W = -x, S = -y; 1 = the mean).
% The BEAM'S OFFSET in the pupil: the cone's apex is the focus, so a centred
% beam lights a disk centred on the bead's focus position; an off-centre beam
% moves the light's centre by (offset) x (disk radius), to the other side
% below the focus. offset = (light's centre - focus) / (dz tan(asin(na/nImm))),
% as a fraction of the aperture's radius (0 = centred, 0.1 = 10%), after the
% drift between the two focus scans. It needs na right (a wrong na scales it).
% If the light sits on the SAME side above and below, it is not a beam
% offset: suspect the detection (pinhole).
%
% NOTE: an angle error at the back aperture moves the whole focus sideways
% (every plane the same), which this check cannot see against the bead's own
% focus: compare the focus position with the other laser's on the same bead.
% NOTE: the detection is confocal: a lopsided disk can come from the
% detection (pinhole) side. If green and STED are lopsided the SAME way on the
% same bead, suspect the detection; if only one laser, that laser's beam.
%
% Options: centre [x y] / z of the bead's focus (default: the stage's
%   position), mode 'A' | 'B', dz 1 (A), zRange [-2 2] and zStep 0.5 (B),
%   na 1.4 and nImm 1.518 (the disk radius ~ |dz| tan(asin(na/nImm)), used
%   only to size the windows), pixel 0.2 um, maxPoints 61, focusWindow 2.5,
%   focusPoints 25, pixelTime 0.005, fastScan false, scanRetries 2, label ''
%   (in the folder name, e.g. 'green'), live true, outDir
%   'C:\lab\piezoMirrorCalibration', stageName '', scanFcn [] (tests: S =
%   scanFcn('xy', [x y z], oo) with oo.window, oo.points; S.img (rows = y), S.a, S.b).
% Saved in outDir\defocus_<label>_<time>: planes.csv, summary.txt,
% defocus.png, result.mat.
%
% See also alignGreenTilt, alignStedTilt, tiltSymmetry.

if nargin < 1, opts = struct(); end
o = defaults(opts);
T = tan(asin(min(o.na / o.nImm, 0.999)));       % disk radius per um of defocus

% ---------------- scanner ----------------
scanner = []; stageName = '';
if isempty(o.scanFcn)
    scanner = getObjByName(StageScanner.NAME);
    if isempty(scanner)
        error('defocusCheck:scanner', 'No stage scanner: start the lab setup (Setup.init / the GUI) in this MATLAB first.');
    end
    stageName = o.stageName;
    if isempty(stageName), stageName = scanner.mStageName; end
    if (isempty(stageName) || (isnumeric(stageName) && isnan(stageName))) && ~isempty(getObjByName(ClassMCS2.NAME))
        stageName = ClassMCS2.NAME;
    end
    if isempty(stageName) || (isnumeric(stageName) && isnan(stageName))
        error('defocusCheck:stage', 'No stage selected: choose the stage in the GUI (or give stageName).');
    end
    stage = getObjByName(stageName);
    if isempty(o.centre), o.centre = [stage.Pos('x') stage.Pos('y')]; end
    if isempty(o.z), o.z = stage.Pos('z'); end
end
if isempty(o.centre) || isempty(o.z), error('defocusCheck:centre', 'Give centre = [x y] and z of the bead''s focus (um).'); end

% ---------------- the planes ----------------
if strcmpi(o.mode, 'A')
    dzList = [-o.dz o.dz];
else
    dzList = o.zRange(1):o.zStep:o.zRange(2);
    dzList = dzList(abs(dzList) > 1e-9);       % the focus is scanned anyway
end

runDir = '';
if ~isempty(o.outDir)
    lab = ''; if ~isempty(o.label), lab = [o.label '_']; end
    runDir = fullfile(o.outDir, ['defocus_' lab datestr(now, 'yyyymmdd_HHMMSS')]);
    mkdir(runDir);
end

V = [];
if o.live, V = makeView(); end
t00 = tic;

fprintf(['\ndefocusCheck (protocol %s%s): the bead''s focus at x %.3f, y %.3f, z %.3f um; planes at dz %s um; ' ...
    'disk radius ~%.1f um per um of defocus (NA %.2f). No mirror moves.\n'], upper(o.mode), ...
    ifelse(isempty(o.label), '', [', ' o.label]), o.centre(1), o.centre(2), o.z, mat2str(dzList, 3), T, o.na);

% ---- the focus: the bead's middle ----
[F1, S1] = focusScan();
if F1.lost
    res = finishRun(sprintf('no bright bead in the xy scan at the focus z %.3f', o.z)); return
end
c = [F1.cw o.z];
fprintf('  focus: the bead''s middle at x %.3f, y %.3f (%.2f um from the given centre)\n', c(1), c(2), norm(F1.cw - o.centre));
showPlane(S1, F1, 0);

% ---- the planes ----
planes = struct([]);
for k = 1:numel(dzList)
    dz = dzList(k);
    r = abs(dz) * T;
    win = max(o.focusWindow, 2 * (1.3 * r + 1));
    np = min(o.maxPoints, max(25, round(win / o.pixel) + 1));
    [S, ok] = scanRetry([c(1:2) o.z + dz], win, np);
    if ~ok
        fprintf('  dz %+.2f: the scan kept coming back with zero points - skipped\n', dz);
        continue
    end
    Pl = analysePlane(S.img, S.a, S.b);
    Pl.dz = dz; Pl.t = S.t; Pl.window = win; Pl.points = np; Pl.rExpected = r;
    Pl.img = S.img; Pl.a = S.a; Pl.b = S.b;
    planes = [planes, Pl]; %#ok<AGROW>
    showPlane(S, Pl, dz);
    if Pl.lost
        fprintf('  dz %+.2f: no light above the noise (the pinhole may hide the out-of-focus light)\n', dz);
    else
        fprintf(['  dz %+.2f: radius %.2f um (expected ~%.2f), round %.2f, sides E %.2f N %.2f W %.2f S %.2f, ' ...
            'offset %+.2f x %+.2f y of the radius%s\n'], dz, Pl.rEq, r, Pl.round, Pl.sides, Pl.D, ...
            ifelse(Pl.touchesEdge, ' (the disk reaches the window''s edge)', ''));
    end
    if halted(), break; end
end

% ---- the focus again: drift ----
[F2, S2] = focusScan(); %#ok<ASGLU>
drift = [NaN NaN]; focus2t = NaN;
if ~F2.lost, drift = F2.cw - F1.cw; focus2t = F2.t; end

res = finishRun('');

    % ================= helpers =================
    function [F, S] = focusScan()
        [S, ok_] = scanRetry([o.centre o.z], o.focusWindow, o.focusPoints);
        if ~ok_, F = struct('lost', true, 'cw', [NaN NaN], 't', NaN); return; end
        F = analysePlane(S.img, S.a, S.b);
        F.t = S.t;
    end

    function [S, ok] = scanRetry(cc, win, np)
        ok = false;
        for tr = 0:o.scanRetries
            S = rawScan(cc, win, np);
            if all(isfinite(S.img(:))) && all(S.img(:) > 0), ok = true; return; end
            fprintf('      xy scan at z %.3f had %d zero points: taken again\n', cc(3), nnz(~(S.img > 0)));
        end
    end

    function S = rawScan(cc, win, np)
        oo = struct('window', [win win], 'points', [np np], 'pixelTime', o.pixelTime, 'fastScan', o.fastScan, ...
            'autoSave', []);
        hw = win / 2;
        try
            if ~isempty(o.scanFcn)
                S = o.scanFcn('xy', cc, oo);
            else
                S = labScan(cc, oo);
            end
            S.img = double(S.img(:, :, 1));
        catch e
            fprintf('      scan failed: %s\n', e.message);
            S = struct('img', zeros(np, np), 'a', cc(1) + linspace(-hw, hw, np), 'b', cc(2) + linspace(-hw, hw, np));
        end
        S.a = double(S.a(:)'); S.b = double(S.b(:)'); S.c = cc; S.t = toc(t00);
    end

    function S = labScan(cc, oo)
        sp = StageScanParams();
        hw = oo.window / 2;
        sp.from = [cc(1) - hw(1), cc(2) - hw(2), cc(3)];
        sp.to = [cc(1) + hw(1), cc(2) + hw(2), cc(3)];
        sp.numPoints = [oo.points(1) oo.points(2) 1];
        sp.isFixed = [false false true];
        sp.fixedPos = cc;
        sp.pixelTime = oo.pixelTime;
        sp.continuous = false;
        sp.fastScan = oo.fastScan;
        sp.autoSave = oo.autoSave;
        sp.isMWContrastScan = false;
        if ~isequal(scanner.mStageName, stageName), scanner.switchTo(stageName); end
        scanner.startScan(sp);
        img = scanner.mScan;
        a = sp.getFirstScanAxisVector(); b = sp.getSecondScanAxisVector();
        if isempty(img) || ~isnumeric(img) || ~isequal(size(img(:, :, 1)), [numel(b) numel(a)])
            img = zeros(numel(b), numel(a));
        end
        S = struct('img', double(img(:, :, 1)), 'a', a, 'b', b);
    end

    function tf = halted()
        tf = ~isempty(V) && (~isvalid(V.fig) || V.stop);
    end

    function R = finishRun(why)
        if ~exist('planes', 'var'), planes = struct([]); end
        if ~exist('drift', 'var'), drift = [NaN NaN]; end
        if ~exist('focus2t', 'var'), focus2t = NaN; end
        if halted() && isempty(why), why = 'stopped by STOP'; end
        R = struct('options', o, 'mode', upper(o.mode), 'focus', F1, 'focus2t', focus2t, 'planes', planes, 'drift', drift, ...
            'runDir', runDir, 'why', why);
        R.options.scanFcn = [];
        [R.verdict, lines, R.fit] = judge(R, T, o);
        txt = [{sprintf('==== defocusCheck, protocol %s%s  %s ====', upper(o.mode), ...
            ifelse(isempty(o.label), '', [' (' o.label ')']), datestr(now, 'yyyy-mm-dd HH:MM:SS'))}, ...
            {sprintf('focus z %.3f um, the bead''s middle x %.3f y %.3f um; drift over the run %s um', o.z, ...
            F1.cw(1), F1.cw(2), mat2str(round(drift * 1000) / 1000))}, planeLines(planes), lines];
        if ~isempty(why), txt{end + 1} = ['stopped: ' why]; end
        fprintf('\n%s\n', strjoin(txt, newline));
        fprintf('<strong>%s</strong>\n', R.verdict);
        if ~isempty(runDir)
            fid = fopen(fullfile(runDir, 'summary.txt'), 'w'); fprintf(fid, '%s\n', txt{:}, R.verdict); fclose(fid);
            writePlanes(fullfile(runDir, 'planes.csv'), planes);
            save(fullfile(runDir, 'result.mat'), 'R');
            try
                f = summaryFigure(R, T, o);
                print(f, fullfile(runDir, 'defocus.png'), '-dpng', '-r110');
                if ~o.live, close(f); end
            catch e
                fprintf('  (figure not saved: %s)\n', e.message);
            end
            fprintf('saved in %s\n', runDir);
        end
    end

    % ================= the live window =================
    function W = makeView()
        W = struct('stop', false);
        W.fig = figure('Name', 'defocus check (no mirror moves)', 'NumberTitle', 'off', 'Color', 'w', ...
            'Units', 'normalized', 'Position', [0.15 0.15 0.5 0.65], 'CloseRequestFcn', @onClose);
        W.ax = axes(W.fig, 'Position', [0.1 0.14 0.8 0.78]);
        uicontrol(W.fig, 'Style', 'pushbutton', 'Units', 'normalized', 'Position', [0.01 0.01 0.2 0.06], ...
            'String', 'STOP', 'FontWeight', 'bold', 'BackgroundColor', [1 0.75 0.75], 'Callback', @(~, ~) onStop());
        drawnow;
    end

    function onStop()
        if ~isempty(V), V.stop = true; end
    end

    function onClose(src, ~)
        if ~isempty(V), V.stop = true; end
        delete(src);
    end

    function showPlane(S, Pl, dz)
        if isempty(V) || ~isvalid(V.fig), return; end
        ax = V.ax; cla(ax);
        imagesc(ax, S.a, S.b, S.img); axis(ax, 'image'); set(ax, 'YDir', 'normal'); colormap(ax, hot);
        hold(ax, 'on');
        if ~Pl.lost
            plot(ax, Pl.cg(1), Pl.cg(2), 'c+', 'MarkerSize', 14, 'LineWidth', 1.5);
            plot(ax, Pl.cw(1), Pl.cw(2), 'go', 'MarkerSize', 9, 'LineWidth', 1.5);
            if isfinite(Pl.rEq) && dz ~= 0
                th = linspace(0, 2 * pi, 100);
                plot(ax, Pl.cg(1) + Pl.rEq * cos(th), Pl.cg(2) + Pl.rEq * sin(th), 'c:');
            end
        end
        hold(ax, 'off');
        xlabel(ax, 'x [\mum]'); ylabel(ax, 'y [\mum]');
        if dz == 0
            title(ax, 'focus: the bead''s middle (green o)');
        else
            title(ax, sprintf('dz %+.2f um: disk middle (cyan +), light''s centre (green o); offset %+.2f x %+.2f y', ...
                dz, Pl.D));
        end
        drawnow;
    end
end

% =====================================================================
function P = analysePlane(img, a, b)
% the disk in one xy plane
P = struct('lost', true, 'cw', [NaN NaN], 'cg', [NaN NaN], 'rEq', NaN, 'round', NaN, 'sides', NaN(1, 4), ...
    'D', [NaN NaN], 'total', NaN, 'peak', NaN, 'noise', NaN, 'touchesEdge', false);
bvals = [reshape(img([1 2 end-1 end], :), [], 1); reshape(img(3:end-2, [1 2 end-1 end]), [], 1)];
bg = median(bvals);
noise = 1.4826 * median(abs(bvals - bg));
if noise <= 0, noise = max(1, std(bvals)); end
Sm = median3(img) - bg;
pk = max(Sm(:));
P.noise = noise; P.peak = pk;
if ~(pk > 6 * noise), return; end
mask = Sm > max(0.15 * pk, 3 * noise);
if nnz(mask) < 3, return; end
[Xg, Yg] = meshgrid(a, b);
W = max(img - bg, 0) .* mask;
if sum(W(:)) <= 0, return; end
P.lost = false;
P.total = sum(W(:));
P.cw = [sum(Xg(:) .* W(:)), sum(Yg(:) .* W(:))] / sum(W(:));
xm = Xg(mask); ym = Yg(mask);
P.cg = [mean(xm) mean(ym)];
dA = abs(mean(diff(a))) * abs(mean(diff(b)));
P.rEq = sqrt(nnz(mask) * dA / pi);
C = cov([xm - P.cg(1), ym - P.cg(2)]);
ev = sort(eig(C));
P.round = sqrt(max(ev(1), 0) / max(ev(2), eps));
P.D = (P.cw - P.cg) / P.rEq;
ang = atan2(Yg - P.cg(2), Xg - P.cg(1));
sec = mod(round(ang / (pi / 2)), 4);              % 0 = E (+x), 1 = N (+y), 2 = W, 3 = S
s4 = zeros(1, 4);
for k = 0:3, s4(k + 1) = sum(W(sec == k)); end
P.sides = s4 / mean(s4);
P.touchesEdge = any(mask(1, :)) || any(mask(end, :)) || any(mask(:, 1)) || any(mask(:, end));
end

function [verdict, lines, fit] = judge(R, T, o)
% the verdict and the summary lines
pl = R.planes;
fit = struct('lean', [NaN NaN], 'curv', [NaN NaN], 'offset', [NaN NaN], 'offsetSpread', [NaN NaN]);
lines = {};
if isempty(pl) || all([pl.lost])
    verdict = 'NO ANSWER: no out-of-focus light in any plane (try smaller dz, longer pixelTime, or a brighter bead)';
    return
end
ok = ~[pl.lost];
P = pl(ok);
dz = [P.dz];
cwRel = reshape([P.cw], 2, []).' - R.focus.cw;      % the light's centre against the focus
% drift: linear in time between the two focus scans
if all(isfinite(R.drift)) && isfinite(R.focus.t) && isfinite(R.focus2t)
    frac = ([P.t] - R.focus.t) / max(R.focus2t - R.focus.t, eps);
    cwRel = cwRel - frac(:) * R.drift;
end
% the cone's apex is the focus: an even, centred beam lights a disk centred
% on it. The light's centre sits (beam offset) x (disk radius) from it, on
% the other side below the focus (the picture is upside down there) - so
% the beam's offset = (light's centre - focus) / (dz tan(theta)).
beamOff = cwRel ./ (dz(:) * T);
fit.offset = mean(beamOff, 1);
fit.offsetSpread = std(beamOff, 0, 1);
if numel(dz) >= 2 && max(dz) > min(dz)
    for k = 1:2
        p1 = polyfit(dz(:), cwRel(:, k), 1); fit.lean(k) = p1(1);
        if numel(dz) >= 4, p2 = polyfit(dz(:), cwRel(:, k), 2); fit.curv(k) = p2(1); end
    end
end
off = norm(fit.offset);
lines{end + 1} = sprintf(['the beam''s offset in the pupil: %+.2f x, %+.2f y of the aperture''s radius (|%.2f|; ' ...
    'from the light''s centre against the focus, NA %.2f), spread between planes %.2f / %.2f'], fit.offset, off, o.na, ...
    fit.offsetSpread);
lines{end + 1} = sprintf(['the light''s centre against z (after drift): lean %+.3f x, %+.3f y um per um z ' ...
    '(compare: the xz / yz tilt scans)'], fit.lean);
if all(isfinite(fit.curv))
    lines{end + 1} = sprintf('curvature of the centre against z: %+.3f x, %+.3f y um per um^2 (0 = straight; else coma / clipping)', ...
        fit.curv);
end
% above / below: an off-centre beam moves the light to OPPOSITE sides
up = dz > 0; dn = dz < 0;
swap = NaN;
if any(up) && any(dn)
    Su = mean(cwRel(up, :), 1); Sd = mean(cwRel(dn, :), 1);
    lim = 0.05 * mean(abs(dz)) * T;                  % 5% of the disk radius
    if norm(Su) > lim && norm(Sd) > lim
        swap = dot(Su, Sd) / (norm(Su) * norm(Sd));
        lines{end + 1} = sprintf('the light''s centre above the focus %s, below %s: %s', dirWord(Su), dirWord(Sd), ...
            ifelse(swap < -0.5, 'opposite sides (as an off-centre beam does)', ...
            ifelse(swap > 0.5, 'the SAME side above and below - not a pupil offset (detection / pinhole, or the scan)', ...
            'at an angle to each other')));
    end
    ru = mean([P(up).rEq]); rd = mean([P(dn).rEq]);
    lines{end + 1} = sprintf('disk radius above %.2f, below %.2f um (ratio %.2f; expected %.2f from NA %.2f)%s', ru, rd, ...
        ru / rd, mean([P.rExpected]), o.na, ifelse(ru / rd > 1.18 || ru / rd < 0.85, ...
        ' - the sizes differ: spherical aberration (immersion / coverslip), not the mirrors', ''));
end
rnd = min([P.round]);
sd = reshape([P.sides], 4, []).';
dark = min(sd, [], 1);
sideNames = {'+x (E)', '+y (N)', '-x (W)', '-y (S)'};
[dMin, iD] = min(dark);
if any([P.touchesEdge])
    lines{end + 1} = 'NOTE: the disk reaches the window''s edge in some plane: the numbers there are cut (raise na, or smaller dz)';
end
% verdict
if swap > 0.5
    Sm = (Su + Sd) / 2;
    verdict = sprintf(['LOPSIDED the SAME way above and below (%.2f um toward %s), not like a beam offset - ' ...
        'check the detection / pinhole with the other laser on the same bead'], norm(Sm), dirWord(Sm));
elseif off <= 0.10 && rnd >= 0.85 && dMin >= 0.6
    verdict = sprintf(['CENTRED: the beam is within %.0f%% of the aperture''s radius of the middle; disks round (%.2f) ' ...
        'and evenly lit'], 100 * max(off, 0.01), rnd);
elseif off > 0.10
    verdict = sprintf(['OFF-CENTRE: the beam sits %.0f%% of the aperture''s radius toward %s of the pupil''s middle ' ...
        '(as seen above the focus, stage coordinates; lean %+.3f x, %+.3f y)'], 100 * off, dirWord(fit.offset), fit.lean);
elseif rnd < 0.85
    verdict = sprintf('NOT ROUND (%.2f): elongated disks - astigmatism or a clipped edge', rnd);
else
    verdict = sprintf('ONE SIDE DARK: the %s side down to %.2f of the mean - clipped there?', sideNames{iD}, dMin);
end
end

function s = dirWord(v)
if norm(v) == 0 || any(~isfinite(v)), s = 'nowhere'; return; end
ang = atan2d(v(2), v(1));
s = sprintf('%+.0f deg (%s)', ang, ifelse(abs(v(1)) >= abs(v(2)), ifelse(v(1) > 0, '+x', '-x'), ifelse(v(2) > 0, '+y', '-y')));
end

function L = planeLines(pl)
L = {};
for k = 1:numel(pl)
    P = pl(k);
    if P.lost
        L{end + 1} = sprintf('  dz %+.2f: no light above the noise', P.dz); %#ok<AGROW>
    else
        L{end + 1} = sprintf(['  dz %+.2f: radius %.2f (expected %.2f), round %.2f, sides E %.2f N %.2f W %.2f S %.2f, ' ...
            'offset in this picture %+.2f x %+.2f y, light %.3g'], P.dz, P.rEq, P.rExpected, P.round, P.sides, P.D, P.total); %#ok<AGROW>
    end
end
end

function writePlanes(fn, pl)
fid = fopen(fn, 'w');
fprintf(fid, 'dz_um,t_s,window_um,points,lost,cw_x,cw_y,cg_x,cg_y,rEq_um,rExpected_um,round,E,N,W,S,offset_x,offset_y,total,peak,noise\n');
for k = 1:numel(pl)
    P = pl(k);
    fprintf(fid, '%.3f,%.1f,%.2f,%d,%d,%.4f,%.4f,%.4f,%.4f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.4f,%.4f,%.4g,%.4g,%.4g\n', ...
        P.dz, P.t, P.window, P.points, P.lost, P.cw, P.cg, P.rEq, P.rExpected, P.round, P.sides, P.D, P.total, P.peak, P.noise);
end
fclose(fid);
end

function f = summaryFigure(R, T, o)
pl = R.planes;
f = figure('Name', 'defocus check: summary', 'NumberTitle', 'off', 'Color', 'w', 'Visible', ifelse(o.live, 'on', 'off'), ...
    'Units', 'pixels', 'Position', [80 80 1300 760]);
ok = ~[pl.lost];
dz = [pl.dz];
D = reshape([pl.D], 2, []).';
if isempty(D), D = zeros(0, 2); end
sub = @(k) subplot(2, 3, k, 'Parent', f);
ax = sub(1);
cw0 = reshape([pl.cw], 2, []).';
if isempty(cw0), cw0 = zeros(0, 2); end
bo = (cw0 - R.focus.cw) ./ (dz(:) * T);
plot(ax, dz(ok), bo(ok, 1), 'o-', dz(ok), bo(ok, 2), 's-', 'LineWidth', 1.5);
yline(ax, 0, ':'); yline(ax, 0.1, 'g--'); yline(ax, -0.1, 'g--');
legend(ax, {'x', 'y'}, 'Location', 'best'); xlabel(ax, 'dz [\mum]'); ylabel(ax, 'beam offset [aperture radius]');
title(ax, 'the beam''s offset in the pupil (0 = centred)');
ax = sub(2);
cw = reshape([pl.cw], 2, []).';
if ~isempty(cw)
    plot(ax, dz(ok), cw(ok, 1) - R.focus.cw(1), 'o-', dz(ok), cw(ok, 2) - R.focus.cw(2), 's-', 'LineWidth', 1.5);
end
legend(ax, {'x', 'y'}, 'Location', 'best'); xlabel(ax, 'dz [\mum]'); ylabel(ax, 'light''s centre - focus [\mum]');
title(ax, sprintf('slope = lean: %+.3f x, %+.3f y', R.fit.lean));
ax = sub(3);
plot(ax, dz(ok), [pl(ok).rEq], 'o-', 'LineWidth', 1.5); hold(ax, 'on');
plot(ax, dz, abs(dz) * T, 'k:'); hold(ax, 'off');
legend(ax, {'measured', sprintf('NA %.2f', o.na)}, 'Location', 'best');
xlabel(ax, 'dz [\mum]'); ylabel(ax, 'disk radius [\mum]'); title(ax, 'size above vs below');
% the pictures: up to 3
if strcmpi(R.mode, 'A') || numel(pl) <= 3
    show = 1:numel(pl);
else
    [~, i1] = min(dz); [~, i3] = max(dz); [~, i2] = min(abs(dz - 1));
    show = unique([i1 i2 i3], 'stable');
end
for k = 1:min(3, numel(show))
    ax = sub(3 + k);
    P = pl(show(k));
    th = linspace(0, 2 * pi, 100);
    imagesc(ax, P.a, P.b, P.img); set(ax, 'YDir', 'normal'); axis(ax, 'image'); colormap(ax, hot);
    hold(ax, 'on');
    plot(ax, R.focus.cw(1), R.focus.cw(2), 'wx', 'MarkerSize', 12, 'LineWidth', 1.5);
    if ~P.lost
        plot(ax, P.cg(1) + P.rEq * cos(th), P.cg(2) + P.rEq * sin(th), 'c:', P.cw(1), P.cw(2), 'go', ...
            'LineWidth', 1.5, 'MarkerSize', 10);
    end
    hold(ax, 'off');
    title(ax, sprintf('dz %+.2f: light''s centre (green o) vs focus (white x)', P.dz));
    xlabel(ax, 'x [\mum]'); ylabel(ax, 'y [\mum]');
end
sgtitle(f, R.verdict, 'FontSize', 11, 'FontWeight', 'bold', 'Interpreter', 'none');
end

function M = median3(img)
Pd = img([1 1:end end], [1 1:end end]);
[nr, nc] = size(img);
St = zeros(nr, nc, 9); k = 0;
for di = 0:2
    for dj = 0:2
        k = k + 1; St(:, :, k) = Pd(1 + di:nr + di, 1 + dj:nc + dj);
    end
end
M = median(St, 3);
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end

function o = defaults(opts)
o = struct('centre', [], 'z', [], 'mode', 'A', 'dz', 1, 'zRange', [-2 2], 'zStep', 0.5, 'na', 1.4, 'nImm', 1.518, ...
    'pixel', 0.2, 'maxPoints', 61, 'focusWindow', 2.5, 'focusPoints', 25, 'pixelTime', 0.005, 'fastScan', false, ...
    'scanRetries', 2, 'label', '', 'live', true, 'outDir', 'C:\lab\piezoMirrorCalibration', 'stageName', '', 'scanFcn', []);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('defocusCheck:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
if ~any(strcmpi(o.mode, {'A', 'B'})), error('defocusCheck:opts', 'mode: ''A'' (two planes) or ''B'' (a stack).'); end
end
