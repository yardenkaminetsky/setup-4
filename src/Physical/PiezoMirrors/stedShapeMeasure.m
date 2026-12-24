function M = stedShapeMeasure(img, a, b)
%STEDSHAPEMEASURE  The shape of a gold bead in one yz / xz scan, the way the
% user reads it by eye (worked out with the user on 23 Dec 2026, from 65 hand
% scans): tilt of the column, lean (which side is darker next to the column,
% from the core up), split (two bright spots inside the core; reported only).
%
%   M = stedShapeMeasure(img, a, b)
%     img  rows = z (b), columns = the lateral axis (a: y for yz, x for xz)
%     a, b the axes (um)
%
% Brightness is never part of a result: only where things are.
%   M.ok         false if there is no bead (M.why says why)
%   M.tilt       um sideways per um of z, fitted through the brightest point
%                of every row (core + the whole tail, a detached tail too)
%   M.lean       (rows right deeper - rows left deeper) / rows with a dip (a side
%                with no dip = zero darkness, so a one-sided row votes for its dip),
%                -1..1; a row whose dips are within 10 kcps (the noise) is a tie; a tie = 0
%                (+ = the right side, larger a, is darker next to the column)
%   M.nR, M.nL   rows where the right / left dip is deeper
%   M.edgeTilt   um sideways per um of z of the MIDDLE between the bead's two
%                half-height edges, from the peak row up and down until the
%                row drops below 30% of the peak, never more than the bead's
%                height (0.65 um above, 0.85 um below the peak; the close-up tilt)
%   M.width      the bead's half-height width in the peak row (um)
%   M.length50   the bright core's length in z down to half the peak (um)
%   M.zSym       light within 1 um of the peak: (above - below) / total
%   M.topLevel   the scan's top row over the peak (0 dark .. 1 as bright)
%   M.curveL/R   how far each side's dip line bends from straight (um)
%   M.split      true = two bright spots inside the core
%   M.core       [a z] of the core;  M.peak = the raw peak (for the laser power)
%   M.zTop, M.zBottom   the core's distance to the top / bottom of the scan (um)
%   M.trace, M.keep, M.dipL, M.dipR, M.dipZ, M.band, M.gapRows, M.splitAt
%                for drawing (see stedShapeDraw in alignStedShape)
%
% See also alignStedShape.

a = double(a(:)'); b = double(b(:)'); A = double(img);
if size(A, 1) ~= numel(b) && size(A, 2) == numel(b), A = A'; end
if b(1) > b(end), b = fliplr(b); A = flipud(A); end
if a(1) > a(end), a = fliplr(a); A = fliplr(A); end
M = struct('ok', false, 'why', '', 'tilt', NaN, 'lean', NaN, 'nR', 0, 'nL', 0, 'curveL', NaN, 'curveR', NaN, ...
    'split', false, 'core', [NaN NaN], 'peak', max(A(:)), 'zTop', NaN, 'zBottom', NaN, 'nRows', 0, 'nDropped', 0, ...
    'trace', nan(size(b)), 'keep', false(size(b)), 'dipL', [], 'dipR', [], 'dipZ', [], 'band', false(size(b)), ...
    'gapRows', false(size(b)), 'splitAt', [], 'fit', [NaN NaN], 'a', a, 'b', b, ...
    'edgeTilt', NaN, 'width', NaN, 'edgeZ', [], 'edgeMid', [], 'length50', NaN, 'zSym', NaN, 'topLevel', NaN, 'nTie0', 0, 'bgLevel', NaN);
if numel(a) < 5 || numel(b) < 5 || ~any(A(:) > 0), M.why = 'empty scan'; return; end
dx = abs(a(2) - a(1)); dzr = abs(b(2) - b(1));
pos = A(A > 0);
bg = prctile(pos, 10); B = max(A - bg, 0);

% bands: rows flat and bright across the width (haze / scan artefacts, not the bead)
rowMed = median(A, 2)'; base = prctile(rowMed, 30);
flat = mean(A > 0.5 * max(A, [], 2), 2)' > 0.6;
step = [false, rowMed(2:end) > 2.5 * max(rowMed(1:end-1), base * 0.5 + 1)];
band = (rowMed > base + 0.25 * (prctile(A(:), 99) - base) & flat);
for i = find(step), if flat(i), band(i:end) = band(i:end) | (rowMed(i:end) > 0.6 * rowMed(i) & flat(i:end)); end, end
M.band = band;
Bb = B; Bb(band, :) = 0;
Bs = conv2(Bb, ones(3) / 9, 'same');
[cmax, im] = max(Bs(:)); [iz, il] = ind2sub(size(B), im); zc = b(iz);
dark = A(~band, :); dark = dark(dark > 0 & dark < prctile(dark(:), 50));
if isempty(dark), noise = 1; else, noise = 1.4826 * median(abs(dark - median(dark))); end
thr = 3 * max(noise, 1);
M.bgLevel = bg + thr;          % below this a pixel is background (no information)
if cmax < 2 * thr, M.why = 'no bead (nothing above the noise)'; return; end
M.core = [a(il) zc]; M.zTop = max(b) - zc; M.zBottom = zc - min(b);

% TILT: the brightest point on every row, traced from the core down and up;
% crosses dark gaps of up to 1 um (a detached tail is tail)
Ps = nan(size(b)); maxGap = round(1.0 / dzr);
for dirz = [-1 1]
    jprev = il; gap = 0;
    if dirz < 0, last = 1; else, last = numel(b); end
    for i = iz:dirz:last
        if band(i), break; end
        win = round((1.0 + 0.3 * gap) / dx);
        p = movmean(Bb(i, :), 3); lo = max(1, jprev - win); hi = min(numel(a), jprev + win);
        [m, j] = max(p(lo:hi)); j = j + lo - 1;
        if m < thr, gap = gap + 1; if gap > maxGap, break; end, continue; end
        gap = 0; Ps(i) = a(j); jprev = j;
    end
end
% dark gap rows (far dimmer than the column on both sides) get no point
prof = zeros(size(b));
for i = find(isfinite(Ps)), [~, j] = min(abs(a - Ps(i))); prof(i) = max(Bb(i, max(1, j - 1):min(end, j + 1))); end
gapRow = false(size(b));
for i = find(isfinite(Ps))
    up = max(prof(i + 1:end)); dn = max(prof(1:i - 1));
    if isempty(up) || isempty(dn), continue; end
    if prof(i) < 0.3 * min(up, dn) && min(up, dn) > thr * 2, gapRow(i) = true; end
end
Ps(gapRow) = NaN; M.gapRows = gapRow;
ok = isfinite(Ps); keep = ok;
if nnz(ok) < 4, M.why = 'too few rows of the column'; M.trace = Ps; return; end
for it = 1:5          % drop points that pull the fit (residual > 3 x robust spread, at least 0.25 um); never the core rows
    c = polyfit(b(keep), Ps(keep), 1); res = abs(Ps - polyval(c, b));
    lim = max(0.25, 3 * 1.4826 * median(res(keep)));
    nk = ok & (res <= lim | abs(b - zc) <= 1.0);
    if isequal(nk, keep), break; end
    keep = nk;
end
c = polyfit(b(keep), Ps(keep), 1);
M.tilt = c(1); M.fit = c; M.trace = Ps; M.keep = keep; M.nRows = nnz(keep); M.nDropped = nnz(ok & ~keep);

% LEAN: every row from the core up to the TOP of the picture (through bright
% bands too: they can show the dips); on each side the first dip outward from
% the column's bright edge (a side that only falls: its lowest point within
% 1.5 um); a dip far (> 0.5 um) from its neighbours' = no dip. Each row is one
% vote for the darker side; a near tie (< leanTie apart) is no vote.
leanTie = 10;                  % kcps: dips within the noise (10 kcps) of each other = a tie
rows = iz:numel(b);
DL = nan(size(rows)); DR = DL; sgn = zeros(size(rows)); VL = DL; VR = DL;
roomL = false(size(rows)); roomR = roomL;     % the scan reaches 1.2 um past the column on that side
w = round(1.5 / dx);
for q = 1:numel(rows)
    i = rows(q); p = A(i, :);                          % raw pixels (smoothing widens the column and hides 1-pixel dips)
    base = bg; if band(i), base = median(p); end      % in a band the row's own level is the floor
    bright = p > base + 0.5 * (max(p) - base); if ~any(bright), continue; end
    % the bright stretch AROUND THE COLUMN only (a separate bright patch beside it is not the column)
    if isfinite(Ps(i)), xc = Ps(i); else, xc = polyval(c, b(i)); end   % no trace here: the tilt line
    [~, j0] = min(abs(a - xc));
    if ~bright(j0), [~, k0] = min(abs(find(bright) - j0)); fb0 = find(bright); j0 = fb0(k0); end
    roomL(q) = a(j0) - a(1) >= 1.2; roomR(q) = a(end) - a(j0) >= 1.2;
    jL = j0; while jL > 1 && bright(jL - 1), jL = jL - 1; end
    jR = j0; while jR < numel(p) && bright(jR + 1), jR = jR + 1; end
    pv = A(i, :); pv(pv <= 0) = NaN;                    % dips on the RAW pixels (smoothing hides 1-pixel dips); exactly 0 is not a dip
    if band(i)
        % in a bright band the column does not stand out: the darkest point on
        % each side within 0.15..1.0 um of the column line
        rL = find(a >= xc - 1.0 & a <= xc - 0.15); rR = find(a >= xc + 0.15 & a <= xc + 1.0);
        jmL = []; jmR = []; mL = NaN; mR = NaN;
        if numel(rL) >= 2, [~, k] = min(pv(rL)); jmL = rL(k); end
        if numel(rR) >= 2, [~, k] = min(pv(rR)); jmR = rR(k); end
        jL = j0; jR = j0; p(j0) = max(p);                % the edge test below: against the row's top
    else
        [~, jmL] = firstDip(pv, jL, -1, w, leanTie); [~, jmR] = firstDip(pv, jR, +1, w, leanTie);
        % snap to the darkest RAW pixel within 1 of it (not into the bright stretch)
        r = A(i, :); r(r <= 0) = NaN;
        if ~isempty(jmL), c3 = max(1, jmL - 1):min(jL - 1, jmL + 1); [~, k] = min(r(c3)); jmL = c3(k); end
        if ~isempty(jmR), c3 = max(jR + 1, jmR - 1):min(numel(r), jmR + 1); [~, k] = min(r(c3)); jmR = c3(k); end
    end
    if ~isempty(jmL), mL = A(i, jmL); else, mL = NaN; end      % the dip's RAW value (what you see)
    if ~isempty(jmR), mR = A(i, jmR); else, mR = NaN; end
    % a dip must be clearly darker than the column edge next to it
    if ~isempty(jmL) && mL > base + 0.7 * (p(jL) - base), jmL = []; mL = NaN; end
    if ~isempty(jmR) && mR > base + 0.7 * (p(jR) - base), jmR = []; mR = NaN; end
    % a dip must rise again on its outer side inside the scan (user, 24 Dec):
    % the scan's edge, or a slope still falling into it, is not a dip
    if ~isempty(jmL) && ~any(A(i, 1:jmL - 1) > mL + leanTie), jmL = []; mL = NaN; end
    if ~isempty(jmR) && ~any(A(i, jmR + 1:end) > mR + leanTie), jmR = []; mR = NaN; end
    if ~isempty(jmL), DL(q) = a(jmL); VL(q) = mL; end
    if ~isempty(jmR), DR(q) = a(jmR); VR(q) = mR; end
    if isfinite(mL) && isfinite(mR)
        dl = max(mL - bg, 0); dr = max(mR - bg, 0);           % above the background (also in a band)
        if abs(mL - mR) > leanTie, sgn(q) = sign(dl - dr); end   % +1: right deeper
    end
end
DL = continuity(DL); DR = continuity(DR);
% a side with no dip counts as zero darkness (user, 24 Dec): a row with a dip
% on one side only votes for that side
sgn(~(isfinite(DL) & isfinite(DR))) = 0;
% ... but only when that side was SEEN (the scan reaches 1.2 um past the column):
% a side cut off by the scan's edge is unknown, not zero
sgn(isfinite(DR) & ~isfinite(DL) & roomL) = 1; sgn(isfinite(DL) & ~isfinite(DR) & roomR) = -1;
zr = b(rows);
M.dipL = DL; M.dipR = DR; M.dipZ = zr;
M.nR = nnz(sgn > 0); M.nL = nnz(sgn < 0);
anyDip = (isfinite(DL) & isfinite(DR)) | (isfinite(DR) & roomL) | (isfinite(DL) & roomR);
% both sides seen and no dip on either = 0 against 0 = a tie (user, 24 Dec);
% counted only within the bead's height above the core (0.65 um), not in the
% dark rows above it
tieRows = ~isfinite(DL) & ~isfinite(DR) & roomL & roomR & (zr - zc <= 0.65);   % (rows skipped as background have no room set)
anyDip = anyDip | tieRows; M.nTie0 = nnz(tieRows);
if any(anyDip)        % votes: (rows right darker - rows left darker) / rows with a dip; a tie = 0
    M.lean = (M.nR - M.nL) / nnz(anyDip);
end
M.curveL = bend(zr, DL); M.curveR = bend(zr, DR);

% SPLIT: two bright spots inside the core (column above 30 % of its peak),
% 0.4 um+ apart, the column between them below 85 % of the weaker one
pr = zeros(size(b));
for i = find(ok), [~, j] = min(abs(a - Ps(i))); pr(i) = max(Bb(i, max(1, j - 1):min(end, j + 1))); end
inCore = pr > 0.3 * max(pr);
if nnz(inCore) >= 3
    [pk, loc] = findpeaks(pr .* inCore, 'MinPeakDistance', max(1, round(0.4 / dzr)));
    sel = loc(pk > 0.3 * max(pr));
    for q = 1:numel(sel) - 1
        lo = sel(q); hi = sel(q + 1);
        if all(inCore(lo:hi)) && min(pr(lo:hi)) < 0.85 * min(pr(lo), pr(hi)), M.split = true; M.splitAt = [lo hi]; break; end
    end
end

% EDGE TILT (for close-ups, the user's reading 24 Dec): from the peak row up and down,
% the middle between the bead's two half-height edges in each row (sub-pixel),
% up to where the row drops below 30% of the peak or the middle jumps > 0.3 um.
% WIDTH: the bead's half-height width in the peak row.
Ab = A; Ab(band, :) = 0; [pk, ip] = max(Ab(:)); [ipz, ~] = ind2sub(size(A), ip);
% the bead's height FOR 80 nm GOLD BEADS, from the good scans of 23 Dec (17:04-17:14, 13 scans):
% 1.38-1.70 um at 30% of the peak, median 1.48; the peak 0.6 um below its
% top and 0.85 um above its bottom -> the line stays within 1.5 um
beadUp = 0.65; beadDown = 0.85;
ze = []; me = [];
for sd = [1 -1]                                % up from the peak row, then down (the beam goes on below the core)
    prev = NaN;
    for k = ipz:sd:max(1, min(numel(b), ipz + sd * numel(b)))
        if sd < 0 && k == ipz, prev = me(1); continue; end
        p = A(k, :); [pm, j] = max(p);
        if band(k) || pm - bg < 0.3 * (pk - bg), break; end
        if b(k) - b(ipz) > beadUp || b(ipz) - b(k) > beadDown, break; end   % not longer than the bead
        [xl, xr] = halfEdges(p, j, bg + 0.5 * (pm - bg), a);
        if k == ipz, M.width = xr - xl; end
        m = (xl + xr) / 2;
        if isfinite(prev) && abs(m - prev) > 0.3, break; end
        ze(end + 1) = b(k); me(end + 1) = m; prev = m; %#ok<AGROW>
    end
end
[ze, io] = sort(ze); me = me(io);
M.edgeZ = ze; M.edgeMid = me;
% SHAPE CHECKS for the close-up switch (user, 24 Dec): bead length, light
% symmetric above / below, scan top dark (not joined to a bright surface)
pkA = max(A(:)); rm = max(A, [], 2)'; [~, ir] = max(rm); h50 = 0.5 * (pkA - bg);
k1 = ir; while k1 > 1 && rm(k1 - 1) - bg > h50, k1 = k1 - 1; end
k2 = ir; while k2 < numel(b) && rm(k2 + 1) - bg > h50, k2 = k2 + 1; end
M.length50 = b(k2) - b(k1);
[~, ipk] = max(B(:)); [iz0, ia0] = ind2sub(size(B), ipk); [AA, BB] = meshgrid(a, b);
inW = abs(AA - a(ia0)) <= 1 & abs(BB - b(iz0)) <= 1;
up = sum(B(inW & BB > b(iz0))); dn = sum(B(inW & BB < b(iz0)));
M.zSym = (up - dn) / max(up + dn, eps);
M.topLevel = (median(A(end, :)) - bg) / max(pkA - bg, eps);
if numel(ze) >= 3, ce = polyfit(ze, me, 1); M.edgeTilt = ce(1); end
M.ok = true;
end

function [xl, xr] = halfEdges(p, j, h, a)
% the two crossings of height h on each side of the peak j (linear between pixels)
n = numel(p); jl = j; while jl > 1 && p(jl) > h, jl = jl - 1; end
jr = j; while jr < n && p(jr) > h, jr = jr + 1; end
xl = a(jl); xr = a(jr);
if jl < j && p(jl + 1) ~= p(jl), xl = a(jl) + (h - p(jl)) / (p(jl + 1) - p(jl)) * (a(jl + 1) - a(jl)); end
if jr > j && p(jr - 1) ~= p(jr), xr = a(jr - 1) + (p(jr - 1) - h) / (p(jr - 1) - p(jr)) * (a(jr) - a(jr - 1)); end
end

function [m, jm] = firstDip(p, j0, sd, w, tol)
% from the bright edge outward: the first local minimum that the next pixels
% rise above by more than tol (the noise); none: the lowest point within w
n = numel(p); m = NaN; jm = [];
idx = j0:sd:max(1, min(n, j0 + sd * w)); idx = idx(idx >= 1 & idx <= n);
v = p(idx); if numel(v) < 3 || all(isnan(v)), return; end
v(isnan(v)) = max(v, [], 'omitnan');
for q = 2:numel(v) - 1
    if v(q) <= v(q - 1) && v(q) + tol < max(v(q + 1:min(end, q + 2))), jm = idx(q); m = v(q); return; end
end
[m, q] = min(v); jm = idx(q);
end

function Dk = continuity(D)
Dk = D;
for q = find(isfinite(D))
    nb = D(max(1, q - 2):min(end, q + 2));
    nb(min(3, q)) = NaN; nb = nb(isfinite(nb));
    if isempty(nb) || abs(D(q) - median(nb)) > 0.5, Dk(q) = NaN; end
end
end

function c = bend(z, d)
c = NaN; g = isfinite(d);
if nnz(g) >= 4
    cl = polyfit(z(g), d(g), 1); c = max(abs(d(g) - polyval(cl, z(g))));
end
end
