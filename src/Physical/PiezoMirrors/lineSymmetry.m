function q = lineSymmetry(p, xv, opts)
% lineSymmetry - how symmetric is one line scan across the bead (for
% alignStedLine): the line is folded at the centre of the bead's shadow and
% the two halves are compared.
%
%   q = lineSymmetry(p, xv);
%   q = lineSymmetry(p, xv, struct('hint', -1.2, 'rFold', 1.5));
%
% p: the line (e.g. kcps), xv: its positions (um, increasing). "Left" =
% the lower positions: left for a line along x, below for a line along y.
% On the surface reflection the bead is a dark shadow (with a faint bright
% rim around it). The surface level is taken from the two ends of the line
% (endFrac of the points at each end) and subtracted: J = p - background
% (negative in the shadow, positive on the rim).
%
% q.xc       centre of the shadow on the line (um): the weighted centre of
%            the shadow's depth around the darkest point (near hint, within
%            searchR)
% q.balance  signed: sum(left - right) / sum(|left| + |right|), the line
%            folded at xc, within rFold of it. 0 = both halves the same;
%            + = the left half is brighter (shallower shadow / brighter rim
%            on the left), - = the right half is brighter.
% q.A        unsigned: sum|left - right| / sum(|left| + |right|)
% q.depth    background - the darkest point (smoothed)
% q.bg, q.noise  surface level and its noise per point (from the ends)
% q.lost     true = no shadow clearly deeper than the noise
% q.fold     [d; left; right] the folded halves (for the plots)

if nargin < 3 || isempty(opts), opts = struct(); end
hint    = fieldOr(opts, 'hint', []);
searchR = fieldOr(opts, 'searchR', 1);
rFold   = fieldOr(opts, 'rFold', 1.5);
endFrac = fieldOr(opts, 'endFrac', 0.12);
lostK   = fieldOr(opts, 'lostK', 8);

p = double(p(:)'); xv = double(xv(:)');
if numel(p) ~= numel(xv), error('lineSymmetry:size', 'The line has %d points but %d positions.', numel(p), numel(xv)); end
n = numel(p);
nEnd = max(3, round(endFrac * n));
ends = [p(1:nEnd) p(end-nEnd+1:end)];
bg = median(ends);
noise = max(1.4826 * median(abs(ends - bg)), eps);
J = p - bg;
sm = conv(p, ones(1, 3) / 3, 'same'); sm([1 end]) = p([1 end]);

q = struct('xc', NaN, 'balance', NaN, 'A', NaN, 'depth', NaN, 'bg', bg, 'noise', noise, 'lost', true, ...
    'fold', zeros(3, 0), 'xMin', NaN);

% darkest point (near the hint)
w = true(1, n);
if ~isempty(hint) && isfinite(hint), w = abs(xv - hint) <= searchR; end
w([1:nEnd end-nEnd+1:end]) = false;
if ~any(w), return; end
t = sm; t(~w) = inf;
[mn, k] = min(t);
q.xMin = xv(k);
q.depth = bg - mn;
if q.depth < lostK * noise, return; end

% centre: weighted centre of the shadow's depth around the darkest point,
% three times (the rim does not pull it)
aJ = max(-J, 0); aJ(aJ < 2 * noise) = 0;
xc = xv(k);
for it = 1:3
    s = abs(xv - xc) <= min(rFold, 0.9);
    if sum(aJ(s)) <= 0, break; end
    xc = sum(xv(s) .* aJ(s)) / sum(aJ(s));
end
q.xc = xc;

% fold at xc
dx = median(diff(xv));
dMax = min([rFold, xc - xv(1), xv(end) - xc]);
if dMax < 3 * dx, return; end
d = dx / 2 : dx : dMax;
L = interp1(xv, J, xc - d, 'linear');
R = interp1(xv, J, xc + d, 'linear');
ok = isfinite(L) & isfinite(R);
L = L(ok); R = R(ok); d = d(ok);
den = sum(abs(L) + abs(R));
if den <= 0, return; end
q.balance = sum(L - R) / den;
q.A = sum(abs(L - R)) / den;
q.fold = [d; L; R];
q.lost = false;
end

function v = fieldOr(s, f, d)
if isfield(s, f) && ~isempty(s.(f)), v = s.(f); else, v = d; end
end
