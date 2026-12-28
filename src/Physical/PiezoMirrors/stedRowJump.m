function J = stedRowJump(img, a, b)
% STED copy of rowJump (green code keeps rowJump unchanged). Difference (user,
% 24 Dec): dark background pixels carry no information, so only pixels above
% the background (10th percentile + 3 x the noise) take part in matching lines.
%
% A sudden sideways shift of the whole picture between two lines (rows),
% kept from that line on: the stage jumped, not the bead (16-17 Dec 2026:
% 0.1-0.25 um in one line, against ~0.02-0.06 um between other lines).
% Each pair of bright rows is cross-correlated; a jump is a shift (less
% the bead's usual step between lines) of at least 0.08 um and 0.6 pixel
% and 4 x the typical scatter of the steps.
% J.found, J.shift (um along a), J.row, J.b = [b before, b after], and
% J.img = the picture with the rows after the jump moved back.
J = struct('found', false, 'shift', 0, 'row', NaN, 'b', [NaN NaN], 'img', img);
pos = img(img > 0); bgv0 = prctile(pos, 10);
dark = pos(pos < prctile(pos, 50)); noise = 1.4826 * median(abs(dark - median(dark)));
lvl = bgv0 + 3 * max(noise, 1);                 % below this: background, no information
D = img - lvl; pk = max(D(:));
if ~(pk > 0) || size(img, 1) < 5 || numel(a) < 7, return; end
da = a(2) - a(1); maxLag = min(6, numel(a) - 3);
P = max(D, 0); n = size(img, 1) - 1; sh = nan(n, 1);
for k = 1:n
    if max(D(k, :)) < 0.3 * pk || max(D(k + 1, :)) < 0.3 * pk, continue; end
    u = P(k, :); v = P(k + 1, :);
    cc = zeros(1, 2 * maxLag + 1);
    for L = -maxLag:maxLag                      % cc(L) = sum u(i) v(i + L)
        if L >= 0, cc(L + maxLag + 1) = sum(u(1:end - L) .* v(1 + L:end));
        else, cc(L + maxLag + 1) = sum(u(1 - L:end) .* v(1:end + L)); end
    end
    [~, j] = max(cc); dl = 0;
    if j > 1 && j < numel(cc)
        den = cc(j - 1) - 2 * cc(j) + cc(j + 1);
        if den < 0, dl = 0.5 * (cc(j - 1) - cc(j + 1)) / den; end
    end
    sh(k) = (j - maxLag - 1 + dl) * da;
end
ok = isfinite(sh);
if nnz(ok) < 4, return; end
dev = sh - median(sh(ok));                  % without the bead's usual step from line to line (its lean)
spread = median(abs(dev(ok)));
cand = find(ok & abs(dev) >= max(0.6 * abs(da), 0.08) & abs(dev) >= 4 * max(spread, 0.01));
if isempty(cand), return; end
[~, m] = max(abs(dev(cand))); k = cand(m);
J.found = true; J.row = k; J.shift = dev(k); J.b = [b(k) b(k + 1)];
% the pixels shifted in at the scan's edge were never measured: they take the
% row's own edge value (not a made-up level, which would draw a false dip and
% rise at the edge - 24 Dec, scan 10:15:40)
for r = k + 1:size(img, 1)
    x = a + J.shift; v = interp1(a, img(r, :), x, 'linear');
    v(x < min(a)) = img(r, find(a == min(a), 1)); v(x > max(a)) = img(r, find(a == max(a), 1));
    J.img(r, :) = v;
end
end

