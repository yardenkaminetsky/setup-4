function B = sweepFit2D(rec, opts)
% sweepFit2D - analysis B of a sweep (sweepAxis): uses the whole picture
% around the spot, not only its brightness. Every frame's cut-out is split
% into radial zones around the core (core, ring 1, ring 2, ... - found
% from the radial profile of the brightest, most even frames; "core" and
% "halo" when there are no rings) and each zone is described by
%   I(r, phi) = P(r) [1 + a1 cos(phi - alpha) + a2 cos 2(phi - beta)]
% i.e. its light P, its lopsidedness a1 (more light on one side: the fan of
% fringes of a beam clipped off-centre) and its elongation a2, measured in
% the sweep's own directions (along / across the line the spot moves on).
%
% The middle is the position about which the whole sequence is mirror-
% symmetric: the frame at middle + t must look like the frame at middle - t
% mirrored across the sweep (zone light, sideways lopsidedness and the
% cos 2 elongation are the same on both sides; the along-the-sweep
% lopsidedness and the sin 2 elongation change sign). Found by least
% squares over all frames that have a mirror partner, each feature
% weighted by its frame-to-frame noise. So each ring has to be symmetric
% about the middle, not only the core.
%
%   B = sweepFit2D(rec)
%   B = sweepFit2D(rec, struct('byDir', false))
%
% rec: the recording from sweepAxis (s, ok, sat, b, cx, cy, orgX, orgY,
% crop, scale, u, dir, ringEven).
% Options: byDir true (also from the + / - direction frames alone),
% maxZones 4, minOverlap 0.35 (the mirror pairs must cover at least this
% share of the half range), zoneMiddles true (each zone's own middle),
% sysFloor 0.01 (systematic error added to every feature's noise, as a
% share of the zone's light: pixel-grid effects below it do not count).
% B has no middle unless the sweep clearly reached both sides of it (some
% lopsidedness changes sign across it, or some light is higher - or lower
% - in the middle than on both sides).
%
% B: middle, sigma, middlePlus / middleMinus, zones (rows [r0 r1], analysis
% pixels from the core centre), zoneNames, zoneMiddles, lopsidedAtMiddle /
% elongatedAtMiddle (per zone, frames near the middle: 0 = symmetric),
% features (per frame), featNames, parity (+1 even, -1 odd), noise, cost
% (rows [middle candidate, mean chi2 per pair]), chi2 (at the middle),
% profile (reference radial profile [r, intensity]), ok, msg.

if nargin < 2 || isempty(opts), opts = struct(); end
o = struct('byDir', true, 'maxZones', 4, 'minOverlap', 0.35, 'zoneMiddles', true, 'sysFloor', 0.01);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('sweepFit2D:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
B = struct('middle', NaN, 'sigma', NaN, 'middlePlus', NaN, 'middleMinus', NaN, 'zones', zeros(0, 2), ...
    'zoneNames', {{}}, 'zoneMiddles', zeros(1, 0), 'lopsidedAtMiddle', zeros(1, 0), 'elongatedAtMiddle', zeros(1, 0), ...
    'features', [], 'featNames', {{}}, 'parity', [], 'noise', [], 'cost', zeros(0, 2), 'chi2', NaN, ...
    'profile', zeros(0, 2), 'ok', false, 'msg', '');
hasCrop = ~cellfun(@isempty, rec.crop(:));
use = rec.ok(:) & ~rec.sat(:) & isfinite(rec.s(:)) & hasCrop;
if nnz(use) < 20, B.msg = 'too few usable frames'; return; end
idx = find(use);
sc = rec.scale;
u = rec.u(:)';
theta = atan2(u(2), u(1));
s = rec.s(idx);
n = numel(idx);

% ---------------- per frame: background-subtracted cut-out, core centre ----------------
[H, W] = size(rec.crop{idx(1)});
[XX, YY] = meshgrid(1:W, 1:H);
border = false(H, W); border([1:3, end-2:end], :) = true; border(:, [1:3, end-2:end]) = true;
ims = cell(n, 1); cen = zeros(n, 2); noisePix = zeros(n, 1);
for k = 1:n
    i = idx(k);
    im = double(rec.crop{i});
    bv = im(border);
    bgv = median(bv);
    noisePix(k) = 1.4826 * median(abs(bv - bgv));
    ims{k} = im - bgv;
    cen(k, :) = ([rec.cx(i) rec.cy(i)] + (sc - 1) / 2) / sc - [rec.orgX(i) rec.orgY(i)] + 1;
end
% zones must lie inside every cut-out
rIn = min([cen(:, 1) - 1; cen(:, 2) - 1; W - cen(:, 1); H - cen(:, 2)]) - 1;

% ---------------- zones, from the brightest and most even frames ----------------
b = rec.b(idx);
re = rec.ringEven(idx); re(~isfinite(re)) = 1;
cand = find(b >= 0.9 * max(b));
[~, ord] = sort(re(cand), 'descend');
ref = cand(ord(1:min(15, numel(ord))));
nb = ceil(rIn / 0.5) + 1;
prof = zeros(nb, 1); cnt = zeros(nb, 1);
for k = ref'
    R = hypot(XX - cen(k, 1), YY - cen(k, 2));
    rb = floor(R(:) / 0.5) + 1;
    in = rb <= nb;
    prof = prof + accumarray(rb(in), ims{k}(in), [nb 1]);
    cnt = cnt + accumarray(rb(in), 1, [nb 1]);
end
prof = prof ./ max(cnt, 1);
nPixPerBin = cnt / numel(ref);
rbc = ((1:nb)' - 0.5) * 0.5;
B.profile = [rbc prof];
[zones, names] = findZones(prof, nPixPerBin, median(noisePix), rbc, rIn, o.maxZones);
if isempty(zones), B.msg = 'no light around the core to split into zones'; return; end
B.zones = zones;
B.zoneNames = names;
Z = size(zones, 1);

% ---------------- features: light, lopsidedness, elongation per zone ----------------
P = zeros(n, Z); D1 = zeros(n, Z); D2 = zeros(n, Z);
for k = 1:n
    X = XX - cen(k, 1); Y = YY - cen(k, 2);
    R = hypot(X, Y);
    E1 = (X + 1i * Y) ./ max(R, eps);              % exp(i phi)
    E2 = E1 .^ 2;
    im = ims{k};
    for z = 1:Z
        msk = R >= zones(z, 1) & R < zones(z, 2);
        v = im(msk);
        P(k, z) = sum(v);
        D1(k, z) = sum(v .* E1(msk));
        D2(k, z) = sum(v .* E2(msk));
    end
end
bright = b >= 0.5 * max(b);
Pbar = max(median(P(bright, :), 1), eps);
D1r = D1 .* exp(-1i * theta) ./ Pbar;              % in the sweep's directions: real = along, imag = across
D2r = D2 .* exp(-2i * theta) ./ Pbar;
F = zeros(n, 5 * Z); featNames = cell(1, 5 * Z); par = zeros(1, 5 * Z);
for z = 1:Z
    c = 5 * (z - 1);
    F(:, c + (1:5)) = [P(:, z) ./ Pbar(z), real(D1r(:, z)), imag(D1r(:, z)), real(D2r(:, z)), imag(D2r(:, z))];
    featNames(c + (1:5)) = strcat(names{z}, {' light', ' lopsided along', ' lopsided across', ...
        ' elongated (cos 2)', ' elongated (sin 2)'});
    par(c + (1:5)) = [1 -1 1 1 -1];
end
% noise of each feature: frame-to-frame scatter within a pass (time order)
pass = rec.pass(idx);
dd = zeros(0, size(F, 2));
for p = unique(pass)'
    ip = find(pass == p);
    if numel(ip) > 2, dd = [dd; diff(F(ip, :), 1, 1)]; end %#ok<AGROW>
end
sigF = 1.4826 * median(abs(dd), 1) / sqrt(2);
sigF = max(sigF, 1e-6);
B.features = F; B.featNames = featNames; B.parity = par; B.noise = sigF;

% ---------------- the mirror-symmetry fit ----------------
% Each feature counts with its noise plus a systematic floor (sysFloor, a
% share of the zone's light): tiny effects of the pixel grid on a feature
% that hardly changes must not outweigh the real changes of the others.
fl = o.sysFloor;
[B.middle, B.sigma, B.cost, B.chi2] = fold(s, F, par, sigF, fl, o.minOverlap);
if ~isfinite(B.middle)
    B.msg = 'not enough mirror pairs (both edges needed)';
else
    B.ok = true;
end
if o.zoneMiddles
    B.zoneMiddles = NaN(1, Z);
    for z = 1:Z
        cz = 5 * (z - 1) + (1:5);
        B.zoneMiddles(z) = fold(s, F(:, cz), par(cz), sigF(cz), fl, o.minOverlap);
    end
end
if o.byDir
    d = rec.dir(idx);
    for sg = [1 -1]
        sel = d == sg;
        if nnz(sel) < 20, continue; end
        m = fold(s(sel), F(sel, :), par, sigF, fl, o.minOverlap);
        if sg > 0, B.middlePlus = m; else, B.middleMinus = m; end
    end
    if isfinite(B.middlePlus) && isfinite(B.middleMinus)
        B.sigma = max(B.sigma, abs(B.middlePlus - B.middleMinus) / 2);
    end
end
% how symmetric each zone is near the middle (0 = perfectly)
B.lopsidedAtMiddle = NaN(1, Z); B.elongatedAtMiddle = NaN(1, Z);
if isfinite(B.middle)
    near = abs(s - B.middle) <= max(1, 2 * median(abs(diff(sort(s)))));
    if nnz(near) < 3, [~, ii] = sort(abs(s - B.middle)); near = false(size(s)); near(ii(1:min(5, end))) = true; end
    B.lopsidedAtMiddle = mean(abs(D1(near, :)) ./ max(abs(P(near, :)), eps), 1);
    B.elongatedAtMiddle = mean(abs(D2(near, :)) ./ max(abs(P(near, :)), eps), 1);
end
end

% =====================================================================
function [m, sig, costCurve, chi2] = fold(s, F, par, sigN, floor_, minOverlap)
% The position m about which F(m + t) = par .* F(m - t), by least squares.
% sigN: each feature's frame-to-frame noise; floor_: systematic floor
% added to it (both in the features' own units: shares of zone light).
m = NaN; sig = NaN; costCurve = zeros(0, 2); chi2 = NaN;
sigF = sqrt(sigN.^2 + floor_^2);
s = s(:);
sMin = min(s); sMax = max(s); L = sMax - sMin;
if L <= 0 || numel(s) < 10, return; end
ss = sort(s);
h = max(4 * median(diff(ss)), L / 400);
edges = (sMin - h / 2):h:(sMax + h);
centres = edges(1:end-1)' + h / 2;
bin = discretize(s, edges);
K = size(F, 2);
means = NaN(numel(centres), K);
for k = 1:K
    sm = accumarray(bin, F(:, k), [numel(centres) 1], @mean, NaN);
    means(:, k) = sm;
end
okc = all(isfinite(means), 2);
if nnz(okc) < 4, return; end
cC = centres(okc); mC = means(okc, :);
Tmin = minOverlap * L / 2;
grid = (sMin + Tmin):(h / 2):(sMax - Tmin);
if isempty(grid), return; end
cost = NaN(numel(grid), 1);
for g = 1:numel(grid)
    T = min(grid(g) - sMin, sMax - grid(g));
    cost(g) = chiAt(grid(g), T, false);
end
costCurve = [grid(:) cost];
[~, ig] = min(cost);
if ~isfinite(cost(ig)), return; end
m = grid(ig);
if ig > 1 && ig < numel(grid)                       % parabola through the three lowest grid points
    y1 = cost(ig - 1); y2 = cost(ig); y3 = cost(ig + 1);
    den = y1 - 2 * y2 + y3;
    if den > 0, m = m + 0.5 * (h / 2) * (y1 - y3) / den; end
end
chi2 = chiAt(m, min(m - sMin, sMax - m), false);
if ~bothSides(min(m - sMin, sMax - m))                % data on one side of the middle only
    m = NaN; return
end
% uncertainty from the curvature of the summed chi2 (fixed range), doubled
% for the frames counted twice, widened when the fit is worse than noise
T = 0.95 * min(m - sMin, sMax - m);
dl = h;
S0 = chiAt(m, T, true); Sp = chiAt(m + dl, T, true); Sm = chiAt(m - dl, T, true);
curv = (Sp - 2 * S0 + Sm) / dl^2;
if curv > 0, sig = sqrt(2 / curv) * sqrt(2) * sqrt(max(1, chi2)); end

    function tf = bothSides(T)
        % Did the sweep reach both sides of m? Some lopsidedness (odd
        % feature) must have opposite signs on the two sides, or some light
        % (even feature) must be higher (or lower) in the middle than on
        % both sides - each clearly above the noise.
        lo = s >= m - T & s < m - T / 2;
        hi = s > m + T / 2 & s <= m + T;
        md = abs(s - m) <= T / 4;
        if nnz(md) < 3                                 % e.g. saturated (left out) there: the nearest frames
            [~, ii] = sort(abs(s - m));
            md = false(size(s)); md(ii(1:min(5, end))) = true;
        end
        nn = min([nnz(lo) nnz(hi) nnz(md)]);
        if nn < 3, tf = false; return; end
        a = mean(F(lo, :), 1); b2 = mean(F(hi, :), 1); c = mean(F(md, :), 1);
        need = 4 * sigN / sqrt(nn) + 2 * floor_;          % clearly above the noise and the pixel-grid effects
        odd = par < 0 & sign(a) ~= sign(b2) & abs(a) > need & abs(b2) > need;
        even = par > 0 & (c - a) .* (c - b2) > 0 & min(abs(c - a), abs(c - b2)) > need;
        tf = any(odd | even);
    end

    function c = chiAt(mm, T, total)
        sel = abs(s - mm) <= T;
        if nnz(sel) < 5, c = NaN; return; end
        mir = interp1(cC, mC, 2 * mm - s(sel), 'linear', NaN);
        r = (F(sel, :) - par .* mir) ./ sigF;
        v = r(isfinite(r));
        if numel(v) < 5, c = NaN; return; end
        if total, c = sum(v.^2); else, c = mean(v.^2); end
    end
end

function [zones, names] = findZones(prof, nPix, noisePix, rb, rIn, maxZones)
% Zone borders at the dark gaps of the radial profile: a dip followed by a
% rise well above the noise. No rings: core (to 1.5 x its 1/e^2 radius) and halo.
zones = zeros(0, 2); names = {};
N = numel(prof);
if N < 6, return; end
k = 5;
ps = movmean(prof, k);
sig = noisePix ./ sqrt(max(nPix, 1)) / sqrt(k);
[pk, ip] = max(ps(rb <= rIn));
if pk <= 3 * sig(ip), return; end
lastSig = find(ps > 3 * sig & rb <= rIn, 1, 'last');
rOut = min(rb(lastSig) + 1, rIn);
bounds = [];
i = ip;
while numel(bounds) < maxZones - 1
    j = i;
    while j < N && ps(j + 1) <= ps(j), j = j + 1; end
    if j >= N || rb(j) >= rOut, break; end
    kx = j;
    while kx < N && ps(kx + 1) >= ps(kx), kx = kx + 1; end
    if rb(kx) > rOut, break; end
    if ps(kx) - ps(j) > 4 * (sig(j) + sig(kx)) && ps(kx) > 3 * sig(kx)
        bounds(end + 1) = rb(j); %#ok<AGROW>
    end
    i = kx;
end
if isempty(bounds)
    i2 = find(ps < 0.135 * pk & rb > rb(ip), 1);
    if isempty(i2), rc = rOut / 2; else, rc = 1.5 * rb(i2); end
    if rOut > rc + 2
        zones = [0 rc; rc rOut]; names = {'core', 'halo'};
    else
        zones = [0 rOut]; names = {'core'};
    end
    return
end
e = [0 bounds rOut];
zones = [e(1:end-1)' e(2:end)'];
if zones(end, 2) - zones(end, 1) < 2, zones(end, :) = []; end
names = [{'core'}, arrayfun(@(z) sprintf('ring %d', z), 1:size(zones, 1) - 1, 'UniformOutput', false)];
end
