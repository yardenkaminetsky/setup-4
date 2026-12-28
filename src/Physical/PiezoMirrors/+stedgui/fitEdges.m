function F = fitEdges(s, b, sat, dirn, drop)
% stedgui.fitEdges - the middle of a sweep, from brightness against the
% spot's position along it (analysis A of the camera alignment).
%
%   F = stedgui.fitEdges(s, b, sat, dirn)          % drop 0.05
%   F = stedgui.fitEdges(s, b, sat, dirn, drop)
%
% s     spot position along the sweep, camera px from where the round started
% b     brightness of each frame (counts per ms of exposure)
% sat   true = the frame saturated (left out)
% dirn  +1 / -1 = the frame was taken while stepping + / - (for middlePlus /
%       middleMinus, which say whether the two directions agree)
% drop  the edges are where the fitted curve has fallen this much below its
%       top (raised to 3x the noise if that is bigger, at most 0.15)
%
% The curve is "an opening blurred by the beam": a flat top between e1 and
% e2 with soft edges of widths w1, w2,
%   y(s) = bg + amp * 0.5 * [erf((s - e1)/(sqrt2*w1)) - erf((s - e2)/(sqrt2*w2))]
% fitted by least squares. The middle is halfway between the two edges.
%
% F: ok, msg, middle, sigma (1 standard deviation), edges [lo hi], top,
% level (the edge level, counts/ms), drop (the one used), curve [s y],
% middlePlus, middleMinus, middle50 (halfway between the 50% points), n.
%
% Same mathematics as the old sweepFit1D with score 'brightness', so the
% saved rounds of the old routines give the same middle.

if nargin < 5 || isempty(drop), drop = 0.05; end
s = s(:); b = b(:); sat = logical(sat(:)); dirn = dirn(:);
use = isfinite(s) & isfinite(b) & ~sat;
F = fitOne(s(use), b(use), drop);
F.middlePlus = NaN; F.middleMinus = NaN;
for d = [1 -1]
    k = use & dirn == d;
    G = fitOne(s(k), b(k), drop);
    if d > 0, F.middlePlus = G.middle; else, F.middleMinus = G.middle; end
end
% the two directions disagree by more than the fit allows: widen sigma
if isfinite(F.middlePlus) && isfinite(F.middleMinus)
    F.sigma = max(F.sigma, abs(F.middlePlus - F.middleMinus) / 2);
end
end

% =====================================================================
function F = fitOne(s, y, drop)
F = struct('ok', false, 'msg', '', 'middle', NaN, 'sigma', NaN, 'edges', [NaN NaN], 'top', NaN, ...
    'level', NaN, 'drop', drop, 'curve', zeros(0, 2), 'middle50', NaN, 'n', numel(s), 'p', []);
if numel(s) < 12, F.msg = 'too few frames'; return; end
s0 = mean(s); ss = std(s);
if ss < eps, F.msg = 'the spot did not move'; return; end
x = (s - s0) / ss;
ys = sort(y);
bg0 = ys(max(1, round(0.05 * numel(ys))));
top0 = ys(max(1, round(0.95 * numel(ys))));
amp0 = top0 - bg0;
if amp0 <= 0, amp0 = max(abs(top0), eps); end
above = x(y > bg0 + amp0 / 2);
if numel(above) >= 2, e10 = min(above); e20 = max(above); else, e10 = -0.3; e20 = 0.3; end
if e20 - e10 < 0.05, e10 = e10 - 0.05; e20 = e20 + 0.05; end
w0 = max((e20 - e10) / 8, 0.02);
p0 = [bg0, amp0, e10, e20, log(w0), log(w0)];
sy = max(std(y), eps);
cost = @(p) sum(((model(p, x) - y) / sy).^2);
op = optimset('MaxFunEvals', 8000, 'MaxIter', 8000, 'TolX', 1e-8, 'TolFun', 1e-10, 'Display', 'off');
p = fminsearch(cost, p0, op);
p = fminsearch(cost, p, op);                          % again: fminsearch can stall
if p(3) > p(4), p([3 4 5 6]) = p([4 3 6 5]); end
F.p = p;
xf = linspace(min(x), max(x), 3000)';
F.curve = [s0 + ss * xf, model(p, xf)];
r = model(p, x) - y;
rms = sqrt(sum(r.^2) / max(numel(x) - numel(p), 1));
% a drop counts only if it is well above the frame-to-frame noise (at most 15%)
drop = min(max(drop, 3 * rms / max(max(F.curve(:, 2)), eps)), 0.15);
F.drop = drop;
[lo, hi, F.top, F.level] = edgesOf(p, xf, drop);
F.edges = s0 + ss * [lo hi];
F.middle50 = s0 + ss * (p(3) + p(4)) / 2;
% uncertainty of the edges: the parameters' covariance (Jacobian of the
% model), carried to the edges by their numeric derivatives
J = zeros(numel(x), numel(p));
dp = 1e-4 * max(1, abs(p));
gLo = NaN(1, numel(p)); gHi = gLo;
for j = 1:numel(p)
    e = zeros(size(p)); e(j) = dp(j);
    J(:, j) = (model(p + e, x) - model(p - e, x)) / (2 * dp(j));
    [l1, h1] = edgesOf(p + e, xf, drop);
    [l2, h2] = edgesOf(p - e, xf, drop);
    gLo(j) = (l1 - l2) / (2 * dp(j));
    gHi(j) = (h1 - h2) / (2 * dp(j));
end
C = rms^2 * pinv(J' * J);
sLo = ss * sqrt(max(gLo * C * gLo', 0));
sHi = ss * sqrt(max(gHi * C * gHi', 0));
if isfinite(lo) && isfinite(hi) && hi > lo
    F.middle = mean(F.edges);
    F.sigma = 0.5 * hypot(sLo, sHi);
    F.ok = true;
elseif isfinite(lo) && isfinite(hi)
    F.msg = 'the edges cross';
else
    F.msg = sprintf('no edge seen on the %s side', strjoin([repmat({'-'}, 1, ~isfinite(lo)), ...
        repmat({'+'}, 1, ~isfinite(hi))], ' and '));
end
end

function y = model(p, x)
y = p(1) + p(2) * 0.5 * (erf((x - p(3)) / (sqrt(2) * exp(p(5)))) - erf((x - p(4)) / (sqrt(2) * exp(p(6)))));
end

function [lo, hi, top, level] = edgesOf(p, xf, drop)
% where the fitted curve, going out from its top, first falls below
% (1 - drop) x the top; NaN on a side where it does not within the data
yf = model(p, xf);
[top, it] = max(yf);
level = (1 - drop) * top;
lo = NaN; hi = NaN;
if ~(top > 0), return; end
i = find(yf(1:it) < level, 1, 'last');
if ~isempty(i), lo = xf(i) + (level - yf(i)) * (xf(i + 1) - xf(i)) / (yf(i + 1) - yf(i)); end
j = find(yf(it:end) < level, 1, 'first');
if ~isempty(j)
    j = j + it - 1;
    hi = xf(j - 1) + (level - yf(j - 1)) * (xf(j) - xf(j - 1)) / (yf(j) - yf(j - 1));
end
end
